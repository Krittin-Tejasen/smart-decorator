import 'dart:io' show File, Platform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/models/ar_capture_state.dart';
import '../../../core/widgets/app_icons.dart';
import '../../../screens/views/ar_photo_capture_view.dart';
import '../../../shared/providers/app_state_provider.dart';
import '../../../shared/models/design_style.dart';
import '../../../shared/models/color_option.dart';
import '../../../shared/models/room_type.dart';
import '../../../shared/widgets/app_footer_nav.dart';
import '../../../shared/widgets/ai_model_picker.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final ScrollController _roomTypeScrollController = ScrollController();

  @override
  void dispose() {
    _roomTypeScrollController.dispose();
    super.dispose();
  }

  Future<void> pickImage(WidgetRef ref) async {
    final picker = ImagePicker();
    // Downscaled at pick time: a phone photo is often 5-10 MB, and the photo is
    // uploaded for every generation and stored (once per saved room). 1600 px on
    // the long side is plenty for the AI and keeps each saved room small.
    final pickedFile = await picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 1600,
      maxHeight: 1600,
      imageQuality: 85,
    );
    if (pickedFile != null) {
      ref.read(appStateProvider.notifier).setUploadedImage(File(pickedFile.path));
    }
  }

  /// Shows a dialog requiring the user to scan the room first, with an option
  /// to upload anyway (without furniture size estimation).
  Future<bool> _confirmUploadWithoutScan(BuildContext context) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Scan Room First'),
        content: const Text(
          'Scanning the room with LiDAR lets us estimate real furniture sizes '
          'from your photo.\n\nSkip the scan if you only want the redesign '
          'without size measurements.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Scan Room'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Upload Anyway'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _showPhotoSourceSheet(BuildContext context, WidgetRef ref) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(
              width: 40, height: 4,
              decoration: BoxDecoration(
                color: AppColors.muted.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 12),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 20),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Add Room Photo',
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink)),
              ),
            ),
            const SizedBox(height: 4),
            ListTile(
              leading: Container(
                width: 36, height: 36,
                decoration: BoxDecoration(
                  color: AppColors.sageTint,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.view_in_ar_rounded,
                    size: 18, color: AppColors.sageDeep),
              ),
              title: const Text('AR Camera',
                  style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.ink)),
              subtitle: const Text('Capture with spatial data',
                  style: TextStyle(fontSize: 12, color: AppColors.muted)),
              onTap: () async {
                Navigator.pop(ctx);
                final result = await Navigator.push<ARCaptureState?>(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const ARPhotoCaptureView(),
                      fullscreenDialog: true),
                );
                if (result != null && context.mounted) {
                  // Buffer locally only — nothing is sent to Supabase until
                  // the user taps Save on the final results screen.
                  ref.read(appStateProvider.notifier)
                    ..setUploadedImage(File(result.imagePath))
                    ..setARCaptureState(result);
                }
              },
            ),
            ListTile(
              leading: Container(
                width: 36, height: 36,
                decoration: BoxDecoration(
                  color: AppColors.sageTint,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.photo_library_rounded,
                    size: 18, color: AppColors.sageDeep),
              ),
              title: const Text('Photo Library',
                  style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.ink)),
              subtitle: const Text('Choose an existing photo',
                  style: TextStyle(fontSize: 12, color: AppColors.muted)),
              onTap: () async {
                Navigator.pop(ctx);
                final appState = ref.read(appStateProvider);
                if (appState.scanSpatialData == null) {
                  if (!context.mounted) return;
                  final proceed = await _confirmUploadWithoutScan(context);
                  if (!proceed) {
                    if (context.mounted) context.push('/scan');
                    return;
                  }
                }
                if (context.mounted) pickImage(ref);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Room Types the app supports
    final roomTypes = [
      RoomType(
        id: 'living_room',
        title: 'Living Room',
        icon: Icons.weekend_rounded,
      ),

      RoomType(id: 'bedroom', title: 'Bedroom', icon: Icons.bed_rounded),

      RoomType(
        id: 'dining_room',
        title: 'Dining Room',
        icon: Icons.table_restaurant_rounded,
      ),

      RoomType(id: 'kitchen', title: 'Kitchen', icon: Icons.kitchen_rounded),

      RoomType(
        id: 'home_office',
        title: 'Home Office',
        icon: Icons.work_rounded,
      ),
    ];

    // Design Styles, each with its own fixed set of accent-color palettes
    final styles = [
      DesignStyle(
        id: 'japandi',
        title: 'Japandi',
        subtitle: 'Warm Minimalist',
        colorOptions: [
          ColorOption(
            id: 'warm_oat_cream',
            title: 'Warm Oat & Cream',
            colors: const [Color(0xFFE8DCC8), Color(0xFFF7F2E9)],
          ),
          ColorOption(
            id: 'muted_sage_green',
            title: 'Muted Sage Green',
            colors: const [Color(0xFFA7B29A), Color(0xFF7E8B76)],
          ),
          ColorOption(
            id: 'soft_terracotta',
            title: 'Soft Terracotta',
            colors: const [Color(0xFFE0977C), Color(0xFFEFC3A8)],
          ),
        ],
      ),

      DesignStyle(
        id: 'industrial_loft',
        title: 'Industrial / Loft',
        subtitle: 'Raw & Edgy',
        colorOptions: [
          ColorOption(
            id: 'raw_concrete_matte_black',
            title: 'Raw Concrete & Matte Black',
            colors: const [Color(0xFF9C9C97), Color(0xFF2A2A2A)],
          ),
          ColorOption(
            id: 'rusty_brick_leather',
            title: 'Rusty Brick & Leather',
            colors: const [Color(0xFFA35A3A), Color(0xFF5A3825)],
          ),
          ColorOption(
            id: 'dark_navy_blue',
            title: 'Dark Navy Blue',
            colors: const [Color(0xFF1E2A4A), Color(0xFF10182C)],
          ),
        ],
      ),

      DesignStyle(
        id: 'modern_luxury',
        title: 'Modern Luxury',
        subtitle: 'Sleek & Upscale',
        colorOptions: [
          ColorOption(
            id: 'ivory_champagne_gold',
            title: 'Ivory & Champagne Gold',
            colors: const [Color(0xFFF6F1E4), Color(0xFFD8B47E)],
          ),
          ColorOption(
            id: 'emerald_green_brass',
            title: 'Emerald Green & Brass',
            colors: const [Color(0xFF0E6E4E), Color(0xFFB68A4E)],
          ),
          ColorOption(
            id: 'midnight_blue_silver',
            title: 'Midnight Blue & Silver',
            colors: const [Color(0xFF0C1E3E), Color(0xFFC3C6CC)],
          ),
        ],
      ),
    ];

    final appState = ref.watch(appStateProvider);

    final selectedStyle = appState.selectedStyle;

    final canGenerate = appState.canGenerateDesign;

    return Scaffold(
      backgroundColor: AppColors.background,

      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),

          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,

              children: [
                const SizedBox(height: 16),

                ///////////////  App Title + AI Model Picker
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: 'Smart ',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            TextSpan(
                              text: 'Decorator',
                              style: TextStyle(fontWeight: FontWeight.normal),
                            ),
                          ],
                        ),
                        style: TextStyle(
                          fontSize: 34,
                          height: 1.2,
                          color: AppColors.ink,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        children: [
                          AiModelPicker(
                            selected: appState.selectedAiModel,
                            onSelected: (model) {
                              ref
                                  .read(appStateProvider.notifier)
                                  .selectAiModel(model);
                            },
                          ),
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: 'Size Extraction Test',
                            icon: const Icon(Icons.science_outlined),
                            onPressed: () => context.push('/test'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 6),

                ///////////////  App Subtitle
                const Text(
                  'Scan to Visualize & Shop Your Dream Room',
                  style: TextStyle(
                    fontSize: 14,
                    color: AppColors.muted,
                    height: 1.4,
                  ),
                ),

                const SizedBox(height: 28),

                ///////////////  Room Type Options
                const _SectionLabel('Choose a Room Type'),

                const SizedBox(height: 12),

                SizedBox(
                  height: 112,
                  child: Scrollbar(
                    controller: _roomTypeScrollController,
                    thumbVisibility: true,
                    trackVisibility: false,
                    thickness: 4,
                    radius: const Radius.circular(4),
                    child: ListView.separated(
                      controller: _roomTypeScrollController,
                      padding: const EdgeInsets.only(bottom: 14),
                      scrollDirection: Axis.horizontal,
                      itemCount: roomTypes.length,
                      separatorBuilder: (context, _) =>
                          const SizedBox(width: 10),
                      itemBuilder: (context, index) {
                        final room = roomTypes[index];
                        final selected =
                            appState.selectedRoomType?.id == room.id;

                        return GestureDetector(
                          onTap: () {
                            ref
                                .read(appStateProvider.notifier)
                                .selectRoomType(room);
                          },

                          child: AnimatedContainer(
                            width: 84,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            duration: const Duration(milliseconds: 180),

                            decoration: BoxDecoration(
                              color: AppColors.surface,
                              borderRadius: BorderRadius.circular(16),

                              boxShadow: selected
                                  ? [
                                      BoxShadow(
                                        color: AppColors.ink.withValues(
                                          alpha: 0.08,
                                        ),
                                        blurRadius: 14,
                                        offset: const Offset(0, 6),
                                      ),
                                    ]
                                  : [],

                              border: Border.all(
                                color: selected
                                    ? AppColors.sage
                                    : Colors.transparent,
                                width: 1.5,
                              ),
                            ),

                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Container(
                                  width: 40,
                                  height: 40,
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? AppColors.sageTint
                                        : AppColors.sandTint,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Icon(
                                    room.icon,
                                    size: 20,
                                    color: selected
                                        ? AppColors.sageDeep
                                        : AppColors.brassDeep,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  room.title,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: selected
                                        ? AppColors.ink
                                        : AppColors.muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),

                const SizedBox(height: 26),

                ///////////////  Design Style Options
                const _SectionLabel('Choose a Style'),

                const SizedBox(height: 12),

                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: styles.map((style) {
                    final selected = selectedStyle?.id == style.id;

                    return Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: style == styles.last ? 0 : 10,
                        ),
                        child: GestureDetector(
                          onTap: () {
                            ref
                                .read(appStateProvider.notifier)
                                .selectStyle(style);
                          },

                          child: AnimatedContainer(
                            padding: const EdgeInsets.symmetric(
                              vertical: 14,
                              horizontal: 6,
                            ),
                            duration: const Duration(milliseconds: 180),

                            decoration: BoxDecoration(
                              color: AppColors.surface,
                              borderRadius: BorderRadius.circular(16),

                              boxShadow: selected
                                  ? [
                                      BoxShadow(
                                        color: AppColors.ink.withValues(
                                          alpha: 0.08,
                                        ),
                                        blurRadius: 14,
                                        offset: const Offset(0, 6),
                                      ),
                                    ]
                                  : [],

                              border: Border.all(
                                color: selected
                                    ? AppColors.sage
                                    : Colors.transparent,
                                width: 1.5,
                              ),
                            ),

                            child: Column(
                              children: [
                                Container(
                                  width: 40,
                                  height: 40,
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? AppColors.sageTint
                                        : AppColors.sandTint,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Icon(
                                    _styleIcon(style.id),
                                    size: 20,
                                    color: selected
                                        ? AppColors.sageDeep
                                        : AppColors.brassDeep,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  style.title,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: selected
                                        ? AppColors.ink
                                        : AppColors.muted,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  style.subtitle,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontSize: 9.5,
                                    color: AppColors.muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),

                const SizedBox(height: 26),

                ///////////////  Color Options (depend on the selected style)
                const _SectionLabel('Choose a Color'),

                const SizedBox(height: 12),

                if (selectedStyle == null)
                  Text(
                    'Pick a style above to see its color options',
                    style: TextStyle(fontSize: 12.5, color: AppColors.muted),
                  )
                else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: selectedStyle.colorOptions.map((colorOption) {
                      final selected =
                          appState.selectedColorOption?.id == colorOption.id;

                      return Padding(
                        padding: const EdgeInsets.only(right: 16),
                        child: GestureDetector(
                          onTap: () {
                            ref
                                .read(appStateProvider.notifier)
                                .selectColorOption(colorOption);
                          },

                          child: Column(
                            children: [
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                width: 46,
                                height: 46,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: colorOption.colors,
                                  ),
                                  border: Border.all(
                                    color: selected
                                        ? AppColors.sage
                                        : Colors.transparent,
                                    width: 2.5,
                                  ),
                                ),
                                child: selected
                                    ? Icon(
                                        Icons.check_rounded,
                                        color: _iconColorFor(
                                          colorOption.colors.first,
                                        ),
                                        size: 20,
                                      )
                                    : null,
                              ),
                              const SizedBox(height: 6),
                              SizedBox(
                                width: 72,
                                child: Text(
                                  colorOption.title,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w500,
                                    color: selected
                                        ? AppColors.ink
                                        : AppColors.muted,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),

                const SizedBox(height: 26),

                ///////////////  Step 1 — LiDAR Scan Card
                _StepLabel(
                  step: 1,
                  title: 'Scan Your Room',
                  done: appState.scanCompleted,
                ),

                const SizedBox(height: 12),

                Builder(builder: (context) {
                  final scanDone = appState.scanCompleted;
                  return Stack(
                    children: [
                      Material(
                        color: scanDone
                            ? const Color(0xFF2E6B4F)   // darker green when done
                            : AppColors.sageDeep,
                        borderRadius: BorderRadius.circular(20),
                        clipBehavior: Clip.antiAlias,

                        child: InkWell(
                          onTap: () async {
                            if (Platform.isAndroid) {
                              final proceed = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('Note: Lower Accuracy'),
                                  content: const Text(
                                    'Android devices do not have a LiDAR sensor.\n\n'
                                    'Room scan accuracy will be lower than on an iPhone with LiDAR. '
                                    'Tap each room corner as precisely as possible for the best results.',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(ctx, false),
                                      child: const Text('Cancel'),
                                    ),
                                    ElevatedButton(
                                      onPressed: () => Navigator.pop(ctx, true),
                                      child: const Text('Got it, continue'),
                                    ),
                                  ],
                                ),
                              );
                              if (proceed != true || !context.mounted) return;
                            }
                            if (context.mounted) context.push('/scan_room');
                          },

                          child: Padding(
                            padding: const EdgeInsets.all(18),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      // "Done" chip shown above title when scan complete
                                      if (scanDone) ...[
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: Colors.greenAccent.withValues(alpha: 0.2),
                                            borderRadius: BorderRadius.circular(20),
                                            border: Border.all(
                                                color: Colors.greenAccent.withValues(alpha: 0.6)),
                                          ),
                                          child: const Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(Icons.check_circle_rounded,
                                                  size: 12, color: Colors.greenAccent),
                                              SizedBox(width: 4),
                                              Text('Scan complete',
                                                  style: TextStyle(
                                                      fontSize: 11,
                                                      color: Colors.greenAccent,
                                                      fontWeight: FontWeight.w600)),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 8),
                                      ],

                                      Text(
                                        scanDone
                                            ? 'Room Scanned'
                                            : 'Scan Room\nwith LiDAR',
                                        style: const TextStyle(
                                          fontSize: 17,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.white,
                                        ),
                                      ),

                                      const SizedBox(height: 6),

                                      Text(
                                        scanDone
                                            ? 'Tap to scan again'
                                            : 'Precise 3D Room Scan with suitable iOS device',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: Colors.white.withValues(alpha: 0.75),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),

                                const SizedBox(width: 12),

                                scanDone
                                    ? Container(
                                        width: 64,
                                        height: 64,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: Colors.greenAccent.withValues(alpha: 0.15),
                                          border: Border.all(
                                              color: Colors.greenAccent.withValues(alpha: 0.5),
                                              width: 2),
                                        ),
                                        child: const Icon(Icons.check_rounded,
                                            color: Colors.greenAccent, size: 32),
                                      )
                                    : LidarScanGraphic(
                                        size: 64,
                                        bracketColor: AppColors.brass,
                                      ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                }),

                const SizedBox(height: 18),

                ///////////////  Step 2 — Add Room Photo
                _StepLabel(
                  step: 2,
                  title: 'Add Room Photo',
                  done: appState.uploadedImage != null,
                  locked: !appState.scanCompleted,
                ),

                const SizedBox(height: 12),

                if (appState.uploadedImage == null)
                  ///////////////  Upload / AR Camera Button
                  Opacity(
                    opacity: appState.scanCompleted ? 1.0 : 0.45,
                    child: GestureDetector(
                      onTap: () => _showPhotoSourceSheet(context, ref),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 18,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: AppColors.muted.withValues(alpha: 0.35),
                            width: 1.4,
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                color: AppColors.sageTint,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                appState.scanCompleted
                                    ? Icons.add_a_photo_rounded
                                    : Icons.lock_outline_rounded,
                                size: 18,
                                color: AppColors.sageDeep,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                appState.scanCompleted
                                    ? 'Take a photo or Upload photo'
                                    : 'Complete Step 1 first',
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.ink,
                                ),
                              ),
                            ),
                            const Icon(Icons.chevron_right_rounded,
                                color: AppColors.muted, size: 20),
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: Stack(
                      children: [
                        Image.file(
                          appState.uploadedImage!,
                          height: 150,
                          width: double.infinity,
                          fit: BoxFit.cover,
                        ),
                        Positioned(
                          top: 10,
                          right: 10,
                          child: Material(
                            color: AppColors.ink.withValues(alpha: 0.55),
                            shape: const CircleBorder(),
                            child: IconButton(
                              tooltip: 'Remove photo',
                              iconSize: 18,
                              icon: const Icon(
                                Icons.close_rounded,
                                color: Colors.white,
                              ),
                              onPressed: () {
                                ref
                                    .read(appStateProvider.notifier)
                                    .clearUploadedImage();
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                const SizedBox(height: 26),

                ///////////////  Generate Design Button
                SizedBox(
                  width: double.infinity,
                  height: 56,

                  child: GestureDetector(
                    onLongPress: canGenerate
                        ? () => context.push('/test')
                        : null,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: canGenerate
                            ? AppColors.brass
                            : AppColors.brass.withValues(alpha: 0.45),
                        foregroundColor: AppColors.ink,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),

                      onPressed: canGenerate
                          ? () {
                              debugPrint('Generate Design Tapped');
                              context.go('/processing');
                            }
                          : null,

                      child: const Text(
                        'Generate Design',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ),

                if (!canGenerate) ...[
                  const SizedBox(height: 10),

                  const Center(
                    child: Text(
                      'Please select room type, style, color, and uplaod your room image',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: AppColors.muted),
                    ),
                  ),
                ],
                const SizedBox(height: 36),
              ],
            ),
          ),
        ),
      ),

      bottomNavigationBar: const AppFooterNav(current: FooterTab.home),
    );
  }
}

IconData _styleIcon(String styleId) {
  switch (styleId) {
    case 'industrial_loft':
      return Icons.factory_rounded;
    case 'modern_luxury':
      return Icons.diamond_rounded;
    case 'japandi':
    default:
      return Icons.spa_rounded;
  }
}

/// Picks a legible checkmark color against a swatch's first color, since
/// the color options range from very light (ivory) to very dark (navy).
Color _iconColorFor(Color background) {
  return background.computeLuminance() > 0.55 ? AppColors.ink : Colors.white;
}

class _StepLabel extends StatelessWidget {
  final int step;
  final String title;
  final bool done;
  final bool locked;

  const _StepLabel({
    required this.step,
    required this.title,
    this.done = false,
    this.locked = false,
  });

  @override
  Widget build(BuildContext context) {
    final Color circleColor = done
        ? AppColors.sage
        : locked
            ? AppColors.muted.withValues(alpha: 0.35)
            : AppColors.sageDeep;
    final Color textColor = locked ? AppColors.muted : AppColors.ink;

    return Row(
      children: [
        Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: done ? circleColor : Colors.transparent,
            border: done ? null : Border.all(color: circleColor, width: 1.8),
          ),
          child: Center(
            child: done
                ? const Icon(Icons.check_rounded, size: 13, color: Colors.white)
                : Text(
                    '$step',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: locked ? AppColors.muted : AppColors.sageDeep,
                    ),
                  ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          title.toUpperCase(),
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.6,
            color: textColor,
          ),
        ),
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text.toUpperCase(),
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.6,
        color: AppColors.ink,
      ),
    );
  }
}
