import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smv_vpn/updater.dart';

/// Настоящий GitHub. Запускается только в e2e (BEAR_LIVE=1).
void main() {
  final live = Platform.environment['BEAR_LIVE'] == '1';

  test('находит последний выпуск, скачивает и сверяет сумму', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null; // тестовая среда подменяет сеть заглушкой

    final old = Updater(currentVersion: '0.1.0');
    await old.check();
    expect(old.error, isNull);
    final u = old.available!;
    expect(compareVersions(u.version, '0.1.23'), greaterThan(0));
    expect(u.notes, isNotEmpty);

    final fresh = Updater(currentVersion: '999.0.0');
    await fresh.check();
    expect(fresh.available, isNull);
    expect(fresh.upToDate, isTrue);

    final dir = await Directory.systemTemp.createTemp('bear-live');
    addTearDown(() => dir.delete(recursive: true));
    final c = HttpClient();
    final r = await (await c.getUrl(Uri.parse(
            'https://github.com/4007079-ship-it/Bear-VPN/releases/download/'
            'v${u.version}/SHA256SUMS.txt')))
        .close();
    final sums = await r.transform(const SystemEncoding().decoder).join();
    c.close();
    final name = 'Bear-VPN-${u.version}-windows-setup.exe';
    final good = UpdateInfo(
        version: u.version, file: name, sha256: sumFor(sums, name));
    final file = File('${dir.path}/$name');
    await old.download(good, file);
    expect(await file.length(), greaterThan(10 * 1024 * 1024));
    expect(old.progress, 1.0);

    // Чужая сумма — файл не принимаем и удаляем.
    final bad = UpdateInfo(version: u.version, file: name, sha256: '0' * 64);
    await expectLater(old.download(bad, file), throwsA(anything));
    expect(await file.exists(), isFalse);
  }, skip: live ? false : 'нужна сеть (BEAR_LIVE=1)',
      timeout: const Timeout(Duration(minutes: 5)));
}
