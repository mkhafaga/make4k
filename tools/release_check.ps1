<#
.SYNOPSIS
  Release helper for .github/workflows/release.yml (also runnable locally).

.DESCRIPTION
  Reads the version from pubspec.yaml ("version: 1.2.3+4" gives 1.2.3) and, depending on the parameters:
    -Tag       checks the tag is v<version> (a pre-release suffix such as v1.2.3-beta.1 is allowed) and fails
               with a clear message if not;
    -DistDir   checks Make4K-<version>-setup.exe and Make4K-<version>-portable.zip exist there and writes
               SHA256SUMS.txt next to them;
    -NotesFile writes the install note that goes above GitHub's generated release notes.
  For a pre-release tag (v1.2.3-beta.1) the release version is 1.2.3-beta.1: the packaged files are renamed to
  Make4K-1.2.3-beta.1-*, so they can't be mistaken for the final 1.2.3 release, and the note names them.
  In GitHub Actions it also writes version (the release version), tag and prerelease (true/false) to
  $GITHUB_OUTPUT.

.EXAMPLE
  pwsh -File tools/release_check.ps1 -Tag v1.0.0
  pwsh -File tools/release_check.ps1 -Tag v1.0.0 -DistDir dist -NotesFile dist/release-notes.md
#>
param(
  [string]$Tag,
  [string]$DistDir,
  [string]$NotesFile,
  # Defaults to the repository's pubspec.yaml; tests pass their own.
  [string]$Pubspec
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $Pubspec) { $Pubspec = Join-Path $root 'pubspec.yaml' }
# .NET file APIs resolve relative paths against the process folder, not the PowerShell location: make them absolute.
foreach ($name in 'Pubspec', 'DistDir', 'NotesFile') {
  $value = Get-Variable $name -ValueOnly
  if ($value) { Set-Variable $name $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($value) }
}

# Same pattern as tools/package.ps1, so both agree on the version.
$line = Select-String -Path $Pubspec -Pattern '^version:\s*(\d+\.\d+\.\d+)(?:\+(\d+))?\s*$' | Select-Object -First 1
if (-not $line) { throw "No ""version: x.y.z+n"" line found in $Pubspec" }
$version = $line.Matches[0].Groups[1].Value
Write-Host "pubspec version: $version"

$prerelease = $false
if ($Tag) {
  # vX.Y.Z or vX.Y.Z-<pre-release> (semver identifiers: letters, digits, dots, hyphens).
  if ($Tag -notmatch '^v(\d+\.\d+\.\d+)(-[0-9A-Za-z][0-9A-Za-z.-]*)?$') {
    throw "Tag '$Tag' is not a release tag: use v<major>.<minor>.<patch>, optionally with a suffix like -beta.1"
  }
  if ($Matches[1] -ne $version) {
    throw "Tag '$Tag' does not match pubspec.yaml version $version. Bump 'version:' in pubspec.yaml " +
      "to $($Matches[1])+<build>, commit, and tag that commit (or tag v$version)."
  }
  $prerelease = [bool]$Matches[2]
  Write-Host "Tag $Tag matches pubspec ($(if ($prerelease) { 'pre-release' } else { 'release' }))"
}
# The version the release and its files are named after: the tag's, with any pre-release suffix.
$release = if ($Tag) { $Tag.Substring(1) } else { $version }

if ($DistDir) {
  $sums = foreach ($kind in 'setup.exe', 'portable.zip') {
    $name = "Make4K-$release-$kind"
    $path = Join-Path $DistDir $name
    # tools/package.ps1 names the files after the pubspec version; a pre-release renames them.
    $packaged = Join-Path $DistDir "Make4K-$version-$kind"
    if ($release -ne $version -and -not (Test-Path $path) -and (Test-Path $packaged)) {
      Move-Item $packaged $path
    }
    if (-not (Test-Path $path)) { throw "Missing $path (run tools/package.ps1 first)" }
    # sha256sum format: "<hash>  <name>", so `sha256sum -c SHA256SUMS.txt` works.
    '{0}  {1}' -f (Get-FileHash $path -Algorithm SHA256).Hash.ToLower(), $name
  }
  # LF endings and no BOM, as sha256sum expects.
  [IO.File]::WriteAllText((Join-Path $DistDir 'SHA256SUMS.txt'), (($sums -join "`n") + "`n"))
  $sums | ForEach-Object { Write-Host $_ }
}

if ($NotesFile) {
  $notes = @"
## Install

Make4K $release for 64-bit Windows 10 or 11. Download one of:

- **Make4K-$release-setup.exe**: installs for your user only (no admin rights needed) and upgrades an older install.
- **Make4K-$release-portable.zip**: unzip anywhere and run ``make4k.exe``.

The downloads are not code-signed yet, so Windows SmartScreen may say "Windows protected your PC" the first time:
click **More info**, then **Run anyway**. ``SHA256SUMS.txt`` lists the files' checksums.

"@
  [IO.File]::WriteAllText($NotesFile, $notes.Replace("`r`n", "`n"))
  Write-Host "Wrote $NotesFile"
}

if ($env:GITHUB_OUTPUT) {
  Add-Content -Path $env:GITHUB_OUTPUT -Value @(
    "version=$release",
    "tag=$Tag",
    "prerelease=$($prerelease.ToString().ToLower())"
  )
}
