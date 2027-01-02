import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/services/product_match_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/furniture_item.dart';
import 'furniture_image.dart';

/// One detected piece of furniture. Tapping it opens the page of products that
/// match it ([onTap] overrides that, e.g. in tests).
class FurnitureSegmentCard extends StatelessWidget {

  static const width = 112.0;
  static const imageHeight = 84.0;

  final FurnitureItem item;
  final VoidCallback? onTap;

  const FurnitureSegmentCard({
    super.key,
    required this.item,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.photo),
          onTap: onTap ??
              () => context.push('/furniture-matches', extra: item),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(height: imageHeight, child: FurnitureImage(item: item, fit: BoxFit.cover)),

              const SizedBox(height: 8),

              Text(
                titleCase(item.label),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.text.labelMedium,
              ),

              const SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
  }
}
