<#
One-click demo runner.
    .\run.ps1                  # local port 8003
    .\run.ps1 -Port 8004
    .\run.ps1 -Ngrok           # HTTPS tunnel for phone demo
#>
param(
    [ValidateRange(1, 65535)]
    [int]$Port = 8003,
    [switch]$NoNgrok,
    [switch]$Ngrok
)

$ErrorActionPreference = "Stop"
$demo = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) "demo"
$py = Join-Path $demo ".venv\Scripts\python.exe"

function Test-Python([string]$Executable, [string[]]$Arguments) {
    try {
        & $Executable @Arguments -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' 2>$null
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

function Install-DemoPython {
    $target = Join-Path $env:LOCALAPPDATA 'SecureQRAttendance\Python314'
    $installedPython = Join-Path $target 'python.exe'
    if ((Test-Path $installedPython) -and (Test-Python $installedPython @())) {
        return $installedPython
    }

    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64' -and $env:PROCESSOR_ARCHITEW6432 -ne 'AMD64') {
        throw "Install Python 3.10 or later from https://www.python.org/downloads/ and run again. Automatic installation supports Windows x64."
    }

    # Official Windows installer and SHA-256 from python.org/downloads/release/python-31411/.
    $installerUrl = 'https://www.python.org/ftp/python/3.14.11/python-3.14.11-amd64.exe'
    $expectedHash = '6151191bc5710e215e92edd214056313415330105e563c8028b78054539dabae'
    $installerDir = Join-Path $env:TEMP ('SecureQR-Python-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $installerDir | Out-Null
    $installer = Join-Path $installerDir 'python-installer.exe'
    Write-Host "Python not found. Downloading the official Python installer..."
    Invoke-WebRequest -Uri $installerUrl -OutFile $installer -UseBasicParsing
    if ((Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash -ne $expectedHash) {
        throw "Python installer checksum does not match. Download stopped."
    }
    Write-Host "Installing Python for the current Windows user..."
    $install = Start-Process -FilePath $installer -ArgumentList @(
        '/quiet', 'InstallAllUsers=0', ('TargetDir="{0}"' -f $target),
        'Include_launcher=0', 'Include_pip=1', 'Include_test=0',
        'Include_doc=0', 'Include_tcltk=0', 'AssociateFiles=0',
        'Shortcuts=0', 'PrependPath=0'
    ) -Wait -PassThru -WindowStyle Hidden
    if ($install.ExitCode -ne 0 -or -not (Test-Python $installedPython @())) {
        throw "Python installation failed. Install Python manually from https://www.python.org/downloads/ and run again."
    }
    Remove-Item -LiteralPath $installer -Force
    return $installedPython
}

if (-not (Test-Path $py) -or -not (Test-Python $py @())) {
    $launcher = Get-Command py.exe -ErrorAction SilentlyContinue
    $launcherArgs = @('-3')
    if (-not $launcher -or -not (Test-Python $launcher.Source $launcherArgs)) {
        $launcher = Get-Command python.exe -ErrorAction SilentlyContinue
        $launcherArgs = @()
        if (-not $launcher -or $launcher.Source -like '*\Microsoft\WindowsApps\python.exe' -or -not (Test-Python $launcher.Source $launcherArgs)) {
            $pythonExecutable = Install-DemoPython
        } else {
            $pythonExecutable = $launcher.Source
        }
    } else {
        $pythonExecutable = $launcher.Source
    }
    Write-Host "Preparing Python environment..."
    $venvArgs = @('-m', 'venv')
    if (Test-Path $py) { $venvArgs += '--upgrade' }
    & $pythonExecutable @launcherArgs @venvArgs (Join-Path $demo '.venv')
    if ($LASTEXITCODE -ne 0) { throw "Could not create the Python environment." }
}

$dependencyProbe = @'
import sys
try:
    import fastapi, uvicorn, sqlalchemy, alembic, argon2, qrcode, jinja2, itsdangerous, httpx, pytest, psycopg
except Exception:
    sys.exit(1)
'@
& $py -c $dependencyProbe
if ($LASTEXITCODE -ne 0) {
    Write-Host "Installing dependencies (first run only)..."
    & $py -m pip install -q -r (Join-Path $demo "requirements.txt")
    if ($LASTEXITCODE -ne 0) { throw "Dependency installation failed." }
}

while (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) {
    if ($Port -eq 65535) { throw "No free port available. Run with -Port to select another port." }
    $Port++
}
if ($Ngrok -and -not $NoNgrok) {
    Write-Host "Starting HTTPS tunnel on port $Port..."
}

Set-Location $demo
& $py -m alembic upgrade head
if ($LASTEXITCODE -ne 0) { throw "Database migration failed." }

if (-not $env:DATABASE_URL -and $env:APP_ENV -ne 'production') {
    $seedDemo = @'
from secrets import token_urlsafe
from sqlalchemy import select
from app import app, create_staff
from models import Event, StaffUser

with app.state.session_factory() as session:
    has_user = session.scalar(select(StaffUser.id).limit(1)) is not None
if not has_user:
    create_staff('admin', 'lygialuan12345', 'admin')

with app.state.session_factory.begin() as session:
    if session.scalar(select(Event.id).limit(1)) is None:
        session.add(Event(name='Seminar QR Demo', public_id=token_urlsafe(18)))
'@
    & $py -c $seedDemo
    if ($LASTEXITCODE -ne 0) { throw "Demo data initialization failed." }
}
$env:PORT = "$Port"
$env:QR_PUBLIC_BASE_URL = "http://localhost:$Port"

Write-Host "`n  Local : http://localhost:$Port`n  Login : admin / lygialuan12345`n  Stop  : Ctrl+C`n" -ForegroundColor Cyan
if ($Ngrok -and -not $NoNgrok) {
    & $py app.py --ngrok
    if ($LASTEXITCODE -ne 0) { throw "Application failed to start." }
} else {
    $browserJob = Start-Job -ArgumentList $env:QR_PUBLIC_BASE_URL -ScriptBlock {
        param($url)
        for ($attempt = 0; $attempt -lt 30; $attempt++) {
            try {
                Invoke-WebRequest "$url/health" -UseBasicParsing -TimeoutSec 1 -ErrorAction Stop | Out-Null
                Start-Process $url
                break
            } catch {
                Start-Sleep -Seconds 1
            }
        }
    }
    try {
        & $py app.py
        if ($LASTEXITCODE -ne 0) { throw "Application failed to start." }
    } finally {
        Remove-Job -Job $browserJob -Force -ErrorAction SilentlyContinue
    }
}
