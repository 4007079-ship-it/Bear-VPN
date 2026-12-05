// Генерация конфигов Xray для сквозной проверки (tools/e2e/run.sh).
// Обычный `flutter test` этот файл пропускает: нужен E2E_LINKS.
//
// Путь тот же, что в приложении: ссылка → наш парсер → nodeToUri →
// FlutterVless.parseFromURL → applyCoreSettings.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_vless/flutter_vless.dart' hide ProxyNode, BalanceStrategy;
import 'package:smv_link_parser/smv_link_parser.dart';
import 'package:smv_vpn/core_tweaks.dart';
import 'package:smv_vpn/mac_tun.dart';
import 'package:smv_vpn/singbox_core.dart';

void main() {
  final linksPath = Platform.environment['E2E_LINKS'];
  final outDir = Platform.environment['E2E_OUT'];

  test('сквозные конфиги', () {
    if (linksPath == null || outDir == null) {
      markTestSkipped('E2E_LINKS не задан');
      return;
    }
    final out = Directory(outDir)..createSync(recursive: true);
    final nodes = <String, ProxyNode>{};
    for (final line in File(linksPath).readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      final r = const LinkParser().parse(line.trim());
      expect(r.nodes, hasLength(1), reason: 'не разобрана: ${line.split('#').last}');
      final n = r.nodes.single;
      for (final i in validateNode(n)) {
        // ignore: avoid_print
        print('  ${n.name}: ${i.isError ? 'ОШИБКА' : 'предупреждение'} ${i.message}');
      }
      nodes[n.name] = n;
    }

    String base(ProxyNode n) => applyNodeFixups(
        FlutterVless.parseFromURL(nodeToUri(n)).getFullConfiguration(), n);
    Map<String, dynamic> firstOutbound(ProxyNode n) =>
        ((jsonDecode(base(n)) as Map)['outbounds'] as List).first
            as Map<String, dynamic>;

    void write(String name, String config) {
      File('${out.path}/$name.json').writeAsStringSync(config);
    }

    // 1. Каждый сервер как есть (настройки по умолчанию).
    for (final e in nodes.entries) {
      // TUIC и HTTP-прокси в Xray нет — их приложение ведёт через sing-box.
      if (e.value.protocol == ProxyProtocol.tuic ||
          e.value.protocol == ProxyProtocol.http) {
        continue;
      }
      write('plain__${e.key}', base(e.value));
    }

    ProxyNode node(String name) =>
        nodes[name] ?? (throw StateError('нет узла $name'));

    // 2. Настройки по одной.
    write(
        'fragment__reality-tcp',
        applyCoreSettings(base(node('reality-tcp')), CoreSettings(fragment: true)));
    write(
        'fragment__trojan-tls',
        applyCoreSettings(base(node('trojan-tls')), CoreSettings(fragment: true)));
    write(
        'fragment__hy2',
        applyCoreSettings(base(node('hy2')), CoreSettings(fragment: true)));
    write(
        'xmux__reality-xhttp',
        applyCoreSettings(base(node('reality-xhttp')), CoreSettings(xmux: true)));
    write(
        'ipv6off__reality-tcp',
        applyCoreSettings(
            base(node('reality-tcp')), CoreSettings(ipv6Traffic: false)));
    for (final fp in ['chrome', 'firefox', 'safari', 'ios', 'android', 'edge', '360', 'qq', 'random', 'randomized']) {
      write('fp-${fp}__reality-tcp',
          applyCoreSettings(base(node('reality-tcp')), CoreSettings(fingerprint: fp)));
    }
    for (final (fp, _) in utlsFingerprints) {
      write('fp-${fp}__trojan-tls',
          applyCoreSettings(base(node('trojan-tls')), CoreSettings(fingerprint: fp)));
    }
    write(
        'serverip4__reality-tcp',
        applyCoreSettings(
            base(node('reality-tcp')), CoreSettings(serverIp: ServerIp.ipv4)));

    // 3. Несколько серверов.
    final extras = [
      firstOutbound(node('reality-tcp-2')),
      firstOutbound(node('trojan-tls')),
      firstOutbound(node('hy2')),
    ];
    for (final st in BalanceStrategy.values) {
      write(
          'multi-${st.name}__reality-tcp',
          applyCoreSettings(base(node('reality-tcp')),
              CoreSettings(multiServer: true, strategy: st),
              extraProxies: extras));
    }
    // Основной сервер мёртв — трафик должен уйти на живые.
    if (nodes.containsKey('dead')) {
      write(
          'multi-fastest__dead-first',
          applyCoreSettings(base(node('dead')),
              CoreSettings(multiServer: true), extraProxies: extras));
    }

    // macOS, режим VPN: адрес сервера-домена ядро узнаёт через свой DNS.
    if (nodes.containsKey('reality-domain')) {
      write('macvpn__reality-domain',
          MacTun.patchConfig(base(node('reality-domain'))));
      write('macvpn__reality-tcp', MacTun.patchConfig(base(node('reality-tcp'))));
    }

    // sing-box (второе ядро): тот же путь, что в приложении.
    String sb(ProxyNode n, CoreSettings st, [List<ProxyNode> extra = const []]) =>
        buildSingBoxConfig(
            node: n, mixedPort: 20808, clashPort: 29090, settings: st, extras: extra);
    for (final e in nodes.entries) {
      if (e.key.contains('xhttp')) {
        expect(() => sb(e.value, CoreSettings()),
            throwsA(isA<SingBoxUnsupported>()));
        continue;
      }
      write('sb__${e.key}', sb(e.value, CoreSettings()));
    }
    write('sb-fragment__reality-tcp', sb(node('reality-tcp'), CoreSettings(fragment: true)));
    write('sb-fragment__trojan-tls', sb(node('trojan-tls'), CoreSettings(fragment: true)));
    write('sb-fp-firefox__reality-tcp',
        sb(node('reality-tcp'), CoreSettings(fingerprint: 'firefox')));
    write('sb-ipv6off__reality-tcp',
        sb(node('reality-tcp'), CoreSettings(ipv6Traffic: false)));
    write('sb-multi__dead-first',
        sb(node('dead'), CoreSettings(multiServer: true),
            [node('reality-tcp-2'), node('trojan-tls'), node('hy2')]));

    // 4. Всё сразу.
    write(
        'all-on__reality-xhttp',
        applyCoreSettings(
            base(node('reality-xhttp')),
            CoreSettings(
                fragment: true,
                xmux: true,
                ipv6Traffic: false,
                multiServer: true),
            extraProxies: extras));
  });
}
