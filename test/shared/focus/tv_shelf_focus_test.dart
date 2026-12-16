import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/shared/focus/tv_shelf_focus.dart';

void main() {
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
