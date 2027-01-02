import 'package:flutter/material.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/theme/app_theme.dart';

import '../../../../shared/models/product.dart';

class ProductCard extends StatelessWidget {

  final Product product;

  const ProductCard({
    super.key,
    required this.product,
  });

  IconData get _icon {
    final key = product.imageUrl.toLowerCase();
    if (key.contains('sofa') || key.contains('chair')) return Icons.weekend_rounded;
    if (key.contains('lamp') || key.contains('light')) return Icons.emoji_objects_outlined;
    if (key.contains('table') || key.contains('desk')) return Icons.table_restaurant_rounded;
    if (key.contains('bed')) return Icons.bed_rounded;
    if (key.contains('rug') || key.contains('carpet')) return Icons.crop_square_rounded;
    return Icons.category_rounded;
  }

  @override
  Widget build(BuildContext context) {

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          height: 72,
          width: double.infinity,
          decoration: BoxDecoration(
            color: AppColors.wash,
            borderRadius: BorderRadius.circular(AppRadius.photo),
          ),
          child: Icon(_icon, size: 28, color: AppColors.muted),
        ),

        const SizedBox(height: 8),

        Text(
          product.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.text.titleSmall,
        ),

        Text(
          '฿${product.price.toStringAsFixed(0)}',
          style: context.text.labelMedium,
        ),
      ],
    );
  }
}
