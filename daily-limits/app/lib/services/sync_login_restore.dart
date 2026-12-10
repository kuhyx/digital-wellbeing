/// Restores the CRDT sync login from the shared-storage mirror (survives
/// uninstall).
///
/// On Android the mirror is the library's `kuhy-sync/login.json` in shared
/// storage and needs all-files access (MANAGE_EXTERNAL_STORAGE), the same grant
/// the cache backup uses. A fresh install does not hold it, and without it the
/// library cannot tell "no file" from "file unreadable" (it reports `synced`,
/// not `unavailable`), so the access itself is checked here rather than the
/// mirror result.
library;

import 'dart:async';
import 'dart:io';

import 'package:crdt_sync_flutter/crdt_sync_flutter.dart'
    show LoginMirrorResult, syncLoginMirror;
import 'package:daily_limits/services/cache_backup.dart';
import 'package:path_provider/path_provider.dart';

/// A store holding the single "already asked for all-files access" flag.
///
/// It is the same marker file the backup prompt uses (one grant, one ask per
/// install), in the app's own storage, which an uninstall wipes.
class AskedFlagStore {
  /// Creates the store.
  const new(this._file);

  /// The backing file.
  final File _file;

  /// Returns whether the flag is set.
  Future<bool> get() async => _file.existsSync();

  /// Sets the flag.
  Future<void> set() => _file.writeAsString('1', flush: true);

  /// Creates a store in the app-support directory.
  static Future<AskedFlagStore> create() async {
    final dir = await getApplicationSupportDirectory();
    return AskedFlagStore(File('${dir.path}/backup_permission_asked'));
  }
}

/// Restores the sync login from the mirror.
///
/// - Calls [mirror]; with all-files access already held that is the restore.
/// - Without access, and only if we have not asked on this install, records
///   the ask, calls [requestAccess] (it opens the settings page and returns at
///   once), then polls [hasAccess] every [pollInterval] up to [pollLimit]
///   and calls [mirror] again once granted.
/// - No-op when [isAndroid] is false or the mirror is disabled.
/// - Never throws.
Future<void> restoreSyncLogin({
  Future<LoginMirrorResult> Function() mirror = syncLoginMirror,
  Future<bool> Function() hasAccess = hasBackupPermission,
  Future<void> Function() requestAccess = requestBackupPermission,
  Future<AskedFlagStore> Function() askedFlagStore = AskedFlagStore.create,
  bool? isAndroid,
  Duration pollInterval = const Duration(seconds: 1),
  Duration pollLimit = const Duration(minutes: 2),
}) async {
  if (!(isAndroid ?? Platform.isAndroid)) return;

  try {
    final result = await mirror();
    if (result == LoginMirrorResult.disabled) return;
    if (await hasAccess()) return;

    final store = await askedFlagStore();
    if (await store.get()) return;
    await store.set();

    await requestAccess();
    var waited = Duration.zero;
    while (waited < pollLimit) {
      await Future<void>.delayed(pollInterval);
      waited += pollInterval;
      if (await hasAccess()) {
        await mirror();
        return;
      }
    }
  } on Object {
    // Startup must never fail on the restore.
  }
}
