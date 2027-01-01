# Select the existing backend credential locally without printing or uploading it.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$python = Join-Path $root '.venv\Scripts\python.exe'
Push-Location (Join-Path $root 'backend')
try {
    $path = & $python -c "from dotenv import dotenv_values; from pathlib import Path; import os; p=os.getenv('FIREBASE_CREDENTIALS_PATH') or dotenv_values('.env').get('FIREBASE_CREDENTIALS_PATH'); print(Path(p).expanduser().resolve() if p else '')"
    if ($LASTEXITCODE -ne 0 -or !$path -or !(Test-Path -LiteralPath $path -PathType Leaf)) {
        throw 'Check FIREBASE_CREDENTIALS_PATH in backend\.env on the PC that runs Django.'
    }
    try {
        $service = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        throw 'Could not read the service account JSON. Check the file locally.'
    }
    if ($service.type -ne 'service_account' -or $service.project_id -ne 'airway-acdaf' -or !$service.private_key) {
        throw 'This is not the expected AIRway Firebase Admin file.'
    }
    Write-Host 'Selected the server credential. Use it only in Render Secret Files as firebase-admin.json. Never share it in chat or Git.'
    Start-Process -FilePath explorer.exe -ArgumentList ('/select,"' + $path + '"')
} finally {
    Pop-Location
}
