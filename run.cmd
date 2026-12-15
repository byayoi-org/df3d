@echo off
setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0" || exit /b 1

if not defined GODOT for %%F in (godot.exe) do set "GODOT=%%~$PATH:F"
if not defined GODOT for %%F in ("%~d0\godot\Godot_v4*_win64.exe") do set "GODOT=%%~fF"
if not defined GODOT (
    echo Set GODOT to the path of Godot 4.8, or open project.godot in the editor.
    goto failed
)
set "NEED_HEAP="
if not exist ".local\bin" mkdir ".local\bin" || goto failed
if not exist ".local\.gdignore" type nul > ".local\.gdignore"
powershell.exe -NoProfile -NonInteractive -Command "$header=Get-Item '.local\bin\gdextension_interface.h' -ErrorAction SilentlyContinue; if (!$header -or (Get-Item $env:GODOT).LastWriteTimeUtc -gt $header.LastWriteTimeUtc) { exit 1 }"
if errorlevel 1 (
    pushd ".local\bin" || goto failed
    "%GODOT%" --headless --dump-gdextension-interface --quiet
    if errorlevel 1 goto failed
    popd
)
powershell.exe -NoProfile -NonInteractive -Command "$dll=Get-Item '.local\bin\heap.dll' -ErrorAction SilentlyContinue; if (!$dll -or (Get-Item 'native\heap.cpp','.local\bin\gdextension_interface.h' | Where-Object LastWriteTimeUtc -gt $dll.LastWriteTimeUtc)) { exit 1 }"
if errorlevel 1 set "NEED_HEAP=1"
copy /y "native\heap.gdextension.in" ".local\bin\heap.gdextension" >nul || goto failed
set "NEED_READER="
set "NEED_VOXEL="
powershell.exe -NoProfile -NonInteractive -Command "$exe=Get-Item '.local\reader.exe' -ErrorAction SilentlyContinue; if (!$exe -or (Get-ChildItem native -Include reader.cpp,*.hpp,*.inc -Recurse | Where-Object LastWriteTimeUtc -gt $exe.LastWriteTimeUtc)) { exit 1 }"
if errorlevel 1 set "NEED_READER=1"
powershell.exe -NoProfile -NonInteractive -Command "$exe=Get-Item '.local\bin\voxel.exe' -ErrorAction SilentlyContinue; if (!$exe -or (Get-ChildItem 'native\voxel*' | Where-Object LastWriteTimeUtc -gt $exe.LastWriteTimeUtc)) { exit 1 }"
if errorlevel 1 set "NEED_VOXEL=1"
if not defined NEED_HEAP if not defined NEED_READER if not defined NEED_VOXEL goto built

:build
if not exist ".local" mkdir ".local" || goto failed
if not defined CXX for %%F in (g++.exe) do set "CXX=%%~$PATH:F"
if not defined CXX (
    for /d %%D in ("%LOCALAPPDATA%\Programs\dfcn-toolchains\w64devkit-*") do (
        if exist "%%D\w64devkit\bin\g++.exe" set "CXX=%%D\w64devkit\bin\g++.exe"
    )
)
if not defined CXX (
    echo Set CXX to the full path of a 64-bit MinGW-w64 g++.exe with C++20 support.
    goto failed
)
set "OLD_PATH=%PATH%"
for %%F in ("%CXX%") do set "PATH=%%~dpF;%PATH%"
if not defined NEED_HEAP goto voxel
set "OUTPUT=.local\heap.%RANDOM%.dll"
"%CXX%" -std=c++20 -O2 -shared -static -s -I.local\bin native\heap.cpp -o "%OUTPUT%"
if errorlevel 1 goto failed
move /y "%OUTPUT%" ".local\bin\heap.dll" >nul || goto failed
:voxel
if not defined NEED_VOXEL goto reader
set "OUTPUT=.local\voxel.%RANDOM%.exe"
"%CXX%" -std=c++20 -O3 -pthread -Wall -Wextra -static -s native\voxel.cpp -o "%OUTPUT%"
if errorlevel 1 goto failed
move /y "%OUTPUT%" ".local\bin\voxel.exe" >nul || goto failed
:reader
if not defined NEED_READER goto built
set "OUTPUT=.local\reader.%RANDOM%.exe"
"%CXX%" -std=c++20 -O3 -pthread -Wall -Wextra -static -s native\reader.cpp -o "%OUTPUT%" -lbcrypt -ladvapi32 -lpsapi
if errorlevel 1 goto failed
set "PATH=%OLD_PATH%"
move /y "%OUTPUT%" ".local\reader.exe" >nul || (
    echo Close the running df3d viewer before rebuilding.
    del /q "%OUTPUT%"
    goto failed
)
:built
if defined OLD_PATH set "PATH=%OLD_PATH%"
powershell.exe -NoProfile -NonInteractive -Command "foreach ($name in 'fortress_rays','history') { $shader=Get-ChildItem ('.godot\imported\'+$name+'.glsl-*.res') -ErrorAction SilentlyContinue | Select-Object -First 1; if (!$shader -or $shader.LastWriteTimeUtc -lt (Get-Item ('shaders\'+$name+'.glsl')).LastWriteTimeUtc) { exit 1 } }"
if errorlevel 1 (
    "%GODOT%" --headless --path "%CD%" --import --quiet
    if errorlevel 1 goto failed
)
if /i "%~1"=="-BuildOnly" exit /b 0

:launch
if exist ".local\library.json" if exist ".local\assets.bin" goto godot
if not defined ENSHROUDED_DIR (
    echo Missing or outdated voxel cache. Set ENSHROUDED_DIR and DFCN_DIR. See README.md.
    goto failed
)
if not defined DFCN_DIR set "DFCN_DIR=%~dp0..\dfcn"
if not defined PYTHON set "PYTHON=python"
"%PYTHON%" tools\prepare.py
if errorlevel 1 goto failed

:godot
"%GODOT%" --path "%CD%" %*
exit /b %ERRORLEVEL%

:failed
if "%~1"=="" pause
exit /b 1
