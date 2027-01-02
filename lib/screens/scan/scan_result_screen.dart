import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/ar_capture_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/photo_page.dart';
import '../../shared/providers/app_state_provider.dart';

class ScanResultScreen extends ConsumerStatefulWidget {
  final Map<String, dynamic> data;
  const ScanResultScreen({super.key, required this.data});

  @override
  ConsumerState<ScanResultScreen> createState() => _ScanResultScreenState();
}

class _ScanResultScreenState extends ConsumerState<ScanResultScreen> {

  // ── Compute room dimensions from XZ floor-plan points ──────────────────
  //
  // Uses PCA on the floor polygon to find the room's principal axes, so
  // width/depth reflect actual room span regardless of how the room is
  // rotated relative to the ARKit world coordinate system.  A bounding-box
  // approach inflates both dimensions for any non-axis-aligned room.

  _RoomDimensions _computeDimensions(List<Offset> pts) {
    if (pts.length < 2) return _RoomDimensions(0, 0, 0, 0);

    final n = pts.length.toDouble();
    final cx = pts.fold(0.0, (s, p) => s + p.dx) / n;
    final cy = pts.fold(0.0, (s, p) => s + p.dy) / n;

    double cxx = 0, cxy = 0, cyy = 0;
    for (final p in pts) {
      final dx = p.dx - cx, dy = p.dy - cy;
      cxx += dx * dx; cxy += dx * dy; cyy += dy * dy;
    }
    cxx /= n; cxy /= n; cyy /= n;

    // Eigen-decomposition of the 2×2 symmetric covariance matrix
    final trace = cxx + cyy;
    final det   = cxx * cyy - cxy * cxy;
    final disc  = math.sqrt(math.max(0.0, trace * trace / 4 - det));
    final angle = math.atan2(cxy, cxx - (trace / 2 - disc));
    final e1x = math.cos(angle), e1y = math.sin(angle);
    final e2x = -e1y,            e2y =  e1x;

    double min1 = double.infinity,  max1 = double.negativeInfinity;
    double min2 = double.infinity,  max2 = double.negativeInfinity;
    for (final p in pts) {
      final dx = p.dx - cx, dy = p.dy - cy;
      final t1 = dx * e1x + dy * e1y;
      final t2 = dx * e2x + dy * e2y;
      if (t1 < min1) min1 = t1; if (t1 > max1) max1 = t1;
      if (t2 < min2) min2 = t2; if (t2 > max2) max2 = t2;
    }

    final span1 = max1 - min1;
    final span2 = max2 - min2;

    // Shoelace area
    double area = 0;
    for (int i = 0; i < pts.length; i++) {
      final a = pts[i], b = pts[(i + 1) % pts.length];
      area += a.dx * b.dy - b.dx * a.dy;
    }
    area = area.abs() / 2;

    // Height from ceiling/floor Y samples passed in via widget.data
    final ceilingY = (widget.data['ceilingY'] as num?)?.toDouble();
    final floorY   = (widget.data['floorY']   as num?)?.toDouble();
    final height   = (ceilingY != null && floorY != null)
        ? (ceilingY - floorY).abs()
        : 0.0;

    return _RoomDimensions(
      math.min(span1, span2),
      math.max(span1, span2),
      area,
      height,
    );
  }

  // ── Buffer scan data locally (no network) ───────────────────────────────
  //
  // Nothing is sent to Supabase here. Data is held in AppState until the
  // user explicitly taps Save on the final results screen (after generate +
  // segment + match), so scanning works fully offline.

  void _confirmDone() {
    final snapshot  = widget.data['snapshot'] as Map<String, dynamic>?;
    final ceilingY  = widget.data['ceilingY'];
    final floorY    = widget.data['floorY'];
    final height    = (ceilingY != null && floorY != null)
        ? ((ceilingY as num) - (floorY as num)).abs()
        : null;

    final spatialData = {
      'captureMode':     snapshot?['captureMode'] ?? 'standard',
      'cornerCount':     widget.data['cornerCount'],
      'floorPlanPoints': widget.data['floorPlanPoints'],
      'ceilingY':        ceilingY,
      'floorY':          floorY,
      'heightMeters':    height,
      'hasDepthMap':     snapshot?['depthMapPng'] != null,
      'hasMeshAnchors':  (snapshot?['meshAnchors'] as List?)?.isNotEmpty == true,
      'meshAnchors':     snapshot?['meshAnchors'],
    };

    final notifier = ref.read(appStateProvider.notifier)
      ..setScanSpatialData(spatialData)
      ..setScanCompleted();

    // If a photo was captured in this same AR session (not skipped), buffer
    // it too so it becomes the upload photo for generation — same session as
    // the floor/ceiling taps means its extrinsics line up with the floor
    // plan, which furniture-size estimation later depends on.
    final capturedPhoto = widget.data['capturedPhoto'] as ARCaptureState?;
    if (capturedPhoto != null) {
      notifier
        ..setUploadedImage(File(capturedPhoto.imagePath))
        ..setARCaptureState(capturedPhoto);
    }

    context.go('/home');
  }

  // ── Helpers ─────────────────────────────────────────────────────────────

  String _fmt(double m) {
    if (m >= 1.0) return '${m.toStringAsFixed(2)} m';
    return '${(m * 100).toStringAsFixed(0)} cm';
  }

  List<Offset> get _points {
    final raw = widget.data['floorPlanPoints'] as List? ?? [];
    return raw.map((p) {
      final m = Map<String, dynamic>.from(p as Map);
      return Offset((m['x'] as num).toDouble(), (m['y'] as num).toDouble());
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final pts = _points;
    final dims = _computeDimensions(pts);
    final snapshot = widget.data['snapshot'] as Map<String, dynamic>?;
    final captureMode = snapshot?['captureMode'] as String? ?? 'standard';
    final isLidar = captureMode == 'lidar';
    final hasDepth = snapshot?['depthMapPng'] != null;
    final meshAnchors = snapshot?['meshAnchors'] as List?;
    final cornerCount = widget.data['cornerCount'] as int? ?? pts.length;

    return PhotoPage(
      minPhoto: (MediaQuery.sizeOf(context).height * 0.42).clamp(240, 460),

      // ── Floor plan: the room itself, as measured ─────────────────────
      photo: ColoredBox(
        color: AppColors.ink,
        child: Stack(
          fit: StackFit.expand,
          children: [
            SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 56, 0, 48),
                child: pts.length >= 2
                    ? CustomPaint(painter: _FloorPlanPainter(pts))
                    : Center(
                        child: Text(
                          'Not enough points',
                          style: context.text.bodyMedium?.copyWith(color: Colors.white),
                        ),
                      ),
              ),
            ),
            SafeArea(
              bottom: false,
              child: Align(
                alignment: Alignment.topCenter,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 20, 0),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: 'Back',
                        icon: const Icon(Icons.arrow_back, color: Colors.white),
                        onPressed: () => context.go('/home'),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          'Scan Result',
                          style: context.text.titleMedium?.copyWith(color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 20,
              right: 20,
              bottom: 16,
              child: Text(
                'Floor Plan  ($cornerCount corners)',
                style: context.text.titleSmall?.copyWith(color: Colors.white),
              ),
            ),
          ],
        ),
      ),

      panel: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ── Room dimensions ──────────────────────────────────────
              const _SectionTitle('Room Dimensions'),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(child: _Dimension('Width', _fmt(dims.width))),
                  const SizedBox(width: 12),
                  Expanded(child: _Dimension('Depth', _fmt(dims.depth))),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: _Dimension('Height', dims.height > 0 ? _fmt(dims.height) : '—'),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: _Dimension('Area', '${dims.area.toStringAsFixed(1)} m²')),
                ],
              ),

              // ── Depth map preview (LiDAR only) ───────────────────────
              if (hasDepth) ...[
                const SizedBox(height: 28),
                const _SectionTitle('Depth Map (LiDAR)'),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.photo),
                  child: Image.memory(
                    Uint8List.fromList(base64Decode(snapshot!['depthMapPng'] as String)),
                    fit: BoxFit.contain,
                    width: double.infinity,
                  ),
                ),
              ],

              // ── Raw data summary ─────────────────────────────────────
              const SizedBox(height: 28),
              const _SectionTitle('Captured Data'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 16,
                runSpacing: 4,
                children: [
                  _Badge(
                    icon: isLidar ? Icons.radar : Icons.camera_alt,
                    label: isLidar ? 'LiDAR Scan' : 'AR Scan',
                  ),
                  if (hasDepth) const _Badge(icon: Icons.layers, label: 'Depth Map'),
                  if ((meshAnchors?.length ?? 0) > 0)
                    _Badge(
                      icon: Icons.grid_3x3,
                      label: '${meshAnchors!.length} mesh anchors',
                    ),
                ],
              ),
              const SizedBox(height: 8),
              _InfoRow('Capture mode', captureMode),
              _InfoRow('Corners marked', '$cornerCount'),
              _InfoRow('Depth map', hasDepth ? 'Yes (LiDAR)' : 'No'),
              _InfoRow('Mesh anchors', '${meshAnchors?.length ?? 0}'),
              if (snapshot?['depthMinMeters'] != null)
                _InfoRow(
                  'Depth range',
                  '${(snapshot!['depthMinMeters'] as num).toStringAsFixed(2)} m  –  '
                      '${(snapshot['depthMaxMeters'] as num).toStringAsFixed(2)} m',
                ),

              // ── Done button ──────────────────────────────────────────
              const SizedBox(height: 24),
              FilledButton.icon(
                icon: const Icon(Icons.check),
                label: const Text('Done'),
                onPressed: _confirmDone,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Small helpers ─────────────────────────────────────────────────────────────

class _RoomDimensions {
  final double width, depth, area, height;
  _RoomDimensions(this.width, this.depth, this.area, this.height);
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);
  @override
  Widget build(BuildContext context) => Text(text, style: context.text.headlineSmall);
}

class _Badge extends StatelessWidget {
  final IconData icon;
  final String label;
  const _Badge({required this.icon, required this.label});
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 18, color: AppColors.ink),
        const SizedBox(width: 6),
        Flexible(child: Text(label, style: context.text.labelMedium)),
      ]);
}

class _Dimension extends StatelessWidget {
  final String label, value;
  const _Dimension(this.label, this.value);
  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: context.text.bodySmall),
          // Scaled down rather than wrapped when the system text is large.
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value, maxLines: 1, style: context.text.headlineMedium),
          ),
        ],
      );
}

class _InfoRow extends StatelessWidget {
  final String label, value;
  const _InfoRow(this.label, this.value);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(children: [
          Expanded(
            child: Text(label, style: context.text.bodyMedium?.copyWith(color: AppColors.muted)),
          ),
          const SizedBox(width: 12),
          Text(value, style: context.text.titleSmall),
        ]),
      );
}

class _FloorPlanPainter extends CustomPainter {
  final List<Offset> points;
  _FloorPlanPainter(this.points);

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;

    double minX = points.first.dx, maxX = points.first.dx;
    double minY = points.first.dy, maxY = points.first.dy;
    for (final p in points) {
      if (p.dx < minX) minX = p.dx;
      if (p.dx > maxX) maxX = p.dx;
      if (p.dy < minY) minY = p.dy;
      if (p.dy > maxY) maxY = p.dy;
    }

    final rangeX = (maxX - minX).abs().clamp(0.001, double.infinity);
    final rangeY = (maxY - minY).abs().clamp(0.001, double.infinity);
    const pad = 24.0;

    // One scale for both axes, so the room keeps its real proportions.
    final scale = math.min(
      (size.width - pad * 2) / rangeX,
      (size.height - pad * 2) / rangeY,
    );
    final left = (size.width - rangeX * scale) / 2;
    final top = (size.height - rangeY * scale) / 2;

    Offset toCanvas(Offset p) =>
        Offset(left + (p.dx - minX) * scale, top + (p.dy - minY) * scale);

    final fill = Paint()
      ..color = Colors.white.withValues(alpha: 0.14)
      ..style = PaintingStyle.fill;
    final stroke = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final dot = Paint()..color = Colors.white;

    final path = Path()..moveTo(toCanvas(points.first).dx, toCanvas(points.first).dy);
    for (final p in points.skip(1)) {
      final c = toCanvas(p);
      path.lineTo(c.dx, c.dy);
    }
    path.close();

    canvas.drawPath(path, fill);
    canvas.drawPath(path, stroke);

    for (final p in points) {
      canvas.drawCircle(toCanvas(p), 5, dot);
    }
  }

  @override
  bool shouldRepaint(_FloorPlanPainter old) => old.points != points;
}
