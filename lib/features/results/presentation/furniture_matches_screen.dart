import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/services/product_match_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/photo_page.dart';
import '../../../shared/models/furniture_item.dart';
import '../../../shared/widgets/app_footer_nav.dart';
import '../providers/furniture_matches_provider.dart';
import '../widgets/furniture_image.dart';
import '../widgets/product_match_card.dart';

/// Products that match one detected piece of furniture (opened by tapping its
/// card on the results screen).
class FurnitureMatchesScreen extends ConsumerWidget {
  final FurnitureItem item;

  const FurnitureMatchesScreen({super.key, required this.item});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final matches = ref.watch(furnitureMatchesProvider(item));
    final filter = ref.watch(matchFilterProvider);
    // A switch only counts for an item it is available for.
    final filtering =
        (filter.colour && item.features.canFilterByColour) ||
        (filter.material && item.features.canFilterByMaterial);
    final isSample = matches.valueOrNull?.any((m) => m.isSample) ?? false;

    return PhotoPage(
      minPhoto: (MediaQuery.sizeOf(context).height * 0.32).clamp(200, 340),
      bottomNavigationBar: const AppFooterNav(current: FooterTab.none),
      photo: Stack(
        fit: StackFit.expand,
        children: [
          // Fills the header, except a tall piece (a lamp), which would lose
          // most of itself and is shown whole instead.
          FurnitureImage(
            item: item,
            borderRadius: 0,
            fit: item.features.aspectRatio < 0.8 ? BoxFit.contain : BoxFit.cover,
          ),
          SafeArea(
            bottom: false,
            child: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: GlassPill(
                  icon: Icons.arrow_back,
                  tooltip: 'Back',
                  onTap: () => Navigator.of(context).maybePop(),
                ),
              ),
            ),
          ),
        ],
      ),
      panel: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _DetectedHeader(item: item),

            if (!isSample) ...[const SizedBox(height: 16), _Filters(item: item)],

            const SizedBox(height: 24),

            Row(
              children: [
                Expanded(child: Text('Matching products', style: context.text.headlineSmall)),
                if (isSample) Text('Sample data', style: context.text.labelMedium),
              ],
            ),

            if (isSample) ...[const SizedBox(height: 4), const _SampleNote()],

            const SizedBox(height: 14),

            matches.when(
              loading: () => const _MatchesLoading(),
              error: (error, stackTrace) =>
                  _MatchesError(onRetry: () => ref.invalidate(furnitureMatchesProvider(item))),
              data: (products) => products.isEmpty
                  ? _NoMatches(filtering: filtering)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (products.every((p) => p.fitsSize == false))
                          Padding(
                            padding: const EdgeInsets.only(bottom: 14),
                            child: Text(
                              'No product is within 15% of this size. Showing the closest ones.',
                              key: const ValueKey('no-size-fit'),
                              style: context.text.labelMedium?.copyWith(color: AppColors.warning),
                            ),
                          ),
                        _Pairs(children: [for (final p in products) ProductMatchCard(product: p)]),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Two columns whose rows are as tall as their content needs (so large system
/// text never overflows a fixed cell, as it would in a grid).
class _Pairs extends StatelessWidget {
  final List<Widget> children;

  const _Pairs({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var i = 0; i < children.length; i += 2) ...[
          if (i > 0) const SizedBox(height: 22),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: children[i]),
              const SizedBox(width: 12),
              Expanded(child: i + 1 < children.length ? children[i + 1] : const SizedBox()),
            ],
          ),
        ],
      ],
    );
  }
}

/// Size / Colour / Material: filter the matches by what was measured on the
/// item. One is unavailable when the item lacks it (or the model said the
/// cut-out is not a real item, or the material has no catalog tag).
class _Filters extends ConsumerWidget {
  final FurnitureItem item;

  const _Filters({required this.item});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filter = ref.watch(matchFilterProvider);
    final features = item.features;
    final notifier = ref.read(matchFilterProvider.notifier);
    final canFilterBySize = item.dimensionsM?.canFilterProducts ?? false;

    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        FilterPill(
          key: const ValueKey('use-size'),
          title: 'Size',
          hint: canFilterBySize
              ? 'Only show products within 15% of the estimated size'
              : 'Not available for this item',
          value: filter.size && canFilterBySize,
          onChanged: canFilterBySize ? (on) => notifier.update((s) => s.copyWith(size: on)) : null,
        ),
        FilterPill(
          key: const ValueKey('use-colour'),
          title: 'Colour',
          hint: features.canFilterByColour
              ? "Only show products in this item's colour"
              : 'Not available for this item',
          value: filter.colour && features.canFilterByColour,
          onChanged: features.canFilterByColour
              ? (on) => notifier.update((s) => s.copyWith(colour: on))
              : null,
        ),
        FilterPill(
          key: const ValueKey('use-material'),
          title: 'Material',
          hint: features.canFilterByMaterial
              ? "Only show products in this item's material"
              : 'Not available for this item',
          value: filter.material && features.canFilterByMaterial,
          onChanged: features.canFilterByMaterial
              ? (on) => notifier.update((s) => s.copyWith(material: on))
              : null,
        ),
      ],
    );
  }
}

/// An on/off filter. [hint] says what it does, or why it can't be used: on a
/// long press, or on a plain tap when it is unavailable.
class FilterPill extends StatelessWidget {
  final String title;
  final String hint;
  final bool value;
  final ValueChanged<bool>? onChanged;

  const FilterPill({
    super.key,
    required this.title,
    required this.hint,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    final color = value ? Colors.white : (enabled ? AppColors.ink : AppColors.faint);

    return Tooltip(
      message: hint,
      triggerMode: enabled ? TooltipTriggerMode.longPress : TooltipTriggerMode.tap,
      child: Semantics(
        button: true,
        toggled: value,
        enabled: enabled,
        child: Material(
          color: value ? AppColors.ink : AppColors.wash,
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? () => onChanged!(!value) : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [Text(title, style: context.text.labelMedium?.copyWith(color: color))],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One short line about an item's material and colour, e.g. "Wood, Fabric ·
/// terracotta". Null when there is nothing to say.
String? describeTraits(FurnitureFeatures features) {
  final materials = features.materials.map((m) => titleCase(m.name)).join(', ');
  final parts = [
    if (materials.isNotEmpty) materials,
    if (features.colorName != null) features.colorName!,
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// "W 120 × D 80 × H 75 cm" — the real-world size measured from the
/// scan, when the request included enough spatial data (see
/// spatial_measurement.py). Null items (no scan data, or not enough depth
/// under the footprint) are simply not shown — nothing to say is better than
/// a guess.
String describeDimensions(FurnitureDimensions d) {
  String cm(double meters) => (meters * 100).toStringAsFixed(0);
  return 'W ${cm(d.widthM)} × D ${cm(d.depthM)} × H ${cm(d.heightM)} cm';
}

/// Nothing in the catalog was similar enough. Said plainly rather than
/// showing weak guesses.
class _NoMatches extends StatelessWidget {
  /// A colour or material filter is on, so it may be what removed everything.
  final bool filtering;

  const _NoMatches({this.filtering = false});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('No matching products found', style: context.text.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Nothing in the catalog looks close enough to this item.',
            style: context.text.bodySmall,
          ),
          if (filtering) ...[
            const SizedBox(height: 8),
            Text(
              'Try switching off the colour or material filter.',
              key: const ValueKey('filter-hint'),
              style: context.text.labelMedium?.copyWith(color: AppColors.warning),
            ),
          ],
        ],
      ),
    );
  }
}

/// The detected item itself: its cut-out and the colours found in it.
class _DetectedHeader extends StatelessWidget {
  final FurnitureItem item;

  const _DetectedHeader({required this.item});

  Color? _parse(String hex) {
    final digits = hex.replaceFirst('#', '');
    if (digits.length != 6) return null;
    final value = int.tryParse(digits, radix: 16);
    return value == null ? null : Color(0xFF000000 | value);
  }

  /// "Wood, Fabric · terracotta", from what the backend extracted (null when
  /// it extracted neither a material nor a colour name).
  String? get _traits => describeTraits(item.features);

  @override
  Widget build(BuildContext context) {
    final swatches = item.features.dominantColors.map(_parse).whereType<Color>().toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                titleCase(item.label),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.text.headlineMedium,
              ),
            ),
            if (swatches.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 12, top: 5),
                child: _Swatches(colors: swatches),
              ),
          ],
        ),

        const SizedBox(height: 6),

        if (_traits != null)
          Text(
            _traits!,
            key: const ValueKey('detected-traits'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.text.bodyMedium?.copyWith(color: AppColors.muted),
          ),

        if (item.dimensionsM != null)
          Text(
            describeDimensions(item.dimensionsM!),
            key: const ValueKey('detected-dimensions'),
            maxLines: 2,
            style: context.text.bodyMedium?.copyWith(color: AppColors.muted),
          ),
      ],
    );
  }
}

/// The colors found in the item, as overlapping dots; outlined so a white one
/// still shows.
class _Swatches extends StatelessWidget {
  final List<Color> colors;

  const _Swatches({required this.colors});

  @override
  Widget build(BuildContext context) {
    const size = 26.0, step = 19.0;
    return SizedBox(
      width: size + step * (colors.length - 1),
      height: size,
      child: Stack(
        children: [
          for (final (i, color) in colors.indexed)
            Positioned(
              left: step * i,
              width: size,
              height: size,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                  // Only a near-white color needs an edge to be seen on the page.
                  boxShadow: color.computeLuminance() > 0.85
                      ? const [BoxShadow(color: Colors.black26, spreadRadius: 0.5)]
                      : null,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Shown only for placeholder results, so nobody reading a demo mistakes the
/// products, prices or scores for real ones.
class _SampleNote extends StatelessWidget {
  const _SampleNote();

  @override
  Widget build(BuildContext context) {
    return Text(
      'These are sample results that preview the layout, '
      'not real catalog products.',
      style: context.text.bodySmall,
    );
  }
}

class _MatchesLoading extends StatelessWidget {
  const _MatchesLoading();

  @override
  Widget build(BuildContext context) {
    return _Pairs(
      key: const ValueKey('matches-loading'),
      children: [
        for (var i = 0; i < 4; i++)
          AspectRatio(
            aspectRatio: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.wash,
                borderRadius: BorderRadius.circular(AppRadius.photo),
              ),
            ),
          ),
      ],
    );
  }
}

class _MatchesError extends StatelessWidget {
  final VoidCallback onRetry;

  const _MatchesError({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        children: [
          const Icon(Icons.error_outline, size: 28, color: AppColors.muted),
          const SizedBox(height: 10),
          Text('Could not load matching products', style: context.text.bodyMedium),
          TextButton(onPressed: onRetry, child: const Text('Try again')),
        ],
      ),
    );
  }
}
