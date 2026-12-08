/// A copy of the cache on shared storage, which an uninstall does not wipe.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Directory on shared storage that holds the backup; tests override it.
// A phone-slot build (SYNC_NAMESPACE set) gets its own directory so it never
// touches the production backup.
const String _namespace = String.fromEnvironment('SYNC_NAMESPACE');
String cacheBackupDir = _namespace.isEmpty
    ? '/sdcard/DailyLimits'
    : '/sdcard/DailyLimits-${_namespace.replaceAll('/', '-')}';

const MethodChannel _storage = MethodChannel('daily_limits/storage');

File get _backupFile => File('$cacheBackupDir/backup.json');

/// Writes [json] atomically (tmp + rename). Never throws: returns false
/// when the write failed (no permission, no /sdcard).
Future<bool> writeCacheBackup(Map<String, Object?> json) async {
  try {
    await Directory(cacheBackupDir).create(recursive: true);
    final tmp = File('${_backupFile.path}.tmp');
    await tmp.writeAsString(jsonEncode(json), flush: true);
    await tmp.rename(_backupFile.path);
    return true;
  } on Object {
    return false;
  }
}

/// The backed-up map, or null when there is none or it is unreadable.
Future<Map<String, dynamic>?> readCacheBackup() async {
  try {
    final file = _backupFile;
    if (!file.existsSync()) return null;
    return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  } on Object {
    return null;
  }
}

/// Whether the app may write the backup (all-files access on Android 11+).
Future<bool> hasBackupPermission() async {
  try {
    return await _storage.invokeMethod<bool>('granted') ?? false;
  } on Object {
    return false;
  }
}

/// Opens the system screen that grants all-files access.
Future<void> requestBackupPermission() async {
  try {
    await _storage.invokeMethod<void>('request');
  } on Object {
    // No platform side (tests, desktop): nothing to ask for.
  }
}

/// Asks for all-files access once per install, on the first launch, so the
/// backup can be read and written before any cache save happens.
///
/// The "already asked" marker lives in the app's own storage, which an
/// uninstall wipes, so every fresh install asks again. Declining is not
/// nagged: the Settings tile stays available.
Future<void> askBackupPermissionOnFirstLaunch() async {
  if (await hasBackupPermission()) return;
  final dir = await getApplicationSupportDirectory();
  final marker = File('${dir.path}/backup_permission_asked');
  if (marker.existsSync()) return;
  await marker.writeAsString('1', flush: true);
  await requestBackupPermission();
}
