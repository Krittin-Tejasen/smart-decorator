import 'package:flutter/material.dart';

import '../../core/constants/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/photo_page.dart';
import '../models/ai_model.dart';

/// A compact "X ▾" pill, made to sit on a photo - tapping it opens a bottom sheet to pick which AI
/// image-generation provider /generate-room should use for this request.
class AiModelPicker extends StatelessWidget {
  final AiModel selected;
  final ValueChanged<AiModel> onSelected;

  const AiModelPicker({
    super.key,
    required this.selected,
    required this.onSelected,
  });

  Future<void> _openPicker(BuildContext context) async {
    final picked = await showModalBottomSheet<AiModel>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('AI Model', style: ctx.text.titleLarge),
              ),
              for (final model in AiModel.all)
                _ModelRow(
                  model: model,
                  selected: model.providerValue == selected.providerValue,
                  onTap: () => Navigator.of(ctx).pop(model),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );

    if (picked != null) {
      onSelected(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GlassPill(
      label: selected.title,
      icon: Icons.keyboard_arrow_down,
      onTap: () => _openPicker(context),
    );
  }
}

class _ModelRow extends StatelessWidget {
  final AiModel model;
  final bool selected;
  final VoidCallback onTap;

  const _ModelRow({
    required this.model,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(model.title, style: context.text.titleMedium),
                    const SizedBox(height: 2),
                    Text(model.subtitle, style: context.text.bodySmall),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 24,
                child: selected ? const Icon(Icons.check, size: 24, color: AppColors.ink) : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
