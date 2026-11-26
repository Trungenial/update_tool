@echo off
chcp 65001 >nul 2>&1
setlocal EnableExtensions

:: ==============================================================================
:: CAU HINH HOAN TAC / REVERT PRODUCTION (CHINH SUA CAC BIEN BEN DUOI NEU CAN)
:: ==============================================================================
set "TARGET_ROOT=D:\FAST\PRO\FastBusinessOnline\App_Data"
set "UPDATE_ROOT=D:\FAST\PRO\FastBusinessOnline\App_Data2"

:: TUY CHON NGUON HOAN TAC (DE TRONG DE TU DONG CHON PHIEN CAP NHAT MOI NHAT):
::   - Neu muon chi dinh file Manifest cu the, nhap duong dan vao MANIFEST_PATH.
::   - Neu khong con Manifest va muon chi dinh moc backup (VD: 202611210831), nhap vao BACKUP_TIMESTAMP.
set "MANIFEST_PATH="
set "BACKUP_TIMESTAMP="

:: GIU LAI FILE BACKUP SAU KHI RESTORE:
::   - De xoa file *_bk_* sau khi restore thanh cong: giu nguyen  set "KEEP_BACKUP_FLAG="
::   - De giu lai file *_bk_* sau khi restore: doi thanh           set "KEEP_BACKUP_FLAG=-KeepBackup"
set "KEEP_BACKUP_FLAG="

:: CHE DO CHAY THU (DRY-RUN) - MAC DINH BAT DE AN TOAN:
::   - De chay thu: giu nguyen dong  set "DRY_RUN_FLAG=-DryRun"
::   - De chay THAT (LIVE): doi thanh  set "DRY_RUN_FLAG="
set "DRY_RUN_FLAG=-DryRun"

:: ==============================================================================
:: CHUAN HOA DUONG DAN & XAC DINH POWERSHELL.EXE
:: ==============================================================================
call :StripTrailingSlash TARGET_ROOT
call :StripTrailingSlash UPDATE_ROOT
if defined MANIFEST_PATH call :StripTrailingSlash MANIFEST_PATH

set "SCRIPT_DIR=%~dp0"
set "PS_SCRIPT=%SCRIPT_DIR%Revert-Update.ps1"
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS_EXE%" set "PS_EXE=powershell.exe"

if not exist "%PS_SCRIPT%" (
    echo [ERROR] Khong tim thay file script: "%PS_SCRIPT%"
    pause
    exit /b 1
)

set "ARG_MANIFEST="
if defined MANIFEST_PATH set ARG_MANIFEST=-ManifestPath "%MANIFEST_PATH%"
set "ARG_TS="
if defined BACKUP_TIMESTAMP set ARG_TS=-BackupTimestamp "%BACKUP_TIMESTAMP%"

echo ==============================================================================
echo   PRODUCTION FILE REVERT / ROLLBACK LAUNCHER
echo ==============================================================================
echo   TargetRoot : "%TARGET_ROOT%"
echo   UpdateRoot : "%UPDATE_ROOT%"
if defined DRY_RUN_FLAG (
    echo   Che do     : DRY-RUN [Chay thu an toan - khong sua/xoa file that]
) else (
    echo   Che do     : LIVE [Chay that - se yeu cau nhap YES de xac nhan]
)
echo ==============================================================================
echo.

"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -TargetRoot "%TARGET_ROOT%" -UpdateRoot "%UPDATE_ROOT%" %ARG_MANIFEST% %ARG_TS% %KEEP_BACKUP_FLAG% %DRY_RUN_FLAG%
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
