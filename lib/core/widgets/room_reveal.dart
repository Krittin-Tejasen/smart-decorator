import 'package:flutter/material.dart';

/// Two versions of the same room, [left] and [right] of a white line at
/// [position] (0 to 1). The app's signature: it opens the splash screen, shows
/// progress while a room is generated, and compares before with after.
class RoomReveal extends StatelessWidget {
  final Widget left;
  final Widget right;
  final double position;

  /// Given, the line can be dragged and shows a handle.
  final ValueChanged<double>? onDrag;
  final VoidCallback? onTap;

  const RoomReveal({
    super.key,
    required this.left,
    required this.right,
    required this.position,
    this.onDrag,
    this.onTap,
  });

  static const _handle = 48.0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final x = width * position.clamp(0.0, 1.0);

        final rooms = Stack(
          fit: StackFit.expand,
          children: [
            right,
            ClipRect(clipper: _LeftOf(x), child: left),
            if (x > 0 && x < width)
              Positioned(
                left: x - 1,
                top: 0,
                bottom: 0,
                width: 2,
                child: const ColoredBox(color: Colors.white),
              ),
            if (onDrag != null)
              Positioned(
                // Never pushed off the edge, so it can always be grabbed again.
                left: (x - _handle / 2).clamp(4.0, width - _handle - 4),
                top: constraints.maxHeight * 0.58 - _handle / 2,
                width: _handle,
                height: _handle,
                child: const DecoratedBox(
                  decoration: BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                  child: Icon(Icons.code, size: 24, color: Colors.black),
                ),
              ),
          ],
        );

        if (onDrag == null) return rooms;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          onHorizontalDragUpdate: (details) =>
              onDrag!((details.localPosition.dx / width).clamp(0.0, 1.0)),
          child: rooms,
        );
      },
    );
  }
}

class _LeftOf extends CustomClipper<Rect> {
  final double x;
  const _LeftOf(this.x);

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, x, size.height);

  @override
  bool shouldReclip(_LeftOf oldClipper) => oldClipper.x != x;
}
