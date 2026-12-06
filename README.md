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
`tools/make4k_prototype.ps1` is a PowerShell prototype of the upscaling pipeline, kept as a reference.

## License

MIT, see [LICENSE](LICENSE). Bundled third-party software (Real-ESRGAN, realesrgan-ncnn-vulkan, ncnn, GFPGAN, YuNet, ONNX Runtime, DirectML) is listed with its licenses in [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt).
