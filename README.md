# Make4K

Offline AI upscaler for Windows: drop in any image and get a sharp 4K version (longest side 3840 px).
Upscaling uses [Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN) (ncnn-vulkan build) on your GPU; any Vulkan-capable graphics works, integrated included.
Nothing is uploaded.

**[Download the latest version](https://github.com/mkhafaga/make4k/releases/latest)** · What's done and what's next: [PLAN.md](PLAN.md)

## Install

Make4K runs on 64-bit Windows 10 or 11. The [latest release](https://github.com/mkhafaga/make4k/releases/latest) has two downloads, same app:

- **`Make4K-<version>-setup.exe`**: installs for your user account only (no admin rights needed) into
  `%LOCALAPPDATA%\Programs\Make4K`, adds a Start menu shortcut, and can be removed from Settings > Apps.
  Running a newer setup upgrades in place.
  The setup also offers **Add 'Make 4K' to the right-click menu for images** (ticked by default).
- **`Make4K-<version>-portable.zip`**: unzip anywhere and run `make4k.exe`. Nothing is installed.

Everything it needs (the AI engine, models and the Visual C++ runtime) is included.
The downloads are not code-signed yet, so Windows SmartScreen may say "Windows protected your PC" the first time:
click **More info** and then **Run anyway**.

The version is shown under the (i) button in the top-right corner of the app.

### Right-click "Make 4K"

With that option, right-clicking images (JPG, PNG, WebP, BMP, GIF, TIFF) or a folder in File Explorer shows
**Make 4K**. It opens Make4K with them in the list (a folder adds every image inside); press **Make 4K** in the app to
start. If Make4K is already open, the images join its list and the window comes to the front: only one Make4K runs at
a time. On Windows 11 the entry is under **Show more options** (Shift+F10); a top-level entry on the new menu needs
a packaged app, which Make4K isn't yet. Uninstalling removes the entry.

## Develop

Requirements: Flutter (stable) with Windows desktop support and Visual Studio 2022 Build Tools (C++ workload).

```powershell
flutter pub get
flutter run -d windows
```

```powershell
flutter analyze
flutter test
flutter build windows --release
```

The AI engine and models (`engine/`, about 250 MB) are not committed. Download them once before building:

```powershell
powershell -ExecutionPolicy Bypass -File tools/fetch_engine.ps1
```

The script checks the downloads against pinned SHA256 hashes, and the build copies `engine/` next to `make4k.exe`.
It needs Python 3 (standard library only) to convert the Natural model (`realesr-general-x4v3`) from its official
PyTorch file to the engine's format with `tools/convert_srvgg.py`.
The engine needs a Vulkan-capable GPU (integrated graphics work too); the app picks a dedicated GPU when there is one.

"Restore faces" uses a small C++ helper (`windows/faces`, built with the app) that runs YuNet face detection and
GFPGAN v1.4 with ONNX Runtime and DirectML, falling back to the CPU. The script also puts the ONNX Runtime headers and
import library in `build_deps/` for that build. The face tests (`test/faces_test.dart`) run the helper from
`build/`, so build the app before `flutter test` to run them; otherwise they are skipped.

The GFPGAN ONNX file is downloaded from this repository's `models-gfpgan-v1.4` release with the GitHub CLI, so `gh`
must be installed and signed in (CI uses the workflow token). To recreate it from the
official `GFPGANv1.4.pth` (needs Python with `torch` and `onnx`):

```powershell
python tools/export_gfpgan.py GFPGANv1.4.pth gfpgan_v1.4.onnx
powershell -ExecutionPolicy Bypass -File tools/fetch_engine.ps1 -GfpganOnnx gfpgan_v1.4.onnx
```

### Package

`tools/package.ps1` builds the release and writes the installer and portable zip to `dist/`, named after the
`version` in `pubspec.yaml` (bump it there; the app, the exe's version info and the installer all use it):

```powershell
powershell -ExecutionPolicy Bypass -File tools/package.ps1             # build, then package
powershell -ExecutionPolicy Bypass -File tools/package.ps1 -SkipBuild  # package the existing release build
```

It needs [Inno Setup 6](https://jrsoftware.org/isinfo.php) (found on `PATH` or in its usual install folders, or
pass `-Iscc <path>`). The installer script is `installer/make4k.iss`. The build copies the Visual C++ runtime DLLs
from Visual Studio's redist folder next to `make4k.exe` and the face helper, so no separate runtime install is needed.

`tools/check_single_instance.ps1` checks with a debug build (`flutter build windows --debug`) that a second `make4k.exe`,
as started by the right-click entry, hands its files to the running one and exits.

### Release

Pushing a version tag publishes a GitHub Release (`.github/workflows/release.yml`):

1. Bump `version:` in `pubspec.yaml` (for example `1.2.0+3`) and commit it to `main`.
2. Tag that commit with the same version and push the tag:

   ```powershell
   git tag v1.2.0
   git push origin v1.2.0
   ```

The workflow checks that the tag matches `pubspec.yaml` (and fails if not), runs analyze, build and tests like CI,
packages with `tools/package.ps1`, and creates the release with the installer, the portable zip and
`SHA256SUMS.txt`, plus generated notes and an install note. A tag with a suffix such as `v1.2.0-beta.1` becomes a
pre-release. Running the workflow by hand from the Actions tab is a dry run: it builds and packages, and attaches the
files to the run instead of releasing. `tools/release_check.ps1` holds the tag check, checksums and notes
(tested by `tools/release_check_test.ps1`).

`tools/make4k_prototype.ps1` is a PowerShell prototype of the upscaling pipeline, kept as a reference.

## Contributing

Bug reports, ideas and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md). Report security problems
privately, as described in [SECURITY.md](SECURITY.md).

## License

MIT, see [LICENSE](LICENSE). Bundled third-party software (Real-ESRGAN, realesrgan-ncnn-vulkan, ncnn, GFPGAN, YuNet, ONNX Runtime, DirectML) is listed with its licenses in [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt).
