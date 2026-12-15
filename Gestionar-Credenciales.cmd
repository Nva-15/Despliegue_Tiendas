@echo off
title Gestionar credenciales - Despliegue Tiendas
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Agente.ps1" -CambiarCredenciales %*
if errorlevel 1 pause
