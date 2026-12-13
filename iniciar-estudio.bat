@echo off
setlocal enabledelayedexpansion
rem Gil Studio: abre o OBS com o "modo gravacao" e desfaz tudo quando o OBS fecha.
rem Opcoes: --sem-ia (nao abre o Matting)  --sem-otimizar (desliga o modo gravacao)
rem O modo gravacao nunca pede senha de administrador.

set "SEM_IA=0"
set "SEM_OTIMIZAR=0"
set "ARGS="
:parse
if "%~1"=="" goto parsed
if /i "%~1"=="--sem-ia" (
  set "SEM_IA=1"
) else if /i "%~1"=="--sem-otimizar" (
  set "SEM_OTIMIZAR=1"
) else (
  set ARGS=!ARGS! %1
)
shift
goto parse
:parsed

rem --- procura o OBS ---
set "OBSDIR="
for %%D in ("%ProgramFiles%\obs-studio\bin\64bit" "%ProgramFiles(x86)%\obs-studio\bin\64bit" "%ProgramFiles(x86)%\Steam\steamapps\common\OBS Studio\bin\64bit") do (
  if not defined OBSDIR if exist "%%~D\obs64.exe" set "OBSDIR=%%~D"
)
if not defined OBSDIR (
  echo Nao encontrei o OBS Studio. Instale em https://obsproject.com e tente de novo.
  pause
  exit /b 1
)

rem --- Matting (fundo com IA), minimizado ---
if "%SEM_IA%"=="0" if exist "%~dp0matting\.venv\Scripts\python.exe" (
  tasklist /v /fi "imagename eq python.exe" 2>nul | find /i "Gil Studio Matting" >nul
  if errorlevel 1 (
    start "Gil Studio Matting" /min "%~dp0matting\.venv\Scripts\python.exe" "%~dp0matting\gil_studio_matting.py"
    timeout /t 4 /nobreak >nul
  )
)

set "PLANO_ANT="
set "TOAST_ANT="
set "TOAST_EXISTIA=0"

if "%SEM_OTIMIZAR%"=="1" goto abrir

echo [modo gravacao] ligado
rem --- a) plano de energia: guarda o GUID ativo e liga Alto desempenho ---
for /f "tokens=2 delims=:(" %%G in ('powercfg /getactivescheme 2^>nul') do (
  if not defined PLANO_ANT for /f "tokens=1" %%H in ("%%G") do set "PLANO_ANT=%%H"
)
if defined PLANO_ANT (
  set "PLANO_NOVO=SCHEME_MIN"
  powercfg /list 2>nul | find /i "e9a42b02-d5df-448d-aa00-03f14749eb61" >nul
  if not errorlevel 1 set "PLANO_NOVO=e9a42b02-d5df-448d-aa00-03f14749eb61"
  powercfg /setactive !PLANO_NOVO! >nul 2>&1
  if errorlevel 1 (
    echo [aviso] nao consegui mudar o plano de energia
    set "PLANO_ANT="
  ) else (
    echo [modo gravacao] energia: alto desempenho
  )
) else (
  echo [aviso] nao consegui ler o plano de energia
)
rem --- b) notificacoes (toasts) desligadas ---
set "CHAVE=HKCU\Software\Microsoft\Windows\CurrentVersion\PushNotifications"
for /f "tokens=3" %%T in ('reg query "%CHAVE%" /v ToastEnabled 2^>nul ^| find /i "ToastEnabled"') do (
  set "TOAST_ANT=%%T"
  set "TOAST_EXISTIA=1"
)
reg add "%CHAVE%" /v ToastEnabled /t REG_DWORD /d 0 /f >nul 2>&1
if errorlevel 1 (
  echo [aviso] nao consegui desligar as notificacoes
  set "TOAST_EXISTIA=skip"
) else (
  echo [modo gravacao] notificacoes: desligadas
)

:abrir
rem --- abre o OBS (o OBS precisa da pasta dele como diretorio de trabalho) e espera fechar ---
start "" /wait /high /d "%OBSDIR%" obs64.exe %ARGS%

if "%SEM_OTIMIZAR%"=="1" goto fim
rem --- restaura tudo ---
if defined PLANO_ANT (
  powercfg /setactive %PLANO_ANT% >nul 2>&1
  echo [restaurado] energia
)
if not "%TOAST_EXISTIA%"=="skip" (
  if "%TOAST_EXISTIA%"=="1" (
    reg add "%CHAVE%" /v ToastEnabled /t REG_DWORD /d !TOAST_ANT! /f >nul 2>&1
  ) else (
    reg delete "%CHAVE%" /v ToastEnabled /f >nul 2>&1
  )
  echo [restaurado] notificacoes
)
echo Modo gravacao desligado

:fim
endlocal
exit /b 0
