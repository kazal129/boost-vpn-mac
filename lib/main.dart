import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:http/http.dart' as http;
import 'package:tray_manager/tray_manager.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';
import 'account.dart';
import 'glass.dart';
import 'pages.dart';
import 'proxy.dart';
import 'store.dart';

const api = 'https://lk.internetbooster.org/api/cabinet';
final store = Store();
const accent = Color(0xFF7EA3F0);
final theme = ValueNotifier(ThemeMode.system);

ThemeData look(bool dark) => ThemeData(
    filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
            minimumSize: const Size(0, 50),
            shape: const StadiumBorder(),
            textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
    dividerTheme: DividerThemeData(
        space: 1, color: Colors.grey.withOpacity(0.18), indent: 56),
    scaffoldBackgroundColor: Colors.transparent,
    appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent, scrolledUnderElevation: 0),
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
          builder: (_, child) => Stack(children: [
                const Positioned.fill(child: Aurora()),
                child!,
              ]),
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
  bool busy = true, loggedIn = false, tray = true;
  int page = 0, unread = 0;
  bool expanded = false;
  Timer? timer;
  final proxy = Proxy();
  List<Server> servers = [];
  int selected = 0;
  // нет ключа: не проверяли; -1: не отвечает
  final pings = <int, int>{};
  final testing = <int>{};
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
    timer = Timer.periodic(const Duration(seconds: 60), (_) => checkUnread());
    run(() async {
      await proxy.cleanup();
      // обновляем путь, если приложение переместили
      if (Autostart.enabled) await Autostart.set(true);
      tray = await store.read(key: 'tray') != 'off';
      await syncTray();
      if (await store.read(key: 'access') != null) {
        await load();
        await loadServers();
        await checkUnread();
      }
    });
  }

  Future<void> checkUnread() async {
    if (!loggedIn) return;
    try {
      final r = await call('GET', '/tickets/notifications/unread-count');
      if (mounted) setState(() => unread = (r['unread_count'] ?? r['count'] ?? 0) as int);
    } catch (_) {}
  }

  Future<void> syncTray() async {
    if (!tray) return trayManager.destroy();
    await trayManager.setIcon(
        proxy.running ? 'assets/tray_on.png' : 'assets/tray_off.png');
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
    if (data['refresh_token'] != null) {
      await store.write(key: 'refresh', value: data['refresh_token']);
    }
  }

  /// Системное окно входа: закрывается само, когда сайт вернёт boostvpn://
  Future<void> login() async {
    final random = Random.secure();
    final state = List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
    final result = await FlutterWebAuth2.authenticate(
        url: 'https://lk.internetbooster.org/app-login.html?state=$state',
        callbackUrlScheme: 'boostvpn');
    final answer = Uri.parse(result).queryParameters;
    final token = answer['refresh_token'];
    if (answer['state'] != state || token == null) {
      throw Exception('Вход не подтверждён. Попробуйте ещё раз');
    }
    final r = await post('/auth/refresh', {'refresh_token': token});
    if (r.statusCode != 200) {
      throw Exception('Кабинет не принял вход (${r.statusCode})');
    }
    await store.write(key: 'refresh', value: token);
    await save(r);
    await windowManager.show();
    await windowManager.focus();
    await load();
    await loadServers();
    await checkUnread();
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
    pings.clear();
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
    page = 0;
    unread = 0;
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
    return Glass(
        on: on,
        child: InkWell(
            borderRadius: BorderRadius.circular(24),
            onTap: tap,
            child: Padding(padding: const EdgeInsets.all(18), child: child)));
  }

  Future<void> ping() async {
    if (testing.isNotEmpty) return;
    final list = [...servers];
    setState(() {
      pings.clear();
      testing.addAll([for (var i = 0; i < list.length; i++) i]);
    });
    // по четыре сервера за раз, чтобы замеры не мешали друг другу
    for (var from = 0; from < list.length; from += 4) {
      await Future.wait([
        for (var i = from; i < min(from + 4, list.length); i++)
          proxy.delay(list[i].config).then((ms) {
            if (mounted) {
              setState(() {
                testing.remove(i);
                pings[i] = ms;
              });
            }
          })
      ]);
    }
  }

  Widget pingView(int i) {
    final ms = pings[i];
    return AnimatedSwitcher(
        duration: const Duration(milliseconds: 450),
        transitionBuilder: (child, a) => FadeTransition(
            opacity: a,
            child: ScaleTransition(
                scale: CurvedAnimation(parent: a, curve: Curves.easeOutBack),
                child: child)),
        child: testing.contains(i)
            ? const SizedBox.square(
                key: ValueKey('wait'),
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2.5, strokeCap: StrokeCap.round))
            : Text(
                ms == null ? '' : ms < 0 ? 'Не работает' : '$ms мс',
                key: ValueKey('$i:$ms'),
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: ms == null || ms < 0
                        ? Colors.redAccent
                        : ms < 500
                            ? Colors.green
                            : ms < 1200 ? Colors.orange : Colors.deepOrange)));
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
        SizedBox(
        width: double.infinity,
        child: DefaultTextStyle.merge(
            textAlign: TextAlign.center, child: Column(children: w)));
    return [
      PowerButton(
          on: proxy.running,
          busy: busy,
          tap: busy ? null : () => run(toggle)),
      Center(
          child: Text(proxy.running ? 'Подключено' : 'Нажмите, чтобы подключиться',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
      if (servers.isNotEmpty)
        Glass(
            child: Column(children: [
          ListTile(
              dense: true,
              leading: const Icon(CupertinoIcons.globe, color: accent),
              title: Text(servers[selected].name,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                pingView(selected),
                IconButton(
                    tooltip: 'Проверить пинг',
                    icon: const Icon(CupertinoIcons.speedometer, size: 20),
                    onPressed: testing.isEmpty ? ping : null),
                AnimatedRotation(
                    turns: expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 250),
                    child: const Icon(CupertinoIcons.chevron_down, size: 16)),
              ]),
              onTap: () => setState(() => expanded = !expanded)),
          AnimatedSize(
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: !expanded
                  ? const SizedBox(width: double.infinity)
                  : ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 260),
                      child: ListView(shrinkWrap: true, children: [
                        for (var i = 0; i < servers.length; i++)
                          ListTile(
                              dense: true,
                              visualDensity: VisualDensity.compact,
                              leading: Icon(
                                  i == selected
                                      ? CupertinoIcons.checkmark_circle_fill
                                      : CupertinoIcons.circle,
                                  size: 18,
                                  color: i == selected ? accent : Colors.grey),
                              title: Text(servers[i].name),
                              trailing: pingView(i),
                              onTap: busy
                                  ? null
                                  : () {
                                      setState(() => expanded = false);
                                      run(() => pick(i));
                                    }),
                      ]))),
        ])),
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
      box(Row(children: [
        const Icon(CupertinoIcons.star_circle_fill, color: accent, size: 32),
        const SizedBox(width: 16),
        Expanded(child: column([big('Моя подписка'), const Text('Тарифы, баланс, поддержка')])),
        const Icon(CupertinoIcons.chevron_forward),
      ]), tap: () => setState(() => page = 1)),
      IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(child: box(column([label('Тариф'), big('${s['tariff_name'] ?? '-'}'.trim()), Text('до $date')]))),
        const SizedBox(width: 12),
        Expanded(child: box(column([label('Осталось'), big('${s['days_left']} дн.'), Text('устройств до ${s['device_limit']}')]))),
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
        box(SwitchListTile.adaptive(
            title: const Text('Значок в строке меню'),
            subtitle: const Text('Окно закрывается, приложение остаётся в трее'),
            value: tray,
            onChanged: (v) => run(() async {
                  tray = v;
                  await store.write(key: 'tray', value: v ? 'on' : 'off');
                }))),
        box(SwitchListTile.adaptive(
            title: const Text('Запускать при входе в систему'),
            value: Autostart.enabled,
            onChanged: (v) => run(() => Autostart.set(v)))),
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
              const Text('Добро пожаловать в Boost VPN',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              const Text('Откроется окно входа. Войдите и нажмите «Открыть приложение».',
                  textAlign: TextAlign.center),
              const SizedBox(height: 24),
              FilledButton.icon(
                  onPressed: busy ? null : () => run(login),
                  icon: const Icon(CupertinoIcons.globe),
                  label: const Text('Войти через Google')),
            ])),
          ]
        : switch (page) {
            1 => [
                Account(
                    api: call,
                    link: (sub?['subscription'] as Map?)?['hide_subscription_link'] == true
                        ? null
                        : (sub?['subscription'] as Map?)?['subscription_url'] as String?,
                    autopay: (sub?['subscription'] as Map?)?['autopay_enabled'] == true,
                    changed: () async {
                      await load();
                      if (mounted) setState(() {});
                    })
              ],
            2 => [News(api: call)],
            3 => options(),
            _ => dashboard(),
          };
    return Scaffold(
      extendBody: true,
      appBar: AppBar(
          centerTitle: true,
          toolbarHeight: 68,
          leading: loggedIn
              ? IconButton(
                  tooltip: 'Обновить',
                  icon: const Icon(CupertinoIcons.arrow_clockwise),
                  onPressed: busy
                      ? null
                      : () => run(() async {
                            await load();
                            if (!proxy.running) await loadServers();
                            await checkUnread();
                          }))
              : null,
          title: Row(mainAxisSize: MainAxisSize.min, children: [
            ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.network('$api/branding/favicon',
                    width: 36,
                    height: 36,
                    errorBuilder: (_, __, ___) =>
                        Image.asset('assets/icon.png', width: 36, height: 36))),
            const SizedBox(width: 10),
            const Text('Boost VPN',
                style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.4)),
            if (tariffBadge() case final badge?)
              Padding(padding: const EdgeInsets.only(left: 8), child: badge),
          ]),
          actions: [
            if (loggedIn)
              IconButton(
                  tooltip: 'Уведомления',
                  icon: Badge(
                      isLabelVisible: unread > 0,
                      label: Text('$unread'),
                      child: const Icon(CupertinoIcons.bell_fill)),
                  onPressed: () async {
                    await showNotifications(context, call);
                    await checkUnread();
                  }),
            const SizedBox(width: 8),
          ]),
      bottomNavigationBar: loggedIn ? navigation() : null,
      body: Center(
          child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                  key: ValueKey(page),
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 120),
                  children: [
                    if (busy) const LinearProgressIndicator(),
                    if (error != null)
                      Text(error!, style: const TextStyle(color: Colors.redAccent)),
                    for (final w in items)
                      Padding(padding: const EdgeInsets.only(bottom: 12), child: w),
                  ]))),
    );
  }

  /// Значок берётся из эмодзи в названии тарифа, например 💎.
  Widget? tariffBadge() {
    final s = sub?['subscription'] as Map?;
    final name = '${s?['tariff_name'] ?? ''}'.trim();
    if (!loggedIn || s?['is_active'] != true || name.isEmpty) return null;
    final emoji = RegExp(r'\p{Extended_Pictographic}', unicode: true).firstMatch(name);
    return Tooltip(
        message: name,
        child: emoji != null
            ? Text(emoji[0]!, style: const TextStyle(fontSize: 22))
            : const Icon(CupertinoIcons.star_fill, color: accent, size: 20));
  }

  Widget navigation() {
    const tabs = [
      (CupertinoIcons.house_fill, 'Главная'),
      (CupertinoIcons.creditcard_fill, 'Подписка'),
      (CupertinoIcons.news_solid, 'Новости'),
      (CupertinoIcons.gear_alt_fill, 'Настройки'),
    ];
    return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Glass(
                    child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Row(children: [
                          for (var i = 0; i < tabs.length; i++)
                            Expanded(
                                child: InkWell(
                                    borderRadius: BorderRadius.circular(18),
                                    onTap: () => setState(() => page = i),
                                    child: AnimatedContainer(
                                        duration: const Duration(milliseconds: 300),
                                        curve: Curves.easeOutCubic,
                                        padding: const EdgeInsets.symmetric(vertical: 8),
                                        decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(18),
                                            color: accent.withOpacity(page == i ? 0.22 : 0)),
                                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                                          Icon(tabs[i].$1,
                                              color: page == i ? accent : Colors.grey),
                                          Text(tabs[i].$2,
                                              style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color: page == i ? accent : Colors.grey)),
                                        ])))),
                        ]))))));
  }
}
