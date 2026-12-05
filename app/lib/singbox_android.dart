import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_singbox_vpn/flutter_singbox.dart';

/// Android: ядро sing-box (libbox) в своей VPN-службе — как в Hiddify.
class SingBoxAndroid {
  static final _sb = FlutterSingbox();
  static StreamSubscription<Map<String, dynamic>>? _sub;
  static bool _seenStart = false;

  /// Последние сообщения службы (для «Диагностики»).
  static final recentOutput = <String>[];

  static void _remember(String line) {
    recentOutput.add(line);
    if (recentOutput.length > 20) recentOutput.removeAt(0);
  }

  /// Подписка на статусы: [onStopped] — служба остановилась сама
  /// (кнопка в уведомлении, ошибка ядра, VPN другого приложения).
  static void listen({required void Function(String? error) onStopped}) {
    _sub?.cancel();
    _sub = _sb.onStatusChanged.listen((e) {
      if (e['type'] == 'alert') {
        final msg = '${e['message'] ?? 'ошибка ядра'}';
        _remember('ошибка: $msg');
        onStopped(msg);
        return;
      }
      final status = '${e['status'] ?? ''}';
      _remember('статус: $status');
      if (status == 'Starting' || status == 'Started') _seenStart = true;
      // Первое «Stopped» приходит сразу при подписке — его пропускаем.
      if (status == 'Stopped' && _seenStart) {
        _seenStart = false;
        onStopped(null);
      }
    }, onError: (Object e) => _remember('статус: $e'));
  }

  static Future<void> start(String config) async {
    recentOutput.clear();
    _seenStart = false;
    if (!await _sb.saveConfig(config)) {
      throw Exception('sing-box не принял настройки');
    }
    if (!await _sb.startVPN()) {
      throw Exception('Нет разрешения на VPN');
    }
  }

  static Future<void> stop() async {
    try {
      await _sb.stopVPN().timeout(const Duration(seconds: 8));
    } catch (e) {
      _remember('остановка: $e');
    }
  }

  /// Почему ядро sing-box не запустилось на этом телефоне (null — запустилось
  /// или ещё не запускалось).
  static Future<String?> initError() async {
    try {
      return await const MethodChannel('com.tecclub.flutter_singbox/methods')
          .invokeMethod<String>('getInitError');
    } catch (e) {
      return '$e';
    }
  }

  static Future<bool> get running async {
    try {
      final s = await _sb.getVPNStatus();
      return s == 'Started' || s == 'Starting';
    } catch (_) {
      return false;
    }
  }

  static void cancel() {
    _sub?.cancel();
    _sub = null;
  }
}
