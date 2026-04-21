// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

import 'package:blackjack_strategie/main.dart';

void main() {
  testWidgets('loads blackjack pro app and setup sheet', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const BlackjackProApp());
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Blackjack Pro - Live Table'), findsWidgets);
    expect(find.text('Configurer la session'), findsOneWidget);
    expect(find.text('Démarrer'), findsOneWidget);
  });

  testWidgets('compact play layout renders without overflow exceptions', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const BlackjackProApp());
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Démarrer'), findsOneWidget);
    await tester.ensureVisible(find.text('Démarrer'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Démarrer'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Blackjack Pro - Live Table'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
