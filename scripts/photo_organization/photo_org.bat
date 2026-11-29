@echo off
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0photo_org.ps1" -Path "D:\OneDrive\Pictures" %*
exit /b %errorlevel%
