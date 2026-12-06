# Make4K

Offline AI upscaler for Windows: drop in any image and get a sharp 4K version (longest side 3840 px).
Upscaling uses [Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN) (ncnn-vulkan build) on your GPU; any Vulkan-capable graphics works, integrated included.
Nothing is uploaded.

Status: early development. See [PLAN.md](PLAN.md) and the [project board](https://github.com/users/mkhafaga/projects/5).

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

The Real-ESRGAN engine (`engine/`, about 41 MB) is not committed. Download it once before building:

```powershell
powershell -ExecutionPolicy Bypass -File tools/fetch_engine.ps1
```

The script checks the download against a pinned SHA256, and the build copies `engine/` next to `make4k.exe`.
The engine needs a Vulkan-capable GPU (integrated graphics work too); the app picks a dedicated GPU when there is one.
`tools/make4k_prototype.ps1` is a PowerShell prototype of the upscaling pipeline, kept as a reference.

## License

MIT, see [LICENSE](LICENSE). Bundled third-party software (Real-ESRGAN, realesrgan-ncnn-vulkan, ncnn) is listed with its licenses in [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt).
