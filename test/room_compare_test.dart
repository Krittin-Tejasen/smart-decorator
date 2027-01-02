import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_decorator/core/widgets/room_reveal.dart';
import 'package:smart_decorator/features/results/widgets/room_results_view.dart';

void main() {
  const before = AssetImage('assets/images/room_bedroom_empty.jpg');
  const after = AssetImage('assets/images/room_bedroom_japandi.jpg');

  Future<void> pump(WidgetTester tester, {ImageProvider? original = before}) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: RoomResultsView(
        afterImage: after,
        beforeImage: original,
        furniture: const AsyncValue.data([]),
      ),
    ));
    await tester.pump();
  }

  double line(WidgetTester tester) => tester.widget<RoomReveal>(find.byType(RoomReveal)).position;

  testWidgets('dragging moves the line; Before and After go all the way', (tester) async {
    await pump(tester);
    final start = line(tester);

    await tester.dragFrom(const Offset(150, 300), const Offset(150, 0));
    await tester.pump();
    expect(line(tester), greaterThan(start + 0.2));

    await tester.tap(find.text('Before'));
    await tester.pumpAndSettle();
    expect(line(tester), 1);

    await tester.tap(find.text('After'));
    await tester.pumpAndSettle();
    expect(line(tester), 0);
  });

  testWidgets('the title and buttons sit at the top of the photo', (tester) async {
    await pump(tester);
    expect(tester.getCenter(find.text('Decorated Room')).dy, lessThan(60));
    expect(tester.getCenter(find.byIcon(Icons.ios_share_rounded)).dy, lessThan(60));
  });

  testWidgets('the whole room can be opened full screen and closed again', (tester) async {
    await pump(tester);
    await tester.tapAt(const Offset(300, 200));
    await tester.pumpAndSettle();
    final photo = tester.widget<Image>(
      find.descendant(of: find.byType(InteractiveViewer), matching: find.byType(Image)),
    );
    expect(photo.image, after);
    expect(photo.fit, BoxFit.contain);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
  });

  testWidgets('a button opens the full image, with or without a Before photo', (tester) async {
    for (final original in [before, null]) {
      await pump(tester, original: original);
      await tester.tap(find.text('View full image'));
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('without the original photo there is nothing to compare', (tester) async {
    await pump(tester, original: null);
    expect(find.byType(RoomReveal), findsNothing);
    expect(find.text('Before'), findsNothing);
  });
}
