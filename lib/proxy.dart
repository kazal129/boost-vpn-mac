import 'dart:convert';
import 'dart:io';

String serverName(Uri u) =>
    u.fragment.isEmpty ? u.host : Uri.decodeComponent(u.fragment);

List<Uri> parseSubscription(String body) {
  var text = body.trim();
  if (!text.contains('://')) {
    text = utf8.decode(
        base64.decode(base64.normalize(text.replaceAll(RegExp(r'\s'), ''))));
  }
  return [
    for (final line in const LineSplitter().convert(text))
      if (line.startsWith('vless://')) Uri.parse(line.trim())
  ];
}

Map<String, dynamic> xrayConfig(Uri u) {
  final q = u.queryParameters;
  var network = q['type'] ?? 'tcp';
  if (network == 'raw') network = 'tcp';
  final security = q['security'] ?? 'none';
  final sni = q['sni'] ?? u.host;
  final fp = q['fp'] ?? 'chrome';
  return {
    'log': {'loglevel': 'warning'},
    'inbounds': [
      {'listen': '127.0.0.1', 'port': 10808, 'protocol': 'socks',
        'settings': {'udp': true}},
      {'listen': '127.0.0.1', 'port': 10809, 'protocol': 'http'},
    ],
    'outbounds': [
      {
        'protocol': 'vless',
        'settings': {
          'vnext': [
            {
              'address': u.host,
              'port': u.port,
              'users': [
                {'id': u.userInfo, 'encryption': q['encryption'] ?? 'none',
                  'flow': q['flow'] ?? ''}
              ]
            }
          ]
        },
        'streamSettings': {
          'network': network,
          'security': security,
          if (security == 'reality')
            'realitySettings': {
              'serverName': sni,
              'fingerprint': fp,
              'publicKey': q['pbk'] ?? '',
              'shortId': q['sid'] ?? '',
              'spiderX': q['spx'] ?? '',
            },
          if (security == 'tls')
            'tlsSettings': {
              'serverName': sni,
              'fingerprint': fp,
              if (q['alpn'] != null) 'alpn': q['alpn']!.split(','),
            },
          if (network == 'xhttp')
            'xhttpSettings': {
              'path': q['path'] ?? '/',
              'host': q['host'] ?? '',
              'mode': q['mode'] ?? 'auto',
              if (q['extra'] != null) 'extra': jsonDecode(q['extra']!),
            },
        }
      }
    ]
  };
}

/// Запускает Xray и включает системный прокси macOS.
class Proxy {
  Process? _xray;
  bool get running => _xray != null;

  String get _bin =>
      '${File(Platform.resolvedExecutable).parent.parent.path}/Resources/xray';
  File get _flag => File('${Platform.environment['HOME']}/.boostvpn_proxy');

  Future<void> start(Uri server) async {
    final dir = await Directory.systemTemp.createTemp('boost');
    final config = File('${dir.path}/config.json');
    await config.writeAsString(jsonEncode(xrayConfig(server)));
    final p = await Process.start(_bin, ['run', '-c', config.path]);
    p.stdout.drain<void>();
    p.stderr.drain<void>();
    int? code;
    p.exitCode.then((c) => code = c);
    await Future.delayed(const Duration(seconds: 1));
    await dir.delete(recursive: true);
    if (code != null) throw Exception('Xray не запустился (код $code)');
    _xray = p;
    try {
      await _system(true);
    } catch (e) {
      await stop();
      rethrow;
    }
  }

  Future<void> stop() async {
    if (_xray == null) return;
    await _system(false);
    _xray?.kill();
    _xray = null;
  }

  /// Выключает прокси, если прошлый раз приложение закрылось аварийно.
  Future<void> cleanup() async {
    await Process.run('pkill', ['-f', _bin]);
    if (await _flag.exists()) await _system(false);
  }

  Future<void> _system(bool on) async {
    if (on) await _flag.writeAsString('on');
    final list = await Process.run(
        '/usr/sbin/networksetup', ['-listallnetworkservices']);
    final services = const LineSplitter()
        .convert('${list.stdout}')
        .skip(1)
        .where((s) => !s.startsWith('*'));
    for (final s in services) {
      for (final (kind, port) in [
        ('webproxy', '10809'),
        ('securewebproxy', '10809'),
        ('socksfirewallproxy', '10808'),
      ]) {
        final r = await Process.run('/usr/sbin/networksetup', on
            ? ['-set$kind', s, '127.0.0.1', port]
            : ['-set${kind}state', s, 'off']);
        if (on && r.exitCode != 0) {
          throw Exception('macOS не дала включить прокси: ${r.stdout}');
        }
      }
    }
    if (!on && await _flag.exists()) await _flag.delete();
  }
}
