import 'dart:convert';
import 'dart:io';

import 'package:daily_limits/services/cache_backup.dart';
import 'package:daily_limits/services/local_cache.dart';
import 'package:daily_limits/services/requests.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

SentRequest _req(
  String id,
  DateTime at, {
  bool answered = false,
  bool timedOut = false,
}) => SentRequest(
  id: id,
  kind: RequestKind.refresh,
  createdAt: at,
  result: answered ? const RequestResult(ok: true, message: '') : null,
  timedOut: timedOut,
  sentAt: at,
);

String _json(SentRequest r) => jsonEncode(r.toJson());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() {
    dir = tempDir();
    installPlatformFakes(dir);
  });

  File cacheFile() => File('${dir.path}/daily_limits_cache.json');

  test('load is empty when there is no file yet', () async {
    final c = await LocalCache.load();
    expect(c.statusText, isNull);
    expect(c.fetchedAt, isNull);
    expect(c.requests, isEmpty);
  });

  test('load starts clean from a corrupt file', () async {
    cacheFile().writeAsStringSync('{not json');
    final c = await LocalCache.load();
    expect(c.requests, isEmpty);
  });

  test('save then load round-trips every field', () async {
    final now = DateTime.now();
    final fetched = DateTime.fromMillisecondsSinceEpoch(
      now.millisecondsSinceEpoch,
    );
    await LocalCache(
      statusText: '{}',
      fetchedAt: fetched,
      lastError: 'boom',
      requests: [_req('a', now)],
      gamingNotifiedDay: '2026-10-09',
    ).save();
    final c = await LocalCache.load();
    expect(c.statusText, '{}');
    expect(c.fetchedAt, fetched);
    expect(c.lastError, 'boom');
    expect(c.requests.single.id, 'a');
    expect(c.gamingNotifiedDay, '2026-10-09');
    expect(
      cacheFile().parent.listSync().where((f) => f.path.endsWith('.tmp')),
      isEmpty,
    );
  });

  test('saves at the same moment all succeed', () async {
    await Future.wait([
      for (var i = 0; i < 20; i++) LocalCache(statusText: '$i').save(),
    ]);
    expect((await LocalCache.load()).statusText, isNotNull);
  });

  test('save keeps a request another writer added meanwhile', () async {
    final now = DateTime.now();
    final stale = await LocalCache.load();
    await LocalCache(requests: [_req('theirs', now)]).save();
    stale.requests.add(_req('mine', now.add(const Duration(seconds: 1))));
    await stale.save();
    final c = await LocalCache.load();
    expect(c.requests.map((r) => r.id), ['theirs', 'mine']);
  });

  test('save prunes requests older than two days', () async {
    final now = DateTime.now();
    await LocalCache(
      requests: [
        _req('old', now.subtract(const Duration(days: 3))),
        _req('new', now),
      ],
    ).save();
    expect((await LocalCache.load()).requests.map((r) => r.id), ['new']);
  });

  group('mergeRequests', () {
    final at = DateTime(2026, 10, 9);

    test('a settled copy beats a pending one, whichever side has it', () {
      final pending = _req('x', at);
      final settled = _req('x', at, answered: true);
      expect(
        LocalCache.mergeRequests([settled], [pending]).single.isPending,
        isFalse,
      );
      expect(
        LocalCache.mergeRequests([pending], [settled]).single.isPending,
        isFalse,
      );
      expect(
        LocalCache.mergeRequests([pending], [pending]).single.isPending,
        isTrue,
      );
    });

    test('answered beats timed out beats pending, whichever side', () {
      final pending = _req('x', at);
      final timedOut = _req('x', at, timedOut: true);
      final answered = _req('x', at, answered: true);
      for (final (a, b, winner) in [
        (answered, timedOut, answered),
        (timedOut, answered, answered),
        (timedOut, pending, timedOut),
        (pending, timedOut, timedOut),
        (timedOut, timedOut, timedOut),
      ]) {
        expect(LocalCache.mergeRequests([a], [b]).single, same(winner));
      }
    });

    test('a sent copy beats a queued one, whichever side has it', () {
      final at = DateTime(2026, 10, 9);
      final queued = SentRequest(
        id: 'x',
        kind: RequestKind.refresh,
        createdAt: at,
        // sentAt: null → isQueued
      );
      final sent = _req('x', at);
      expect(
        LocalCache.mergeRequests([queued], [sent]).single.isQueued,
        isFalse,
      );
      expect(
        LocalCache.mergeRequests([sent], [queued]).single.isQueued,
        isFalse,
      );
    });

    test('on a tie the in-memory copy wins', () {
      final disk = _req('x', at, timedOut: true);
      final mine = _req('x', at, timedOut: true);
      expect(LocalCache.mergeRequests([disk], [mine]).single, same(mine));
    });

    test('sorts the union oldest first', () {
      final merged = LocalCache.mergeRequests(
        [_req('b', at.add(const Duration(minutes: 1)))],
        [_req('a', at)],
      );
      expect(merged.map((r) => r.id), ['a', 'b']);
    });
  });

  group('shared-storage backup', () {
    File backupFile() => File('$cacheBackupDir/backup.json');

    test('save mirrors the cache to the backup', () async {
      await LocalCache(requests: [_req('a', DateTime.now())]).save();
      expect(backupFile().readAsStringSync(), contains('"a"'));
    });

    test('a fresh install loads the history from the backup', () async {
      await LocalCache(requests: [_req('a', DateTime.now())]).save();
      cacheFile().deleteSync();
      final c = await LocalCache.load();
      expect(c.requests.map((r) => r.id), ['a']);
    });

    test('the first save after a reinstall keeps the backup', () async {
      final now = DateTime.now();
      await LocalCache(requests: [_req('old', now)]).save();
      cacheFile().deleteSync();
      await LocalCache(
        requests: [_req('new', now.add(const Duration(seconds: 1)))],
      ).save();
      final c = await LocalCache.load();
      expect(c.requests.map((r) => r.id), ['old', 'new']);
      expect(backupFile().readAsStringSync(), contains('"old"'));
    });

    test('a corrupt backup loads as empty', () async {
      Directory(cacheBackupDir).createSync(recursive: true);
      backupFile().writeAsStringSync('{not json');
      expect((await LocalCache.load()).requests, isEmpty);
    });

    test('a malformed backup loads as empty', () async {
      Directory(cacheBackupDir).createSync(recursive: true);
      backupFile().writeAsStringSync('{"requests": 5}');
      expect((await LocalCache.load()).requests, isEmpty);
    });

    test('an empty internal file written before access does not hide the '
        'backup', () async {
      await LocalCache(requests: [_req('old', DateTime.now())]).save();
      final saved = backupFile().readAsStringSync();
      // The reinstall: internal store is fresh and empty, backup is intact.
      cacheFile().writeAsStringSync('{"requests": []}');
      expect((await LocalCache.load()).requests.map((r) => r.id), ['old']);
      await LocalCache().save();
      expect(backupFile().readAsStringSync(), saved);
    });

    test('a malformed internal file still loads the backup', () async {
      await LocalCache(requests: [_req('old', DateTime.now())]).save();
      cacheFile().writeAsStringSync('{not json');
      expect((await LocalCache.load()).requests.map((r) => r.id), ['old']);
    });

    test('internal and backup requests are unioned', () async {
      final now = DateTime.now();
      await LocalCache(requests: [_req('b', now)]).save();
      cacheFile().writeAsStringSync('{"requests": [${_json(_req('a', now))}]}');
      expect((await LocalCache.load()).requests.map((r) => r.id).toSet(), {
        'a',
        'b',
      });
    });

    test('an unwritable backup does not break save', () async {
      final blocker = File('${dir.path}/x')..writeAsStringSync('');
      cacheBackupDir = '${blocker.path}/sub';
      expect(await writeCacheBackup({}), isFalse);
      await LocalCache(requests: [_req('a', DateTime.now())]).save();
      expect((await LocalCache.load()).requests.map((r) => r.id), ['a']);
    });
  });

  test('replaceRequest swaps only the matching id', () {
    final at = DateTime(2026, 10, 9);
    final c = LocalCache(requests: [_req('a', at), _req('b', at)])
      ..replaceRequest(_req('b', at, answered: true));
    expect(c.requests.first.isPending, isTrue);
    expect(c.requests.last.isPending, isFalse);
  });
}
