@echo off
setlocal

set "SSH_KEY=%USERPROFILE%\.ssh\do-key1.pem"
set "REMOTE=root@www.shaamilahmed.com"
set "REMOTE_DIR=/opt/shaamilahmed"

echo [1/3] Regenerating templates...
if exist "output\odnetgen.exe" (
    output\odnetgen.exe
) else (
    odnetgen
)
if %ERRORLEVEL% NEQ 0 exit /b %ERRORLEVEL%

echo [2/3] Uploading src, odnetlib, and static to %REMOTE%:%REMOTE_DIR%...
tar -czf - src lib/odnet/odnetlib static | ssh -i "%SSH_KEY%" -o BatchMode=yes %REMOTE% "mkdir -p %REMOTE_DIR% && tar -xzf - -C %REMOTE_DIR%"
if %ERRORLEVEL% NEQ 0 exit /b %ERRORLEVEL%

echo [3/3] Building and restarting shaamilahmed.service on droplet...
ssh -i "%SSH_KEY%" -o BatchMode=yes %REMOTE% "cd %REMOTE_DIR% && odin build src -out:app -o:speed && systemctl restart shaamilahmed && sleep 1 && systemctl is-active shaamilahmed"
if %ERRORLEVEL% NEQ 0 exit /b %ERRORLEVEL%

echo ====================================================
echo [SUCCESS] Deployed to https://www.shaamilahmed.com
echo ====================================================
