/// Tests for [restoreSyncLogin] with injected fakes.
library;

import 'package:crdt_sync_flutter/crdt_sync_flutter.dart';
import 'package:daily_limits/services/sync_login_restore.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeStore implements AskedFlagStore {
  bool _value = false;
  bool _getCalled = false;
  bool _setCalled = false;

  @override
  Future<bool> get() async {
    _getCalled = true;
    return _value;
  }

  @override
  Future<void> set() async {
    _setCalled = true;
    _value = true;
  }

  bool get getCalled => _getCalled;
  bool get setCalled => _setCalled;
  bool get value => _value;

  void reset() {
    _value = false;
    _getCalled = false;
    _setCalled = false;
  }
}

/// Runs [restoreSyncLogin] with fakes; returns the call log.
Future<List<String>> _run({
  required List<LoginMirrorResult> mirrorResults,
  required List<bool> access, // successive hasAccess answers (last repeats)
  required _FakeStore store,
  bool isAndroid = true,
  Exception? mirrorThrows,
}) async {
  final log = <String>[];
  var m = 0;
  var a = 0;
  await restoreSyncLogin(
    mirror: () async {
      log.add('mirror');
      if (mirrorThrows != null) throw mirrorThrows;
      return mirrorResults[m < mirrorResults.length ? m++ : m - 1];
    },
    hasAccess: () async {
      log.add('has');
      return access[a < access.length ? a++ : a - 1];
    },
    requestAccess: () async => log.add('request'),
    askedFlagStore: () async => store,
    isAndroid: isAndroid,
    pollInterval: const Duration(milliseconds: 1),
    pollLimit: const Duration(milliseconds: 5),
  );
  return log;
}

void main() {
  group('restoreSyncLogin', () {
    test('access already held -> mirror only, never asks', () async {
      final store = _FakeStore();
      final log = await _run(
        mirrorResults: [LoginMirrorResult.restored],
        access: [true],
        store: store,
      );
      expect(log, ['mirror', 'has']);
      expect(store.getCalled, false);
    });

    test(
      'no access, first time (mirror says synced) -> asks, re-reads on grant',
      () async {
        final store = _FakeStore();
        final log = await _run(
          mirrorResults: [LoginMirrorResult.synced, LoginMirrorResult.restored],
          access: [false, false, false, true],
          store: store,
        );
        expect(log.where((e) => e == 'request').length, 1);
        expect(log.last, 'mirror');
        expect(log.where((e) => e == 'mirror').length, 2);
        expect(store.setCalled, true);
      },
    );

    test('no access, mirror unavailable -> asks once', () async {
      final store = _FakeStore();
      final log = await _run(
        mirrorResults: [LoginMirrorResult.unavailable],
        access: [false, false, true],
        store: store,
      );
      expect(log.where((e) => e == 'request').length, 1);
      expect(store.setCalled, true);
    });

    test('already asked on this install -> does not ask again', () async {
      final store = _FakeStore().._value = true;
      final log = await _run(
        mirrorResults: [LoginMirrorResult.unavailable],
        access: [false],
        store: store,
      );
      expect(log, ['mirror', 'has']);
      expect(store.setCalled, false);
    });

    test('declined -> asks, polls, gives up without a second mirror', () async {
      final store = _FakeStore();
      final log = await _run(
        mirrorResults: [LoginMirrorResult.unavailable],
        access: [false],
        store: store,
      );
      expect(log.where((e) => e == 'request').length, 1);
      expect(log.where((e) => e == 'mirror').length, 1);
    });

    test('mirror disabled -> nothing else', () async {
      final store = _FakeStore();
      final log = await _run(
        mirrorResults: [LoginMirrorResult.disabled],
        access: [false],
        store: store,
      );
      expect(log, ['mirror']);
    });

    test('non-Android -> nothing called', () async {
      final store = _FakeStore();
      final log = await _run(
        mirrorResults: [LoginMirrorResult.synced],
        access: [false],
        store: store,
        isAndroid: false,
      );
      expect(log, isEmpty);
    });

    test('mirror throwing -> swallowed', () async {
      final store = _FakeStore();
      final log = await _run(
        mirrorResults: [LoginMirrorResult.synced],
        access: [false],
        store: store,
        mirrorThrows: Exception('boom'),
      );
      expect(log, ['mirror']);
    });
  });
}
