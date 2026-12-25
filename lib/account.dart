import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

typedef Api = Future<dynamic> Function(String method, String path, [Map? body]);

String rub(dynamic kopeks) => '${((kopeks as num? ?? 0) / 100).toStringAsFixed(2)} ₽';

/// Баланс, продление, устройства и промокод.
class Account extends StatefulWidget {
  const Account({super.key, required this.api, required this.autopay, required this.changed});
  final Api api;
  final bool autopay;
  final Future<void> Function() changed;
  @override
  State<Account> createState() => _AccountState();
}

class _AccountState extends State<Account> {
  dynamic balance, periods, methods, devices;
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
    periods = await get('/subscription/renewal-options');
    methods = await get('/balance/payment-methods');
    devices = await get('/subscription/devices');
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

  Widget section(String title, List<Widget> rows) => Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            ...rows,
          ])));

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

  @override
  Widget build(BuildContext context) {
    final list = devices is Map ? devices['devices'] as List? ?? [] : [];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (busy) const LinearProgressIndicator(),
      for (final n in notes) Text(n, style: const TextStyle(color: Colors.redAccent)),
      section('Баланс: ${balance == null ? '…' : rub(balance['balance_kopeks'])}', [
        TextField(controller: amount, decoration: const InputDecoration(labelText: 'Сумма пополнения, ₽')),
        Wrap(spacing: 8, children: [
          for (final m in methods is List ? methods : [])
            OutlinedButton(onPressed: () => topUp('${m['id']}'), child: Text('${m['name']}')),
        ]),
        TextButton(onPressed: () => act(() async {}), child: const Text('Обновить')),
      ]),
      section('Продлить подписку', [
        for (final p in periods is List ? periods : [])
          ListTile(
              title: Text('${p['period_days']} дней'),
              trailing: Text(rub(p['price_kopeks'])),
              onTap: () async {
                if (await sure('Списать ${rub(p['price_kopeks'])} с баланса за ${p['period_days']} дней?')) {
                  await act(() => widget.api('POST', '/subscription/renew', {'period_days': p['period_days']}));
                }
              }),
        SwitchListTile(
            title: const Text('Автопродление с баланса'),
            value: autopay,
            onChanged: (v) => act(() async {
                  await widget.api('PATCH', '/subscription/autopay', {'enabled': v});
                  autopay = v;
                })),
      ]),
      section('Устройства', [
        for (final d in list)
          ListTile(
              title: Text('${d['device_model'] ?? d['platform'] ?? 'Устройство'}'),
              subtitle: Text('${d['platform'] ?? ''}'),
              trailing: IconButton(
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    if (await sure('Отключить это устройство?')) {
                      await act(() => widget.api('DELETE', '/subscription/devices/${Uri.encodeComponent('${d['hwid']}')}'));
                    }
                  })),
        if (list.isEmpty) const Text('Список пуст'),
      ]),
      section('Промокод', [
        TextField(controller: promo, decoration: const InputDecoration(labelText: 'Код')),
        TextButton(
            onPressed: () => act(() async {
                  await widget.api('POST', '/promocode/activate', {'code': promo.text.trim()});
                  promo.clear();
                  say('Промокод принят');
                }),
            child: const Text('Активировать')),
      ]),
    ]);
  }
}
