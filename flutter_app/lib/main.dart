import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:share_plus/share_plus.dart';

// Адрес сервера. 10.0.2.2 в эмуляторе Android = ваш компьютер.
// Можно переопределить: flutter run --dart-define=API_URL=https://...
const baseUrl = String.fromEnvironment('API_URL', defaultValue: 'http://10.0.2.2:8000');

class ApiError implements Exception {
  final int status;
  final String message;
  ApiError(this.status, this.message);
  @override
  String toString() => message;
}

class Api {
  static String? token;
  static Map<String, String> get _h => {
        'Content-Type': 'application/json',
        if (token != null) 'Authorization': 'Bearer $token',
      };

  static Future<dynamic> _req(String m, String path, [Object? body]) async {
    final uri = Uri.parse('$baseUrl$path');
    final req = http.Request(m, uri)..headers.addAll(_h);
    if (body != null) req.body = jsonEncode(body);
    http.Response r;
    try {
      r = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 10)));
    } catch (_) {
      throw ApiError(0, 'Нет связи с сервером');
    }
    if (r.statusCode >= 400) {
      var msg = 'Ошибка ${r.statusCode}';
      try {
        final d = jsonDecode(utf8.decode(r.bodyBytes))['detail'];
        if (d is String) msg = d;
        if (d is List) msg = d.map((e) => '${(e['loc'] as List).last}: ${e['msg']}').join('\n');
      } catch (_) {}
      throw ApiError(r.statusCode, msg);
    }
    if (r.statusCode == 204 || r.body.isEmpty) return null;
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  static Future<void> login(String l, String p) async {
    final d = await _req('POST', '/auth/login', {'login': l, 'password': p});
    token = d['access_token'];
  }

  static Future<void> logout() async {
    try {
      await _req('POST', '/auth/logout');
    } finally {
      token = null;
    }
  }

  static Future<Map> list(String q, String kind, int page) =>
      _req('GET', '/workouts?q=${Uri.encodeQueryComponent(q)}&kind=${Uri.encodeQueryComponent(kind)}&page=$page&size=10')
          .then((v) => v as Map);
  static Future<Map> get(int id) => _req('GET', '/workouts/$id').then((v) => v as Map);
  static Future<Map> create(Map b) => _req('POST', '/workouts', b).then((v) => v as Map);
  static Future<Map> patch(int id, Map b) => _req('PATCH', '/workouts/$id', b).then((v) => v as Map);
  static Future<void> delete(int id) => _req('DELETE', '/workouts/$id');
  static Future<Map> addEntry(int id, Map b) => _req('POST', '/workouts/$id/entries', b).then((v) => v as Map);
  static Future<Map> deleteEntry(int wid, int eid) => _req('DELETE', '/workouts/$wid/entries/$eid').then((v) => v as Map);
}

final navKey = GlobalKey<NavigatorState>();

void main() => runApp(const DiaryApp());

class DiaryApp extends StatelessWidget {
  const DiaryApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        navigatorKey: navKey,
        title: 'Дневник тренировок',
        theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
        home: const LoginPage(),
      );
}

void toast(BuildContext c, String m) =>
    ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m)));

const kinds = ['Силовая', 'Кардио', 'Растяжка'];
IconData kindIcon(String k) =>
    k == 'Силовая' ? Icons.fitness_center : k == 'Кардио' ? Icons.directions_run : Icons.self_improvement;

// ---------------- Вход ----------------
class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final l = TextEditingController(text: 'anna');
  final p = TextEditingController(text: 'anna123');
  bool busy = false;
  String? error;

  Future<void> submit() async {
    setState(() { busy = true; error = null; });
    try {
      await Api.login(l.text.trim(), p.text);
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const ListPage()));
    } on ApiError catch (e) {
      setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.fitness_center, size: 72, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(height: 8),
                  Text('Дневник тренировок', style: Theme.of(context).textTheme.headlineSmall),
                  const SizedBox(height: 24),
                  TextField(controller: l, decoration: const InputDecoration(labelText: 'Логин', border: OutlineInputBorder())),
                  const SizedBox(height: 12),
                  TextField(controller: p, obscureText: true, decoration: const InputDecoration(labelText: 'Пароль', border: OutlineInputBorder())),
                  if (error != null) Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: busy ? null : submit,
                      child: busy
                          ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Text('Войти'),
                    ),
                  ),
                ]),
              ),
            ),
          ),
        ),
      );
}

// ---------------- Список ----------------
class ListPage extends StatefulWidget {
  const ListPage({super.key});
  @override
  State<ListPage> createState() => _ListPageState();
}

class _ListPageState extends State<ListPage> {
  final items = <Map>[];
  final search = TextEditingController();
  final scroll = ScrollController();
  String q = '', kind = '';
  int page = 1;
  bool loading = false, hasMore = true;
  String? error;
  Timer? debounce;

  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      if (scroll.position.pixels > scroll.position.maxScrollExtent - 200) load();
    });
    reload();
  }

  @override
  void dispose() {
    debounce?.cancel();
    super.dispose();
  }

  void reload() {
    items.clear();
    page = 1;
    hasMore = true;
    error = null;
    load();
  }

  Future<void> load() async {
    if (loading || !hasMore) return;
    setState(() { loading = true; error = null; });
    try {
      final r = await Api.list(q, kind, page);
      items.addAll((r['items'] as List).cast<Map>());
      hasMore = r['has_more'] as bool;
      page++;
    } on ApiError catch (e) {
      if (e.status == 401) return _toLogin();
      error = e.message;
    }
    if (mounted) setState(() => loading = false);
  }

  void _toLogin() => navKey.currentState!.pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginPage()), (_) => false);

  Future<void> open(Widget w) async {
    final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => w));
    if (changed == true) reload(); // q и kind сохраняются
  }

  Future<void> logout() async {
    try { await Api.logout(); } catch (_) {}
    _toLogin();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Мои тренировки'), actions: [
          IconButton(icon: const Icon(Icons.logout), tooltip: 'Выйти', onPressed: logout),
        ]),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () => open(const FormPage()),
          icon: const Icon(Icons.add),
          label: const Text('Тренировка'),
        ),
        body: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: TextField(
              controller: search,
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Поиск по названию', border: OutlineInputBorder()),
              onChanged: (v) {
                debounce?.cancel();
                debounce = Timer(const Duration(milliseconds: 400), () { q = v; reload(); });
              },
            ),
          ),
          SizedBox(
            height: 48,
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
              for (final k in ['', ...kinds])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(k.isEmpty ? 'Все' : k),
                    selected: kind == k,
                    onSelected: (_) { kind = k; reload(); },
                  ),
                ),
            ]),
          ),
          Expanded(child: body()),
        ]),
      );

  Widget body() {
    if (items.isEmpty && loading) return const Center(child: CircularProgressIndicator());
    if (items.isEmpty && error != null) {
      return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.cloud_off, size: 48),
        Text(error!),
        const SizedBox(height: 8),
        FilledButton(onPressed: reload, child: const Text('Повторить')),
      ]));
    }
    if (items.isEmpty) return const Center(child: Text('Ничего не найдено'));
    return ListView.builder(
      controller: scroll,
      padding: const EdgeInsets.only(bottom: 88),
      itemCount: items.length + 1,
      itemBuilder: (_, i) {
        if (i == items.length) {
          if (error != null) return TextButton(onPressed: load, child: Text('$error. Повторить'));
          return loading ? const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())) : const SizedBox();
        }
        final w = items[i];
        return Card(
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: ListTile(
            leading: CircleAvatar(child: Icon(kindIcon(w['kind']))),
            title: Text(w['title']),
            subtitle: Text('${w['kind']} • ${w['duration_min']} мин • упражнений: ${w['entries_count']}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => open(DetailPage(id: w['id'])),
          ),
        );
      },
    );
  }
}

// ---------------- Карточка ----------------
class DetailPage extends StatefulWidget {
  final int id;
  const DetailPage({super.key, required this.id});
  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  Map? w;
  String? error;
  bool changed = false;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    setState(() => error = null);
    try {
      final d = await Api.get(widget.id);
      if (mounted) setState(() => w = d);
    } on ApiError catch (e) {
      if (mounted) setState(() => error = e.message);
    }
  }

  Future<void> remove() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Удалить тренировку?'),
        content: const Text('Вместе с ней удалятся все упражнения.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Удалить')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Api.delete(widget.id);
      if (mounted) Navigator.pop(context, true);
    } on ApiError catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  Future<void> removeEntry(Map e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Удалить «${e['exercise']}»?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Удалить')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await Api.deleteEntry(widget.id, e['id']);
      changed = true;
      if (mounted) setState(() => w = r);
    } on ApiError catch (err) {
      if (mounted) toast(context, err.message);
    }
  }

  void share() {
    final es = (w!['entries'] as List).map((e) => '• ${e['exercise']}: ${e['sets']}×${e['reps']}'
        '${e['weight_kg'] > 0 ? ' по ${e['weight_kg']} кг' : ''}').join('\n');
    Share.share('Тренировка «${w!['title']}» (${w!['kind']}, ${w!['duration_min']} мин)\n$es');
  }

  Future<void> addEntry() async {
    final r = await showModalBottomSheet<Map>(
      context: context,
      isScrollControlled: true,
      builder: (_) => EntrySheet(workoutId: widget.id),
    );
    if (r != null) {
      changed = true;
      setState(() => w = r);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) { if (!didPop) Navigator.pop(context, changed); },
        child: Scaffold(
          appBar: AppBar(title: const Text('Тренировка'), actions: [
            if (w != null) ...[
              IconButton(icon: const Icon(Icons.share), tooltip: 'Поделиться', onPressed: share),
              IconButton(
                icon: const Icon(Icons.edit),
                tooltip: 'Изменить',
                onPressed: () async {
                  final r = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => FormPage(workout: w)));
                  if (r == true) { changed = true; refresh(); }
                },
              ),
              IconButton(icon: const Icon(Icons.delete), tooltip: 'Удалить', onPressed: remove),
            ]
          ]),
          floatingActionButton: w == null ? null : FloatingActionButton.extended(
            onPressed: addEntry, icon: const Icon(Icons.add), label: const Text('Упражнение')),
          body: error != null
              ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(error!),
                  FilledButton(onPressed: refresh, child: const Text('Повторить')),
                ]))
              : w == null
                  ? const Center(child: CircularProgressIndicator())
                  : ListView(padding: const EdgeInsets.all(16), children: [
                      Text(w!['title'], style: Theme.of(context).textTheme.headlineSmall),
                      const SizedBox(height: 8),
                      Wrap(spacing: 8, children: [
                        Chip(avatar: Icon(kindIcon(w!['kind']), size: 18), label: Text(w!['kind'])),
                        Chip(avatar: const Icon(Icons.timer, size: 18), label: Text('${w!['duration_min']} мин')),
                      ]),
                      if ((w!['note'] as String).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(w!['note'])),
                      const Divider(height: 32),
                      Text('Упражнения', style: Theme.of(context).textTheme.titleMedium),
                      if ((w!['entries'] as List).isEmpty)
                        const Padding(padding: EdgeInsets.all(16), child: Text('Пока нет упражнений. Добавьте первое!')),
                      for (final e in w!['entries'])
                        Card(child: ListTile(
                        title: Text(e['exercise']),
                        subtitle: Text('${e['sets']} подх. × ${e['reps']} повт.'
                            '${e['weight_kg'] > 0 ? ' • ${e['weight_kg']} кг' : ''}'),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline),
                          tooltip: 'Удалить упражнение',
                          onPressed: () => removeEntry(e),
                        ),
                      )),
                    ]),
        ),
      );
}

class EntrySheet extends StatefulWidget {
  final int workoutId;
  const EntrySheet({super.key, required this.workoutId});
  @override
  State<EntrySheet> createState() => _EntrySheetState();
}

class _EntrySheetState extends State<EntrySheet> {
  final name = TextEditingController(), sets = TextEditingController(text: '3'),
      reps = TextEditingController(text: '10'), weight = TextEditingController(text: '0');
  bool busy = false;
  String? error;

  Future<void> save() async {
    setState(() { busy = true; error = null; });
    try {
      final r = await Api.addEntry(widget.workoutId, {
        'exercise': name.text.trim(),
        'sets': int.tryParse(sets.text) ?? 0,
        'reps': int.tryParse(reps.text) ?? 0,
        'weight_kg': double.tryParse(weight.text.replaceAll(',', '.')) ?? 0,
      });
      if (mounted) Navigator.pop(context, r);
    } on ApiError catch (e) {
      setState(() => error = e.message); // значения полей сохраняются
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Новое упражнение', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Название', border: OutlineInputBorder())),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: TextField(controller: sets, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Подходы', border: OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: reps, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Повторы', border: OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: weight, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Вес, кг', border: OutlineInputBorder()))),
            ]),
            if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            const SizedBox(height: 12),
            SizedBox(width: double.infinity, child: FilledButton(onPressed: busy ? null : save, child: const Text('Добавить'))),
          ]),
        ),
      );
}

// ---------------- Форма ----------------
class FormPage extends StatefulWidget {
  final Map? workout;
  const FormPage({super.key, this.workout});
  @override
  State<FormPage> createState() => _FormPageState();
}

class _FormPageState extends State<FormPage> {
  late final title = TextEditingController(text: widget.workout?['title'] ?? '');
  late final dur = TextEditingController(text: '${widget.workout?['duration_min'] ?? 45}');
  late final note = TextEditingController(text: widget.workout?['note'] ?? '');
  late String kind = widget.workout?['kind'] ?? kinds.first;
  bool busy = false;
  String? error;

  Future<void> save() async {
    setState(() { busy = true; error = null; });
    final body = {'title': title.text.trim(), 'kind': kind, 'duration_min': int.tryParse(dur.text) ?? 0, 'note': note.text};
    try {
      if (widget.workout == null) {
        await Api.create(body);
      } else {
        await Api.patch(widget.workout!['id'], body);
      }
      if (mounted) Navigator.pop(context, true);
    } on ApiError catch (e) {
      setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.workout == null ? 'Новая тренировка' : 'Редактирование')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          TextField(controller: title, decoration: const InputDecoration(labelText: 'Название', border: OutlineInputBorder())),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            value: kind,
            decoration: const InputDecoration(labelText: 'Тип', border: OutlineInputBorder()),
            items: [for (final k in kinds) DropdownMenuItem(value: k, child: Text(k))],
            onChanged: (v) => setState(() => kind = v!),
          ),
          const SizedBox(height: 12),
          TextField(controller: dur, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Длительность, мин', border: OutlineInputBorder())),
          const SizedBox(height: 12),
          TextField(controller: note, maxLines: 3, decoration: const InputDecoration(labelText: 'Заметка', border: OutlineInputBorder())),
          if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          const SizedBox(height: 16),
          FilledButton(onPressed: busy ? null : save, child: busy ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Сохранить')),
        ]),
      );
}
