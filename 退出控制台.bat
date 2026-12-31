@echo off
setlocal
if not exist "%TEMP%\RON-DG_hub.pid" exit /b 0
copy /y "%TEMP%\RON-DG_hub.pid" "%TEMP%\RON-DG_ui.stop.part" >nul
if errorlevel 1 exit /b 1
move /y "%TEMP%\RON-DG_ui.stop.part" "%TEMP%\RON-DG_ui.stop" >nul
