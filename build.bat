@echo off
setlocal enabledelayedexpansion

if not exist output mkdir output

REM 1. Detect Odin source directory (src/ or root .)
set "ODIN_TARGET=."
if exist "src\*.odin" (
    set "ODIN_TARGET=src"
) else if not exist "*.odin" (
    echo [ERROR] No .odin files found in root or src/ directory.
    exit /b 1
)

REM 2. Compile Tailwind CSS if input.css (or Input.css) exists
set "INPUT_CSS="
if exist "input.css" set "INPUT_CSS=input.css"
if exist "Input.css" set "INPUT_CSS=Input.css"

if defined INPUT_CSS (
    set "TAILWIND_BIN="
    where tailwindcss >nul 2>nul
    if !ERRORLEVEL! EQU 0 (
        set "TAILWIND_BIN=tailwindcss"
    ) else if exist "output\tailwindcss.exe" (
        set "TAILWIND_BIN=output\tailwindcss.exe"
    ) else (
        echo [INFO] tailwindcss CLI not found on PATH. Downloading into output/...
        where curl >nul 2>nul
        if !ERRORLEVEL! EQU 0 (
            curl -s -L "https://github.com/tailwindlabs/tailwindcss/releases/download/v3.4.17/tailwindcss-windows-x64.exe" -o "output\tailwindcss.exe"
        ) else (
            powershell -Command "Invoke-WebRequest -Uri 'https://github.com/tailwindlabs/tailwindcss/releases/download/v3.4.17/tailwindcss-windows-x64.exe' -OutFile 'output\tailwindcss.exe' -UseBasicParsing"
        )
        set "TAILWIND_BIN=output\tailwindcss.exe"
    )

    if exist "!TAILWIND_BIN!" (
        echo [1/3] Compiling Tailwind CSS: !INPUT_CSS! -^> static/css/styles.css...
        if not exist "static\css" mkdir "static\css"
        !TAILWIND_BIN! -i !INPUT_CSS! -o static/css/styles.css --content "./**/*.{odhtml,html,odin}" --minify
    )
)

REM 3. Compile templates if any templates/ directory exists in root or src/
set "HAS_TEMPLATES=0"
if exist "templates" set "HAS_TEMPLATES=1"
if exist "src\templates" set "HAS_TEMPLATES=1"
if exist "src\features" set "HAS_TEMPLATES=1"
if exist "src\shared" set "HAS_TEMPLATES=1"

if "%HAS_TEMPLATES%"=="1" (
    set "ODNETGEN_BIN="
    where odnetgen >nul 2>nul
    if !ERRORLEVEL! EQU 0 (
        set "ODNETGEN_BIN=odnetgen"
    ) else if exist "output\odnetgen.exe" (
        set "ODNETGEN_BIN=output\odnetgen.exe"
    ) else (
        echo [INFO] odnetgen not found on PATH. Downloading into output/ from release...
        powershell -Command "Invoke-WebRequest -Uri 'https://github.com/Enxyphered/odnet/releases/download/0.1.0/odnetgen.exe' -OutFile 'output\odnetgen.exe' -UseBasicParsing"
        set "ODNETGEN_BIN=output\odnetgen.exe"
    )

    echo [2/3] Compiling templates with !ODNETGEN_BIN!...
    !ODNETGEN_BIN!
    if !ERRORLEVEL! NEQ 0 exit /b !ERRORLEVEL!
) else (
    echo [2/3] No templates directory found. Skipping template generation.
)

REM 4. Build Odin application
if exist "lib\curl\libcurl-x64.dll" copy /Y "lib\curl\libcurl-x64.dll" "output\libcurl-x64.dll" >nul
echo [3/3] Building Odin app from '!ODIN_TARGET!'...
odin build !ODIN_TARGET! -out:output\app.exe -o:speed
if %ERRORLEVEL% NEQ 0 exit /b %ERRORLEVEL%

echo ====================================================
echo [SUCCESS] Built output\app.exe
echo ====================================================
