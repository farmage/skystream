import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/shared/widgets/tv_top_scroll_guard.dart';

void main() {
  testWidgets('scrolls back to offset 0 when pressing Up on topmost focusable', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final topButtonFocus = FocusNode();
    addTearDown(topButtonFocus.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TvTopScrollGuard(
            controller: controller,
            builder: (context, sc) => SingleChildScrollView(
              controller: sc,
              child: Column(
                children: [
                  // Non-focusable header (title / banner / bio).
                  const SizedBox(height: 400),
                  ElevatedButton(
                    focusNode: topButtonFocus,
                    onPressed: () {},
                    child: const Text('Top action'),
                  ),
                  const SizedBox(height: 1200),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    // Simulate having scrolled down, then returned focus to the topmost button.
    controller.jumpTo(350);
    topButtonFocus.requestFocus();
    await tester.pump();
    expect(controller.offset, 350);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();

    expect(controller.offset, 0.0);
  });

  testWidgets('does not hijack Up when another focusable widget is above', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final firstFocus = FocusNode();
    final secondFocus = FocusNode();
    addTearDown(firstFocus.dispose);
    addTearDown(secondFocus.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TvTopScrollGuard(
            controller: controller,
            builder: (context, sc) => SingleChildScrollView(
              controller: sc,
              child: Column(
                children: [
                  const SizedBox(height: 300),
                  ElevatedButton(
                    focusNode: firstFocus,
                    onPressed: () {},
                    child: const Text('First'),
                  ),
                  const SizedBox(height: 40),
                  ElevatedButton(
                    focusNode: secondFocus,
                    onPressed: () {},
                    child: const Text('Second'),
                  ),
                  const SizedBox(height: 1200),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    controller.jumpTo(250);
    secondFocus.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();

    expect(firstFocus.hasFocus, isTrue);
  });
}
