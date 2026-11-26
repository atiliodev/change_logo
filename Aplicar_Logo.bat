@echo off
setlocal
title Alterar Logo de Boot - Windows 11 (HackBGRT v2.6.0)
cd /d "%~dp0"

:: Verifica privilegios de Administrador
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo [INFO] Solicitando privilegios de Administrador...
    powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -WorkingDirectory '%~dp0' -Verb RunAs"
    exit /b
)

if exist "%~dp0install.ps1" (
    echo Executando instalador local (install.ps1)...
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
) else (
    echo Baixando e executando instalador da web...
    powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13 } catch { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 }; irm 'https://raw.githubusercontent.com/atiliodev/change_logo/main/install.ps1' | iex"
)

if %errorlevel% neq 0 (
    echo.
    echo [ERRO] Ocorreu uma falha durante a execucao.
    pause
    exit /b %errorlevel%
)

echo.
pause
