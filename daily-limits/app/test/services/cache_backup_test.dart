import 'package:daily_limits/services/cache_backup.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('daily_limits/storage');
  late PluginLog log;

  setUp(() => log = installPlatformFakes(tempDir()));

  void handle(Future<Object?>? Function(MethodCall)? handler) =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, handler);

  test('asks the platform for the permission', () async {
    expect(await hasBackupPermission(), isTrue);
    await requestBackupPermission();
    expect(log.named('request'), hasLength(1));
  });

  test('no platform side means no permission', () async {
    handle(null);
    expect(await hasBackupPermission(), isFalse);
    await requestBackupPermission();
  });

  test('a platform error means no permission', () async {
    handle((call) async => throw PlatformException(code: 'x'));
    expect(await hasBackupPermission(), isFalse);
    await requestBackupPermission();
  });

  test('a missing backup reads as null', () async {
    expect(await readCacheBackup(), isNull);
  });

  group('first-launch permission ask', () {
    test('asks once per install while access is missing', () async {
      var asked = 0;
      handle((call) async {
        if (call.method == 'request') asked++;
        return call.method != 'granted';
      });
      await askBackupPermissionOnFirstLaunch();
      await askBackupPermissionOnFirstLaunch();
      expect(asked, 1);
    });

    test('does not ask when access is already granted', () async {
      await askBackupPermissionOnFirstLaunch();
      expect(log.named('request'), isEmpty);
    });
  });
}
