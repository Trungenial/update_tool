@echo off
chcp 65001 >nul 2>&1
setlocal EnableExtensions

:: ==============================================================================
:: CAU HINH CHAY CAP NHAT PRODUCTION (CHINH SUA 2 BIEN BEN DUOI CHO TUNG SERVER)
:: ==============================================================================
set "TARGET_ROOT=D:\FAST\PRO\FastBusinessOnline\App_Data"
set "UPDATE_ROOT=D:\FAST\PRO\FastBusinessOnline\App_Data2"

:: CHE DO CHAY THU (DRY-RUN) - MAC DINH BAT DE AN TOAN:
::   - De chay thu (khong sua/xoa/ghi file that): giu nguyen dong  set "DRY_RUN_FLAG=-DryRun"
::   - De chay THAT (LIVE) sau khi da kiem tra log Dry-Run: doi thanh  set "DRY_RUN_FLAG="
set "DRY_RUN_FLAG=-DryRun"

:: ==============================================================================
:: CHUAN HOA DUONG DAN & XAC DINH POWERSHELL.EXE
:: ==============================================================================
call :StripTrailingSlash TARGET_ROOT
call :StripTrailingSlash UPDATE_ROOT

set "SCRIPT_DIR=%~dp0"
set "PS_SCRIPT=%SCRIPT_DIR%Deploy-Update.ps1"
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS_EXE%" set "PS_EXE=powershell.exe"

if not exist "%PS_SCRIPT%" (
    echo [ERROR] Khong tim thay file script: "%PS_SCRIPT%"
    pause
    exit /b 1
)

echo ==============================================================================
echo   PRODUCTION FILE UPDATER LAUNCHER
echo ==============================================================================
echo   TargetRoot : "%TARGET_ROOT%"
echo   UpdateRoot : "%UPDATE_ROOT%"
if defined DRY_RUN_FLAG (
    echo   Che do     : DRY-RUN [Chay thu an toan - khong ghi file that]
) else (
    echo   Che do     : LIVE [Chay that - se yeu cau nhap YES de xac nhan]
)
echo ==============================================================================
echo.

"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -TargetRoot "%TARGET_ROOT%" -UpdateRoot "%UPDATE_ROOT%" %DRY_RUN_FLAG%
set "EXIT_CODE=%ERRORLEVEL%"

echo.
echo ==============================================================================
echo   Ket thuc voi ma thoat (Exit Code): %EXIT_CODE%
echo ==============================================================================
pause
exit /b %EXIT_CODE%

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
