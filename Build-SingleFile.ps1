<#
.SYNOPSIS
    Đóng gói Deploy-Update.ps1 và Revert-Update.ps1 thành DUY NHẤT 1 file UpdateTool.bat (tự chạy không cần file phụ).
.DESCRIPTION
    - Tạo file UpdateTool.bat chuẩn UTF-8 without BOM + CRLF để cmd.exe chạy ổn định trên mọi Windows Server.
    - Nhúng nguyên văn code PowerShell (không Base64, không obfuscate, không iex) ở cuối file sau nhãn exit /b.
    - Hỗ trợ kéo-thả thư mục Web / FastAPIService lên UpdateTool.bat để chạy thẳng Update,
      hoặc bấm đúp để chọn menu [1] Update / [2] Revert.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Build-SingleFile.ps1
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$OutputPath
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Path $MyInvocation.MyCommand.Path -Parent
$DeployPath = Join-Path -Path $ScriptDir -ChildPath 'Deploy-Update.ps1'
$RevertPath = Join-Path -Path $ScriptDir -ChildPath 'Revert-Update.ps1'

if ([string]::IsNullOrEmpty($OutputPath)) {
    $OutputPath = Join-Path -Path $ScriptDir -ChildPath 'UpdateTool.bat'
}

foreach ($req in @($DeployPath, $RevertPath)) {
    if (-not (Test-Path -LiteralPath $req -PathType Leaf)) {
        throw "Không tìm thấy file nguồn bắt buộc: '$req'"
    }
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$deployContent = [System.IO.File]::ReadAllText($DeployPath, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF)
$revertContent = [System.IO.File]::ReadAllText($RevertPath, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF)

$mDeployStart = '###_EMBED_DEPLOY_START_###'
$mDeployEnd   = '###_EMBED_DEPLOY_END_###'
$mRevertStart = '###_EMBED_REVERT_START_###'
$mRevertEnd   = '###_EMBED_REVERT_END_###'

$batHeader = @'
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
'@

$combined = @(
    $batHeader
    ""
    $mDeployStart
    $deployContent
    $mDeployEnd
    ""
    $mRevertStart
    $revertContent
    $mRevertEnd
    ""
) -join "`r`n"

# Chuẩn hóa toàn bộ xuống dòng thành CRLF và ghi UTF-8 without BOM cho .bat
$combinedCrlf = ($combined -replace "`r`n", "`n") -replace "`n", "`r`n"
[System.IO.File]::WriteAllText($OutputPath, $combinedCrlf, $utf8NoBom)

$outInfo = Get-Item -LiteralPath $OutputPath
Write-Host ("[BUILD OK] Đã đóng gói 1 file duy nhất: {0} ({1:N0} bytes)" -f $outInfo.FullName, $outInfo.Length) -ForegroundColor Green
