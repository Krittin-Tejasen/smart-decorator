import 'dart:io' show File, Platform;
import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/models/ar_capture_state.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icons.dart';
import '../../../core/widgets/photo_page.dart';
import '../../../screens/views/ar_photo_capture_view.dart';
import '../../../shared/providers/app_state_provider.dart';
import '../../../shared/models/design_style.dart';
import '../../../shared/models/color_option.dart';
import '../../../shared/models/room_type.dart';
import '../../../shared/widgets/app_footer_nav.dart';
import '../../../shared/widgets/ai_model_picker.dart';

// Room Types the app supports
final _roomTypes = [
  RoomType(id: 'bedroom', title: 'Bedroom', icon: Icons.bed_outlined),

  RoomType(id: 'living_room', title: 'Living Room', icon: Icons.weekend_outlined),

  RoomType(id: 'dining_room', title: 'Dining Room', icon: Icons.table_restaurant_outlined),

  RoomType(id: 'kitchen', title: 'Kitchen', icon: Icons.kitchen_outlined),

  RoomType(id: 'home_office', title: 'Home Office', icon: Icons.desk_outlined),
];

// Design Styles, each with its own fixed set of accent-color palettes
final _styles = [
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

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  @override
  void initState() {
    super.initState();
    // The page opens on a finished choice (the one its photo shows) rather
    // than on empty controls; anything picked earlier is kept.
    Future.microtask(() {
      if (!mounted) return;
      final state = ref.read(appStateProvider);
      if (state.selectedRoomType == null) {
        ref.read(appStateProvider.notifier).selectRoomType(_roomTypes.first);
      }
      final style = state.selectedStyle;
      if (style == null) {
        _selectStyle(_styles.first);
      } else if (state.selectedColorOption == null) {
        ref.read(appStateProvider.notifier).selectColorOption(style.colorOptions.first);
      }
    });
  }

  /// Colors belong to a style, so a new style starts on its own first one.
  void _selectStyle(DesignStyle style) {
    ref.read(appStateProvider.notifier)
      ..selectStyle(style)
      ..selectColorOption(style.colorOptions.first);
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
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Scan Room')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Upload Anyway')),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _startScan(BuildContext context) async {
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
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Got it, continue'),
            ),
          ],
        ),
      );
      if (proceed != true || !context.mounted) return;
    }
    if (context.mounted) context.push('/scan_room');
  }

  Future<void> _showPhotoSourceSheet(BuildContext context, WidgetRef ref) async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Add Room Photo', style: ctx.text.titleLarge),
              ),
            ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: const Icon(Icons.view_in_ar_outlined, color: AppColors.ink),
              title: Text('AR Camera', style: ctx.text.titleMedium),
              subtitle: Text('Capture with spatial data', style: ctx.text.bodySmall),
              onTap: () async {
                Navigator.pop(ctx);
                final result = await Navigator.push<ARCaptureState?>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const ARPhotoCaptureView(),
                    fullscreenDialog: true,
                  ),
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
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: const Icon(Icons.photo_library_outlined, color: AppColors.ink),
              title: Text('Photo Library', style: ctx.text.titleMedium),
              subtitle: Text('Choose an existing photo', style: ctx.text.bodySmall),
              onTap: () async {
                Navigator.pop(ctx);
                final appState = ref.read(appStateProvider);
                if (appState.scanSpatialData == null) {
                  if (!context.mounted) return;
                  final proceed = await _confirmUploadWithoutScan(context);
                  if (!proceed) {
                    if (context.mounted) await _startScan(context);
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
    final appState = ref.watch(appStateProvider);
    final notifier = ref.read(appStateProvider.notifier);

    final selectedStyle = appState.selectedStyle;

    final canGenerate = appState.canGenerateDesign;

    return PhotoPage(
      minPhoto: math.max(300, 250 * MediaQuery.textScalerOf(context).scale(1)),
      bottomNavigationBar: const AppFooterNav(current: FooterTab.home),
      photo: Stack(
        fit: StackFit.expand,
        children: [
          ///////////////  The room in the selected style (swiping changes it too)
          _StylePager(
            styles: _styles,
            roomId: appState.selectedRoomType?.id,
            selected: selectedStyle,
            onSelected: _selectStyle,
          ),

          ///////////////  App Title + AI Model Picker, App Subtitle
          SafeArea(
            bottom: false,
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 16, 0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: IgnorePointer(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                'Smart Decorator',
                                style: context.text.headlineSmall?.copyWith(color: Colors.white),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 168),
                          child: AiModelPicker(
                            selected: appState.selectedAiModel,
                            onSelected: notifier.selectAiModel,
                          ),
                        ),
                        const SizedBox(width: 8),
                        GlassPill(
                          icon: Icons.science_outlined,
                          tooltip: 'Size Extraction Test',
                          onTap: () => context.push('/test'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 15),
                    IgnorePointer(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 250),
                        child: Text(
                          'Scan to Visualize & Shop Your Dream Room',
                          style: context.text.bodyLarge?.copyWith(color: Colors.white),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      panel: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ///////////////  Room Type Options
          _RoomTabs(
            rooms: _roomTypes,
            selectedId: appState.selectedRoomType?.id,
            onSelected: notifier.selectRoomType,
          ),

          Padding(
            padding: const EdgeInsets.fromLTRB(20, 7, 20, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ///////////////  Design Style Options
                _StyleCards(
                  styles: _styles,
                  roomId: appState.selectedRoomType?.id,
                  selectedId: selectedStyle?.id,
                  onSelected: _selectStyle,
                ),

                const SizedBox(height: 14),

                ///////////////  Color Options (depend on the selected style)
                _ColorBar(
                  options: (selectedStyle ?? _styles.first).colorOptions,
                  selectedId: appState.selectedColorOption?.id,
                  onSelected: notifier.selectColorOption,
                ),

                const SizedBox(height: 16),

                ///////////////  Step 1 — LiDAR Scan, Step 2 — Add Room Photo
                Row(
                  children: [
                    Expanded(
                      child: _Step(
                        leading: const ScanBracketIcon(
                          size: 22,
                          color: AppColors.ink,
                          strokeWidth: 2.4,
                        ),
                        title: 'Scan Your Room',
                        detail: appState.scanCompleted ? 'Scan complete' : 'Scan Room with LiDAR',
                        onTap: () => _startScan(context),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: appState.uploadedImage == null
                          ? _Step(
                              leading: const Icon(Icons.add_a_photo_outlined, size: 26),
                              title: 'Add Room Photo',
                              detail: appState.scanCompleted
                                  ? 'Take a photo or Upload photo'
                                  : 'You can skip the scan',
                              onTap: () => _showPhotoSourceSheet(context, ref),
                            )
                          : _UploadedPhoto(
                              image: FileImage(appState.uploadedImage!),
                              onTap: () => _showPhotoSourceSheet(context, ref),
                              onRemove: notifier.clearUploadedImage,
                            ),
                    ),
                  ],
                ),

                const SizedBox(height: 12),

                ///////////////  Generate Design Button
                GestureDetector(
                  onLongPress: canGenerate ? () => context.push('/test') : null,
                  child: FilledButton(
                    onPressed: () {
                      if (canGenerate) {
                        debugPrint('Generate Design Tapped');
                        context.go('/processing');
                        return;
                      }
                      ScaffoldMessenger.of(context)
                        ..hideCurrentSnackBar()
                        ..showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Please select room type, style, color, and uplaod your room image',
                            ),
                          ),
                        );
                    },
                    child: const Text('Generate Design'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The styles, one full-bleed room each: swiping to one picks it. The photo
/// shows the room type being decorated.
class _StylePager extends StatefulWidget {
  final List<DesignStyle> styles;
  final String? roomId;
  final DesignStyle? selected;
  final ValueChanged<DesignStyle> onSelected;

  const _StylePager({
    required this.styles,
    required this.roomId,
    required this.selected,
    required this.onSelected,
  });

  @override
  State<_StylePager> createState() => _StylePagerState();
}

class _StylePagerState extends State<_StylePager> {
  late int _page = math.max(0, widget.styles.indexWhere((s) => s.id == widget.selected?.id));
  late final PageController _controller = PageController(initialPage: _page);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // Counts the slides started from a tap. While one runs, the styles it passes
  // on the way are not reported as picked.
  int _slides = 0;
  bool _sliding = false;

  @override
  void didUpdateWidget(_StylePager old) {
    super.didUpdateWidget(old);
    // Picked from the cards below: bring its room into view.
    final page = widget.styles.indexWhere((s) => s.id == widget.selected?.id);
    if (page >= 0 && page != _page) _goTo(page);
  }

  Future<void> _goTo(int page) async {
    _page = page;
    final slide = ++_slides;
    _sliding = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      // After this frame: jumping notifies listeners, which a build may not do.
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) _controller.jumpToPage(page);
    } else {
      await _controller.animateToPage(
        page,
        duration: const Duration(milliseconds: 360),
        curve: Curves.easeInOutCubic,
      );
    }
    if (slide == _slides) _sliding = false;
  }

  @override
  Widget build(BuildContext context) {
    final room = widget.roomId ?? _roomTypes.first.id;

    return Stack(
      fit: StackFit.expand,
      children: [
        ScrollConfiguration(
          // A mouse can drag it too (web, desktop).
          behavior: ScrollConfiguration.of(
            context,
          ).copyWith(dragDevices: PointerDeviceKind.values.toSet(), scrollbars: false),
          child: PageView.builder(
            controller: _controller,
            itemCount: widget.styles.length,
            onPageChanged: (page) {
              if (_sliding) return;
              _page = page;
              widget.onSelected(widget.styles[page]);
            },
            itemBuilder: (context, index) {
              final style = widget.styles[index];
              return Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 320),
                    layoutBuilder: (current, previous) =>
                        Stack(fit: StackFit.expand, children: [...previous, ?current]),
                    child: Image.asset(
                      'assets/images/room_${room}_${style.id}.jpg',
                      key: ValueKey(room),
                      fit: BoxFit.cover,
                      excludeFromSemantics: true,
                      errorBuilder: (context, error, stackTrace) =>
                          const ColoredBox(color: AppColors.muted),
                    ),
                  ),
                  const PhotoShade(top: 0.78),
                  Positioned(
                    left: 20,
                    right: 20,
                    bottom: 18,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            style.title,
                            style: context.text.displaySmall?.copyWith(color: Colors.white),
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          style.subtitle,
                          style: context.text.titleSmall?.copyWith(color: Colors.white),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

/// The styles as picture cards, all in view at once; the picked one is framed
/// and ticked.
class _StyleCards extends StatelessWidget {
  final List<DesignStyle> styles;
  final String? roomId;
  final String? selectedId;
  final ValueChanged<DesignStyle> onSelected;

  const _StyleCards({
    required this.styles,
    required this.roomId,
    required this.selectedId,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final room = roomId ?? _roomTypes.first.id;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Choose a Style', style: context.text.titleSmall),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (i, style) in styles.indexed) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(
                child: _StyleCard(
                  title: style.title,
                  photo: 'assets/images/room_${room}_${style.id}.jpg',
                  selected: style.id == selectedId,
                  onTap: () => onSelected(style),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _StyleCard extends StatelessWidget {
  final String title;
  final String photo;
  final bool selected;
  final VoidCallback onTap;

  const _StyleCard({
    required this.title,
    required this.photo,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: title,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Stack(
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  height: 70,
                  // The gap between frame and photo is there either way, so
                  // nothing moves when the choice changes.
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadius.panel),
                    border: Border.all(
                      color: selected ? AppColors.ink : AppColors.line,
                      width: 2,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadius.photo - 1),
                    child: Image.asset(
                      photo,
                      width: double.infinity,
                      fit: BoxFit.cover,
                      alignment: const Alignment(0, 0.35),
                      cacheWidth: 360,
                      gaplessPlayback: true,
                      errorBuilder: (context, error, stackTrace) =>
                          const ColoredBox(color: AppColors.wash),
                    ),
                  ),
                ),
                if (selected)
                  const Positioned(
                    right: 10,
                    top: 10,
                    child: CircleAvatar(
                      radius: 10,
                      backgroundColor: AppColors.ink,
                      child: Icon(Icons.check, size: 14, color: Colors.white),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              title,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.text.labelMedium?.copyWith(
                color: selected ? AppColors.ink : AppColors.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RoomTabs extends StatelessWidget {
  final List<RoomType> rooms;
  final String? selectedId;
  final ValueChanged<RoomType> onSelected;

  const _RoomTabs({required this.rooms, required this.selectedId, required this.onSelected});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: 'Choose a Room Type',
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(9, 7, 9, 0),
        child: Row(
          children: [
            for (final room in rooms)
              Builder(
                builder: (tab) => Semantics(
                  button: true,
                  selected: room.id == selectedId,
                  child: InkWell(
                    customBorder: const StadiumBorder(),
                    onTap: () {
                      onSelected(room);
                      Scrollable.ensureVisible(
                        tab,
                        alignment: 0.5,
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeOutCubic,
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 12),
                      child: Text(
                        room.title,
                        style: context.text.titleLarge?.copyWith(
                          color: room.id == selectedId ? AppColors.ink : AppColors.faint,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A style's colors joined in one bar: the picked one is opened up and named,
/// the others make room for it.
class _ColorBar extends StatelessWidget {
  final List<ColorOption> options;
  final String? selectedId;
  final ValueChanged<ColorOption> onSelected;

  const _ColorBar({required this.options, required this.selectedId, required this.onSelected});

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.8);

    return Semantics(
      container: true,
      label: 'Choose a Color',
      child: Container(
        height: 66 * scale,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(AppRadius.panel)),
        // Barely there: keeps an ivory end from melting into the page.
        foregroundDecoration: BoxDecoration(
          border: Border.all(color: const Color(0x0F000000)),
          borderRadius: BorderRadius.circular(AppRadius.panel),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final option in options)
              TweenAnimationBuilder<double>(
                key: ValueKey(option.id),
                tween: Tween(end: option.id == selectedId ? 2.3 : 1),
                duration: const Duration(milliseconds: 280),
                curve: Curves.easeOutCubic,
                builder: (context, share, child) =>
                    Expanded(flex: (share * 1000).round(), child: child!),
                child: _ColorSegment(
                  option: option,
                  selected: option.id == selectedId,
                  onTap: () => onSelected(option),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ColorSegment extends StatelessWidget {
  final ColorOption option;
  final bool selected;
  final VoidCallback onTap;

  const _ColorSegment({required this.option, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final color = option.colors.first;

    return Semantics(
      button: true,
      selected: selected,
      label: option.title,
      excludeSemantics: true,
      child: Tooltip(
        message: option.title,
        excludeFromSemantics: true,
        child: Material(
          color: color,
          child: InkWell(
            onTap: onTap,
            child: !selected
                ? null
                : Align(
                    alignment: Alignment.bottomLeft,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 10, 10),
                      child: Text(
                        option.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.text.labelMedium?.copyWith(
                          color: color.computeLuminance() > 0.18 ? Colors.black : Colors.white,
                        ),
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  final Widget leading;
  final String title;
  final String detail;
  final VoidCallback onTap;

  const _Step({
    required this.leading,
    required this.title,
    required this.detail,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = AppColors.ink;
    return Semantics(
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.panel),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 72),
          child: Row(
            children: [
              SizedBox(
                width: 30,
                child: IconTheme(
                  data: IconThemeData(color: color),
                  child: Center(child: leading),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: context.text.titleSmall?.copyWith(color: color)),
                    Text(detail, style: context.text.bodySmall),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UploadedPhoto extends StatelessWidget {
  final ImageProvider image;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  const _UploadedPhoto({required this.image, required this.onTap, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Semantics(
          button: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.photo),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 72),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadius.photo),
                    child: Image(image: image, width: 54, height: 54, fit: BoxFit.cover),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text('Add Room Photo', style: context.text.titleSmall)),
                ],
              ),
            ),
          ),
        ),
        // A small cross on the photo's corner, with a larger area to hit.
        Positioned(
          left: 24,
          top: 0,
          child: Tooltip(
            message: 'Remove photo',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onRemove,
              child: const SizedBox(
                width: 40,
                height: 36,
                child: Align(
                  alignment: Alignment(0.55, -0.45),
                  child: CircleAvatar(
                    radius: 9,
                    backgroundColor: Colors.black,
                    child: Icon(Icons.close, size: 12, color: Colors.white),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
