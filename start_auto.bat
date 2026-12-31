@echo off
setlocal
rem RON-DG background launcher (called by in-game hotkey / auto-start)
set "ROOT=%~dp0"
where pythonw >nul 2>nul
if %errorlevel%==0 (
  start "" /min pythonw -B "%ROOT%bridge\ron_dg_hub.py" --watch-game
) else if exist "%LOCALAPPDATA%\Programs\Python\Python313\pythonw.exe" (
  start "" "%LOCALAPPDATA%\Programs\Python\Python313\pythonw.exe" -B "%ROOT%bridge\ron_dg_hub.py" --watch-game
) else if exist "%USERPROFILE%\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\pythonw.exe" (
  start "" "%USERPROFILE%\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\pythonw.exe" -B "%ROOT%bridge\ron_dg_hub.py" --watch-game
) else (
  start "" /min python -B "%ROOT%bridge\ron_dg_hub.py" --watch-game
)
endlocal
