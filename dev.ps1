param(
    [int]$DebounceMs = 250,
    [switch]$NoBuildOnStart
)

$ErrorActionPreference = "Stop"
$RepoRoot = $PSScriptRoot
$BuildBat = Join-Path $RepoRoot "build.bat"
$AppExe   = Join-Path $RepoRoot "output\app.exe"

Set-Location $RepoRoot

$script:AppProcess = $null

function Test-IgnoredPath {
    param([string]$RelativePath)

    if ([string]::IsNullOrWhiteSpace($RelativePath)) {
        return $true
    }

    $norm = $RelativePath.Replace('/', '\').TrimStart('\')

    if ($norm -match '^(output|\.git|lib)(\\|$)') {
        return $true
    }

    if ($norm -match '(^|\\)template_gen\.odin$') {
        return $true
    }

    # Ignore generated Tailwind output when input.css / Input.css is driving it
    $hasInputCss = (Test-Path (Join-Path $RepoRoot "input.css")) -or (Test-Path (Join-Path $RepoRoot "Input.css"))
    if ($hasInputCss -and $norm -ieq 'static\css\styles.css') {
        return $true
    }

    # Ignore common editor temp/swap files
    if ($norm -match '(\.tmp|~)$') {
        return $true
    }

    return $false
}

function Stop-App {
    if ($null -ne $script:AppProcess) {
        try {
            if (-not $script:AppProcess.HasExited) {
                Write-Host "[dev] Stopping app (PID $($script:AppProcess.Id))..." -ForegroundColor Yellow
                Stop-Process -Id $script:AppProcess.Id -Force -ErrorAction SilentlyContinue
                $script:AppProcess.WaitForExit(3000) | Out-Null
            }
        } catch {
            # Process already exited
        } finally {
            $script:AppProcess.Dispose()
            $script:AppProcess = $null
        }
    }

    # Also ensure no stray output\app.exe is locking the binary
    Get-Process -Name "app" -ErrorAction SilentlyContinue | Where-Object {
        $_.Path -eq $AppExe
    } | ForEach-Object {
        Write-Host "[dev] Stopping stray app.exe (PID $($_.Id))..." -ForegroundColor Yellow
        Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
        $_.WaitForExit(3000) | Out-Null
    }
}

function Invoke-Build {
    Write-Host ""
    Write-Host "[dev] Building..." -ForegroundColor Cyan
    & $BuildBat
    return ($LASTEXITCODE -eq 0)
}

function Start-App {
    if (-not (Test-Path $AppExe)) {
        Write-Host "[dev] Executable not found: $AppExe" -ForegroundColor Red
        return
    }

    Write-Host "[dev] Starting output\app.exe..." -ForegroundColor Green
    $script:AppProcess = Start-Process -FilePath $AppExe -WorkingDirectory $RepoRoot -NoNewWindow -PassThru
}

function Invoke-RebuildAndRestart {
    param([string]$Reason)

    if ($Reason) {
        Write-Host "[dev] Change detected: $Reason" -ForegroundColor DarkCyan
    }

    Stop-App

    if (Invoke-Build) {
        Start-App
    } else {
        Write-Host "[dev] Build failed. Waiting for next file change..." -ForegroundColor Red
    }
}

$watcher = New-Object System.IO.FileSystemWatcher
$watcher.Path = $RepoRoot
$watcher.IncludeSubdirectories = $true
$watcher.NotifyFilter = [System.IO.NotifyFilters]'FileName, LastWrite, DirectoryName, Size'
$watcher.EnableRaisingEvents = $true

try {
    if (-not $NoBuildOnStart) {
        Invoke-RebuildAndRestart -Reason "Initial startup"
    } else {
        Start-App
    }

    Write-Host "[dev] Watching $RepoRoot for changes (Ctrl+C to stop)..." -ForegroundColor DarkGray

    $pendingRebuild = $false
    $lastChange = [DateTime]::UtcNow
    $lastFile = ""

    while ($true) {
        $result = $watcher.WaitForChanged([System.IO.WatcherChangeTypes]::All, 100)

        if (-not $result.TimedOut) {
            if (-not (Test-IgnoredPath -RelativePath $result.Name)) {
                $pendingRebuild = $true
                $lastChange = [DateTime]::UtcNow
                $lastFile = $result.Name
            }
        }

        if ($pendingRebuild) {
            $elapsedMs = ([DateTime]::UtcNow - $lastChange).TotalMilliseconds
            if ($elapsedMs -ge $DebounceMs) {
                $pendingRebuild = $false
                Invoke-RebuildAndRestart -Reason $lastFile
            }
        }
    }
}
finally {
    Write-Host ""
    Write-Host "[dev] Shutting down..." -ForegroundColor Yellow
    $watcher.EnableRaisingEvents = $false
    $watcher.Dispose()
    Stop-App
}
