import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:tray_manager/tray_manager.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';
import 'account.dart';
import 'config.dart';
import 'proxy.dart';

const api = 'https://lk.internetbooster.org/api/cabinet';
const store = FlutterSecureStorage(
    mOptions: MacOsOptions(useDataProtectionKeyChain: false));
const accent = Color(0xFF7EA3F0);
final theme = ValueNotifier(ThemeMode.system);

ThemeData look(bool dark) => ThemeData(
    colorScheme: ColorScheme.fromSeed(
            seedColor: accent,
            brightness: dark ? Brightness.dark : Brightness.light)
        .copyWith(
            surface: Color(dark ? 0xFF0E111C : 0xFFF3F5FA),
            surfaceContainer: Color(dark ? 0xFF181B26 : 0xFFFFFFFF),
            outlineVariant: Color(dark ? 0xFF272C3B : 0xFFDDE2EE)));

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();
  await windowManager.setPreventClose(true);
  await windowManager.setMinimumSize(const Size(520, 640));
  final saved = await store.read(key: 'theme');
  theme.value = ThemeMode.values.asNameMap()[saved] ?? ThemeMode.system;
  runApp(ValueListenableBuilder(
      valueListenable: theme,
      builder: (_, mode, __) => MaterialApp(
          title: 'Boost VPN',
          debugShowCheckedModeBanner: false,
          theme: look(false),
          darkTheme: look(true),
          themeMode: mode,
          home: const Home())));
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with TrayListener, WindowListener {
  Map<String, dynamic>? sub;
  String? error;
  bool busy = true, loggedIn = false, settings = false, account = false, tray = true;
  final proxy = Proxy();
  List<Server> servers = [];
  int selected = 0;
  late final AppLifecycleListener lifecycle;

  @override
  void initState() {
    super.initState();
    trayManager.addListener(this);
    windowManager.addListener(this);
    lifecycle = AppLifecycleListener(onExitRequested: () async {
      await proxy.stop();
      return AppExitResponse.exit;
    });
    run(() async {
      await proxy.cleanup();
      tray = await store.read(key: 'tray') != 'off';
      await syncTray();
      if (await store.read(key: 'access') != null) {
        await load();
        await loadServers();
      }
    });
  }

  Future<void> syncTray() async {
    if (!tray) return trayManager.destroy();
    await trayManager.setIcon('assets/icon.png');
    await trayManager.setContextMenu(Menu(items: [
      if (loggedIn) ...[
        MenuItem(key: 'toggle', label: proxy.running ? 'Отключить VPN' : 'Включить VPN'),
        MenuItem.separator(),
        for (var i = 0; i < servers.length; i++)
          MenuItem.checkbox(key: 's$i', label: servers[i].name, checked: i == selected),
        MenuItem.separator(),
      ],
      MenuItem(key: 'open', label: 'Открыть Boost VPN'),
      MenuItem(key: 'quit', label: 'Выйти из приложения'),
    ]));
  }

  @override
  void onTrayIconMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem item) {
    final key = item.key ?? '';
    if (key == 'open') {
      windowManager.show();
    } else if (key == 'quit') {
      quit();
    } else if (!busy) {
      run(key == 'toggle' ? toggle : () => pick(int.parse(key.substring(1))));
    }
  }

  @override
  void onWindowClose() => tray ? windowManager.hide() : quit();

  Future<void> quit() async {
    await proxy.stop();
    await trayManager.destroy();
    exit(0);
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
    await syncTray();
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
          await loadServers();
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
    if (proxy.running) return proxy.stop();
    if (servers.isEmpty) await loadServers();
    await proxy.start(servers[selected].config);
  }

  Future<dynamic> call(String method, String path, [Map? body]) async {
    Future<http.Response> send() async {
      final q = http.Request(method, Uri.parse('$api$path'));
      q.headers['Authorization'] = 'Bearer ${await store.read(key: 'access')}';
      if (body != null) {
        q.headers['Content-Type'] = 'application/json';
        q.body = jsonEncode(body);
      }
      return http.Response.fromStream(
          await q.send().timeout(const Duration(seconds: 20)));
    }

    var r = await send();
    if (r.statusCode == 401) {
      await load();
      r = await send();
    }
    final text = utf8.decode(r.bodyBytes);
    if (r.statusCode >= 300) {
      throw Exception('$path: ${r.statusCode} $text');
    }
    return text.isEmpty ? null : jsonDecode(text);
  }

  Future<void> logout() async {
    await proxy.stop();
    final id = await deviceId();
    await store.deleteAll();
    await store.write(key: 'hwid', value: id);
    await store.write(key: 'theme', value: theme.value.name);
    await store.write(key: 'tray', value: tray ? 'on' : 'off');
    servers = [];
    sub = null;
    loggedIn = false;
    settings = false;
    account = false;
  }

  Future<void> openCabinet() => launchUrl(
      Uri.parse('https://lk.internetbooster.org'),
      mode: LaunchMode.externalApplication);

  Future<void> pick(int i) async {
    final was = proxy.running;
    await proxy.stop();
    selected = i;
    if (was) await proxy.start(servers[i].config);
  }

  Widget box(Widget child, {bool on = false, VoidCallback? tap}) {
    final c = Theme.of(context).colorScheme;
    return Material(
        color: c.surfaceContainer,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(
                color: on ? accent : c.outlineVariant, width: on ? 2 : 1)),
        child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: tap,
            child: Padding(padding: const EdgeInsets.all(18), child: child)));
  }

  Widget label(String t) => Text(t.toUpperCase(),
      style: const TextStyle(fontSize: 11, letterSpacing: 1.2, color: Colors.grey));

  Widget big(String t) =>
      Text(t, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700));

  List<Widget> dashboard() {
    final s = sub?['subscription'] as Map?;
    if (s == null) {
      return [
        box(big('Подписки пока нет')),
        FilledButton(onPressed: openCabinet, child: const Text('Выбрать тариф'))
      ];
    }
    final end = DateTime.tryParse('${s['end_date']}')?.toLocal();
    final date = end == null
        ? ''
        : '${'${end.day}'.padLeft(2, '0')}.${'${end.month}'.padLeft(2, '0')}.${end.year}';
    final limit = (s['traffic_limit_gb'] as num?) ?? 0;
    final used = (s['traffic_used_gb'] as num?) ?? 0;
    Widget column(List<Widget> w) =>
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: w);
    return [
      box(column([
        label(limit == 0 ? '● Безлимит' : '● Лимит $limit ГБ'),
        big('Расход трафика'),
        Text('$used ГБ израсходовано'),
        const SizedBox(height: 12),
        LinearProgressIndicator(
            value: limit == 0 ? 1 : (used / limit).clamp(0, 1).toDouble(),
            minHeight: 10,
            color: accent,
            borderRadius: BorderRadius.circular(8)),
      ])),
      box(
          Row(children: [
            Icon(Icons.power_settings_new,
                size: 36, color: proxy.running ? Colors.greenAccent.shade700 : accent),
            const SizedBox(width: 16),
            Expanded(child: big(proxy.running ? 'Подключено' : 'Подключиться')),
          ]),
          on: proxy.running,
          tap: busy ? null : () => run(toggle)),
      box(Row(children: [
        const Icon(Icons.workspace_premium_outlined, color: accent, size: 32),
        const SizedBox(width: 16),
        Expanded(child: column([big('Моя подписка'), const Text('Тарифы, баланс, поддержка')])),
        const Icon(Icons.chevron_right),
      ]), tap: () => setState(() => account = true)),
      Row(children: [
        Expanded(child: box(column([label('Тариф'), big('${s['tariff_name'] ?? '-'}'.trim()), Text('до $date')]))),
        const SizedBox(width: 12),
        Expanded(child: box(column([label('Осталось'), big('${s['days_left']} дн.'), Text('устройств до ${s['device_limit']}')]))),
      ]),
      label('Серверы'),
      Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: Column(children: [
            for (var i = 0; i < servers.length; i++) ...[
              if (i > 0) const Divider(height: 1),
              ListTile(
                  title: Text(servers[i].name),
                  selected: i == selected,
                  trailing: i == selected ? const Icon(Icons.check_circle) : null,
                  onTap: busy ? null : () => run(() => pick(i))),
            ]
          ])),
    ];
  }

  List<Widget> options() => [
        label('Тема'),
        SegmentedButton<ThemeMode>(
            segments: const [
              ButtonSegment(value: ThemeMode.system, label: Text('Авто')),
              ButtonSegment(value: ThemeMode.light, label: Text('Светлая')),
              ButtonSegment(value: ThemeMode.dark, label: Text('Тёмная')),
            ],
            selected: {theme.value},
            onSelectionChanged: (v) {
              setState(() => theme.value = v.first);
              store.write(key: 'theme', value: v.first.name);
            }),
        box(SwitchListTile(
            title: const Text('Значок в строке меню'),
            subtitle: const Text('Окно закрывается, приложение остаётся в трее'),
            value: tray,
            onChanged: (v) => run(() async {
                  tray = v;
                  await store.write(key: 'tray', value: v ? 'on' : 'off');
                }))),
        TextButton(
            onPressed: () => run(logout), child: const Text('Выйти из аккаунта')),
      ];

  @override
  Widget build(BuildContext context) {
    final items = !loggedIn
        ? [
            const SizedBox(height: 48),
            Center(child: Image.asset('assets/icon.png', width: 112)),
            box(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              big('Добро пожаловать в Boost VPN'),
              const SizedBox(height: 8),
              const Text('Нажмите кнопку, затем «Старт» в боте и вернитесь сюда.'),
              const SizedBox(height: 24),
              FilledButton.icon(
                  onPressed: busy ? null : () => run(login),
                  icon: const Icon(Icons.send),
                  label: const Text('Войти через Telegram')),
            ])),
          ]
        : settings
            ? options()
            : account
                ? [
                    Account(
                        api: call,
                        autopay: (sub?['subscription'] as Map?)?['autopay_enabled'] == true,
                        changed: () async {
                          await load();
                          if (mounted) setState(() {});
                        })
                  ]
                : dashboard();
    return Scaffold(
      appBar: AppBar(title: const Text('Boost VPN'), actions: [
        if (loggedIn) ...[
          IconButton(
              tooltip: 'Обновить',
              icon: const Icon(Icons.refresh),
              onPressed: busy
                  ? null
                  : () => run(() async {
                        await load();
                        if (!proxy.running) await loadServers();
                      })),
          IconButton(
              tooltip: settings ? 'Главная' : 'Настройки',
              icon: Icon(settings || account ? Icons.home_outlined : Icons.settings_outlined),
              onPressed: () => setState(() {
                    settings = !settings && !account;
                    account = false;
                  })),
        ]
      ]),
      body: Center(
          child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(padding: const EdgeInsets.all(20), children: [
                if (busy) const LinearProgressIndicator(),
                if (error != null) Text(error!, style: const TextStyle(color: Colors.redAccent)),
                for (final w in items)
                  Padding(padding: const EdgeInsets.only(bottom: 12), child: w),
              ]))),
    );
  }
}
