@echo off
chcp 65001 >nul 2>&1
setlocal EnableExtensions

:: ==============================================================================
:: CAU HINH NHANH (KHONG CAN SUA MOI LAN UPDATE - HO TRO KEO THA & TU NHO TARGET)
::   - Keo tha thu muc nguon (VD: Web, FastAPIService) len Run-Update.bat de chay ngay.
::   - Hoac bam dup: tu tim Web / FastAPIService / data canh file .bat, tu nho TargetRoot.
:: ==============================================================================
set "TARGET_ROOT="
set "UPDATE_ROOT="

:: THU MUC LUU LOG VA MANIFEST:
::   - "AUTO" : Tu dong tao thu muc "log" nam NGAY CANH thu muc UpdateRoot (VD: ...\Web -> ...\log).
::   - ""     : Luu truc tiep o thu muc cha cua UpdateRoot (khong tao thu muc con log).
::   - Hoac nhap duong dan cu the neu muon luu o noi khac.
set "LOG_DIR=AUTO"

:: CHE DO HIEN THI GON (TRANG DEN, XEM TRUOC DRYRUN NGAY TREN MAN HINH):
::   - Giu "-Quiet" de hien thi gon; doi thanh "" de xem day du tung dong log.
set "QUIET_FLAG=-Quiet"

:: CHE DO CHAY:
::   - "AUTO"    : Tu chay DryRun hien preview truoc -> OK thi hoi YES chay THAT luon.
::   - "-DryRun" : Chi chay thu (DryRun), khong hoi chay that.
::   - ""        : Chay THAT (LIVE) luon (van hoi YES).
set "DRY_RUN_FLAG=AUTO"

:: ==============================================================================
:: XAC DINH POWERSHELL.EXE & FILE SCRIPT
:: ==============================================================================
set "SCRIPT_DIR=%~dp0"
set "PS_SCRIPT=%SCRIPT_DIR%Deploy-Update.ps1"
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS_EXE%" set "PS_EXE=powershell.exe"

if not exist "%PS_SCRIPT%" (
    echo [ERROR] Khong tim thay file script: "%PS_SCRIPT%"
    pause
    exit /b 1
)

:: ==============================================================================
:: BUOC 1: XAC DINH UPDATE_ROOT (KEO-THA > CAU HINH SAN > TU DONG TIM > NHAP)
:: ==============================================================================
if not "%~1"=="" set "UPDATE_ROOT=%~1"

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
    pause
    exit /b 1
)

:: ==============================================================================
:: BUOC 2: XAC DINH TARGET_ROOT (TU NHO THEO TEN THU MUC NGUON)
:: ==============================================================================
call :GetLeafName UPDATE_ROOT UPDATE_LEAF
set "TARGETS_STORE=%LOCALAPPDATA%\WinAppCache\_targets"
set "TARGET_MEM_FILE=%TARGETS_STORE%\last_%UPDATE_LEAF%.txt"
set "SAVED_TARGET="

if defined TARGET_ROOT goto :TargetResolved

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

:TargetResolved

if defined TARGET_ROOT set "TARGET_ROOT=%TARGET_ROOT:"=%"
call :StripTrailingSlash TARGET_ROOT

if not defined TARGET_ROOT (
    echo [CANCELLED] Chua chi dinh thu muc TargetRoot.
    pause
    exit /b 1
)

:: ==============================================================================
:: BUOC 3: XAC DINH THU MUC LOG (MAC DINH: THU MUC "log" NAM CANH UPDATE_ROOT)
:: ==============================================================================
if /i "%LOG_DIR%"=="AUTO" (
    call :GetParentDir UPDATE_ROOT UPDATE_PARENT
    call :SetSiblingLogDir UPDATE_PARENT LOG_DIR
)
if defined LOG_DIR call :StripTrailingSlash LOG_DIR

set "ARG_LOGDIR="
if defined LOG_DIR set ARG_LOGDIR=-LogDir "%LOG_DIR%"

:: ==============================================================================
:: BUOC 4: CHAY DRY-RUN PREVIEW -> CHAY LIVE (HOAC THEO DRY_RUN_FLAG)
:: ==============================================================================
if /i not "%DRY_RUN_FLAG%"=="AUTO" goto :RunSingleMode

"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -TargetRoot "%TARGET_ROOT%" -UpdateRoot "%UPDATE_ROOT%" %ARG_LOGDIR% %QUIET_FLAG% -DryRun
set "EXIT_CODE=%ERRORLEVEL%"
if not "%EXIT_CODE%"=="0" (
    echo [STOP] DryRun co loi [ExitCode=%EXIT_CODE%]. Khong chay LIVE.
    pause
    exit /b %EXIT_CODE%
)
call :SaveTargetMemory
echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -TargetRoot "%TARGET_ROOT%" -UpdateRoot "%UPDATE_ROOT%" %ARG_LOGDIR% %QUIET_FLAG%
set "EXIT_CODE=%ERRORLEVEL%"
goto :Done

:RunSingleMode
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -TargetRoot "%TARGET_ROOT%" -UpdateRoot "%UPDATE_ROOT%" %ARG_LOGDIR% %QUIET_FLAG% %DRY_RUN_FLAG%
set "EXIT_CODE=%ERRORLEVEL%"
if "%EXIT_CODE%"=="0" call :SaveTargetMemory

:Done
echo.
echo [EXIT CODE: %EXIT_CODE%]
pause
exit /b %EXIT_CODE%

:SaveTargetMemory
if not exist "%TARGETS_STORE%" mkdir "%TARGETS_STORE%" >nul 2>&1
(
    echo %TARGET_ROOT%
    echo %UPDATE_ROOT%
)>"%TARGET_MEM_FILE%"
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
