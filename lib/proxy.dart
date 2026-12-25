import 'dart:convert';
import 'dart:io';

typedef Server = ({String name, Map<String, dynamic> config});

const _inbounds = [
  {'tag': 'socks', 'listen': '127.0.0.1', 'port': 10808, 'protocol': 'socks',
    'settings': {'udp': true}},
  {'tag': 'http', 'listen': '127.0.0.1', 'port': 10809, 'protocol': 'http'},
];

/// Понимает JSON Xray, список ссылок и тот же список в base64.
List<Server> parseSubscription(String body) {
  var text = body.trim();
  if (text.startsWith('[') || text.startsWith('{')) {
    final data = jsonDecode(text);
    var n = 0;
    return [
      for (final c in data is List ? data : [data])
        if (c is Map && c['outbounds'] is List)
          (
            name: '${c['remarks'] ?? 'Сервер ${++n}'}',
            config: {
              ...Map<String, dynamic>.from(c)..remove('remarks'),
              'inbounds': _inbounds,
            }
          )
    ];
  }
  if (!text.contains('://')) {
    text = utf8.decode(
        base64.decode(base64.normalize(text.replaceAll(RegExp(r'\s'), ''))));
  }
  return [
    for (final line in const LineSplitter().convert(text))
      if (line.startsWith('vless://')) _fromLink(Uri.parse(line.trim()))
  ];
}

Server _fromLink(Uri u) => (
      name: u.fragment.isEmpty ? u.host : Uri.decodeComponent(u.fragment),
      config: xrayConfig(u)
    );

Map<String, dynamic> xrayConfig(Uri u) {
  final q = u.queryParameters;
  var network = q['type'] ?? 'tcp';
  if (network == 'raw') network = 'tcp';
  final security = q['security'] ?? 'none';
  final sni = q['sni'] ?? u.host;
  final fp = q['fp'] ?? 'chrome';
  return {
    'log': {'loglevel': 'warning'},
    'inbounds': _inbounds,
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

  /// Настоящая задержка: запрос в интернет через сервер. -1, если не прошёл.
  Future<int> delay(Map<String, dynamic> server) async {
    Process? p;
    Directory? dir;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = free.port;
      await free.close();
      final config = {...server};
      config['inbounds'] = [
        {'listen': '127.0.0.1', 'port': port, 'protocol': 'http'}
      ];
      // Без правил обхода, чтобы тестовый запрос не ушёл напрямую
      if (config['routing']?['balancers'] == null) config.remove('routing');
      dir = await Directory.systemTemp.createTemp('ping');
      final file = File('${dir.path}/c.json');
      await file.writeAsString(jsonEncode(config));
      p = await Process.start(_bin, ['run', '-c', file.path]);
      p.stdout.drain<void>();
      p.stderr.drain<void>();
      await Future.delayed(const Duration(milliseconds: 700));
      client.findProxy = (_) => 'PROXY 127.0.0.1:$port';
      final watch = Stopwatch()..start();
      final request = await client
          .getUrl(Uri.parse('http://www.gstatic.com/generate_204'))
          .timeout(const Duration(seconds: 6));
      final response = await request.close().timeout(const Duration(seconds: 6));
      return response.statusCode == 204 ? watch.elapsedMilliseconds : -1;
    } catch (_) {
      return -1;
    } finally {
      client.close(force: true);
      p?.kill();
      await dir?.delete(recursive: true);
    }
  }

  Future<void> start(Map<String, dynamic> server) async {
    final dir = await Directory.systemTemp.createTemp('boost');
    final config = File('${dir.path}/config.json');
    await config.writeAsString(jsonEncode(server));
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
