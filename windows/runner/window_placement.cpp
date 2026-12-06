#include "window_placement.h"

#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <optional>
#include <sstream>
#include <string>

namespace window_placement {
namespace {

// Smallest window that is restored; anything smaller is treated as corrupt.
constexpr long kMinWidth = 400;
constexpr long kMinHeight = 300;
constexpr long kMaxSide = 32000;

// How much of the title bar must be on a screen for the saved place to be
// used: enough to see it and drag the window.
constexpr LONG kMinVisibleWidth = 120;
constexpr LONG kTitleBarHeight = 32;

// %APPDATA%\Make4K, or empty if APPDATA isn't set.
std::wstring Folder() {
  wchar_t buffer[MAX_PATH];
  const DWORD length = GetEnvironmentVariableW(L"APPDATA", buffer, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) return std::wstring();
  return std::wstring(buffer) + L"\\Make4K";
}

std::wstring FilePath() {
  const std::wstring folder = Folder();
  return folder.empty() ? std::wstring() : folder + L"\\window.json";
}

// Finds the value after "key": in the flat JSON object written by Save().
// Returns its offset, or npos.
size_t FindValue(const std::string& json, const char* key) {
  const std::string quoted = std::string("\"") + key + "\"";
  size_t at = json.find(quoted);
  if (at == std::string::npos) return at;
  at = json.find(':', at + quoted.size());
  if (at == std::string::npos) return at;
  return json.find_first_not_of(" \t\r\n", at + 1);
}

std::optional<long> ReadNumber(const std::string& json, const char* key) {
  const size_t at = FindValue(json, key);
  if (at == std::string::npos) return std::nullopt;
  const char* start = json.c_str() + at;
  char* end = nullptr;
  const long value = std::strtol(start, &end, 10);
  if (end == start) return std::nullopt;
  return value;
}

bool ReadBool(const std::string& json, const char* key) {
  const size_t at = FindValue(json, key);
  return at != std::string::npos && json.compare(at, 4, "true") == 0;
}

// Offset from workspace coordinates (used by WINDOWPLACEMENT) to screen
// coordinates: the top-left of the primary monitor's work area.
POINT WorkspaceOffset() {
  RECT work{};
  SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
  return POINT{work.left, work.top};
}

// True if enough of the title bar of |rect| (screen coordinates) is on a
// monitor's work area to see and move the window.
bool TitleBarVisible(const RECT& rect) {
  const RECT title{rect.left, rect.top, rect.right, rect.top + kTitleBarHeight};
  HMONITOR monitor = MonitorFromRect(&title, MONITOR_DEFAULTTONULL);
  if (!monitor) return false;
  MONITORINFO info{sizeof(info)};
  if (!GetMonitorInfoW(monitor, &info)) return false;
  RECT visible{};
  if (!IntersectRect(&visible, &title, &info.rcWork)) return false;
  return visible.right - visible.left >= kMinVisibleWidth &&
         visible.bottom - visible.top >= kTitleBarHeight / 2;
}

}  // namespace

bool Restore(HWND window) {
  const std::wstring path = FilePath();
  if (path.empty()) return false;
  std::ifstream file(path, std::ios::binary);
  if (!file) return false;
  std::stringstream contents;
  contents << file.rdbuf();
  const std::string json = contents.str();

  const auto x = ReadNumber(json, "x");
  const auto y = ReadNumber(json, "y");
  const auto width = ReadNumber(json, "width");
  const auto height = ReadNumber(json, "height");
  if (!x || !y || !width || !height || *width < kMinWidth ||
      *height < kMinHeight || *width > kMaxSide || *height > kMaxSide ||
      *x < -kMaxSide || *x > kMaxSide || *y < -kMaxSide || *y > kMaxSide) {
    return false;
  }

  // Saved in workspace coordinates; check the place in screen coordinates.
  const RECT normal{*x, *y, *x + *width, *y + *height};
  const POINT offset = WorkspaceOffset();
  RECT on_screen = normal;
  OffsetRect(&on_screen, offset.x, offset.y);
  if (!TitleBarVisible(on_screen)) return false;

  WINDOWPLACEMENT placement{sizeof(placement)};
  if (!GetWindowPlacement(window, &placement)) return false;
  placement.flags = 0;
  placement.showCmd = SW_HIDE;  // shown later, once Flutter has drawn
  placement.rcNormalPosition = normal;
  // Twice on purpose: if the move crosses to a monitor with another DPI, the
  // window's WM_DPICHANGED handler rescales it; the second call, now on the
  // right monitor, sets the exact saved size.
  SetWindowPlacement(window, &placement);
  SetWindowPlacement(window, &placement);
  return ReadBool(json, "maximized");
}

void Save(HWND window) {
  WINDOWPLACEMENT placement{sizeof(placement)};
  if (!GetWindowPlacement(window, &placement)) return;
  const RECT& r = placement.rcNormalPosition;
  const bool maximized =
      placement.showCmd == SW_SHOWMAXIMIZED ||
      (placement.showCmd == SW_SHOWMINIMIZED &&
       (placement.flags & WPF_RESTORETOMAXIMIZED) != 0);

  const std::wstring folder = Folder();
  if (folder.empty()) return;
  CreateDirectoryW(folder.c_str(), nullptr);  // fails harmlessly if it exists

  char json[256];
  std::snprintf(json, sizeof(json),
                "{\n  \"x\": %ld,\n  \"y\": %ld,\n  \"width\": %ld,\n"
                "  \"height\": %ld,\n  \"maximized\": %s\n}\n",
                r.left, r.top, r.right - r.left, r.bottom - r.top,
                maximized ? "true" : "false");

  // Write a temporary file and rename it over the old one, so a crash never
  // leaves a half-written file.
  const std::wstring path = FilePath();
  const std::wstring temp = path + L".tmp";
  {
    std::ofstream out(temp, std::ios::binary | std::ios::trunc);
    if (!out) return;
    out << json;
    if (!out.flush()) return;
  }
  if (!MoveFileExW(temp.c_str(), path.c_str(),
                   MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
    DeleteFileW(temp.c_str());
  }
}

}  // namespace window_placement
