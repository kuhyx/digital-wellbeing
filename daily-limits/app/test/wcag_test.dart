// Every screen, sheet and dialog holds WCAG 2.2 AAA.

import 'dart:async';

import 'package:crdt_sync_flutter/testing/fake_secure_storage.dart';
import 'package:daily_limits/model/status.dart';
import 'package:daily_limits/screens/actions_card.dart';
import 'package:daily_limits/screens/home_sheets.dart';
import 'package:daily_limits/screens/home_screen.dart';
import 'package:daily_limits/screens/settings_screen.dart';
import 'package:daily_limits/screens/status_view.dart';
import 'package:daily_limits/services/local_cache.dart';
import 'package:daily_limits/services/requests.dart';
import 'package:daily_limits/services/sync_once.dart';
import 'package:design_system/design_system.dart';
import 'package:design_system/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_controller.dart';
import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.now();

  setUp(() {
    installFakeSecureStorage();
    installPlatformFakes(tempDir());
  });

  Future<void> pump(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        darkTheme: buildDarkTheme(),
        home: home,
      ),
    );
  }

  final unknownEarners = [
    {
      'name': 'anki',
      'label': 'anki',
      'status': 'unknown',
      'shutdown_minutes': 30,
      'gaming_minutes': 30,
    },
  ];
  final unknownTodo = [
    {
      'name': 'anki',
      'label': 'anki',
      'status': 'unknown',
      'shutdown_after': '21:30',
    },
  ];

  final statuses = <String, String>{
    'online': statusJson(published: now),
    'offline': statusJson(published: now.subtract(const Duration(hours: 3))),
    'unknowns': statusJson(
      published: now,
      applied: null,
      resolved: null,
      floor: null,
      ceiling: null,
      used: null,
      gamingDay: '2026-01-01',
      earners: unknownEarners,
      todo: unknownTodo,
    ),
    'no earners': statusJson(published: now, earners: const [], todo: const []),
  };

  for (final MapEntry(:key, :value) in statuses.entries) {
    testWidgets('StatusView $key holds WCAG AAA', (tester) async {
      final status = DailyStatus.parse(value);
      await pump(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            child: StatusView(status: status, now: now),
          ),
        ),
      );
      await expectWcagAaa(tester);
    });
  }

  SentRequest request(
    RequestKind kind, {
    RequestResult? result,
    bool timedOut = false,
  }) => SentRequest(
    id: 'id-${kind.wire}',
    kind: kind,
    date: kind == RequestKind.restDay ? '2026-10-10' : null,
    createdAt: now,
    result: result,
    timedOut: timedOut,
  );

  final requestSets = <String, List<SentRequest>>{
    'pending': [request(RequestKind.refresh), request(RequestKind.restDay)],
    'timed out': [
      request(RequestKind.refresh, timedOut: true),
      request(RequestKind.restDay, timedOut: true),
    ],
    'answered': [
      request(
        RequestKind.refresh,
        result: const RequestResult(ok: true, message: 'refreshed'),
      ),
      request(
        RequestKind.restDay,
        result: const RequestResult(ok: false, message: 'refused: past'),
      ),
    ],
  };

  for (final MapEntry(:key, :value) in requestSets.entries) {
    testWidgets('ActionsCard $key holds WCAG AAA', (tester) async {
      final controller = FakeController(
        emptyOutcome(requests: value),
        actionError: 'Could not send the request: boom',
      );
      await pump(
        tester,
        Scaffold(body: ActionsCard(controller: controller, signedIn: true)),
      );
      await expectWcagAaa(tester);
    });
  }

  final outcomes = <String, SyncOutcome>{
    'signed out': emptyOutcome(signedIn: false),
    'empty': emptyOutcome(),
    'unreadable': emptyOutcome(parseError: 'Unreadable status from the PC'),
    'status and error': SyncOutcome(
      signedIn: true,
      status: DailyStatus.parse(statusJson(published: now)),
      cache: LocalCache(
        lastError: 'Could not reach Firebase: boom',
        fetchedAt: now,
      ),
    ),
  };

  for (final MapEntry(:key, :value) in outcomes.entries) {
    testWidgets('HomeScreen $key holds WCAG AAA', (tester) async {
      await pump(tester, HomeScreen(controller: FakeController(value)));
      await expectWcagAaa(tester);
    });
  }

  testWidgets('SettingsScreen holds WCAG AAA', (tester) async {
    await pump(tester, const SettingsScreen());
    await expectWcagAaa(tester);
  });

  testWidgets('the home sheets and the date picker hold WCAG AAA', (
    tester,
  ) async {
    final controller = FakeController(
      SyncOutcome(
        signedIn: true,
        status: DailyStatus.parse(statusJson(published: now)),
        cache: LocalCache(),
      ),
    );
    await pump(tester, HomeScreen(controller: controller));
    for (final sheet in HomeSheet.values) {
      unawaited(
        showHomeSheet(
          tester.element(find.byType(HomeScreen)),
          controller,
          sheet,
        ),
      );
      await tester.pumpAndSettle();
      await expectWcagAaa(tester);
      if (sheet == HomeSheet.ask) {
        await tester.tap(find.byKey(const Key('action-rest')));
        await tester.pumpAndSettle();
        await expectWcagAaa(tester);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
  });
}
