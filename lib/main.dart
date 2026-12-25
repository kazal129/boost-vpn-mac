import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui';
import 'proxy.dart';
import 'config.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

const api = 'https://lk.internetbooster.org/api/cabinet';
const store = FlutterSecureStorage(
    mOptions: MacOsOptions(useDataProtectionKeyChain: false));

void main() => runApp(MaterialApp(
      title: 'Boost VPN',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
          colorSchemeSeed: const Color(0xFF2F6BFF), brightness: Brightness.dark),
      home: const Home(),
    ));

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  Map<String, dynamic>? sub;
  String? error;
  bool busy = true;
  bool loggedIn = false;
  final proxy = Proxy();
  List<Server> servers = [];
  int selected = 0;
  late final AppLifecycleListener lifecycle;
  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(onExitRequested: () async {
      await proxy.stop();
      return AppExitResponse.exit;
    });
    run(() async {
      await proxy.cleanup();
      if (await store.read(key: 'access') != null) await load();
    });
  }

  Future<void> run(Future<void> Function() job) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await job();
    } catch (e) {
      error = '$e'.replaceFirst('Exception: ', '');
    }
    if (mounted) setState(() => busy = false);
  }

  Future<http.Response> post(String path, Map body) => http
      .post(Uri.parse('$api$path'),
          headers: {'Content-Type': 'application/json'}, body: jsonEncode(body))
      .timeout(const Duration(seconds: 20));

  Future<void> save(http.Response r) async {
    final data = jsonDecode(utf8.decode(r.bodyBytes));
    await store.write(key: 'access', value: data['access_token']);
    await store.write(key: 'refresh', value: data['refresh_token']);
  }

  Future<void> login() async {
    final r = await post('/auth/deeplink/request', {});
    if (r.statusCode != 200) {
      throw Exception('Кабинет не выдал код входа (${r.statusCode})');
    }
    final data = jsonDecode(utf8.decode(r.bodyBytes));
    final token = data['token'] as String;
    final end = DateTime.now()
        .add(Duration(seconds: (data['expires_in'] as num?)?.toInt() ?? 300));
    final opened = await launchUrl(
        Uri.parse('https://t.me/$bot?start=webauth_$token'),
        mode: LaunchMode.externalApplication);
    if (!opened) throw Exception('Не удалось открыть Telegram');

    var last = 0;
    while (mounted && DateTime.now().isBefore(end)) {
      await Future.delayed(const Duration(seconds: 3));
      try {
        final p = await post('/auth/deeplink/poll', {'token': token});
        last = p.statusCode;
        if (p.statusCode == 200 &&
            jsonDecode(utf8.decode(p.bodyBytes))['access_token'] != null) {
          await save(p);
          await load();
          return;
        }
      } catch (_) {
        // Пока приложение в фоне, запрос может не пройти: пробуем ещё раз
        if (loggedIn) rethrow;
      }
    }
    throw Exception('Вход не подтверждён (код $last). Попробуйте ещё раз');
  }

  Future<http.Response> getSub() async => http.get(
      Uri.parse('$api/subscription'), headers: {
        'Authorization': 'Bearer ${await store.read(key: 'access')}'
      }).timeout(const Duration(seconds: 20));

  Future<void> load() async {
    var r = await getSub();
    if (r.statusCode == 401) {
      final t = await post('/auth/refresh',
          {'refresh_token': await store.read(key: 'refresh')});
      if (t.statusCode != 200) {
        await logout();
        throw Exception('Войдите снова');
      }
      await save(t);
      r = await getSub();
    }
    loggedIn = true;
    if (r.statusCode != 200) {
      throw Exception('Ошибка подписки (код ${r.statusCode})');
    }
    sub = Map<String, dynamic>.from(jsonDecode(utf8.decode(r.bodyBytes)));
  }

  Future<String> deviceId() async {
    var id = await store.read(key: 'hwid');
    if (id == null) {
      final r = Random.secure();
      id = List.generate(16, (_) => r.nextInt(16).toRadixString(16)).join();
      await store.write(key: 'hwid', value: id);
    }
    return id;
  }

  Future<void> loadServers() async {
    final link = (sub?['subscription'] as Map?)?['subscription_url'] as String?;
    if (link == null) throw Exception('Нет ссылки подписки');
    final r = await http.get(Uri.parse(link), headers: {
      'User-Agent': 'v2rayNG/1.10.0',
      'x-hwid': await deviceId(),
      'x-device-os': 'macOS',
    }).timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) {
      throw Exception('Серверы не получены (${r.statusCode})');
    }
    servers = parseSubscription(utf8.decode(r.bodyBytes));
    selected = 0;
    if (servers.isEmpty) {
      final text = utf8.decode(r.bodyBytes).trim();
      throw Exception('Серверы не распознаны: ${r.headers['content-type']}, '
          '${text.length} симв., начало «${text.substring(0, min(12, text.length))}»');
    }
  }

  Future<void> toggle() async {
    if (proxy.running) {
      await proxy.stop();
      return;
    }
    if (servers.isEmpty) await loadServers();
    await proxy.start(servers[selected].config);
  }

  Future<void> logout() async {
    await proxy.stop();
    final id = await deviceId();
    await store.deleteAll();
    await store.write(key: 'hwid', value: id);
    servers = [];
    loggedIn = false;
    sub = null;
  }

  Future<void> openCabinet() => launchUrl(
      Uri.parse('https://lk.internetbooster.org'),
      mode: LaunchMode.externalApplication);

  List<Widget> home() {
    final s = sub?['subscription'] as Map?;
    final renew = FilledButton.tonal(
        onPressed: openCabinet,
        child: Text(s == null ? 'Выбрать тариф' : 'Продлить в кабинете'));
    if (sub == null) return [];
    if (s == null) return [const Text('Подписки пока нет'), renew];

    final active = s['is_active'] == true;
    final end = DateTime.tryParse('${s['end_date']}')?.toLocal();
    final date = end == null
        ? ''
        : '${'${end.day}'.padLeft(2, '0')}.${'${end.month}'.padLeft(2, '0')}.${end.year}';
    final limit = (s['traffic_limit_gb'] as num?) ?? 0;
    final used = (s['traffic_used_gb'] as num?) ?? 0;
    final link = s['subscription_url'] as String?;
    Widget row(String a, String b) => ListTile(title: Text(a), trailing: Text(b));

    return [
      Center(
          child: SizedBox.square(
              dimension: 144,
              child: FilledButton(
                  onPressed: busy ? null : () => run(toggle),
                  style: FilledButton.styleFrom(
                      shape: const CircleBorder(),
                      backgroundColor: proxy.running ? Colors.green : null),
                  child: const Icon(Icons.power_settings_new, size: 64)))),
      const SizedBox(height: 12),
      Text(proxy.running ? 'Подключено' : 'Нажмите, чтобы подключиться',
          textAlign: TextAlign.center),
      if (servers.isEmpty)
        TextButton(
            onPressed: busy ? null : () => run(loadServers),
            child: const Text('Выбрать сервер'))
      else
        DropdownButton<int>(
            isExpanded: true,
            value: selected,
            items: [
              for (var i = 0; i < servers.length; i++)
                DropdownMenuItem(value: i, child: Text(servers[i].name))
            ],
            onChanged:
                proxy.running ? null : (i) => setState(() => selected = i!)),
      const SizedBox(height: 16),
      Card(
          child: Column(children: [
        row('${s['tariff_name'] ?? 'Тариф'}'.trim(),
            active ? 'Активна' : 'Не активна'),
        row('Осталось дней', '${s['days_left']}'),
        row('Действует до', date),
        row('Трафик', limit == 0 ? '$used ГБ из ∞' : '$used из $limit ГБ'),
        row('Устройств', 'до ${s['device_limit']}'),
      ])),
      const SizedBox(height: 16),
      renew,
      if (link != null && s['hide_subscription_link'] != true)
        TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: link));
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Ссылка скопирована')));
              }
            },
            child: const Text('Скопировать ссылку для Happ / INCY')),
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Boost VPN'), actions: [
          if (loggedIn)
            IconButton(
                icon: const Icon(Icons.logout),
                tooltip: 'Выйти',
                onPressed: () => run(logout)),
        ]),
        body: ListView(padding: const EdgeInsets.all(24), children: [
          if (busy) const LinearProgressIndicator(),
          if (error != null) Text(error!),
          if (!loggedIn) ...[
            const Text('Нажмите кнопку, затем «Старт» в боте и вернитесь сюда.'),
            const SizedBox(height: 24),
            FilledButton(
                onPressed: busy ? null : () => run(login),
                child: const Text('Войти через Telegram')),
          ] else ...[
            ...home(),
            const SizedBox(height: 8),
            TextButton(
                onPressed: busy ? null : () => run(load),
                child: const Text('Обновить')),
          ],
        ]),
      );
}
