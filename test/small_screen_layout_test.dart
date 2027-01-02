import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_decorator/core/services/ai_generation_service.dart';
import 'package:smart_decorator/features/home/presentation/home_screen.dart';
import 'package:smart_decorator/features/processing/presentation/processing_screen.dart';
import 'package:smart_decorator/features/results/widgets/room_results_view.dart';
import 'package:smart_decorator/screens/scan/scan_result_screen.dart';
import 'package:smart_decorator/shared/models/color_option.dart';
import 'package:smart_decorator/shared/models/design_style.dart';
import 'package:smart_decorator/shared/models/furniture_item.dart';
import 'package:smart_decorator/shared/models/generation_progress.dart';
import 'package:smart_decorator/shared/models/room_type.dart';
import 'package:smart_decorator/shared/providers/app_state_provider.dart';

/// A generation that never finishes, so the processing screen stays put.
class _BusyAppState extends AppStateNotifier {
  @override
  Future<void> generateRoomDesign({
    void Function(GenerationProgress progress)? onProgress,
    GenerationCancelToken? cancelToken,
  }) {
    onProgress?.call(const GenerationProgress(
      stage: 'critic',
      message: 'Checking doors, windows and outlets are still in place',
      progress: 0.65,
    ));
    return Completer<void>().future;
  }
}

FurnitureItem _item(String label) => FurnitureItem(
      id: label,
      label: label,
      confidence: 1,
      bbox: BoundingBox(xMin: 0, yMin: 0, xMax: 1, yMax: 1),
      cropImage: '',
      maskImage: '',
      maskPrecise: false,
      features: FurnitureFeatures(dominantColors: const [], areaPct: 1, aspectRatio: 1),
    );

/// Every screen must fit a small phone, in both orientations and with enlarged
/// system text: an overflow throws here.
void main() {
  const sizes = {
    'small phone': Size(320, 568),
    'phone': Size(390, 844),
    'landscape phone': Size(740, 360),
  };

  final screens = <String, (Widget, void Function(AppStateNotifier))>{
    'home, nothing picked': (const HomeScreen(), (_) {}),
    'home, everything picked': (
      const HomeScreen(),
      (state) {
        state
          ..selectRoomType(RoomType(id: 'bedroom', title: 'Bedroom', icon: Icons.bed))
          ..selectStyle(DesignStyle(
            id: 'industrial_loft',
            title: 'Industrial / Loft',
            subtitle: 'Raw & Edgy',
            colorOptions: [
              for (final title in ['Raw Concrete & Matte Black', 'Rusty Brick & Leather', 'Dark Navy Blue'])
                ColorOption(id: title, title: title, colors: const [Colors.grey, Colors.black]),
            ],
          ))
          ..setScanCompleted()
          ..setUploadedImage(File('assets/images/room_living_room_japandi.jpg'));
      }
    ),
    'processing': (
      const ProcessingScreen(),
      (state) => state.setUploadedImage(File('assets/images/room_living_room_japandi.jpg')),
    ),
    'results': (
      RoomResultsView(
        afterImage: null,
        beforeImage: const AssetImage('assets/images/room_living_room_japandi.jpg'),
        furniture: AsyncValue.data([_item('sofa'), _item('bedside table'), _item('floor lamp')]),
      ),
      (_) {}
    ),
    'scan result': (
      const ScanResultScreen(data: {
        'ceilingY': 1.4,
        'floorY': -1.25,
        'floorPlanPoints': [
          {'x': 0, 'y': 0},
          {'x': 12.5, 'y': 0},
          {'x': 12.5, 'y': 10.25},
          {'x': 0, 'y': 10.25},
        ],
      }),
      (_) {}
    ),
  };

  for (final MapEntry(key: sizeName, value: size) in sizes.entries) {
    for (final scale in [1.0, 1.5]) {
      for (final MapEntry(key: name, value: (screen, prepare)) in screens.entries) {
        testWidgets('$name fits a $sizeName at ${scale}x text', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

          final state = _BusyAppState();
          prepare(state);
          await tester.pumpWidget(ProviderScope(
            overrides: [appStateProvider.overrideWith((ref) => state)],
            child: MaterialApp(home: screen),
          ));
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));

          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
