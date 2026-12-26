import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'glass.dart';

typedef Api = Future<dynamic> Function(String method, String path, [Map? body]);

String rub(dynamic kopeks) => '${((kopeks as num? ?? 0) / 100).toStringAsFixed(2)} ₽';

/// Баланс, продление, устройства и промокод.
class Account extends StatefulWidget {
  const Account({super.key, required this.api, required this.autopay, required this.changed, this.link});
  final String? link;
  final Api api;
  final bool autopay;
  final Future<void> Function() changed;
  @override
  State<Account> createState() => _AccountState();
}

class _AccountState extends State<Account> {
  dynamic balance, periods, methods, devices, options, traffic, referral, history, tickets, ticket;
  int tab = 0;
  final subject = TextEditingController(), message = TextEditingController();
  final notes = <String>[];
  final amount = TextEditingController(), promo = TextEditingController();
  bool busy = false;
  late bool autopay = widget.autopay;

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<dynamic> get(String path) async {
    try {
      return await widget.api('GET', path);
    } catch (e) {
      notes.add('$e');
      return null;
    }
  }

  Future<void> reload() async {
    notes.clear();
    balance = await get('/balance');
    if (tab == 0) {
      periods = await get('/subscription/renewal-options');
      options = await get('/subscription/purchase-options');
      traffic = await get('/subscription/traffic-packages');
      devices = await get('/subscription/devices');
    } else if (tab == 1) {
      methods = await get('/balance/payment-methods');
      history = await get('/balance/transactions');
    } else if (tab == 2) {
      tickets = await get('/tickets');
      if (ticket != null) ticket = await get('/tickets/${ticket['id']}');
    } else {
      referral = await get('/referral');
    }
    if (mounted) setState(() {});
  }

  void say(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> act(Future<void> Function() job) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await job();
      await widget.changed();
      await reload();
    } catch (e) {
      say('$e');
    }
    if (mounted) setState(() => busy = false);
  }

  Future<bool> sure(String question) async =>
      await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(title: Text(question), actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Отмена')),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Да')),
              ])) ??
      false;

  Widget section(String title, List<Widget> rows) {
    return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Glass(
            child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(title.toUpperCase(),
                      style: const TextStyle(fontSize: 12, letterSpacing: 1.2, color: Colors.grey)),
                  const SizedBox(height: 12),
                  ...rows,
                ]))));
  }

  Widget tile(String title, String sub, VoidCallback tap, {bool on = false}) {
    final c = Theme.of(context).colorScheme;
    return InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: busy ? null : tap,
            child: Ink(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                    color: c.onSurface.withOpacity(0.06),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: on ? const Color(0xFF7EA3F0) : c.outlineVariant)),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Text(title, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w700)),
                  Text(sub, textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
                ])));
  }

  /// Карточки равной ширины на всю строку.
  Widget grid(List<Widget> items) => LayoutBuilder(builder: (_, size) {
        final fit = size.maxWidth > 480 ? 3 : 2;
        final columns = items.isEmpty ? 1 : (items.length < fit ? items.length : fit);
        final width = (size.maxWidth - 10 * (columns - 1)) / columns - 0.1;
        return Wrap(
            alignment: WrapAlignment.center,
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final item in items) SizedBox(width: width, height: 76, child: item)
            ]);
      });

  Widget input(TextEditingController c, String hint) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
          controller: c,
          decoration: InputDecoration(
              labelText: hint,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)))));

  List items(dynamic data, [String key = 'items']) =>
      data is List ? data : (data is Map ? data[key] as List? ?? [] : []);

  Future<void> pay(String question, String path, Map body) async {
    if (await sure(question)) await act(() => widget.api('POST', path, body));
  }

  Future<void> chooseTariff(Map t) async {
    final current = options['subscription_status'] == 'active' && t['is_current'] != true;
    if (current) {
      try {
        final body = {'tariff_id': t['id']};
        final p = await widget.api('POST', '/subscription/tariff/switch/preview', body);
        final cost = p['upgrade_cost_kopeks'];
        if (cost == null) return say('Не удалось узнать стоимость смены');
        await pay('Сменить на «${t['name']}» за ${rub(cost)}?', '/subscription/tariff/switch', body);
      } catch (e) {
        say('$e');
      }
      return;
    }
    final period = await showDialog<Map>(
        context: context,
        builder: (c) => SimpleDialog(title: Text('${t['name']}'), children: [
              for (final p in items(t, 'periods'))
                SimpleDialogOption(
                    onPressed: () => Navigator.pop(c, p as Map),
                    child: Text('${p['days'] ?? p['period_days']} дней: ${rub(p['price_kopeks'])}')),
            ]));
    if (period == null) return;
    final days = period['days'] ?? period['period_days'];
    await pay('Списать ${rub(period['price_kopeks'])} за $days дней?',
        '/subscription/purchase-tariff', {'tariff_id': t['id'], 'period_days': days});
  }

  Future<void> topUp(String method) async {
    final sum = double.tryParse(amount.text.replaceAll(',', '.'));
    if (sum == null || sum <= 0) return say('Введите сумму');
    await act(() async {
      final r = await widget.api('POST', '/balance/topup',
          {'amount_kopeks': (sum * 100).round(), 'payment_method': method});
      await launchUrl(Uri.parse('${r['payment_url']}'), mode: LaunchMode.externalApplication);
      say('После оплаты нажмите «Обновить»');
    });
  }

  Future<void> copyLink(String message) async {
    await Clipboard.setData(ClipboardData(text: widget.link!));
    say(message);
  }

  Future<void> openIn(String scheme) async {
    var opened = false;
    try {
      opened = await launchUrl(Uri.parse('$scheme://add/${widget.link}'),
          mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!opened) await copyLink('Приложение не открылось. Ссылка скопирована');
  }

  List<Widget> subscription() => [
        if (widget.link != null)
          section('Перенести подписку', [
            grid([
              tile('Happ', 'Открыть', () => openIn('happ')),
              tile('INCY', 'Открыть', () => openIn('incy')),
              tile('Ссылка', 'Скопировать', () => copyLink('Ссылка скопирована')),
            ]),
          ]),
        section('Продлить', [
          grid([
            for (final p in items(periods))
              tile('${p['period_days']} дней', rub(p['price_kopeks']),
                  () => pay('Списать ${rub(p['price_kopeks'])} за ${p['period_days']} дней?',
                      '/subscription/renew', {'period_days': p['period_days']})),
          ]),
          SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Автопродление с баланса'),
              value: autopay,
              onChanged: (v) => act(() async {
                    await widget.api('PATCH', '/subscription/autopay', {'enabled': v});
                    autopay = v;
                  })),
        ]),
        section('Тарифы', [
          grid([
            for (final t in items(options, 'tariffs'))
              tile('${t['name']}', t['is_current'] == true ? 'Ваш тариф' : 'Выбрать',
                  () => chooseTariff(t as Map), on: t['is_current'] == true),
          ]),
        ]),
        if (items(traffic).isNotEmpty)
          section('Докупить трафик', [
            grid([
              for (final p in items(traffic))
                tile('${p['gb']} ГБ', rub(p['price_kopeks']),
                    () => pay('Докупить ${p['gb']} ГБ за ${rub(p['price_kopeks'])}?',
                        '/subscription/traffic', {'gb': p['gb']})),
            ]),
          ]),
        section('Устройства', [
          for (final d in items(devices, 'devices'))
            ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('${d['device_model'] ?? d['platform'] ?? 'Устройство'}'),
                subtitle: Text('${d['platform'] ?? ''}'),
                trailing: IconButton(
                    icon: const Icon(CupertinoIcons.trash),
                    onPressed: () async {
                      if (await sure('Отключить это устройство?')) {
                        await act(() => widget.api('DELETE',
                            '/subscription/devices/${Uri.encodeComponent('${d['hwid']}')}'));
                      }
                    })),
          grid([
            tile('+1 устройство', 'Узнать цену', () async {
              try {
                final p = await widget.api('GET', '/subscription/devices/price?devices=1');
                final cost = p['total_price_kopeks'];
                if (cost == null) return say('${p['reason'] ?? 'Докупка недоступна'}');
                await pay('Добавить устройство за ${rub(cost)}?',
                    '/subscription/devices/purchase', {'devices': 1});
              } catch (e) {
                say('$e');
              }
            }),
          ]),
        ]),
      ];

  List<Widget> money() => [
        section('Пополнить', [
          input(amount, 'Сумма, ₽'),
          grid([
            for (final m in items(methods))
              tile('${m['name']}', 'Оплатить', () => topUp('${m['id']}')),
          ]),
        ]),
        section('Промокод', [
          input(promo, 'Код'),
          FilledButton(
              onPressed: () => act(() async {
                    await widget.api('POST', '/promocode/activate', {'code': promo.text.trim()});
                    promo.clear();
                    say('Промокод принят');
                  }),
              child: const Text('Активировать')),
        ]),
        section('История', [
          for (final h in items(history))
            ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('${h['description'] ?? h['type']}'),
                subtitle: Text('${h['created_at']}'.split('T').first),
                trailing: Text(rub(h['amount_kopeks']))),
        ]),
      ];

  List<Widget> support() => [
        if (ticket == null) ...[
          section('Новое обращение', [
            input(subject, 'Тема'),
            input(message, 'Сообщение'),
            FilledButton(
                onPressed: () => act(() async {
                      await widget.api('POST', '/tickets',
                          {'title': subject.text.trim(), 'message': message.text.trim()});
                      subject.clear();
                      message.clear();
                    }),
                child: const Text('Отправить')),
          ]),
          section('Мои обращения', [
            for (final t in items(tickets))
              ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('${t['title']}'),
                  subtitle: Text('${t['status']}'),
                  onTap: () => act(() async => ticket = t)),
          ]),
        ] else
          section('${ticket['title']}', [
            for (final m in items(ticket, 'messages'))
              ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('${m['message_text'] ?? m['message'] ?? ''}'),
                  subtitle: Text(m['is_from_admin'] == true ? 'Поддержка' : 'Вы')),
            input(message, 'Ответ'),
            FilledButton(
                onPressed: () => act(() async {
                      await widget.api('POST', '/tickets/${ticket['id']}/messages',
                          {'message': message.text.trim()});
                      message.clear();
                    }),
                child: const Text('Отправить')),
            TextButton(
                onPressed: () => setState(() => ticket = null),
                child: const Text('← Все обращения')),
          ]),
      ];

  List<Widget> friends() {
    final link = '${referral?['referral_link'] ?? referral?['bot_referral_link'] ?? ''}';
    return [
      section('Приглашайте друзей', [
        Text('Приглашено: ${referral?['total_referrals'] ?? 0}'),
        Text('Заработано: ${rub(referral?['total_earnings_kopeks'])}'),
        const SizedBox(height: 12),
        SelectableText(link),
        FilledButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: link));
              say('Ссылка скопирована');
            },
            child: const Text('Скопировать ссылку')),
      ]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    const names = ['Подписка', 'Баланс', 'Поддержка', 'Рефералы'];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      CupertinoSlidingSegmentedControl<int>(
          groupValue: tab,
          padding: const EdgeInsets.all(4),
          children: {
            for (var i = 0; i < names.length; i++)
              i: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(names[i],
                      style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context).colorScheme.onSurface)))
          },
          thumbColor: Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF3A4260)
              : Colors.white,
          onValueChanged: (v) {
            setState(() => tab = v ?? 0);
            reload();
          }),
      const SizedBox(height: 12),
      if (busy) const LinearProgressIndicator(),
      for (final n in notes) Text(n, style: const TextStyle(color: Colors.redAccent)),
      Row(children: [
        Expanded(
            child: Text('Баланс: ${balance == null ? '…' : rub(balance['balance_kopeks'])}',
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700))),
        IconButton(icon: const Icon(CupertinoIcons.arrow_clockwise), onPressed: () => act(() async {})),
      ]),
      const SizedBox(height: 12),
      ...[subscription, money, support, friends][tab](),
    ]);
  }
}
