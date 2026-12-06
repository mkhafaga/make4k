<#
.SYNOPSIS
  Builds the Make4K installer and portable zip.

.DESCRIPTION
  Reads the version from pubspec.yaml, runs `flutter build windows --release`
  (unless -SkipBuild), compiles installer/make4k.iss with Inno Setup 6 and
  zips the release folder. Writes:
    dist/Make4K-<version>-setup.exe
    dist/Make4K-<version>-portable.zip

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools/package.ps1
  powershell -ExecutionPolicy Bypass -File tools/package.ps1 -SkipBuild
#>
param(
  # Package the existing build/windows/x64/runner/Release as it is instead of building.
  [switch]$SkipBuild,
  # Where to write the installer and zip.
  [string]$OutputDir,
  # Full path to ISCC.exe, if Inno Setup 6 is somewhere unusual.
  [string]$Iscc
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutputDir) { $OutputDir = Join-Path $root 'dist' }
$release = Join-Path $root 'build\windows\x64\runner\Release'

# --- Version from pubspec.yaml ("version: 1.2.0+3") ---
$line = Select-String -Path (Join-Path $root 'pubspec.yaml') -Pattern '^version:\s*(\d+\.\d+\.\d+)(?:\+(\d+))?\s*$' |
  Select-Object -First 1
if (-not $line) { throw 'No "version: x.y.z+n" line found in pubspec.yaml' }
$version = $line.Matches[0].Groups[1].Value
$build = if ($line.Matches[0].Groups[2].Success) { $line.Matches[0].Groups[2].Value } else { '0' }
Write-Host "Make4K $version (build $build)"

# --- Build ---
if (-not $SkipBuild) {
  # The build copies over the Release folder but never empties it, and every file in it gets packaged: start clean
  # so files left from earlier builds (old models, renamed DLLs) don't ship.
  if (Test-Path $release) { Remove-Item -Recurse -Force $release }
  Push-Location $root
  try {
    flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw "flutter build failed ($LASTEXITCODE)" }
  } finally {
    Pop-Location
  }
}

# Check the bundle is complete before packaging it.
$required = @(
  'make4k.exe', 'flutter_windows.dll', 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll',
  'data\app.so', 'engine\realesrgan-ncnn-vulkan.exe', 'engine\vcomp140.dll',
  'engine\faces\make4k_faces.exe', 'engine\faces\msvcp140_1.dll', 'engine\faces\onnxruntime.dll'
)
foreach ($file in $required) {
  if (-not (Test-Path (Join-Path $release $file))) { throw "Missing $file in $release (build first)" }
}

# --- Find Inno Setup 6 (on PATH on GitHub runners, else the usual install folders) ---
if (-not $Iscc) {
  $cmd = Get-Command ISCC.exe -ErrorAction SilentlyContinue
  $candidates = @(
    $(if ($cmd) { $cmd.Source }),
    (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'),
    (Join-Path $env:ProgramFiles 'Inno Setup 6\ISCC.exe'),
    (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
  ) | Where-Object { $_ -and (Test-Path $_) }
  $Iscc = $candidates | Select-Object -First 1
}
if (-not $Iscc) { throw 'Inno Setup 6 (ISCC.exe) not found. Install it from https://jrsoftware.org/isinfo.php or pass -Iscc' }

New-Item -ItemType Directory -Force $OutputDir | Out-Null
$OutputDir = (Resolve-Path $OutputDir).Path
$setup = Join-Path $OutputDir "Make4K-$version-setup.exe"
$zip = Join-Path $OutputDir "Make4K-$version-portable.zip"
Remove-Item $setup, $zip -ErrorAction SilentlyContinue

# --- Installer ---
Write-Host "Compiling installer with $Iscc"
& $Iscc /Q "/DAppVersion=$version" "/DAppBuild=$build" "/DSourceDir=$release" "/DOutputDir=$OutputDir" `
  (Join-Path $root 'installer\make4k.iss')
if ($LASTEXITCODE -ne 0) { throw "ISCC failed ($LASTEXITCODE)" }

# --- Portable zip: everything in one Make4K-<version> folder ---
Write-Host 'Writing portable zip'
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$top = "Make4K-$version"
$archive = [System.IO.Compression.ZipFile]::Open($zip, 'Create')
try {
  foreach ($file in Get-ChildItem $release -Recurse -File) {
    $relative = $file.FullName.Substring($release.Length + 1).Replace('\', '/')
    [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
      $archive, $file.FullName, "$top/$relative", [System.IO.Compression.CompressionLevel]::Optimal)
  }
  [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
    $archive, (Join-Path $root 'LICENSE'), "$top/LICENSE.txt", [System.IO.Compression.CompressionLevel]::Optimal)
} finally {
  $archive.Dispose()
}

foreach ($out in $setup, $zip) {
  $item = Get-Item $out
  $hash = (Get-FileHash $out -Algorithm SHA256).Hash.ToLower()
  Write-Host ('{0}  {1:N1} MB  sha256 {2}' -f $item.Name, ($item.Length / 1MB), $hash)
}
