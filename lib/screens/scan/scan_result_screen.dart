import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/models/ar_capture_state.dart';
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

    return Scaffold(
      backgroundColor: const Color(0xFF111318),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1A1D24),
        foregroundColor: Colors.white,
        title: const Text('Scan Result', style: TextStyle(color: Colors.white)),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.go('/home'),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [

            // ── Capture mode badge ─────────────────────────────────────
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _Badge(
                  icon: isLidar ? Icons.radar : Icons.camera_alt,
                  label: isLidar ? 'LiDAR Scan' : 'AR Scan',
                  color: isLidar ? Colors.cyanAccent : Colors.orangeAccent,
                ),
                if (hasDepth)
                  _Badge(
                    icon: Icons.layers,
                    label: 'Depth Map',
                    color: Colors.purpleAccent,
                  ),
                if ((meshAnchors?.length ?? 0) > 0)
                  _Badge(
                    icon: Icons.grid_3x3,
                    label: '${meshAnchors!.length} mesh anchors',
                    color: Colors.greenAccent,
                  ),
              ],
            ),

            const SizedBox(height: 20),

            // ── Room dimensions ────────────────────────────────────────
            _SectionTitle('Room Dimensions'),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: _DimCard('Width', _fmt(dims.width), Icons.swap_horiz)),
                const SizedBox(width: 8),
                Expanded(child: _DimCard('Depth', _fmt(dims.depth), Icons.swap_vert)),
                const SizedBox(width: 8),
                Expanded(child: _DimCard('Height',
                    dims.height > 0 ? _fmt(dims.height) : '—',
                    Icons.height_rounded)),
                const SizedBox(width: 8),
                Expanded(child: _DimCard('Area', '${dims.area.toStringAsFixed(1)} m²', Icons.square_foot)),
              ],
            ),

            const SizedBox(height: 20),

            // ── Floor plan preview ─────────────────────────────────────
            _SectionTitle('Floor Plan  ($cornerCount corners)'),
            const SizedBox(height: 12),
            Container(
              height: 200,
              decoration: BoxDecoration(
                color: const Color(0xFF1A1D24),
                borderRadius: BorderRadius.circular(16),
              ),
              child: pts.length >= 2
                  ? ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: CustomPaint(
                        painter: _FloorPlanPainter(pts),
                        child: const SizedBox.expand(),
                      ),
                    )
                  : const Center(
                      child: Text('Not enough points',
                          style: TextStyle(color: Colors.white38))),
            ),

            // ── Depth map preview (LiDAR only) ─────────────────────────
            if (hasDepth) ...[
              const SizedBox(height: 20),
              _SectionTitle('Depth Map (LiDAR)'),
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.memory(
                  Uint8List.fromList(
                      base64Decode(snapshot!['depthMapPng'] as String)),
                  fit: BoxFit.contain,
                  width: double.infinity,
                ),
              ),
            ],

            // ── Raw data summary ───────────────────────────────────────
            const SizedBox(height: 20),
            _SectionTitle('Captured Data'),
            const SizedBox(height: 12),
            _InfoRow('Capture mode', captureMode),
            _InfoRow('Corners marked', '$cornerCount'),
            _InfoRow('Depth map', hasDepth ? 'Yes (LiDAR)' : 'No'),
            _InfoRow('Mesh anchors', '${meshAnchors?.length ?? 0}'),
            if (snapshot?['depthMinMeters'] != null)
              _InfoRow('Depth range',
                '${(snapshot!['depthMinMeters'] as num).toStringAsFixed(2)} m  –  '
                '${(snapshot['depthMaxMeters'] as num).toStringAsFixed(2)} m'),

            // ── Done button ────────────────────────────────────────────
            const SizedBox(height: 28),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.cyanAccent,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.check_rounded),
                label: const Text(
                  'Done',
                  style: TextStyle(
                      fontSize: 16, fontWeight: FontWeight.bold),
                ),
                onPressed: _confirmDone,
              ),
            ),
            const SizedBox(height: 32),
          ],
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
  Widget build(BuildContext context) => Text(text,
      style: const TextStyle(
          color: Colors.white70, fontSize: 13, fontWeight: FontWeight.w600,
          letterSpacing: 0.8));
}

class _Badge extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  const _Badge({required this.icon, required this.label, required this.color});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.5)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: color, size: 14),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600)),
        ]),
      );
}

class _DimCard extends StatelessWidget {
  final String label, value;
  final IconData icon;
  const _DimCard(this.label, this.value, this.icon);
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFF1A1D24),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(children: [
          Icon(icon, color: Colors.white38, size: 18),
          const SizedBox(height: 6),
          Text(value,
              style: const TextStyle(
                  color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(color: Colors.white38, fontSize: 11)),
        ]),
      );
}

class _InfoRow extends StatelessWidget {
  final String label, value;
  const _InfoRow(this.label, this.value);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(children: [
          Text(label, style: const TextStyle(color: Colors.white54, fontSize: 13)),
          const Spacer(),
          Text(value,
              style: const TextStyle(
                  color: Colors.white, fontSize: 13, fontWeight: FontWeight.w500)),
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

    Offset toCanvas(Offset p) => Offset(
          pad + (p.dx - minX) / rangeX * (size.width - pad * 2),
          pad + (p.dy - minY) / rangeY * (size.height - pad * 2),
        );

    final fill = Paint()
      ..color = Colors.cyanAccent.withValues(alpha: 0.08)
      ..style = PaintingStyle.fill;
    final stroke = Paint()
      ..color = Colors.cyanAccent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final dot = Paint()..color = Colors.yellowAccent;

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
