import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smv_vpn/updater.dart';
import 'package:smv_vpn/widgets/update_card.dart';

void main() {
  test('сравнение версий — по числам, а не по буквам', () {
    expect(compareVersions('0.1.25', '0.1.24'), greaterThan(0));
    expect(compareVersions('0.1.9', '0.1.24'), lessThan(0));
    expect(compareVersions('0.2', '0.1.99'), greaterThan(0));
    expect(compareVersions('v0.1.24', '0.1.24.0'), 0);
  });

  test('номер версии берём только из правильной метки', () {
    expect(versionFromTag('v0.1.25'), '0.1.25');
    expect(versionFromTag('latest'), isNull);
    expect(versionFromTag('v0.1.25/../x'), isNull);
    expect(versionFromTag(null), isNull);
  });

  test('«Что нового» из описания выпуска', () {
    const body = 'Вступление\r\n\r\n## Скачать\r\n\r\n| a | b |\r\n\r\n'
        '## Что нового\r\n\r\n- **Кнопка** `x`.\r\n- Второе.\r\n\r\n'
        '## Известные ограничения\r\n\r\n- Нет.\r\n';
    expect(whatsNew(body), '• Кнопка x.\n• Второе.');
    expect(whatsNew('## Что нового\n\n- Конец'), '• Конец');
    expect(whatsNew('без разделов'), '');
  });

  test('контрольная сумма нужного файла', () {
    final a = 'a' * 64, b = 'B' * 64;
    final sums = '$a  Bear-VPN-0.1.25-android.apk\n$b *setup.exe\n';
    expect(sumFor(sums, 'Bear-VPN-0.1.25-android.apk'), a);
    expect(sumFor(sums, 'setup.exe'), 'b' * 64);
    expect(sumFor(sums, 'нет.apk'), isNull);
  });

  testWidgets('кнопка проверки, плашка и её скрытие', (tester) async {
    final u = Updater(currentVersion: '0.1.24');
    var opened = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: UpdateCard(updater: u),
        bottomNavigationBar:
            UpdateBanner(updater: u, onUpdate: () => opened = true),
      ),
    ));
    expect(find.text('Проверить обновления'), findsOneWidget);
    expect(find.textContaining('Доступна новая'), findsNothing);

    u.available = const UpdateInfo(version: '0.1.25', notes: '• Новое');
    u.notifyListeners();
    await tester.pump();
    expect(find.text('Доступна версия 0.1.25'), findsOneWidget);
    expect(find.text('• Новое'), findsOneWidget);
    await tester.tap(find.text('Обновить'));
    expect(opened, isTrue);

    await tester.tap(find.byTooltip('Скрыть'));
    await tester.pump();
    expect(find.textContaining('Доступна новая'), findsNothing);
    expect(find.text('Доступна версия 0.1.25'), findsOneWidget);
  });
}
