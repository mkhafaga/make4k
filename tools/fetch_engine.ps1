# Downloads the Real-ESRGAN ncnn-vulkan engine into ./engine (not committed to git).
# Verifies the download against a pinned SHA256 and keeps only the files the app needs.
# Usage: powershell -File tools/fetch_engine.ps1 [-Force]
param([switch]$Force)
$ErrorActionPreference = 'Stop'

$Url    = 'https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesrgan-ncnn-vulkan-20220424-windows.zip'
$Sha256 = 'ABC02804E17982A3BE33675E4D471E91EA374E65B70167ABC09E31ACB412802D'
$Keep   = @(
    'realesrgan-ncnn-vulkan.exe', 'vcomp140.dll',
    'models/realesrgan-x4plus.bin', 'models/realesrgan-x4plus.param',
    'models/realesrgan-x4plus-anime.bin', 'models/realesrgan-x4plus-anime.param'
)

# "Natural" model: the official realesr-general-x4v3 weights (BSD-3), converted
# to ncnn by tools/convert_srvgg.py (needs Python 3, standard library only).
$NaturalUrl    = 'https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesr-general-x4v3.pth'
$NaturalSha256 = '8DC7EDB9AC80CCDC30C3A5DCA6616509367F05FBC184AD95B731F05BECE96292'
$NaturalName   = 'realesr-general-x4v3'
$Keep += "models/$NaturalName.bin", "models/$NaturalName.param"

$root   = Split-Path -Parent $PSScriptRoot
$engine = Join-Path $root 'engine'

if (-not $Force -and -not ($Keep | Where-Object { -not (Test-Path (Join-Path $engine $_)) })) {
    Write-Host "Engine already present in $engine"
    exit 0
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("make4k_engine_" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    $zip = Join-Path $tmp 'engine.zip'
    Write-Host "Downloading $Url"
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $Url -OutFile $zip -UseBasicParsing

    $hash = (Get-FileHash $zip -Algorithm SHA256).Hash
    if ($hash -ne $Sha256) { throw "SHA256 mismatch: expected $Sha256, got $hash" }

    $unz = Join-Path $tmp 'x'
    Expand-Archive -Path $zip -DestinationPath $unz

    $pth = Join-Path $tmp "$NaturalName.pth"
    Write-Host "Downloading $NaturalUrl"
    Invoke-WebRequest -Uri $NaturalUrl -OutFile $pth -UseBasicParsing
    $hash = (Get-FileHash $pth -Algorithm SHA256).Hash
    if ($hash -ne $NaturalSha256) { throw "SHA256 mismatch for $NaturalName.pth: expected $NaturalSha256, got $hash" }
    $python = Get-Command python, python3 -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $python) { throw 'Python 3 is needed to convert the Natural model (python.org or the Microsoft Store).' }
    & $python.Source -I (Join-Path $PSScriptRoot 'convert_srvgg.py') $pth (Join-Path $unz 'models') $NaturalName
    if ($LASTEXITCODE -ne 0) { throw "Converting $NaturalName failed" }

    if (Test-Path $engine) { Remove-Item $engine -Recurse -Force }
    foreach ($f in $Keep) {
        $dst = Join-Path $engine $f
        New-Item -ItemType Directory -Force -Path (Split-Path $dst) | Out-Null
        Copy-Item (Join-Path $unz $f) $dst
    }
    Write-Host "Engine ready in $engine"
} finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
