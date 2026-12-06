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
