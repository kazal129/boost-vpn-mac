import 'package:flutter/material.dart';
import 'account.dart' show Api;
import 'glass.dart';

String day(dynamic v) => '${v ?? ''}'.split('T').first.split('-').reversed.join('.');

String plain(String html) => html
    .replaceAll(RegExp(r'<br\s*/?>|</p>|</h\d>|</li>|</div>'), '\n')
    .replaceAll(RegExp(r'<[^>]+>'), '')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&amp;', '&')
    .trim();

List asList(dynamic d) => d is List ? d : (d is Map ? d['items'] as List? ?? [] : []);

/// Лента статей из раздела «Новости» админки кабинета.
class News extends StatefulWidget {
  const News({super.key, required this.api});
  final Api api;
  @override
  State<News> createState() => _NewsState();
}

class _NewsState extends State<News> {
  late Future<dynamic> feed = widget.api('GET', '/news');

  Future<void> open(Map item) async {
    try {
      final a = await widget.api('GET', '/news/${item['slug']}');
      if (!mounted) return;
      await showDialog(
          context: context,
          builder: (c) => AlertDialog(
                  title: Text('${a['title']}'),
                  content: SizedBox(
                      width: 560,
                      child: SingleChildScrollView(
                          child: SelectableText(plain('${a['content'] ?? ''}')))),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c), child: const Text('Закрыть'))
                  ]));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
      future: feed,
      builder: (_, s) {
        if (s.hasError) return Text('${s.error}');
        if (s.connectionState != ConnectionState.done) return const LinearProgressIndicator();
        final list = asList(s.data);
        if (list.isEmpty) return const Center(child: Text('Новостей пока нет'));
        return Column(children: [
          for (final n in list)
            Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Glass(
                    child: ListTile(
                        contentPadding: const EdgeInsets.all(18),
                        title: Text('${n['title']}',
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17)),
                        subtitle: Text(
                            '${day(n['published_at'])}\n${plain('${n['excerpt'] ?? ''}')}'),
                        onTap: () => open(n as Map)))),
        ]);
      });
}

/// Уведомления по обращениям в поддержку, как колокольчик на сайте.
Future<void> showNotifications(BuildContext context, Api api) async {
  try {
    final list = asList(await api('GET', '/tickets/notifications'));
    if (!context.mounted) return;
    await showDialog(
        context: context,
        builder: (c) => AlertDialog(
                title: const Text('Уведомления'),
                content: SizedBox(
                    width: 420,
                    child: list.isEmpty
                        ? const Text('Уведомлений нет')
                        : ListView(shrinkWrap: true, children: [
                            for (final n in list)
                              ListTile(
                                  leading: Icon(Icons.circle,
                                      size: 10,
                                      color: n['is_read'] == true
                                          ? Colors.transparent
                                          : const Color(0xFF7EA3F0)),
                                  title: Text('${n['message']}'),
                                  subtitle: Text(day(n['created_at']))),
                          ])),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c), child: const Text('Закрыть'))
                ]));
    await api('POST', '/tickets/notifications/read-all');
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }
}
