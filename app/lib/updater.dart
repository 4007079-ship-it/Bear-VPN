import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Версия подставляется при сборке: --dart-define=APP_VERSION=x.y.z
const appVersion = String.fromEnvironment('APP_VERSION');

const _repo = '4007079-ship-it/Bear-VPN';
const releasesPage = 'https://github.com/$_repo/releases/latest';

/// Сравнить номера версий: > 0, если [a] новее [b].
int compareVersions(String a, String b) {
  List<int> parts(String v) => [
        for (final p in v.replaceFirst(RegExp('^v'), '').split('.'))
          int.tryParse(p) ?? 0
      ];
  final x = parts(a), y = parts(b);
  for (var i = 0; i < x.length || i < y.length; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d;
  }
  return 0;
}

/// «v0.1.25» → «0.1.25»; всё, что не похоже на номер версии, — null.
String? versionFromTag(String? tag) =>
    RegExp(r'^v(\d+(?:\.\d+)+)$').firstMatch(tag ?? '')?.group(1);

/// Раздел «Что нового» из описания выпуска, без разметки.
String whatsNew(String body) {
  final m = RegExp(r'^##\s*Что нового\s*$([\s\S]*?)(?=^##\s|(?![\s\S]))',
          multiLine: true)
      .firstMatch(body.replaceAll('\r', ''));
  return (m?.group(1) ?? '')
      .replaceAll(RegExp(r'\*\*|`'), '')
      .replaceAll(RegExp(r'^\s*[-*]\s+', multiLine: true), '• ')
      .trim();
}

/// Контрольная сумма файла [name] из SHA256SUMS.txt.
String? sumFor(String sums, String name) {
  for (final line in const LineSplitter().convert(sums)) {
    final m = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(line.trim());
    if (m != null && m.group(2) == name) return m.group(1)!.toLowerCase();
  }
  return null;
}

class UpdateInfo {
  final String version;
  final String notes;

  /// Файл для этой системы и его сумма.
  final String? file;
  final String? sha256;
  const UpdateInfo(
      {required this.version, this.notes = '', this.file, this.sha256});
}

enum UpdateStage { idle, checking, downloading, installing }

class _UpdateError implements Exception {
  final String text;
  const _UpdateError(this.text);
}

/// Обновление самого приложения с GitHub Releases.
class Updater extends ChangeNotifier {
  Updater({
    this.currentVersion = appVersion,
    this.localProxyPort,
    this.beforeInstall,
  });

  final String currentVersion;

  /// Порт ядра, если VPN подключён: GitHub может не открываться напрямую.
  final int? Function()? localProxyPort;

  /// Перед установкой на Windows: отключиться и вернуть настройки прокси.
  final Future<void> Function()? beforeInstall;

  static const _channel = MethodChannel('bear/update');
  static const _prefs = FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true),
      mOptions: MacOsOptions(useDataProtectionKeyChain: false));
  static const _checkedKey = 'bear.update.checked.v1';
  static const _hiddenKey = 'bear.update.hidden.v1';
  static const _every = Duration(hours: 24);

  UpdateStage stage = UpdateStage.idle;
  UpdateInfo? available;
  String? error;

  /// Ручная проверка прошла: новой версии нет.
  bool upToDate = false;

  /// 0…1 или null, если размер неизвестен.
  double? progress;

  String? _hidden;
  DateTime? _checkedAt;
  Timer? _timer;
  HttpClient? _download;
  bool _cancelled = false;

  bool get busy => stage != UpdateStage.idle;
  bool get showBanner =>
      available != null && available!.version != _hidden && !busy;

  /// Умеем ли ставить сами. Windows — только если Bear установлен
  /// установщиком: рядом с программой лежит unins000.exe.
  static bool get canInstall =>
      Platform.isAndroid ||
      (Platform.isWindows &&
          File('${File(Platform.resolvedExecutable).parent.path}'
                  '\\unins000.exe')
              .existsSync());

  static String? fileFor(String version) => Platform.isAndroid
      ? 'Bear-VPN-$version-android.apk'
      : Platform.isWindows
          ? 'Bear-VPN-$version-windows-setup.exe'
          : Platform.isMacOS
              ? 'Bear-VPN-$version-macos.dmg'
              : Platform.isLinux
                  ? 'Bear-VPN-$version-linux-amd64.deb'
                  : null;

  /// Автопроверка: при запуске и дальше раз в сутки.
  Future<void> start() async {
    if (currentVersion.isEmpty) return;
    try {
      _hidden = await _prefs.read(key: _hiddenKey);
      final ms = int.tryParse(await _prefs.read(key: _checkedKey) ?? '');
      if (ms != null) _checkedAt = DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (_) {}
    _timer = Timer.periodic(const Duration(hours: 1), (_) => _checkIfDue());
    await _checkIfDue();
  }

  Future<void> _checkIfDue() async {
    final t = _checkedAt;
    final now = DateTime.now();
    if (t != null && !t.isAfter(now) && now.difference(t) < _every) return;
    await check(silent: true);
  }

  /// Проверить, есть ли новая версия. [silent] — без сообщений об ошибке.
  Future<void> check({bool silent = false}) async {
    if (busy) return;
    if (currentVersion.isEmpty) {
      error = 'Это сборка без номера версии — проверить обновления нельзя.';
      notifyListeners();
      return;
    }
    stage = UpdateStage.checking;
    error = null;
    upToDate = false;
    notifyListeners();
    try {
      final found = await _viaAnyRoute(_find);
      available = found;
      upToDate = found == null;
      _checkedAt = DateTime.now();
      _save(_checkedKey, '${_checkedAt!.millisecondsSinceEpoch}');
      if (found == null) await _cleanup();
    } catch (_) {
      if (!silent) {
        error = 'Не удалось связаться с GitHub. Проверьте интернет или '
            'подключите VPN и повторите.';
      }
    } finally {
      stage = UpdateStage.idle;
      notifyListeners();
    }
  }

  /// Больше не показывать плашку об этой версии.
  void hideBanner() {
    _hidden = available?.version;
    if (_hidden != null) _save(_hiddenKey, _hidden!);
    notifyListeners();
  }

  void cancel() {
    if (stage != UpdateStage.downloading) return;
    _cancelled = true;
    _download?.close(force: true);
  }

  /// Скачать, проверить контрольную сумму и запустить установку.
  Future<void> install() async {
    final u = available;
    if (u == null || busy) return;
    error = null;
    if (u.file == null || u.sha256 == null || !canInstall) {
      await openPage();
      return;
    }
    stage = UpdateStage.downloading;
    progress = null;
    _cancelled = false;
    notifyListeners();
    try {
      final file = File('${(await _dir()).path}${Platform.pathSeparator}${u.file}');
      if (!await _matches(file, u.sha256!)) {
        await _cleanup();
        await download(u, file);
      }
      if (_cancelled) return;
      stage = UpdateStage.installing;
      notifyListeners();
      if (Platform.isAndroid) {
        await _channel.invokeMethod<void>('install', {'path': file.path});
      } else {
        await _runWindowsSetup(file);
      }
    } on _UpdateError catch (e) {
      error = e.text;
    } catch (_) {
      if (!_cancelled) {
        error = stage == UpdateStage.installing
            ? 'Не удалось запустить установку. Скачайте новую версию со '
                'страницы загрузки.'
            : 'Скачивание прервалось. Проверьте интернет и повторите.';
      }
    } finally {
      stage = UpdateStage.idle;
      progress = null;
      notifyListeners();
    }
  }

  /// Скачать файл выпуска и сверить сумму; при несовпадении файл удаляется.
  @visibleForTesting
  Future<void> download(UpdateInfo u, File file) async {
    await file.parent.create(recursive: true);
    await _viaAnyRoute((c) => _fetch(c, u, file));
    if (!await _matches(file, u.sha256!)) {
      await file.delete();
      throw const _UpdateError(
          'Файл скачался с ошибкой: контрольная сумма не совпала. '
          'Попробуйте ещё раз.');
    }
  }

  Future<void> openPage() async {
    try {
      if (Platform.isMacOS) {
        await Process.run('open', [releasesPage]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [releasesPage]);
      } else if (Platform.isWindows) {
        await Process.run(
            'rundll32', ['url.dll,FileProtocolHandler', releasesPage]);
      } else {
        await _channel.invokeMethod<void>('open', {'url': releasesPage});
      }
    } catch (_) {
      error = 'Не удалось открыть браузер. Адрес: $releasesPage';
      notifyListeners();
    }
  }

  // -------------------------------------------------------------------

  /// Сначала через подключённый VPN, при неудаче — напрямую.
  Future<T> _viaAnyRoute<T>(Future<T> Function(HttpClient c) run) async {
    final port = localProxyPort?.call();
    for (final p in [if (port != null) port, null]) {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10)
        ..userAgent = 'BearVPN';
      if (p != null) client.findProxy = (_) => 'PROXY 127.0.0.1:$p';
      _download = client;
      try {
        return await run(client);
      } catch (_) {
        if (p == null || _cancelled) rethrow;
      } finally {
        client.close(force: true);
        _download = null;
      }
    }
    throw StateError('unreachable');
  }

  static Future<HttpClientResponse> _get(HttpClient c, String url,
      {bool follow = true}) async {
    final req =
        await c.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 15));
    req.followRedirects = follow;
    return req.close().timeout(const Duration(seconds: 20));
  }

  static Future<String> _text(HttpClientResponse r) =>
      r.transform(utf8.decoder).join().timeout(const Duration(seconds: 20));

  Future<UpdateInfo?> _find(HttpClient c) async {
    String? version;
    var notes = '';
    try {
      final r =
          await _get(c, 'https://api.github.com/repos/$_repo/releases/latest');
      final body = await _text(r);
      if (r.statusCode == 200) {
        final j = (jsonDecode(body) as Map).cast<String, Object?>();
        version = versionFromTag(j['tag_name'] as String?);
        notes = whatsNew(j['body'] as String? ?? '');
      }
    } catch (_) {}
    if (version == null) {
      // У API лимит запросов на адрес (через VPN он общий) — тогда номер
      // берём из перенаправления страницы «последняя версия».
      final r = await _get(c, releasesPage, follow: false);
      await r.drain<void>();
      version = versionFromTag(
          r.headers.value(HttpHeaders.locationHeader)?.split('/').last);
    }
    if (version == null) throw const FormatException('нет номера версии');
    if (compareVersions(version, currentVersion) <= 0) return null;

    // Файлы прикладываются через 10–15 минут после публикации выпуска; пока
    // их нет, обновления ещё нет.
    final r = await _get(c, '${_base(version)}/SHA256SUMS.txt');
    final sums = await _text(r);
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200) throw HttpException('HTTP ${r.statusCode}');
    final file = fileFor(version);
    final sum = file == null ? null : sumFor(sums, file);
    // Выпуск есть, но файла для этой системы ещё нет (macOS собирается
    // отдельно и позже остальных) — обновления пока нет.
    if (file != null && sum == null) return null;
    return UpdateInfo(version: version, notes: notes, file: file, sha256: sum);
  }

  static String _base(String version) =>
      'https://github.com/$_repo/releases/download/v$version';

  Future<void> _fetch(HttpClient c, UpdateInfo u, File to) async {
    final r = await _get(c, '${_base(u.version)}/${u.file}');
    if (r.statusCode != 200) throw HttpException('HTTP ${r.statusCode}');
    final total = r.contentLength;
    var got = 0, shown = -1;
    final out = to.openWrite();
    try {
      await out.addStream(r.timeout(const Duration(seconds: 30)).map((chunk) {
        got += chunk.length;
        final pct = total > 0 ? got * 100 ~/ total : -1;
        if (pct != shown) {
          shown = pct;
          progress = got / total;
          notifyListeners();
        }
        return chunk;
      }));
    } finally {
      await out.close();
    }
  }

  static Future<bool> _matches(File f, String sum) async {
    if (!await f.exists()) return false;
    return (await sha256.bind(f.openRead()).first).toString() == sum;
  }

  static Future<Directory> _dir() async => Platform.isAndroid
      ? Directory((await _channel.invokeMethod<String>('dir'))!)
      : Directory('${Directory.systemTemp.path}'
          '${Platform.pathSeparator}BearVPN-update');

  Future<void> _cleanup() async {
    try {
      final d = await _dir();
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
  }

  Future<void> _runWindowsSetup(File setup) async {
    // Сначала отключаемся: работающее ядро не даст заменить свои файлы.
    try {
      await beforeInstall?.call().timeout(const Duration(seconds: 14));
    } catch (_) {}
    final path = setup.path.replaceAll("'", "''");
    // Start-Process, а не запуск напрямую: установщику нужны права
    // администратора, и Windows должна показать свой запрос.
    final r = await Process.run('powershell', [
      '-NoProfile',
      '-Command',
      "\$ErrorActionPreference='Stop'; Start-Process -FilePath '$path' "
          "-ArgumentList '/SILENT','/NORESTART','/CLOSEAPPLICATIONS'",
    ]);
    if (r.exitCode != 0) {
      throw const _UpdateError('Установка отменена: Windows не получила '
          'разрешение. VPN отключён — подключитесь снова на главной.');
    }
    exit(0);
  }

  static void _save(String key, String value) {
    _prefs.write(key: key, value: value).catchError((Object _) {});
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
