import 'package:flutter_test/flutter_test.dart';
import 'package:smv_link_parser/smv_link_parser.dart';
import 'package:smv_vpn/ping_test.dart';

void main() {
  test('у каждого сервера свой порт и свой выход', () {
    final c = PingTester.buildBatchConfig([
      (20001, {'tag': 'proxy', 'protocol': 'vless'}),
      (20002, {'tag': 'proxy', 'protocol': 'trojan'}),
    ]);
    final rules = (c['routing'] as Map)['rules'] as List;
    final outs = c['outbounds'] as List;
    final ins = c['inbounds'] as List;
    for (var i = 0; i < 2; i++) {
      final rule = rules[i] as Map;
      final inbound = ins.firstWhere((x) => x['tag'] == rule['inboundTag'][0]);
      final outbound = outs.firstWhere((x) => x['tag'] == rule['outboundTag']);
      expect(inbound['port'], 20001 + i);
      expect(outbound['protocol'], i == 0 ? 'vless' : 'trojan');
    }
  });

  test('TUIC проверяется через sing-box: свой порт и свой выход', () {
    final n = const LinkParser()
        .parse('tuic://11111111-2222-3333-4444-555555555555:pw@1.2.3.4:443'
            '?sni=a.example.com&alpn=h3#T')
        .nodes
        .single;
    final c = PingTester.buildSingBoxBatch([(20001, nodeToSingBox(n))]);
    final rule = ((c['route'] as Map)['rules'] as List).single as Map;
    final out = (c['outbounds'] as List).firstWhere((o) => o['tag'] == rule['outbound']);
    expect(out['type'], 'tuic');
    expect((c['inbounds'] as List).single['listen_port'], 20001);
  });
}
