<#
.SYNOPSIS
  Tests for tools/release_check.ps1 (plain PowerShell, no Pester needed). Exits 1 if any case fails.

.EXAMPLE
  pwsh -File tools/release_check_test.ps1
#>
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot 'release_check.ps1'
$work = Join-Path ([IO.Path]::GetTempPath()) ("make4k-release-test-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $work | Out-Null
$failures = 0

function Test-Case([string]$Name, [scriptblock]$Body) {
  try {
    & $Body
    Write-Host "ok   $Name"
  } catch {
    Write-Host "FAIL $Name`n     $_"
    $script:failures++
  }
}

# Runs release_check.ps1 in a child pwsh so its throw becomes an exit code and GITHUB_OUTPUT is isolated.
function Invoke-Check([string[]]$Arguments) {
  $output = Join-Path $work 'github_output.txt'
  Remove-Item $output -ErrorAction SilentlyContinue
  $env:GITHUB_OUTPUT = $output
  try {
    $log = & pwsh -NoProfile -File $script @Arguments 2>&1 | Out-String
    $code = $LASTEXITCODE
    # Join the lines PowerShell wraps in its error view ("     | ...") back into one message.
    $log = $log -replace '\r?\n\s*\|\s*', ' '
  } finally {
    Remove-Item Env:GITHUB_OUTPUT
  }
  $values = @{}
  if (Test-Path $output) {
    foreach ($line in Get-Content $output) { $k, $v = $line -split '=', 2; $values[$k] = $v }
  }
  [pscustomobject]@{ Code = $code; Log = $log; Outputs = $values }
}

function Assert($Condition, [string]$Message) { if (-not $Condition) { throw $Message } }

try {
  $pubspec = Join-Path $work 'pubspec.yaml'
  Set-Content $pubspec "name: make4k`nversion: 1.2.3+7`n"

  Test-Case 'matching tag passes and is a release' {
    $r = Invoke-Check @('-Pubspec', $pubspec, '-Tag', 'v1.2.3')
    Assert ($r.Code -eq 0) "exit $($r.Code): $($r.Log)"
    Assert ($r.Outputs.version -eq '1.2.3') "version output '$($r.Outputs.version)'"
    Assert ($r.Outputs.tag -eq 'v1.2.3') "tag output '$($r.Outputs.tag)'"
    Assert ($r.Outputs.prerelease -eq 'false') "prerelease output '$($r.Outputs.prerelease)'"
  }

  Test-Case 'pre-release tag passes and is a pre-release' {
    $r = Invoke-Check @('-Pubspec', $pubspec, '-Tag', 'v1.2.3-beta.1')
    Assert ($r.Code -eq 0) "exit $($r.Code): $($r.Log)"
    Assert ($r.Outputs.prerelease -eq 'true') "prerelease output '$($r.Outputs.prerelease)'"
  }

  Test-Case 'mismatching tag fails with a clear message' {
    $r = Invoke-Check @('-Pubspec', $pubspec, '-Tag', 'v1.2.4')
    Assert ($r.Code -ne 0) 'expected a failure'
    Assert ($r.Log -match 'does not match pubspec.yaml version 1\.2\.3') "message: $($r.Log)"
  }

  foreach ($bad in 'v1.2', '1.2.3', 'v1.2.3.4', 'v1.2.3-', 'v1.2.3+7') {
    Test-Case "malformed tag '$bad' fails" {
      $r = Invoke-Check @('-Pubspec', $pubspec, '-Tag', $bad)
      Assert ($r.Code -ne 0) 'expected a failure'
      Assert ($r.Log -match 'not a release tag') "message: $($r.Log)"
    }
  }

  Test-Case 'no tag (dry run) passes and outputs the version' {
    $r = Invoke-Check @('-Pubspec', $pubspec)
    Assert ($r.Code -eq 0) "exit $($r.Code): $($r.Log)"
    Assert ($r.Outputs.version -eq '1.2.3') "version output '$($r.Outputs.version)'"
    Assert ($r.Outputs.prerelease -eq 'false') "prerelease output '$($r.Outputs.prerelease)'"
  }

  $dist = Join-Path $work 'dist'
  New-Item -ItemType Directory $dist | Out-Null

  Test-Case 'missing packages fail' {
    $r = Invoke-Check @('-Pubspec', $pubspec, '-DistDir', $dist)
    Assert ($r.Code -ne 0) 'expected a failure'
    Assert ($r.Log -match '(?s)Missing.*Make4K-1\.2\.3-setup\.exe') "message: $($r.Log)"
  }

  Test-Case 'SHA256SUMS.txt and release notes are written' {
    [IO.File]::WriteAllText((Join-Path $dist 'Make4K-1.2.3-setup.exe'), 'setup')
    [IO.File]::WriteAllText((Join-Path $dist 'Make4K-1.2.3-portable.zip'), 'zip')
    $notes = Join-Path $dist 'notes.md'
    $r = Invoke-Check @('-Pubspec', $pubspec, '-Tag', 'v1.2.3', '-DistDir', $dist, '-NotesFile', $notes)
    Assert ($r.Code -eq 0) "exit $($r.Code): $($r.Log)"
    # Known SHA256 of the ASCII strings "setup" and "zip".
    $expected = "$((Get-FileHash -InputStream ([IO.MemoryStream]::new([Text.Encoding]::ASCII.GetBytes('setup')))).Hash.ToLower())  Make4K-1.2.3-setup.exe`n" +
      "$((Get-FileHash -InputStream ([IO.MemoryStream]::new([Text.Encoding]::ASCII.GetBytes('zip')))).Hash.ToLower())  Make4K-1.2.3-portable.zip`n"
    $actual = [IO.File]::ReadAllText((Join-Path $dist 'SHA256SUMS.txt'))
    Assert ($actual -ceq $expected) "SHA256SUMS.txt was:`n$actual"
    $text = [IO.File]::ReadAllText($notes)
    Assert ($text -match 'Make4K-1\.2\.3-setup\.exe') 'notes do not name the installer'
    Assert ($text -match 'SmartScreen') 'notes do not mention SmartScreen'
    Assert (-not $text.Contains("`r")) 'notes have CR line endings'
  }

  # Bug #59: a pre-release must not publish files named like the final release.
  Test-Case 'a pre-release names its files, sums, note and version output after the tag' {
    $pre = Join-Path $work 'pre'
    New-Item -ItemType Directory $pre | Out-Null
    [IO.File]::WriteAllText((Join-Path $pre 'Make4K-1.2.3-setup.exe'), 'setup')
    [IO.File]::WriteAllText((Join-Path $pre 'Make4K-1.2.3-portable.zip'), 'zip')
    $notes = Join-Path $pre 'notes.md'
    $r = Invoke-Check @('-Pubspec', $pubspec, '-Tag', 'v1.2.3-rc.1', '-DistDir', $pre, '-NotesFile', $notes)
    Assert ($r.Code -eq 0) "exit $($r.Code): $($r.Log)"
    Assert ($r.Outputs.version -eq '1.2.3-rc.1') "version output '$($r.Outputs.version)'"
    Assert ($r.Outputs.prerelease -eq 'true') "prerelease output '$($r.Outputs.prerelease)'"
    foreach ($kind in 'setup.exe', 'portable.zip') {
      Assert (Test-Path (Join-Path $pre "Make4K-1.2.3-rc.1-$kind")) "Make4K-1.2.3-rc.1-$kind missing"
      Assert (-not (Test-Path (Join-Path $pre "Make4K-1.2.3-$kind"))) "Make4K-1.2.3-$kind still there"
    }
    $sums = [IO.File]::ReadAllText((Join-Path $pre 'SHA256SUMS.txt'))
    Assert ($sums -match '  Make4K-1\.2\.3-rc\.1-setup\.exe\n' -and $sums -notmatch '1\.2\.3-setup') "sums: $sums"
    $text = [IO.File]::ReadAllText($notes)
    Assert ($text -match 'Make4K 1\.2\.3-rc\.1 for' -and $text -match 'Make4K-1\.2\.3-rc\.1-portable\.zip') "notes: $text"
    # Running it again (files already renamed) still works.
    $r = Invoke-Check @('-Pubspec', $pubspec, '-Tag', 'v1.2.3-rc.1', '-DistDir', $pre)
    Assert ($r.Code -eq 0) "second run exit $($r.Code): $($r.Log)"
  }

  Test-Case 'relative paths resolve against the PowerShell location' {
    # In-process from a location that differs from the process folder, as in an interactive session after cd.
    $rel = Join-Path $work 'rel'
    New-Item -ItemType Directory (Join-Path $rel 'out') | Out-Null
    [IO.File]::WriteAllText((Join-Path $rel 'out\Make4K-1.2.3-setup.exe'), 'setup')
    [IO.File]::WriteAllText((Join-Path $rel 'out\Make4K-1.2.3-portable.zip'), 'zip')
    Copy-Item $pubspec (Join-Path $rel 'pubspec.yaml')
    $runner = Join-Path $work 'run_relative.ps1'
    Set-Content $runner @'
param($script, $rel)
[Environment]::CurrentDirectory = [IO.Path]::GetTempPath()
Set-Location $rel
& $script -Pubspec pubspec.yaml -DistDir out -NotesFile out/notes.md
'@
    $log = & pwsh -NoProfile -File $runner $script $rel 2>&1 | Out-String
    Assert ($LASTEXITCODE -eq 0) "exit $($LASTEXITCODE): $log"
    Assert (Test-Path (Join-Path $rel 'out\SHA256SUMS.txt')) "SHA256SUMS.txt not in out: $log"
    Assert (Test-Path (Join-Path $rel 'out\notes.md')) "notes.md not in out: $log"
  }

  Test-Case 'pubspec without a version fails' {
    $empty = Join-Path $work 'empty.yaml'
    Set-Content $empty "name: make4k`n"
    $r = Invoke-Check @('-Pubspec', $empty, '-Tag', 'v1.2.3')
    Assert ($r.Code -ne 0) 'expected a failure'
  }

  Test-Case 'repository pubspec.yaml has a version the script can read' {
    $r = Invoke-Check @()
    Assert ($r.Code -eq 0) "exit $($r.Code): $($r.Log)"
    Assert ($r.Outputs.version -match '^\d+\.\d+\.\d+$') "version output '$($r.Outputs.version)'"
  }
} finally {
  Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures) { Write-Host "$failures failed"; exit 1 }
Write-Host 'All release_check tests passed'
