import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../pipeline/upscale_plan.dart';
import 'compare_images.dart';
import 'compare_transform.dart';

/// Full-window before/after view: the original left of a draggable divider,
/// the 4K result right of it, both drawn in the result's pixel space so the
/// same detail lines up. Wheel zooms around the cursor, dragging pans, and
/// dragging near the divider moves it.
class CompareView extends StatefulWidget {
  const CompareView({super.key, required this.originalPath, required this.resultPath, this.loader, this.shape});

  final String originalPath;
  final String resultPath;

  /// Where the original lies in the result (Fit and Fill, S2.2); null when
  /// it covers the whole result.
  final ShapePlan? shape;

  /// Loads the images; defaults to [loadCompareImages].
  final CompareLoader? loader;

  /// Opens the view over the whole window.
  static Future<void> open(
    BuildContext context, {
    required String originalPath,
    required String resultPath,
    ShapePlan? shape,
  }) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => CompareView(originalPath: originalPath, resultPath: resultPath, shape: shape),
    ),
  );

  @override
  State<CompareView> createState() => CompareViewState();
}

enum _Zoom { fit, actual }

/// Drags starting this close to the divider (logical pixels) move it.
const dividerGrabDistance = 16.0;

/// Each wheel notch (100 scroll units) zooms by this much.
const _wheelStep = 1.25;

/// Each +/- key press or button zooms by this much.
const _keyStep = 1.5;

@visibleForTesting
class CompareViewState extends State<CompareView> {
  CompareImages? _images;
  String? _problem;

  /// Divider position as a share of the view's width (0 = all 4K, 1 = all original).
  double divider = 0.5;

  /// Null while showing the whole image ("Fit", which follows window resizes).
  CompareTransform? _manual;

  Size _viewport = Size.zero;
  bool _draggingDivider = false;
  bool _panning = false;
  bool _nearDivider = false;
  ui.Image? _checker;
  Brightness? _checkerBrightness;

  /// The transform being shown.
  CompareTransform? get transform {
    final image = _imageSize;
    if (image == null || _viewport.isEmpty) return null;
    return _manual?.clamped(image, _viewport) ?? CompareTransform.fit(image, _viewport);
  }

  double get _dpr => MediaQuery.devicePixelRatioOf(context);

  Size? get _imageSize {
    final r = _images?.result.image;
    return r == null ? null : Size(r.width.toDouble(), r.height.toDouble());
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // Checked up front so a moved or deleted file gets a clear message.
    if (!File(widget.resultPath).existsSync()) {
      _problem = 'The 4K image is no longer at ${widget.resultPath}. It may have been moved or deleted.';
      return;
    }
    if (!File(widget.originalPath).existsSync()) {
      _problem = 'The original image is no longer at ${widget.originalPath}. It may have been moved or deleted.';
      return;
    }
    try {
      final load = widget.loader ?? (String o, String r) => loadCompareImages(o, r, shape: widget.shape);
      final images = await load(widget.originalPath, widget.resultPath);
      if (!mounted) {
        images.original.image.dispose();
        images.result.image.dispose();
        return;
      }
      setState(() => _images = images);
    } on Object {
      if (mounted) setState(() => _problem = "Couldn't open the images to compare them.");
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final brightness = Theme.of(context).brightness;
    if (brightness != _checkerBrightness) {
      _checker?.dispose();
      _checker = _makeChecker(brightness);
      _checkerBrightness = brightness;
    }
  }

  @override
  void dispose() {
    _images?.original.image.dispose();
    _images?.result.image.dispose();
    _checker?.dispose();
    super.dispose();
  }

  // ---- zoom ----

  _Zoom? get _zoomMode {
    if (_manual == null) return _Zoom.fit;
    final t = transform;
    if (t != null && (t.scale - CompareTransform.actualPixelsScale(_dpr)).abs() < 1e-9) return _Zoom.actual;
    return null;
  }

  void fit() => setState(() => _manual = null);

  /// 100%: one image pixel per screen pixel, keeping the image point at the
  /// centre of the view (or under [focal]) in place.
  void actualPixels([Offset? focal]) {
    final t = transform, image = _imageSize;
    if (t == null || image == null) return;
    final scale = CompareTransform.actualPixelsScale(_dpr);
    setState(() => _manual = t.zoomAround(focal ?? _viewport.center(Offset.zero), scale).clamped(image, _viewport));
  }

  void zoomBy(double factor, [Offset? focal]) {
    final t = transform, image = _imageSize;
    if (t == null || image == null) return;
    setState(() => _manual = t.zoomBy(factor, focal ?? _viewport.center(Offset.zero), image, _viewport, _dpr));
  }

  // ---- input ----

  double get _dividerX => divider * _viewport.width;

  bool _isNearDivider(Offset p) => (p.dx - _dividerX).abs() <= dividerGrabDistance;

  void _onPanStart(DragStartDetails d) {
    _draggingDivider = _isNearDivider(d.localPosition);
    setState(() => _panning = !_draggingDivider);
  }

  void _onPanUpdate(DragUpdateDetails d) {
    if (_draggingDivider) {
      setState(() => divider = (d.localPosition.dx / _viewport.width).clamp(0.0, 1.0));
      return;
    }
    final t = transform, image = _imageSize;
    if (t == null || image == null) return;
    final next = t.panBy(d.delta).clamped(image, _viewport);
    if (next != t) setState(() => _manual = next); // at Fit there is nowhere to pan: stay in Fit
  }

  void _onPanEnd() => setState(() {
    _draggingDivider = false;
    _panning = false;
  });

  void _onPointerSignal(PointerSignalEvent e) {
    if (e is PointerScrollEvent && e.scrollDelta.dy != 0) {
      zoomBy(math.pow(_wheelStep, -e.scrollDelta.dy / 100).toDouble(), e.localPosition);
    }
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final key = e.logicalKey;
    final char = e.character;
    if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).maybePop();
    } else if (char == '+' || char == '=' || key == LogicalKeyboardKey.numpadAdd) {
      zoomBy(_keyStep);
    } else if (char == '-' || key == LogicalKeyboardKey.numpadSubtract) {
      zoomBy(1 / _keyStep);
    } else if (e is KeyDownEvent && (char == 'f' || char == 'F' || char == '0')) {
      fit();
    } else if (e is KeyDownEvent && char == '1') {
      actualPixels();
    } else if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
      final step = key == LogicalKeyboardKey.arrowLeft ? -0.02 : 0.02;
      setState(() => divider = (divider + step).clamp(0.0, 1.0));
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // ---- build ----

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = transform;
    final zoomMode = _zoomMode;
    final loaded = _images != null;

    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      // Its own messenger: the main window's messages (e.g. "1 image saved as
      // 4K", which stays until dismissed) would otherwise cover the image.
      child: ScaffoldMessenger(
        child: Scaffold(
          backgroundColor: theme.colorScheme.surfaceContainerLowest,
          appBar: AppBar(
            leading: IconButton(
              tooltip: 'Close (Esc)',
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            title: Text('Compare · ${p.basename(widget.originalPath)}', overflow: TextOverflow.ellipsis),
            actions: [
              if (loaded) ...[
                IconButton(
                  tooltip: 'Zoom out (−)',
                  onPressed: () => zoomBy(1 / _keyStep),
                  icon: const Icon(Icons.zoom_out),
                ),
                SizedBox(
                  width: 56,
                  child: Text(
                    t == null ? '' : '${(t.zoom(_dpr) * 100).round()}%',
                    key: const ValueKey('zoom-level'),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    softWrap: false,
                    style: theme.textTheme.labelLarge,
                  ),
                ),
                IconButton(tooltip: 'Zoom in (+)', onPressed: () => zoomBy(_keyStep), icon: const Icon(Icons.zoom_in)),
                const SizedBox(width: 8),
                SegmentedButton<_Zoom>(
                  showSelectedIcon: false,
                  emptySelectionAllowed: true,
                  segments: const [
                    ButtonSegment(value: _Zoom.fit, label: Text('Fit'), tooltip: 'Show the whole image (F)'),
                    ButtonSegment(
                      value: _Zoom.actual,
                      label: Text('100%'),
                      tooltip: 'One image pixel per screen pixel (1)',
                    ),
                  ],
                  selected: {?zoomMode},
                  onSelectionChanged: (s) {
                    // Tapping the selected segment again empties the set: redo that zoom.
                    final picked = s.isEmpty ? zoomMode : s.single;
                    picked == _Zoom.actual ? actualPixels() : fit();
                  },
                ),
                const SizedBox(width: 12),
              ],
            ],
          ),
          body: _problem != null
              ? _Problem(message: _problem!)
              : !loaded
              ? const Center(child: CircularProgressIndicator())
              : LayoutBuilder(builder: (context, constraints) => _viewer(context, constraints.biggest)),
        ),
      ),
    );
  }

  Widget _viewer(BuildContext context, Size viewport) {
    if (viewport != _viewport) {
      // The app bar's zoom level was built before the view was measured.
      _viewport = viewport;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
    final images = _images!;
    final t = transform!;
    final scheme = Theme.of(context).colorScheme;
    final x = _dividerX;
    final cursor = _draggingDivider || (_nearDivider && !_panning)
        ? SystemMouseCursors.resizeColumn
        : _panning
        ? SystemMouseCursors.grabbing
        : SystemMouseCursors.grab;

    return MouseRegion(
      cursor: cursor,
      onHover: (e) {
        final near = _isNearDivider(e.localPosition);
        if (near != _nearDivider) setState(() => _nearDivider = near);
      },
      child: Listener(
        onPointerSignal: _onPointerSignal,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // Decide divider-or-pan from where the button went down, not where
          // the drag was recognised.
          dragStartBehavior: DragStartBehavior.down,
          onPanStart: _onPanStart,
          onPanUpdate: _onPanUpdate,
          onPanEnd: (_) => _onPanEnd(),
          onPanCancel: _onPanEnd,
          onDoubleTapDown: (d) => _lastDoubleTap = d.localPosition,
          // Double-click toggles Fit and 100% at the clicked point.
          onDoubleTap: () => _zoomMode == _Zoom.fit ? actualPixels(_lastDoubleTap) : fit(),
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: ComparePainter(
                    original: images.original.image,
                    result: images.result.image,
                    transform: t,
                    dividerX: x,
                    devicePixelRatio: _dpr,
                    checker: _checker,
                    shape: widget.shape,
                  ),
                ),
              ),
              // The divider: a line with a round handle.
              Positioned(
                left: x - 1,
                top: 0,
                bottom: 0,
                width: 2,
                child: IgnorePointer(child: ColoredBox(color: scheme.primary)),
              ),
              Positioned(
                left: x - 18,
                top: viewport.height / 2 - 18,
                child: IgnorePointer(
                  child: Material(
                    key: const ValueKey('divider-handle'),
                    color: scheme.primary,
                    shape: const CircleBorder(),
                    elevation: 3,
                    child: SizedBox.square(
                      dimension: 36,
                      child: Icon(Icons.compare_arrows, size: 22, color: scheme.onPrimary),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 12,
                top: 12,
                child: _Label(text: 'Original', detail: _dims(images.original)),
              ),
              Positioned(
                right: 12,
                top: 12,
                child: _Label(text: '4K', detail: _dims(images.result)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Offset? _lastDoubleTap;

  static String _dims(ShownImage s) => '${s.sourceWidth} × ${s.sourceHeight}';
}

/// Grey checkerboard tile (2 × 2 squares of 8 px) shown behind transparency.
ui.Image _makeChecker(Brightness brightness) {
  const square = 8.0;
  final dark = brightness == Brightness.dark;
  final a = Paint()..color = dark ? const Color(0xFF3C3C3C) : const Color(0xFFFFFFFF);
  final b = Paint()..color = dark ? const Color(0xFF2A2A2A) : const Color(0xFFDDDDDD);
  final recorder = ui.PictureRecorder();
  Canvas(recorder)
    ..drawRect(const Rect.fromLTWH(0, 0, square * 2, square * 2), a)
    ..drawRect(const Rect.fromLTWH(square, 0, square, square), b)
    ..drawRect(const Rect.fromLTWH(0, square, square, square), b);
  final picture = recorder.endRecording();
  try {
    return picture.toImageSync(square.toInt() * 2, square.toInt() * 2);
  } finally {
    picture.dispose();
  }
}

/// Paints the original left of [dividerX] and the result right of it, both
/// stretched over the result's rectangle under [transform].
class ComparePainter extends CustomPainter {
  ComparePainter({
    required this.original,
    required this.result,
    required this.transform,
    required this.dividerX,
    required this.devicePixelRatio,
    this.checker,
    this.shape,
  });

  /// Where the original lies in the result; null: it covers all of it.
  final ShapePlan? shape;

  final ui.Image original;
  final ui.Image result;
  final CompareTransform transform;
  final double dividerX;
  final double devicePixelRatio;
  final ui.Image? checker;

  @override
  void paint(Canvas canvas, Size size) {
    final image = Size(result.width.toDouble(), result.height.toDouble());
    final dst = CompareTransform(
      scale: transform.scale,
      offset: transform.snappedOffset(devicePixelRatio),
    ).imageRect(image);
    final view = Offset.zero & size;
    final visible = dst.intersect(view);
    if (visible.isEmpty) return;

    final checker = this.checker;
    if (checker != null) {
      canvas.drawRect(
        visible,
        Paint()..shader = ImageShader(checker, TileMode.repeated, TileMode.repeated, Matrix4.identity().storage),
      );
    }

    // Zoomed in past 100% the result shows its real pixels; zoomed out it is
    // smoothed. The original is always smoothed: it is being enlarged a lot.
    final resultQuality = transform.zoom(devicePixelRatio) > 1.001 ? FilterQuality.none : FilterQuality.medium;

    // The original goes where it lies in the result: for Fill only its kept
    // part is drawn, for Fit it fills only the image's place, and the result's
    // blurred bars stay visible around it on both sides of the divider.
    var originalSrc = Rect.fromLTWH(0, 0, original.width.toDouble(), original.height.toDouble());
    var originalDst = dst;
    final plan = shape;
    if (plan != null) {
      final sx = original.width / plan.sourceWidth, sy = original.height / plan.sourceHeight;
      final c = plan.crop, i = plan.image;
      originalSrc = Rect.fromLTWH(c.left * sx, c.top * sy, c.width * sx, c.height * sy);
      final rx = dst.width / plan.width, ry = dst.height / plan.height;
      originalDst = Rect.fromLTWH(dst.left + i.left * rx, dst.top + i.top * ry, i.width * rx, i.height * ry);
    }
    final left = Rect.fromLTRB(view.left, view.top, dividerX, view.bottom);
    if (originalDst != dst) {
      canvas.save();
      canvas.clipPath(Path.combine(PathOperation.difference, Path()..addRect(left), Path()..addRect(originalDst)));
      canvas.drawImageRect(result, Offset.zero & image, dst, Paint()..filterQuality = resultQuality);
      canvas.restore();
    }
    canvas.save();
    canvas.clipRect(left);
    canvas.drawImageRect(original, originalSrc, originalDst, Paint()..filterQuality = FilterQuality.high);
    canvas.restore();

    canvas.save();
    canvas.clipRect(Rect.fromLTRB(dividerX, view.top, view.right, view.bottom));
    canvas.drawImageRect(result, Offset.zero & image, dst, Paint()..filterQuality = resultQuality);
    canvas.restore();
  }

  @override
  bool shouldRepaint(ComparePainter old) =>
      old.original != original ||
      old.result != result ||
      old.transform != transform ||
      old.dividerX != dividerX ||
      old.devicePixelRatio != devicePixelRatio ||
      old.shape != shape ||
      old.checker != checker;
}

class _Label extends StatelessWidget {
  const _Label({required this.text, required this.detail});

  final String text;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.inverseSurface.withValues(alpha: 0.75),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: text,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                TextSpan(
                  text: '  $detail',
                  style: TextStyle(color: scheme.onInverseSurface.withValues(alpha: 0.8)),
                ),
              ],
            ),
            style: theme.textTheme.labelLarge?.copyWith(color: scheme.onInverseSurface),
          ),
        ),
      ),
    );
  }
}

class _Problem extends StatelessWidget {
  const _Problem({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.broken_image_outlined, size: 64, color: theme.colorScheme.error),
            const SizedBox(height: 16),
            Text("Can't compare this image", style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Text(message, textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
            ),
            const SizedBox(height: 24),
            FilledButton.tonal(onPressed: () => Navigator.of(context).maybePop(), child: const Text('Close')),
          ],
        ),
      ),
    );
  }
}
