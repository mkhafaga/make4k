<#
.SYNOPSIS
  Checks that Make4K saves its window size and place when Windows ends the session (#53).

.DESCRIPTION
  At shutdown, restart or sign-out Windows doesn't close windows: it sends
  WM_QUERYENDSESSION and WM_ENDSESSION, then ends the process. This script plays
  that out against make4k.exe with APPDATA pointed at a temp folder:
    1. starts Make4K and waits for its window;
    2. resizes the window to 900 x 650;
    3. sends WM_QUERYENDSESSION and WM_ENDSESSION (sign-out), then kills the
       process, as Windows does;
    4. checks that window.json was written with the new size.
  Exit codes: 0 passed, 1 failed, 2 could not run (Make4K already running, or no
  window appeared, e.g. no desktop). test/window_placement_test.dart runs it.

.EXAMPLE
  flutter build windows --release
  powershell -ExecutionPolicy Bypass -File tools/check_window_on_shutdown.ps1
#>
param(
  [string]$Exe = (Join-Path (Split-Path -Parent $PSScriptRoot) 'build\windows\x64\runner\Release\make4k.exe')
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path $Exe)) { Write-Host "$Exe not found: run flutter build windows first"; exit 2 }
# A second Make4K would only hand over to the running one (single instance).
if (Get-Process make4k -ErrorAction SilentlyContinue) { Write-Host 'Close Make4K first'; exit 2 }

Add-Type -Namespace Make4KCheck -Name Win32 -MemberDefinition @'
[DllImport("user32.dll")]
public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
[DllImport("user32.dll")]
public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
[DllImport("user32.dll")]
public static extern IntPtr SendMessageTimeoutW(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam,
                                               uint flags, uint timeout, out IntPtr result);
'@

$WM_QUERYENDSESSION = 0x11
$WM_ENDSESSION = 0x16
$ENDSESSION_LOGOFF = [IntPtr]::new(0x80000000L)
$SWP_NOZORDER_NOACTIVATE = 0x4 -bor 0x10
$SMTO_ABORTIFHUNG = 0x2

# Work in physical pixels, as the app does; otherwise Windows scales the size we set.
[void][Make4KCheck.Win32]::SetThreadDpiAwarenessContext([IntPtr]-4)  # per monitor v2

$appData = Join-Path ([IO.Path]::GetTempPath()) ('make4k_session_' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $appData | Out-Null
$env:APPDATA = $appData  # the app's settings.json and window.json go here, not the user's
$json = Join-Path $appData 'Make4K\window.json'
$process = $null
$code = 1
try {
  $process = Start-Process $Exe -PassThru
  for ($i = 0; $i -lt 300 -and $process.MainWindowHandle -eq 0 -and -not $process.HasExited; $i++) {
    Start-Sleep -Milliseconds 100
    $process.Refresh()
  }
  $window = $process.MainWindowHandle
  if ($window -eq 0) { Write-Host 'No Make4K window appeared'; $code = 2; return }
  Start-Sleep -Seconds 1

  [void][Make4KCheck.Win32]::SetWindowPos($window, [IntPtr]::Zero, 150, 100, 900, 650, $SWP_NOZORDER_NOACTIVATE)
  Start-Sleep -Milliseconds 500
  if (Test-Path $json) { Write-Host 'window.json was written before the session ended'; return }

  $result = [IntPtr]::Zero
  [void][Make4KCheck.Win32]::SendMessageTimeoutW($window, $WM_QUERYENDSESSION, [IntPtr]::Zero, $ENDSESSION_LOGOFF,
                                                  $SMTO_ABORTIFHUNG, 5000, [ref]$result)
  [void][Make4KCheck.Win32]::SendMessageTimeoutW($window, $WM_ENDSESSION, [IntPtr]1, $ENDSESSION_LOGOFF,
                                                  $SMTO_ABORTIFHUNG, 5000, [ref]$result)
  # Windows may end the process as soon as WM_ENDSESSION returns.
  $process.Kill()
  [void]$process.WaitForExit(5000)

  if (-not (Test-Path $json)) { Write-Host 'FAILED: window.json missing after the session ended'; return }
  $saved = Get-Content $json -Raw | ConvertFrom-Json
  if ($saved.width -eq 900 -and $saved.height -eq 650 -and -not $saved.maximized) {
    Write-Host "OK: window.json saved ($($saved.width) x $($saved.height) at $($saved.x), $($saved.y))"
    $code = 0
  } else {
    Write-Host "FAILED: unexpected window.json: $(Get-Content $json -Raw)"
  }
} finally {
  if ($process -and -not $process.HasExited) { $process.Kill(); [void]$process.WaitForExit(5000) }
  Remove-Item $appData -Recurse -Force -ErrorAction SilentlyContinue
  exit $code
}
