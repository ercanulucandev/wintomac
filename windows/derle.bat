@echo off
rem Windows'un icindeki C# derleyicisini kullanir, kurulum gerekmez.
cd /d "%~dp0"
set CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe
if not exist "%CSC%" set CSC=%WINDIR%\Microsoft.NET\FrameworkArm64\v4.0.30319\csc.exe
taskkill /f /im EkranGecisi.exe >nul 2>&1
ping -n 2 127.0.0.1 >nul
"%CSC%" /nologo /codepage:65001 /target:winexe /out:EkranGecisi.exe /r:System.dll /r:System.Core.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll EkranGecisi.cs Baglanti.cs
if errorlevel 1 (
  echo Derleme basarisiz.
  pause
  exit /b 1
)
start "" EkranGecisi.exe
