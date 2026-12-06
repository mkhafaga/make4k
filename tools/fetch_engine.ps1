# Downloads the AI engines into ./engine (not committed to git), checking every
# download against a pinned SHA256 and keeping only the files the app needs.
#   engine/            Real-ESRGAN ncnn-vulkan + Photo, Natural and Art models
#   engine/faces/      ONNX Runtime + DirectML + YuNet + GFPGAN (make4k_faces.exe
#                      itself is built by CMake from windows/faces)
#   build_deps/        ONNX Runtime headers and import library for that build
# Usage: powershell -File tools/fetch_engine.ps1 [-Force] [-GfpganOnnx <path>]
#   -GfpganOnnx uses a local gfpgan_v1.4.onnx (from tools/export_gfpgan.py)
#   instead of downloading the published one; its SHA256 must still match.
param([switch]$Force, [string]$GfpganOnnx)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$EngineZip = @{
    Url    = 'https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesrgan-ncnn-vulkan-20220424-windows.zip'
    Sha256 = 'ABC02804E17982A3BE33675E4D471E91EA374E65B70167ABC09E31ACB412802D'
}
# "Natural" model: the official realesr-general-x4v3 weights (BSD-3), converted
# to ncnn by tools/convert_srvgg.py (needs Python 3, standard library only).
$Natural = @{
    Url    = 'https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesr-general-x4v3.pth'
    Sha256 = '8DC7EDB9AC80CCDC30C3A5DCA6616509367F05FBC184AD95B731F05BECE96292'
    Name   = 'realesr-general-x4v3'
}
# Face restoration (S2.7).
$Ort = @{  # ONNX Runtime with DirectML, MIT
    Url    = 'https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime.directml/1.24.4/microsoft.ml.onnxruntime.directml.1.24.4.nupkg'
    Sha256 = '57E9F11B73437BEF7A309496135D4C1F96B1A8E9DDBA60013FA27BFC1D788681'
}
$DirectML = @{  # Microsoft DirectML redistributable
    Url    = 'https://api.nuget.org/v3-flatcontainer/microsoft.ai.directml/1.15.4/microsoft.ai.directml.1.15.4.nupkg'
    Sha256 = '4E7CB7DDCE8CF837A7A75DC029209B520CA0101470FCDF275C1F49736A3615B9'
}
$YuNet = @{  # OpenCV Zoo face detector, MIT
    Url    = 'https://github.com/opencv/opencv_zoo/raw/f12e12798e8314f7c074a6656816c048dcc95b7a/models/face_detection_yunet/face_detection_yunet_2023mar.onnx'
    Sha256 = '8F2383E4DD3CFBB4553EA8718107FC0423210DC964F9F4280604804ED2552FA4'
}
$Gfpgan = @{  # GFPGAN v1.4 (Apache-2.0) exported by tools/export_gfpgan.py
    # A release asset of this (private) repository, so it is fetched with the GitHub CLI, which signs in
    # (gh auth login locally, GH_TOKEN on CI).
    Repo   = 'mkhafaga/make4k'
    Tag    = 'models-gfpgan-v1.4'
    Name   = 'gfpgan_v1.4.onnx'
    Sha256 = 'CDE3951414B56AA30B8A165C8F3FEEB186D1DDC2B6F96616D1E5346C54256262'
}

$Keep = @(
    'realesrgan-ncnn-vulkan.exe', 'vcomp140.dll',
    'models/realesrgan-x4plus.bin', 'models/realesrgan-x4plus.param',
    'models/realesrgan-x4plus-anime.bin', 'models/realesrgan-x4plus-anime.param',
    "models/$($Natural.Name).bin", "models/$($Natural.Name).param",
    'faces/onnxruntime.dll', 'faces/DirectML.dll', 'faces/yunet_2023mar.onnx', 'faces/gfpgan_v1.4.onnx',
    'faces/LICENSE-onnxruntime.txt', 'faces/ThirdPartyNotices-onnxruntime.txt',
    'faces/LICENSE-DirectML.txt', 'faces/ThirdPartyNotices-DirectML.txt'
)

$root   = Split-Path -Parent $PSScriptRoot
$engine = Join-Path $root 'engine'
$deps   = Join-Path $root 'build_deps/onnxruntime'

# SHA256 over every file the fetch produces ("<relative path> <file SHA256>" lines, sorted), so files that are
# already there (a CI cache, an earlier run) are used only if they are exactly what a verified fetch gives
# (bug #72). Update these when a download or tools/convert_srvgg.py changes: the script prints the new values.
$EngineTreeSha256 = '7EDC03ECB6BE9BAA4F9B15BCC75CD1F6409232FE49D73EE348F32762E0C6C4B4'
$DepsTreeSha256   = '782437E38160A8D1BC9070C547253D8C5CCF11C19C349CF1FD5801A6A677E118'

function Get-TreeHash([string]$Dir) {
    if (-not (Test-Path $Dir)) { return '' }
    # -Force: hidden files count too (CMake installs them with the rest).
    [string[]]$lines = Get-ChildItem $Dir -Recurse -File -Force | ForEach-Object {
        $rel = $_.FullName.Substring($Dir.TrimEnd('\', '/').Length + 1).Replace('\', '/')
        "$rel $((Get-FileHash $_.FullName -Algorithm SHA256).Hash)"
    }
    if (-not $lines) { return 'EMPTY' }
    # Ordinal order, the same in Windows PowerShell and PowerShell 7 (their culture sorts differ).
    [Array]::Sort([string[]]$lines, [StringComparer]::Ordinal)
    $bytes = [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '') } finally { $sha.Dispose() }
}

function Test-Engine {
    (Get-TreeHash $engine) -eq $EngineTreeSha256 -and (Get-TreeHash $deps) -eq $DepsTreeSha256
}

if (-not $Force -and (Test-Path $engine)) {
    if (Test-Engine) {
        Write-Host "Engine already present in $engine (verified)"
        exit 0
    }
    Write-Host "The files in $engine or $deps don't match the pinned hashes: fetching them again"
}

function Get-Verified([hashtable]$Item, [string]$OutFile) {
    Write-Host "Downloading $($Item.Url)"
    Invoke-WebRequest -Uri $Item.Url -OutFile $OutFile -UseBasicParsing
    Confirm-Hash $OutFile $Item.Sha256
}

function Confirm-Hash([string]$File, [string]$Sha256) {
    $hash = (Get-FileHash $File -Algorithm SHA256).Hash
    if ($hash -ne $Sha256) { throw "SHA256 mismatch for $(Split-Path $File -Leaf): expected $Sha256, got $hash" }
}

function Expand-Package([string]$File, [string]$To) {
    $zip = "$File.zip"
    Copy-Item $File $zip
    Expand-Archive -Path $zip -DestinationPath $To
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("make4k_engine_" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    $stage = Join-Path $tmp 'stage'

    # Real-ESRGAN engine and models.
    $zip = Join-Path $tmp 'engine.zip'
    Get-Verified $EngineZip $zip
    Expand-Archive -Path $zip -DestinationPath $stage

    $pth = Join-Path $tmp "$($Natural.Name).pth"
    Get-Verified $Natural $pth
    $python = Get-Command python, python3 -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $python) { throw 'Python 3 is needed to convert the Natural model (python.org or the Microsoft Store).' }
    & $python.Source -I (Join-Path $PSScriptRoot 'convert_srvgg.py') $pth (Join-Path $stage 'models') $Natural.Name
    if ($LASTEXITCODE -ne 0) { throw "Converting $($Natural.Name) failed" }

    # Face restoration runtime and models.
    $faces = Join-Path $stage 'faces'
    New-Item -ItemType Directory -Path $faces | Out-Null
    $ortPkg = Join-Path $tmp 'ort.nupkg'
    Get-Verified $Ort $ortPkg
    Expand-Package $ortPkg (Join-Path $tmp 'ort')
    Copy-Item (Join-Path $tmp 'ort/runtimes/win-x64/native/onnxruntime.dll') $faces
    Copy-Item (Join-Path $tmp 'ort/LICENSE') (Join-Path $faces 'LICENSE-onnxruntime.txt')
    Copy-Item (Join-Path $tmp 'ort/ThirdPartyNotices.txt') (Join-Path $faces 'ThirdPartyNotices-onnxruntime.txt')

    $dmlPkg = Join-Path $tmp 'dml.nupkg'
    Get-Verified $DirectML $dmlPkg
    Expand-Package $dmlPkg (Join-Path $tmp 'dml')
    Copy-Item (Join-Path $tmp 'dml/bin/x64-win/DirectML.dll') $faces
    Copy-Item (Join-Path $tmp 'dml/LICENSE.txt') (Join-Path $faces 'LICENSE-DirectML.txt')
    Copy-Item (Join-Path $tmp 'dml/ThirdPartyNotices.txt') (Join-Path $faces 'ThirdPartyNotices-DirectML.txt')

    Get-Verified $YuNet (Join-Path $faces 'yunet_2023mar.onnx')
    $gfp = Join-Path $faces 'gfpgan_v1.4.onnx'
    if ($GfpganOnnx) {
        Copy-Item $GfpganOnnx $gfp
        Confirm-Hash $gfp $Gfpgan.Sha256
    } else {
        if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
            throw 'The GitHub CLI (gh) is needed to download the face model, or pass -GfpganOnnx <path>.'
        }
        Write-Host "Downloading $($Gfpgan.Name) from $($Gfpgan.Repo) release $($Gfpgan.Tag)"
        gh release download $Gfpgan.Tag --repo $Gfpgan.Repo --pattern $Gfpgan.Name --dir $faces
        if ($LASTEXITCODE -ne 0) { throw "Downloading $($Gfpgan.Name) failed (is gh signed in?)" }
        Confirm-Hash $gfp $Gfpgan.Sha256
    }

    # Everything verified: replace engine/ and build_deps/.
    if (Test-Path $engine) { Remove-Item $engine -Recurse -Force }
    foreach ($f in $Keep) {
        $dst = Join-Path $engine $f
        New-Item -ItemType Directory -Force -Path (Split-Path $dst) | Out-Null
        Copy-Item (Join-Path $stage $f) $dst
    }
    if (Test-Path $deps) { Remove-Item $deps -Recurse -Force }
    New-Item -ItemType Directory -Force -Path (Join-Path $deps 'lib') | Out-Null
    Copy-Item (Join-Path $tmp 'ort/build/native/include') (Join-Path $deps 'include') -Recurse
    Copy-Item (Join-Path $tmp 'ort/runtimes/win-x64/native/onnxruntime.lib') (Join-Path $deps 'lib')
    if (-not (Test-Engine)) {
        throw "The fetched files don't match the pinned tree hashes: engine $(Get-TreeHash $engine), " +
            "build_deps $(Get-TreeHash $deps). If a download or the converter changed on purpose, pin these values."
    }
    Write-Host "Engine ready in $engine"
} finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
