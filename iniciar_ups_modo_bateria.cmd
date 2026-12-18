@echo off
rem Inicia o ups_modo_bateria.ps1 como administrador (o MSI Afterburner exige).
rem Deixe este arquivo na mesma pasta do script.
rem Ctrl+C encerra o script e fecha a janela; se o script parar por erro,
rem a janela espera Enter para dar tempo de ler a mensagem.
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -File \"%~dp0ups_modo_bateria.ps1\" -PausarEmErro'"
if errorlevel 1 pause
