<#
.SYNOPSIS
    Bộ kiểm thử tự động (30 kịch bản) cho Deploy-Update.ps1, Revert-Update.ps1, Run-Update.bat và Run-Revert.bat.
.DESCRIPTION
    Tạo môi trường thư mục giả lập cô lập trong $env:TEMP, chạy kiểm thử toàn diện
    tất cả quy tắc Pre-flight, Dry-Run, Update, Backup Verify, Collision Handling,
    Error Isolation khi file bị khóa (Exclusive & IIS FileShare::Read), Multi-level / Fallback / Resumable Revert,
    ký tự đặc biệt [ ], thuộc tính ReadOnly, file 0-byte, binary SHA-256, Mutex tương tranh,
    Directory Junction, đường dẫn hệ thống và tương thích đa phiên bản PowerShell.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\Test-UpdateScript.ps1"
#>

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Path $MyInvocation.MyCommand.Path -Parent
$DeployScript = Join-Path -Path $ScriptDir -ChildPath 'Deploy-Update.ps1'
$RevertScript = Join-Path -Path $ScriptDir -ChildPath 'Revert-Update.ps1'

if (-not (Test-Path -LiteralPath $DeployScript -PathType Leaf)) {
    throw "Không tìm thấy Deploy-Update.ps1 tại '$DeployScript'"
}
if (-not (Test-Path -LiteralPath $RevertScript -PathType Leaf)) {
    throw "Không tìm thấy Revert-Update.ps1 tại '$RevertScript'"
}

$TestRunId = Get-Date -Format 'yyyyMMdd_HHmmss'
$TestRoot = Join-Path -Path $env:TEMP -ChildPath ("FastUpdaterTest_{0}" -f $TestRunId)
$null = New-Item -Path $TestRoot -ItemType Directory -Force

$Script:PassCount = 0
$Script:FailCount = 0

function Assert-Condition {
    param(
        [Parameter(Mandatory = $true)][bool]$Condition,
        [Parameter(Mandatory = $true)][string]$TestName,
        [Parameter(Mandatory = $false)][string]$Detail = ''
    )

    if ($Condition) {
        $Script:PassCount++
        Write-Host ("[PASS] {0}" -f $TestName) -ForegroundColor Green
    }
    else {
        $Script:FailCount++
        $msg = if ([string]::IsNullOrEmpty($Detail)) { $TestName } else { "$TestName | Chi tiết: $Detail" }
        Write-Host ("[FAIL] {0}" -f $msg) -ForegroundColor Red
    }
}

function Assert-Utf8WithBom {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string]$TestName
    )

    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        Assert-Condition -Condition $false -TestName $TestName -Detail "Không tìm thấy file '$FilePath'"
        return
    }
    $bytes = [System.IO.File]::ReadAllBytes($FilePath)
    $hasBom = ($bytes.Length -ge 3) -and ($bytes[0] -eq 0xEF) -and ($bytes[1] -eq 0xBB) -and ($bytes[2] -eq 0xBF)
    Assert-Condition -Condition $hasBom -TestName $TestName -Detail "3 byte đầu thực tế: $(if ($bytes.Length -ge 3) { '{0:X2} {1:X2} {2:X2}' -f $bytes[0], $bytes[1], $bytes[2] } else { 'quá ngắn' })"
}

function Invoke-ScriptChildProcess {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $false)][string]$StdinLine = $null
    )

    $escapedArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $ScriptPath)) + $Arguments
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = ($escapedArgs -join ' ')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true

    [Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $null = $proc.Start()

    if ($null -ne $StdinLine) {
        $proc.StandardInput.WriteLine($StdinLine)
    }
    $proc.StandardInput.Close()

    $stdOutTask = $proc.StandardOutput.ReadToEndAsync()
    $stdErrTask = $proc.StandardError.ReadToEndAsync()
    $proc.WaitForExit()

    return [PSCustomObject]@{
        ExitCode = $proc.ExitCode
        StdOut   = $stdOutTask.Result
        StdErr   = $stdErrTask.Result
    }
}

function Write-TestFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Content
    )
    $parent = [System.IO.Path]::GetDirectoryName($Path)
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        [void][System.IO.Directory]::CreateDirectory($parent)
    }
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}

function New-IsolatedSandbox {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $false)][string]$TargetDirName = 'Target',
        [Parameter(Mandatory = $false)][string]$UpdateDirName = 'Update'
    )
    $root = Join-Path -Path $TestRoot -ChildPath $Name
    $target = Join-Path -Path $root -ChildPath $TargetDirName
    $update = Join-Path -Path $root -ChildPath $UpdateDirName
    [void][System.IO.Directory]::CreateDirectory($target)
    [void][System.IO.Directory]::CreateDirectory($update)
    return [PSCustomObject]@{
        Root   = $root
        Target = $target
        Update = $update
    }
}

function Get-FileSha256Hex {
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash) -replace '-', '')
    }
    finally {
        $sha.Dispose()
    }
}

function Invoke-BatchFile {
    param(
        [Parameter(Mandatory = $true)][string]$BatPath
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'cmd.exe'
    $psi.Arguments = '/c ""' + $BatPath + '""'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true

    [Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $null = $proc.Start()

    $proc.StandardInput.WriteLine('')
    $proc.StandardInput.Close()

    $stdOutTask = $proc.StandardOutput.ReadToEndAsync()
    $stdErrTask = $proc.StandardError.ReadToEndAsync()
    $proc.WaitForExit()

    return [PSCustomObject]@{
        ExitCode = $proc.ExitCode
        StdOut   = $stdOutTask.Result
        StdErr   = $stdErrTask.Result
    }
}

Write-Host ""
Write-Host "================================================================================" -ForegroundColor Cyan
Write-Host "  BẮT ĐẦU KIỂM THỬ TỰ ĐỘNG (30 KỊCH BẢN) - SANDBOX: $TestRoot" -ForegroundColor Cyan
Write-Host "================================================================================" -ForegroundColor Cyan

try {
    # Thiết lập cây thư mục giả lập chính: App_Data (TargetRoot) & App_Data2 (UpdateRoot)
    $MainTarget = Join-Path -Path $TestRoot -ChildPath 'App_Data'
    $MainUpdate = Join-Path -Path $TestRoot -ChildPath 'App_Data2'
    $NestedInTarget = Join-Path -Path $MainTarget -ChildPath 'NestedUpdate'
    $NestedInUpdate = Join-Path -Path $MainUpdate -ChildPath 'NestedTarget'

    $null = New-Item -Path $MainTarget -ItemType Directory -Force
    $null = New-Item -Path $MainUpdate -ItemType Directory -Force
    $null = New-Item -Path $NestedInTarget -ItemType Directory -Force
    $null = New-Item -Path $NestedInUpdate -ItemType Directory -Force

    # Seed dữ liệu ban đầu (v1)
    $OrigFcnacContent = "FCNAC_ORIGINAL_V1_DATA_0123456789"
    $OrigReadmeContent = "README_ORIGINAL_V1_CONTENT"
    $OrigNestedExisting = "EXISTING_SUB_V1"

    Write-TestFile -Path (Join-Path $MainTarget 'fcnac.f') -Content $OrigFcnacContent
    Write-TestFile -Path (Join-Path $MainTarget 'README') -Content $OrigReadmeContent
    Write-TestFile -Path (Join-Path $MainTarget 'Modules\existing.config') -Content $OrigNestedExisting

    # Seed dữ liệu cập nhật lần 1 (v2)
    $V2FcnacContent = "FCNAC_UPDATED_V2_PRODUCTION_PAYLOAD_ABCDE"
    $V2ReadmeContent = "README_UPDATED_V2_NEW_DOC"
    $V2NewReportContent = "MRT_REPORT_TEMPLATE_V2_NEW_FILE"
    $V2NestedExisting = "EXISTING_SUB_V2_UPDATED"

    Write-TestFile -Path (Join-Path $MainUpdate 'fcnac.f') -Content $V2FcnacContent
    Write-TestFile -Path (Join-Path $MainUpdate 'README') -Content $V2ReadmeContent
    Write-TestFile -Path (Join-Path $MainUpdate 'Modules\existing.config') -Content $V2NestedExisting
    Write-TestFile -Path (Join-Path $MainUpdate 'SubFolder\Deep\new_report.mrt') -Content $V2NewReportContent

    # File rác hệ thống
    Write-TestFile -Path (Join-Path $MainUpdate 'Thumbs.db') -Content "junk_thumbs"
    Write-TestFile -Path (Join-Path $MainUpdate 'desktop.ini') -Content "junk_desktop"
    Write-TestFile -Path (Join-Path $MainUpdate 'SubFolder\.DS_Store') -Content "junk_dsstore"

    # ==========================================================================
    # KỊCH BẢN 1: PRE-FLIGHT CHECKS
    # ==========================================================================
    $r1a = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$(Join-Path $TestRoot 'NotExistTarget')`"", '-UpdateRoot', "`"$MainUpdate`"", '-DryRun')
    Assert-Condition -Condition ($r1a.ExitCode -ne 0) -TestName "S1a: Chặn TargetRoot không tồn tại" -Detail "ExitCode=$($r1a.ExitCode)"

    $r1b = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$MainTarget`"", '-UpdateRoot', "`"$(Join-Path $TestRoot 'NotExistUpdate')`"", '-DryRun')
    Assert-Condition -Condition ($r1b.ExitCode -ne 0) -TestName "S1b: Chặn UpdateRoot không tồn tại" -Detail "ExitCode=$($r1b.ExitCode)"

    $r1c = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$MainTarget`"", '-UpdateRoot', "`"$MainTarget`"", '-DryRun')
    Assert-Condition -Condition ($r1c.ExitCode -ne 0) -TestName "S1c: Chặn TargetRoot và UpdateRoot trùng nhau" -Detail "ExitCode=$($r1c.ExitCode)"

    $r1d = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$MainTarget`"", '-UpdateRoot', "`"$NestedInTarget`"", '-DryRun')
    Assert-Condition -Condition ($r1d.ExitCode -ne 0) -TestName "S1d: Chặn UpdateRoot nằm bên trong TargetRoot" -Detail "ExitCode=$($r1d.ExitCode)"

    $r1e = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$NestedInUpdate`"", '-UpdateRoot', "`"$MainUpdate`"", '-DryRun')
    Assert-Condition -Condition ($r1e.ExitCode -ne 0) -TestName "S1e: Chặn TargetRoot nằm bên trong UpdateRoot" -Detail "ExitCode=$($r1e.ExitCode)"

    # Xóa thư mục phụ đã tạo ở bước lồng nhau để không làm nhiễu bước tiếp theo
    Remove-Item -LiteralPath $NestedInTarget -Recurse -Force
    Remove-Item -LiteralPath $NestedInUpdate -Recurse -Force

    $r1g = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$MainTarget`"", '-UpdateRoot', "`"$MainTarget`"", '-DryRun')
    Assert-Condition -Condition ($r1g.ExitCode -ne 0) -TestName "S1g: Revert-Update chặn đường dẫn trùng nhau" -Detail "ExitCode=$($r1g.ExitCode)"

    # ==========================================================================
    # KỊCH BẢN 2: INTERACTIVE GUARD (NHẬP SAI 'YES' PHẢI HỦY AN TOÀN)
    # ==========================================================================
    $r2a = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$MainTarget`"", '-UpdateRoot', "`"$MainUpdate`"") -StdinLine 'no'
    Assert-Condition -Condition ($r2a.ExitCode -eq 2) -TestName "S2a: Interactive Guard từ chối 'no' (ExitCode=2)" -Detail "ExitCode=$($r2a.ExitCode)"

    $r2b = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$MainTarget`"", '-UpdateRoot', "`"$MainUpdate`"") -StdinLine 'yes'
    Assert-Condition -Condition ($r2b.ExitCode -eq 2) -TestName "S2b: Interactive Guard phân biệt chữ hoa/thường với 'yes' (ExitCode=2)" -Detail "ExitCode=$($r2b.ExitCode)"

    # ==========================================================================
    # KỊCH BẢN 3: CHẠY THỬ -DRYRUN (APP_DATA VS APP_DATA2 CÙNG TIỀN TỐ)
    # ==========================================================================
    $r3 = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$MainTarget`"", '-UpdateRoot', "`"$MainUpdate`"", '-DryRun')
    Assert-Condition -Condition ($r3.ExitCode -eq 0) -TestName "S3a: Dry-Run chạy thành công với thư mục cùng tiền tố App_Data vs App_Data2" -Detail "ExitCode=$($r3.ExitCode) | Err=$($r3.StdErr)"

    $dryFcnac = [System.IO.File]::ReadAllText((Join-Path $MainTarget 'fcnac.f'))
    $dryNewExists = Test-Path -LiteralPath (Join-Path $MainTarget 'SubFolder\Deep\new_report.mrt')
    $dryBackups = @(Get-ChildItem -LiteralPath $MainTarget -Filter '*_bk_*' -Recurse -Force)
    $dryManifests = @(Get-ChildItem -LiteralPath $TestRoot -Filter 'UpdateManifest_*.json' -File)
    $dryLogs = @(Get-ChildItem -LiteralPath $TestRoot -Filter 'UpdateLog_*.txt' -File | Sort-Object LastWriteTimeUtc -Descending)

    Assert-Condition -Condition (($dryFcnac -eq $OrigFcnacContent) -and (-not $dryNewExists) -and ($dryBackups.Count -eq 0) -and ($dryManifests.Count -eq 0)) `
        -TestName "S3b: Dry-Run tuyệt đối không sửa/tạo file trên TargetRoot hoặc tạo Manifest"
    Assert-Condition -Condition ($dryLogs.Count -ge 1) -TestName "S3c: File UpdateLog nằm tại thư mục cha của UpdateRoot"
    if ($dryLogs.Count -ge 1) {
        Assert-Utf8WithBom -FilePath $dryLogs[0].FullName -TestName "S3d: File UpdateLog chuẩn UTF-8 with BOM"
        $dryLogContent = [System.IO.File]::ReadAllText($dryLogs[0].FullName, [System.Text.Encoding]::UTF8)
        Assert-Condition -Condition ($dryLogContent -match '\[DRY-RUN\]') -TestName "S3e: Log Dry-Run chứa tag [DRY-RUN]"
    }

    # ==========================================================================
    # KỊCH BẢN 4, 5, 6, 7: CHẠY LIVE LẦN 1 (UPDATE, KHÔNG ĐUÔI, FILE MỚI, LỌC RÁC)
    # ==========================================================================
    $origFcnacBytes = (Get-Item -LiteralPath (Join-Path $MainTarget 'fcnac.f')).Length
    $origReadmeBytes = (Get-Item -LiteralPath (Join-Path $MainTarget 'README')).Length

    $r4 = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$MainTarget`"", '-UpdateRoot', "`"$MainUpdate`"") -StdinLine 'YES'
    Assert-Condition -Condition ($r4.ExitCode -eq 0) -TestName "S4-7: LIVE Update lần 1 kết thúc với ExitCode=0" -Detail "ExitCode=$($r4.ExitCode) | StdOut=$($r4.StdOut)"

    # Kịch bản 4: File trùng tên có đuôi (fcnac.f)
    $run1FcnacBackups = @(Get-ChildItem -LiteralPath $MainTarget -Filter 'fcnac_bk_*.f' -File)
    $actualV2Fcnac = [System.IO.File]::ReadAllText((Join-Path $MainTarget 'fcnac.f'))
    Assert-Condition -Condition (($run1FcnacBackups.Count -eq 1) -and ($run1FcnacBackups[0].Length -eq $origFcnacBytes) -and ($actualV2Fcnac -eq $V2FcnacContent)) `
        -TestName "S4: Backup fcnac_bk_*.f khớp kích thước gốc & ghi đè fcnac.f thành công"

    # Kịch bản 5: File không đuôi (README)
    $run1ReadmeBackups = @(Get-ChildItem -LiteralPath $MainTarget -Filter 'README_bk_*' -File)
    $actualV2Readme = [System.IO.File]::ReadAllText((Join-Path $MainTarget 'README'))
    Assert-Condition -Condition (($run1ReadmeBackups.Count -eq 1) -and ($run1ReadmeBackups[0].Length -eq $origReadmeBytes) -and ($actualV2Readme -eq $V2ReadmeContent)) `
        -TestName "S5: Backup file không đuôi README_bk_* khớp kích thước gốc & ghi đè README thành công"

    # Kịch bản 6: File mới ở thư mục con chưa có (SubFolder\Deep\new_report.mrt)
    $newReportPath = Join-Path $MainTarget 'SubFolder\Deep\new_report.mrt'
    $newReportOk = (Test-Path -LiteralPath $newReportPath -PathType Leaf) -and ([System.IO.File]::ReadAllText($newReportPath) -eq $V2NewReportContent)
    Assert-Condition -Condition $newReportOk -TestName "S6: Tự động tạo thư mục con và copy file mới SubFolder\Deep\new_report.mrt"

    # Kịch bản 7: Bỏ qua file rác hệ thống
    $junkCopied = (Test-Path -LiteralPath (Join-Path $MainTarget 'Thumbs.db')) -or
                  (Test-Path -LiteralPath (Join-Path $MainTarget 'desktop.ini')) -or
                  (Test-Path -LiteralPath (Join-Path $MainTarget 'SubFolder\.DS_Store'))
    Assert-Condition -Condition (-not $junkCopied) -TestName "S7: Bỏ qua hoàn toàn Thumbs.db, desktop.ini, .DS_Store"

    # Ghi nhận tên & nội dung bản backup lần 1 để đối chiếu sau lần chạy 2
    $Run1BackupPath = if ($run1FcnacBackups.Count -ge 1) { $run1FcnacBackups[0].FullName } else { '' }
    $Run1BackupContent = if (-not [string]::IsNullOrEmpty($Run1BackupPath)) { [System.IO.File]::ReadAllText($Run1BackupPath) } else { '' }

    # ==========================================================================
    # KỊCH BẢN 8: CHỐNG TRÙNG TÊN BACKUP (CHẠY LIVE LẦN 2 TRONG CÙNG 1 PHÚT)
    # ==========================================================================
    $V3FcnacContent = "FCNAC_UPDATED_V3_SECOND_DEPLOY_999999"
    $V3ReadmeContent = "README_UPDATED_V3_SECOND_DEPLOY"
    $V3NewReportContent = "MRT_REPORT_TEMPLATE_V3_UPDATED"

    Write-TestFile -Path (Join-Path $MainUpdate 'fcnac.f') -Content $V3FcnacContent
    Write-TestFile -Path (Join-Path $MainUpdate 'README') -Content $V3ReadmeContent
    Write-TestFile -Path (Join-Path $MainUpdate 'SubFolder\Deep\new_report.mrt') -Content $V3NewReportContent

    $r8 = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$MainTarget`"", '-UpdateRoot', "`"$MainUpdate`"") -StdinLine 'YES'
    Assert-Condition -Condition ($r8.ExitCode -eq 0) -TestName "S8a: LIVE Update lần 2 thành công (ExitCode=0)" -Detail "ExitCode=$($r8.ExitCode)"

    $allFcnacBackupsAfterRun2 = @(Get-ChildItem -LiteralPath $MainTarget -Filter 'fcnac_bk_*.f' -File)
    $run1BackupIntact = (Test-Path -LiteralPath $Run1BackupPath) -and ([System.IO.File]::ReadAllText($Run1BackupPath) -eq $Run1BackupContent)
    $allManifestsAfterRun2 = @(Get-ChildItem -LiteralPath $TestRoot -Filter 'UpdateManifest_*.json' -File | Where-Object { $_.Name -notlike '*.reverted.json' })
    $actualV3Fcnac = [System.IO.File]::ReadAllText((Join-Path $MainTarget 'fcnac.f'))

    Assert-Condition -Condition (($allFcnacBackupsAfterRun2.Count -eq 2) -and $run1BackupIntact -and ($actualV3Fcnac -eq $V3FcnacContent)) `
        -TestName "S8b: Chống trùng tên backup thành công (tạo 2 bản backup tách biệt, bản cũ nguyên vẹn)"
    Assert-Condition -Condition ($allManifestsAfterRun2.Count -eq 2) `
        -TestName "S8c: Tạo đủ 2 file UpdateManifest_*.json riêng biệt cho 2 lần chạy"

    # ==========================================================================
    # KỊCH BẢN 9: XỬ LÝ LỖI CÔ LẬP KHI FILE BỊ KHÓA (SANDBOX ĐỘC LẬP)
    # ==========================================================================
    $LockSandbox = Join-Path -Path $TestRoot -ChildPath 'Scenario9_Lock'
    $LockTarget = Join-Path -Path $LockSandbox -ChildPath 'Target'
    $LockUpdate = Join-Path -Path $LockSandbox -ChildPath 'Update'
    $null = New-Item -Path $LockTarget -ItemType Directory -Force
    $null = New-Item -Path $LockUpdate -ItemType Directory -Force

    Write-TestFile -Path (Join-Path $LockTarget 'locked_file.txt') -Content 'LOCKED_ORIGINAL_CONTENT'
    Write-TestFile -Path (Join-Path $LockTarget 'unlocked_file.txt') -Content 'UNLOCKED_ORIGINAL_CONTENT'
    Write-TestFile -Path (Join-Path $LockUpdate 'locked_file.txt') -Content 'LOCKED_NEW_CONTENT'
    Write-TestFile -Path (Join-Path $LockUpdate 'unlocked_file.txt') -Content 'UNLOCKED_NEW_CONTENT'

    $lockStream = [System.IO.File]::Open((Join-Path $LockTarget 'locked_file.txt'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    try {
        $r9 = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$LockTarget`"", '-UpdateRoot', "`"$LockUpdate`"") -StdinLine 'YES'
    }
    finally {
        $lockStream.Close()
        $lockStream.Dispose()
    }

    $lockedAfter = [System.IO.File]::ReadAllText((Join-Path $LockTarget 'locked_file.txt'))
    $unlockedAfter = [System.IO.File]::ReadAllText((Join-Path $LockTarget 'unlocked_file.txt'))
    $lockLogs = @(Get-ChildItem -LiteralPath $LockSandbox -Filter 'UpdateLog_*.txt' -File | Sort-Object LastWriteTimeUtc -Descending)
    $lockLogText = if ($lockLogs.Count -gt 0) { [System.IO.File]::ReadAllText($lockLogs[0].FullName, [System.Text.Encoding]::UTF8) } else { '' }

    Assert-Condition -Condition ($r9.ExitCode -eq 3) -TestName "S9a: Trả về ExitCode=3 khi có file bị khóa" -Detail "ExitCode=$($r9.ExitCode)"
    Assert-Condition -Condition (($lockedAfter -eq 'LOCKED_ORIGINAL_CONTENT') -and ($unlockedAfter -eq 'UNLOCKED_NEW_CONTENT') -and ($lockLogText -match '\[ERROR\]')) `
        -TestName "S9b: Cô lập lỗi file khóa ([ERROR]), không làm sập script và vẫn cập nhật file còn lại"

    # ==========================================================================
    # KỊCH BẢN 10: REVERT -DRYRUN (KHÔNG ĐỤNG FILE THẬT, LOG UTF-8 BOM)
    # ==========================================================================
    $r10 = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$MainTarget`"", '-UpdateRoot', "`"$MainUpdate`"", '-DryRun')
    Assert-Condition -Condition ($r10.ExitCode -eq 0) -TestName "S10a: Revert -DryRun chạy thành công (ExitCode=0)" -Detail "ExitCode=$($r10.ExitCode) | Err=$($r10.StdErr)"

    $afterDryRevertFcnac = [System.IO.File]::ReadAllText((Join-Path $MainTarget 'fcnac.f'))
    $revertDryLogs = @(Get-ChildItem -LiteralPath $TestRoot -Filter 'RevertLog_*.txt' -File | Sort-Object LastWriteTimeUtc -Descending)
    $activeManifestsAfterDryRevert = @(Get-ChildItem -LiteralPath $TestRoot -Filter 'UpdateManifest_*.json' -File | Where-Object { $_.Name -notlike '*.reverted.json' })

    Assert-Condition -Condition (($afterDryRevertFcnac -eq $V3FcnacContent) -and ($activeManifestsAfterDryRevert.Count -eq 2)) `
        -TestName "S10b: Revert -DryRun không sửa dữ liệu và không đổi trạng thái Manifest"
    if ($revertDryLogs.Count -ge 1) {
        Assert-Utf8WithBom -FilePath $revertDryLogs[0].FullName -TestName "S10c: RevertLog chuẩn UTF-8 with BOM"
        $revDryText = [System.IO.File]::ReadAllText($revertDryLogs[0].FullName, [System.Text.Encoding]::UTF8)
        Assert-Condition -Condition ($revDryText -match '\[DRY-RUN\]') -TestName "S10d: RevertLog chứa tag [DRY-RUN]"
    }

    # ==========================================================================
    # KỊCH BẢN 11: MULTI-LEVEL LIVE REVERT QUA MANIFEST (LẦN 2 -> LẦN 1 -> GỐC)
    # ==========================================================================
    # Bước 11a: Revert phiên chạy 2 (v3 -> v2)
    $r11a = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$MainTarget`"", '-UpdateRoot', "`"$MainUpdate`"") -StdinLine 'YES'
    Assert-Condition -Condition ($r11a.ExitCode -eq 0) -TestName "S11a: Multi-level Revert bước 1 (về bản Update 1) thành công" -Detail "ExitCode=$($r11a.ExitCode) | Out=$($r11a.StdOut)"

    $afterRev1Fcnac = [System.IO.File]::ReadAllText((Join-Path $MainTarget 'fcnac.f'))
    $afterRev1Readme = [System.IO.File]::ReadAllText((Join-Path $MainTarget 'README'))
    $afterRev1Report = [System.IO.File]::ReadAllText((Join-Path $MainTarget 'SubFolder\Deep\new_report.mrt'))
    $fcnacBkAfterRev1 = @(Get-ChildItem -LiteralPath $MainTarget -Filter 'fcnac_bk_*.f' -File)
    $activeManifestsAfterRev1 = @(Get-ChildItem -LiteralPath $TestRoot -Filter 'UpdateManifest_*.json' -File | Where-Object { $_.Name -notlike '*.reverted.json' })
    $revertedManifestsAfterRev1 = @(Get-ChildItem -LiteralPath $TestRoot -Filter 'UpdateManifest_*.reverted.json' -File)

    Assert-Condition -Condition (($afterRev1Fcnac -eq $V2FcnacContent) -and ($afterRev1Readme -eq $V2ReadmeContent) -and ($afterRev1Report -eq $V2NewReportContent)) `
        -TestName "S11b: Nội dung fcnac.f, README, new_report.mrt lùi đúng về trạng thái sau lần Update 1 (v2)"
    Assert-Condition -Condition (($fcnacBkAfterRev1.Count -eq 1) -and ($activeManifestsAfterRev1.Count -eq 1) -and ($revertedManifestsAfterRev1.Count -eq 1)) `
        -TestName "S11c: Xóa bản backup lần 2, giữ bản backup lần 1 và đánh dấu Manifest 2 thành .reverted.json"

    # Bước 11b: Revert phiên chạy 1 (v2 -> trạng thái gốc v1 & xóa file/thư mục mới)
    $r11b = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$MainTarget`"", '-UpdateRoot', "`"$MainUpdate`"") -StdinLine 'YES'
    Assert-Condition -Condition ($r11b.ExitCode -eq 0) -TestName "S11d: Multi-level Revert bước 2 (về trạng thái gốc ban đầu) thành công" -Detail "ExitCode=$($r11b.ExitCode) | Out=$($r11b.StdOut)"

    $afterRev2Fcnac = [System.IO.File]::ReadAllText((Join-Path $MainTarget 'fcnac.f'))
    $afterRev2Readme = [System.IO.File]::ReadAllText((Join-Path $MainTarget 'README'))
    $afterRev2Nested = [System.IO.File]::ReadAllText((Join-Path $MainTarget 'Modules\existing.config'))
    $newFileStillExists = Test-Path -LiteralPath (Join-Path $MainTarget 'SubFolder\Deep\new_report.mrt')
    $deepDirStillExists = Test-Path -LiteralPath (Join-Path $MainTarget 'SubFolder\Deep')
    $subDirStillExists = Test-Path -LiteralPath (Join-Path $MainTarget 'SubFolder')
    $remainingBackups = @(Get-ChildItem -LiteralPath $MainTarget -Filter '*_bk_*' -Recurse -Force)
    $activeManifestsAfterRev2 = @(Get-ChildItem -LiteralPath $TestRoot -Filter 'UpdateManifest_*.json' -File | Where-Object { $_.Name -notlike '*.reverted.json' })

    Assert-Condition -Condition (($afterRev2Fcnac -eq $OrigFcnacContent) -and ($afterRev2Readme -eq $OrigReadmeContent) -and ($afterRev2Nested -eq $OrigNestedExisting)) `
        -TestName "S11e: Khôi phục chính xác toàn bộ file cũ về nội dung gốc v1 ban đầu"
    Assert-Condition -Condition ((-not $newFileStillExists) -and (-not $deepDirStillExists) -and (-not $subDirStillExists)) `
        -TestName "S11f: Xóa sạch file mới new_report.mrt cùng các thư mục rỗng phát sinh (SubFolder\Deep & SubFolder)"
    Assert-Condition -Condition (($remainingBackups.Count -eq 0) -and ($activeManifestsAfterRev2.Count -eq 0)) `
        -TestName "S11g: Dọn sạch toàn bộ file *_bk_* và đánh dấu hoàn tác xong tất cả Manifest"

    # ==========================================================================
    # KỊCH BẢN 12: FALLBACK TIMESTAMP REVERT KHI MẤT FILE MANIFEST
    # ==========================================================================
    $FbSandbox = Join-Path -Path $TestRoot -ChildPath 'Scenario12_Fallback'
    $FbTarget = Join-Path -Path $FbSandbox -ChildPath 'Target'
    $FbUpdate = Join-Path -Path $FbSandbox -ChildPath 'Update'
    $null = New-Item -Path $FbTarget -ItemType Directory -Force
    $null = New-Item -Path $FbUpdate -ItemType Directory -Force

    Write-TestFile -Path (Join-Path $FbTarget 'config.ini') -Content 'CONFIG_ORIG_V1'
    Write-TestFile -Path (Join-Path $FbTarget 'LICENSE') -Content 'LICENSE_ORIG_V1'
    Write-TestFile -Path (Join-Path $FbUpdate 'config.ini') -Content 'CONFIG_NEW_V2'
    Write-TestFile -Path (Join-Path $FbUpdate 'LICENSE') -Content 'LICENSE_NEW_V2'

    $r12Update = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$FbTarget`"", '-UpdateRoot', "`"$FbUpdate`"") -StdinLine 'YES'
    Assert-Condition -Condition ($r12Update.ExitCode -eq 0) -TestName "S12a: Update tạo dữ liệu test cho kịch bản Fallback thành công"

    # Xóa bỏ file Manifest JSON để giả lập sự cố mất Manifest
    Get-ChildItem -LiteralPath $FbSandbox -Filter 'UpdateManifest_*.json' -File | Remove-Item -Force
    $fbBackupSample = Get-ChildItem -LiteralPath $FbTarget -Filter 'config_bk_*.ini' -File | Select-Object -First 1
    $fbTimestamp = ''
    if ($null -ne $fbBackupSample -and ($fbBackupSample.Name -match '_bk_(\d{12})')) {
        $fbTimestamp = $Matches[1]
    }

    $r12Revert = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$FbTarget`"", '-UpdateRoot', "`"$FbUpdate`"", '-BackupTimestamp', $fbTimestamp) -StdinLine 'YES'
    Assert-Condition -Condition ($r12Revert.ExitCode -eq 0) -TestName "S12b: Fallback Timestamp Revert (-BackupTimestamp $fbTimestamp) thành công" -Detail "ExitCode=$($r12Revert.ExitCode) | Out=$($r12Revert.StdOut)"

    $fbConfigRestored = [System.IO.File]::ReadAllText((Join-Path $FbTarget 'config.ini'))
    $fbLicenseRestored = [System.IO.File]::ReadAllText((Join-Path $FbTarget 'LICENSE'))
    $fbBackupsRemaining = @(Get-ChildItem -LiteralPath $FbTarget -Filter '*_bk_*' -Recurse -Force)

    Assert-Condition -Condition (($fbConfigRestored -eq 'CONFIG_ORIG_V1') -and ($fbLicenseRestored -eq 'LICENSE_ORIG_V1') -and ($fbBackupsRemaining.Count -eq 0)) `
        -TestName "S12c: Khôi phục chính xác config.ini và LICENSE (không đuôi) khi không có Manifest"

    # ==========================================================================
    # KỊCH BẢN 13: KÝ TỰ ĐẶC BIỆT [ ], KHOẢNG TRẮNG, TIẾNG VIỆT, DOT-FILE, MULTI-DOT
    # ==========================================================================
    $s13 = New-IsolatedSandbox -Name 'Scenario13_SpecialChars'
    $s13BracketFile = 'Báo cáo [2026] (Final) $1.txt'
    $s13DotFile = '.gitignore'
    $s13MultiDot = 'app.prod.config.json'
    $s13NewRel = 'Sub [Dir]\file with spaces (1).xml'

    Write-TestFile -Path (Join-Path $s13.Target $s13BracketFile) -Content 'BRACKET_V1'
    Write-TestFile -Path (Join-Path $s13.Target $s13DotFile) -Content 'DOTFILE_V1'
    Write-TestFile -Path (Join-Path $s13.Target $s13MultiDot) -Content 'MULTIDOT_V1'

    Write-TestFile -Path (Join-Path $s13.Update $s13BracketFile) -Content 'BRACKET_V2'
    Write-TestFile -Path (Join-Path $s13.Update $s13DotFile) -Content 'DOTFILE_V2'
    Write-TestFile -Path (Join-Path $s13.Update $s13MultiDot) -Content 'MULTIDOT_V2'
    Write-TestFile -Path (Join-Path $s13.Update $s13NewRel) -Content '<xml>v2</xml>'

    $r13Up = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s13.Target)`"", '-UpdateRoot', "`"$($s13.Update)`"") -StdinLine 'YES'
    Assert-Condition -Condition ($r13Up.ExitCode -eq 0) -TestName "S13a: Update thành công file chứa [ ], khoảng trắng, tiếng Việt, dot-file và multi-dot" -Detail "ExitCode=$($r13Up.ExitCode)"

    $s13UpOk = ([System.IO.File]::ReadAllText((Join-Path $s13.Target $s13BracketFile)) -eq 'BRACKET_V2') -and
               ([System.IO.File]::ReadAllText((Join-Path $s13.Target $s13DotFile)) -eq 'DOTFILE_V2') -and
               ([System.IO.File]::ReadAllText((Join-Path $s13.Target $s13MultiDot)) -eq 'MULTIDOT_V2') -and
               (Test-Path -LiteralPath (Join-Path $s13.Target $s13NewRel) -PathType Leaf)
    $s13DotBk = @(Get-ChildItem -LiteralPath $s13.Target -Force -File | Where-Object { $_.Name -like '.gitignore_bk_*' })
    Assert-Condition -Condition ($s13UpOk -and ($s13DotBk.Count -eq 1)) `
        -TestName "S13b: Backup dot-file dạng .gitignore_bk_* (không biến thành _bk_*.gitignore) và tạo thư mục Sub [Dir]"

    $r13Rev = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s13.Target)`"", '-UpdateRoot', "`"$($s13.Update)`"") -StdinLine 'YES'
    $s13RevOk = ($r13Rev.ExitCode -eq 0) -and
                ([System.IO.File]::ReadAllText((Join-Path $s13.Target $s13BracketFile)) -eq 'BRACKET_V1') -and
                ([System.IO.File]::ReadAllText((Join-Path $s13.Target $s13DotFile)) -eq 'DOTFILE_V1') -and
                ([System.IO.File]::ReadAllText((Join-Path $s13.Target $s13MultiDot)) -eq 'MULTIDOT_V1') -and
                (-not (Test-Path -LiteralPath (Join-Path $s13.Target 'Sub [Dir]'))) -and
                (@(Get-ChildItem -LiteralPath $s13.Target -Filter '*_bk_*' -Recurse -Force).Count -eq 0)
    Assert-Condition -Condition $s13RevOk -TestName "S13c: Revert khôi phục toàn bộ file đặc biệt, xóa Sub [Dir] và dọn sạch backup"

    # ==========================================================================
    # KỊCH BẢN 14: CẬP NHẬT & HOÀN TÁC FILE ĐANG ĐẶT THUỘC TÍNH READONLY
    # ==========================================================================
    $s14 = New-IsolatedSandbox -Name 'Scenario14_ReadOnly'
    $s14TargetFile = Join-Path $s14.Target 'protected.cfg'
    Write-TestFile -Path $s14TargetFile -Content 'READONLY_ORIG_V1'
    [System.IO.File]::SetAttributes($s14TargetFile, [System.IO.FileAttributes]::ReadOnly)
    Write-TestFile -Path (Join-Path $s14.Update 'protected.cfg') -Content 'READONLY_NEW_V2'

    $r14Up = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s14.Target)`"", '-UpdateRoot', "`"$($s14.Update)`"") -StdinLine 'YES'
    $s14UpOk = ($r14Up.ExitCode -eq 0) -and ([System.IO.File]::ReadAllText($s14TargetFile) -eq 'READONLY_NEW_V2')
    Assert-Condition -Condition $s14UpOk -TestName "S14a: Update ghi đè thành công file đích có thuộc tính ReadOnly" -Detail "ExitCode=$($r14Up.ExitCode)"

    $r14Rev = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s14.Target)`"", '-UpdateRoot', "`"$($s14.Update)`"") -StdinLine 'YES'
    $s14AttrsAfterRev = [System.IO.File]::GetAttributes($s14TargetFile)
    $s14RevOk = ($r14Rev.ExitCode -eq 0) -and
                ([System.IO.File]::ReadAllText($s14TargetFile) -eq 'READONLY_ORIG_V1') -and
                (($s14AttrsAfterRev -band [System.IO.FileAttributes]::ReadOnly) -eq [System.IO.FileAttributes]::ReadOnly) -and
                (@(Get-ChildItem -LiteralPath $s14.Target -Filter '*_bk_*' -Force).Count -eq 0)
    Assert-Condition -Condition $s14RevOk -TestName "S14b: Revert khôi phục nội dung, giữ nguyên thuộc tính ReadOnly gốc và xóa backup ReadOnly"

    # ==========================================================================
    # KỊCH BẢN 15: BỎ QUA THƯ MỤC RỖNG & XỬ LÝ FILE 0-BYTE (CẬP NHẬT, THÊM MỚI, REVERT)
    # ==========================================================================
    $s15 = New-IsolatedSandbox -Name 'Scenario15_EmptyAndZeroByte'
    [void][System.IO.Directory]::CreateDirectory((Join-Path $s15.Update 'EmptyOnly\NestedEmpty'))
    Write-TestFile -Path (Join-Path $s15.Target 'zero_existing.flag') -Content ''
    Write-TestFile -Path (Join-Path $s15.Update 'zero_existing.flag') -Content 'FLAG_ACTIVE'
    Write-TestFile -Path (Join-Path $s15.Update 'ZeroSub\zero_new.flag') -Content ''

    $r15Up = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s15.Target)`"", '-UpdateRoot', "`"$($s15.Update)`"") -StdinLine 'YES'
    $s15UpOk = ($r15Up.ExitCode -eq 0) -and
               (-not (Test-Path -LiteralPath (Join-Path $s15.Target 'EmptyOnly'))) -and
               ([System.IO.File]::ReadAllText((Join-Path $s15.Target 'zero_existing.flag')) -eq 'FLAG_ACTIVE') -and
               (Test-Path -LiteralPath (Join-Path $s15.Target 'ZeroSub\zero_new.flag') -PathType Leaf) -and
               ((Get-Item -LiteralPath (Join-Path $s15.Target 'ZeroSub\zero_new.flag')).Length -eq 0)
    Assert-Condition -Condition $s15UpOk -TestName "S15a: Bỏ qua thư mục rỗng hoàn toàn, xử lý chuẩn file 0-byte cũ và mới"

    $r15Rev = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s15.Target)`"", '-UpdateRoot', "`"$($s15.Update)`"") -StdinLine 'YES'
    $s15RevOk = ($r15Rev.ExitCode -eq 0) -and
                ((Get-Item -LiteralPath (Join-Path $s15.Target 'zero_existing.flag')).Length -eq 0) -and
                (-not (Test-Path -LiteralPath (Join-Path $s15.Target 'ZeroSub'))) -and
                (@(Get-ChildItem -LiteralPath $s15.Target -Filter '*_bk_*' -Force).Count -eq 0)
    Assert-Condition -Condition $s15RevOk -TestName "S15b: Revert khôi phục file 0-byte gốc và xóa file/thư mục 0-byte mới"

    # ==========================================================================
    # KỊCH BẢN 16: REVERT VỚI CỜ -KEEPBACKUP (GIỮ LẠI FILE *_BK_*)
    # ==========================================================================
    $s16 = New-IsolatedSandbox -Name 'Scenario16_KeepBackup'
    Write-TestFile -Path (Join-Path $s16.Target 'keep_test.txt') -Content 'KEEP_V1'
    Write-TestFile -Path (Join-Path $s16.Update 'keep_test.txt') -Content 'KEEP_V2'

    $r16Up = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s16.Target)`"", '-UpdateRoot', "`"$($s16.Update)`"") -StdinLine 'YES'
    $r16Rev = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s16.Target)`"", '-UpdateRoot', "`"$($s16.Update)`"", '-KeepBackup') -StdinLine 'YES'
    $s16Backups = @(Get-ChildItem -LiteralPath $s16.Target -Filter 'keep_test_bk_*.txt' -File)
    $s16Ok = ($r16Up.ExitCode -eq 0) -and ($r16Rev.ExitCode -eq 0) -and
             ([System.IO.File]::ReadAllText((Join-Path $s16.Target 'keep_test.txt')) -eq 'KEEP_V1') -and
             ($s16Backups.Count -eq 1) -and
             (@(Get-ChildItem -LiteralPath $s16.Root -Filter 'UpdateManifest_*.reverted.json' -File).Count -eq 1)
    Assert-Condition -Condition $s16Ok -TestName "S16: Revert với -KeepBackup khôi phục file gốc nhưng giữ nguyên bản backup *_bk_*"

    # ==========================================================================
    # KỊCH BẢN 17: REVERT KHÔNG XÓA THƯ MỤC CHA MỚI TẠO NẾU ĐÃ CÓ FILE PHÁT SINH
    # ==========================================================================
    $s17 = New-IsolatedSandbox -Name 'Scenario17_NonEmptyDir'
    Write-TestFile -Path (Join-Path $s17.Update 'RuntimeDir\added_by_update.txt') -Content 'UPDATE_ADDED'

    $r17Up = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s17.Target)`"", '-UpdateRoot', "`"$($s17.Update)`"") -StdinLine 'YES'
    # Giả lập ứng dụng sinh thêm file log trong RuntimeDir sau khi update
    Write-TestFile -Path (Join-Path $s17.Target 'RuntimeDir\app_generated.log') -Content 'APP_RUNTIME_LOG'

    $r17Rev = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s17.Target)`"", '-UpdateRoot', "`"$($s17.Update)`"") -StdinLine 'YES'
    $s17Ok = ($r17Up.ExitCode -eq 0) -and ($r17Rev.ExitCode -eq 0) -and
             (-not (Test-Path -LiteralPath (Join-Path $s17.Target 'RuntimeDir\added_by_update.txt'))) -and
             (Test-Path -LiteralPath (Join-Path $s17.Target 'RuntimeDir\app_generated.log') -PathType Leaf)
    Assert-Condition -Condition $s17Ok -TestName "S17: Revert xóa added_by_update.txt nhưng giữ an toàn RuntimeDir đang chứa app_generated.log"

    # ==========================================================================
    # KỊCH BẢN 18: CẬP NHẬT LIÊN TIẾP 3 LẦN TRONG CÙNG 1 PHÚT & MULTI-LEVEL REVERT 3 CẤP
    # ==========================================================================
    $s18 = New-IsolatedSandbox -Name 'Scenario18_ThreeLevel'
    $s18TargetFile = Join-Path $s18.Target 'stress.dat'
    $s18UpdateFile = Join-Path $s18.Update 'stress.dat'

    Write-TestFile -Path $s18TargetFile -Content 'STRESS_V1'
    Write-TestFile -Path $s18UpdateFile -Content 'STRESS_V2'
    $r18u1 = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s18.Target)`"", '-UpdateRoot', "`"$($s18.Update)`"") -StdinLine 'YES'

    Write-TestFile -Path $s18UpdateFile -Content 'STRESS_V3'
    $r18u2 = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s18.Target)`"", '-UpdateRoot', "`"$($s18.Update)`"") -StdinLine 'YES'

    Write-TestFile -Path $s18UpdateFile -Content 'STRESS_V4'
    $r18u3 = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s18.Target)`"", '-UpdateRoot', "`"$($s18.Update)`"") -StdinLine 'YES'

    $s18Backups = @(Get-ChildItem -LiteralPath $s18.Target -Filter 'stress_bk_*.dat' -File)
    $s18Manifests = @(Get-ChildItem -LiteralPath $s18.Root -Filter 'UpdateManifest_*.json' -File | Where-Object { $_.Name -notlike '*.reverted.json' })
    Assert-Condition -Condition (($r18u1.ExitCode -eq 0) -and ($r18u2.ExitCode -eq 0) -and ($r18u3.ExitCode -eq 0) -and ($s18Backups.Count -eq 3) -and ($s18Manifests.Count -eq 3)) `
        -TestName "S18a: Update 3 lần liên tiếp tạo đủ 3 bản backup chống trùng và 3 Manifest riêng biệt"

    $r18rev1 = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s18.Target)`"", '-UpdateRoot', "`"$($s18.Update)`"") -StdinLine 'YES'
    $afterR1 = [System.IO.File]::ReadAllText($s18TargetFile)
    $r18rev2 = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s18.Target)`"", '-UpdateRoot', "`"$($s18.Update)`"") -StdinLine 'YES'
    $afterR2 = [System.IO.File]::ReadAllText($s18TargetFile)
    $r18rev3 = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s18.Target)`"", '-UpdateRoot', "`"$($s18.Update)`"") -StdinLine 'YES'
    $afterR3 = [System.IO.File]::ReadAllText($s18TargetFile)

    $s18RevOk = ($r18rev1.ExitCode -eq 0) -and ($r18rev2.ExitCode -eq 0) -and ($r18rev3.ExitCode -eq 0) -and
                ($afterR1 -eq 'STRESS_V3') -and ($afterR2 -eq 'STRESS_V2') -and ($afterR3 -eq 'STRESS_V1') -and
                (@(Get-ChildItem -LiteralPath $s18.Target -Filter '*_bk_*' -Force).Count -eq 0) -and
                (@(Get-ChildItem -LiteralPath $s18.Root -Filter 'UpdateManifest_*.json' -File | Where-Object { $_.Name -notlike '*.reverted.json' }).Count -eq 0)
    Assert-Condition -Condition $s18RevOk -TestName "S18b: Multi-level Revert 3 cấp lùi chính xác V4 -> V3 -> V2 -> V1 và dọn sạch backup"

    # ==========================================================================
    # KỊCH BẢN 19: CÔ LẬP LỖI REVERT (BACKUP BỊ SỬA DUNG LƯỢNG HOẶC BỊ XÓA MẤT)
    # ==========================================================================
    # 19a: Backup bị sai kích thước so với OriginalLength trong Manifest
    $s19a = New-IsolatedSandbox -Name 'Scenario19a_TamperedBk'
    Write-TestFile -Path (Join-Path $s19a.Target 'fileA.txt') -Content 'A_ORIG'
    Write-TestFile -Path (Join-Path $s19a.Target 'fileB.txt') -Content 'B_ORIG'
    Write-TestFile -Path (Join-Path $s19a.Update 'fileA.txt') -Content 'A_NEW'
    Write-TestFile -Path (Join-Path $s19a.Update 'fileB.txt') -Content 'B_NEW'

    $null = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s19a.Target)`"", '-UpdateRoot', "`"$($s19a.Update)`"") -StdinLine 'YES'
    $tamperedBk = Get-ChildItem -LiteralPath $s19a.Target -Filter 'fileA_bk_*.txt' -File | Select-Object -First 1
    [System.IO.File]::AppendAllText($tamperedBk.FullName, '_CORRUPTED_EXTRA_BYTES')

    $r19aRev = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s19a.Target)`"", '-UpdateRoot', "`"$($s19a.Update)`"") -StdinLine 'YES'
    $s19aLog = Get-ChildItem -LiteralPath $s19a.Root -Filter 'RevertLog_*.txt' -File | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    $s19aLogText = if ($null -ne $s19aLog) { [System.IO.File]::ReadAllText($s19aLog.FullName, [System.Text.Encoding]::UTF8) } else { '' }
    $s19aOk = ($r19aRev.ExitCode -eq 3) -and
              ([System.IO.File]::ReadAllText((Join-Path $s19a.Target 'fileA.txt')) -eq 'A_NEW') -and
              ([System.IO.File]::ReadAllText((Join-Path $s19a.Target 'fileB.txt')) -eq 'B_ORIG') -and
              ($s19aLogText -match '\[ERROR\]') -and
              (@(Get-ChildItem -LiteralPath $s19a.Root -Filter 'UpdateManifest_*.reverted.json' -File).Count -eq 0)
    Assert-Condition -Condition $s19aOk -TestName "S19a: Revert chặn backup bị sai kích thước ([ERROR], ExitCode=3), vẫn khôi phục fileB và giữ Manifest active"

    # 19b: Backup bị mất/xóa trước khi Revert
    $s19b = New-IsolatedSandbox -Name 'Scenario19b_MissingBk'
    Write-TestFile -Path (Join-Path $s19b.Target 'missingA.txt') -Content 'MA_ORIG'
    Write-TestFile -Path (Join-Path $s19b.Target 'validB.txt') -Content 'VB_ORIG'
    Write-TestFile -Path (Join-Path $s19b.Update 'missingA.txt') -Content 'MA_NEW'
    Write-TestFile -Path (Join-Path $s19b.Update 'validB.txt') -Content 'VB_NEW'

    $null = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s19b.Target)`"", '-UpdateRoot', "`"$($s19b.Update)`"") -StdinLine 'YES'
    Get-ChildItem -LiteralPath $s19b.Target -Filter 'missingA_bk_*.txt' -File | Remove-Item -Force

    $r19bRev = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s19b.Target)`"", '-UpdateRoot', "`"$($s19b.Update)`"") -StdinLine 'YES'
    $s19bOk = ($r19bRev.ExitCode -eq 3) -and
              ([System.IO.File]::ReadAllText((Join-Path $s19b.Target 'missingA.txt')) -eq 'MA_NEW') -and
              ([System.IO.File]::ReadAllText((Join-Path $s19b.Target 'validB.txt')) -eq 'VB_ORIG') -and
              (@(Get-ChildItem -LiteralPath $s19b.Root -Filter 'UpdateManifest_*.reverted.json' -File).Count -eq 0)
    Assert-Condition -Condition $s19bOk -TestName "S19b: Revert cô lập lỗi khi thiếu file backup ([ERROR], ExitCode=3) và vẫn khôi phục file hợp lệ"

    # ==========================================================================
    # KỊCH BẢN 20: XUNG ĐỘT FILE TRÙNG TÊN THƯ MỤC & CHẶN MANIFEST SAI TARGETROOT
    # ==========================================================================
    $s20 = New-IsolatedSandbox -Name 'Scenario20_Conflicts'
    [void][System.IO.Directory]::CreateDirectory((Join-Path $s20.Target 'conflict_name'))
    Write-TestFile -Path (Join-Path $s20.Target 'conflict_name\inside.txt') -Content 'INSIDE_DIR'
    Write-TestFile -Path (Join-Path $s20.Target 'good.txt') -Content 'GOOD_V1'
    Write-TestFile -Path (Join-Path $s20.Update 'conflict_name') -Content 'FILE_NOT_DIR'
    Write-TestFile -Path (Join-Path $s20.Update 'good.txt') -Content 'GOOD_V2'

    $r20Up = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s20.Target)`"", '-UpdateRoot', "`"$($s20.Update)`"") -StdinLine 'YES'
    $s20Log = Get-ChildItem -LiteralPath $s20.Root -Filter 'UpdateLog_*.txt' -File | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    $s20LogText = if ($null -ne $s20Log) { [System.IO.File]::ReadAllText($s20Log.FullName, [System.Text.Encoding]::UTF8) } else { '' }
    $s20aOk = ($r20Up.ExitCode -eq 3) -and
              (Test-Path -LiteralPath (Join-Path $s20.Target 'conflict_name\inside.txt') -PathType Leaf) -and
              ([System.IO.File]::ReadAllText((Join-Path $s20.Target 'good.txt')) -eq 'GOOD_V2') -and
              ($s20LogText -match '\[ERROR\]')
    Assert-Condition -Condition $s20aOk -TestName "S20a: Chặn ghi đè file lên thư mục trùng tên (ExitCode=3, bảo toàn thư mục, cập nhật good.txt)"

    $s20OtherTarget = Join-Path $s20.Root 'OtherTarget'
    [void][System.IO.Directory]::CreateDirectory($s20OtherTarget)
    $s20Manifest = Get-ChildItem -LiteralPath $s20.Root -Filter 'UpdateManifest_*.json' -File | Select-Object -First 1
    $r20Cross = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$s20OtherTarget`"", '-UpdateRoot', "`"$($s20.Update)`"", '-ManifestPath', "`"$($s20Manifest.FullName)`"", '-DryRun')
    Assert-Condition -Condition ($r20Cross.ExitCode -eq 1) -TestName "S20b: Revert từ chối khi -ManifestPath thuộc về TargetRoot khác (ExitCode=1)" -Detail "ExitCode=$($r20Cross.ExitCode)"

    # ==========================================================================
    # KỊCH BẢN 21: REVERT INTERACTIVE GUARD & CHẠY LẠI LẦN 2 KHI KHÔNG CÒN GÌ ĐỂ REVERT
    # ==========================================================================
    $s21 = New-IsolatedSandbox -Name 'Scenario21_RevertGuard'
    Write-TestFile -Path (Join-Path $s21.Target 'guard.txt') -Content 'GUARD_V1'
    Write-TestFile -Path (Join-Path $s21.Update 'guard.txt') -Content 'GUARD_V2'
    $null = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s21.Target)`"", '-UpdateRoot', "`"$($s21.Update)`"") -StdinLine 'YES'

    $r21No = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s21.Target)`"", '-UpdateRoot', "`"$($s21.Update)`"") -StdinLine 'no'
    $r21Lower = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s21.Target)`"", '-UpdateRoot', "`"$($s21.Update)`"") -StdinLine 'yes'
    $s21StillV2 = [System.IO.File]::ReadAllText((Join-Path $s21.Target 'guard.txt')) -eq 'GUARD_V2'
    Assert-Condition -Condition (($r21No.ExitCode -eq 2) -and ($r21Lower.ExitCode -eq 2) -and $s21StillV2) `
        -TestName "S21a: Revert Interactive Guard từ chối 'no' và 'yes' chữ thường (ExitCode=2)"

    $r21Yes = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s21.Target)`"", '-UpdateRoot', "`"$($s21.Update)`"") -StdinLine 'YES'
    $r21Empty = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s21.Target)`"", '-UpdateRoot', "`"$($s21.Update)`"") -StdinLine 'YES'
    $s21DoneOk = ($r21Yes.ExitCode -eq 0) -and ($r21Empty.ExitCode -eq 1) -and
                 ([System.IO.File]::ReadAllText((Join-Path $s21.Target 'guard.txt')) -eq 'GUARD_V1')
    Assert-Condition -Condition $s21DoneOk -TestName "S21b: Revert LIVE thành công ('YES') và chạy lại lần nữa dừng an toàn (ExitCode=1)"

    # ==========================================================================
    # KỊCH BẢN 22: BINARY SHA-256, AUTO-FALLBACK KHÔNG CẦN TIMESTAMP & CHẠY .BAT ĐƯỜNG DẪN CÓ DẤU CÁCH
    # ==========================================================================
    $s22 = New-IsolatedSandbox -Name 'Scenario22_BinaryAndBat' -TargetDirName 'My App Data' -UpdateDirName 'My App Data2'
    $s22BinTarget = Join-Path $s22.Target 'module.dll'
    $s22BinUpdate = Join-Path $s22.Update 'module.dll'

    $rngBytesV1 = New-Object byte[] 65536
    $rngBytesV2 = New-Object byte[] 81920
    (New-Object System.Random(20261121)).NextBytes($rngBytesV1)
    (New-Object System.Random(20261122)).NextBytes($rngBytesV2)
    [System.IO.File]::WriteAllBytes($s22BinTarget, $rngBytesV1)
    [System.IO.File]::WriteAllBytes($s22BinUpdate, $rngBytesV2)
    $v1Sha = Get-FileSha256Hex -Path $s22BinTarget
    $v2Sha = Get-FileSha256Hex -Path $s22BinUpdate

    # Chuẩn bị thư mục có khoảng trắng chứa bản sao .ps1 và .bat đã cấu hình trỏ vào My App Data / My App Data2
    $batWorkDir = Join-Path $s22.Root 'Bat Launcher Dir'
    [void][System.IO.Directory]::CreateDirectory($batWorkDir)
    Copy-Item -LiteralPath $DeployScript -Destination (Join-Path $batWorkDir 'Deploy-Update.ps1') -Force
    Copy-Item -LiteralPath $RevertScript -Destination (Join-Path $batWorkDir 'Revert-Update.ps1') -Force

    $utf8NoBomEnc = New-Object System.Text.UTF8Encoding($false)
    $updBatTemplate = [System.IO.File]::ReadAllText((Join-Path $ScriptDir 'Run-Update.bat'), $utf8NoBomEnc)
    $updBatPatched = $updBatTemplate `
        -replace '(?m)^set\s+"TARGET_ROOT=[^"\r\n]*"', ('set "TARGET_ROOT={0}"' -f $s22.Target) `
        -replace '(?m)^set\s+"UPDATE_ROOT=[^"\r\n]*"', ('set "UPDATE_ROOT={0}"' -f $s22.Update) `
        -replace '(?m)^set\s+"LOG_DIR=[^"\r\n]*"', 'set "LOG_DIR="' `
        -replace '(?m)^set\s+"QUIET_FLAG=[^"\r\n]*"', 'set "QUIET_FLAG="' `
        -replace '(?m)^set\s+"DRY_RUN_FLAG=[^"\r\n]*"', 'set "DRY_RUN_FLAG=-DryRun"'
    $updBatTestPath = Join-Path $batWorkDir 'Run-Update.bat'
    [System.IO.File]::WriteAllText($updBatTestPath, $updBatPatched, $utf8NoBomEnc)

    $revBatTemplate = [System.IO.File]::ReadAllText((Join-Path $ScriptDir 'Run-Revert.bat'), $utf8NoBomEnc)
    $revBatPatched = $revBatTemplate `
        -replace '(?m)^set\s+"TARGET_ROOT=[^"\r\n]*"', ('set "TARGET_ROOT={0}"' -f $s22.Target) `
        -replace '(?m)^set\s+"UPDATE_ROOT=[^"\r\n]*"', ('set "UPDATE_ROOT={0}"' -f $s22.Update) `
        -replace '(?m)^set\s+"LOG_DIR=[^"\r\n]*"', 'set "LOG_DIR="' `
        -replace '(?m)^set\s+"QUIET_FLAG=[^"\r\n]*"', 'set "QUIET_FLAG="' `
        -replace '(?m)^set\s+"MANIFEST_PATH=[^"\r\n]*"', 'set "MANIFEST_PATH="' `
        -replace '(?m)^set\s+"BACKUP_TIMESTAMP=[^"\r\n]*"', 'set "BACKUP_TIMESTAMP="' `
        -replace '(?m)^set\s+"KEEP_BACKUP_FLAG=[^"\r\n]*"', 'set "KEEP_BACKUP_FLAG="' `
        -replace '(?m)^set\s+"DRY_RUN_FLAG=[^"\r\n]*"', 'set "DRY_RUN_FLAG=-DryRun"'
    $revBatTestPath = Join-Path $batWorkDir 'Run-Revert.bat'
    [System.IO.File]::WriteAllText($revBatTestPath, $revBatPatched, $utf8NoBomEnc)

    # 22c-1: Test Run-Update.bat (-DryRun) với đường dẫn có khoảng trắng
    $r22BatUp = Invoke-BatchFile -BatPath $updBatTestPath
    $s22DryLogs = @(Get-ChildItem -LiteralPath $s22.Root -Filter 'UpdateLog_*.txt' -File)
    Assert-Condition -Condition (($r22BatUp.ExitCode -eq 0) -and ($s22DryLogs.Count -eq 1) -and ((Get-FileSha256Hex -Path $s22BinTarget) -eq $v1Sha)) `
        -TestName "S22a: Run-Update.bat chạy Dry-Run thành công với đường dẫn chứa khoảng trắng" -Detail "ExitCode=$($r22BatUp.ExitCode)"

    # 22a: LIVE Update file nhị phân 64KB -> 80KB
    $r22LiveUp = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s22.Target)`"", '-UpdateRoot', "`"$($s22.Update)`"") -StdinLine 'YES'
    $s22Bk = Get-ChildItem -LiteralPath $s22.Target -Filter 'module.dll_bk_*.bak' -File | Select-Object -First 1
    $s22BinOk = ($r22LiveUp.ExitCode -eq 0) -and ($null -ne $s22Bk) -and
                ((Get-FileSha256Hex -Path $s22Bk.FullName) -eq $v1Sha) -and
                ((Get-FileSha256Hex -Path $s22BinTarget) -eq $v2Sha)
    Assert-Condition -Condition $s22BinOk -TestName "S22b: Toàn vẹn SHA-256 binary (64KB backup khớp V1, target khớp V2 80KB)"

    # 22c-2: Test Run-Revert.bat (-DryRun) với đường dẫn có khoảng trắng
    $r22BatRev = Invoke-BatchFile -BatPath $revBatTestPath
    $s22RevLogs = @(Get-ChildItem -LiteralPath $s22.Root -Filter 'RevertLog_*.txt' -File)
    Assert-Condition -Condition (($r22BatRev.ExitCode -eq 0) -and ($s22RevLogs.Count -eq 1) -and ((Get-FileSha256Hex -Path $s22BinTarget) -eq $v2Sha)) `
        -TestName "S22c: Run-Revert.bat chạy Dry-Run thành công với đường dẫn chứa khoảng trắng" -Detail "ExitCode=$($r22BatRev.ExitCode)"

    # 22b: Xóa Manifest và chạy Revert KHÔNG truyền -BackupTimestamp (Auto-Fallback nhận diện mốc mới nhất)
    Get-ChildItem -LiteralPath $s22.Root -Filter 'UpdateManifest_*.json' -File | Remove-Item -Force
    $r22AutoRev = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s22.Target)`"", '-UpdateRoot', "`"$($s22.Update)`"") -StdinLine 'YES'
    $s22AutoOk = ($r22AutoRev.ExitCode -eq 0) -and
                 ((Get-FileSha256Hex -Path $s22BinTarget) -eq $v1Sha) -and
                 (@(Get-ChildItem -LiteralPath $s22.Target -Filter '*_bk_*' -Force).Count -eq 0)
    Assert-Condition -Condition $s22AutoOk -TestName "S22d: Auto-Fallback Revert không truyền -BackupTimestamp khôi phục chính xác SHA-256 V1"

    # ==========================================================================
    # KỊCH BẢN 23: KHÓA KIỂU IIS (FILESHARE::READ) — DỌN BACKUP DƯ THỪA KHI GHI ĐÈ LỖI
    # ==========================================================================
    $s23 = New-IsolatedSandbox -Name 'Scenario23_IisReadLock'
    Write-TestFile -Path (Join-Path $s23.Target 'iis_locked.dll') -Content 'IIS_V1_ORIGINAL'
    Write-TestFile -Path (Join-Path $s23.Target 'sibling_ok.txt') -Content 'SIB_V1'
    Write-TestFile -Path (Join-Path $s23.Update 'iis_locked.dll') -Content 'IIS_V2_NEW'
    Write-TestFile -Path (Join-Path $s23.Update 'sibling_ok.txt') -Content 'SIB_V2'

    # Mô phỏng tiến trình IIS chỉ cho phép đọc (FileShare::Read) nhưng khóa ghi
    $iisLockStream = [System.IO.File]::Open((Join-Path $s23.Target 'iis_locked.dll'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try {
        $r23 = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s23.Target)`"", '-UpdateRoot', "`"$($s23.Update)`"") -StdinLine 'YES'
    }
    finally {
        $iisLockStream.Close()
        $iisLockStream.Dispose()
    }

    $s23OrphanBk = @(Get-ChildItem -LiteralPath $s23.Target -Filter 'iis_locked*_bk_*' -File)
    $s23Ok = ($r23.ExitCode -eq 3) -and
             ([System.IO.File]::ReadAllText((Join-Path $s23.Target 'iis_locked.dll')) -eq 'IIS_V1_ORIGINAL') -and
             ([System.IO.File]::ReadAllText((Join-Path $s23.Target 'sibling_ok.txt')) -eq 'SIB_V2') -and
             ($s23OrphanBk.Count -eq 0)
    Assert-Condition -Condition $s23Ok -TestName "S23: IIS FileShare::Read khóa ghi -> giữ file gốc, cập nhật file khác, không để lại backup dư thừa (ExitCode=3)"

    # ==========================================================================
    # KỊCH BẢN 24: RESUMABLE PARTIAL REVERT (CHẠY TIẾP REVERT SAU KHI GỠ KHÓA FILE LỖI)
    # ==========================================================================
    $s24 = New-IsolatedSandbox -Name 'Scenario24_ResumableRevert'
    Write-TestFile -Path (Join-Path $s24.Target 'a.txt') -Content 'A_ORIG'
    Write-TestFile -Path (Join-Path $s24.Target 'b.txt') -Content 'B_ORIG'
    Write-TestFile -Path (Join-Path $s24.Update 'a.txt') -Content 'A_UPD'
    Write-TestFile -Path (Join-Path $s24.Update 'b.txt') -Content 'B_UPD'

    $null = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s24.Target)`"", '-UpdateRoot', "`"$($s24.Update)`"") -StdinLine 'YES'

    $s24Lock = [System.IO.File]::Open((Join-Path $s24.Target 'a.txt'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    try {
        $r24Part1 = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s24.Target)`"", '-UpdateRoot', "`"$($s24.Update)`"") -StdinLine 'YES'
    }
    finally {
        $s24Lock.Close()
        $s24Lock.Dispose()
    }

    $s24ActiveManifestsMid = @(Get-ChildItem -LiteralPath $s24.Root -Filter 'UpdateManifest_*.json' -File | Where-Object { $_.Name -notlike '*.reverted.json' })
    $s24MidOk = ($r24Part1.ExitCode -eq 3) -and
                ([System.IO.File]::ReadAllText((Join-Path $s24.Target 'b.txt')) -eq 'B_ORIG') -and
                ([System.IO.File]::ReadAllText((Join-Path $s24.Target 'a.txt')) -eq 'A_UPD') -and
                ($s24ActiveManifestsMid.Count -eq 1)
    Assert-Condition -Condition $s24MidOk -TestName "S24a: Revert lần 1 bị khóa a.txt -> khôi phục b.txt, lưu tiến độ vào Manifest (ExitCode=3)"

    $r24Part2 = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s24.Target)`"", '-UpdateRoot', "`"$($s24.Update)`"") -StdinLine 'YES'
    $s24DoneOk = ($r24Part2.ExitCode -eq 0) -and
                 ([System.IO.File]::ReadAllText((Join-Path $s24.Target 'a.txt')) -eq 'A_ORIG') -and
                 ([System.IO.File]::ReadAllText((Join-Path $s24.Target 'b.txt')) -eq 'B_ORIG') -and
                 (@(Get-ChildItem -LiteralPath $s24.Target -Filter '*_bk_*' -Force).Count -eq 0) -and
                 (@(Get-ChildItem -LiteralPath $s24.Root -Filter 'UpdateManifest_*.reverted.json' -File).Count -eq 1)
    Assert-Condition -Condition $s24DoneOk -TestName "S24b: Revert lần 2 tự bỏ qua b.txt đã revert, khôi phục nốt a.txt và đánh dấu .reverted.json (ExitCode=0)"

    # ==========================================================================
    # KỊCH BẢN 25: CHẶN ĐƯỜNG DẪN HỆ THỐNG NGUY HIỂM & THƯ MỤC GỐC Ổ ĐĨA
    # ==========================================================================
    $s25 = New-IsolatedSandbox -Name 'Scenario25_CriticalPaths'
    Write-TestFile -Path (Join-Path $s25.Update 'dummy.txt') -Content 'x'
    $criticalTargets = @('C:\', $env:SystemRoot, (Join-Path $env:SystemRoot 'System32'))
    $pfDir = [Environment]::GetEnvironmentVariable('ProgramFiles')
    if (-not [string]::IsNullOrEmpty($pfDir) -and (Test-Path -LiteralPath $pfDir -PathType Container)) {
        $criticalTargets += $pfDir
    }

    $allBlocked = $true
    foreach ($ct in $criticalTargets) {
        $ru = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$ct`"", '-UpdateRoot', "`"$($s25.Update)`"", '-DryRun')
        $rr = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$ct`"", '-UpdateRoot', "`"$($s25.Update)`"", '-DryRun')
        if (($ru.ExitCode -ne 1) -or ($rr.ExitCode -ne 1)) {
            $allBlocked = $false
        }
    }
    Assert-Condition -Condition $allBlocked -TestName "S25: Chặn tuyệt đối thao tác trên C:\, Windows, System32, Program Files (ExitCode=1)"

    # ==========================================================================
    # KỊCH BẢN 26: DẤU '\' Ở CUỐI ĐƯỜNG DẪN .BAT & MANIFEST_PATH CÓ KHOẢNG TRẮNG
    # ==========================================================================
    $s26 = New-IsolatedSandbox -Name 'Scenario26_TrailingSlashBat' -TargetDirName 'Target Space' -UpdateDirName 'Update Space'
    Write-TestFile -Path (Join-Path $s26.Target 'bat_test.txt') -Content 'BAT_V1'
    Write-TestFile -Path (Join-Path $s26.Update 'bat_test.txt') -Content 'BAT_V2'

    $null = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s26.Target)`"", '-UpdateRoot', "`"$($s26.Update)`"") -StdinLine 'YES'
    $s26ManifestOrig = Get-ChildItem -LiteralPath $s26.Root -Filter 'UpdateManifest_*.json' -File | Select-Object -First 1
    $s26ManifestDir = Join-Path $s26.Root 'Manifest Dir (Spaces)'
    [void][System.IO.Directory]::CreateDirectory($s26ManifestDir)
    $s26CustomManifest = Join-Path $s26ManifestDir 'Custom Manifest [1].json'
    Copy-Item -LiteralPath $s26ManifestOrig.FullName -Destination $s26CustomManifest -Force

    $s26BatDir = Join-Path $s26.Root 'Bat Dir'
    [void][System.IO.Directory]::CreateDirectory($s26BatDir)
    Copy-Item -LiteralPath $DeployScript -Destination (Join-Path $s26BatDir 'Deploy-Update.ps1') -Force
    Copy-Item -LiteralPath $RevertScript -Destination (Join-Path $s26BatDir 'Revert-Update.ps1') -Force

    $utf8NoBomEnc26 = New-Object System.Text.UTF8Encoding($false)
    $s26UpdBatText = ([System.IO.File]::ReadAllText((Join-Path $ScriptDir 'Run-Update.bat'), $utf8NoBomEnc26)) `
        -replace '(?m)^set\s+"TARGET_ROOT=[^"\r\n]*"', ('set "TARGET_ROOT={0}\"' -f $s26.Target) `
        -replace '(?m)^set\s+"UPDATE_ROOT=[^"\r\n]*"', ('set "UPDATE_ROOT={0}\"' -f $s26.Update) `
        -replace '(?m)^set\s+"LOG_DIR=[^"\r\n]*"', 'set "LOG_DIR="' `
        -replace '(?m)^set\s+"QUIET_FLAG=[^"\r\n]*"', 'set "QUIET_FLAG="' `
        -replace '(?m)^set\s+"DRY_RUN_FLAG=[^"\r\n]*"', 'set "DRY_RUN_FLAG=-DryRun"'
    $s26UpdBatPath = Join-Path $s26BatDir 'Run-Update.bat'
    [System.IO.File]::WriteAllText($s26UpdBatPath, $s26UpdBatText, $utf8NoBomEnc26)

    $s26RevBatText = ([System.IO.File]::ReadAllText((Join-Path $ScriptDir 'Run-Revert.bat'), $utf8NoBomEnc26)) `
        -replace '(?m)^set\s+"TARGET_ROOT=[^"\r\n]*"', ('set "TARGET_ROOT={0}\"' -f $s26.Target) `
        -replace '(?m)^set\s+"UPDATE_ROOT=[^"\r\n]*"', ('set "UPDATE_ROOT={0}\"' -f $s26.Update) `
        -replace '(?m)^set\s+"LOG_DIR=[^"\r\n]*"', 'set "LOG_DIR="' `
        -replace '(?m)^set\s+"QUIET_FLAG=[^"\r\n]*"', 'set "QUIET_FLAG="' `
        -replace '(?m)^set\s+"MANIFEST_PATH=[^"\r\n]*"', ('set "MANIFEST_PATH={0}\"' -f $s26CustomManifest) `
        -replace '(?m)^set\s+"BACKUP_TIMESTAMP=[^"\r\n]*"', 'set "BACKUP_TIMESTAMP="' `
        -replace '(?m)^set\s+"KEEP_BACKUP_FLAG=[^"\r\n]*"', 'set "KEEP_BACKUP_FLAG="' `
        -replace '(?m)^set\s+"DRY_RUN_FLAG=[^"\r\n]*"', 'set "DRY_RUN_FLAG=-DryRun"'
    $s26RevBatPath = Join-Path $s26BatDir 'Run-Revert.bat'
    [System.IO.File]::WriteAllText($s26RevBatPath, $s26RevBatText, $utf8NoBomEnc26)

    $r26Upd = Invoke-BatchFile -BatPath $s26UpdBatPath
    $r26Rev = Invoke-BatchFile -BatPath $s26RevBatPath
    $s26RevLogs = @(Get-ChildItem -LiteralPath $s26.Root -Filter 'RevertLog_*.txt' -File)
    $s26RevLogText = if ($s26RevLogs.Count -ge 1) { [System.IO.File]::ReadAllText($s26RevLogs[0].FullName, [System.Text.Encoding]::UTF8) } else { '' }
    Assert-Condition -Condition (($r26Upd.ExitCode -eq 0) -and ($r26Rev.ExitCode -eq 0) -and ($s26RevLogText -match 'Custom Manifest \[1\]\.json')) `
        -TestName "S26: .bat xử lý an toàn dấu '\' cuối đường dẫn & MANIFEST_PATH có khoảng trắng, dấu (), []" -Detail "Upd=$($r26Upd.ExitCode), Rev=$($r26Rev.ExitCode)"

    # ==========================================================================
    # KỊCH BẢN 27: KHÓA TƯƠNG TRANH (NAMED MUTEX) KHI CHẠY ĐỒNG THỜI TRÊN CÙNG TARGETROOT
    # ==========================================================================
    $s27 = New-IsolatedSandbox -Name 'Scenario27_MutexConcurrency'
    Write-TestFile -Path (Join-Path $s27.Target 'mutex.txt') -Content 'MUTEX_V1'
    Write-TestFile -Path (Join-Path $s27.Update 'mutex.txt') -Content 'MUTEX_V2'
    $null = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s27.Target)`"", '-UpdateRoot', "`"$($s27.Update)`"") -StdinLine 'YES'

    Write-TestFile -Path (Join-Path $s27.Update 'mutex.txt') -Content 'MUTEX_V3'
    $s27ResolvedTarget = (Resolve-Path -LiteralPath $s27.Target).ProviderPath.TrimEnd('\', '/')
    $s27Sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $s27Hash = ([System.BitConverter]::ToString($s27Sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($s27ResolvedTarget.ToLowerInvariant()))) -replace '-', '').Substring(0, 32)
    }
    finally {
        $s27Sha.Clear()
    }

    $testMutex = $null
    $testMutexHeld = $false
    try {
        try {
            $testMutex = New-Object System.Threading.Mutex($false, "Global\FastUpdateTool_$s27Hash")
        }
        catch [System.UnauthorizedAccessException] {
            $testMutex = New-Object System.Threading.Mutex($false, "Local\FastUpdateTool_$s27Hash")
        }
        try { $testMutexHeld = $testMutex.WaitOne(0, $false) } catch [System.Threading.AbandonedMutexException] { $testMutexHeld = $true }

        $r27UpBlocked = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s27.Target)`"", '-UpdateRoot', "`"$($s27.Update)`"") -StdinLine 'YES'
        $r27RevBlocked = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s27.Target)`"", '-UpdateRoot', "`"$($s27.Update)`"") -StdinLine 'YES'
    }
    finally {
        if ($testMutexHeld -and ($null -ne $testMutex)) { try { $testMutex.ReleaseMutex() } catch {} }
        if ($null -ne $testMutex) { try { $testMutex.Close() } catch {} }
    }

    $r27UpAfterRelease = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s27.Target)`"", '-UpdateRoot', "`"$($s27.Update)`"") -StdinLine 'YES'
    $s27Ok = $testMutexHeld -and ($r27UpBlocked.ExitCode -eq 4) -and ($r27RevBlocked.ExitCode -eq 4) -and
             ($r27UpAfterRelease.ExitCode -eq 0) -and ([System.IO.File]::ReadAllText((Join-Path $s27.Target 'mutex.txt')) -eq 'MUTEX_V3')
    Assert-Condition -Condition $s27Ok -TestName "S27: Named Mutex chặn chạy đè đồng thời (ExitCode=4) và cho phép chạy sau khi nhả khóa"

    # ==========================================================================
    # KỊCH BẢN 28: CHỐNG VÒNG LẶP DIRECTORY JUNCTION / REPARSEPOINT TRONG UPDATEROOT
    # ==========================================================================
    $s28 = New-IsolatedSandbox -Name 'Scenario28_JunctionLoop'
    Write-TestFile -Path (Join-Path $s28.Target 'normal.txt') -Content 'JUNC_V1'
    Write-TestFile -Path (Join-Path $s28.Update 'normal.txt') -Content 'JUNC_V2'
    $s28Junction = Join-Path $s28.Update 'LoopJunction'
    $null = cmd.exe /c ('mklink /J "{0}" "{1}"' -f $s28Junction, $s28.Update)

    try {
        $r28 = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s28.Target)`"", '-UpdateRoot', "`"$($s28.Update)`"") -StdinLine 'YES'
        $s28Log = Get-ChildItem -LiteralPath $s28.Root -Filter 'UpdateLog_*.txt' -File | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
        $s28LogText = if ($null -ne $s28Log) { [System.IO.File]::ReadAllText($s28Log.FullName, [System.Text.Encoding]::UTF8) } else { '' }
        $s28Ok = ($r28.ExitCode -eq 0) -and
                 ([System.IO.File]::ReadAllText((Join-Path $s28.Target 'normal.txt')) -eq 'JUNC_V2') -and
                 (-not (Test-Path -LiteralPath (Join-Path $s28.Target 'LoopJunction'))) -and
                 ($s28LogText -match 'Junction/Symlink')
        Assert-Condition -Condition $s28Ok -TestName "S28: Bỏ qua an toàn Directory Junction vòng lặp (ReparsePoint), vẫn cập nhật file bình thường"
    }
    finally {
        if (Test-Path -LiteralPath $s28Junction) {
            $null = cmd.exe /c ('rmdir "{0}"' -f $s28Junction)
        }
    }

    # ==========================================================================
    # KỊCH BẢN 29: KIỂM TRA TƯƠNG THÍCH ĐA PHIÊN BẢN POWERSHELL (PS 2.0 - PS 7+)
    # ==========================================================================
    # 29a: Kiểm tra cú pháp AST & không dùng cú pháp chỉ có ở PS 3.0+/5.0+ ([PSCustomObject]@{}, ::new(), -File)
    $astFailed = $false
    foreach ($psPath in @($DeployScript, $RevertScript)) {
        $parseErrors = $null
        $tokens = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($psPath, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors.Count -gt 0) { $astFailed = $true }
        $rawPs = [System.IO.File]::ReadAllText($psPath, [System.Text.Encoding]::UTF8)
        if (($rawPs -match '\[PSCustomObject\]@\{') -or ($rawPs -match '::new\(')) { $astFailed = $true }
        $gciCalls = $ast.FindAll({ param($n) ($n -is [System.Management.Automation.Language.CommandAst]) -and ($n.GetCommandName() -eq 'Get-ChildItem') }, $true)
        foreach ($call in $gciCalls) {
            foreach ($el in $call.CommandElements) {
                if (($el -is [System.Management.Automation.Language.CommandParameterAst]) -and ($el.ParameterName -eq 'File')) {
                    $astFailed = $true
                }
            }
        }
    }
    Assert-Condition -Condition (-not $astFailed) -TestName "S29a: Kiểm tra AST: 0 lỗi cú pháp, không dùng [PSCustomObject]@{}, ::new() hay Get-ChildItem -File"

    # 29b: Kiểm tra sắp xếp Manifest theo CreatedAtUtc chuẩn ISO UTC (tránh lỗi PS 7 tự parse [DateTime])
    $s29b = New-IsolatedSandbox -Name 'Scenario29b_UtcManifestSort'
    Write-TestFile -Path (Join-Path $s29b.Target 'm.txt') -Content 'M_CUR'
    Write-TestFile -Path (Join-Path $s29b.Target 'm_bk_202611210100.txt') -Content 'M_OLDER_VER'
    Write-TestFile -Path (Join-Path $s29b.Target 'm_bk_202611210200.txt') -Content 'M_NEWER_VER'

    $mOlderPath = Join-Path $s29b.Root 'UpdateManifest_20261121_010000.json'
    $mNewerPath = Join-Path $s29b.Root 'UpdateManifest_20261121_020000.json'
    $utf8Bom29 = New-Object System.Text.UTF8Encoding($true)
    $mOlderObj = @{
        SchemaVersion = '1.0'
        CreatedAtUtc  = '2026-11-21T01:00:00.0000000Z'
        TargetRoot    = $s29b.Target
        Items         = @(@{ Order = 1; Action = 'UPDATED'; TargetFile = (Join-Path $s29b.Target 'm.txt'); BackupFile = (Join-Path $s29b.Target 'm_bk_202611210100.txt'); OriginalLength = 11 })
    }
    $mNewerObj = @{
        SchemaVersion = '1.0'
        CreatedAtUtc  = '2026-11-21T02:00:00.0000000Z'
        TargetRoot    = $s29b.Target
        Items         = @(@{ Order = 1; Action = 'UPDATED'; TargetFile = (Join-Path $s29b.Target 'm.txt'); BackupFile = (Join-Path $s29b.Target 'm_bk_202611210200.txt'); OriginalLength = 11 })
    }
    [System.IO.File]::WriteAllText($mOlderPath, ($mOlderObj | ConvertTo-Json -Depth 5), $utf8Bom29)
    [System.IO.File]::WriteAllText($mNewerPath, ($mNewerObj | ConvertTo-Json -Depth 5), $utf8Bom29)
    # Cố tình đặt LastWriteTime của file cũ mới hơn file mới để chắc chắn script ưu tiên CreatedAtUtc
    [System.IO.File]::SetLastWriteTimeUtc($mNewerPath, (Get-Date).AddMinutes(-10).ToUniversalTime())
    [System.IO.File]::SetLastWriteTimeUtc($mOlderPath, (Get-Date).ToUniversalTime())

    $r29b = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s29b.Target)`"", '-UpdateRoot', "`"$($s29b.Update)`"") -StdinLine 'YES'
    $s29bOk = ($r29b.ExitCode -eq 0) -and ([System.IO.File]::ReadAllText((Join-Path $s29b.Target 'm.txt')) -eq 'M_NEWER_VER')
    Assert-Condition -Condition $s29bOk -TestName "S29b: Chọn đúng Manifest mới nhất theo CreatedAtUtc ISO-8601 (tương thích PS 7 DateTime parsing)"

    # 29c: Kiểm tra PS 2.0 JavaScriptSerializer round-trip với Manifest thực tế (dưới StrictMode)
    [void][System.Reflection.Assembly]::LoadWithPartialName('System.Web.Extensions')
    $jss = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $s29Item = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    $s29Item.Add('Order', 1)
    $s29Item.Add('Action', 'UPDATED')
    $s29Item.Add('TargetFile', 'C:\App\a.txt')
    $s29Item.Add('BackupFile', 'C:\App\a_bk_202611211000.txt')
    $s29Item.Add('OriginalLength', 123)
    $s29Item.Add('Reverted', $false)
    $s29ItemsList = New-Object 'System.Collections.Generic.List[object]'
    $s29ItemsList.Add($s29Item)
    $s29SampleManifest = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    $s29SampleManifest.Add('SchemaVersion', '1.0')
    $s29SampleManifest.Add('TargetRoot', [string]$s29b.Target)
    $s29SampleManifest.Add('Items', $s29ItemsList)
    $s29Plain = if ($s29SampleManifest -is [PSObject]) { $s29SampleManifest.PSObject.BaseObject } else { $s29SampleManifest }
    $s29JsonStr = $jss.Serialize($s29Plain)
    $s29Deser = $jss.DeserializeObject($s29JsonStr)
    $s29cOk = ($s29Deser['SchemaVersion'] -eq '1.0') -and ($s29Deser['Items'][0]['Action'] -eq 'UPDATED') -and ([long]$s29Deser['Items'][0]['OriginalLength'] -eq 123)
    Assert-Condition -Condition $s29cOk -TestName "S29c: Fallback JSON PS 2.0 (JavaScriptSerializer) serialize/deserialize chuẩn xác"

    # ==========================================================================
    # KỊCH BẢN 30: MANIFEST THIẾU FIELD TÙY CHỌN (STRICTMODE) & ĐƯỜNG DẪN '/', '..'
    # ==========================================================================
    $s30a = New-IsolatedSandbox -Name 'Scenario30a_LegacyManifest'
    Write-TestFile -Path (Join-Path $s30a.Target 'leg.txt') -Content 'LEG_V1'
    Write-TestFile -Path (Join-Path $s30a.Update 'leg.txt') -Content 'LEG_V2'
    $null = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s30a.Target)`"", '-UpdateRoot', "`"$($s30a.Update)`"") -StdinLine 'YES'

    $s30aMan = Get-ChildItem -LiteralPath $s30a.Root -Filter 'UpdateManifest_*.json' -File | Select-Object -First 1
    $s30aObj = ([System.IO.File]::ReadAllText($s30aMan.FullName, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
    # Tạo manifest tối giản thiếu CreatedAtUtc, CreatedDirectories, Reverted, OriginalLength
    $s30aMinimal = @{
        TargetRoot = $s30aObj.TargetRoot
        Items      = @(@{
            Order      = 1
            Action     = 'UPDATED'
            TargetFile = $s30aObj.Items[0].TargetFile
            BackupFile = $s30aObj.Items[0].BackupFile
        })
    } | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($s30aMan.FullName, $s30aMinimal, (New-Object System.Text.UTF8Encoding($true)))

    $r30a = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s30a.Target)`"", '-UpdateRoot', "`"$($s30a.Update)`"") -StdinLine 'YES'
    $s30aOk = ($r30a.ExitCode -eq 0) -and ([System.IO.File]::ReadAllText((Join-Path $s30a.Target 'leg.txt')) -eq 'LEG_V1')
    Assert-Condition -Condition $s30aOk -TestName "S30a: Revert thành công Manifest thiếu trường tùy chọn dưới StrictMode 2.0 (không lỗi PropertyNotFound)"

    # 30b: Đường dẫn chứa '/' và '..'
    $s30b = New-IsolatedSandbox -Name 'Scenario30b_RelativeDotDot'
    [void][System.IO.Directory]::CreateDirectory((Join-Path $s30b.Root 'Dummy'))
    Write-TestFile -Path (Join-Path $s30b.Target 'dot.txt') -Content 'DOT_V1'
    Write-TestFile -Path (Join-Path $s30b.Update 'dot.txt') -Content 'DOT_V2'

    $slashTarget = ($s30b.Root -replace '\\', '/') + '/Dummy/../Target'
    $slashUpdate = ($s30b.Root -replace '\\', '/') + '/Dummy/../Update'
    $r30bUp = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$slashTarget`"", '-UpdateRoot', "`"$slashUpdate`"") -StdinLine 'YES'
    $r30bRev = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$slashTarget`"", '-UpdateRoot', "`"$slashUpdate`"") -StdinLine 'YES'
    $s30bOk = ($r30bUp.ExitCode -eq 0) -and ($r30bRev.ExitCode -eq 0) -and ([System.IO.File]::ReadAllText((Join-Path $s30b.Target 'dot.txt')) -eq 'DOT_V1')
    Assert-Condition -Condition $s30bOk -TestName "S30b: Chuẩn hóa chính xác đường dẫn dùng '/' và '..' cho cả Update và Revert"

    # ==========================================================================
    # KỊCH BẢN 31: BACKUP ĐỔI ĐUÔI AN TOÀN CHO .DLL / .CONFIG / .CS / .VB / .COMPILED & COLLISION
    # ==========================================================================
    $s31 = New-IsolatedSandbox -Name 'Scenario31_DllBackupRename'
    Write-TestFile -Path (Join-Path $s31.Target 'bin\Fast.Core.dll') -Content 'DLL_V1'
    Write-TestFile -Path (Join-Path $s31.Target 'Web.config') -Content 'CFG_V1'
    Write-TestFile -Path (Join-Path $s31.Target 'App_Code\Helper.cs') -Content 'CS_V1'
    Write-TestFile -Path (Join-Path $s31.Target 'bin\App.compiled') -Content 'CMP_V1'
    Write-TestFile -Path (Join-Path $s31.Target 'App_Data\fcnac.f') -Content 'F_V1'

    Write-TestFile -Path (Join-Path $s31.Update 'bin\Fast.Core.dll') -Content 'DLL_V2'
    Write-TestFile -Path (Join-Path $s31.Update 'Web.config') -Content 'CFG_V2'
    Write-TestFile -Path (Join-Path $s31.Update 'App_Code\Helper.cs') -Content 'CS_V2'
    Write-TestFile -Path (Join-Path $s31.Update 'bin\App.compiled') -Content 'CMP_V2'
    Write-TestFile -Path (Join-Path $s31.Update 'App_Data\fcnac.f') -Content 'F_V2'

    $r31a = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s31.Target)`"", '-UpdateRoot', "`"$($s31.Update)`"") -StdinLine 'YES'
    # Chạy lần 2 cùng phút để kiểm tra collision chống trùng tên cho .dll
    Write-TestFile -Path (Join-Path $s31.Update 'bin\Fast.Core.dll') -Content 'DLL_V3'
    $r31b = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s31.Target)`"", '-UpdateRoot', "`"$($s31.Update)`"") -StdinLine 'YES'

    $binDlls = @(Get-ChildItem -LiteralPath (Join-Path $s31.Target 'bin') -Filter '*.dll' -File)
    $binDllBackups = @(Get-ChildItem -LiteralPath (Join-Path $s31.Target 'bin') -Filter 'Fast.Core.dll_bk_*.bak' -File)
    $cfgBackups = @(Get-ChildItem -LiteralPath $s31.Target -Filter 'Web.config_bk_*.bak' -File)
    $csBackups = @(Get-ChildItem -LiteralPath (Join-Path $s31.Target 'App_Code') -Filter 'Helper.cs_bk_*.bak' -File)
    $fBackups = @(Get-ChildItem -LiteralPath (Join-Path $s31.Target 'App_Data') -Filter 'fcnac_bk_*.f' -File)

    $s31aOk = ($r31a.ExitCode -eq 0) -and ($r31b.ExitCode -eq 0) -and
              ($binDlls.Count -eq 1) -and ($binDllBackups.Count -eq 2) -and
              ($cfgBackups.Count -eq 2) -and ($csBackups.Count -eq 2) -and ($fBackups.Count -eq 2)
    Assert-Condition -Condition $s31aOk -TestName "S31a: Backup .dll/.config/.cs đổi đuôi thành <File>_bk_<ts>.bak (Win32 *.dll chỉ khớp 1 file), file .f giữ nguyên đuôi"

    # Revert 2 lần qua Manifest -> về đúng V1
    $r31Rev1 = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s31.Target)`"", '-UpdateRoot', "`"$($s31.Update)`"") -StdinLine 'YES'
    $r31Rev2 = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s31.Target)`"", '-UpdateRoot', "`"$($s31.Update)`"") -StdinLine 'YES'
    $s31bOk = ($r31Rev1.ExitCode -eq 0) -and ($r31Rev2.ExitCode -eq 0) -and
              ([System.IO.File]::ReadAllText((Join-Path $s31.Target 'bin\Fast.Core.dll')) -eq 'DLL_V1') -and
              ([System.IO.File]::ReadAllText((Join-Path $s31.Target 'Web.config')) -eq 'CFG_V1') -and
              ([System.IO.File]::ReadAllText((Join-Path $s31.Target 'App_Code\Helper.cs')) -eq 'CS_V1') -and
              (@(Get-ChildItem -LiteralPath (Join-Path $s31.Target 'bin') -Filter '*_bk_*' -File).Count -eq 0)
    Assert-Condition -Condition $s31bOk -TestName "S31b: Revert 2 tầng qua Manifest khôi phục chính xác Fast.Core.dll, Web.config, Helper.cs về V1 và dọn sạch backup"

    # ==========================================================================
    # KỊCH BẢN 32: FALLBACK TIMESTAMP SCAN CHO FILE BACKUP ĐỔI ĐUÔI (.DLL & .CONFIG)
    # ==========================================================================
    $s32 = New-IsolatedSandbox -Name 'Scenario32_DllFallbackRevert'
    Write-TestFile -Path (Join-Path $s32.Target 'bin\Api.dll') -Content 'API_DLL_V1'
    Write-TestFile -Path (Join-Path $s32.Target 'Web.config') -Content 'API_CFG_V1'
    Write-TestFile -Path (Join-Path $s32.Update 'bin\Api.dll') -Content 'API_DLL_V2'
    Write-TestFile -Path (Join-Path $s32.Update 'Web.config') -Content 'API_CFG_V2'

    $null = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s32.Target)`"", '-UpdateRoot', "`"$($s32.Update)`"") -StdinLine 'YES'
    # Xóa toàn bộ Manifest để ép Revert dùng Fallback Timestamp Scan
    Get-ChildItem -LiteralPath $s32.Root -Filter 'UpdateManifest_*.json' -File | Remove-Item -Force

    $r32Rev = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s32.Target)`"", '-UpdateRoot', "`"$($s32.Update)`"") -StdinLine 'YES'
    $s32Ok = ($r32Rev.ExitCode -eq 0) -and
             ([System.IO.File]::ReadAllText((Join-Path $s32.Target 'bin\Api.dll')) -eq 'API_DLL_V1') -and
             ([System.IO.File]::ReadAllText((Join-Path $s32.Target 'Web.config')) -eq 'API_CFG_V1') -and
             (@(Get-ChildItem -LiteralPath $s32.Target -Recurse -Filter '*_bk_*' -File).Count -eq 0)
    Assert-Condition -Condition $s32Ok -TestName "S32: Fallback Timestamp Scan (không có Manifest) khôi phục chính xác Api.dll_bk_* và Web.config_bk_*"

    # ==========================================================================
    # KỊCH BẢN 33: -LogDir PHẲNG NGAY CẠNH UPDATEROOT (log\) & REVERT KHÔNG CẦN UPDATEROOT
    # ==========================================================================
    $s33 = New-IsolatedSandbox -Name 'Scenario33_LogDirAndNoUpdateRoot'
    $s33LogDir = Join-Path $s33.Root 'log'
    Write-TestFile -Path (Join-Path $s33.Target 'app.f') -Content 'APP_V1'
    Write-TestFile -Path (Join-Path $s33.Update 'app.f') -Content 'APP_V2'
    Write-TestFile -Path (Join-Path $s33.Update 'Sub\new.f') -Content 'NEW_V2'

    $r33Up = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s33.Target)`"", '-UpdateRoot', "`"$($s33.Update)`"", '-LogDir', "`"$s33LogDir`"") -StdinLine 'YES'
    # Xóa sạch thư mục UpdateRoot như sau khi cập nhật xong
    Remove-Item -LiteralPath $s33.Update -Recurse -Force

    $s33UpdLogs = @(Get-ChildItem -LiteralPath $s33LogDir -Filter 'UpdateLog_*.txt' -File)
    $s33Manifests = @(Get-ChildItem -LiteralPath $s33LogDir -Filter 'UpdateManifest_*.json' -File)
    $s33SubDirs = @(Get-ChildItem -LiteralPath $s33LogDir -Directory)

    # Revert chỉ truyền -TargetRoot và -LogDir (KHÔNG truyền -UpdateRoot!)
    $r33Rev = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s33.Target)`"", '-LogDir', "`"$s33LogDir`"") -StdinLine 'YES'
    $s33RevLogs = @(Get-ChildItem -LiteralPath $s33LogDir -Filter 'RevertLog_*.txt' -File)

    $s33Ok = ($r33Up.ExitCode -eq 0) -and ($r33Rev.ExitCode -eq 0) -and
             ($s33SubDirs.Count -eq 0) -and ($s33UpdLogs.Count -eq 1) -and ($s33Manifests.Count -eq 1) -and ($s33RevLogs.Count -eq 1) -and
             ([System.IO.File]::ReadAllText((Join-Path $s33.Target 'app.f')) -eq 'APP_V1') -and
             (-not (Test-Path -LiteralPath (Join-Path $s33.Target 'Sub\new.f')))
    Assert-Condition -Condition $s33Ok -TestName "S33: -LogDir lưu phẳng trực tiếp vào thư mục log\ cạnh UpdateRoot và Revert thành công khi UpdateRoot đã bị xóa"

    # ==========================================================================
    # KỊCH BẢN 34: CHẾ ĐỘ -Quiet (PREVIEW DRY-RUN GỌN TRÊN MÀN HÌNH, LOG FILE VẪN ĐẦY ĐỦ)
    # ==========================================================================
    $s34 = New-IsolatedSandbox -Name 'Scenario34_QuietPreview'
    $s34LogDir = Join-Path $s34.Root 'QuietLogs'
    Write-TestFile -Path (Join-Path $s34.Target 'bin\Lib.dll') -Content 'Q_V1'
    Write-TestFile -Path (Join-Path $s34.Update 'bin\Lib.dll') -Content 'Q_V2'
    Write-TestFile -Path (Join-Path $s34.Update 'extra.xml') -Content 'Q_NEW'

    $r34Dry = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s34.Target)`"", '-UpdateRoot', "`"$($s34.Update)`"", '-LogDir', "`"$s34LogDir`"", '-Quiet', '-DryRun')
    $s34LogFile = Get-ChildItem -LiteralPath $s34LogDir -Recurse -Filter 'UpdateLog_*.txt' -File | Select-Object -First 1
    $s34LogText = if ($null -ne $s34LogFile) { [System.IO.File]::ReadAllText($s34LogFile.FullName, [System.Text.Encoding]::UTF8) } else { '' }

    $s34Ok = ($r34Dry.ExitCode -eq 0) -and
             ($r34Dry.StdOut -match '\[DRY-RUN\] Target:') -and
             ($r34Dry.StdOut -match '\[UPD\] bin\\Lib\.dll') -and
             ($r34Dry.StdOut -match '\[NEW\] extra\.xml') -and
             ($r34Dry.StdOut -notmatch 'PRODUCTION FILE UPDATER - EXECUTION LOG') -and
             ($s34LogText -match 'PRODUCTION FILE UPDATER - EXECUTION LOG') -and
             ($s34LogText -match '\[DRY-RUN\]')
    Assert-Condition -Condition $s34Ok -TestName "S34: Chế độ -Quiet hiện preview [UPD]/[NEW] gọn trên màn hình, ẩn banner lớn nhưng vẫn ghi đủ log ra file"

    # ==========================================================================
    # KỊCH BẢN 35: -ListHistory HIỂN THỊ DANH SÁCH LỊCH SỬ UPDATE GIỐNG GIT LOG
    # ==========================================================================
    $s35 = New-IsolatedSandbox -Name 'Scenario35_ListHistory'
    $s35LogDir = Join-Path $s35.Root 'HistLogs'
    Write-TestFile -Path (Join-Path $s35.Target 'h.txt') -Content 'H_V1'
    Write-TestFile -Path (Join-Path $s35.Update 'h.txt') -Content 'H_V2'
    $null = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s35.Target)`"", '-UpdateRoot', "`"$($s35.Update)`"", '-LogDir', "`"$s35LogDir`"", '-Quiet') -StdinLine 'YES'
    Start-Sleep -Milliseconds 1100
    Write-TestFile -Path (Join-Path $s35.Update 'h.txt') -Content 'H_V3'
    Write-TestFile -Path (Join-Path $s35.Update 'h2.txt') -Content 'H2_V3'
    $null = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$($s35.Target)`"", '-UpdateRoot', "`"$($s35.Update)`"", '-LogDir', "`"$s35LogDir`"", '-Quiet') -StdinLine 'YES'

    $r35Hist = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$($s35.Target)`"", '-LogDir', "`"$s35LogDir`"", '-ListHistory')
    $s35Ok = ($r35Hist.ExitCode -eq 0) -and ($r35Hist.StdOut -match '2 active') -and ($r35Hist.StdOut -match '\[1\].*2 file.*Moi nhat') -and ($r35Hist.StdOut -match '\[2\].*1 file')
    Assert-Condition -Condition $s35Ok -TestName "S35: -ListHistory liệt kê đúng 2 lần update còn hiệu lực theo thứ tự mới nhất trước"

    # ==========================================================================
    # KỊCH BẢN 36: TÁCH BIỆT LỊCH SỬ ĐA ỨNG DỤNG (WEB VS FASTAPISERVICE) TRONG CÙNG -LogDir
    # ==========================================================================
    $s36Root = Join-Path $TestRoot 'Scenario36_MultiApp'
    $s36LogDir = Join-Path $s36Root 'SharedHistory'
    $s36WebTarget = Join-Path $s36Root 'FastBusinessOnline'
    $s36ApiTarget = Join-Path $s36Root 'FastAPIService'
    $s36WebUpdate = Join-Path $s36Root 'Pkg\Web'
    $s36ApiUpdate = Join-Path $s36Root 'Pkg\FastAPIService'
    foreach ($d in @($s36WebTarget, $s36ApiTarget, $s36WebUpdate, $s36ApiUpdate)) { [void][System.IO.Directory]::CreateDirectory($d) }

    Write-TestFile -Path (Join-Path $s36WebTarget 'App_Data\w.f') -Content 'WEB_V1'
    Write-TestFile -Path (Join-Path $s36ApiTarget 'bin\api.dll') -Content 'API_V1'
    Write-TestFile -Path (Join-Path $s36WebUpdate 'App_Data\w.f') -Content 'WEB_V2'
    Write-TestFile -Path (Join-Path $s36ApiUpdate 'bin\api.dll') -Content 'API_V2'

    $null = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$s36WebTarget`"", '-UpdateRoot', "`"$s36WebUpdate`"", '-LogDir', "`"$s36LogDir`"", '-Quiet') -StdinLine 'YES'
    $null = Invoke-ScriptChildProcess -ScriptPath $DeployScript -Arguments @('-TargetRoot', "`"$s36ApiTarget`"", '-UpdateRoot', "`"$s36ApiUpdate`"", '-LogDir', "`"$s36LogDir`"", '-Quiet') -StdinLine 'YES'

    # Chỉ Revert FastAPIService -> Web phải giữ nguyên WEB_V2 và manifest Web vẫn còn active
    $r36RevApi = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$s36ApiTarget`"", '-LogDir', "`"$s36LogDir`"", '-Quiet') -StdinLine 'YES'
    $r36WebHist = Invoke-ScriptChildProcess -ScriptPath $RevertScript -Arguments @('-TargetRoot', "`"$s36WebTarget`"", '-LogDir', "`"$s36LogDir`"", '-ListHistory')

    $s36Ok = ($r36RevApi.ExitCode -eq 0) -and
             ([System.IO.File]::ReadAllText((Join-Path $s36ApiTarget 'bin\api.dll')) -eq 'API_V1') -and
             ([System.IO.File]::ReadAllText((Join-Path $s36WebTarget 'App_Data\w.f')) -eq 'WEB_V2') -and
             ($r36WebHist.StdOut -match '1 active')
    Assert-Condition -Condition $s36Ok -TestName "S36: Tách biệt hoàn toàn lịch sử Web & FastAPIService trong cùng -LogDir (Revert API không ảnh hưởng Web)"

    # ==========================================================================
    # KỊCH BẢN 37: BẢN ĐÓNG GÓI 1 FILE DUY NHẤT (UpdateTool.bat ĐỘC LẬP KHÔNG CẦN FILE .PS1)
    # ==========================================================================
    $singleBatSrc = Join-Path $ScriptDir 'UpdateTool.bat'
    if (Test-Path -LiteralPath $singleBatSrc -PathType Leaf) {
        $s37Root = Join-Path $TestRoot 'Scenario37_SingleFileBat'
        $s37SoloDir = Join-Path $s37Root 'SoloToolOnly'
        $s37Target = Join-Path $s37Root 'TargetApp'
        $s37Pkg = Join-Path $s37Root 'DevPkg'
        $s37Web = Join-Path $s37Pkg 'Web'
        foreach ($d in @($s37SoloDir, $s37Target, $s37Web)) { [void][System.IO.Directory]::CreateDirectory($d) }

        Write-TestFile -Path (Join-Path $s37Target 'bin\Solo.dll') -Content 'SOLO_DLL_V1'
        Write-TestFile -Path (Join-Path $s37Target 'App_Data\solo.f') -Content 'SOLO_F_V1'
        Write-TestFile -Path (Join-Path $s37Web 'bin\Solo.dll') -Content 'SOLO_DLL_V2'
        Write-TestFile -Path (Join-Path $s37Web 'App_Data\solo.f') -Content 'SOLO_F_V2'

        $utf8NoBom37 = New-Object System.Text.UTF8Encoding($false)
        $soloTemplate = [System.IO.File]::ReadAllText($singleBatSrc, $utf8NoBom37)

        # 37a: Chạy UPDATE LIVE từ thư mục chỉ có duy nhất UpdateTool.bat
        $soloUpdBat = Join-Path $s37SoloDir 'UpdateTool_Upd.bat'
        $soloUpdText = $soloTemplate `
            -replace '(?m)^set "MODE=[^"\r\n]*"', 'set "MODE=UPDATE"' `
            -replace '(?m)^set "TARGET_ROOT=[^"\r\n]*"', ('set "TARGET_ROOT={0}"' -f $s37Target) `
            -replace '(?m)^set "UPDATE_ROOT=[^"\r\n]*"', ('set "UPDATE_ROOT={0}"' -f $s37Web) `
            -replace '(?m)^set "DRY_RUN_FLAG=[^"\r\n]*"', 'set "DRY_RUN_FLAG="' `
            -replace '(?m)^pause\r?$', ''
        [System.IO.File]::WriteAllText($soloUpdBat, $soloUpdText, $utf8NoBom37)

        $psi37u = New-Object System.Diagnostics.ProcessStartInfo
        $psi37u.FileName = 'cmd.exe'
        $psi37u.Arguments = "/c `"$soloUpdBat`""
        $psi37u.RedirectStandardOutput = $true
        $psi37u.RedirectStandardError = $true
        $psi37u.RedirectStandardInput = $true
        $psi37u.UseShellExecute = $false
        $psi37u.CreateNoWindow = $false
        $p37u = New-Object System.Diagnostics.Process
        $p37u.StartInfo = $psi37u
        [void]$p37u.Start()
        $p37u.StandardInput.WriteLine('YES')
        $p37u.StandardInput.Close()
        $null = $p37u.StandardOutput.ReadToEnd()
        $null = $p37u.StandardError.ReadToEnd()
        $p37u.WaitForExit()

        $s37SibLog = Join-Path $s37Pkg 'log'
        $s37aOk = ($p37u.ExitCode -eq 0) -and
                  ([System.IO.File]::ReadAllText((Join-Path $s37Target 'bin\Solo.dll')) -eq 'SOLO_DLL_V2') -and
                  (@(Get-ChildItem -LiteralPath (Join-Path $s37Target 'bin') -Filter 'Solo.dll_bk_*.bak' -File).Count -eq 1) -and
                  (@(Get-ChildItem -LiteralPath $s37SibLog -Filter 'UpdateManifest_*.json' -File).Count -eq 1) -and
                  (@(Get-ChildItem -LiteralPath $env:TEMP -Filter '_ut_DEPLOY_*.ps1' -File).Count -eq 0)
        Assert-Condition -Condition $s37aOk -TestName "S37a: UpdateTool.bat 1 file độc lập cập nhật .dll (.bak), tạo log\ cạnh Web\ và tự xóa file tạm" -Detail "ExitCode=$($p37u.ExitCode)"

        # 37b: Chạy REVERT LIVE từ thư mục chỉ có duy nhất UpdateTool.bat
        $soloRevBat = Join-Path $s37SoloDir 'UpdateTool_Rev.bat'
        $soloRevText = $soloTemplate `
            -replace '(?m)^set "MODE=[^"\r\n]*"', 'set "MODE=REVERT"' `
            -replace '(?m)^set "TARGET_ROOT=[^"\r\n]*"', ('set "TARGET_ROOT={0}"' -f $s37Target) `
            -replace '(?m)^set "UPDATE_ROOT=[^"\r\n]*"', ('set "UPDATE_ROOT={0}"' -f $s37Web) `
            -replace '(?m)^set "DRY_RUN_FLAG=[^"\r\n]*"', 'set "DRY_RUN_FLAG="' `
            -replace '(?m)^pause\r?$', ''
        [System.IO.File]::WriteAllText($soloRevBat, $soloRevText, $utf8NoBom37)

        $psi37r = New-Object System.Diagnostics.ProcessStartInfo
        $psi37r.FileName = 'cmd.exe'
        $psi37r.Arguments = "/c `"$soloRevBat`""
        $psi37r.RedirectStandardOutput = $true
        $psi37r.RedirectStandardError = $true
        $psi37r.RedirectStandardInput = $true
        $psi37r.UseShellExecute = $false
        $psi37r.CreateNoWindow = $false
        $p37r = New-Object System.Diagnostics.Process
        $p37r.StartInfo = $psi37r
        [void]$p37r.Start()
        $p37r.StandardInput.WriteLine('YES')
        $p37r.StandardInput.Close()
        $null = $p37r.StandardOutput.ReadToEnd()
        $null = $p37r.StandardError.ReadToEnd()
        $p37r.WaitForExit()

        $s37bOk = ($p37r.ExitCode -eq 0) -and
                  ([System.IO.File]::ReadAllText((Join-Path $s37Target 'bin\Solo.dll')) -eq 'SOLO_DLL_V1') -and
                  ([System.IO.File]::ReadAllText((Join-Path $s37Target 'App_Data\solo.f')) -eq 'SOLO_F_V1') -and
                  (@(Get-ChildItem -LiteralPath $s37SibLog -Filter 'RevertLog_*.txt' -File).Count -eq 1) -and
                  (@(Get-ChildItem -LiteralPath $env:TEMP -Filter '_ut_REVERT_*.ps1' -File).Count -eq 0)
        Assert-Condition -Condition $s37bOk -TestName "S37b: UpdateTool.bat 1 file độc lập hoàn tác về V1, ghi RevertLog vào log\ và tự xóa file tạm" -Detail "ExitCode=$($p37r.ExitCode)"
    }
}
finally {
    Write-Host ""
    Write-Host "================================================================================" -ForegroundColor Cyan
    Write-Host ("  KẾT QUẢ KIỂM THỬ: {0} PASS | {1} FAIL" -f $Script:PassCount, $Script:FailCount) -ForegroundColor $(if ($Script:FailCount -eq 0) { 'Green' } else { 'Red' })
    Write-Host "================================================================================" -ForegroundColor Cyan

    if ($Script:FailCount -eq 0) {
        if (Test-Path -LiteralPath $TestRoot) {
            Remove-Item -LiteralPath $TestRoot -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host "  Đã dọn sạch thư mục sandbox tạm: $TestRoot" -ForegroundColor Gray
        }
    }
    else {
        Write-Host "  Giữ lại thư mục sandbox để kiểm tra lỗi: $TestRoot" -ForegroundColor Yellow
    }
}

if ($Script:FailCount -gt 0) {
    exit 1
}
exit 0
