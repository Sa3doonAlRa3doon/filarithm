$ErrorActionPreference = 'Stop'

Write-Host 'Filarithm Windows OCR setup'
$existing = Get-Command tesseract.exe -ErrorAction SilentlyContinue
if ($existing) {
  Write-Host "Tesseract already available at $($existing.Source)"
  & $existing.Source --version | Select-Object -First 1
  exit 0
}

$winget = Get-Command winget.exe -ErrorAction SilentlyContinue
if (-not $winget) {
  Write-Error 'Tesseract was not found and winget is unavailable. Install Tesseract OCR, then put tesseract.exe on PATH or set FILARITHM_TESSERACT_PATH.'
}

Write-Host 'Installing Tesseract OCR with winget...'
& $winget.Source install --id UB-Mannheim.TesseractOCR --exact --accept-source-agreements --accept-package-agreements
if ($LASTEXITCODE -ne 0) {
  Write-Error "winget failed with exit code $LASTEXITCODE. Install Tesseract manually and set FILARITHM_TESSERACT_PATH."
}

$candidates = @(
  'C:\Program Files\Tesseract-OCR\tesseract.exe',
  'C:\Program Files (x86)\Tesseract-OCR\tesseract.exe'
)
$installed = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $installed) {
  Write-Error 'Tesseract was installed but its executable was not found in the standard locations. Set FILARITHM_TESSERACT_PATH before launching Filarithm.'
}

Write-Host "Tesseract ready at $installed"
& $installed --version | Select-Object -First 1
