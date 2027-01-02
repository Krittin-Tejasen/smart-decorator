import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';
import '../../../shared/models/furniture_item.dart';
import '../../../shared/utils/data_url.dart';

/// A detected furniture item on the app's neutral tile.
///
/// By default the item's rectangular crop (its bounding box, background kept)
/// is shown whole on the tile: scaled down to fit, never cropped, so a wide
/// sofa or a tall lamp is seen full-length with neutral space around it
/// (filling the tile instead cut the sides off wide items). The cut-out (transparent background, from the SAM 2 mask) is
/// available with [preferCutout], but the app doesn't use it: on large or
/// partly hidden pieces (a sofa behind a coffee table, a rug) the mask comes
/// out with holes or in pieces and looks worse than the plain photo crop.
/// Fills whatever space it is given.
class FurnitureImage extends StatefulWidget {
  final FurnitureItem item;
  final double borderRadius;
  final bool preferCutout;

  /// How the crop sits in its space: whole by default, or filling it
  /// ([BoxFit.cover]) where the picture is only a pointer to the item.
  final BoxFit fit;

  const FurnitureImage({
    super.key,
    required this.item,
    this.borderRadius = AppRadius.photo,
    this.preferCutout = false,
    this.fit = BoxFit.contain,
  });

  @override
  State<FurnitureImage> createState() => _FurnitureImageState();
}

class _FurnitureImageState extends State<FurnitureImage> {
  Uint8List? _cutout;
  Uint8List? _crop;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void didUpdateWidget(FurnitureImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.item, widget.item) ||
        oldWidget.preferCutout != widget.preferCutout) {
      _decode();
    }
  }

  // Decoded once per item, not on every rebuild.
  void _decode() {
    _cutout = widget.preferCutout ? decodeDataUrl(widget.item.cutoutImage) : null;
    _crop = decodeDataUrl(widget.item.cropImage);
  }

  Widget _fallbackIcon() => const Center(
        child: Icon(Icons.chair_outlined, size: 28, color: AppColors.muted),
      );

  @override
  Widget build(BuildContext context) {
    final Widget content;
    if (_cutout != null) {
      content = Padding(
        padding: const EdgeInsets.all(8),
        child: Image.memory(
          _cutout!,
          key: const ValueKey('furniture-cutout'),
          fit: BoxFit.contain,
          gaplessPlayback: true,
          errorBuilder: (context, error, stackTrace) => _fallbackIcon(),
        ),
      );
    } else if (_crop != null) {
      content = Image.memory(
        _crop!,
        key: const ValueKey('furniture-crop'),
        fit: widget.fit,
        gaplessPlayback: true,
        errorBuilder: (context, error, stackTrace) => _fallbackIcon(),
      );
    } else {
      content = _fallbackIcon();
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: ColoredBox(
        color: AppColors.wash,
        child: SizedBox.expand(child: content),
      ),
    );
  }
}
