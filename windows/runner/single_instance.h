#ifndef RUNNER_SINGLE_INSTANCE_H_
#define RUNNER_SINGLE_INSTANCE_H_

#include <windows.h>

#include <string>
#include <vector>

// Make4K runs as a single instance per Windows session.
//
// File Explorer starts one process per selected file when the user picks
// "Make 4K" on several images. The first process owns a named mutex and the
// main window; every later process sends its paths to that window with
// WM_COPYDATA and exits at once. The main window passes them to Dart (see
// NativeBridge::OpenFiles), which adds a quick burst of them to the list
// together.
namespace single_instance {

// Called first thing in wWinMain. Returns true if another Make4K was running
// and received this process's paths: the caller should exit. Returns false if
// this process is the first one (or the other one doesn't answer) and should
// start normally.
bool ForwardToRunningInstance();

// Tags |window| as the main window that later processes look for.
void MarkMainWindow(HWND window);
void UnmarkMainWindow(HWND window);

// For WM_COPYDATA in the main window: returns true and fills |paths| if
// |data| is a list of paths sent by ForwardToRunningInstance and this window
// now owns them. Returns false if the sender has already given up waiting and
// adds them in its own window: the message must then be ignored.
bool TakeForwardedPaths(const COPYDATASTRUCT* data,
                        std::vector<std::wstring>* paths);

}  // namespace single_instance

#endif  // RUNNER_SINGLE_INSTANCE_H_
