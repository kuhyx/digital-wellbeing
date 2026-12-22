/// The invented day the browser version shows, and its stand-in controller.
///
/// Nothing here is read from a PC: the numbers are made up, and what the
/// visitor ticks on the builder page is read back from the browser's storage.
library;

import 'dart:convert';

import 'package:daily_limits/model/status.dart';
import 'package:daily_limits/services/limits_controller.dart';
import 'package:daily_limits/services/local_cache.dart';
import 'package:daily_limits/services/requests.dart';
import 'package:daily_limits/services/sync_once.dart';

/// Storage key of the visitor's ticks, written by `web/builder/`.
const String kDayKey = 'demo_day';

/// Storage key of the requests the visitor sent from the app.
const String kRequestsKey = 'demo_requests';

/// Reads one stored string, or null.
typedef Read = String? Function(String key);

/// Stores one string.
typedef Write = void Function(String key, String value);

/// Invented earners: registry name, label, shutdown and gaming minutes.
const List<(String, String, int, int)> _earners = [
  ('workout', 'Workout', 45, 30),
  ('reading', 'Reading', 30, 15),
  ('leetcode', 'Coding practice', 30, 30),
  ('anki', 'Flashcards', 15, 15),
];

const int _floor = 21 * 60 + 30;
const int _ceiling = 23 * 60 + 30;

String _clock(int m) =>
    '${(m ~/ 60).toString().padLeft(2, '0')}:'
    '${(m % 60).toString().padLeft(2, '0')}';

/// The status JSON of the invented day at [now].
///
/// [dayJson] is `{"day": "YYYY-MM-DD", "done": [names], "used": minutes}`;
/// ticks of another day are ignored.
String demoStatus(DateTime now, String? dayJson, {bool restDay = false}) {
  var done = <String>{'reading'};
  var used = 40;
  try {
    final day = jsonDecode(dayJson ?? 'null');
    if (day is Map && day['day'] == isoDay(now)) {
      done = {...(day['done'] as List).cast<String>()};
      used = (day['used'] as num).round();
    }
  } on Object {
    // Unreadable ticks: show the default day.
  }
  var shutdown = _floor;
  var budget = 60;
  for (final (name, _, minutes, gaming) in _earners) {
    if (!restDay && !done.contains(name)) continue;
    shutdown += minutes;
    budget += gaming;
  }
  final applied = shutdown > _ceiling ? _ceiling : shutdown;
  return jsonEncode({
    'date': isoDay(now),
    'published_at': now.millisecondsSinceEpoch ~/ 1000,
    'shutdown': {
      'applied': _clock(applied),
      'resolved': _clock(applied),
      'floor': _clock(_floor),
      'ceiling': _clock(_ceiling),
    },
    'gaming': {
      'day': isoDay(now.subtract(const Duration(hours: 6))),
      'budget_minutes': budget,
      'used_minutes': used,
      'ceiling_minutes': 150,
    },
    'earners': [
      for (final (name, label, minutes, gaming) in _earners)
        {
          'name': name,
          'label': label,
          'status': done.contains(name) ? 'done' : 'todo',
          'shutdown_minutes': done.contains(name) ? 0 : minutes,
          'gaming_minutes': done.contains(name) ? 0 : gaming,
        },
    ],
    'todo': [
      for (final (name, label, minutes, _) in _earners)
        if (!restDay && !done.contains(name))
          {
            'name': name,
            'label': label,
            'status': 'todo',
            'shutdown_after': _clock(
              applied + minutes > _ceiling ? _ceiling : applied + minutes,
            ),
          },
    ],
  });
}

/// A [LimitsController] with no network: requests are answered at once by the
/// page itself and kept in the browser.
class DemoController extends LimitsController {
  /// Creates a controller over the browser's storage.
  new({required this.read, required this.write, this.now = DateTime.now});

  /// Reads the browser's storage.
  final Read read;

  /// Writes the browser's storage.
  final Write write;

  /// The clock.
  final DateTime Function() now;

  SyncOutcome? _demo;

  @override
  SyncOutcome? get outcome => _demo;

  // The base class reads its own private field here, not [outcome].
  @override
  DailyStatus? get status => _demo?.status;

  @override
  bool get loading => false;

  @override
  String? get actionError => null;

  List<SentRequest> _requests() {
    try {
      return [
        for (final r in jsonDecode(read(kRequestsKey) ?? '[]') as List)
          SentRequest.fromJson(r as Map<String, dynamic>),
      ];
    } on Object {
      return [];
    }
  }

  @override
  SentRequest? latest(RequestKind kind) {
    for (final r in _requests().reversed) {
      if (r.kind == kind) return r;
    }
    return null;
  }

  @override
  void start() => _show();

  @override
  Future<void> refresh() async => _show();

  @override
  Future<void> requestRefresh() async => _answer(RequestKind.refresh);

  @override
  Future<void> declareRestDay(DateTime day) async =>
      _answer(RequestKind.restDay, date: isoDay(day));

  void _answer(RequestKind kind, {String? date}) {
    final at = now();
    final sent = SentRequest(
      id: '${at.microsecondsSinceEpoch}',
      kind: kind,
      date: date,
      createdAt: at,
      sentAt: at,
      result: const RequestResult(ok: true, message: '✅'),
    );
    final all = [..._requests(), sent];
    write(
      kRequestsKey,
      jsonEncode([
        for (final r in all.skip(all.length > 20 ? all.length - 20 : 0))
          r.toJson(),
      ]),
    );
    _show();
  }

  void _show() {
    final at = now();
    final requests = _requests();
    final text = demoStatus(
      at,
      read(kDayKey),
      restDay: requests.any(
        (r) => r.kind == RequestKind.restDay && r.date == isoDay(at),
      ),
    );
    _demo = SyncOutcome(
      signedIn: true,
      cache: LocalCache(statusText: text, fetchedAt: at, requests: requests),
      status: DailyStatus.parse(text),
    );
    notifyListeners();
  }
}
