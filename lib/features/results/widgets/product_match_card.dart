import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/product_match.dart';

/// Opens a product's shop page outside the app. Replaceable in tests.
typedef OpenProductLink = Future<bool> Function(Uri url);

Future<bool> _openInBrowser(Uri url) => launchUrl(url, mode: LaunchMode.externalApplication);

/// One proposed product for a detected piece of furniture, half a page wide:
/// photo (or a category icon when there is none), name, price, size, colour/material, how
/// closely it matches, and a link to buy it.
class ProductMatchCard extends StatelessWidget {
  final ProductMatch product;
  final OpenProductLink openLink;

  const ProductMatchCard({super.key, required this.product, this.openLink = _openInBrowser});

  Uri? get _shopUrl {
    final uri = Uri.tryParse(product.url ?? '');
    return uri != null && uri.hasScheme && uri.host.isNotEmpty ? uri : null;
  }

  Future<void> _open(BuildContext context, Uri url) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final opened = await openLink(url).catchError((Object _) => false);
    if (!opened) {
      messenger?.showSnackBar(const SnackBar(content: Text('Could not open the store page')));
    }
  }

  IconData get _icon {
    switch (product.category) {
      case 'Sofa':
        return Icons.weekend_rounded;
      case 'Bed':
        return Icons.bed_rounded;
      case 'Chair':
        return Icons.chair_alt_rounded;
      case 'Table':
      case 'Bedside table':
        return Icons.table_restaurant_rounded;
      case 'Storage':
        return Icons.shelves;
      case 'Lighting':
        return Icons.emoji_objects_outlined;
      case 'Rug':
        return Icons.crop_square_rounded;
      case 'Curtain':
        return Icons.curtains_outlined;
      case 'Plant':
        return Icons.local_florist_rounded;
      case 'Wall decor':
        return Icons.image_outlined;
      default:
        return Icons.category_rounded;
    }
  }

  Widget _photo() {
    final url = product.imageUrl;
    final placeholder = Center(
      child: Icon(_icon, size: 32, color: AppColors.muted),
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.photo),
      child: ColoredBox(
        color: AppColors.wash,
        child: AspectRatio(
          aspectRatio: 1.12,
          child: url == null || url.isEmpty
              ? placeholder
              : Image.network(
                  url,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) => placeholder,
                ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shopUrl = _shopUrl;
    final dimensions = product.dimensionsLabel;
    final details = [
      if (product.colorName != null) product.colorName!,
      if (product.material != null) product.material!,
    ].join(' · ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _photo(),

        const SizedBox(height: 10),

        Text(
          product.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.text.labelMedium,
        ),

        Text(formatBaht(product.price), style: context.text.headlineSmall),

        const SizedBox(height: 4),

        if (dimensions != null) Text(dimensions, style: context.text.bodySmall),

        if (details.isNotEmpty)
          Text(
            details,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.text.bodySmall,
          ),

        // No stock note: the catalogue's in_stock flag is often wrong (shows
        // "out of stock" for products still on sale), so the shop page is the
        // place to check.
        Wrap(
          spacing: 8,
          children: [
            Text(product.scoreLabel, style: context.text.bodySmall),
            Text(product.confidenceLabel, style: context.text.bodySmall),
            if (product.isSample) Text('Sample', style: context.text.bodySmall),
          ],
        ),

        if (shopUrl != null)
          TextButton.icon(
            key: const ValueKey('product-store-link'),
            onPressed: () => _open(context, shopUrl),
            iconAlignment: IconAlignment.end,
            icon: const Icon(Icons.open_in_new, size: 16),
            label: Text('View at ${_storeName(shopUrl)}'),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(0, 44),
            ),
          ),
      ],
    );
  }
}

/// "IKEA" for ikea.com links, otherwise the site's host.
String _storeName(Uri url) {
  final host = url.host.replaceFirst(RegExp(r'^www\.'), '');
  return host.startsWith('ikea.') ? 'IKEA' : host;
}
