# Make4K

Offline AI upscaler for Windows: drop in any image and get a sharp 4K version (longest side 3840 px).
Upscaling uses [Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN) (ncnn-vulkan build) on your GPU, with a CPU fallback.
Nothing is uploaded.

Status: early development. See [PLAN.md](PLAN.md) and the [project board](https://github.com/users/mkhafaga/projects/4).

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

The Real-ESRGAN engine (`engine/`) is not committed; bundling it with the build is story S1.2.
`tools/make4k_prototype.ps1` is a PowerShell prototype of the upscaling pipeline, kept as a reference.

## License

MIT, see [LICENSE](LICENSE). Real-ESRGAN and ncnn are BSD-3-Clause licensed.
