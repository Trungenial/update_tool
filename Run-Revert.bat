@echo off
chcp 65001 >nul 2>&1
setlocal EnableExtensions

:: ==============================================================================
:: CAU HINH HOAN TAC / REVERT (DOC LOG & MANIFEST TU THU MUC "log" CANH UPDATE_ROOT)
:: ==============================================================================
set "TARGET_ROOT="
set "UPDATE_ROOT="

:: THU MUC CHUA LOG VA MANIFEST:
::   - "AUTO" : Tu dong doc va ghi vao thu muc "log" nam NGAY CANH UpdateRoot.
::   - ""     : Doc va ghi o thu muc cha cua UpdateRoot.
set "LOG_DIR=AUTO"

:: TUY CHON NGUON HOAN TAC (DE TRONG DE TU DONG CHON PHIEN CAP NHAT MOI NHAT):
set "MANIFEST_PATH="
set "BACKUP_TIMESTAMP="

:: GIU LAI FILE BACKUP SAU KHI RESTORE ("" = xoa sau khi restore; "-KeepBackup" = giu lai):
set "KEEP_BACKUP_FLAG="

:: CHE DO HIEN THI GON:
set "QUIET_FLAG=-Quiet"

:: CHE DO CHAY:
::   - "AUTO"    : Hien lich su + DryRun preview -> OK thi hoi YES chay THAT luon.
::   - "-DryRun" : Chi chay thu (DryRun).
::   - ""        : Chay THAT (LIVE) luon (van hoi YES).
set "DRY_RUN_FLAG=AUTO"

:: ==============================================================================
:: XAC DINH POWERSHELL.EXE & FILE SCRIPT
:: ==============================================================================
set "SCRIPT_DIR=%~dp0"
set "PS_SCRIPT=%SCRIPT_DIR%Revert-Update.ps1"
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS_EXE%" set "PS_EXE=powershell.exe"

if not exist "%PS_SCRIPT%" (
    echo [ERROR] Khong tim thay file script: "%PS_SCRIPT%"
    pause
    exit /b 1
)

:: ==============================================================================
:: BUOC 1: XAC DINH TARGET_ROOT & UPDATE_ROOT
::   - Keo tha thu muc Update (co thu muc "log" canh no) HOAC keo tha TargetRoot.
::   - Hoac bam dup de chon tu danh sach da nho (Full UpdateRoot -> TargetRoot).
:: ==============================================================================
if not "%~1"=="" (
    call :HandleDropArg "%~1" TARGET_ROOT UPDATE_ROOT
)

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
    pause
    exit /b 1
)

:: ==============================================================================
:: BUOC 2: XAC DINH THU MUC LOG (MAC DINH: THU MUC "log" NAM CANH UPDATE_ROOT)
:: ==============================================================================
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

:: ==============================================================================
:: BUOC 3: HIEN LICH SU (GIT LOG) -> DRY-RUN PREVIEW -> CHAY LIVE
:: ==============================================================================
if /i not "%DRY_RUN_FLAG%"=="AUTO" goto :RunSingleMode

"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -TargetRoot "%TARGET_ROOT%" %ARG_UPDATE% %ARG_LOGDIR% -ListHistory
echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -TargetRoot "%TARGET_ROOT%" %ARG_UPDATE% %ARG_LOGDIR% %ARG_MANIFEST% %ARG_TS% %KEEP_BACKUP_FLAG% %QUIET_FLAG% -DryRun
set "EXIT_CODE=%ERRORLEVEL%"
if not "%EXIT_CODE%"=="0" (
    echo [STOP] DryRun Revert co loi hoac khong co du lieu [ExitCode=%EXIT_CODE%].
    pause
    exit /b %EXIT_CODE%
)
echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -TargetRoot "%TARGET_ROOT%" %ARG_UPDATE% %ARG_LOGDIR% %ARG_MANIFEST% %ARG_TS% %KEEP_BACKUP_FLAG% %QUIET_FLAG%
set "EXIT_CODE=%ERRORLEVEL%"
goto :Done

:RunSingleMode
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -TargetRoot "%TARGET_ROOT%" %ARG_UPDATE% %ARG_LOGDIR% %ARG_MANIFEST% %ARG_TS% %KEEP_BACKUP_FLAG% %QUIET_FLAG% %DRY_RUN_FLAG%
set "EXIT_CODE=%ERRORLEVEL%"

:Done
echo.
echo [EXIT CODE: %EXIT_CODE%]
pause
exit /b %EXIT_CODE%

:HandleDropArg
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
