import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:smv_link_parser/smv_link_parser.dart';
import 'package:smv_vpn/core_tweaks.dart';
import 'package:smv_vpn/singbox_core.dart';

void main() {
  final node = const LinkParser()
      .parse('hysteria2://pw@1.2.3.4:443?sni=a.example.com#H')
      .nodes
      .single;

  Map<String, dynamic> build({required bool tun}) => jsonDecode(
      buildSingBoxConfig(
          node: node,
          mixedPort: 20808,
          clashPort: 29090,
          settings: CoreSettings(),
          tun: tun)) as Map<String, dynamic>;

  test('VPN: DNS отдаёт только IPv4 — сервер без IPv6 не рвёт сайты', () {
    expect(build(tun: true)['dns']['strategy'], 'ipv4_only');
  });

  test('прокси: IPv6 по умолчанию не ограничиваем', () {
    expect((build(tun: false)['dns'] as Map).containsKey('strategy'), isFalse);
  });
}
