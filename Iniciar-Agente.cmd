@echo off
title Agente Despliegue Tiendas
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Agente.ps1" %*
if errorlevel 1 pause
