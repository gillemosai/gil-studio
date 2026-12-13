@echo off
chcp 65001 >nul
set "AQUI=%~dp0"
if not exist "%AQUI%.venv\Scripts\python.exe" (
  echo Rode primeiro o instalar-matting-windows.bat
  pause & exit /b 1
)
"%AQUI%.venv\Scripts\python.exe" "%AQUI%gil_studio_matting.py" %*
if errorlevel 1 pause
