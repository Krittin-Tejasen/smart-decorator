import 'package:flutter/material.dart';

/// Four L-shaped viewfinder brackets, used to represent an AR/LiDAR scan target.
class ScanBracketIcon extends StatelessWidget {
  final double size;
  final Color color;
  final double strokeWidth;

  const ScanBracketIcon({
    super.key,
    this.size = 20,
    required this.color,
    this.strokeWidth = 1.8,
  });

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(size, size),
      painter: _ScanBracketPainter(color, strokeWidth),
    );
  }
}

class _ScanBracketPainter extends CustomPainter {
  final Color color;
  final double strokeWidth;
  _ScanBracketPainter(this.color, this.strokeWidth);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.square
      ..isAntiAlias = true;

    final w = size.width;
    final h = size.height;
    final arm = w * 0.28;

    void bracket(Offset corner, double dx, double dy) {
      canvas.drawLine(corner, corner.translate(dx, 0), paint);
      canvas.drawLine(corner, corner.translate(0, dy), paint);
    }

    bracket(Offset.zero, arm, arm);
    bracket(Offset(w, 0), -arm, arm);
    bracket(Offset(w, h), -arm, -arm);
    bracket(Offset(0, h), arm, -arm);
  }

  @override
  bool shouldRepaint(covariant _ScanBracketPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.strokeWidth != strokeWidth;
}
