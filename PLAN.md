# Make4K: project plan

Windows desktop app that AI-upscales images to 4K, fully offline.
**Stack:** Flutter (Windows desktop) + bundled Real-ESRGAN ncnn-vulkan engine (needs a Vulkan-capable GPU).

Legend: **E** = Epic, **S** = Story (sub-issue of its epic), **T** = Task (checklist inside its story).
Milestones: **MVP** (first usable build) · **v1.0** (polished release) · **Later**.

---

## E1. Foundation & AI engine (MVP)

**S1.1 Project setup.** As a developer, I have a Flutter Windows project that builds in CI.
- [x] T: Verify Flutter Windows toolchain (Visual Studio C++ workload)
- [x] T: Create Flutter project `make4k` with Windows target
- [x] T: Add `.gitignore`, README, MIT license
- [x] T: GitHub Actions workflow: `flutter analyze`, test, Windows build

**S1.2 Bundle the AI engine.** As a user, the AI works offline with nothing extra to install.
- [x] T: Ship `realesrgan-ncnn-vulkan.exe` + models with the Windows build
- [x] T: Add Real-ESRGAN / ncnn license notices (BSD-3)
- [x] T: Dart `EngineService`: run the exe, parse % progress from stderr, cancel
- [x] T: Detect GPUs and prefer a dedicated one; warn when only integrated graphics exist and explain when none is found (the engine has no CPU mode)

## E2. Upscaling pipeline

**S2.1 Upscale one image to 4K (MVP).** As a user, I get a sharp 4K version of any image whatever its size.
- [x] T: Read image size and apply EXIF rotation
- [x] T: Choose AI passes by size (≥3840: none · ≥960: one 4× pass · smaller: two; inputs above 1920 px are scaled to 1920 before a pass)
- [x] T: High-quality final resize so the long side is exactly 3840 px
- [x] T: Save next to original as `name_4K.jpg/png`, never overwrite

**S2.2 Output shape options (v1.0).** As a user, I choose how non-16:9 images become 4K.
(The choice belongs in the S3.4 Settings dialog and must be remembered there too.)
- [x] T: Long side 3840 (keep shape, default)
- [x] T: Fit 3840×2160 with blurred background (darkened, blurred at 1/16 size; transparent bars for images with
  transparency; detail boost only on the image, not the bars; AI passes planned for the size the image is shown at)
- [x] T: Fill 3840×2160 with centred crop (cropped while decoding, before AI passes and face restoration, so passes are
  planned for the kept part and face boxes line up)
- [x] T: Auto-swap to 2160×3840 for portrait images (an option for Fit/Fill, on by default; Settings dialog "Shape of
  4K images", remembered in settings.json; the queue shows the target size)

**S2.3 Photo vs art model (v1.0).** As a user, I pick the model that suits my image.
- [x] T: Photo (`realesrgan-x4plus`) and Art/anime (`realesrgan-x4plus-anime`) options (done with S2.6's picker)

**S2.4 Robustness (v1.0).** As a user, odd images don't crash the app.
- [x] T: Keep transparency for PNGs (done in bug #27; also 16-bit, greyscale+alpha and palette PNGs)
- [x] T: Tile very large images to avoid GPU out-of-memory (engine input is capped at 1920 px and tiled automatically; a failed AI pass is retried once with 32 px tiles; images over 4K are scaled down while decoding, big JPEGs at reduced scale)
- [x] T: Clear per-image error messages + log file (`%LOCALAPPDATA%\Make4K\logs\make4k.log`, rotated at 1 MB; "Show log" on failed images)
- [x] T: Unsupported formats (webp/heic) handled or reported (WebP, CMYK JPEG, animated GIF/WebP as first frame with a note; HEIC/AVIF listed as "not supported yet")

**S2.5 Detail boost (v1.0).** As a user, my 4K images look crisp, not soft or waxy.
- [x] T: Light sharpening (unsharp mask) after the final resize, tuned on photos and art
- [x] T: Detail boost on/off setting (default on), applied to the final image only
- [x] T: Tests: the boost raises measured fine detail and doesn't create halos on flat areas
- [x] T: Put the photo's own fine detail back after the AI step, and sharpen less the closer the photo is to 4K (bug #9)
- [x] T: Put faint texture (skin, fabric) back too, at every photo size, and keep compression blocks out of smooth areas (bug #14)
- [x] T: Put detail back softly in small photos, so their pixels do not show as a grid (bug #24)

**S2.6 More AI models (v1.0).** As a user, I can try a model that keeps more natural texture.
- [x] T: Add `realesr-general-x4v3` (BSD-3) as "Natural", converted from the official .pth by `tools/convert_srvgg.py` (no PyTorch)
- [x] T: ~~Denoise strength setting~~ dropped: the weak-denoise variant was worse on every ground-truth test image
- [x] T: Licence check: only models whose licence allows a commercial app (no CC BY-NC models)
- [x] T: Fetch, verify (SHA256) and bundle the new model files, and list them in THIRD_PARTY_NOTICES
- [x] T: Model picker (Photo · Natural · Art) with a tooltip on what each model is good at
- [x] T: Transparency handled by the app, not the engine (the engine's alpha path corrupts this model's output)

**S2.7 Face restoration (v1.0, spike first).** As a user, faces in small photos come out sharp and natural.
- [x] T: Spike: find a face-restoration model with a commercial-friendly licence that runs on Vulkan/ncnn (or another GPU runtime we can bundle)
  (GFPGAN v1.4 + YuNet on ONNX Runtime/DirectML; GFPGAN's FFHQ training data is non-commercial, fine while Make4K is free)
- [x] T: Detect faces, restore them, and blend them back into the 4K image
- [x] T: Face restoration on/off setting (default off until quality is proven)

## E3. Desktop UI

**S3.1 Add images (MVP).** As a user, I drag images onto the window or pick them.
- [x] T: Drag & drop files/folders onto the window
- [x] T: "Add images" file picker
- [x] T: Queue list: thumbnail, name, source resolution, planned work ("1280×720 → 4× AI")

**S3.2 Progress & control (MVP).** As a user, I see progress and can stop.
- [x] T: Per-image and overall progress bars
- [x] T: Cancel current / cancel all
- [x] T: "Open folder" / "Show file" when done

**S3.3 Before/after compare (v1.0).** As a user, I compare the original and the 4K result.
- [x] T: Split slider view with zoom/pan to 100% (Compare button or thumbnail click on finished images; wheel/keys/double-click zoom, Fit/100%, EXIF-upright original, checkerboard behind transparency)

**S3.4 Settings (v1.0).** As a user, my choices are remembered.
- [x] T: Settings panel: model, shape, format (JPG/PNG), JPG quality, output folder (gear button opens a dialog
  with format: Same as original / JPEG / PNG, JPEG quality 60-100 and output folder; model, Detail boost and
  Restore faces stay in the bottom bar. Shape was added with S2.2: Keep shape / Fit 16:9 / Fill 16:9 and
  the portrait swap, at the top of the dialog)
- [x] T: Persist settings between launches (%APPDATA%\Make4K\settings.json, written atomically, defaults on a
  missing or corrupt file; window size, position and maximized state in window.json beside it, saved by the
  Windows runner)

**S3.5 App look (v1.0).**
- [x] T: App icon, light/dark theme, window title and about box (icon drawn by `tools/make_icon.dart`; Light/Dark/Like Windows in Settings; native title bar follows the theme)

**S3.6 Redo (v1.0).** As a user, I can make a finished photo 4K again with other settings, such as Restore faces.
- [x] T: Redo button on finished images: runs only that image with the settings chosen now; the earlier result stays on disk, and comes back in the list if the redo is cancelled

## E4. Packaging & release (v1.0)

**S4.1 Installable app.** As a user, I install Make4K like any Windows app.
- [x] T: Installer (Inno Setup) + portable zip (per-user, no admin; `tools/package.ps1`; VC++ runtime app-local)
- [x] T: Version number shown in the app (About button and title tooltip, from the pubspec version via the runner)

**S4.2 Release automation.** As a developer, tagging a version publishes a release.
- [x] T: GitHub Actions: build on tag, attach installer + zip to a GitHub Release (plus SHA256SUMS.txt; manual run is a dry run)

**S4.3 Explorer right-click "Make 4K" (optional).** As a user, I can upscale without opening the app.
- [x] T: Installer registers a per-user context-menu entry that opens the app with the files (optional task, ticked
  by default; HKCU `SystemFileAssociations` for every supported image type and `Directory`; classic verb, so on
  Windows 11 it is under "Show more options": a top-level entry needs a packaged IExplorerCommand, out of scope.
  Make4K became single-instance so a multi-selection, one process per file, lands in one window as one batch.
  Files are only added to the list; the user presses Make 4K)

## E5. Android version (Later)

**S5.1 Feasibility spike.** Run Real-ESRGAN on-device and measure speed/quality.
**S5.2 Android UI** reusing the Flutter screens.
**S5.3 Google Play release** (NerdyApps account).

---

## GitHub dashboard (Projects)

The board is private to the maintainer; the issues and milestones are public.

- **Issues:** each epic and story is an issue; stories are sub-issues of their epic; tasks are checklists in the story.
- **Labels:** `epic`, `story`, `task`, `user-action` (only the owner can do it), plus area labels `engine`, `pipeline`, `ui`, `release`, `android`, `infra`.
- **Milestones:** MVP, v1.0, Later.
- **Project fields:** Status (Backlog · Ready · In progress · In review · Done), Priority (P0–P2), Size (XS–XL), Milestone, Parent issue, Sub-issues progress.
- **Views** (same layout as the other NerdyApps boards): Board (columns by Status) · Current milestone (board, MVP) · Backlog (table) · Epics & stories (table with sub-issue progress) · My actions (`user-action` items).
