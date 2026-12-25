// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trueface_liveness/trueface_liveness.dart';

import 'package:trueface_liveness_example/main.dart';

void main() {
  testWidgets('Verify Liveness Example App loads', (WidgetTester tester) async {
    // Build our app and trigger a frame.
    await tester.pumpWidget(const MyApp());

    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.text('Create Session & Start Check'), findsOneWidget);
  });

  testWidgets('New challenges are requested only when switched on', (
    WidgetTester tester,
  ) async {
    final bodies = <Map<String, dynamic>>[];
    final client = MockClient((request) async {
      bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
      return http.Response('stop here', 500);
    });

    Future<void> tapOn(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await http.runWithClient(() async {
      await tester.pumpWidget(const MyApp());
      await tapOn(find.text('Create Session & Start Check'));
      await tapOn(find.text('Try new challenges'));
      await tapOn(find.text('Create Session & Start Check'));
    }, () => client);

    expect(bodies, hasLength(2));
    expect(bodies.first.containsKey('allowedChallenges'), isFalse);
    expect(bodies.last['allowedChallenges'], [
      'lookUp',
      'lookDown',
      'moveCloser',
    ]);
  });

  testWidgets('Local mode draws from the new challenges when switched on', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MyApp());
    await tester.tap(find.text('Local Mode'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Try new challenges'));
    await tester.tap(find.text('Try new challenges'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(FilledButton));
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    final screen = tester.widget<LivenessScreen>(find.byType(LivenessScreen));
    expect(screen.config.challengePool, [
      LivenessChallenge.lookUp,
      LivenessChallenge.lookDown,
      LivenessChallenge.moveCloser,
    ]);
  });
}
