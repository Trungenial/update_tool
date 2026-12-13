@echo off
chcp 65001 >nul 2>&1
setlocal EnableExtensions

:: ==============================================================================
:: UPDATE TOOL ALL-IN-ONE (1 FILE DUY NHAT: UPDATE + REVERT)
::   - Keo tha thu muc nguon (VD: Web, FastAPIService) len UpdateTool.bat -> Update ngay.
::   - Bam dup UpdateTool.bat -> chon [1] Update hoac [2] Revert.
::   - Log & Manifest tu dong luu vao thu muc "log" nam NGAY CANH thu muc UpdateRoot.
:: ==============================================================================
set "MODE="
set "TARGET_ROOT="
set "UPDATE_ROOT="
set "LOG_DIR=AUTO"
set "MANIFEST_PATH="
set "BACKUP_TIMESTAMP="
set "KEEP_BACKUP_FLAG="
set "QUIET_FLAG=-Quiet"
set "DRY_RUN_FLAG=AUTO"

set "SCRIPT_DIR=%~dp0"
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS_EXE%" set "PS_EXE=powershell.exe"
set "TMP_PS="

:: ==============================================================================
:: XAC DINH CHE DO (KEO-THA = TU VAO UPDATE; BAM DUP = MENU 2 DONG)
:: ==============================================================================
if not "%~1"=="" (
    if not defined MODE set "MODE=UPDATE"
    if /i "%MODE%"=="UPDATE" set "UPDATE_ROOT=%~1"
    if /i "%MODE%"=="REVERT" call :HandleDropRevert "%~1" TARGET_ROOT UPDATE_ROOT
)

if not defined MODE (
    echo   [1] Cap nhat - Update  [Enter]
    echo   [2] Hoan tac - Revert
    set "MENU_CHOICE="
    set /p "MENU_CHOICE=Chon che do [1/2]: "
)
if not defined MODE (
    if "%MENU_CHOICE%"=="2" (
        set "MODE=REVERT"
    ) else (
        set "MODE=UPDATE"
    )
)

if /i "%MODE%"=="REVERT" goto :ModeRevert

:: ==============================================================================
:: CHE DO 1: UPDATE
:: ==============================================================================
:ModeUpdate
if not defined UPDATE_ROOT (
    for %%D in (Web FastAPIService App_Data data) do (
        if not defined UPDATE_ROOT if exist "%SCRIPT_DIR%%%D\" set "UPDATE_ROOT=%SCRIPT_DIR%%%D"
    )
)
if not defined UPDATE_ROOT (
    set /p "UPDATE_ROOT=Nhap hoac keo-tha thu muc nguon (VD: Web, FastAPIService): "
)
if defined UPDATE_ROOT set "UPDATE_ROOT=%UPDATE_ROOT:"=%"
call :StripTrailingSlash UPDATE_ROOT
if not defined UPDATE_ROOT (
    echo [CANCELLED] Chua chi dinh thu muc UpdateRoot.
    set "EXIT_CODE=1"
    goto :CleanupAndExit
)

call :GetLeafName UPDATE_ROOT UPDATE_LEAF
set "TARGETS_STORE=%LOCALAPPDATA%\WinAppCache\_targets"
set "TARGET_MEM_FILE=%TARGETS_STORE%\last_%UPDATE_LEAF%.txt"
set "SAVED_TARGET="

if defined TARGET_ROOT goto :UpdateTargetResolved
if exist "%TARGET_MEM_FILE%" (
    for /f "usebackq delims=" %%T in ("%TARGET_MEM_FILE%") do (
        if not defined SAVED_TARGET set "SAVED_TARGET=%%T"
    )
)
echo Nguon  : %UPDATE_ROOT%
if defined SAVED_TARGET (
    echo Target : [Enter = %SAVED_TARGET%]
    set /p "TARGET_INPUT=Nhap TargetRoot moi (hoac Enter dung lai): "
) else (
    set /p "TARGET_INPUT=Nhap duong dan TargetRoot (VD: D:\FAST\PRO\FastBusinessOnline): "
)
if defined TARGET_INPUT (
    set "TARGET_ROOT=%TARGET_INPUT:"=%"
) else (
    set "TARGET_ROOT=%SAVED_TARGET%"
)

:UpdateTargetResolved
if defined TARGET_ROOT set "TARGET_ROOT=%TARGET_ROOT:"=%"
call :StripTrailingSlash TARGET_ROOT
if not defined TARGET_ROOT (
    echo [CANCELLED] Chua chi dinh thu muc TargetRoot.
    set "EXIT_CODE=1"
    goto :CleanupAndExit
)

if /i "%LOG_DIR%"=="AUTO" (
    call :GetParentDir UPDATE_ROOT UPDATE_PARENT
    call :SetSiblingLogDir UPDATE_PARENT LOG_DIR
)
if defined LOG_DIR call :StripTrailingSlash LOG_DIR
set "ARG_LOGDIR="
if defined LOG_DIR set ARG_LOGDIR=-LogDir "%LOG_DIR%"

call :ExtractEmbedded DEPLOY TMP_PS
if not "%ERRORLEVEL%"=="0" (
    echo [ERROR] Khong the khoi tao script Deploy tam thoi.
    set "EXIT_CODE=1"
    goto :CleanupAndExit
)

if /i not "%DRY_RUN_FLAG%"=="AUTO" goto :UpdateSingleMode

"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%TMP_PS%" -TargetRoot "%TARGET_ROOT%" -UpdateRoot "%UPDATE_ROOT%" %ARG_LOGDIR% %QUIET_FLAG% -DryRun
set "EXIT_CODE=%ERRORLEVEL%"
if not "%EXIT_CODE%"=="0" (
    echo [STOP] DryRun co loi [ExitCode=%EXIT_CODE%]. Khong chay LIVE.
    goto :CleanupAndExit
)
call :SaveTargetMemory
echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%TMP_PS%" -TargetRoot "%TARGET_ROOT%" -UpdateRoot "%UPDATE_ROOT%" %ARG_LOGDIR% %QUIET_FLAG%
set "EXIT_CODE=%ERRORLEVEL%"
goto :CleanupAndExit

:UpdateSingleMode
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%TMP_PS%" -TargetRoot "%TARGET_ROOT%" -UpdateRoot "%UPDATE_ROOT%" %ARG_LOGDIR% %QUIET_FLAG% %DRY_RUN_FLAG%
set "EXIT_CODE=%ERRORLEVEL%"
if "%EXIT_CODE%"=="0" call :SaveTargetMemory
goto :CleanupAndExit

:: ==============================================================================
:: CHE DO 2: REVERT
:: ==============================================================================
:ModeRevert
if not defined TARGET_ROOT (
    call :PickRememberedTarget TARGET_ROOT UPDATE_ROOT
)
if not defined TARGET_ROOT (
    set /p "TARGET_ROOT=Nhap duong dan TargetRoot can hoan tac: "
)
if defined TARGET_ROOT set "TARGET_ROOT=%TARGET_ROOT:"=%"
if defined UPDATE_ROOT set "UPDATE_ROOT=%UPDATE_ROOT:"=%"
call :StripTrailingSlash TARGET_ROOT
if defined UPDATE_ROOT call :StripTrailingSlash UPDATE_ROOT
if defined MANIFEST_PATH call :StripTrailingSlash MANIFEST_PATH

if not defined TARGET_ROOT (
    echo [CANCELLED] Chua chi dinh thu muc TargetRoot.
    set "EXIT_CODE=1"
    goto :CleanupAndExit
)

if /i "%LOG_DIR%"=="AUTO" (
    if defined UPDATE_ROOT (
        call :GetParentDir UPDATE_ROOT UPDATE_PARENT
        call :SetSiblingLogDir UPDATE_PARENT LOG_DIR
    ) else (
        set "LOG_DIR="
    )
)
if defined LOG_DIR call :StripTrailingSlash LOG_DIR

set "ARG_UPDATE="
if defined UPDATE_ROOT set ARG_UPDATE=-UpdateRoot "%UPDATE_ROOT%"
set "ARG_LOGDIR="
if defined LOG_DIR set ARG_LOGDIR=-LogDir "%LOG_DIR%"
set "ARG_MANIFEST="
if defined MANIFEST_PATH set ARG_MANIFEST=-ManifestPath "%MANIFEST_PATH%"
set "ARG_TS="
if defined BACKUP_TIMESTAMP set ARG_TS=-BackupTimestamp "%BACKUP_TIMESTAMP%"

call :ExtractEmbedded REVERT TMP_PS
if not "%ERRORLEVEL%"=="0" (
    echo [ERROR] Khong the khoi tao script Revert tam thoi.
    set "EXIT_CODE=1"
    goto :CleanupAndExit
)

if /i not "%DRY_RUN_FLAG%"=="AUTO" goto :RevertSingleMode

"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%TMP_PS%" -TargetRoot "%TARGET_ROOT%" %ARG_UPDATE% %ARG_LOGDIR% -ListHistory
echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%TMP_PS%" -TargetRoot "%TARGET_ROOT%" %ARG_UPDATE% %ARG_LOGDIR% %ARG_MANIFEST% %ARG_TS% %KEEP_BACKUP_FLAG% %QUIET_FLAG% -DryRun
set "EXIT_CODE=%ERRORLEVEL%"
if not "%EXIT_CODE%"=="0" (
    echo [STOP] DryRun Revert co loi hoac khong co du lieu [ExitCode=%EXIT_CODE%].
    goto :CleanupAndExit
)
echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%TMP_PS%" -TargetRoot "%TARGET_ROOT%" %ARG_UPDATE% %ARG_LOGDIR% %ARG_MANIFEST% %ARG_TS% %KEEP_BACKUP_FLAG% %QUIET_FLAG%
set "EXIT_CODE=%ERRORLEVEL%"
goto :CleanupAndExit

:RevertSingleMode
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%TMP_PS%" -TargetRoot "%TARGET_ROOT%" %ARG_UPDATE% %ARG_LOGDIR% %ARG_MANIFEST% %ARG_TS% %KEEP_BACKUP_FLAG% %QUIET_FLAG% %DRY_RUN_FLAG%
set "EXIT_CODE=%ERRORLEVEL%"

:CleanupAndExit
if defined TMP_PS (
    if exist "%TMP_PS%" del /f /q "%TMP_PS%" >nul 2>&1
)
echo.
echo [EXIT CODE: %EXIT_CODE%]
pause
exit /b %EXIT_CODE%

:: ==============================================================================
:: HAM NOI BO (EXTRACTOR & PATH HELPERS)
:: ==============================================================================
:ExtractEmbedded
setlocal EnableDelayedExpansion
set "kind=%~1"
set "outFile=%TEMP%\_ut_!kind!_!RANDOM!_!RANDOM!.ps1"
set "UT_SELF=%~f0"
set "UT_OUT=!outFile!"
set "UT_M1=###_EMBED_"
set "UT_M1=!UT_M1!!kind!_START_###"
set "UT_M2=###_EMBED_"
set "UT_M2=!UT_M2!!kind!_END_###"
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -Command "$s=[System.IO.File]::ReadAllText($env:UT_SELF,[System.Text.Encoding]::UTF8);$a=$s.IndexOf($env:UT_M1);$b=$s.IndexOf($env:UT_M2);if($a -lt 0 -or $b -le $a){exit 1};$c=$s.Substring($a+$env:UT_M1.Length,$b-$a-$env:UT_M1.Length).TrimStart([char]13,[char]10);[System.IO.File]::WriteAllText($env:UT_OUT,$c,(New-Object System.Text.UTF8Encoding($true)))"
if not "%ERRORLEVEL%"=="0" (
    endlocal
    exit /b 1
)
for /f "delims=" %%F in ("!outFile!") do (
    endlocal
    set "%~2=%%~F"
)
exit /b 0

:SaveTargetMemory
if not exist "%TARGETS_STORE%" mkdir "%TARGETS_STORE%" >nul 2>&1
(
    echo %TARGET_ROOT%
    echo %UPDATE_ROOT%
)>"%TARGET_MEM_FILE%"
exit /b 0

:HandleDropRevert
setlocal EnableDelayedExpansion
set "drop=%~1"
if "!drop:~-1!"=="\" if not "!drop:~3!"=="" set "drop=!drop:~0,-1!"
for %%I in ("!drop!") do (
    set "par=%%~dpI"
    set "leaf=%%~nxI"
)
if "!par:~-1!"=="\" if not "!par:~3!"=="" set "par=!par:~0,-1!"
set "sibLog=!par!\log"
if exist "!sibLog!\" (
    set "memFile=%LOCALAPPDATA%\WinAppCache\_targets\last_!leaf: =_!.txt"
    set "savedTgt="
    if exist "!memFile!" (
        for /f "usebackq delims=" %%T in ("!memFile!") do (
            if not defined savedTgt set "savedTgt=%%T"
        )
    )
    for /f "delims=" %%U in ("!drop!") do (
        if defined savedTgt (
            for /f "delims=" %%T in ("!savedTgt!") do (
                endlocal
                set "%~2=%%~T"
                set "%~3=%%~U"
                exit /b 0
            )
        ) else (
            endlocal
            set "%~3=%%~U"
            exit /b 0
        )
    )
)
for /f "delims=" %%T in ("!drop!") do (
    endlocal
    set "%~2=%%~T"
)
exit /b 0

:PickRememberedTarget
setlocal EnableDelayedExpansion
set "store=%LOCALAPPDATA%\WinAppCache\_targets"
if not exist "!store!" (
    endlocal
    exit /b 0
)
set "cnt=0"
for %%F in ("!store!\last_*.txt") do (
    set "tgt="
    set "src="
    for /f "usebackq delims=" %%T in ("%%~fF") do (
        if not defined tgt (
            set "tgt=%%T"
        ) else if not defined src (
            set "src=%%T"
        )
    )
    if defined tgt (
        set /a cnt+=1
        set "item_!cnt!=!tgt!"
        set "src_!cnt!=!src!"
        if defined src (
            echo   [!cnt!] !src! -^> !tgt!
        ) else (
            echo   [!cnt!] !tgt!
        )
    )
)
if "!cnt!"=="0" (
    endlocal
    exit /b 0
)
set "choice="
set /p "choice=Chon so [Enter = 1] hoac dan duong dan TargetRoot khac: "
if "!choice!"=="" set "choice=1"
if defined item_!choice! (
    call set "pickedTgt=%%item_!choice!%%"
    call set "pickedSrc=%%src_!choice!%%"
    for /f "delims=" %%V in ("!pickedTgt!") do (
        if defined pickedSrc (
            for /f "delims=" %%S in ("!pickedSrc!") do (
                endlocal
                set "%~1=%%~V"
                set "%~2=%%~S"
                exit /b 0
            )
        ) else (
            endlocal
            set "%~1=%%~V"
            exit /b 0
        )
    )
)
set "choice=!choice:"=!"
for /f "delims=" %%V in ("!choice!") do (
    endlocal
    set "%~1=%%~V"
)
exit /b 0

:GetParentDir
setlocal EnableDelayedExpansion
set "p=!%~1!"
for %%I in ("!p!") do set "par=%%~dpI"
if "!par:~-1!"=="\" (
    if not "!par:~3!"=="" set "par=!par:~0,-1!"
)
for /f "delims=" %%P in ("!par!") do (
    endlocal
    set "%~2=%%~P"
)
exit /b 0

:SetSiblingLogDir
setlocal EnableDelayedExpansion
set "par=!%~1!"
if "!par:~-1!"=="\" (
    set "out=!par!log"
) else (
    set "out=!par!\log"
)
for /f "delims=" %%O in ("!out!") do (
    endlocal
    set "%~2=%%~O"
)
exit /b 0

:GetLeafName
setlocal EnableDelayedExpansion
set "p=!%~1!"
for %%I in ("!p!") do set "leaf=%%~nxI"
if "!leaf!"=="" set "leaf=Default"
set "leaf=!leaf: =_!"
for /f "delims=" %%L in ("!leaf!") do (
    endlocal
    set "%~2=%%~L"
)
exit /b 0

:StripTrailingSlash
setlocal EnableDelayedExpansion
set "val=!%~1!"
if not defined val (
    endlocal
    exit /b 0
)
:StripLoop
if "!val!"=="" goto :StripDone
set "last=!val:~-1!"
if "!last!"=="\" (
    if "!val:~1,2!"==":\" if "!val:~3!"=="" goto :StripDone
    set "val=!val:~0,-1!"
    goto :StripLoop
)
if "!last!"=="/" (
    set "val=!val:~0,-1!"
    goto :StripLoop
)
:StripDone
for /f "delims=" %%V in ("!val!") do (
    endlocal
    set "%~1=%%~V"
)
exit /b 0

###_EMBED_DEPLOY_START_###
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

    [Parameter(Mandatory = $false, HelpMessage = "Thư mục lưu Log và Manifest (mặc định: thư mục cha của UpdateRoot)")]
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

    $UpdateParentDir = Split-Path -Path $ResolvedUpdate -Parent
    if ([string]::IsNullOrEmpty($UpdateParentDir)) {
        $UpdateParentDir = $ResolvedUpdate
    }

    if (-not [string]::IsNullOrEmpty($ResolvedLogDir)) {
        $EffectiveLogDir = $ResolvedLogDir
        if (-not (Test-Path -LiteralPath $EffectiveLogDir -PathType Container)) {
            [void][System.IO.Directory]::CreateDirectory($EffectiveLogDir)
        }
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

###_EMBED_DEPLOY_END_###

###_EMBED_REVERT_START_###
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

    [Parameter(Mandatory = $false, HelpMessage = "Thư mục lưu Log và Manifest")]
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
}

if ([string]::IsNullOrEmpty($ResolvedUpdate) -and [string]::IsNullOrEmpty($ResolvedLogDir) -and
    [string]::IsNullOrEmpty($ManifestPath) -and [string]::IsNullOrEmpty($BackupTimestamp)) {
    Write-Host "[PRE-FLIGHT ERROR] Cần chỉ định ít nhất một trong các tham số: -UpdateRoot, -LogDir, -ManifestPath hoặc -BackupTimestamp." -ForegroundColor Red
    exit 1
}

$ManifestSearchDirs = New-Object System.Collections.Generic.List[string]
if (-not [string]::IsNullOrEmpty($ResolvedLogDir)) {
    $ManifestSearchDirs.Add($ResolvedLogDir)
}
if (-not [string]::IsNullOrEmpty($UpdateParentDir)) {
    $ManifestSearchDirs.Add((Join-Path -Path $UpdateParentDir -ChildPath 'log'))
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

    if (-not [string]::IsNullOrEmpty($ResolvedLogDir)) {
        $EffectiveLogDir = $ResolvedLogDir
        if (-not (Test-Path -LiteralPath $EffectiveLogDir -PathType Container)) {
            [void][System.IO.Directory]::CreateDirectory($EffectiveLogDir)
        }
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

###_EMBED_REVERT_END_###
