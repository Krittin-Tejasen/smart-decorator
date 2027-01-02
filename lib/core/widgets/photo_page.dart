import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../constants/app_colors.dart';
import '../theme/app_theme.dart';

/// The layout every screen is built on: a room photo running to the top and
/// side edges, and the controls on white below it.
///
/// The photo takes whatever height [panel] leaves, so a page fits one screen
/// without scrolling where it can. When there is less room than [minPhoto]
/// (small phones, landscape, large text, a long panel) the page scrolls.
class PhotoPage extends StatelessWidget {
  final Widget photo;
  final Widget panel;
  final double minPhoto;
  final Widget? bottomNavigationBar;

  const PhotoPage({
    super.key,
    required this.photo,
    required this.panel,
    this.minPhoto = 300,
    this.bottomNavigationBar,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      bottomNavigationBar: bottomNavigationBar,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.white,
          systemNavigationBarIconBrightness: Brightness.dark,
        ),
        child: CustomScrollView(
          physics: const ClampingScrollPhysics(),
          slivers: [
            SliverFillRemaining(
              hasScrollBody: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // The fixed height is the minimum; Expanded stretches it.
                  Expanded(child: SizedBox(height: minPhoto, child: photo)),
                  panel,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Darkens the top and bottom of a photo so white text on it stays readable
/// whatever the photo is.
class PhotoShade extends StatelessWidget {
  final double top;
  final double bottom;

  const PhotoShade({super.key, this.top = 0.5, this.bottom = 0.65});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0, 0.42, 0.58, 1],
            colors: [
              Colors.black.withValues(alpha: top),
              Colors.transparent,
              Colors.transparent,
              Colors.black.withValues(alpha: bottom),
            ],
          ),
        ),
      ),
    );
  }
}

/// A dark pill on a photo: a label, a round icon button, or both.
class GlassPill extends StatelessWidget {
  final String? label;
  final IconData? icon;
  final String? tooltip;
  final VoidCallback? onTap;

  const GlassPill({super.key, this.label, this.icon, this.tooltip, this.onTap});

  @override
  Widget build(BuildContext context) {
    final pill = Material(
      color: AppColors.glass,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          child: Padding(
            padding: EdgeInsets.only(left: label == null ? 0 : 14, right: icon == null ? 14 : label == null ? 0 : 9),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (label != null)
                  Flexible(
                    child: Text(
                      label!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text.labelMedium?.copyWith(color: Colors.white),
                    ),
                  ),
                if (label != null && icon != null) const SizedBox(width: 5),
                if (icon != null) Icon(icon, size: label == null ? 21 : 19, color: Colors.white),
              ],
            ),
          ),
        ),
      ),
    );
    final button = onTap == null ? pill : Semantics(button: true, child: pill);
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}
