import 'package:smv_link_parser/smv_link_parser.dart';
import 'package:test/test.dart';

ProxyNode one(String link) => const LinkParser().parse(link).nodes.single;

void main() {
  const uuid = '1b9c1b2e-1f4b-4c5e-9d2a-3f4e5d6c7b8a';

  test('VLESS Reality + Vision', () {
    final o = nodeToSingBox(one('vless://$uuid@1.2.3.4:443?security=reality'
            '&sni=www.microsoft.com&pbk=PUBKEY&sid=ab12&fp=firefox&type=tcp'
            '&flow=xtls-rprx-vision#R'))
        .json;
    expect(o['type'], 'vless');
    expect(o['flow'], 'xtls-rprx-vision');
    final tls = o['tls'] as Map;
    expect(tls['server_name'], 'www.microsoft.com');
    expect((tls['reality'] as Map)['public_key'], 'PUBKEY');
    expect((tls['reality'] as Map)['short_id'], 'ab12');
    expect((tls['utls'] as Map)['fingerprint'], 'firefox');
    expect(o.containsKey('transport'), isFalse);
  });

  test('VLESS WS + TLS: path с ed= → early data', () {
    final o = nodeToSingBox(one('vless://$uuid@a.example.com:443?security=tls'
            '&sni=a.example.com&type=ws&host=cdn.example.com'
            '&path=%2Fws%3Fed%3D2048#W'))
        .json;
    final t = o['transport'] as Map;
    expect(t['type'], 'ws');
    expect(t['path'], '/ws');
    expect(t['max_early_data'], 2048);
    expect((t['headers'] as Map)['Host'], 'cdn.example.com');
  });

  test('XHTTP — понятная ошибка', () {
    expect(
        () => nodeToSingBox(one('vless://$uuid@1.2.3.4:443?security=reality'
            '&sni=a.com&pbk=K&type=xhttp&path=%2Fx#X')),
        throwsA(isA<SingBoxUnsupported>()));
  });

  test('Hysteria2 + salamander', () {
    final o = nodeToSingBox(one('hysteria2://pw@1.2.3.4:443?sni=a.example.com'
            '&obfs=salamander&obfs-password=secret#H'))
        .json;
    expect(o['type'], 'hysteria2');
    expect(o['password'], 'pw');
    expect((o['obfs'] as Map)['type'], 'salamander');
    expect((o['obfs'] as Map)['password'], 'secret');
    expect((o['tls'] as Map)['enabled'], isTrue);
    expect((o['tls'] as Map).containsKey('utls'), isFalse);
  });

  test('Trojan: TLS всегда включён', () {
    final o = nodeToSingBox(one('trojan://pw@a.example.com:443#T')).json;
    expect((o['tls'] as Map)['enabled'], isTrue);
    expect((o['tls'] as Map)['server_name'], 'a.example.com');
  });

  test('Shadowsocks', () {
    final o = nodeToSingBox(one(
            'ss://YWVzLTI1Ni1nY206cGFzcw@1.2.3.4:8388#S'))
        .json;
    expect(o['type'], 'shadowsocks');
    expect(o['method'], 'aes-256-gcm');
    expect(o['password'], 'pass');
  });

  test('pcs= → insecure с пометкой', () {
    final r = nodeToSingBox(one('trojan://pw@1.2.3.4:443?security=tls'
        '&sni=a.example.com&pcs=abcd#P'));
    expect((r.json['tls'] as Map)['insecure'], isTrue);
    expect(r.notes, isNotEmpty);
  });
}
