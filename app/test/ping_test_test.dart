import 'package:flutter_test/flutter_test.dart';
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
}
