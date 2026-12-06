// make4k_faces: restores small faces in an upscaled image (S2.7).
//
//   make4k_faces.exe <original.png> <upscaled.png> <output.png> [--cpu]
//
// 1. Finds faces in the original with YuNet (yunet_2023mar.onnx, MIT).
// 2. Lines each face up to the FFHQ 5-point template in a 512x512 crop.
// 3. Restores the crop with GFPGAN v1.4 (gfpgan_v1.4.onnx, Apache-2.0).
// 4. Blends the restored face into the upscaled image with feathered edges.
//
// Models sit next to the exe. GFPGAN runs on the high-performance GPU through
// DirectML, or on the CPU with --cpu or when DirectML is unavailable.
// Faces that already have more detail in the original than the 512 crop holds
// are left alone. Prints "faces <found>" then "restored <n>" on stdout.
// Exit codes: 0 ok, 2 bad arguments, 3 image read/write error, 4 model error.

#include <windows.h>
#include <dxgi1_6.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <optional>
#include <string>
#include <vector>

#include "dml_provider_factory.h"
#include "onnxruntime_cxx_api.h"

using Microsoft::WRL::ComPtr;
namespace fs = std::filesystem;

namespace {

struct Image {
  int w = 0, h = 0;
  std::vector<uint8_t> rgb;  // w*h*3
  float at(int x, int y, int c) const { return rgb[(static_cast<size_t>(y) * w + x) * 3 + c]; }
};

struct ImageError {
  std::wstring what;
};

// ---------------------------------------------------------------- image I/O (WIC)

Image LoadImageFile(IWICImagingFactory* wic, const std::wstring& path) {
  ComPtr<IWICBitmapDecoder> dec;
  ComPtr<IWICBitmapFrameDecode> frame;
  ComPtr<IWICFormatConverter> conv;
  if (FAILED(wic->CreateDecoderFromFilename(path.c_str(), nullptr, GENERIC_READ, WICDecodeMetadataCacheOnDemand, &dec)) ||
      FAILED(dec->GetFrame(0, &frame)) || FAILED(wic->CreateFormatConverter(&conv)) ||
      FAILED(conv->Initialize(frame.Get(), GUID_WICPixelFormat24bppBGR, WICBitmapDitherTypeNone, nullptr, 0,
                              WICBitmapPaletteTypeCustom))) {
    throw ImageError{L"cannot read " + path};
  }
  UINT w = 0, h = 0;
  conv->GetSize(&w, &h);
  Image img;
  img.w = static_cast<int>(w);
  img.h = static_cast<int>(h);
  img.rgb.resize(static_cast<size_t>(w) * h * 3);
  if (FAILED(conv->CopyPixels(nullptr, w * 3, static_cast<UINT>(img.rgb.size()), img.rgb.data()))) {
    throw ImageError{L"cannot decode " + path};
  }
  for (size_t i = 0; i < img.rgb.size(); i += 3) std::swap(img.rgb[i], img.rgb[i + 2]);  // BGR -> RGB
  return img;
}

void SavePng(IWICImagingFactory* wic, const Image& img, const std::wstring& path) {
  std::vector<uint8_t> bgr(img.rgb);
  for (size_t i = 0; i < bgr.size(); i += 3) std::swap(bgr[i], bgr[i + 2]);
  ComPtr<IWICStream> stream;
  ComPtr<IWICBitmapEncoder> enc;
  ComPtr<IWICBitmapFrameEncode> frame;
  WICPixelFormatGUID fmt = GUID_WICPixelFormat24bppBGR;
  if (FAILED(wic->CreateStream(&stream)) || FAILED(stream->InitializeFromFilename(path.c_str(), GENERIC_WRITE)) ||
      FAILED(wic->CreateEncoder(GUID_ContainerFormatPng, nullptr, &enc)) ||
      FAILED(enc->Initialize(stream.Get(), WICBitmapEncoderNoCache)) ||
      FAILED(enc->CreateNewFrame(&frame, nullptr)) || FAILED(frame->Initialize(nullptr)) ||
      FAILED(frame->SetSize(img.w, img.h)) || FAILED(frame->SetPixelFormat(&fmt)) ||
      fmt != GUID_WICPixelFormat24bppBGR ||
      FAILED(frame->WritePixels(img.h, img.w * 3, static_cast<UINT>(bgr.size()), bgr.data())) ||
      FAILED(frame->Commit()) || FAILED(enc->Commit())) {
    throw ImageError{L"cannot write " + path};
  }
}

// ---------------------------------------------------------------- geometry

// 2x3 affine matrix: (x, y) -> (m[0]x + m[1]y + m[2], m[3]x + m[4]y + m[5]).
using Affine = std::array<double, 6>;

// True when every entry is a finite number (no NaN or infinity).
bool IsFinite(const Affine& m) {
  return std::all_of(m.begin(), m.end(), [](double v) { return std::isfinite(v); });
}

// The inverse of |m|, or nothing when |m| collapses the plane (bug #69).
std::optional<Affine> Invert(const Affine& m) {
  const double det = m[0] * m[4] - m[1] * m[3];
  if (!std::isfinite(det) || std::abs(det) < 1e-12) return std::nullopt;
  const double a = m[4] / det, b = -m[1] / det, c = -m[3] / det, d = m[0] / det;
  const Affine inverse{a, b, -(a * m[2] + b * m[5]), c, d, -(c * m[2] + d * m[5])};
  if (!IsFinite(inverse)) return std::nullopt;
  return inverse;
}

// Least-squares similarity transform (rotation, uniform scale, shift) src -> dst,
// or nothing when the src points coincide or aren't finite numbers (bug #69).
std::optional<Affine> Similarity(const std::array<std::array<double, 2>, 5>& src, const std::array<std::array<double, 2>, 5>& dst) {
  double mx = 0, my = 0, ux = 0, uy = 0;
  for (int i = 0; i < 5; i++) {
    mx += src[i][0] / 5;
    my += src[i][1] / 5;
    ux += dst[i][0] / 5;
    uy += dst[i][1] / 5;
  }
  double sxx = 0, sxy = 0, n = 0;
  for (int i = 0; i < 5; i++) {
    const double x = src[i][0] - mx, y = src[i][1] - my, u = dst[i][0] - ux, v = dst[i][1] - uy;
    sxx += x * u + y * v;
    sxy += x * v - y * u;
    n += x * x + y * y;
  }
  if (!std::isfinite(n) || n < 1e-6) return std::nullopt;
  const double a = sxx / n, b = sxy / n;
  const Affine m{a, -b, ux - (a * mx - b * my), b, a, uy - (b * mx + a * my)};
  if (!IsFinite(m)) return std::nullopt;
  return m;
}

// Bilinear sample; returns false outside the image or for NaN coordinates.
bool Sample(const Image& img, double x, double y, float out[3]) {
  if (!std::isfinite(x) || !std::isfinite(y)) return false;
  if (x < 0 || y < 0 || x > img.w - 1 || y > img.h - 1) return false;
  const int x0 = static_cast<int>(x), y0 = static_cast<int>(y);
  const int x1 = std::min(x0 + 1, img.w - 1), y1 = std::min(y0 + 1, img.h - 1);
  const double fx = x - x0, fy = y - y0;
  for (int c = 0; c < 3; c++) {
    out[c] = static_cast<float>(img.at(x0, y0, c) * (1 - fx) * (1 - fy) + img.at(x1, y0, c) * fx * (1 - fy) +
                                img.at(x0, y1, c) * (1 - fx) * fy + img.at(x1, y1, c) * fx * fy);
  }
  return true;
}

// ---------------------------------------------------------------- face detection (YuNet)

struct Face {
  float score;
  double x, y, w, h;                          // box in original pixels
  std::array<std::array<double, 2>, 5> pts;  // eyes, nose, mouth corners (image left first)
};

double Iou(const Face& a, const Face& b) {
  const double x1 = std::max(a.x, b.x), y1 = std::max(a.y, b.y);
  const double x2 = std::min(a.x + a.w, b.x + b.w), y2 = std::min(a.y + a.h, b.y + b.h);
  const double inter = std::max(0.0, x2 - x1) * std::max(0.0, y2 - y1);
  return inter / (a.w * a.h + b.w * b.h - inter);
}

std::vector<Face> Detect(Ort::Session& yunet, const Image& img) {
  constexpr int kSide = 640;  // the model's fixed input size
  const double s = static_cast<double>(kSide) / std::max(img.w, img.h);
  const int dw = std::max(1, static_cast<int>(std::lround(img.w * s)));
  const int dh = std::max(1, static_cast<int>(std::lround(img.h * s)));
  std::vector<float> blob(3 * kSide * kSide, 0.f);  // BGR planes, 0..255
  for (int y = 0; y < dh; y++) {
    for (int x = 0; x < dw; x++) {
      float px[3];
      Sample(img, std::clamp((x + 0.5) / s - 0.5, 0.0, img.w - 1.0), std::clamp((y + 0.5) / s - 0.5, 0.0, img.h - 1.0),
             px);
      for (int c = 0; c < 3; c++) blob[(2 - c) * kSide * kSide + y * kSide + x] = px[c];
    }
  }
  const std::array<int64_t, 4> shape{1, 3, kSide, kSide};
  auto mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
  Ort::Value input = Ort::Value::CreateTensor<float>(mem, blob.data(), blob.size(), shape.data(), shape.size());
  Ort::AllocatorWithDefaultOptions alloc;
  const std::string in_name = yunet.GetInputNameAllocated(0, alloc).get();
  std::vector<std::string> names;
  for (const char* kind : {"cls", "obj", "bbox", "kps"}) {
    for (int stride : {8, 16, 32}) names.push_back(std::string(kind) + "_" + std::to_string(stride));
  }
  std::vector<const char*> out_names;
  for (auto& n : names) out_names.push_back(n.c_str());
  const char* in_names[] = {in_name.c_str()};
  auto outs = yunet.Run(Ort::RunOptions{nullptr}, in_names, &input, 1, out_names.data(), out_names.size());

  std::vector<Face> found;
  for (int si = 0; si < 3; si++) {
    const int stride = 8 << si, cols = kSide / stride, cells = cols * cols;
    const float* cls = outs[0 + si].GetTensorData<float>();
    const float* obj = outs[3 + si].GetTensorData<float>();
    const float* box = outs[6 + si].GetTensorData<float>();
    const float* kps = outs[9 + si].GetTensorData<float>();
    for (int i = 0; i < cells; i++) {
      const float score = std::sqrt(std::clamp(cls[i], 0.f, 1.f) * std::clamp(obj[i], 0.f, 1.f));
      if (score < 0.7f) continue;
      const int r = i / cols, c = i % cols;
      const double cx = (c + box[i * 4]) * stride, cy = (r + box[i * 4 + 1]) * stride;
      const double bw = std::exp(box[i * 4 + 2]) * stride, bh = std::exp(box[i * 4 + 3]) * stride;
      Face f{score, (cx - bw / 2) / s, (cy - bh / 2) / s, bw / s, bh / s, {}};
      for (int k = 0; k < 5; k++) {
        f.pts[k] = {(kps[i * 10 + 2 * k] + c) * stride / s, (kps[i * 10 + 2 * k + 1] + r) * stride / s};
      }
      found.push_back(f);
    }
  }
  std::sort(found.begin(), found.end(), [](const Face& a, const Face& b) { return a.score > b.score; });
  std::vector<Face> kept;
  for (const auto& f : found) {
    if (std::all_of(kept.begin(), kept.end(), [&](const Face& k) { return Iou(f, k) < 0.3; })) kept.push_back(f);
  }
  return kept;
}

// ---------------------------------------------------------------- restoration (GFPGAN)

constexpr int kCrop = 512;
// FFHQ 5-point template for 512x512 crops (as used by GFPGAN's facexlib).
const std::array<std::array<double, 2>, 5> kTemplate{{{192.98138, 239.94708},
                                                       {318.90277, 240.1936},
                                                       {256.63416, 314.01935},
                                                       {201.26117, 371.41043},
                                                       {313.08905, 371.15118}}};

// Smooth 0..1 weight that fades out over `border` pixels at the crop's edges.
float Feather(double x, double y) {
  constexpr double border = 48;
  const double d = std::min(std::min(x, kCrop - 1 - x), std::min(y, kCrop - 1 - y));
  const double t = std::clamp(d / border, 0.0, 1.0);
  return static_cast<float>(t * t * (3 - 2 * t));
}

void Restore(Ort::Session& gfpgan, const Image& original, Image& up, const Face& face) {
  const std::optional<Affine> to_crop_or = Similarity(face.pts, kTemplate);  // original -> crop
  const std::optional<Affine> from_crop_or = to_crop_or ? Invert(*to_crop_or) : std::nullopt;
  if (!from_crop_or) return;  // degenerate landmarks: leave this face as upscaled
  const Affine& from_crop = *from_crop_or;

  std::vector<float> input(3 * kCrop * kCrop);
  for (int y = 0; y < kCrop; y++) {
    for (int x = 0; x < kCrop; x++) {
      float px[3] = {0, 0, 0};
      const double sx = from_crop[0] * x + from_crop[1] * y + from_crop[2];
      const double sy = from_crop[3] * x + from_crop[4] * y + from_crop[5];
      if (!Sample(original, sx, sy, px)) {  // outside the photo: repeat the edge
        Sample(original, std::clamp(sx, 0.0, original.w - 1.0), std::clamp(sy, 0.0, original.h - 1.0), px);
      }
      for (int c = 0; c < 3; c++) input[c * kCrop * kCrop + y * kCrop + x] = px[c] / 127.5f - 1.f;
    }
  }
  const std::array<int64_t, 4> shape{1, 3, kCrop, kCrop};
  auto mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
  Ort::Value in = Ort::Value::CreateTensor<float>(mem, input.data(), input.size(), shape.data(), shape.size());
  const char* in_names[] = {"input"};
  const char* out_names[] = {"output"};
  auto out = gfpgan.Run(Ort::RunOptions{nullptr}, in_names, &in, 1, out_names, 1);
  const float* o = out[0].GetTensorData<float>();
  Image restored;
  restored.w = restored.h = kCrop;
  restored.rgb.resize(kCrop * kCrop * 3);
  for (int c = 0; c < 3; c++) {
    for (int i = 0; i < kCrop * kCrop; i++) {
      restored.rgb[i * 3 + c] = static_cast<uint8_t>(std::clamp((o[c * kCrop * kCrop + i] + 1.f) * 127.5f, 0.f, 255.f) + 0.5f);
    }
  }

  // crop -> upscaled: from_crop followed by the original -> upscaled scale.
  const double sx = static_cast<double>(up.w) / original.w, sy = static_cast<double>(up.h) / original.h;
  const Affine crop_to_up{from_crop[0] * sx, from_crop[1] * sx, from_crop[2] * sx,
                          from_crop[3] * sy, from_crop[4] * sy, from_crop[5] * sy};
  const std::optional<Affine> up_to_crop_or = Invert(crop_to_up);
  if (!up_to_crop_or) return;
  const Affine& up_to_crop = *up_to_crop_or;
  double x0 = 1e18, y0 = 1e18, x1 = -1e18, y1 = -1e18;
  for (double cx : {0.0, kCrop - 1.0}) {
    for (double cy : {0.0, kCrop - 1.0}) {
      const double ux = crop_to_up[0] * cx + crop_to_up[1] * cy + crop_to_up[2];
      const double uy = crop_to_up[3] * cx + crop_to_up[4] * cy + crop_to_up[5];
      x0 = std::min(x0, ux), x1 = std::max(x1, ux), y0 = std::min(y0, uy), y1 = std::max(y1, uy);
    }
  }
  // Clamp before converting: a double outside int's range can't be cast.
  const auto clamp_to = [](double v, int hi) { return static_cast<int>(std::clamp(v, 0.0, static_cast<double>(hi))); };
  const int ix0 = clamp_to(x0, up.w - 1), iy0 = clamp_to(y0, up.h - 1);
  const int ix1 = clamp_to(x1 + 1, up.w - 1), iy1 = clamp_to(y1 + 1, up.h - 1);
  for (int y = iy0; y <= iy1; y++) {
    for (int x = ix0; x <= ix1; x++) {
      const double cx = up_to_crop[0] * x + up_to_crop[1] * y + up_to_crop[2];
      const double cy = up_to_crop[3] * x + up_to_crop[4] * y + up_to_crop[5];
      float px[3];
      if (!Sample(restored, cx, cy, px)) continue;
      const float a = Feather(cx, cy);
      uint8_t* dst = &up.rgb[(static_cast<size_t>(y) * up.w + x) * 3];
      for (int c = 0; c < 3; c++) dst[c] = static_cast<uint8_t>(dst[c] * (1 - a) + px[c] * a + 0.5f);
    }
  }
}

// Index (as IDXGIFactory::EnumAdapters counts) of the high-performance GPU.
int HighPerformanceAdapter() {
  ComPtr<IDXGIFactory6> f6;
  if (FAILED(CreateDXGIFactory2(0, IID_PPV_ARGS(&f6)))) return 0;
  ComPtr<IDXGIAdapter1> best;
  if (FAILED(f6->EnumAdapterByGpuPreference(0, DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE, IID_PPV_ARGS(&best)))) return 0;
  DXGI_ADAPTER_DESC1 want{};
  best->GetDesc1(&want);
  ComPtr<IDXGIAdapter1> a;
  for (UINT i = 0; f6->EnumAdapters1(i, &a) != DXGI_ERROR_NOT_FOUND; i++) {
    DXGI_ADAPTER_DESC1 d{};
    a->GetDesc1(&d);
    if (d.AdapterLuid.LowPart == want.AdapterLuid.LowPart && d.AdapterLuid.HighPart == want.AdapterLuid.HighPart) {
      return static_cast<int>(i);
    }
  }
  return 0;
}

// Checks the geometry guards (bug #69) without models or images: landmarks
// that coincide or aren't numbers give no transform, NaN never gets sampled.
int SelfTest() {
  int failures = 0;
  const auto check = [&failures](bool ok, const wchar_t* what) {
    if (!ok) {
      std::fwprintf(stderr, L"self-test failed: %ls\n", what);
      failures++;
    }
  };
  check(Similarity(kTemplate, kTemplate).has_value(), L"normal landmarks give a transform");
  std::array<std::array<double, 2>, 5> same{};
  for (auto& pt : same) pt = {100.0, 100.0};
  check(!Similarity(same, kTemplate).has_value(), L"coinciding landmarks are refused");
  auto nan = kTemplate;
  nan[2][0] = std::nan("");
  check(!Similarity(nan, kTemplate).has_value(), L"NaN landmarks are refused");
  check(!Invert(Affine{0, 0, 1, 0, 0, 1}).has_value(), L"a singular matrix has no inverse");
  Image tiny;
  tiny.w = tiny.h = 2;
  tiny.rgb.assign(12, 0);
  float px[3];
  check(!Sample(tiny, std::nan(""), 0.5, px), L"NaN is not sampled");
  check(Sample(tiny, 0.5, 0.5, px), L"inside the image is sampled");
  if (failures == 0) std::fwprintf(stdout, L"self-test ok\n");
  return failures == 0 ? 0 : 1;
}

}  // namespace

int wmain(int argc, wchar_t** argv) {
  if (argc == 2 && std::wstring(argv[1]) == L"--self-test") return SelfTest();
  if (argc < 4) {
    std::fwprintf(stderr, L"usage: make4k_faces.exe <original.png> <upscaled.png> <output.png> [--cpu]\n");
    return 2;
  }
  const bool cpu = argc > 4 && std::wstring(argv[4]) == L"--cpu";
  wchar_t exe[MAX_PATH];
  GetModuleFileNameW(nullptr, exe, MAX_PATH);
  const fs::path dir = fs::path(exe).parent_path();

  if (FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) return 3;
  ComPtr<IWICImagingFactory> wic;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic)))) return 3;

  Image original, up;
  try {
    original = LoadImageFile(wic.Get(), argv[1]);
    up = LoadImageFile(wic.Get(), argv[2]);
  } catch (const ImageError& e) {
    std::fwprintf(stderr, L"%ls\n", e.what.c_str());
    return 3;
  }

  try {
    Ort::Env env(ORT_LOGGING_LEVEL_ERROR, "make4k_faces");
    Ort::SessionOptions cpu_opts;
    Ort::Session yunet(env, (dir / L"yunet_2023mar.onnx").c_str(), cpu_opts);
    std::vector<Face> faces = Detect(yunet, original);
    std::printf("faces %zu\n", faces.size());
    std::fflush(stdout);

    // Only faces the 512 crop can add detail to: GFPGAN's template has 126 px
    // between the eyes, so bigger faces would lose detail.
    std::vector<Face> to_restore;
    for (const auto& f : faces) {
      const double eyes = std::hypot(f.pts[1][0] - f.pts[0][0], f.pts[1][1] - f.pts[0][1]);
      std::printf("face %.0f,%.0f %.0fx%.0f score %.2f eyes %.1f\n", f.x, f.y, f.w, f.h, f.score, eyes);
      if (eyes < 126) to_restore.push_back(f);
    }
    if (!to_restore.empty()) {
      Ort::SessionOptions opts;
      bool on_gpu = false;
      if (!cpu) {
        opts.DisableMemPattern();
        opts.SetExecutionMode(ORT_SEQUENTIAL);
        OrtStatus* status = OrtSessionOptionsAppendExecutionProvider_DML(opts, HighPerformanceAdapter());
        on_gpu = status == nullptr;
        if (status) Ort::GetApi().ReleaseStatus(status);
      }
      std::unique_ptr<Ort::Session> gfpgan;
      const fs::path model = dir / L"gfpgan_v1.4.onnx";
      try {
        gfpgan = std::make_unique<Ort::Session>(env, model.c_str(), on_gpu ? opts : cpu_opts);
      } catch (const Ort::Exception&) {
        if (!on_gpu) throw;
        gfpgan = std::make_unique<Ort::Session>(env, model.c_str(), cpu_opts);  // GPU failed: use the CPU
      }
      for (const auto& f : to_restore) Restore(*gfpgan, original, up, f);
    }
    std::printf("restored %zu\n", to_restore.size());
  } catch (const Ort::Exception& e) {
    std::fprintf(stderr, "model error: %s\n", e.what());
    return 4;
  }

  try {
    SavePng(wic.Get(), up, argv[3]);
  } catch (const ImageError& e) {
    std::fwprintf(stderr, L"%ls\n", e.what.c_str());
    return 3;
  }
  return 0;
}
