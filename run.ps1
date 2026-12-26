<#
One-click demo runner.
    .\run.ps1                  # local port 8003
    .\run.ps1 -Port 8004
    .\run.ps1 -Ngrok           # HTTPS tunnel for phone demo
#>
param(
    [int]$Port = 8003,
    [switch]$NoNgrok,
    [switch]$Ngrok
)

$ErrorActionPreference = "Stop"
$demo = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) "demo"
$py = Join-Path $demo ".venv\Scripts\python.exe"

if (-not (Test-Path $py)) {
    python -m venv (Join-Path $demo ".venv")
} else {
    & $py --version 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        python -m venv --upgrade (Join-Path $demo ".venv")
    }
}
& $py -c "import fastapi, uvicorn, sqlalchemy, alembic, argon2, qrcode, jinja2, itsdangerous" 2>$null
if ($LASTEXITCODE -ne 0) {
    & $py -m pip install -q -r (Join-Path $demo "requirements.txt")
    if ($LASTEXITCODE -ne 0) { throw "Dependency installation failed." }
}

Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue |
    ForEach-Object { Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue }
if ($Ngrok -and -not $NoNgrok) {
    Get-Process ngrok -ErrorAction SilentlyContinue | Stop-Process -Force
}
Start-Sleep -Milliseconds 700

Set-Location $demo
& $py -m alembic upgrade head
if ($LASTEXITCODE -ne 0) { throw "Database migration failed." }
$env:PORT = "$Port"
$env:QR_PUBLIC_BASE_URL = "http://localhost:$Port"

Write-Host "`n  Local : http://localhost:$Port`n  Login : admin / lygialuan12345`n  Stop  : Ctrl+C`n" -ForegroundColor Cyan
if ($Ngrok -and -not $NoNgrok) {
    & $py app.py --ngrok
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
    & $py app.py
    Remove-Job -Job $browserJob -Force -ErrorAction SilentlyContinue
}
