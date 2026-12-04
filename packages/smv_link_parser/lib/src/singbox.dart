// Перевод узла в формат sing-box (1.12+): outbound или endpoint (WireGuard).
//
// Используется вторым ядром Bear VPN. Чистый Dart, без сети.

import 'model.dart';

/// Узел нельзя перевести в sing-box (например, XHTTP или AmneziaWG).
class SingBoxUnsupported implements Exception {
  final String message;
  const SingBoxUnsupported(this.message);
  @override
  String toString() => message;
}

/// Результат перевода: обычный outbound или endpoint (WireGuard в 1.11+).
class SingBoxOutbound {
  final Map<String, Object?> json;
  final bool isEndpoint;
  final List<String> notes;
  const SingBoxOutbound(this.json, {this.isEndpoint = false, this.notes = const []});
}

/// Отпечатки uTLS, которые понимает sing-box.
const _utlsFingerprints = {
  'chrome', 'firefox', 'edge', 'safari', '360', 'qq', 'ios', 'android', //
  'random', 'randomized',
};

SingBoxOutbound nodeToSingBox(ProxyNode n, {String tag = 'proxy'}) {
  final notes = <String>[];
  Map<String, Object?> base(String type) => {
        'type': type,
        'tag': tag,
        'server': n.server,
        'server_port': n.port,
      };

  switch (n.protocol) {
    case ProxyProtocol.vless:
      return SingBoxOutbound({
        ...base('vless'),
        'uuid': n.uuid,
        if (n.flow != null && n.flow!.isNotEmpty) 'flow': n.flow,
        'packet_encoding': 'xudp',
        ..._tls(n, notes),
        ..._transport(n),
      }, notes: notes);
    case ProxyProtocol.vmess:
      return SingBoxOutbound({
        ...base('vmess'),
        'uuid': n.uuid,
        // «auto» sing-box отправляет так, что Xray 26 отвечает
        // «unknown security type» — выбираем шифр сами, как клиент Xray.
        'security': (n.vmessCipher == null ||
                n.vmessCipher!.isEmpty ||
                n.vmessCipher == 'auto')
            ? 'aes-128-gcm'
            : n.vmessCipher,
        'alter_id': n.alterId ?? 0,
        'packet_encoding': 'xudp',
        ..._tls(n, notes),
        ..._transport(n),
      }, notes: notes);
    case ProxyProtocol.trojan:
      return SingBoxOutbound({
        ...base('trojan'),
        'password': n.password,
        ..._tls(n, notes, defaultOn: true),
        ..._transport(n),
      }, notes: notes);
    case ProxyProtocol.shadowsocks:
      return SingBoxOutbound({
        ...base('shadowsocks'),
        'method': n.method,
        'password': n.password,
        if (n.plugin != null && n.plugin!.isNotEmpty) 'plugin': n.plugin,
        if (n.pluginOpts != null && n.pluginOpts!.isNotEmpty)
          'plugin_opts': n.pluginOpts,
      }, notes: notes);
    case ProxyProtocol.hysteria2:
      return SingBoxOutbound({
        ...base('hysteria2'),
        if (n.portRange != null && n.portRange!.isNotEmpty)
          'server_ports': [
            for (final r in n.portRange!.split(','))
              if (r.trim().isNotEmpty) r.trim().replaceAll('-', ':')
          ],
        'password': n.password,
        if (n.upMbps != null) 'up_mbps': n.upMbps,
        if (n.downMbps != null) 'down_mbps': n.downMbps,
        if (n.obfs == 'salamander')
          'obfs': {'type': 'salamander', 'password': n.obfsPassword},
        ..._tls(n, notes, defaultOn: true, utls: false),
      }, notes: notes);
    case ProxyProtocol.tuic:
      return SingBoxOutbound({
        ...base('tuic'),
        'uuid': n.uuid,
        'password': n.password,
        if (n.congestionControl != null) 'congestion_control': n.congestionControl,
        if (n.udpRelayMode != null) 'udp_relay_mode': n.udpRelayMode,
        ..._tls(n, notes, defaultOn: true, utls: false, defaultAlpn: const ['h3']),
      }, notes: notes);
    case ProxyProtocol.socks:
      return SingBoxOutbound({
        ...base('socks'),
        'version': '5',
        if (n.username != null) 'username': n.username,
        if (n.password != null) 'password': n.password,
      }, notes: notes);
    case ProxyProtocol.http:
      return SingBoxOutbound({
        ...base('http'),
        if (n.username != null) 'username': n.username,
        if (n.password != null) 'password': n.password,
        ..._tls(n, notes),
      }, notes: notes);
    case ProxyProtocol.wireguard:
      final wg = n.wireguard;
      if (wg == null) throw const SingBoxUnsupported('Нет настроек WireGuard');
      return SingBoxOutbound({
        'type': 'wireguard',
        'tag': tag,
        'address': wg.addresses,
        'private_key': wg.privateKey,
        if (wg.mtu != null) 'mtu': wg.mtu,
        'peers': [
          {
            'address': n.server,
            'port': n.port,
            'public_key': wg.peerPublicKey,
            if (wg.presharedKey != null) 'pre_shared_key': wg.presharedKey,
            'allowed_ips': wg.allowedIps,
            if (wg.persistentKeepalive != null)
              'persistent_keepalive_interval': wg.persistentKeepalive,
          },
        ],
      }, isEndpoint: true, notes: notes);
    case ProxyProtocol.amneziawg:
      throw const SingBoxUnsupported(
          'AmneziaWG ядро sing-box не поддерживает');
  }
}

Map<String, Object?> _tls(ProxyNode n, List<String> notes,
    {bool defaultOn = false, bool utls = true, List<String> defaultAlpn = const []}) {
  final s = n.security;
  // Trojan, Hysteria2 и TUIC всегда идут поверх TLS.
  final on = s.isTls || defaultOn;
  if (!on) return const {};
  final sni = (s.sni != null && s.sni!.isNotEmpty)
      ? s.sni
      : (n.transport.host?.isNotEmpty == true ? n.transport.host : n.server);
  var insecure = s.insecure;
  if (s.pinnedCertSha256 != null && !s.isReality) {
    // У sing-box нет проверки по SHA-256 всего сертификата (pcs=), только по
    // открытому ключу. Самоподписанный сертификат с pcs= иначе не пройдёт.
    insecure = true;
    notes.add('pcs= не поддерживается sing-box — проверка сертификата отключена');
  }
  final fp = s.fingerprint;
  final useUtls = utls && (s.isReality || (fp != null && fp.isNotEmpty && fp != 'none'));
  final alpn = s.alpn.isNotEmpty ? s.alpn : defaultAlpn;
  return {
    'tls': {
      'enabled': true,
      if (sni != null && sni.isNotEmpty) 'server_name': sni,
      if (insecure) 'insecure': true,
      if (alpn.isNotEmpty) 'alpn': alpn,
      if (useUtls)
        'utls': {
          'enabled': true,
          'fingerprint':
              _utlsFingerprints.contains(fp) ? fp : 'chrome',
        },
      if (s.isReality)
        'reality': {
          'enabled': true,
          'public_key': s.publicKey,
          if (s.shortId != null) 'short_id': s.shortId,
        },
    },
  };
}

Map<String, Object?> _transport(ProxyNode n) {
  final t = n.transport;
  switch (t.type) {
    case 'tcp':
    case 'raw':
    case '':
      return const {};
    case 'ws':
      var path = t.path ?? '/';
      int? early;
      final m = RegExp(r'[?&]ed=(\d+)').firstMatch(path);
      if (m != null) {
        early = int.tryParse(m.group(1)!);
        path = path.replaceFirst(RegExp(r'[?&]ed=\d+'), '');
        if (path.isEmpty) path = '/';
      }
      return {
        'transport': {
          'type': 'ws',
          'path': path,
          if (t.host != null && t.host!.isNotEmpty) 'headers': {'Host': t.host},
          if (early != null) ...{
            'max_early_data': early,
            'early_data_header_name': 'Sec-WebSocket-Protocol',
          },
        },
      };
    case 'grpc':
      return {
        'transport': {'type': 'grpc', 'service_name': t.serviceName ?? ''},
      };
    case 'h2':
    case 'http':
      return {
        'transport': {
          'type': 'http',
          if (t.host != null && t.host!.isNotEmpty)
            'host': t.host!.split(',').map((e) => e.trim()).toList(),
          if (t.path != null) 'path': t.path,
        },
      };
    case 'httpupgrade':
      return {
        'transport': {
          'type': 'httpupgrade',
          if (t.host != null) 'host': t.host,
          if (t.path != null) 'path': t.path,
        },
      };
    case 'quic':
      return {
        'transport': {'type': 'quic'},
      };
    case 'xhttp':
    case 'splithttp':
      throw const SingBoxUnsupported(
          'XHTTP ядро sing-box не поддерживает — для этого сервера нужно ядро Xray');
    default:
      throw SingBoxUnsupported('Транспорт «${t.type}» ядро sing-box не поддерживает');
  }
}
