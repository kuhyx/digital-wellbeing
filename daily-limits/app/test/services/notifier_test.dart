import 'package:daily_limits/model/status.dart';
import 'package:daily_limits/services/local_cache.dart';
import 'package:daily_limits/services/notifier.dart';
import 'package:daily_limits/services/requests.dart';
import 'package:daily_limits/ui/earner_icons.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PluginLog log;
  late PlatformKnobs knobs;

  setUp(() {
    knobs = PlatformKnobs();
    log = installPlatformFakes(tempDir(), knobs: knobs);
  });

  DailyStatus status({
    DateTime? published,
    String? applied,
    String? date,
    int? used,
  }) {
    final now = published ?? DateTime.now();
    return DailyStatus.parse(
      statusJson(published: now, applied: applied, date: date, used: used),
    );
  }

  test('initNotifications initialises the plugin only once', () async {
    await initNotifications();
    await initNotifications();
    // The plugin may already be initialised by an earlier test in this file.
    expect(log.named('initialize').length, lessThanOrEqualTo(1));
  });

  test('requestNotificationPermission reports the platform answer', () async {
    expect(await requestNotificationPermission(), isTrue);
    knobs.permission = null;
    expect(await requestNotificationPermission(), isFalse);
  });

  group('scheduleShutdownWarnings', () {
    Object? scheduleMode(PluginLog log) {
      final args = log.named('zonedSchedule').first.arguments as Map;
      return (args['platformSpecifics'] as Map)['scheduleMode'];
    }

    // Noon tomorrow: near midnight "now + 60 min" is the next day, and the
    // plugin refuses a time in the past.
    final today = DateTime.now();
    final noon = DateTime(today.year, today.month, today.day + 1, 12);

    String inMinutes(int m) => hhmm(noon.add(Duration(minutes: m)));

    Future<void> schedule(int minutes) => scheduleShutdownWarnings(
      status(published: noon, applied: inMinutes(minutes)),
      at: noon,
    );

    test('schedules both warnings, exact when allowed', () async {
      await schedule(60);
      expect(log.named('cancel'), hasLength(2));
      final at = inMinutes(60);
      expect(log.titles('zonedSchedule'), [
        '$kShutdownIcon $at',
        '$kShutdownIcon $at',
      ]);
      expect(log.bodies('zonedSchedule'), ['⏳ 30m', '⏳ 10m']);
      final mode = scheduleMode(log);
      expect(mode, 'exactAllowWhileIdle');
    });

    test('falls back to inexact alarms without the permission', () async {
      knobs.exactAlarms = false;
      await schedule(60);
      final mode = scheduleMode(log);
      expect(mode, 'inexactAllowWhileIdle');
    });

    test('skips a warning whose time has passed', () async {
      await schedule(20);
      expect(log.bodies('zonedSchedule'), ['⏳ 10m']);
    });

    test(
      'only cancels for no status, another day or no applied time',
      () async {
        await scheduleShutdownWarnings(null);
        await scheduleShutdownWarnings(status(date: '2000-01-01'));
        await scheduleShutdownWarnings(status(applied: 'none'));
        expect(log.named('zonedSchedule'), isEmpty);
        expect(log.named('cancel'), hasLength(6));
      },
    );
  });

  group('maybeNotifyGaming', () {
    test('fires once per gaming day at 10 minutes left', () async {
      final cache = LocalCache();
      final s = status(used: 290);
      await maybeNotifyGaming(s, cache);
      await maybeNotifyGaming(s, cache);
      expect(log.titles('show'), ['🎮 10m']);
      expect(log.bodies('show'), ['/5h00 · ${s.gamingDay}']);
      expect(cache.gamingNotifiedDay, s.gamingDay);
    });

    test('stays silent once the budget is gone', () async {
      final off = DailyStatus.parse(
        statusJson(published: DateTime.now(), used: 300, gamingEnforced: false),
      );
      await maybeNotifyGaming(off, LocalCache());
      expect(log.named('show'), isEmpty);
    });

    test('shows 0m at zero', () async {
      await maybeNotifyGaming(status(used: 300), LocalCache());
      expect(log.titles('show'), ['🎮 0m']);
    });

    test('stays quiet with time left, unknown use or a stale status', () async {
      final cache = LocalCache();
      await maybeNotifyGaming(status(used: 100), cache);
      await maybeNotifyGaming(status(), cache); // use unknown
      await maybeNotifyGaming(
        status(
          used: 299,
          published: DateTime.now().subtract(const Duration(hours: 1)),
        ),
        cache,
      );
      expect(log.named('show'), isEmpty);
      expect(cache.gamingNotifiedDay, isNull);
    });
  });

  group('notifyRestDayResult', () {
    SentRequest restDay(RequestResult? result) => SentRequest(
      id: 'r',
      kind: RequestKind.restDay,
      date: '2026-10-10',
      createdAt: DateTime.now(),
      result: result,
    );

    test('titles the verdict', () async {
      await notifyRestDayResult(
        restDay(const RequestResult(ok: true, message: 'declared')),
      );
      await notifyRestDayResult(
        restDay(const RequestResult(ok: false, message: 'refused: past')),
      );
      expect(log.titles('show'), [
        '$kRestDayDeclared 2026-10-10',
        '$kRestDayRefused 2026-10-10',
      ]);
      expect(log.bodies('show'), ['', '']);
    });

    test('does nothing without an answer', () async {
      await notifyRestDayResult(restDay(null));
      expect(log.named('show'), isEmpty);
    });
  });

  test('showTestNotification posts the test notification', () async {
    await showTestNotification();
    expect(log.titles('show'), ['🔔']);
    expect(log.channelTexts('show'), [kAppName, '']);
  });
}
