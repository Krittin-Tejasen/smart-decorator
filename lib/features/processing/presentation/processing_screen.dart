import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/services/ai_generation_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/photo_page.dart';
import '../../../core/widgets/room_reveal.dart';
import '../models/processing_step.dart';

import '../providers/processing_provider.dart';

import 'package:go_router/go_router.dart';
import '../../../shared/providers/app_state_provider.dart';

class ProcessingScreen extends ConsumerStatefulWidget {
  const ProcessingScreen({super.key});

  @override
  ConsumerState<ProcessingScreen> createState() => _ProcessingScreenState();
}

class _ProcessingScreenState extends ConsumerState<ProcessingScreen> {
  bool _cancelled = false;
  final GenerationCancelToken _cancelToken = GenerationCancelToken();

  @override
  void initState() {
    super.initState();

    Future.microtask(() async {
      try {
        // The backend reports the stage it is really in (reading the photo,
        // generating, checking, retrying, ...); the steps, the photo and the
        // status line all follow that instead of a canned animation.
        await ref
            .read(appStateProvider.notifier)
            .generateRoomDesign(
              cancelToken: _cancelToken,
              onProgress: (update) {
                if (_cancelled || !mounted) return;
                ref.read(processingProvider.notifier).applyProgress(update);
              },
            );

        if (_cancelled || !mounted) return;

        ref.read(processingProvider.notifier).completeProcessing();

        if (mounted) {
          context.go('/results');
        }
      } catch (error) {
        debugPrint('Generate room failed: $error');

        if (_cancelled || !mounted) return;

        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Generate failed: $error')));
        context.go('/home');
      }
    });
  }

  void _cancel() {
    _cancelled = true;
    _cancelToken.cancel();
    context.go('/home');
  }

  @override
  void dispose() {
    // Leaving this screen any other way (system back, ...) must also stop the
    // backend job; after a normal finish this is a no-op.
    _cancelled = true;
    _cancelToken.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final processingState = ref.watch(processingProvider);
    final photo = ref.watch(appStateProvider.select((state) => state.uploadedImage));

    final room = photo == null
        ? const ColoredBox(color: AppColors.muted)
        : Image(
            image: FileImage(photo),
            fit: BoxFit.cover,
            errorBuilder: (context, error, stackTrace) => const ColoredBox(color: AppColors.muted),
          );

    return PhotoPage(
      minPhoto: 200,

      // The user's own room, drained of color: it comes back from the left as
      // far as the work has really got, tweened between step values.
      photo: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: processingState.progress),
        duration: const Duration(milliseconds: 650),
        curve: Curves.easeInOutCubic,
        builder: (context, value, _) => Semantics(
          value: '${(value * 100).round()}%',
          child: RoomReveal(
            position: value,
            left: room,
            right: ColorFiltered(colorFilter: _drained, child: room),
          ),
        ),
      ),

      panel: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Generating Room Design', style: context.text.headlineMedium),

              const SizedBox(height: 16),

              ...processingState.steps.map((step) => _StepRow(step: step)),

              const SizedBox(height: 16),

              Text('Working on your new room design...', style: context.text.titleSmall),

              const SizedBox(height: 4),

              // What the backend is doing right now. Fixed height so a longer
              // message wrapping onto a second line doesn't shove the rest of
              // the screen around every time the status changes.
              SizedBox(
                key: const ValueKey('processing-status'),
                height: 40 * MediaQuery.textScalerOf(context).scale(1),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  layoutBuilder: (current, previous) => Stack(children: [...previous, ?current]),
                  child: Text(
                    processingState.statusMessage,
                    key: ValueKey(processingState.statusMessage),
                    style: context.text.bodySmall,
                  ),
                ),
              ),

              const SizedBox(height: 12),

              OutlinedButton(onPressed: _cancel, child: const Text('Cancel')),
            ],
          ),
        ),
      ),
    );
  }
}

/// Greyscale, and lighter than the original.
const _drained = ColorFilter.matrix(<double>[
  0.14, 0.47, 0.05, 0, 84, //
  0.14, 0.47, 0.05, 0, 84, //
  0.14, 0.47, 0.05, 0, 84, //
  0, 0, 0, 1, 0, //
]);

class _StepRow extends StatelessWidget {
  final ProcessingStep step;
  const _StepRow({required this.step});

  @override
  Widget build(BuildContext context) {
    final Widget mark;
    if (step.isCompleted) {
      mark = const Icon(Icons.check, key: ValueKey('done'), size: 22, color: AppColors.ink);
    } else if (step.isActive) {
      // Keeps turning, so the screen still reads as working while the line
      // holds steady between steps.
      mark = const SizedBox(
        key: ValueKey('active'),
        width: 16,
        height: 16,
        child: CircularProgressIndicator(strokeWidth: 2.5, color: AppColors.ink),
      );
    } else {
      mark = const Icon(Icons.remove, key: ValueKey('pending'), size: 18, color: AppColors.outline);
    }

    final waiting = !step.isCompleted && !step.isActive;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(
            width: 24,
            height: 24,
            child: Center(
              child: AnimatedSwitcher(duration: const Duration(milliseconds: 220), child: mark),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              step.title,
              style: context.text.titleSmall?.copyWith(
                color: waiting ? AppColors.faint : AppColors.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
