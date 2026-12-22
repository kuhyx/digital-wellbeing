import 'package:daily_limits/model/status.dart';
import 'package:daily_limits/services/requests.dart';
import 'package:daily_limits/site/demo_day.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2030, 3, 4, 20);

  test('ticked tasks move the limits; another day starts over', () {
    final ticked = DailyStatus.parse(
      demoStatus(now, '{"day":"2030-03-04","done":["workout"],"used":10}'),
    );
    expect(ticked.applied, '22:15');
    expect(ticked.budgetMinutes, 90);
    expect(ticked.usedMinutes, 10);
    final stale = DailyStatus.parse(
      demoStatus(now, '{"day":"2030-03-03","done":[],"used":0}'),
    );
    expect(stale.applied, '22:00');
    expect(demoStatus(now, 'junk'), demoStatus(now, null));
  });

  test('requests are answered and kept; a rest day lifts the limit', () async {
    final stored = <String, String>{};
    final controller = DemoController(
      read: (k) => stored[k],
      write: (k, v) => stored[k] = v,
      now: () => now,
    )..start();
    expect(controller.status!.applied, '22:00');
    await controller.requestRefresh();
    await controller.declareRestDay(now);
    expect(controller.status!.applied, '23:30');
    expect(controller.status!.todo, isEmpty);
    expect(controller.latest(RequestKind.refresh)!.isAnswered, isTrue);
    expect(stored[kRequestsKey], contains('rest_day'));
    controller.dispose();
  });
}
