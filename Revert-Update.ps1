<#
.SYNOPSIS
    Hoàn tác (Revert/Rollback) các thay đổi đã triển khai bởi Deploy-Update.ps1.
.DESCRIPTION
    Script tương thích Windows PowerShell 2.0 / 3.0 / 4.0 / 5.1 và PowerShell 7+ (không cần thư viện ngoài).
    Hỗ trợ 2 cơ chế hoàn tác:
    1. Manifest-based Revert (Ưu tiên): Đọc file UpdateManifest_*.json do Deploy-Update.ps1 tạo ra
       để khôi phục chính xác file đã ghi đè, xóa file mới thêm và dọn thư mục rỗng phát sinh.
       Hỗ trợ Multi-level Rollback và Resumable Partial Rollback (lưu tiến độ mục đã revert khi có lỗi giữa chừng).
    2. Fallback Timestamp Scan (Dự phòng): Khi không có manifest hoặc truyền -BackupTimestamp,
       quét các file backup *_bk_<timestamp>* trong TargetRoot (bỏ qua ReparsePoint) để khôi phục.
.PARAMETER TargetRoot
    Đường dẫn thư mục gốc của ứng dụng cần hoàn tác.
.PARAMETER UpdateRoot
    Đường dẫn thư mục update (dùng để kiểm tra an toàn và xác định thư mục chứa Log/Manifest).
.PARAMETER ManifestPath
    (Tùy chọn) Đường dẫn cụ thể đến file UpdateManifest_*.json muốn hoàn tác.
.PARAMETER BackupTimestamp
    (Tùy chọn) Mốc thời gian backup (yyyyMMddHHmm hoặc yyyyMMddHHmmss) dùng cho chế độ Fallback.
.PARAMETER KeepBackup
    (Tùy chọn) Giữ lại file *_bk_* sau khi khôi phục thay vì xóa đi.
.PARAMETER DryRun
    Chế độ chạy thử: chỉ kiểm tra và ghi log dự kiến, tuyệt đối không sửa/xóa file thật.
.EXAMPLE
    .\Revert-Update.ps1 -TargetRoot "D:\FAST\PRO\FastBusinessOnline\App_Data" -UpdateRoot "D:\FAST\PRO\FastBusinessOnline\App_Data2" -DryRun
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, HelpMessage = "Đường dẫn thư mục gốc cần hoàn tác")]
    [ValidateNotNullOrEmpty()]
    [string]$TargetRoot,

    [Parameter(Mandatory = $false, HelpMessage = "Đường dẫn thư mục update (tùy chọn khi đã chỉ định -LogDir, -ManifestPath hoặc -BackupTimestamp)")]
    [string]$UpdateRoot,

    [Parameter(Mandatory = $false, HelpMessage = "Đường dẫn file UpdateManifest_*.json cụ thể")]
    [string]$ManifestPath,

    [Parameter(Mandatory = $false, HelpMessage = "Mốc thời gian backup (yyyyMMddHHmm hoặc yyyyMMddHHmmss)")]
    [string]$BackupTimestamp,

    [Parameter(Mandatory = $false, HelpMessage = "Giữ lại file backup sau khi restore")]
    [switch]$KeepBackup,

    [Parameter(Mandatory = $false, HelpMessage = "Chế độ chạy thử không ghi/xóa file thật")]
    [switch]$DryRun,

    [Parameter(Mandatory = $false, HelpMessage = "Thư mục riêng lưu Log, Manifest và history.log")]
    [string]$LogDir,

    [Parameter(Mandatory = $false, HelpMessage = "Chế độ hiển thị tối giản trên màn hình (vẫn ghi đủ chi tiết vào file Log)")]
    [switch]$Quiet,

    [Parameter(Mandatory = $false, HelpMessage = "Chỉ liệt kê danh sách các lần Update còn hiệu lực (giống git log) rồi thoát")]
    [switch]$ListHistory
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# ==============================================================================
# HÀM TIỆN ÍCH NỘI BỘ (HELPER FUNCTIONS - TƯƠNG THÍCH PS 2.0 ĐẾN PS 7+)
# ==============================================================================

function Write-RevertLogLine {
    param(
        [Parameter(Mandatory = $true)][string]$LogPath,
        [Parameter(Mandatory = $true)][System.Text.Encoding]$Encoding,
        [Parameter(Mandatory = $true)][ValidateSet('INFO', 'DRY-RUN', 'RESTORED', 'REMOVED_NEW', 'CLEANUP_DIR', 'ERROR')]
        [string]$Tag,
        [Parameter(Mandatory = $true)][string]$Message,
        [Parameter(Mandatory = $false)][switch]$Quiet
    )

    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $formattedLine = "[$timestamp] [$Tag] $Message"
    [System.IO.File]::AppendAllText($LogPath, $formattedLine + [Environment]::NewLine, $Encoding)

    if ($Quiet -and ($Tag -ne 'ERROR')) {
        return
    }

    switch ($Tag) {
        'ERROR'       { Write-Host $formattedLine -ForegroundColor Red }
        'RESTORED'    { Write-Host $formattedLine -ForegroundColor Green }
        'REMOVED_NEW' { Write-Host $formattedLine -ForegroundColor Yellow }
        'CLEANUP_DIR' { Write-Host $formattedLine -ForegroundColor Cyan }
        'DRY-RUN'     { Write-Host $formattedLine -ForegroundColor Magenta }
        default       { Write-Host $formattedLine -ForegroundColor Gray }
    }
}

function Get-PropValue {
    param(
        [Parameter(Mandatory = $false)]$Object,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $false)]$DefaultValue = $null
    )

    if ($null -eq $Object) { return $DefaultValue }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $DefaultValue
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $DefaultValue
}

function Set-PropValue {
    param(
        [Parameter(Mandatory = $true)]$Object,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $false)]$Value
    )

    if ($Object -is [System.Collections.IDictionary]) {
        $Object[$Name] = $Value
    }
    else {
        $existing = $Object.PSObject.Properties[$Name]
        if ($null -ne $existing) {
            $existing.Value = $Value
        }
        else {
            $Object | Add-Member -MemberType NoteProperty -Name $Name -Value $Value
        }
    }
}

function ConvertTo-PlainObject {
    param([Parameter(Mandatory = $false)]$Value)

    if ($null -eq $Value) { return $null }
    if (($Value -is [PSObject]) -and ($null -ne $Value.PSObject.BaseObject) -and ($Value.PSObject.BaseObject -isnot [System.Management.Automation.PSCustomObject])) {
        $Value = $Value.PSObject.BaseObject
    }
    if ($Value -is [DateTime]) {
        return $Value.ToUniversalTime().ToString('o')
    }
    if (($Value -is [string]) -or ($Value -is [ValueType])) {
        return $Value
    }
    if ($Value -is [System.Collections.IDictionary]) {
        $dict = New-Object 'System.Collections.Generic.Dictionary[string,object]'
        foreach ($k in $Value.Keys) {
            $dict.Add([string]$k, (ConvertTo-PlainObject -Value $Value[$k]))
        }
        return $dict
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $list = New-Object 'System.Collections.Generic.List[object]'
        foreach ($elem in $Value) {
            $list.Add((ConvertTo-PlainObject -Value $elem))
        }
        return ,($list.ToArray())
    }
    $props = $Value.PSObject.Properties
    if ($null -ne $props) {
        $dict = New-Object 'System.Collections.Generic.Dictionary[string,object]'
        foreach ($p in $props) {
            $dict.Add($p.Name, (ConvertTo-PlainObject -Value $p.Value))
        }
        return $dict
    }
    return $Value
}

function ConvertTo-JsonCompat {
    param(
        [Parameter(Mandatory = $true)]$InputObject
    )

    $cmd = Get-Command -Name 'ConvertTo-Json' -ErrorAction SilentlyContinue
    if ($null -ne $cmd) {
        return ($InputObject | ConvertTo-Json -Depth 6)
    }

    [void][System.Reflection.Assembly]::LoadWithPartialName('System.Web.Extensions')
    $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $serializer.MaxJsonLength = [int]::MaxValue
    $plain = ConvertTo-PlainObject -Value $InputObject
    if ($plain -is [PSObject]) {
        $plain = $plain.PSObject.BaseObject
    }
    return $serializer.Serialize($plain)
}

function ConvertFrom-JsonCompat {
    param(
        [Parameter(Mandatory = $true)][string]$JsonText
    )

    $cmd = Get-Command -Name 'ConvertFrom-Json' -ErrorAction SilentlyContinue
    if ($null -ne $cmd) {
        return ($JsonText | ConvertFrom-Json)
    }

    [void][System.Reflection.Assembly]::LoadWithPartialName('System.Web.Extensions')
    $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $serializer.MaxJsonLength = [int]::MaxValue
    return $serializer.DeserializeObject($JsonText)
}

function Test-PathAccessReadable {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][bool]$IsDirectory
    )

    if ($PSVersionTable.PSVersion.Major -ge 3) {
        $null = Get-Acl -LiteralPath $Path -ErrorAction Stop
    }
    else {
        if ($IsDirectory) {
            $null = [System.IO.Directory]::GetAccessControl($Path)
        }
        else {
            $null = [System.IO.File]::GetAccessControl($Path)
        }
    }
}

function Test-IsCriticalSystemPath {
    param(
        [Parameter(Mandatory = $true)][string]$ResolvedPath
    )

    $clean = $ResolvedPath.TrimEnd('\', '/')
    if ($clean -match '^[A-Za-z]:$') {
        return "Không được phép thao tác trực tiếp trên thư mục gốc ổ đĩa '$clean\'."
    }

    if (-not [string]::IsNullOrEmpty($env:SystemRoot)) {
        $sysRoot = [System.IO.Path]::GetFullPath($env:SystemRoot).TrimEnd('\', '/')
        $cleanWithSep = "$clean\"
        $sysWithSep = "$sysRoot\"
        if ([string]::Equals($clean, $sysRoot, [System.StringComparison]::OrdinalIgnoreCase) -or
            $cleanWithSep.StartsWith($sysWithSep, [System.StringComparison]::OrdinalIgnoreCase)) {
            return "Không được phép thao tác trên thư mục hệ thống Windows '$ResolvedPath'."
        }
    }

    foreach ($envName in @('ProgramFiles', 'ProgramFiles(x86)')) {
        $pfVal = [Environment]::GetEnvironmentVariable($envName)
        if (-not [string]::IsNullOrEmpty($pfVal)) {
            $pfClean = [System.IO.Path]::GetFullPath($pfVal).TrimEnd('\', '/')
            if ([string]::Equals($clean, $pfClean, [System.StringComparison]::OrdinalIgnoreCase)) {
                return "Không được phép thao tác trực tiếp lên thư mục gốc '$ResolvedPath'."
            }
        }
    }

    return $null
}

function Get-TargetMutexKey {
    param(
        [Parameter(Mandatory = $true)][string]$ResolvedTargetPath
    )

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($ResolvedTargetPath.ToLowerInvariant())
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash) -replace '-', '').Substring(0, 32)
    }
    finally {
        $sha.Clear()
    }
}

function Get-TargetHistoryFolderName {
    param(
        [Parameter(Mandatory = $true)][string]$ResolvedTargetPath
    )

    $cleanPath = $ResolvedTargetPath.TrimEnd('\', '/')
    $safeFull = ($cleanPath -replace '[:\\/]+', '_') -replace '[^A-Za-z0-9_-]', '_'
    $safeFull = $safeFull.Trim('_')
    if ([string]::IsNullOrEmpty($safeFull)) {
        $safeFull = 'Target'
    }
    if ($safeFull.Length -gt 80) {
        $safeFull = $safeFull.Substring(0, 12) + '__' + $safeFull.Substring($safeFull.Length - 66)
    }
    $shortHash = (Get-TargetMutexKey -ResolvedTargetPath $ResolvedTargetPath).Substring(0, 8).ToLowerInvariant()
    return "{0}_{1}" -f $safeFull, $shortHash
}

function Get-FilesSafeRecursive {
    param(
        [Parameter(Mandatory = $true)][string]$RootPath
    )

    $files = New-Object System.Collections.Generic.List[System.IO.FileInfo]
    $stack = New-Object System.Collections.Generic.Stack[System.IO.DirectoryInfo]
    $stack.Push((New-Object System.IO.DirectoryInfo($RootPath)))

    while ($stack.Count -gt 0) {
        $currentDir = $stack.Pop()
        foreach ($f in $currentDir.GetFiles()) {
            $files.Add($f)
        }
        foreach ($subDir in $currentDir.GetDirectories()) {
            if (($subDir.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq [System.IO.FileAttributes]::ReparsePoint) {
                continue
            }
            $stack.Push($subDir)
        }
    }

    return $files.ToArray()
}

function Find-ActiveManifests {
    param(
        [Parameter(Mandatory = $true)][string[]]$SearchDirectories,
        [Parameter(Mandatory = $true)][string]$ResolvedTargetRoot
    )

    $seenPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $candidates = New-Object System.Collections.Generic.List[System.IO.FileInfo]

    foreach ($dir in $SearchDirectories) {
        if ([string]::IsNullOrEmpty($dir) -or (-not (Test-Path -LiteralPath $dir -PathType Container))) {
            continue
        }

        $dirInfo = New-Object System.IO.DirectoryInfo($dir)
        foreach ($f in $dirInfo.GetFiles('UpdateManifest_*.json')) {
            if (($f.Name -notlike '*.reverted.json') -and $seenPaths.Add($f.FullName)) {
                $candidates.Add($f)
            }
        }
        foreach ($sub in $dirInfo.GetDirectories()) {
            if (($sub.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq [System.IO.FileAttributes]::ReparsePoint) {
                continue
            }
            if ($sub.Name -match '^\d{4}-\d{2}$') {
                foreach ($f in $sub.GetFiles('UpdateManifest_*.json')) {
                    if (($f.Name -notlike '*.reverted.json') -and $seenPaths.Add($f.FullName)) {
                        $candidates.Add($f)
                    }
                }
            }
        }
    }

    if ($candidates.Count -eq 0) {
        return @()
    }

    $matched = New-Object System.Collections.Generic.List[object]
    foreach ($file in $candidates) {
        try {
            $rawJson = [System.IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8)
            $parsed = ConvertFrom-JsonCompat -JsonText $rawJson
            $rawTarget = Get-PropValue -Object $parsed -Name 'TargetRoot'
            if ($null -eq $parsed -or [string]::IsNullOrEmpty([string]$rawTarget)) {
                continue
            }

            $manifestTarget = $rawTarget.ToString().TrimEnd('\', '/')
            if ([string]::Equals($manifestTarget, $ResolvedTargetRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
                $createdAtVal = Get-PropValue -Object $parsed -Name 'CreatedAtUtc'
                $sortKey = if ($createdAtVal -is [DateTime]) {
                    $createdAtVal.ToUniversalTime().ToString('o')
                }
                elseif ($null -ne $createdAtVal -and -not [string]::IsNullOrEmpty($createdAtVal.ToString())) {
                    $createdAtVal.ToString()
                }
                else {
                    $file.LastWriteTimeUtc.ToString('o')
                }

                $matched.Add((New-Object PSObject -Property @{
                    FileInfo = $file
                    Parsed   = $parsed
                    SortKey  = $sortKey
                }))
            }
        }
        catch {
            continue
        }
    }

    if ($matched.Count -eq 0) {
        return @()
    }

    return @($matched | Sort-Object -Property @{ Expression = { $_.SortKey }; Descending = $true }, @{ Expression = { $_.FileInfo.Name }; Descending = $true })
}

function Find-LatestActiveManifest {
    param(
        [Parameter(Mandatory = $true)][string[]]$SearchDirectories,
        [Parameter(Mandatory = $true)][string]$ResolvedTargetRoot
    )

    $all = @(Find-ActiveManifests -SearchDirectories $SearchDirectories -ResolvedTargetRoot $ResolvedTargetRoot)
    if ($all.Count -eq 0) {
        return $null
    }
    return $all[0]
}

function Find-FallbackBackupItems {
    param(
        [Parameter(Mandatory = $true)][string]$ResolvedTargetRoot,
        [Parameter(Mandatory = $false)][string]$RequestedTimestamp
    )

    $backupPattern = '^(?<base>.+)_bk_(?<ts>\d{12})(?<sec>\d{2})?(?:_(?<seq>\d+))?(?<ext>\.[^.]*)?$'
    $allTargetFiles = @(Get-FilesSafeRecursive -RootPath $ResolvedTargetRoot)

    $parsedBackups = New-Object System.Collections.Generic.List[object]
    foreach ($file in $allTargetFiles) {
        if ($file.Name -match $backupPattern) {
            $tsPart = $Matches['ts']
            $secPart = if ($Matches.ContainsKey('sec') -and $Matches['sec']) { $Matches['sec'] } else { '' }
            $seqPart = if ($Matches.ContainsKey('seq') -and $Matches['seq']) { [int]$Matches['seq'] } else { 0 }
            $extPart = if ($Matches.ContainsKey('ext') -and $Matches['ext']) { $Matches['ext'] } else { '' }
            $basePart = $Matches['base']

            if (-not [string]::IsNullOrEmpty($RequestedTimestamp)) {
                if ($RequestedTimestamp.Length -eq 14) {
                    if (($tsPart + $secPart) -ne $RequestedTimestamp) { continue }
                }
                else {
                    if ($tsPart -ne $RequestedTimestamp) { continue }
                }
            }

            $origName = $basePart + $extPart
            if ([string]::Equals($extPart, '.bak', [System.StringComparison]::OrdinalIgnoreCase)) {
                foreach ($renExt in @('.dll', '.cs', '.vb', '.compiled', '.config')) {
                    if ($basePart.EndsWith($renExt, [System.StringComparison]::OrdinalIgnoreCase)) {
                        $origName = $basePart
                        break
                    }
                }
            }
            $originalTargetPath = Join-Path -Path $file.DirectoryName -ChildPath $origName
            $parsedBackups.Add((New-Object PSObject -Property @{
                BackupFileInfo     = $file
                OriginalTargetPath = $originalTargetPath
                TsMinute           = $tsPart
                TsSec              = $secPart
                Seq                = $seqPart
                FullTsKey          = "$tsPart$secPart"
            }))
        }
    }

    if ($parsedBackups.Count -eq 0) {
        return (New-Object PSObject -Property @{
            SelectedTimestamp = $null
            Items             = @()
        })
    }

    $effectiveMinute = if (-not [string]::IsNullOrEmpty($RequestedTimestamp)) {
        $RequestedTimestamp
    }
    else {
        ($parsedBackups | Sort-Object -Property @{ Expression = { $_.TsMinute }; Descending = $true } | Select-Object -First 1).TsMinute
    }

    $sessionBackups = @($parsedBackups | Where-Object {
        if ($effectiveMinute.Length -eq 14) {
            $_.FullTsKey -eq $effectiveMinute
        }
        else {
            $_.TsMinute -eq $effectiveMinute
        }
    })

    $grouped = $sessionBackups | Group-Object -Property OriginalTargetPath
    $planItems = New-Object System.Collections.Generic.List[object]
    $seqOrder = 0

    foreach ($grp in $grouped) {
        $latestBackup = $grp.Group |
            Sort-Object -Property @{ Expression = { $_.FullTsKey }; Descending = $true },
                                  @{ Expression = { $_.Seq }; Descending = $true },
                                  @{ Expression = { $_.BackupFileInfo.LastWriteTimeUtc }; Descending = $true } |
            Select-Object -First 1

        $seqOrder++
        $planItems.Add((New-Object PSObject -Property @{
            Order              = $seqOrder
            Action             = 'UPDATED'
            RelativePath       = $latestBackup.OriginalTargetPath
            TargetFile         = $latestBackup.OriginalTargetPath
            BackupFile         = $latestBackup.BackupFileInfo.FullName
            OriginalLength     = $latestBackup.BackupFileInfo.Length
            CreatedDirectories = @()
            Reverted           = $false
        }))
    }

    return (New-Object PSObject -Property @{
        SelectedTimestamp = $effectiveMinute
        Items             = @($planItems.ToArray())
    })
}

function Copy-FileSafe {
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][string]$DestinationPath,
        [Parameter(Mandatory = $false)][switch]$PreserveMetadata
    )

    if (Test-Path -LiteralPath $DestinationPath -PathType Leaf) {
        $destAttrs = [System.IO.File]::GetAttributes($DestinationPath)
        if (($destAttrs -band [System.IO.FileAttributes]::ReadOnly) -eq [System.IO.FileAttributes]::ReadOnly) {
            [System.IO.File]::SetAttributes($DestinationPath, ($destAttrs -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
        }
    }

    [System.IO.File]::Copy($SourcePath, $DestinationPath, $true)

    if ($PreserveMetadata) {
        $srcInfo = Get-Item -LiteralPath $SourcePath -Force -ErrorAction Stop
        $copiedAttrs = [System.IO.File]::GetAttributes($DestinationPath)
        if (($copiedAttrs -band [System.IO.FileAttributes]::ReadOnly) -eq [System.IO.FileAttributes]::ReadOnly) {
            [System.IO.File]::SetAttributes($DestinationPath, ($copiedAttrs -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
        }
        [System.IO.File]::SetCreationTimeUtc($DestinationPath, $srcInfo.CreationTimeUtc)
        [System.IO.File]::SetLastWriteTimeUtc($DestinationPath, $srcInfo.LastWriteTimeUtc)
        [System.IO.File]::SetAttributes($DestinationPath, $srcInfo.Attributes)
    }
}

function Remove-FileSafe {
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $attrs = [System.IO.File]::GetAttributes($Path)
        if (($attrs -band [System.IO.FileAttributes]::ReadOnly) -eq [System.IO.FileAttributes]::ReadOnly) {
            [System.IO.File]::SetAttributes($Path, ($attrs -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
        }
        [System.IO.File]::Delete($Path)
    }
}

# ==============================================================================
# KHỐI 1: KIỂM TRA AN TOÀN ĐẦU VÀO (PRE-FLIGHT CHECKS)
# ==============================================================================

if (-not (Test-Path -LiteralPath $TargetRoot -PathType Container)) {
    Write-Host "[PRE-FLIGHT ERROR] Thư mục TargetRoot không tồn tại hoặc không phải thư mục: '$TargetRoot'" -ForegroundColor Red
    exit 1
}

try {
    $ResolvedTarget = (Resolve-Path -LiteralPath $TargetRoot -ErrorAction Stop).ProviderPath.TrimEnd('\', '/')
}
catch {
    Write-Host "[PRE-FLIGHT ERROR] Không thể chuẩn hóa đường dẫn TargetRoot: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

$criticalTargetMsg = Test-IsCriticalSystemPath -ResolvedPath $ResolvedTarget
if (-not [string]::IsNullOrEmpty($criticalTargetMsg)) {
    Write-Host "[PRE-FLIGHT ERROR] $criticalTargetMsg" -ForegroundColor Red
    exit 1
}

$TargetWithSep = if ($ResolvedTarget.EndsWith('\')) { $ResolvedTarget } else { "$ResolvedTarget\" }

$ResolvedUpdate = $null
$UpdateParentDir = $null
if (-not [string]::IsNullOrEmpty($UpdateRoot)) {
    if (-not (Test-Path -LiteralPath $UpdateRoot -PathType Container)) {
        Write-Host "[PRE-FLIGHT ERROR] Thư mục UpdateRoot không tồn tại hoặc không phải thư mục: '$UpdateRoot'" -ForegroundColor Red
        exit 1
    }

    try {
        $ResolvedUpdate = (Resolve-Path -LiteralPath $UpdateRoot -ErrorAction Stop).ProviderPath.TrimEnd('\', '/')
    }
    catch {
        Write-Host "[PRE-FLIGHT ERROR] Không thể chuẩn hóa đường dẫn UpdateRoot: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }

    if ($ResolvedUpdate -match '^[A-Za-z]:$') {
        Write-Host "[PRE-FLIGHT ERROR] UpdateRoot không được trỏ trực tiếp tới thư mục gốc ổ đĩa '$ResolvedUpdate\'." -ForegroundColor Red
        exit 1
    }

    if ([string]::Equals($ResolvedTarget, $ResolvedUpdate, [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-Host "[PRE-FLIGHT ERROR] TargetRoot và UpdateRoot không được trỏ đến cùng một thư mục: '$ResolvedTarget'" -ForegroundColor Red
        exit 1
    }

    $UpdateWithSep = if ($ResolvedUpdate.EndsWith('\')) { $ResolvedUpdate } else { "$ResolvedUpdate\" }

    if ($TargetWithSep.StartsWith($UpdateWithSep, [System.StringComparison]::OrdinalIgnoreCase) -or
        $UpdateWithSep.StartsWith($TargetWithSep, [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-Host "[PRE-FLIGHT ERROR] TargetRoot và UpdateRoot không được phép nằm lồng nhau." -ForegroundColor Red
        exit 1
    }

    $UpdateParentDir = Split-Path -Path $ResolvedUpdate -Parent
    if ([string]::IsNullOrEmpty($UpdateParentDir)) {
        $UpdateParentDir = $ResolvedUpdate
    }
}

$ResolvedLogDir = $null
$TargetHistoryRoot = $null
if (-not [string]::IsNullOrEmpty($LogDir)) {
    try {
        $ResolvedLogDir = [System.IO.Path]::GetFullPath($LogDir).TrimEnd('\', '/')
    }
    catch {
        Write-Host "[PRE-FLIGHT ERROR] Đường dẫn LogDir không hợp lệ: '$LogDir' ($($_.Exception.Message))" -ForegroundColor Red
        exit 1
    }

    $criticalLogMsg = Test-IsCriticalSystemPath -ResolvedPath $ResolvedLogDir
    if (-not [string]::IsNullOrEmpty($criticalLogMsg)) {
        Write-Host "[PRE-FLIGHT ERROR] LogDir: $criticalLogMsg" -ForegroundColor Red
        exit 1
    }

    $LogWithSep = if ($ResolvedLogDir.EndsWith('\')) { $ResolvedLogDir } else { "$ResolvedLogDir\" }
    if ($LogWithSep.StartsWith($TargetWithSep, [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-Host "[PRE-FLIGHT ERROR] LogDir không được phép nằm bên trong TargetRoot: '$ResolvedLogDir'" -ForegroundColor Red
        exit 1
    }

    $TargetHistoryRoot = Join-Path -Path $ResolvedLogDir -ChildPath (Get-TargetHistoryFolderName -ResolvedTargetPath $ResolvedTarget)
}

if ([string]::IsNullOrEmpty($ResolvedUpdate) -and [string]::IsNullOrEmpty($ResolvedLogDir) -and
    [string]::IsNullOrEmpty($ManifestPath) -and [string]::IsNullOrEmpty($BackupTimestamp)) {
    Write-Host "[PRE-FLIGHT ERROR] Cần chỉ định ít nhất một trong các tham số: -UpdateRoot, -LogDir, -ManifestPath hoặc -BackupTimestamp." -ForegroundColor Red
    exit 1
}

$ManifestSearchDirs = New-Object System.Collections.Generic.List[string]
if (-not [string]::IsNullOrEmpty($TargetHistoryRoot)) {
    $ManifestSearchDirs.Add($TargetHistoryRoot)
    $ManifestSearchDirs.Add($ResolvedLogDir)
}
if (-not [string]::IsNullOrEmpty($UpdateParentDir)) {
    $ManifestSearchDirs.Add($UpdateParentDir)
}

if ($ListHistory) {
    $activeList = @(Find-ActiveManifests -SearchDirectories @($ManifestSearchDirs.ToArray()) -ResolvedTargetRoot $ResolvedTarget)
    if ($activeList.Count -eq 0) {
        Write-Host ("[HISTORY] Khong co lich su update nao con hieu luc cho '{0}'." -f $ResolvedTarget)
        exit 0
    }

    Write-Host ("[HISTORY] Target: {0} ({1} active)" -f $ResolvedTarget, $activeList.Count)
    $maxHist = 10
    $idx = 0
    foreach ($entry in $activeList) {
        $idx++
        if ($idx -gt $maxHist) {
            Write-Host ("  ... (+{0} older updates)" -f ($activeList.Count - $maxHist))
            break
        }
        $p = $entry.Parsed
        $dtStr = [string](Get-PropValue -Object $p -Name 'CreatedAtLocal' -DefaultValue $entry.FileInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))
        $rawIts = Get-PropValue -Object $p -Name 'Items'
        $its = @()
        if ($null -ne $rawIts) { $its = @($rawIts) }
        $updCnt = @($its | Where-Object { (Get-PropValue -Object $_ -Name 'Action') -eq 'UPDATED' }).Count
        $newCnt = @($its | Where-Object { (Get-PropValue -Object $_ -Name 'Action') -eq 'NEW_FILE' }).Count
        $tagLatest = if ($idx -eq 1) { '  <-- Moi nhat' } else { '' }
        Write-Host ("  [{0}] {1} | {2} file ({3} sua, {4} moi){5}" -f $idx, $dtStr, $its.Count, $updCnt, $newCnt, $tagLatest)
    }
    exit 0
}

# ==============================================================================
# KHỐI 2: NẠP KẾ HOẠCH HOÀN TÁC (MANIFEST HOẶC FALLBACK TIMESTAMP SCAN)
# ==============================================================================

$ActiveManifestPath = $null
$ManifestObj = $null
$RollbackSourceDesc = ''
$PlanItems = @()

if (-not [string]::IsNullOrEmpty($ManifestPath)) {
    if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
        Write-Host "[PRE-FLIGHT ERROR] Không tìm thấy file Manifest chỉ định: '$ManifestPath'" -ForegroundColor Red
        exit 1
    }

    $ActiveManifestPath = (Resolve-Path -LiteralPath $ManifestPath -ErrorAction Stop).ProviderPath
    try {
        $rawJson = [System.IO.File]::ReadAllText($ActiveManifestPath, [System.Text.Encoding]::UTF8)
        $ManifestObj = ConvertFrom-JsonCompat -JsonText $rawJson
    }
    catch {
        Write-Host "[PRE-FLIGHT ERROR] Không thể đọc JSON từ Manifest '$ActiveManifestPath': $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }

    $rawManifestTarget = Get-PropValue -Object $ManifestObj -Name 'TargetRoot'
    if ($null -ne $rawManifestTarget -and -not [string]::IsNullOrEmpty([string]$rawManifestTarget)) {
        $manifestTarget = $rawManifestTarget.ToString().TrimEnd('\', '/')
        if (-not [string]::Equals($manifestTarget, $ResolvedTarget, [System.StringComparison]::OrdinalIgnoreCase)) {
            Write-Host "[PRE-FLIGHT ERROR] Manifest thuộc về TargetRoot khác ('$manifestTarget'), không khớp với '$ResolvedTarget'." -ForegroundColor Red
            exit 1
        }
    }

    $rawItems = Get-PropValue -Object $ManifestObj -Name 'Items'
    if ($null -ne $rawItems) { $PlanItems = @($rawItems) }
    $RollbackSourceDesc = "Manifest (chỉ định): $ActiveManifestPath"
}
elseif ([string]::IsNullOrEmpty($BackupTimestamp)) {
    $discovered = Find-LatestActiveManifest -SearchDirectories @($ManifestSearchDirs.ToArray()) -ResolvedTargetRoot $ResolvedTarget
    if ($null -ne $discovered) {
        $ActiveManifestPath = $discovered.FileInfo.FullName
        $ManifestObj = $discovered.Parsed
        $rawItems = Get-PropValue -Object $ManifestObj -Name 'Items'
        if ($null -ne $rawItems) { $PlanItems = @($rawItems) }
        $RollbackSourceDesc = "Manifest (tự động nhận diện mới nhất): $ActiveManifestPath"
    }
    else {
        $fallbackResult = Find-FallbackBackupItems -ResolvedTargetRoot $ResolvedTarget
        if ($null -ne $fallbackResult.Items) { $PlanItems = @($fallbackResult.Items) }
        $RollbackSourceDesc = "Fallback Timestamp Scan (tự động chọn mốc mới nhất): $($fallbackResult.SelectedTimestamp)"
    }
}
else {
    if ($BackupTimestamp -notmatch '^\d{12}(\d{2})?$') {
        Write-Host "[PRE-FLIGHT ERROR] Tham số -BackupTimestamp không hợp lệ ('$BackupTimestamp'). Định dạng đúng: yyyyMMddHHmm hoặc yyyyMMddHHmmss." -ForegroundColor Red
        exit 1
    }

    $fallbackResult = Find-FallbackBackupItems -ResolvedTargetRoot $ResolvedTarget -RequestedTimestamp $BackupTimestamp
    if ($null -ne $fallbackResult.Items) { $PlanItems = @($fallbackResult.Items) }
    $RollbackSourceDesc = "Fallback Timestamp Scan (chỉ định mốc): $BackupTimestamp"
}

if (@($PlanItems).Count -eq 0) {
    Write-Host "[REVERT INFO] Không tìm thấy dữ liệu hoặc file backup nào cần hoàn tác cho '$ResolvedTarget'." -ForegroundColor Yellow
    exit 1
}

[object[]]$OrderedPlanItems = @($PlanItems | Sort-Object -Property @{ Expression = { [int](Get-PropValue -Object $_ -Name 'Order' -DefaultValue 0) }; Descending = $true })
[object[]]$PendingPlanItems = @($OrderedPlanItems | Where-Object { -not [bool](Get-PropValue -Object $_ -Name 'Reverted' -DefaultValue $false) })
$AlreadyRevertedCount = $OrderedPlanItems.Count - $PendingPlanItems.Count
$ToRestoreCount = @($PendingPlanItems | Where-Object { (Get-PropValue -Object $_ -Name 'Action') -eq 'UPDATED' }).Count
$ToRemoveNewCount = @($PendingPlanItems | Where-Object { (Get-PropValue -Object $_ -Name 'Action') -eq 'NEW_FILE' }).Count

# ==============================================================================
# KHỐI 3: KHÓA MUTEX & XÁC NHẬN THỦ CÔNG (INTERACTIVE GUARD)
# ==============================================================================

$ModeLabel = if ($DryRun) { 'DRY-RUN' } else { 'LIVE' }
$AppMutex = $null
$MutexAcquired = $false

try {
    if (-not $DryRun) {
        $mutexKey = Get-TargetMutexKey -ResolvedTargetPath $ResolvedTarget
        try {
            $AppMutex = New-Object System.Threading.Mutex($false, "Global\FastUpdateTool_$mutexKey")
        }
        catch [System.UnauthorizedAccessException] {
            $AppMutex = New-Object System.Threading.Mutex($false, "Local\FastUpdateTool_$mutexKey")
        }

        try {
            $MutexAcquired = $AppMutex.WaitOne(0, $false)
        }
        catch [System.Threading.AbandonedMutexException] {
            $MutexAcquired = $true
        }

        if (-not $MutexAcquired) {
            Write-Host "[CONCURRENCY ERROR] Đang có một tiến trình Update/Revert khác chạy trên cùng TargetRoot '$ResolvedTarget'. Vui lòng chờ hoàn tất." -ForegroundColor Red
            exit 4
        }

        if ($Quiet) {
            Write-Host ("[LIVE-REVERT] Target: {0} | Restore: {1}, RemoveNew: {2}" -f $ResolvedTarget, $ToRestoreCount, $ToRemoveNewCount)
            $confirmation = Read-Host "Nhap chinh xac 'YES' de xac nhan hoan tac (Enter de huy)"
        }
        else {
            Write-Host ""
            Write-Host "================================================================================" -ForegroundColor Yellow
            Write-Host "  CẢNH BÁO: CHUẨN BỊ CHẠY HOÀN TÁC / REVERT PRODUCTION (CHẾ ĐỘ LIVE)" -ForegroundColor Yellow
            Write-Host "================================================================================" -ForegroundColor Yellow
            Write-Host "  TargetRoot           : $ResolvedTarget" -ForegroundColor White
            Write-Host "  Nguồn hoàn tác       : $RollbackSourceDesc" -ForegroundColor White
            Write-Host "  Khôi phục từ backup  : $ToRestoreCount file" -ForegroundColor White
            Write-Host "  Gỡ bỏ file thêm mới  : $ToRemoveNewCount file" -ForegroundColor White
            if ($AlreadyRevertedCount -gt 0) {
                Write-Host "  Đã revert trước đó   : $AlreadyRevertedCount mục (sẽ bỏ qua khi chạy tiếp)" -ForegroundColor Cyan
            }
            Write-Host "  Giữ lại file backup  : $(if ($KeepBackup) { 'Có (-KeepBackup)' } else { 'Không (xóa sau khi restore)' })" -ForegroundColor White
            Write-Host "================================================================================" -ForegroundColor Yellow
            $confirmation = Read-Host "Nhập chính xác 'YES' để xác nhận bắt đầu hoàn tác"
        }
        if ($null -ne $confirmation) {
            $confirmation = $confirmation.TrimStart([char]0xFEFF)
            if ($confirmation.StartsWith("$([char]0x2229)$([char]0x2557)$([char]0x2510)")) {
                $confirmation = $confirmation.Substring(3)
            }
        }

        if (-not [string]::Equals($confirmation, 'YES', [System.StringComparison]::Ordinal)) {
            Write-Host "[CANCELLED] Người dùng không nhập 'YES'. Đã hủy thao tác hoàn tác an toàn." -ForegroundColor Yellow
            exit 2
        }
    }

    # ==========================================================================
    # KHỐI 4: KHỞI TẠO FILE LOG REVERT (UTF-8 WITH BOM)
    # ==========================================================================

    $StartTime = Get-Date
    $LogTimestampBase = $StartTime.ToString('yyyyMMdd_HHmmss')
    $MonthFolderName = $StartTime.ToString('yyyy-MM')

    $HistoryIndexPath = $null
    if (-not [string]::IsNullOrEmpty($TargetHistoryRoot)) {
        $EffectiveLogDir = Join-Path -Path $TargetHistoryRoot -ChildPath $MonthFolderName
        if (-not (Test-Path -LiteralPath $EffectiveLogDir -PathType Container)) {
            [void][System.IO.Directory]::CreateDirectory($EffectiveLogDir)
        }
        $HistoryIndexPath = Join-Path -Path $TargetHistoryRoot -ChildPath 'history.log'
    }
    elseif (-not [string]::IsNullOrEmpty($UpdateParentDir)) {
        $EffectiveLogDir = $UpdateParentDir
    }
    elseif (-not [string]::IsNullOrEmpty($ActiveManifestPath)) {
        $EffectiveLogDir = Split-Path -Path $ActiveManifestPath -Parent
    }
    else {
        $EffectiveLogDir = Split-Path -Path $ResolvedTarget -Parent
    }

    $LogSuffix = $LogTimestampBase
    $SuffixSeq = 0
    while ($true) {
        $CandidateLog = Join-Path -Path $EffectiveLogDir -ChildPath ("RevertLog_{0}.txt" -f $LogSuffix)
        if (-not (Test-Path -LiteralPath $CandidateLog)) {
            $LogFilePath = $CandidateLog
            break
        }
        $SuffixSeq++
        $LogSuffix = "{0}_{1:D3}" -f $LogTimestampBase, $SuffixSeq
    }

    $Utf8BomEncoding = New-Object System.Text.UTF8Encoding($true)

    $HeaderText = @(
        "================================================================================"
        "  PRODUCTION FILE REVERT / ROLLBACK - EXECUTION LOG"
        "================================================================================"
        "  Thời gian bắt đầu : $($StartTime.ToString('yyyy-MM-dd HH:mm:ss'))"
        "  Máy chủ (Server)  : $env:COMPUTERNAME"
        "  Người chạy (User) : $env:USERNAME"
        "  PowerShell Ver    : $($PSVersionTable.PSVersion)"
        "  Chế độ (Mode)     : $ModeLabel"
        "  TargetRoot        : $ResolvedTarget"
        "  Nguồn hoàn tác    : $RollbackSourceDesc"
        "  Tổng mục hoàn tác : $($OrderedPlanItems.Count) (Restore: $ToRestoreCount, Xóa file mới: $ToRemoveNewCount, Bỏ qua đã revert: $AlreadyRevertedCount)"
        "================================================================================"
        ""
    ) -join [Environment]::NewLine

    [System.IO.File]::WriteAllText($LogFilePath, $HeaderText + [Environment]::NewLine, $Utf8BomEncoding)
    if (-not $Quiet) {
        Write-Host $HeaderText -ForegroundColor Cyan
    }

    $RestoredCount = 0
    $RemovedNewCount = 0
    $CleanedDirCount = 0
    $SkippedRevertedCount = 0
    $SucceededThisRunCount = 0
    $ErrorCount = 0
    $DryRunPreviewLines = New-Object System.Collections.Generic.List[string]

    # ==========================================================================
    # KHỐI 5: THỰC THI HOÀN TÁC TỪNG MỤC (ERROR ISOLATION & RESUMABLE)
    # ==========================================================================

    foreach ($item in $OrderedPlanItems) {
        $targetFile = [string](Get-PropValue -Object $item -Name 'TargetFile' -DefaultValue '')
        $action = [string](Get-PropValue -Object $item -Name 'Action' -DefaultValue '')
        $alreadyDone = [bool](Get-PropValue -Object $item -Name 'Reverted' -DefaultValue $false)

        if ($alreadyDone) {
            $SkippedRevertedCount++
            Write-RevertLogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'INFO' -Message "Bỏ qua mục đã hoàn tác ở lần chạy trước: '$targetFile'" -Quiet:$Quiet
            continue
        }

        try {
            if ($action -eq 'UPDATED') {
                $backupFile = [string](Get-PropValue -Object $item -Name 'BackupFile' -DefaultValue '')
                if ([string]::IsNullOrEmpty($backupFile) -or (-not (Test-Path -LiteralPath $backupFile -PathType Leaf))) {
                    throw "Không tìm thấy file backup để khôi phục: '$backupFile'"
                }

                $backupItem = Get-Item -LiteralPath $backupFile -Force -ErrorAction Stop
                $origLenVal = Get-PropValue -Object $item -Name 'OriginalLength'
                if (($null -ne $origLenVal) -and ([long]$origLenVal -ge 0)) {
                    $expectedLen = [long]$origLenVal
                    if ($backupItem.Length -ne $expectedLen) {
                        throw "Kích thước file backup '$backupFile' ($($backupItem.Length) bytes) không khớp kích thước gốc ($expectedLen bytes)."
                    }
                }

                if ($DryRun) {
                    $bkStream = [System.IO.File]::Open($backupFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                    $bkStream.Dispose()
                    if (Test-Path -LiteralPath $targetFile -PathType Leaf) {
                        Test-PathAccessReadable -Path $targetFile -IsDirectory $false
                    }

                    $delNote = if ($KeepBackup) { 'giữ lại bản backup' } else { 'xóa bản backup sau khi khôi phục' }
                    Write-RevertLogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'DRY-RUN' -Message "Dự kiến khôi phục '$targetFile' <- '$backupFile' ($($backupItem.Length) bytes, $delNote)." -Quiet:$Quiet
                    $relDisp = [string](Get-PropValue -Object $item -Name 'RelativePath' -DefaultValue $targetFile)
                    $DryRunPreviewLines.Add(("  [RESTORE] {0}" -f $relDisp))
                    $RestoredCount++
                }
                else {
                    $targetParent = [System.IO.Path]::GetDirectoryName($targetFile)
                    if (-not (Test-Path -LiteralPath $targetParent -PathType Container)) {
                        [void][System.IO.Directory]::CreateDirectory($targetParent)
                    }

                    Copy-FileSafe -SourcePath $backupFile -DestinationPath $targetFile -PreserveMetadata

                    if (-not (Test-Path -LiteralPath $targetFile -PathType Leaf)) {
                        throw "Verify Restore thất bại: Không tìm thấy '$targetFile' sau khi copy."
                    }
                    $restoredItem = Get-Item -LiteralPath $targetFile -Force -ErrorAction Stop
                    if ($restoredItem.Length -ne $backupItem.Length) {
                        throw "Verify Restore thất bại: Kích thước '$targetFile' ($($restoredItem.Length) bytes) không khớp backup ($($backupItem.Length) bytes)."
                    }

                    if (-not $KeepBackup) {
                        Remove-FileSafe -Path $backupFile
                    }

                    Write-RevertLogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'RESTORED' -Message "'$targetFile' <- '$backupFile' ($($backupItem.Length) bytes, verified)" -Quiet:$Quiet
                    $RestoredCount++
                    $SucceededThisRunCount++
                    Set-PropValue -Object $item -Name 'Reverted' -Value $true
                }
            }
            elseif ($action -eq 'NEW_FILE') {
                $rawCreatedDirs = Get-PropValue -Object $item -Name 'CreatedDirectories'
                $createdDirs = @()
                if ($null -ne $rawCreatedDirs) {
                    $createdDirs = @($rawCreatedDirs | Where-Object { -not [string]::IsNullOrEmpty($_) })
                }

                if ($DryRun) {
                    if (Test-Path -LiteralPath $targetFile -PathType Leaf) {
                        Test-PathAccessReadable -Path $targetFile -IsDirectory $false
                    }
                    $dirNote = if ($createdDirs.Count -gt 0) { " và dọn các thư mục rỗng mới tạo ($($createdDirs.Count) thư mục)" } else { '' }
                    Write-RevertLogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'DRY-RUN' -Message "Dự kiến xóa file mới thêm '$targetFile'$dirNote." -Quiet:$Quiet
                    $relDisp = [string](Get-PropValue -Object $item -Name 'RelativePath' -DefaultValue $targetFile)
                    $DryRunPreviewLines.Add(("  [DEL] {0}" -f $relDisp))
                    $RemovedNewCount++
                }
                else {
                    if (Test-Path -LiteralPath $targetFile -PathType Leaf) {
                        Remove-FileSafe -Path $targetFile
                        Write-RevertLogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'REMOVED_NEW' -Message "Đã xóa file mới thêm '$targetFile'" -Quiet:$Quiet
                        $RemovedNewCount++
                    }
                    else {
                        Write-RevertLogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'INFO' -Message "File mới '$targetFile' không còn tồn tại trên đĩa, bỏ qua bước xóa file." -Quiet:$Quiet
                    }

                    $sortedDirs = @($createdDirs | Sort-Object -Property { $_.Length } -Descending)
                    foreach ($dir in $sortedDirs) {
                        if (Test-Path -LiteralPath $dir -PathType Container) {
                            $dirInfo = New-Object System.IO.DirectoryInfo($dir)
                            if (($dirInfo.GetFiles().Length -eq 0) -and ($dirInfo.GetDirectories().Length -eq 0)) {
                                [System.IO.Directory]::Delete($dir, $false)
                                Write-RevertLogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'CLEANUP_DIR' -Message "Đã xóa thư mục rỗng mới tạo '$dir'" -Quiet:$Quiet
                                $CleanedDirCount++
                            }
                        }
                    }

                    $SucceededThisRunCount++
                    Set-PropValue -Object $item -Name 'Reverted' -Value $true
                }
            }
            else {
                throw "Loại thao tác không được hỗ trợ trong Manifest: '$action'"
            }
        }
        catch {
            $ErrorCount++
            Write-RevertLogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'ERROR' -Message "Mục '$targetFile' ($action) | Lỗi: $($_.Exception.Message)"
        }
    }

    # ==========================================================================
    # KHỐI 6: CẬP NHẬT / ĐÁNH DẤU MANIFEST & GHI FOOTER TỔNG KẾT
    # ==========================================================================

    $ManifestMarkedReverted = $false
    $ManifestProgressSaved = $false
    $MarkedManifestPath = ''

    if ((-not $DryRun) -and (-not [string]::IsNullOrEmpty($ActiveManifestPath))) {
        if ($ErrorCount -eq 0) {
            try {
                if ($ActiveManifestPath -notlike '*.reverted.json') {
                    $revertedCandidate = $ActiveManifestPath -replace '\.json$', '.reverted.json'
                    if (Test-Path -LiteralPath $revertedCandidate) {
                        $tsTag = Get-Date -Format 'yyyyMMddHHmmss'
                        $revertedCandidate = $ActiveManifestPath -replace '\.json$', ".$tsTag.reverted.json"
                    }
                    if (Test-Path -LiteralPath $revertedCandidate -PathType Leaf) {
                        Remove-FileSafe -Path $revertedCandidate
                    }
                    [System.IO.File]::Move($ActiveManifestPath, $revertedCandidate)
                    $ManifestMarkedReverted = $true
                    $MarkedManifestPath = $revertedCandidate
                    Write-RevertLogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'INFO' -Message "Đã đánh dấu Manifest hoàn tác thành công: '$MarkedManifestPath'" -Quiet:$Quiet
                }
            }
            catch {
                $ErrorCount++
                Write-RevertLogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'ERROR' -Message "Không thể đổi tên Manifest '$ActiveManifestPath': $($_.Exception.Message)"
            }
        }
        elseif (($SucceededThisRunCount -gt 0) -and ($null -ne $ManifestObj)) {
            try {
                Set-PropValue -Object $ManifestObj -Name 'Items' -Value @($PlanItems)
                $updatedJson = ConvertTo-JsonCompat -InputObject $ManifestObj
                [System.IO.File]::WriteAllText($ActiveManifestPath, $updatedJson + [Environment]::NewLine, $Utf8BomEncoding)
                $ManifestProgressSaved = $true
                Write-RevertLogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'INFO' -Message "Đã lưu tiến độ các mục hoàn tác thành công vào Manifest '$ActiveManifestPath' để chạy tiếp (Resume)." -Quiet:$Quiet
            }
            catch {
                Write-RevertLogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'ERROR' -Message "Không thể lưu tiến độ vào Manifest '$ActiveManifestPath': $($_.Exception.Message)"
            }
        }
    }

    $ManifestStatusText = if ($ManifestMarkedReverted) {
        $MarkedManifestPath
    }
    elseif ($ManifestProgressSaved) {
        "$ActiveManifestPath (đã lưu tiến độ dở dang để chạy tiếp)"
    }
    elseif ($ActiveManifestPath) {
        "$ActiveManifestPath (giữ nguyên)"
    }
    else {
        'Fallback Timestamp Scan'
    }

    if ((-not $DryRun) -and (-not [string]::IsNullOrEmpty($HistoryIndexPath))) {
        try {
            $relLogFile = "{0}\{1}" -f $MonthFolderName, [System.IO.Path]::GetFileName($LogFilePath)
            $historyLine = "{0} | REVERT | {1} files ({2} rest, {3} del, {4} err) | {5}" -f $StartTime.ToString('yyyy-MM-dd HH:mm:ss'), $OrderedPlanItems.Count, $RestoredCount, $RemovedNewCount, $ErrorCount, $relLogFile
            [System.IO.File]::AppendAllText($HistoryIndexPath, $historyLine + [Environment]::NewLine, $Utf8BomEncoding)
        }
        catch {}
    }

    $EndTime = Get-Date
    $FooterText = @(
        ""
        "================================================================================"
        "  BẢNG TỔNG KẾT HOÀN TÁC (REVERT SUMMARY)"
        "================================================================================"
        "  Thời gian kết thúc          : $($EndTime.ToString('yyyy-MM-dd HH:mm:ss'))"
        "  Tổng mục trong kế hoạch     : $($OrderedPlanItems.Count) (Đã bỏ qua trước đó: $SkippedRevertedCount)"
        "  Số file đã Restore          : $RestoredCount"
        "  Số file mới đã xóa          : $RemovedNewCount"
        "  Số thư mục rỗng đã xóa      : $CleanedDirCount"
        "  Số lỗi (ErrorCount)         : $ErrorCount"
        "  File Log Revert             : $LogFilePath"
        "  Trạng thái Manifest         : $ManifestStatusText"
        "================================================================================"
    ) -join [Environment]::NewLine

    [System.IO.File]::AppendAllText($LogFilePath, $FooterText + [Environment]::NewLine, $Utf8BomEncoding)
    if ($Quiet) {
        if ($DryRun) {
            Write-Host ("[DRY-RUN REVERT] Target: {0}" -f $ResolvedTarget)
            Write-Host ("Items: {0} (Restore: {1}, RemoveNew: {2}, Errors: {3})" -f $OrderedPlanItems.Count, $RestoredCount, $RemovedNewCount, $ErrorCount)
            $maxPreview = 20
            $shown = 0
            foreach ($pvLine in $DryRunPreviewLines) {
                if ($shown -ge $maxPreview) { break }
                Write-Host $pvLine
                $shown++
            }
            if ($DryRunPreviewLines.Count -gt $maxPreview) {
                Write-Host ("  ... (+{0} more items)" -f ($DryRunPreviewLines.Count - $maxPreview))
            }
        }
        else {
            Write-Host ("[DONE REVERT] Restored: {0} | RemovedNew: {1} | Errors: {2}" -f $RestoredCount, $RemovedNewCount, $ErrorCount)
        }
    }
    else {
        Write-Host $FooterText -ForegroundColor Cyan
    }
}
finally {
    if ($MutexAcquired -and ($null -ne $AppMutex)) {
        try { $AppMutex.ReleaseMutex() } catch {}
    }
    if ($null -ne $AppMutex) {
        try { $AppMutex.Close() } catch {}
    }
}

if ($ErrorCount -gt 0) {
    exit 3
}

exit 0
