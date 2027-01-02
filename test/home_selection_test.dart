import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_decorator/features/home/presentation/home_screen.dart';
import 'package:smart_decorator/shared/models/ai_model.dart';
import 'package:smart_decorator/shared/providers/app_state_provider.dart';

void main() {
  late AppStateNotifier state;

  Future<void> pumpHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    state = AppStateNotifier();
    await tester.pumpWidget(ProviderScope(
      overrides: [appStateProvider.overrideWith((ref) => state)],
      child: const MaterialApp(home: HomeScreen()),
    ));
    await tester.pumpAndSettle();
  }

  AppState current(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(HomeScreen))).read(appStateProvider);

  testWidgets('opens on a finished choice: bedroom, first style, its first color', (tester) async {
    await pumpHome(tester);
    expect(current(tester).selectedRoomType?.id, 'bedroom');
    expect(current(tester).selectedStyle?.id, 'japandi');
    expect(current(tester).selectedColorOption?.id, 'warm_oat_cream');
    expect(find.text('Warm Oat & Cream'), findsOneWidget);
  });

  testWidgets('offers OpenRouter (the default) and Gemini, nothing else', (tester) async {
    expect(AiModel.all.map((m) => m.providerValue), ['openrouter', 'gemini']);
    await pumpHome(tester);
    expect(current(tester).selectedAiModel, AiModel.muse);

    await tester.tap(find.text('Muse Image'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gemini 3.1 Flash Image'));
    await tester.pumpAndSettle();
    expect(current(tester).selectedAiModel, AiModel.gemini);
  });

  testWidgets('every room type has a photo for every style', (tester) async {
    for (final room in ['bedroom', 'living_room', 'dining_room', 'kitchen', 'home_office']) {
      for (final style in ['japandi', 'industrial_loft', 'modern_luxury']) {
        expect(File('assets/images/room_${room}_$style.jpg').existsSync(), isTrue, reason: '$room $style');
      }
    }
  });

  testWidgets('swiping picks the next style and its first color', (tester) async {
    await pumpHome(tester);
    await tester.fling(find.byType(PageView), const Offset(-300, 0), 1000);
    await tester.pumpAndSettle();
    expect(current(tester).selectedStyle?.id, 'industrial_loft');
    expect(current(tester).selectedColorOption?.id, 'raw_concrete_matte_black');
  });

  testWidgets('tapping a style card picks it and shows its room', (tester) async {
    await pumpHome(tester);
    double page() => tester.widget<PageView>(find.byType(PageView)).controller!.page!;

    // Two along: the style passed on the way must not end up picked.
    await tester.tap(find.bySemanticsLabel('Modern Luxury'));
    await tester.pumpAndSettle();
    expect(current(tester).selectedStyle?.id, 'modern_luxury');
    expect(page(), 2);

    // Changing one's mind halfway lands on the last tap.
    await tester.tap(find.bySemanticsLabel('Japandi'));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.bySemanticsLabel('Industrial / Loft'));
    await tester.pumpAndSettle();
    expect(current(tester).selectedStyle?.id, 'industrial_loft');
    expect(page(), 1);

    // Swiping still works afterwards.
    await tester.fling(find.byType(PageView), const Offset(300, 0), 1000);
    await tester.pumpAndSettle();
    expect(current(tester).selectedStyle?.id, 'japandi');
  });

  testWidgets('only the picked color is named', (tester) async {
    await pumpHome(tester);
    await tester.tap(find.byTooltip('Muted Sage Green'));
    await tester.pumpAndSettle();
    expect(current(tester).selectedColorOption?.id, 'muted_sage_green');
    expect(find.text('Muted Sage Green'), findsOneWidget);
    expect(find.text('Warm Oat & Cream'), findsNothing);
  });

  testWidgets('Generate without a photo says what is missing', (tester) async {
    await pumpHome(tester);
    await tester.tap(find.text('Generate Design'));
    await tester.pump();
    expect(find.textContaining('Please select room type'), findsOneWidget);
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('changing style or removing the photo keeps the room scan', (tester) async {
    await pumpHome(tester);
    state
      ..setScanSpatialData({'cornerCount': 4})
      ..setScanCompleted()
      ..setUploadedImage(File('assets/images/room_bedroom_empty.jpg'));
    await tester.pumpAndSettle();

    await tester.fling(find.byType(PageView), const Offset(-300, 0), 1000);
    await tester.pumpAndSettle();
    expect(current(tester).scanCompleted, isTrue);
    expect(current(tester).scanSpatialData, {'cornerCount': 4});

    await tester.tap(find.byTooltip('Remove photo'));
    await tester.pumpAndSettle();
    expect(current(tester).uploadedImage, isNull);
    expect(current(tester).scanCompleted, isTrue);
    expect(current(tester).scanSpatialData, {'cornerCount': 4});
  });
}
