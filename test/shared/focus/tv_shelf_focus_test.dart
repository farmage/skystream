import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/shared/focus/tv_shelf_focus.dart';
import 'package:skystream/shared/widgets/cards_wrapper.dart';

void main() {
  testWidgets('a clipped shelf scrolls into view without jumping first', (
    tester,
  ) async {
    final vertical = ScrollController();
    final rows = List.generate(2, (_) => ScrollController());
    final cards = List.generate(2, (_) => FocusNode());
    addTearDown(() {
      vertical.dispose();
      for (final row in rows) {
        row.dispose();
      }
      for (final card in cards) {
        card.dispose();
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Focus(
            canRequestFocus: false,
            onKeyEvent: TvShelfFocus.handleVerticalKey,
            child: SingleChildScrollView(
              controller: vertical,
              child: Column(
                children: [
                  const SizedBox(height: 80),
                  for (var index = 0; index < cards.length; index++)
                    TvShelfFocus(
                      firstCard: cards[index],
                      scrollController: rows[index],
                      child: SizedBox(
                        height: 330,
                        child: ListView(
                          controller: rows[index],
                          scrollDirection: Axis.horizontal,
                          children: [
                            CardsWrapper(
                              focusNode: cards[index],
                              onTap: () {},
                              child: const SizedBox(width: 150),
                            ),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 500),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    cards.first.requestFocus();
    await tester.pumpAndSettle();
    final start = vertical.offset;

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(cards.last.hasPrimaryFocus, isTrue);
    expect(vertical.offset, start);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 190));
    final midway = vertical.offset;
    await tester.pumpAndSettle();
    expect(midway, greaterThan(start));
    expect(vertical.offset, greaterThan(midway));
  });

  testWidgets('vertical navigation enters each shelf at its first card', (
    tester,
  ) async {
    final rows = List.generate(2, (_) => List.generate(3, (_) => FocusNode()));
    final scroll = List.generate(2, (_) => ScrollController());
    addTearDown(() {
      for (final node in rows.expand((row) => row)) {
        node.dispose();
      }
      for (final controller in scroll) {
        controller.dispose();
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Focus(
          canRequestFocus: false,
          onKeyEvent: TvShelfFocus.handleVerticalKey,
          child: Column(
            children: [
              for (var index = 0; index < rows.length; index++)
                TvShelfFocus(
                  firstCard: rows[index].first,
                  scrollController: scroll[index],
                  child: Row(
                    children: [
                      for (final node in rows[index])
                        TextButton(
                          focusNode: node,
                          onPressed: () {},
                          child: const Text('Card'),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    rows.first.last.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(rows.last.first.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(rows.last[1].hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(rows.first.first.hasPrimaryFocus, isTrue);
  });
}
