import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:smv_link_parser/smv_link_parser.dart';

import 'core_tweaks.dart';

/// Собрать полный конфиг sing-box для подключения.
///
/// [mixedPort] — локальный HTTP+SOCKS5 вход (он же порт проверки связи).
/// [clashPort] — Clash API: из него берём статистику трафика.
/// [tun] — режим VPN (Windows): весь трафик через виртуальный адаптер.
/// [systemProxy] — Windows: sing-box сам включает и выключает системный прокси.
String buildSingBoxConfig({
  required ProxyNode node,
  required int mixedPort,
  required int clashPort,
  required CoreSettings settings,
  List<ProxyNode> extras = const [],
  bool tun = false,
  bool systemProxy = false,
  List<String>? log,
}) {
  final outbounds = <Map<String, Object?>>[];
  final endpoints = <Map<String, Object?>>[];
  final proxyTags = <String>[];

  void add(ProxyNode n, String tag) {
    final r = nodeToSingBox(n, tag: tag);
    for (final note in r.notes) {
      log?.add('sing-box: ${n.name}: $note');
    }
    final j = Map<String, Object?>.from(r.json);
    _applyTlsSettings(j, settings);
    final strategy = switch (settings.serverIp) {
      ServerIp.ipv4 => 'ipv4_only',
      ServerIp.ipv6 => 'prefer_ipv6',
      ServerIp.auto => null,
    };
    if (!r.isEndpoint) {
      j['domain_resolver'] = {
        'server': 'local',
        if (strategy != null) 'strategy': strategy,
      };
    }
    (r.isEndpoint ? endpoints : outbounds).add(j);
    proxyTags.add(tag);
  }

  add(node, 'proxy');
  if (settings.multiServer) {
    var i = 2;
    for (final n in extras) {
      if (proxyTags.length >= settings.maxServers) break;
      try {
        add(n, 'proxy-${i++}');
      } on SingBoxUnsupported catch (e) {
        log?.add('несколько серверов: «${n.name}» пропущен ($e)');
      }
    }
  }
  var finalTag = 'proxy';
  if (proxyTags.length > 1) {
    outbounds.add({
      'type': 'urltest',
      'tag': 'auto',
      'outbounds': proxyTags,
      'url': 'https://www.gstatic.com/generate_204',
      'interval': '1m',
      'tolerance': settings.strategy == BalanceStrategy.fastest ? 50 : 300,
    });
    finalTag = 'auto';
    log?.add('несколько серверов: ${proxyTags.length}');
  }
  outbounds.add({'type': 'direct', 'tag': 'direct'});

  final rules = <Map<String, Object?>>[
    {'action': 'sniff'},
    if (tun) {'protocol': 'dns', 'action': 'hijack-dns'},
    if (tun) {'ip_is_private': true, 'outbound': 'direct'},
    if (!settings.ipv6Traffic) {
      'ip_cidr': ['::/0'],
      'action': 'reject',
    },
  ];

  final config = <String, Object?>{
    'log': {'level': 'warn', 'timestamp': true},
    'dns': {
      'servers': [
        // Адреса сайтов в режиме VPN узнаём через сервер (как Hiddify),
        // иначе провайдер подменяет ответы.
        {'type': 'https', 'tag': 'remote', 'server': '1.1.1.1', 'detour': finalTag},
        {'type': 'local', 'tag': 'local'},
      ],
      'final': tun ? 'remote' : 'local',
      // VPN: в отличие от Xray, sing-box не подменяет IP назначения именем
      // сайта, и при адресе IPv6 сервер без IPv6 рвёт соединение (Google,
      // YouTube, Telegram на Windows). Поэтому в VPN отдаём только IPv4.
      if (!settings.ipv6Traffic || tun) 'strategy': 'ipv4_only',
    },
    'inbounds': [
      {
        'type': 'mixed',
        'tag': 'mixed-in',
        'listen': '127.0.0.1',
        'listen_port': mixedPort,
        if (systemProxy) 'set_system_proxy': true,
      },
      if (tun)
        {
          'type': 'tun',
          'tag': 'tun-in',
          'interface_name': 'BearVPN',
          'address': ['172.19.0.1/30', 'fdfe:dcba:9876::1/126'],
          'mtu': 9000,
          'auto_route': true,
          'strict_route': true,
          'stack': 'mixed',
        },
    ],
    'outbounds': outbounds,
    if (endpoints.isNotEmpty) 'endpoints': endpoints,
    'route': {
      'rules': rules,
      'final': finalTag,
      'auto_detect_interface': true,
      'default_domain_resolver': 'local',
    },
    'experimental': {
      'clash_api': {'external_controller': '127.0.0.1:$clashPort'},
    },
  };
  return const JsonEncoder.withIndent('  ').convert(config);
}

/// Отпечаток и fragment из «Настроек» — так же, как для Xray.
void _applyTlsSettings(Map<String, Object?> o, CoreSettings s) {
  final tls = o['tls'];
  if (tls is! Map) return;
  final t = Map<String, Object?>.from(tls);
  final reality = t['reality'] is Map;
  final fp = s.fingerprint;
  if (fp != null) {
    final ok = !reality || realityFingerprints.contains(fp);
    if (ok) {
      t['utls'] = {'enabled': true, 'fingerprint': fp};
    } else if (fp == 'random' || fp == 'randomized') {
      t['utls'] = {
        'enabled': true,
        'fingerprint': realityFingerprints[
            DateTime.now().microsecondsSinceEpoch % realityFingerprints.length],
      };
    }
  }
  if (s.fragment) {
    // sing-box 1.12+: дробление ClientHello на TCP-сегменты и TLS-записи.
    t['fragment'] = true;
    t['record_fragment'] = true;
  }
  o['tls'] = t;
}

/// Процесс sing-box на компьютере: файл лежит рядом с приложением.
class SingBoxProcess {
  SingBoxProcess._();

  static Process? _proc;
  static final List<String> recentOutput = [];

  static String get _exeDir => File(Platform.resolvedExecutable).parent.path;

  static String get exe {
    if (Platform.isWindows) return '$_exeDir\\singbox\\sing-box.exe';
    if (Platform.isMacOS) {
      final arch = Platform.version.contains('arm64') ? 'arm64' : 'amd64';
      return '${File(Platform.resolvedExecutable).parent.parent.path}'
          '/Resources/singbox/sing-box-darwin-$arch';
    }
    return '$_exeDir/singbox/sing-box';
  }

  static Directory get _stateDir {
    final home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        Directory.systemTemp.path;
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'] ?? home;
      return Directory('$appData\\SMV-VPN\\singbox');
    }
    if (Platform.isMacOS) {
      return Directory('$home/Library/Application Support/BearVPN/singbox');
    }
    return Directory('$home/.config/bear-vpn/singbox');
  }

  static File get _config => File('${_stateDir.path}${Platform.pathSeparator}run.json');
  static File get _pidFile => File('${_stateDir.path}${Platform.pathSeparator}sing-box.pid');

  static bool get available => File(exe).existsSync();
  static bool get running => _proc != null;

  static Future<void> start(String config) async {
    await stop();
    if (!available) throw Exception('Не найден файл ядра sing-box: $exe');
    await _stateDir.create(recursive: true);
    await _config.writeAsString(config, flush: true);
    if (!Platform.isWindows) await Process.run('chmod', ['600', _config.path]);
    recentOutput.clear();
    final p = await Process.start(
        exe, ['run', '-c', _config.path, '-D', _stateDir.path],
        workingDirectory: _stateDir.path);
    _proc = p;
    await _pidFile.writeAsString('${p.pid}');
    void collect(String line) {
      recentOutput.add(line);
      if (recentOutput.length > 40) recentOutput.removeAt(0);
    }

    p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(collect);
    p.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(collect);
    unawaited(p.exitCode.then((code) {
      collect('sing-box завершился, код $code');
      if (identical(_proc, p)) _proc = null;
    }));
  }

  /// Остановить. На Windows SIGTERM — это TerminateProcess, поэтому системный
  /// прокси/адаптер дополнительно возвращает наш сторож (WindowsProxyGuard).
  static Future<void> stop() async {
    final p = _proc;
    _proc = null;
    if (p != null) {
      p.kill(ProcessSignal.sigterm);
      try {
        await p.exitCode.timeout(const Duration(seconds: 4));
      } catch (_) {
        p.kill(ProcessSignal.sigkill);
      }
    }
    await killOrphan();
    try {
      if (_config.existsSync()) await _config.delete();
    } catch (_) {}
  }

  /// sing-box, оставшийся после сбоя Bear: завершаем только наш файл.
  static Future<void> killOrphan() async {
    try {
      if (!_pidFile.existsSync()) return;
      final pid = int.tryParse((await _pidFile.readAsString()).trim());
      await _pidFile.delete();
      if (pid == null) return;
      if (Platform.isWindows) {
        final path = exe.replaceAll("'", "''");
        await Process.run('powershell', [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          "Get-Process -Id $pid -ErrorAction SilentlyContinue | "
              "Where-Object { \$_.Path -eq '$path' } | Stop-Process -Force",
        ]);
        return;
      }
      final r = await Process.run('ps', ['-p', '$pid', '-o', 'command=']);
      if ((r.stdout as String).contains(exe)) {
        Process.killPid(pid, ProcessSignal.sigterm);
      }
    } catch (_) {}
  }
}

/// Счётчики трафика из Clash API sing-box.
Future<(int up, int down)?> singBoxTraffic(int clashPort) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 1);
  try {
    final req = await client.get('127.0.0.1', clashPort, '/connections');
    final res = await req.close().timeout(const Duration(seconds: 2));
    final j = jsonDecode(await res.transform(utf8.decoder).join());
    if (j is! Map) return null;
    return ((j['uploadTotal'] as num?)?.toInt() ?? 0,
        (j['downloadTotal'] as num?)?.toInt() ?? 0);
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}
