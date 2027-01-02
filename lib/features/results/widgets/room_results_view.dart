import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/photo_page.dart';
import '../../../core/widgets/room_reveal.dart';
import '../../../shared/models/furniture_item.dart';
import '../../../shared/widgets/app_footer_nav.dart';
import 'furniture_segment_card.dart';

/// The "Decorated Room" page: the generated room (with a draggable
/// Before/After line when the original photo is known), how much furniture was
/// detected, and a card for each piece. Used for a room just generated and for
/// a saved room opened from History, so both look and behave the same.
class RoomResultsView extends StatelessWidget {
  /// The generated room. Null shows a placeholder (or a spinner while
  /// [afterLoading]).
  final ImageProvider? afterImage;
  final bool afterLoading;

  /// The photo it was made from; null hides the Before/After line.
  final ImageProvider? beforeImage;

  /// The detected furniture: data, still being worked out, or failed.
  final AsyncValue<List<FurnitureItem>> furniture;
  final VoidCallback? onRetryFurniture;

  /// Extra content under the furniture, e.g. the Save Room Data button.
  final Widget? footer;

  final FooterTab footerTab;

  const RoomResultsView({
    super.key,
    required this.afterImage,
    this.afterLoading = false,
    this.beforeImage,
    required this.furniture,
    this.onRetryFurniture,
    this.footer,
    this.footerTab = FooterTab.none,
  });

  @override
  Widget build(BuildContext context) {
    return PhotoPage(
      minPhoto: (MediaQuery.sizeOf(context).height * 0.5).clamp(260, 620),
      bottomNavigationBar: AppFooterNav(current: footerTab),
      photo: _GeneratedRoomImage(
        after: afterImage,
        afterLoading: afterLoading,
        before: beforeImage,
      ),
      panel: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 20),
          ..._furnitureSection(context),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
              child: footer!,
            ),
          const SizedBox(height: 14),
        ],
      ),
    );
  }

  Widget _heading(BuildContext context, String label) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Text(label, style: context.text.headlineSmall),
      );

  List<Widget> _furnitureSection(BuildContext context) {
    return furniture.when(
      data: (items) => [
        _heading(context, '${items.length} Furniture Detected'),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Text(
              'No furniture detected yet',
              style: context.text.bodyMedium?.copyWith(color: AppColors.muted),
            ),
          )
        else
          _Strip(children: [for (final item in items) FurnitureSegmentCard(item: item)]),
      ],

      // A saved room's furniture is worked out when it is opened, which takes
      // a few seconds: show where the cards will appear rather than a blank.
      loading: () => [
        _heading(context, 'Detecting furniture…'),
        _Strip(
          key: const ValueKey('furniture-loading'),
          children: [
            for (var i = 0; i < 4; i++)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    height: FurnitureSegmentCard.imageHeight,
                    decoration: BoxDecoration(
                      color: AppColors.wash,
                      borderRadius: BorderRadius.circular(AppRadius.photo),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(height: 12, width: 72, color: AppColors.wash),
                ],
              ),
          ],
        ),
      ],

      error: (error, stackTrace) => [
        Padding(
          key: const ValueKey('furniture-error'),
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Row(
            children: [
              Expanded(
                child: Text('Could not detect furniture', style: context.text.titleLarge),
              ),
              if (onRetryFurniture != null)
                TextButton(
                  onPressed: onRetryFurniture,
                  child: const Text('Try again'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Cards in one side-scrolling row, cut off at the edge to show there is more.
class _Strip extends StatelessWidget {
  final List<Widget> children;

  const _Strip({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (i, child) in children.indexed) ...[
            if (i > 0) const SizedBox(width: 10),
            SizedBox(width: FurnitureSegmentCard.width, child: child),
          ],
        ],
      ),
    );
  }
}

class _GeneratedRoomImage extends StatefulWidget {
  final ImageProvider? after;
  final bool afterLoading;
  final ImageProvider? before;

  const _GeneratedRoomImage({
    required this.after,
    required this.afterLoading,
    required this.before,
  });

  @override
  State<_GeneratedRoomImage> createState() => _GeneratedRoomImageState();
}

class _GeneratedRoomImageState extends State<_GeneratedRoomImage>
    with SingleTickerProviderStateMixin {
  // Where the line is: the photo shows left of it, the new room right of it.
  late final AnimationController _line;

  @override
  void initState() {
    super.initState();
    // Not created lazily: without a "before" photo it would first be touched
    // in dispose, which is too late to make a ticker.
    _line = AnimationController(vsync: this, value: 0.38);
  }

  @override
  void dispose() {
    _line.dispose();
    super.dispose();
  }

  void _slideTo(double position) => _line.animateTo(
        position,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeInOutCubic,
      );

  Widget _placeholder({bool loading = false}) {
    return ColoredBox(
      color: AppColors.muted,
      child: Center(
        child: loading
            ? const CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white)
            : const Icon(Icons.chair_outlined, size: 64, color: Colors.white54),
      ),
    );
  }

  Widget _photo(ImageProvider provider, {Key? key}) {
    return Image(
      key: key,
      image: provider,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      // Network images (a saved room) take a moment: keep the tile, not a jump.
      loadingBuilder: (context, child, progress) =>
          progress == null ? child : _placeholder(loading: true),
      errorBuilder: (context, error, stackTrace) => _placeholder(),
    );
  }

  void _openFullScreen(ImageProvider image) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => _FullPhoto(image: image)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final after = widget.after == null
        ? _placeholder(loading: widget.afterLoading)
        : _photo(widget.after!, key: const ValueKey('room-after'));
    final before = widget.before == null
        ? null
        : _photo(widget.before!, key: const ValueKey('room-before'));

    final image = widget.after;
    final openFull = image == null ? null : () => _openFullScreen(image);

    return Stack(
      fit: StackFit.expand,
      children: [
        // The page crops the room to fill the screen; tapping it, or the
        // button on it, shows all of it.
        if (before == null)
          GestureDetector(onTap: openFull, child: after)
        else
          AnimatedBuilder(
            animation: _line,
            builder: (context, _) => RoomReveal(
              left: before,
              right: after,
              position: _line.value,
              onTap: openFull,
              onDrag: (position) => _line.value = position,
            ),
          ),

        SafeArea(
          bottom: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 12, 0),
              child: Row(
                children: [
                  if (context.canPopPage) ...[
                    GlassPill(
                      icon: Icons.arrow_back,
                      tooltip: 'Back',
                      onTap: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 8),
                  ],
                  const Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      heightFactor: 1, // as tall as the pill, not the photo
                      child: GlassPill(label: 'Decorated Room'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  // No heart here: saving is the "Save Room Data" button below.
                  // (The heart used to flip is_saved; hiding it is deliberate.)
                  GlassPill(icon: Icons.ios_share_rounded, onTap: () {}),
                ],
              ),
            ),
          ),
        ),

        Positioned(
          left: 16,
          right: 16,
          bottom: 12,
          child: Row(
            mainAxisAlignment:
                before == null ? MainAxisAlignment.center : MainAxisAlignment.spaceBetween,
            children: [
              if (before != null) GlassPill(label: 'Before', onTap: () => _slideTo(1)),
              if (openFull != null)
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: GlassPill(
                      label: 'View full image',
                      icon: Icons.zoom_out_map,
                      onTap: openFull,
                    ),
                  ),
                ),
              if (before != null) GlassPill(label: 'After', onTap: () => _slideTo(0)),
            ],
          ),
        ),
      ],
    );
  }
}

extension on BuildContext {
  bool get canPopPage => ModalRoute.of(this)?.canPop ?? false;
}

/// The whole generated room, uncropped; pinch to zoom.
class _FullPhoto extends StatelessWidget {
  final ImageProvider image;

  const _FullPhoto({required this.image});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          InteractiveViewer(maxScale: 5, child: Image(image: image, fit: BoxFit.contain)),
          SafeArea(
            child: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: GlassPill(
                  icon: Icons.close,
                  tooltip: 'Close',
                  onTap: () => Navigator.of(context).pop(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
