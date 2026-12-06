<#
.SYNOPSIS
    Cập nhật file tự động trên Windows Server (Production) kèm Backup, Verify kích thước và Transaction Manifest.
.DESCRIPTION
    Script tương thích Windows PowerShell 2.0 / 3.0 / 4.0 / 5.1 và PowerShell 7+ (không cần thư viện ngoài).
    - Kiểm tra an toàn đầu vào (tồn tại, trùng lặp, lồng thư mục, chặn đường dẫn hệ thống, kiểm tra dung lượng đĩa trống).
    - Khóa tương tranh (Named Mutex) theo TargetRoot ở chế độ LIVE để tránh chạy đè 2 tiến trình cùng lúc.
    - Bỏ qua Symbolic Link / Directory Junction (ReparsePoint) để tránh vòng lặp vô hạn.
    - Hỗ trợ -DryRun để mô phỏng và kiểm tra quyền mà không thay đổi hệ thống đích.
    - Yêu cầu xác nhận 'YES' khi chạy LIVE.
    - Sao lưu (Backup) cùng thư mục với tên <Name>_bk_<yyyyMMddHHmm><Ext>, tự động chống trùng tên,
      kiểm tra tồn tại và khớp kích thước byte trước và sau khi ghi đè file mới; tự dọn backup dư thừa nếu IIS khóa ghi file.
    - Ghi log chuẩn UTF-8 with BOM tại thư mục cha của UpdateRoot và xuất UpdateManifest_*.json phục vụ Revert.
.PARAMETER TargetRoot
    Đường dẫn thư mục gốc của ứng dụng cần cập nhật.
.PARAMETER UpdateRoot
    Đường dẫn thư mục chứa các file cập nhật có cấu trúc tương đối đồng cấp.
.PARAMETER DryRun
    Chế độ chạy thử: chỉ kiểm tra và ghi log dự kiến, tuyệt đối không tạo/sửa/xóa file thật.
.EXAMPLE
    .\Deploy-Update.ps1 -TargetRoot "D:\FAST\PRO\FastBusinessOnline\App_Data" -UpdateRoot "D:\FAST\PRO\FastBusinessOnline\App_Data2" -DryRun
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, HelpMessage = "Đường dẫn thư mục gốc cần cập nhật")]
    [ValidateNotNullOrEmpty()]
    [string]$TargetRoot,

    [Parameter(Mandatory = $true, HelpMessage = "Đường dẫn thư mục chứa file cập nhật")]
    [ValidateNotNullOrEmpty()]
    [string]$UpdateRoot,

    [Parameter(Mandatory = $false, HelpMessage = "Chế độ chạy thử không ghi file thật")]
    [switch]$DryRun,

    [Parameter(Mandatory = $false, HelpMessage = "Thư mục riêng lưu Log, Manifest và history.log (mặc định: thư mục cha của UpdateRoot)")]
    [string]$LogDir,

    [Parameter(Mandatory = $false, HelpMessage = "Chế độ hiển thị tối giản trên màn hình (vẫn ghi đủ chi tiết vào file Log)")]
    [switch]$Quiet
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# ==============================================================================
# HÀM TIỆN ÍCH NỘI BỘ (HELPER FUNCTIONS - TƯƠNG THÍCH PS 2.0 ĐẾN PS 7+)
# ==============================================================================

function Write-LogLine {
    param(
        [Parameter(Mandatory = $true)][string]$LogPath,
        [Parameter(Mandatory = $true)][System.Text.Encoding]$Encoding,
        [Parameter(Mandatory = $true)][ValidateSet('INFO', 'DRY-RUN', 'BACKUP', 'UPDATED', 'NEW_FILE', 'ERROR')]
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
        'ERROR'    { Write-Host $formattedLine -ForegroundColor Red }
        'BACKUP'   { Write-Host $formattedLine -ForegroundColor Cyan }
        'UPDATED'  { Write-Host $formattedLine -ForegroundColor Green }
        'NEW_FILE' { Write-Host $formattedLine -ForegroundColor Yellow }
        'DRY-RUN'  { Write-Host $formattedLine -ForegroundColor Magenta }
        default    { Write-Host $formattedLine -ForegroundColor Gray }
    }
}

function Split-FileNameParts {
    param(
        [Parameter(Mandatory = $true)][string]$FileName
    )

    if ($FileName.StartsWith('.') -and ($FileName.IndexOf('.', 1) -lt 0)) {
        return (New-Object PSObject -Property @{
            BaseName  = $FileName
            Extension = ''
        })
    }

    $ext = [System.IO.Path]::GetExtension($FileName)
    $base = [System.IO.Path]::GetFileNameWithoutExtension($FileName)

    return (New-Object PSObject -Property @{
        BaseName  = $base
        Extension = $ext
    })
}

function Get-SafeBackupPath {
    param(
        [Parameter(Mandatory = $true)][string]$TargetFilePath,
        [Parameter(Mandatory = $true)][string]$SessionTimestamp
    )

    $directory = [System.IO.Path]::GetDirectoryName($TargetFilePath)
    $fileName = [System.IO.Path]::GetFileName($TargetFilePath)
    $parts = Split-FileNameParts -FileName $fileName

    # Các đuôi file nhạy cảm trên IIS / ASP.NET: BẮT BUỘC đổi đuôi khi backup
    # (VD: FastLib.dll -> FastLib.dll_bk_202612041105) để runtime không tự nạp/biên dịch nhầm bản backup.
    $renameExtList = @('.dll', '.cs', '.vb', '.compiled', '.config')
    $shouldRenameExt = $false
    foreach ($extItem in $renameExtList) {
        if ([string]::Equals($parts.Extension, $extItem, [System.StringComparison]::OrdinalIgnoreCase)) {
            $shouldRenameExt = $true
            break
        }
    }

    if ($shouldRenameExt) {
        # 1. Mẫu đổi đuôi an toàn (.bak ở cuối để tránh Win32 wildcard *.dll khớp nhầm .dll_bk_*)
        $candidate = Join-Path -Path $directory -ChildPath ("{0}_bk_{1}.bak" -f $fileName, $SessionTimestamp)
        if (-not (Test-Path -LiteralPath $candidate)) {
            return $candidate
        }

        # 2. Chống trùng lần 1 (cùng phút): yyyyMMddHHmmss
        $secTimestamp = Get-Date -Format 'yyyyMMddHHmmss'
        $candidateWithSec = Join-Path -Path $directory -ChildPath ("{0}_bk_{1}.bak" -f $fileName, $secTimestamp)
        if (-not (Test-Path -LiteralPath $candidateWithSec)) {
            return $candidateWithSec
        }

        # 3. Chống trùng lần 2 (cùng giây): hậu tố _1, _2, ...
        $counter = 1
        while ($true) {
            $candidateWithSeq = Join-Path -Path $directory -ChildPath ("{0}_bk_{1}_{2}.bak" -f $fileName, $SessionTimestamp, $counter)
            if (-not (Test-Path -LiteralPath $candidateWithSeq)) {
                return $candidateWithSeq
            }
            $counter++
        }
    }

    # 1. Mẫu chuẩn cho file thường: <Tên file gốc>_bk_<yyyyMMddHHmm><Đuôi mở rộng>
    $candidate = Join-Path -Path $directory -ChildPath ("{0}_bk_{1}{2}" -f $parts.BaseName, $SessionTimestamp, $parts.Extension)
    if (-not (Test-Path -LiteralPath $candidate)) {
        return $candidate
    }

    # 2. Chống trùng lần 1 (cùng phút): chuyển sang định dạng có giây yyyyMMddHHmmss
    $secTimestamp = Get-Date -Format 'yyyyMMddHHmmss'
    $candidateWithSec = Join-Path -Path $directory -ChildPath ("{0}_bk_{1}{2}" -f $parts.BaseName, $secTimestamp, $parts.Extension)
    if (-not (Test-Path -LiteralPath $candidateWithSec)) {
        return $candidateWithSec
    }

    # 3. Chống trùng lần 2 (cùng giây): thêm hậu tố _1, _2, ...
    $counter = 1
    while ($true) {
        $candidateWithSeq = Join-Path -Path $directory -ChildPath ("{0}_bk_{1}_{2}{3}" -f $parts.BaseName, $SessionTimestamp, $counter, $parts.Extension)
        if (-not (Test-Path -LiteralPath $candidateWithSeq)) {
            return $candidateWithSeq
        }
        $counter++
    }
}

function Get-MissingAncestorDirectories {
    param(
        [Parameter(Mandatory = $true)][string]$TargetDirectory,
        [Parameter(Mandatory = $true)][string]$TargetRootNormalized
    )

    $missing = New-Object System.Collections.Generic.List[string]
    $current = $TargetDirectory.TrimEnd('\', '/')
    $rootClean = $TargetRootNormalized.TrimEnd('\', '/')

    while (-not [string]::IsNullOrEmpty($current) -and (-not [string]::Equals($current, $rootClean, [System.StringComparison]::OrdinalIgnoreCase))) {
        if (-not (Test-Path -LiteralPath $current -PathType Container)) {
            $missing.Add($current)
        }
        $parent = [System.IO.Path]::GetDirectoryName($current)
        if ([string]::IsNullOrEmpty($parent) -or [string]::Equals($parent, $current, [System.StringComparison]::OrdinalIgnoreCase)) {
            break
        }
        $current = $parent.TrimEnd('\', '/')
    }

    $missing.Reverse()
    return ,($missing.ToArray())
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

function Test-DirectoryWritableDryRun {
    param(
        [Parameter(Mandatory = $true)][string]$PathToCheck,
        [Parameter(Mandatory = $true)][string]$TargetRootNormalized
    )

    $probe = $PathToCheck
    while (-not [string]::IsNullOrEmpty($probe)) {
        if (Test-Path -LiteralPath $probe -PathType Container) {
            Test-PathAccessReadable -Path $probe -IsDirectory $true
            return $probe
        }
        if ([string]::Equals($probe.TrimEnd('\', '/'), $TargetRootNormalized.TrimEnd('\', '/'), [System.StringComparison]::OrdinalIgnoreCase)) {
            break
        }
        $parent = [System.IO.Path]::GetDirectoryName($probe)
        if ([string]::IsNullOrEmpty($parent) -or [string]::Equals($parent, $probe, [System.StringComparison]::OrdinalIgnoreCase)) {
            break
        }
        $probe = $parent
    }

    Test-PathAccessReadable -Path $TargetRootNormalized -IsDirectory $true
    return $TargetRootNormalized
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

function Get-FilesSafeRecursive {
    param(
        [Parameter(Mandatory = $true)][string]$RootPath
    )

    $files = New-Object System.Collections.Generic.List[System.IO.FileInfo]
    $skippedReparse = 0
    $stack = New-Object System.Collections.Generic.Stack[System.IO.DirectoryInfo]
    $rootDirInfo = New-Object System.IO.DirectoryInfo($RootPath)
    $stack.Push($rootDirInfo)

    while ($stack.Count -gt 0) {
        $currentDir = $stack.Pop()
        foreach ($f in $currentDir.GetFiles()) {
            $files.Add($f)
        }
        foreach ($subDir in $currentDir.GetDirectories()) {
            # Bỏ qua Directory Junction / Symlink (ReparsePoint) để ngăn vòng lặp vô hạn
            if (($subDir.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq [System.IO.FileAttributes]::ReparsePoint) {
                $skippedReparse++
                continue
            }
            $stack.Push($subDir)
        }
    }

    $sortedFiles = @($files.ToArray() | Sort-Object -Property FullName)
    return (New-Object PSObject -Property @{
        Files               = $sortedFiles
        SkippedReparseCount = $skippedReparse
    })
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

# ==============================================================================
# KHỐI 1: KIỂM TRA AN TOÀN ĐẦU VÀO (PRE-FLIGHT CHECKS)
# ==============================================================================

if (-not (Test-Path -LiteralPath $TargetRoot -PathType Container)) {
    Write-Host "[PRE-FLIGHT ERROR] Thư mục TargetRoot không tồn tại hoặc không phải thư mục: '$TargetRoot'" -ForegroundColor Red
    exit 1
}

if (-not (Test-Path -LiteralPath $UpdateRoot -PathType Container)) {
    Write-Host "[PRE-FLIGHT ERROR] Thư mục UpdateRoot không tồn tại hoặc không phải thư mục: '$UpdateRoot'" -ForegroundColor Red
    exit 1
}

try {
    $ResolvedTarget = (Resolve-Path -LiteralPath $TargetRoot -ErrorAction Stop).ProviderPath.TrimEnd('\', '/')
    $ResolvedUpdate = (Resolve-Path -LiteralPath $UpdateRoot -ErrorAction Stop).ProviderPath.TrimEnd('\', '/')
}
catch {
    Write-Host "[PRE-FLIGHT ERROR] Không thể chuẩn hóa đường dẫn: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

$criticalTargetMsg = Test-IsCriticalSystemPath -ResolvedPath $ResolvedTarget
if (-not [string]::IsNullOrEmpty($criticalTargetMsg)) {
    Write-Host "[PRE-FLIGHT ERROR] $criticalTargetMsg" -ForegroundColor Red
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

# Kiểm tra lồng nhau có ranh giới dấu '\' để không chặn nhầm thư mục cùng tiền tố (VD: App_Data và App_Data2)
$TargetWithSep = if ($ResolvedTarget.EndsWith('\')) { $ResolvedTarget } else { "$ResolvedTarget\" }
$UpdateWithSep = if ($ResolvedUpdate.EndsWith('\')) { $ResolvedUpdate } else { "$ResolvedUpdate\" }

if ($TargetWithSep.StartsWith($UpdateWithSep, [System.StringComparison]::OrdinalIgnoreCase) -or
    $UpdateWithSep.StartsWith($TargetWithSep, [System.StringComparison]::OrdinalIgnoreCase)) {
    Write-Host "[PRE-FLIGHT ERROR] TargetRoot và UpdateRoot không được phép nằm lồng nhau (tránh vòng lặp vô hạn)." -ForegroundColor Red
    Write-Host "  - TargetRoot: $ResolvedTarget" -ForegroundColor Red
    Write-Host "  - UpdateRoot: $ResolvedUpdate" -ForegroundColor Red
    exit 1
}

$ResolvedLogDir = $null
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
    if ($LogWithSep.StartsWith($TargetWithSep, [System.StringComparison]::OrdinalIgnoreCase) -or
        $LogWithSep.StartsWith($UpdateWithSep, [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-Host "[PRE-FLIGHT ERROR] LogDir không được phép nằm bên trong TargetRoot hoặc UpdateRoot: '$ResolvedLogDir'" -ForegroundColor Red
        exit 1
    }
}

# ==============================================================================
# KHỐI 2: QUÉT FILE NGUỒN, KIỂM TRA DUNG LƯỢNG, KHÓA MUTEX & XÁC NHẬN LIVE
# ==============================================================================

$JunkFileNames = @('Thumbs.db', 'desktop.ini', '.DS_Store')
$ScanResult = Get-FilesSafeRecursive -RootPath $ResolvedUpdate
$AllRawFiles = @($ScanResult.Files)
$SkippedReparseCount = $ScanResult.SkippedReparseCount

$SourceFiles = New-Object System.Collections.Generic.List[System.IO.FileInfo]
$SkippedJunkCount = 0

foreach ($fileItem in $AllRawFiles) {
    $isJunk = $false
    foreach ($junk in $JunkFileNames) {
        if ([string]::Equals($fileItem.Name, $junk, [System.StringComparison]::OrdinalIgnoreCase)) {
            $isJunk = $true
            break
        }
    }

    if ($isJunk) {
        $SkippedJunkCount++
    }
    else {
        $SourceFiles.Add($fileItem)
    }
}

$TotalFiles = $SourceFiles.Count
$ModeLabel = if ($DryRun) { 'DRY-RUN' } else { 'LIVE' }

$AppMutex = $null
$MutexAcquired = $false

try {
    if (-not $DryRun) {
        # Kiểm tra dung lượng trống trên ổ đĩa đích trước khi thao tác LIVE
        if ($ResolvedTarget -match '^([A-Za-z]:)') {
            $driveLetter = $Matches[1]
            $driveInfo = New-Object System.IO.DriveInfo($driveLetter)
            if ($driveInfo.IsReady) {
                [long]$requiredBytes = 10485760 # 10 MB buffer cho log, manifest và metadata
                foreach ($sf in $SourceFiles) {
                    $rel = $sf.FullName.Substring($UpdateWithSep.Length)
                    $tf = Join-Path -Path $ResolvedTarget -ChildPath $rel
                    $requiredBytes += $sf.Length
                    if (Test-Path -LiteralPath $tf -PathType Leaf) {
                        $requiredBytes += (Get-Item -LiteralPath $tf -Force).Length
                    }
                }
                if ($driveInfo.AvailableFreeSpace -lt $requiredBytes) {
                    Write-Host "[PRE-FLIGHT ERROR] Không đủ dung lượng trống trên ổ đĩa '$driveLetter' (Cần ít nhất $requiredBytes bytes, còn trống $($driveInfo.AvailableFreeSpace) bytes)." -ForegroundColor Red
                    exit 1
                }
            }
        }

        # Khóa tương tranh Named Mutex theo TargetRoot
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
            Write-Host "[LIVE] Target: $ResolvedTarget | Files: $TotalFiles"
            $confirmation = Read-Host "Nhap chinh xac 'YES' de xac nhan cap nhat (Enter de huy)"
        }
        else {
            Write-Host ""
            Write-Host "================================================================================" -ForegroundColor Yellow
            Write-Host "  CẢNH BÁO: CHUẨN BỊ CHẠY CẬP NHẬT PRODUCTION (CHẾ ĐỘ LIVE)" -ForegroundColor Yellow
            Write-Host "================================================================================" -ForegroundColor Yellow
            Write-Host "  TargetRoot : $ResolvedTarget" -ForegroundColor White
            Write-Host "  UpdateRoot : $ResolvedUpdate" -ForegroundColor White
            Write-Host "  Số file xử lý : $TotalFiles file (Đã loại $SkippedJunkCount file rác hệ thống)" -ForegroundColor White
            Write-Host "================================================================================" -ForegroundColor Yellow
            $confirmation = Read-Host "Nhập chính xác 'YES' để xác nhận bắt đầu cập nhật"
        }
        if ($null -ne $confirmation) {
            $confirmation = $confirmation.TrimStart([char]0xFEFF)
            if ($confirmation.StartsWith("$([char]0x2229)$([char]0x2557)$([char]0x2510)")) {
                $confirmation = $confirmation.Substring(3)
            }
        }

        if (-not [string]::Equals($confirmation, 'YES', [System.StringComparison]::Ordinal)) {
            Write-Host "[CANCELLED] Người dùng không nhập 'YES'. Đã hủy thao tác cập nhật an toàn." -ForegroundColor Yellow
            exit 2
        }
    }

    # ==========================================================================
    # KHỐI 3: KHỞI TẠO FILE LOG (UTF-8 WITH BOM) & BIẾN PHIÊN CHẠY
    # ==========================================================================

    $StartTime = Get-Date
    $SessionTimestamp = $StartTime.ToString('yyyyMMddHHmm')
    $LogTimestampBase = $StartTime.ToString('yyyyMMdd_HHmmss')
    $MonthFolderName = $StartTime.ToString('yyyy-MM')

    $UpdateParentDir = Split-Path -Path $ResolvedUpdate -Parent
    if ([string]::IsNullOrEmpty($UpdateParentDir)) {
        $UpdateParentDir = $ResolvedUpdate
    }

    $HistoryIndexPath = $null
    if (-not [string]::IsNullOrEmpty($ResolvedLogDir)) {
        $TargetHistoryRoot = Join-Path -Path $ResolvedLogDir -ChildPath (Get-TargetHistoryFolderName -ResolvedTargetPath $ResolvedTarget)
        $EffectiveLogDir = Join-Path -Path $TargetHistoryRoot -ChildPath $MonthFolderName
        if (-not (Test-Path -LiteralPath $EffectiveLogDir -PathType Container)) {
            [void][System.IO.Directory]::CreateDirectory($EffectiveLogDir)
        }
        $HistoryIndexPath = Join-Path -Path $TargetHistoryRoot -ChildPath 'history.log'
    }
    else {
        $EffectiveLogDir = $UpdateParentDir
    }

    $LogSuffix = $LogTimestampBase
    $SuffixSeq = 0
    while ($true) {
        $CandidateLog = Join-Path -Path $EffectiveLogDir -ChildPath ("UpdateLog_{0}.txt" -f $LogSuffix)
        $CandidateManifest = Join-Path -Path $EffectiveLogDir -ChildPath ("UpdateManifest_{0}.json" -f $LogSuffix)
        $CandidateReverted = Join-Path -Path $EffectiveLogDir -ChildPath ("UpdateManifest_{0}.reverted.json" -f $LogSuffix)
        if ((-not (Test-Path -LiteralPath $CandidateLog)) -and
            (-not (Test-Path -LiteralPath $CandidateManifest)) -and
            (-not (Test-Path -LiteralPath $CandidateReverted))) {
            $LogFilePath = $CandidateLog
            $ManifestFilePath = $CandidateManifest
            break
        }
        $SuffixSeq++
        $LogSuffix = "{0}_{1:D3}" -f $LogTimestampBase, $SuffixSeq
    }

    $Utf8BomEncoding = New-Object System.Text.UTF8Encoding($true)

    $HeaderText = @(
        "================================================================================"
        "  PRODUCTION FILE UPDATER - EXECUTION LOG"
        "================================================================================"
        "  Thời gian bắt đầu : $($StartTime.ToString('yyyy-MM-dd HH:mm:ss'))"
        "  Máy chủ (Server)  : $env:COMPUTERNAME"
        "  Người chạy (User) : $env:USERNAME"
        "  PowerShell Ver    : $($PSVersionTable.PSVersion)"
        "  Chế độ (Mode)     : $ModeLabel"
        "  UpdateRoot        : $ResolvedUpdate"
        "  TargetRoot        : $ResolvedTarget"
        "  File quét được    : $TotalFiles file hợp lệ (Bỏ qua $SkippedJunkCount file rác)"
        "================================================================================"
        ""
    ) -join [Environment]::NewLine

    [System.IO.File]::WriteAllText($LogFilePath, $HeaderText + [Environment]::NewLine, $Utf8BomEncoding)
    if (-not $Quiet) {
        Write-Host $HeaderText -ForegroundColor Cyan
    }

    $UpdatedCount = 0
    $NewFileCount = 0
    $ErrorCount = 0
    $SequenceNumber = 0
    $ManifestItems = New-Object System.Collections.Generic.List[object]
    $DryRunPreviewLines = New-Object System.Collections.Generic.List[string]

    # ==========================================================================
    # KHỐI 4: LOGIC XỬ LÝ CỐT LÕI (CORE WORKFLOW)
    # ==========================================================================

    try {
        if ($SkippedReparseCount -gt 0) {
            Write-LogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'INFO' -Message "Đã tự động bỏ qua $SkippedReparseCount thư mục liên kết (Junction/Symlink) để tránh vòng lặp." -Quiet:$Quiet
        }

        if ($SkippedJunkCount -gt 0) {
            Write-LogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'INFO' -Message "Đã tự động bỏ qua $SkippedJunkCount file rác hệ thống (Thumbs.db, desktop.ini, .DS_Store)." -Quiet:$Quiet
        }

        if ($TotalFiles -eq 0) {
            Write-LogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'INFO' -Message "Không có file nào cần xử lý trong '$ResolvedUpdate'." -Quiet:$Quiet
        }

        foreach ($SourceFile in $SourceFiles) {
            $RelativePath = $SourceFile.FullName.Substring($UpdateWithSep.Length)
            $TargetFile = Join-Path -Path $ResolvedTarget -ChildPath $RelativePath

            try {
                if (Test-Path -LiteralPath $TargetFile -PathType Container) {
                    throw "Đường dẫn đích hiện đang là một thư mục, không thể ghi đè file: '$TargetFile'"
                }

                $TargetExists = Test-Path -LiteralPath $TargetFile -PathType Leaf

                if ($TargetExists) {
                    # ----------------------------------------------------------
                    # TRƯỜNG HỢP A: $TargetFile ĐÃ TỒN TẠI (Cập nhật file cũ)
                    # ----------------------------------------------------------
                    $BackupFile = Get-SafeBackupPath -TargetFilePath $TargetFile -SessionTimestamp $SessionTimestamp
                    $OriginalItem = Get-Item -LiteralPath $TargetFile -Force -ErrorAction Stop
                    $OriginalLength = $OriginalItem.Length
                    $OriginalLastWriteUtc = $OriginalItem.LastWriteTimeUtc

                    if ($DryRun) {
                        $srcStream = [System.IO.File]::Open($SourceFile.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                        $srcStream.Dispose()
                        Test-PathAccessReadable -Path $TargetFile -IsDirectory $false

                        Write-LogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'DRY-RUN' -Message "Dự kiến Backup '$TargetFile' ($OriginalLength bytes) -> '$BackupFile' và ghi đè từ '$($SourceFile.FullName)'." -Quiet:$Quiet
                        $DryRunPreviewLines.Add(("  [UPD] {0}  (bk -> {1})" -f $RelativePath, [System.IO.Path]::GetFileName($BackupFile)))
                        $UpdatedCount++
                    }
                    else {
                        $backupCreated = $false
                        $overwriteAttempted = $false

                        try {
                            # Bước 1: Backup trước (giữ nguyên thuộc tính & timestamp gốc)
                            Copy-FileSafe -SourcePath $TargetFile -DestinationPath $BackupFile -PreserveMetadata
                            $backupCreated = $true

                            # Bước 2: Verify Backup (tồn tại vật lý & khớp kích thước byte)
                            if (-not (Test-Path -LiteralPath $BackupFile -PathType Leaf)) {
                                throw "Verify Backup thất bại: Không tìm thấy file backup '$BackupFile' sau khi copy."
                            }
                            $BackupItem = Get-Item -LiteralPath $BackupFile -Force -ErrorAction Stop
                            if ($BackupItem.Length -ne $OriginalLength) {
                                throw "Verify Backup thất bại: Kích thước backup ($($BackupItem.Length) bytes) không khớp file gốc ($OriginalLength bytes)."
                            }

                            Write-LogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'BACKUP' -Message "'$TargetFile' -> '$BackupFile' ($OriginalLength bytes, verified)" -Quiet:$Quiet

                            # Bước 3: Ghi đè file mới sau khi backup đã an toàn
                            $overwriteAttempted = $true
                            Copy-FileSafe -SourcePath $SourceFile.FullName -DestinationPath $TargetFile

                            # Bước 4: Verify file đích sau khi ghi đè
                            $UpdatedItem = Get-Item -LiteralPath $TargetFile -Force -ErrorAction Stop
                            if ($UpdatedItem.Length -ne $SourceFile.Length) {
                                throw "Verify sau ghi đè thất bại: Kích thước '$TargetFile' ($($UpdatedItem.Length) bytes) không khớp file nguồn ($($SourceFile.Length) bytes)."
                            }
                        }
                        catch {
                            if (-not $overwriteAttempted) {
                                if (Test-Path -LiteralPath $BackupFile -PathType Leaf) {
                                    try { Remove-FileSafe -Path $BackupFile } catch {}
                                }
                            }
                            elseif ($backupCreated -and (Test-Path -LiteralPath $BackupFile -PathType Leaf)) {
                                $targetIntact = $false
                                if (Test-Path -LiteralPath $TargetFile -PathType Leaf) {
                                    try {
                                        $currTarget = Get-Item -LiteralPath $TargetFile -Force -ErrorAction Stop
                                        if (($currTarget.Length -eq $OriginalLength) -and ($currTarget.LastWriteTimeUtc -eq $OriginalLastWriteUtc)) {
                                            $targetIntact = $true
                                        }
                                    }
                                    catch {}
                                }

                                if ($targetIntact) {
                                    try {
                                        Remove-FileSafe -Path $BackupFile
                                        Write-LogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'INFO' -Message "File đích '$TargetFile' còn nguyên vẹn sau lỗi ghi đè; đã tự động dọn bản backup dư thừa '$BackupFile'." -Quiet:$Quiet
                                    }
                                    catch {}
                                }
                                else {
                                    try {
                                        Copy-FileSafe -SourcePath $BackupFile -DestinationPath $TargetFile -PreserveMetadata
                                        Write-LogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'INFO' -Message "Đã tự động khôi phục khẩn cấp '$TargetFile' từ '$BackupFile' sau khi ghi đè thất bại." -Quiet:$Quiet
                                    }
                                    catch {}
                                }
                            }
                            throw
                        }

                        Write-LogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'UPDATED' -Message "'$TargetFile' <- '$($SourceFile.FullName)' ($($SourceFile.Length) bytes)" -Quiet:$Quiet

                        $UpdatedCount++
                        $SequenceNumber++
                        $ManifestItems.Add((New-Object PSObject -Property @{
                            Order              = $SequenceNumber
                            Action             = 'UPDATED'
                            RelativePath       = $RelativePath
                            TargetFile         = $TargetFile
                            BackupFile         = $BackupFile
                            OriginalLength     = $OriginalLength
                            UpdatedLength      = $SourceFile.Length
                            CreatedDirectories = @()
                            Reverted           = $false
                            Timestamp          = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
                        }))
                    }
                }
                else {
                    # ----------------------------------------------------------
                    # TRƯỜNG HỢP B: $TargetFile CHƯA TỒN TẠI (Thêm file mới)
                    # ----------------------------------------------------------
                    $TargetDir = [System.IO.Path]::GetDirectoryName($TargetFile)
                    $MissingDirs = Get-MissingAncestorDirectories -TargetDirectory $TargetDir -TargetRootNormalized $ResolvedTarget

                    if ($DryRun) {
                        $srcStream = [System.IO.File]::Open($SourceFile.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                        $srcStream.Dispose()
                        $CheckedAncestor = Test-DirectoryWritableDryRun -PathToCheck $TargetDir -TargetRootNormalized $ResolvedTarget

                        $dirNote = if (@($MissingDirs).Count -gt 0) { " (sẽ tạo $(@($MissingDirs).Count) thư mục mới, thư mục gốc hiện có: '$CheckedAncestor')" } else { '' }
                        Write-LogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'DRY-RUN' -Message "Dự kiến thêm file mới '$TargetFile' <- '$($SourceFile.FullName)'$dirNote." -Quiet:$Quiet
                        $DryRunPreviewLines.Add(("  [NEW] {0}" -f $RelativePath))
                        $NewFileCount++
                    }
                    else {
                        if (-not (Test-Path -LiteralPath $TargetDir -PathType Container)) {
                            [void][System.IO.Directory]::CreateDirectory($TargetDir)
                        }

                        Copy-FileSafe -SourcePath $SourceFile.FullName -DestinationPath $TargetFile
                        $AddedItem = Get-Item -LiteralPath $TargetFile -Force -ErrorAction Stop
                        if ($AddedItem.Length -ne $SourceFile.Length) {
                            throw "Verify file mới thất bại: Kích thước '$TargetFile' ($($AddedItem.Length) bytes) không khớp file nguồn ($($SourceFile.Length) bytes)."
                        }

                        Write-LogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'NEW_FILE' -Message "'$TargetFile' <- '$($SourceFile.FullName)' ($($SourceFile.Length) bytes)" -Quiet:$Quiet

                        $NewFileCount++
                        $SequenceNumber++
                        $ManifestItems.Add((New-Object PSObject -Property @{
                            Order              = $SequenceNumber
                            Action             = 'NEW_FILE'
                            RelativePath       = $RelativePath
                            TargetFile         = $TargetFile
                            BackupFile         = $null
                            OriginalLength     = $null
                            UpdatedLength      = $SourceFile.Length
                            CreatedDirectories = @($MissingDirs)
                            Reverted           = $false
                            Timestamp          = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
                        }))
                    }
                }
            }
            catch {
                $ErrorCount++
                $errMsg = $_.Exception.Message
                Write-LogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'ERROR' -Message "File '$($SourceFile.FullName)' -> '$TargetFile' | Lỗi: $errMsg"
            }
        }
    }
    finally {
        # ======================================================================
        # KHỐI 5: XUẤT TRANSACTION MANIFEST & GHI FOOTER TỔNG KẾT
        # ======================================================================
        $ManifestWritten = $false
        if ((-not $DryRun) -and ($ManifestItems.Count -gt 0)) {
            try {
                $ManifestPayload = New-Object PSObject -Property @{
                    SchemaVersion    = '1.0'
                    SessionTimestamp = $SessionTimestamp
                    CreatedAtUtc     = (Get-Date).ToUniversalTime().ToString('o')
                    CreatedAtLocal   = $StartTime.ToString('yyyy-MM-dd HH:mm:ss')
                    Server           = $env:COMPUTERNAME
                    User             = $env:USERNAME
                    TargetRoot       = $ResolvedTarget
                    UpdateRoot       = $ResolvedUpdate
                    LogFile          = $LogFilePath
                    Items            = @($ManifestItems.ToArray())
                }
                $ManifestJson = ConvertTo-JsonCompat -InputObject $ManifestPayload
                [System.IO.File]::WriteAllText($ManifestFilePath, $ManifestJson + [Environment]::NewLine, $Utf8BomEncoding)
                $ManifestWritten = $true
            }
            catch {
                $ErrorCount++
                Write-LogLine -LogPath $LogFilePath -Encoding $Utf8BomEncoding -Tag 'ERROR' -Message "Không thể xuất file Transaction Manifest '$ManifestFilePath': $($_.Exception.Message)"
            }
        }

        if ((-not $DryRun) -and (-not [string]::IsNullOrEmpty($HistoryIndexPath)) -and (($UpdatedCount -gt 0) -or ($NewFileCount -gt 0) -or ($ErrorCount -gt 0))) {
            try {
                $relLogFile = "{0}\{1}" -f $MonthFolderName, [System.IO.Path]::GetFileName($LogFilePath)
                $historyLine = "{0} | UPDATE | {1} files ({2} upd, {3} new, {4} err) | {5}" -f $StartTime.ToString('yyyy-MM-dd HH:mm:ss'), $TotalFiles, $UpdatedCount, $NewFileCount, $ErrorCount, $relLogFile
                [System.IO.File]::AppendAllText($HistoryIndexPath, $historyLine + [Environment]::NewLine, $Utf8BomEncoding)
            }
            catch {}
        }

        $EndTime = Get-Date
        $ManifestDisplay = if ($ManifestWritten) { $ManifestFilePath } else { '(Không tạo - DRY-RUN hoặc chưa có thay đổi LIVE)' }

        $FooterText = @(
            ""
            "================================================================================"
            "  BẢNG TỔNG KẾT (SUMMARY)"
            "================================================================================"
            "  Thời gian kết thúc          : $($EndTime.ToString('yyyy-MM-dd HH:mm:ss'))"
            "  Tổng số file quét được      : $TotalFiles"
            "  Số file Backup & Update     : $UpdatedCount"
            "  Số file thêm mới thành công : $NewFileCount"
            "  Số file bị lỗi (ErrorCount) : $ErrorCount"
            "  File Log                    : $LogFilePath"
            "  File Manifest (cho Revert)  : $ManifestDisplay"
            "================================================================================"
        ) -join [Environment]::NewLine

        [System.IO.File]::AppendAllText($LogFilePath, $FooterText + [Environment]::NewLine, $Utf8BomEncoding)
        if ($Quiet) {
            if ($DryRun) {
                Write-Host ("[DRY-RUN] Target: {0}" -f $ResolvedTarget)
                Write-Host ("Files: {0} (Update: {1}, New: {2}, Errors: {3})" -f $TotalFiles, $UpdatedCount, $NewFileCount, $ErrorCount)
                $maxPreview = 20
                $shown = 0
                foreach ($pvLine in $DryRunPreviewLines) {
                    if ($shown -ge $maxPreview) { break }
                    Write-Host $pvLine
                    $shown++
                }
                if ($DryRunPreviewLines.Count -gt $maxPreview) {
                    Write-Host ("  ... (+{0} more files)" -f ($DryRunPreviewLines.Count - $maxPreview))
                }
            }
            else {
                Write-Host ("[DONE] Updated: {0} | New: {1} | Errors: {2}" -f $UpdatedCount, $NewFileCount, $ErrorCount)
            }
        }
        else {
            Write-Host $FooterText -ForegroundColor Cyan
        }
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
