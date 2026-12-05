import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_vless/flutter_vless.dart' hide ProxyNode, BalanceStrategy;
import 'package:smv_link_parser/smv_link_parser.dart';

import 'core_tweaks.dart';
import 'linux_core.dart';
import 'singbox_core.dart';
import 'vpn_controller.dart';

/// Проверка серверов: настоящий запрос через каждый сервер (как «URL-тест»
/// в Hiddify), а не просто пинг адреса.
///
/// Windows и Linux: один процесс Xray, у каждого сервера свой локальный
/// HTTP-порт — все серверы проверяются одновременно за несколько секунд.
/// Android и macOS: проверка средствами плагина, по нескольку серверов разом.
class PingTester extends ChangeNotifier {
  /// Задержка в мс; -1 — сервер не ответил. Нет ключа — ещё не проверяли.
  final Map<String, int> results = {};
  final Set<String> _running = {};

  /// Почему проверка не удалась целиком (для подсказки на экране).
  String? lastError;

  // HTTPS к Google: серверы, которые пропускают только часть сайтов или
  // только обычный HTTP, на нём не отвечают и не попадают в лучшие.
  static const testUrl = 'https://www.google.com/generate_204';
  static const _timeout = Duration(seconds: 8);

  bool isTesting(String key) => _running.contains(key);

  /// Проверить [nodes]; [key] — какой список сейчас проверяется (для кнопки).
  Future<void> testAll(String key, List<ProxyNode> nodes, VpnController vpn) async {
    final s = vpn.settings;
    if (!_running.add(key)) return;
    lastError = null;
    for (final n in nodes) {
      results.remove(n.id);
    }
    notifyListeners();
    try {
      final desktop = Platform.isWindows || Platform.isLinux || Platform.isMacOS;
      // TUIC, HTTP, WireGuard — через sing-box (на компьютерах).
      final viaSingBox = [
        for (final n in nodes)
          if (VpnController.xrayCannot(n) && desktop && SingBoxProcess.available) n
      ];
      final ok = [
        for (final n in nodes)
          if (VpnController.unsupportedReason(n) == null) n
      ];
      for (final n in nodes) {
        if (!ok.contains(n) && !viaSingBox.contains(n)) results[n.id] = -1;
      }
      await Future.wait([
        if (Platform.isWindows || Platform.isLinux)
          _batchXray(ok, s)
        else
          _viaPlugin(ok, s, vpn),
        if (viaSingBox.isNotEmpty) _batchSingBox(viaSingBox),
      ]);
    } finally {
      _running.remove(key);
      notifyListeners();
    }
  }

  /// Самый быстрый из проверенных, или null.
  ProxyNode? fastest(List<ProxyNode> nodes) {
    ProxyNode? best;
    for (final n in nodes) {
      final d = results[n.id];
      if (d == null || d < 0) continue;
      if (best == null || d < results[best.id]!) best = n;
    }
    return best;
  }

  static Map<String, dynamic>? _outbound(ProxyNode n, CoreSettings s) {
    try {
      final full = applyCoreSettings(
          applyNodeFixups(
              FlutterVless.parseFromURL(nodeToUri(n)).getFullConfiguration(), n),
          s);
      final j = jsonDecode(full) as Map<String, dynamic>;
      final outs = (j['outbounds'] as List).cast<Map<String, dynamic>>();
      return outs.firstWhere((o) => o['tag'] == 'proxy', orElse: () => outs.first);
    } catch (_) {
      return null;
    }
  }

  static String get _xrayExe => Platform.isWindows
      ? '${File(Platform.resolvedExecutable).parent.path}\\xray\\xray.exe'
      : LinuxXray.exe;

  static Future<int> _freePort() async {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final p = s.port;
    await s.close();
    return p;
  }

  static Map<String, dynamic> buildBatchConfig(
      List<(int port, Map<String, dynamic> outbound)> items) {
    return {
      'log': {'loglevel': 'warning'},
      'inbounds': [
        for (final (i, (port, _)) in items.indexed)
          {
            'tag': 'in$i',
            'listen': '127.0.0.1',
            'port': port,
            'protocol': 'http',
          }
      ],
      'outbounds': [
        for (final (i, (_, o)) in items.indexed) {...o, 'tag': 'p$i'},
        {'tag': 'direct', 'protocol': 'freedom'},
      ],
      'routing': {
        'rules': [
          for (final (i, _) in items.indexed)
            {
              'type': 'field',
              'inboundTag': ['in$i'],
              'outboundTag': 'p$i',
            }
        ],
      },
    };
  }

  Future<void> _batchXray(List<ProxyNode> nodes, CoreSettings s) async {
    if (!File(_xrayExe).existsSync()) {
      lastError = 'не найден файл ядра: $_xrayExe';
      for (final n in nodes) {
        results[n.id] = -1;
      }
      return;
    }
    final items = <(int, Map<String, dynamic>)>[];
    final tested = <ProxyNode>[];
    for (final n in nodes) {
      final o = _outbound(n, s);
      if (o == null) {
        results[n.id] = -1;
        continue;
      }
      items.add((await _freePort(), o));
      tested.add(n);
    }
    if (items.isEmpty) return;
    if (await _runXray(items, tested)) return;
    // Ядро не приняло общий конфиг (обычно из-за одного «кривого» сервера) —
    // проверяем каждый сервер своим процессом, по нескольку сразу.
    final queue = [for (final (i, n) in tested.indexed) (items[i], n)];
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        final (item, n) = queue.removeAt(0);
        if (!await _runXray([item], [n])) results[n.id] = -1;
        notifyListeners();
      }
    }

    await Future.wait([for (var i = 0; i < 6; i++) worker()]);
  }

  /// Запустить Xray с [items] и замерить каждый; false — ядро не запустилось.
  Future<bool> _runXray(
      List<(int, Map<String, dynamic>)> items, List<ProxyNode> tested) async {
    final dir = await Directory.systemTemp.createTemp('bear-ping');
    final cfg = File('${dir.path}${Platform.pathSeparator}ping.json');
    Process? p;
    final out = <String>[];
    try {
      await cfg.writeAsString(jsonEncode(buildBatchConfig(items)), flush: true);
      if (!Platform.isWindows) await Process.run('chmod', ['600', cfg.path]);
      p = await Process.start(_xrayExe, ['run', '-c', cfg.path],
          environment: {'XRAY_LOCATION_ASSET': File(_xrayExe).parent.path});
      for (final st in [p.stdout, p.stderr]) {
        st.transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
          if (l.trim().isNotEmpty) out.add(l.trim());
        });
      }
      // Ждём, пока Xray откроет порты (или упадёт на чужом конфиге).
      final ready = await _waitPort(items.first.$1, p);
      if (!ready) {
        lastError = out.isEmpty ? 'ядро проверки не запустилось' : out.last;
        return false;
      }
      await Future.wait([
        for (final (i, n) in tested.indexed)
          _measure(items[i].$1).then((d) {
            results[n.id] = d;
            notifyListeners();
          }),
      ]);
      return true;
    } catch (e) {
      lastError = '$e';
      return false;
    } finally {
      p?.kill();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  static Map<String, dynamic> buildSingBoxBatch(
      List<(int port, SingBoxOutbound out)> items) {
    final outbounds = <Map<String, dynamic>>[];
    final endpoints = <Map<String, dynamic>>[];
    for (final (i, (_, o)) in items.indexed) {
      (o.isEndpoint ? endpoints : outbounds).add({...o.json, 'tag': 'p$i'});
    }
    return {
      'log': {'level': 'warn'},
      'dns': {
        'servers': [
          {'type': 'local', 'tag': 'local'}
        ],
      },
      'inbounds': [
        for (final (i, (port, _)) in items.indexed)
          {
            'type': 'mixed',
            'tag': 'in$i',
            'listen': '127.0.0.1',
            'listen_port': port,
          }
      ],
      if (endpoints.isNotEmpty) 'endpoints': endpoints,
      'outbounds': [
        ...outbounds,
        {'type': 'direct', 'tag': 'direct'},
      ],
      'route': {
        'rules': [
          for (final (i, _) in items.indexed)
            {
              'inbound': ['in$i'],
              'outbound': 'p$i',
            }
        ],
        'final': 'direct',
        'default_domain_resolver': 'local',
      },
    };
  }

  /// Как [_batchXray], но ядром sing-box (протоколы, которых нет в Xray).
  Future<void> _batchSingBox(List<ProxyNode> nodes) async {
    final items = <(int, SingBoxOutbound)>[];
    final tested = <ProxyNode>[];
    for (final n in nodes) {
      try {
        items.add((await _freePort(), nodeToSingBox(n)));
        tested.add(n);
      } catch (_) {
        results[n.id] = -1;
      }
    }
    if (items.isEmpty) return;
    final dir = await Directory.systemTemp.createTemp('bear-ping-sb');
    final cfg = File('${dir.path}${Platform.pathSeparator}ping.json');
    Process? p;
    final out = <String>[];
    try {
      await cfg.writeAsString(jsonEncode(buildSingBoxBatch(items)), flush: true);
      if (!Platform.isWindows) await Process.run('chmod', ['600', cfg.path]);
      p = await Process.start(SingBoxProcess.exe, ['run', '-c', cfg.path],
          workingDirectory: dir.path);
      for (final st in [p.stdout, p.stderr]) {
        st.transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
          if (l.trim().isNotEmpty) out.add(l.trim());
        });
      }
      if (!await _waitPort(items.first.$1, p)) {
        lastError = out.isEmpty ? 'sing-box не запустился' : out.last;
        for (final n in tested) {
          results[n.id] = -1;
        }
        return;
      }
      await Future.wait([
        for (final (i, n) in tested.indexed)
          _measure(items[i].$1).then((d) {
            results[n.id] = d;
            notifyListeners();
          }),
      ]);
    } finally {
      p?.kill();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  static Future<bool> _waitPort(int port, Process p) async {
    var exited = false;
    unawaited(p.exitCode.then((_) => exited = true));
    for (var i = 0; i < 30 && !exited; i++) {
      try {
        final s = await Socket.connect(InternetAddress.loopbackIPv4, port,
            timeout: const Duration(milliseconds: 300));
        s.destroy();
        return true;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
    return false;
  }

  /// Два запроса, каждый новым соединением (HTTP-вход Xray не держит
  /// соединение после ответа); результат — лучший из удачных.
  static Future<int> _measure(int port) async {
    Future<int> once() async {
      final client = HttpClient()
        ..findProxy = ((_) => 'PROXY 127.0.0.1:$port')
        ..connectionTimeout = _timeout;
      try {
        final sw = Stopwatch()..start();
        final req = await client.getUrl(Uri.parse(testUrl)).timeout(_timeout);
        req.persistentConnection = false;
        final res = await req.close().timeout(_timeout);
        await res.drain<void>().timeout(_timeout);
        if (res.statusCode >= 400) return -1;
        return sw.elapsedMilliseconds;
      } catch (_) {
        return -1;
      } finally {
        client.close(force: true);
      }
    }

    final a = await once();
    final b = await once();
    if (a < 0) return b;
    if (b < 0) return a;
    return a < b ? a : b;
  }

  Future<void> _viaPlugin(
      List<ProxyNode> nodes, CoreSettings s, VpnController vpn) async {
    final queue = [...nodes];
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        final n = queue.removeAt(0);
        var d = -1;
        try {
          final o = _outbound(n, s);
          if (o != null) {
            final config = jsonEncode({
              'outbounds': [
                {...o, 'tag': 'proxy'},
                {'tag': 'direct', 'protocol': 'freedom'},
              ],
            });
            d = await vpn
                .serverDelay(config, testUrl)
                .timeout(const Duration(seconds: 15));
          }
        } catch (_) {}
        results[n.id] = d > 0 ? d : -1;
        notifyListeners();
      }
    }

    await Future.wait([for (var i = 0; i < 3; i++) worker()]);
  }
}

/// Один на приложение: результаты видны на всех экранах.
final pingTester = PingTester();
