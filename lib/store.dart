import 'dart:convert';
import 'dart:io';

/// Данные входа в файле, доступном только вашему пользователю macOS.
/// Связка ключей не используется, поэтому система не спрашивает пароль.
class Store {
  Map<String, String>? _data;
  final _dir = '${Platform.environment['HOME']}/Library/Application Support/BoostVPN';
  File get _file => File('$_dir/data.json');

  Future<Map<String, String>> _load() async {
    if (_data != null) return _data!;
    try {
      _data = Map<String, String>.from(jsonDecode(await _file.readAsString()));
    } catch (_) {
      _data = {};
    }
    return _data!;
  }

  Future<void> _save() async {
    await Directory(_dir).create(recursive: true);
    if (!await _file.exists()) {
      await _file.create();
      await Process.run('/bin/chmod', ['600', _file.path]);
    }
    await _file.writeAsString(jsonEncode(_data));
  }

  Future<String?> read({required String key}) async => (await _load())[key];

  Future<void> write({required String key, required String? value}) async {
    final data = await _load();
    value == null ? data.remove(key) : data[key] = value;
    await _save();
  }

  Future<void> deleteAll() async {
    (await _load()).clear();
    await _save();
  }
}

/// Автозапуск при входе в систему через LaunchAgent.
class Autostart {
  static File get _plist => File(
      '${Platform.environment['HOME']}/Library/LaunchAgents/org.internetbooster.boostvpn.plist');

  static bool get enabled => _plist.existsSync();

  static Future<void> set(bool on) async {
    if (!on) {
      if (enabled) await _plist.delete();
      return;
    }
    final path = Platform.resolvedExecutable.replaceAll('&', '&amp;').replaceAll('<', '&lt;');
    await _plist.parent.create(recursive: true);
    await _plist.writeAsString('''<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>org.internetbooster.boostvpn</string>
  <key>ProgramArguments</key><array><string>$path</string></array>
  <key>RunAtLoad</key><true/>
</dict></plist>
''');
  }
}
