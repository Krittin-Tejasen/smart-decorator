import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/services/design_repository.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/photo_page.dart';
import '../../../shared/models/design_labels.dart';
import '../../../shared/models/saved_design.dart';
import '../../../shared/widgets/app_footer_nav.dart';
import '../providers/history_providers.dart';

class HistoryScreen extends ConsumerWidget {

  const HistoryScreen({super.key});

  Future<void> _confirmAndDelete(
    BuildContext context,
    WidgetRef ref,
    SavedDesign design,
  ) async {
    final messenger = ScaffoldMessenger.of(context);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this room?'),
        content: const Text(
          'It is removed from your saved rooms, and its images are deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await ref.read(designRepositoryProvider).delete(design);
      ref.invalidate(savedDesignsProvider);
      ref.invalidate(savedDesignFurnitureProvider(design));
      messenger.showSnackBar(const SnackBar(content: Text('Room deleted')));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not delete room: $e')),
      );
    }
  }

  @override
  Widget build(
    BuildContext context,
    WidgetRef ref,
  ) {

    final designsAsync = ref.watch(savedDesignsProvider);
    final limit = ref.watch(designRepositoryProvider).maxSavedDesigns;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 4,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/home');
            }
          },
        ),
        title: const Text('History'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () => ref.invalidate(savedDesignsProvider),
          ),
        ],
      ),

      body: designsAsync.when(
        data: (designs) => designs.isEmpty
            ? const _EmptyHistory()
            : ListView.builder(
                padding: EdgeInsets.zero,
                // One extra row on top: how full the saved rooms are.
                itemCount: designs.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                      child: Text(
                        '${designs.length} of $limit saved rooms',
                        key: const ValueKey('saved-count'),
                        style: context.text.bodySmall,
                      ),
                    );
                  }

                  final design = designs[index - 1];
                  return _HistoryCard(
                    item: design,
                    onTap: () => context.push('/saved-design', extra: design),
                    onDelete: () => _confirmAndDelete(context, ref, design),
                  );
                },
              ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => _HistoryError(message: '$error'),
      ),

      bottomNavigationBar: const AppFooterNav(current: FooterTab.history),
    );
  }
}

/// A saved room, edge to edge: there are only a few (there is a cap), so each
/// gets a large photo.
class _HistoryCard extends ConsumerWidget {
  final SavedDesign item;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  const _HistoryCard({
    required this.item,
    required this.onTap,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final imageUrl = ref.watch(savedImageUrlProvider(item.generatedImagePath));
    const empty = ColoredBox(color: AppColors.muted);

    Text line(String text, TextStyle? style) =>
        Text(text, style: style?.copyWith(color: Colors.white));

    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: SizedBox(
        height: math.max(270, 200 * MediaQuery.textScalerOf(context).scale(1)),
        child: Stack(
          children: [
            Positioned.fill(
              child: imageUrl.when(
                data: (url) => Image.network(
                  url,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) => empty,
                  loadingBuilder: (context, child, progress) => progress == null ? child : empty,
                ),
                loading: () => empty,
                error: (error, stackTrace) => empty,
              ),
            ),
            const Positioned.fill(child: PhotoShade(top: 0.15, bottom: 0.75)),
            Positioned.fill(
              child: Semantics(
                button: true,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: onTap,
                    child: Align(
                      alignment: Alignment.bottomLeft,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            line(roomTypeTitle(item.roomType), context.text.headlineMedium),
                            const SizedBox(height: 2),
                            line('Style: ${styleTitle(item.style)}', context.text.titleSmall),
                            line(formatSavedAt(item.createdAt), context.text.bodySmall),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 12,
              right: 12,
              child: GlassPill(
                key: ValueKey('delete-${item.id}'),
                icon: Icons.delete_outline,
                tooltip: 'Delete',
                onTap: onDelete,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyHistory extends StatelessWidget {
  const _EmptyHistory();

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 32, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('No Design History Yet', style: context.text.headlineSmall),
            const SizedBox(height: 6),
            Text(
              'Tap Save Room Data on a generated design to save it here',
              style: context.text.bodyMedium?.copyWith(color: AppColors.muted),
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryError extends StatelessWidget {
  final String message;
  const _HistoryError({required this.message});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 28, color: AppColors.muted),
            const SizedBox(height: 10),
            Text(
              'Could not load history:\n$message',
              textAlign: TextAlign.center,
              style: context.text.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }
}
