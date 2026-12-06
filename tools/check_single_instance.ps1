<#
.SYNOPSIS
  Checks that a second make4k.exe hands its files to the running one (S4.3).

.DESCRIPTION
  Explorer's right-click "Make 4K" starts one process per selected file. This
  script plays that out with a debug build, which logs every list of paths the
  app adds to the file in MAKE4K_TEST_LOG (debug builds only, see lib/main.dart):
    1. Make4K is running; three more processes each pass one image. They must
       exit within seconds and the running app must add all three together.
    2. Nothing is running; three processes start at once. One must stay and
       add all three images together.
    3. The running app takes a file but answers after the sender stopped waiting (debug
       hook MAKE4K_TEST_SLOW_HANDOVER_MS), so the sender opens its own window. The file
       must still be added only once (#55).
  Uses small generated PNGs in a temp folder. Fails if make4k.exe is already running.

.EXAMPLE
  flutter build windows --debug
  powershell -ExecutionPolicy Bypass -File tools/check_single_instance.ps1
#>
param(
  [string]$Exe = (Join-Path (Split-Path -Parent $PSScriptRoot) 'build\windows\x64\runner\Debug\make4k.exe')
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path $Exe)) { throw "$Exe not found: run flutter build windows --debug first" }
if (Get-Process make4k -ErrorAction SilentlyContinue) { throw 'Close Make4K first' }

$work = Join-Path ([IO.Path]::GetTempPath()) ("make4k_single_" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $work | Out-Null
Add-Type -AssemblyName System.Drawing
$names = 'alpha.png', 'beta.png', 'gamma.png'
foreach ($name in $names) {
  $bitmap = New-Object System.Drawing.Bitmap 64, 48
  $bitmap.Save((Join-Path $work $name), [System.Drawing.Imaging.ImageFormat]::Png)
  $bitmap.Dispose()
}
$log = Join-Path $work 'added.log'
$env:MAKE4K_TEST_LOG = $log
$expected = ($names | ForEach-Object { Join-Path $work $_ } | Sort-Object) -join '|'
$failed = $false

function Stop-Make4K {
  foreach ($p in @(Get-Process make4k -ErrorAction SilentlyContinue)) {
    $p.CloseMainWindow() | Out-Null
    if (-not $p.WaitForExit(10000)) { $p.Kill() }
  }
}

# One line per batch the app added; passes if there is exactly one with all three images.
function Test-Log([string]$label) {
  $lines = @(Get-Content $log -ErrorAction SilentlyContinue)
  $running = @(Get-Process make4k -ErrorAction SilentlyContinue).Count
  $sorted = if ($lines.Count -eq 1) { ($lines[0] -split '\|' | Sort-Object) -join '|' } else { '' }
  $ok = $running -eq 1 -and $sorted -eq $expected
  Write-Host ('{0}: {1} ({2} process running, {3} batch(es) added)' -f $label, $(if ($ok) { 'OK' } else { 'FAILED' }), $running, $lines.Count)
  if (-not $ok) { $lines | ForEach-Object { Write-Host "  $_" }; $script:failed = $true }
}

try {
  # 1. Already running.
  $first = Start-Process $Exe -PassThru
  for ($i = 0; $i -lt 100 -and $first.MainWindowHandle -eq 0; $i++) { Start-Sleep -Milliseconds 100; $first.Refresh() }
  Start-Sleep -Seconds 3
  $timer = [Diagnostics.Stopwatch]::StartNew()
  $senders = @(
    (Start-Process $Exe -ArgumentList "`"$(Join-Path $work 'alpha.png')`"" -PassThru),
    (Start-Process $Exe -ArgumentList "`"$(Join-Path $work 'beta.png')`"" -PassThru),
    # A relative path: resolved against the sender's working directory.
    (Start-Process $Exe -ArgumentList 'gamma.png' -WorkingDirectory $work -PassThru)
  )
  foreach ($p in $senders) {
    if (-not $p.WaitForExit(5000)) { $p.Kill(); throw "make4k.exe $($p.Id) did not exit after sending its file" }
  }
  Write-Host "Senders exited after $($timer.ElapsedMilliseconds) ms"
  Start-Sleep -Seconds 2
  Test-Log 'Make4K running, three files sent'
  Stop-Make4K

  # 2. Started together, as Explorer does for a selection when Make4K isn't running.
  Remove-Item $log -ErrorAction SilentlyContinue
  foreach ($name in $names) { Start-Process $Exe -ArgumentList "`"$(Join-Path $work $name)`"" | Out-Null }
  Start-Sleep -Seconds 8
  Test-Log 'Three processes started at once'
  Stop-Make4K

  # 3. The running app takes the message but answers after the sender stopped waiting (5 s), so the
  #    sender opens its own window (#55). The file must be added once, by one of the two.
  Remove-Item $log -ErrorAction SilentlyContinue
  $env:MAKE4K_TEST_SLOW_HANDOVER_MS = '8000'
  $first = Start-Process $Exe -PassThru
  $env:MAKE4K_TEST_SLOW_HANDOVER_MS = $null
  for ($i = 0; $i -lt 100 -and $first.MainWindowHandle -eq 0; $i++) { Start-Sleep -Milliseconds 100; $first.Refresh() }
  Start-Sleep -Seconds 3
  Start-Process $Exe -ArgumentList "`"$(Join-Path $work 'alpha.png')`"" | Out-Null
  Start-Sleep -Seconds 20
  $lines = @(Get-Content $log -ErrorAction SilentlyContinue)
  $ok = $lines.Count -eq 1 -and $lines[0] -eq (Join-Path $work 'alpha.png')
  Write-Host ('Running app answers late: {0} ({1} batch(es) added)' -f $(if ($ok) { 'OK' } else { 'FAILED' }), $lines.Count)
  if (-not $ok) { $lines | ForEach-Object { Write-Host "  $_" }; $failed = $true }
} finally {
  Stop-Make4K
  Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failed) { exit 1 }
