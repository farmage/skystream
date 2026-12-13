import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:skystream/shared/widgets/tv_logical_scale.dart';

/// A television reports about 960 dp of width whatever its panel is, so the
/// same layout that breathes on a laptop is drawn at twice the relative size
/// on a set. This hands the tree more logical pixels and paints the result
/// smaller, so a third more of everything fits on the screen.
///
/// What this replaces was `MediaQuery(devicePixelRatio: 1.0)`, which reads
/// like it clamps the density and does nothing of the sort: layout is in
/// logical pixels and that field is one widgets read, not one that resizes
/// anything. The first test here is the one that would have caught it.
///
/// Every panel size below is a real one. 960x540 is what an Android TV
/// reports - a 1080p set at density 2 and a 4K set at density 4 both land
/// there - and it is the case an earlier version of this file got backwards:
/// the guard skipped exactly the screen the widget exists for, so on a set it
/// did nothing at all.
void main() {
  /// The logical size the subtree is handed, and the box it fills.
  ({Size size, Rect rect}) measure(WidgetTester tester) => (
    size: MediaQuery.sizeOf(tester.element(find.byKey(const Key('body')))),
    rect: tester.getRect(find.byKey(const Key('body'))),
  );

  Future<void> pump(
    WidgetTester tester, {
    required Size panel,
    required bool enabled,
    double logicalWidth = kTvLogicalWidth,
  }) async {
    tester.view.physicalSize = panel;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: TvLogicalScale(
          enabled: enabled,
          logicalWidth: logicalWidth,
          child: const SizedBox.expand(
            child: ColoredBox(color: Color(0xFF000000), key: Key('body')),
          ),
        ),
      ),
    );
  }

  testWidgets('a television is handed the logical width it asks for', (
    tester,
  ) async {
    // 960 dp of panel, laid out as 1280: a third more room than the set
    // reports, which is the whole point.
    await pump(tester, panel: const Size(960, 540), enabled: true);

    final measured = measure(tester);
    expect(measured.size.width, kTvLogicalWidth);
    expect(
      measured.size.height,
      540 / (960 / kTvLogicalWidth),
      reason: 'the aspect ratio is the panel\'s; only the scale changed',
    );
  });

  testWidgets('and every physical pixel is still covered', (tester) async {
    // The other half of the contract: more room to lay out in must not mean
    // a letterbox. The subtree is scaled to fill the panel exactly.
    await pump(tester, panel: const Size(960, 540), enabled: true);

    expect(measure(tester).rect, const Rect.fromLTWH(0, 0, 960, 540));
  });

  testWidgets('a pointer lands where it looks like it landed', (tester) async {
    // A Transform that did not carry its hit testing would be worse than the
    // problem it solves: every tap and every D-pad focus rect would be out by
    // the scale factor.
    Offset? tapped;
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: TvLogicalScale(
          enabled: true,
          child: Builder(
            builder: (context) => GestureDetector(
              onTapDown: (d) => tapped = d.localPosition,
              child: const SizedBox.expand(
                child: ColoredBox(color: Color(0xFF000000)),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tapAt(const Offset(480, 270));
    await tester.pump();

    // Half the panel is half the logical box, whatever the scale between them.
    expect(tapped!.dx, closeTo(kTvLogicalWidth / 2, 0.5));
  });

  testWidgets('every inset travels with the size', (tester) async {
    // A safe-area padding left at the panel's scale would reserve three times
    // the band it means once the subtree is scaled back up.
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MediaQuery(
        data: MediaQueryData(
          size: Size(960, 540),
          padding: EdgeInsets.only(top: 48),
          viewPadding: EdgeInsets.only(top: 48),
        ),
        child: MaterialApp(
          home: TvLogicalScale(
            enabled: true,
            child: SizedBox.expand(
              child: ColoredBox(color: Color(0xFF000000), key: Key('body')),
            ),
          ),
        ),
      ),
    );

    const scale = 960 / kTvLogicalWidth;
    expect(
      MediaQuery.paddingOf(tester.element(find.byKey(const Key('body')))).top,
      closeTo(48 / scale, 0.01),
    );
  });

  testWidgets('a device that is not a television is untouched', (tester) async {
    await pump(tester, panel: const Size(960, 540), enabled: false);

    final measured = measure(tester);
    expect(measured.size.width, 960, reason: 'no MediaQuery of its own');
    expect(find.byType(FittedBox), findsNothing);
  });

  testWidgets('a panel that already has the room is left alone', (tester) async {
    // Above the target the subtree would have to be magnified to reach it,
    // which would make a large display worse to satisfy a rule written for
    // televisions.
    await pump(tester, panel: const Size(1920, 1080), enabled: true);

    expect(measure(tester).size.width, 1920);
    expect(find.byType(FittedBox), findsNothing);
  });

  testWidgets('a zero-width view does not divide by it', (tester) async {
    // One frame on some embedders, and an infinite canvas if taken at face
    // value.
    await pump(tester, panel: const Size(0, 0), enabled: true);

    expect(tester.takeException(), isNull);
  });

  testWidgets('steps aside when /player is pushed and re-engages on pop', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const SizedBox.expand(
            child: ColoredBox(color: Color(0xFF000000), key: Key('home')),
          ),
        ),
        GoRoute(
          path: '/player',
          builder: (_, _) => const SizedBox.expand(
            child: ColoredBox(color: Color(0xFF111111), key: Key('player')),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        builder: (context, child) => TvLogicalScale(
          enabled: true,
          router: router,
          child: child!,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      MediaQuery.sizeOf(tester.element(find.byKey(const Key('home')))).width,
      kTvLogicalWidth,
    );
    expect(find.byType(FittedBox), findsOneWidget);

    router.push('/player');
    await tester.pumpAndSettle();

    expect(
      MediaQuery.sizeOf(tester.element(find.byKey(const Key('player')))).width,
      960,
      reason: 'player must lay out at native panel resolution (no 1440p overscale)',
    );
    expect(find.byType(FittedBox), findsNothing);

    router.pop();
    await tester.pumpAndSettle();

    expect(
      MediaQuery.sizeOf(tester.element(find.byKey(const Key('home')))).width,
      kTvLogicalWidth,
    );
    expect(find.byType(FittedBox), findsOneWidget);
  });

  testWidgets('does not remount routes or re-open /player on Navigator.pop', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    var homeInits = 0;
    var playerInits = 0;

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => _InitCounter(
            key: const Key('home'),
            onInit: () => homeInits++,
          ),
        ),
        GoRoute(
          path: '/player',
          builder: (_, _) => _InitCounter(
            key: const Key('player'),
            onInit: () => playerInits++,
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        builder: (context, child) => TvLogicalScale(
          enabled: true,
          router: router,
          child: child!,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(homeInits, 1);
    expect(playerInits, 0);

    router.push('/player');
    await tester.pumpAndSettle();

    expect(homeInits, 1, reason: 'pushing /player must not remount home');
    expect(playerInits, 1, reason: '/player must initialize exactly once');

    Navigator.of(tester.element(find.byKey(const Key('player')))).pop();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('player')), findsNothing);
    expect(find.byKey(const Key('home')), findsOneWidget);
    expect(homeInits, 1, reason: 'popping /player must not remount home');
    expect(playerInits, 1, reason: 'popping /player must not re-open /player');
  });
}

class _InitCounter extends StatefulWidget {
  const _InitCounter({required this.onInit, super.key});

  final VoidCallback onInit;

  @override
  State<_InitCounter> createState() => _InitCounterState();
}

class _InitCounterState extends State<_InitCounter> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
