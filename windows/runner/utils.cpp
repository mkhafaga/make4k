#include "utils.h"

#include <flutter_windows.h>
#include <io.h>
#include <stdio.h>
#include <windows.h>

#include <climits>

#include <iostream>

void CreateAndAttachConsole() {
  if (::AllocConsole()) {
    FILE *unused;
    if (freopen_s(&unused, "CONOUT$", "w", stdout)) {
      _dup2(_fileno(stdout), 1);
    }
    if (freopen_s(&unused, "CONOUT$", "w", stderr)) {
      _dup2(_fileno(stdout), 2);
    }
    std::ios::sync_with_stdio();
    FlutterDesktopResyncOutputStreams();
  }
}

std::vector<std::string> GetCommandLineArguments() {
  // Convert the UTF-16 command line arguments to UTF-8 for the Engine to use.
  int argc;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return std::vector<std::string>();
  }

  std::vector<std::string> command_line_arguments;

  // Skip the first argument as it's the binary name.
  for (int i = 1; i < argc; i++) {
    command_line_arguments.push_back(Utf8FromUtf16(argv[i]));
  }

  ::LocalFree(argv);

  return command_line_arguments;
}

std::string Utf8FromUtf16(const wchar_t* utf16_string) {
  if (utf16_string == nullptr) {
    return std::string();
  }
  // No WC_ERR_INVALID_CHARS: a broken character (a lone surrogate, which NTFS
  // allows in file names) becomes U+FFFD instead of failing the conversion.
  // The failure used to return 0, and 0 - 1 as unsigned asked for a 4 GB
  // string (bug #91).
  const size_t input_length = wcslen(utf16_string);
  if (input_length == 0 || input_length > INT_MAX) {
    return std::string();
  }
  const int target_length =
      ::WideCharToMultiByte(CP_UTF8, 0, utf16_string, static_cast<int>(input_length), nullptr, 0, nullptr, nullptr);
  if (target_length <= 0) {
    return std::string();
  }
  std::string utf8_string(static_cast<size_t>(target_length), '\0');
  const int converted_length = ::WideCharToMultiByte(CP_UTF8, 0, utf16_string, static_cast<int>(input_length),
                                                     utf8_string.data(), target_length, nullptr, nullptr);
  if (converted_length != target_length) {
    return std::string();
  }
  return utf8_string;
}
