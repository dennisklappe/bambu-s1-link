@echo off
rem Stand-in for usbip.exe of usbip-win2 in the tests on Windows. Same behaviour as usbip-fake.sh, see there.
setlocal
set "D=%S1_FAKE_DIR%"
if "%D%"=="" exit /b 3
>>"%D%\calls.txt" echo %*
echo %*| findstr /E /C:"--stop" >nul && exit /b 0
if "%1"=="attach" goto attach
if "%1"=="detach" goto detach
if "%1"=="port" goto port
exit /b 2

:attach
if "%FAIL%"=="1" goto attachfail
type nul >"%D%\attached"
echo successfully attached to port 1
exit /b 0
:attachfail
echo attach failed: no device 1>&2
exit /b 1

:detach
if not exist "%D%\attached" goto notconnected
if "%RACE%"=="1" goto race
if "%STUCK%"=="1" goto busy
if exist "%D%\failonce" goto failonce
del "%D%\attached"
echo port %3 is successfully detached
exit /b 0
:race
del "%D%\attached"
:notconnected
echo usbip: error: device is not connected 1>&2
exit /b 1
:failonce
del "%D%\failonce"
:busy
echo usbip: error: busy 1>&2
exit /b 1

:port
if "%PORTFAIL%"=="1" goto portfail
if exist "%D%\attached" type "%D%\port.txt"
exit /b 0
:portfail
echo usbip: error: driver not found 1>&2
exit /b 1
