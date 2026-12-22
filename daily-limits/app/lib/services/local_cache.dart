/// The phone's own memory: the last status it saw, the requests it sent, and
/// which one-shot notifications already fired.
///
/// A JSON file rather than shared_preferences, because both the UI isolate
/// and the workmanager isolate read and write it, and a file is re-read fresh
/// on every [LocalCache.load] (shared_preferences caches per isolate). Writes
/// go through a temp file + rename so a reader never sees half a file.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:daily_limits/services/cache_backup.dart';
import 'package:daily_limits/services/requests.dart';
import 'package:path_provider/path_provider.dart';

/// Requests older than this are dropped from the cache entirely.
const Duration _keepRequestsFor = Duration(days: 2);

/// Everything the phone remembers between runs.
class LocalCache {
  /// Creates a cache snapshot.
  new({
    this.statusText,
    this.fetchedAt,
    this.lastError,
    List<SentRequest>? requests,
    this.gamingNotifiedDay,
  }) : requests = requests ?? <SentRequest>[];

  /// The raw text of the last status read from Firebase.
  String? statusText;

  /// When the phone last read the status successfully.
  DateTime? fetchedAt;

  /// Why the last read failed, or null when it succeeded.
  String? lastError;

  /// Requests this phone sent, newest last.
  List<SentRequest> requests;

  /// Gaming day the "10 min left" notification already fired for.
  String? gamingNotifiedDay;

  static Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/daily_limits_cache.json');
  }

  /// Reads the cache, or an empty one when there is none or it is unreadable.
  ///
  /// The copy on shared storage is merged in whenever it can be read, not
  /// only when the internal file is missing: after a reinstall the app first
  /// runs without all-files access and writes an (empty) internal file, and
  /// the backup must still come back once access is granted. Requests are
  /// unioned, so neither side can hide the other's history; every other
  /// field comes from the internal file, or from the backup when there is
  /// no internal file.
  static Future<LocalCache> load() async {
    final file = await _file();
    final internal = file.existsSync()
        ? _tryParse(
            () async =>
                jsonDecode(await file.readAsString()) as Map<String, dynamic>,
          )
        : Future<LocalCache?>.value();
    final backupMap = await readCacheBackup();
    final backup = backupMap == null ? null : _tryParseMap(backupMap);
    final mine = await internal;
    if (mine == null) return backup ?? LocalCache();
    if (backup != null) {
      mine.requests = mergeRequests(backup.requests, mine.requests);
    }
    return mine;
  }

  static Future<LocalCache?> _tryParse(
    Future<Map<String, dynamic>> Function() read,
  ) async {
    try {
      return _cacheFromJson(await read());
    } on Object {
      // A corrupt cache only loses display history; start clean.
      return null;
    }
  }

  static LocalCache? _tryParseMap(Map<String, dynamic> map) {
    try {
      return _cacheFromJson(map);
    } on Object {
      return null;
    }
  }

  /// Writes the cache atomically, pruning requests older than two days.
  ///
  /// Also mirrors the cache to the shared-storage backup. Requests are merged
  /// with what is on disk first. Two writers share this
  /// file -- a UI action and a sync pass in either isolate -- and each works
  /// on the snapshot it loaded, so a plain overwrite by a pass that started
  /// earlier would drop a request the other one just added.
  Future<void> save() async {
    final file = await _file();
    final onDisk = (await load()).requests;
    final cutoff = DateTime.now().subtract(_keepRequestsFor);
    requests = [
      for (final r in mergeRequests(onDisk, requests))
        if (r.createdAt.isAfter(cutoff)) r,
    ];
    final json = <String, Object?>{
      'status_text': statusText,
      'fetched_at': fetchedAt?.millisecondsSinceEpoch,
      'last_error': lastError,
      'requests': [for (final r in requests) r.toJson()],
      'gaming_notified_day': gamingNotifiedDay,
    };
    // A name of its own per save: with a shared one, the second of two writers
    // found its file already renamed away and failed.
    final tmp = File('${file.path}.${Random().nextInt(0x7fffffff)}.tmp');
    await tmp.writeAsString(jsonEncode(json), flush: true);
    await tmp.rename(file.path);
    await writeCacheBackup(json);
  }

  /// The union of [onDisk] and [mine] by id, oldest first.
  ///
  /// The phone never deletes a request (only pruning does), so a union loses
  /// nothing. For an id in both, the further-along copy wins -- answered (3)
  /// beats timed out (2) beats sent pending (1) beats queued (0) -- since a
  /// request only ever moves that way; on a tie, [mine] wins.
  static List<SentRequest> mergeRequests(
    List<SentRequest> onDisk,
    List<SentRequest> mine,
  ) {
    final byId = <String, SentRequest>{for (final r in onDisk) r.id: r};
    for (final r in mine) {
      final other = byId[r.id];
      if (other == null || _progress(r) >= _progress(other)) byId[r.id] = r;
    }
    return byId.values.toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  }

  /// How far [r] has got: 0 queued, 1 sent pending, 2 timed out, 3 answered.
  static int _progress(SentRequest r) => r.isAnswered
      ? 3
      : r.isQueued
      ? 0
      : r.timedOut
      ? 2
      : 1;

  /// Replaces the tracked request with the same id.
  void replaceRequest(SentRequest updated) {
    requests = [
      for (final r in requests)
        if (r.id == updated.id) updated else r,
    ];
  }
}

/// Builds a cache from its JSON map; throws when the map is malformed.
LocalCache _cacheFromJson(Map<String, dynamic> map) {
  final fetched = map['fetched_at'] as num?;
  return LocalCache(
    statusText: map['status_text'] as String?,
    fetchedAt: fetched == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(fetched.toInt()),
    lastError: map['last_error'] as String?,
    requests: [
      for (final r in map['requests'] as List? ?? const [])
        SentRequest.fromJson(r as Map<String, dynamic>),
    ],
    gamingNotifiedDay: map['gaming_notified_day'] as String?,
  );
}
