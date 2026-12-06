#ifndef RUNNER_WINDOW_PLACEMENT_H_
#define RUNNER_WINDOW_PLACEMENT_H_

#include <windows.h>

// Remembers the main window's size, position and maximized state between
// launches, in %APPDATA%\Make4K\window.json (next to the app's settings.json,
// which the Dart side owns). Done here rather than in Dart because the window
// is created before any Dart code runs.
namespace window_placement {

// Moves |window| (created but not shown yet) to where it was when the app was
// last closed. Does nothing if nothing was saved, the file is unreadable, or
// the saved place is no longer on a screen (for example a monitor was
// unplugged). Returns true if the window should be shown maximized.
bool Restore(HWND window);

// Saves |window|'s current placement. Failures are ignored.
void Save(HWND window);

}  // namespace window_placement

#endif  // RUNNER_WINDOW_PLACEMENT_H_
