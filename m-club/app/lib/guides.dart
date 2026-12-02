import 'package:material_ui/material_ui.dart';

import 'catalog.dart';
import 'shop_widgets.dart' show bookingLabel;
import 'social_widgets.dart';

class GuidePage extends StatefulWidget {
  const GuidePage({super.key, required this.api, required this.city});
  final ApiCatalog api;
  final String city;
  @override
  State<GuidePage> createState() => _GuidePageState();
}

class _GuidePageState extends State<GuidePage> {
  late Future<Json> _data = _load();

  Future<Json> _load() async {
    final current =
        await widget.api.social('/guides/current', authenticated: false)
            as Json;
    final period = current['period'] as Json?;
    if (period == null) return {};
    final id = period['id'];
    final rows = await Future.wait([
      widget.api.social(
        '/guides/$id/entries?city=${Uri.encodeQueryComponent(widget.city)}',
        authenticated: false,
      ),
      widget.api.signedIn
          ? widget.api.social('/me/guides/$id')
          : Future.value(null),
    ]);
    return {'period': period, 'public': rows[0], 'mine': rows[1]};
  }

  void _reload() => setState(() => _data = _load());

  Future<void> _write(Json period) async {
    if (!await socialSignIn(context, widget.api) || !mounted) return;
    final result = await showDialog<bool>(
      context: context,
      builder: (_) => _GuideEditor(
        api: widget.api,
        city: widget.city,
        period: period['id'] as String,
      ),
    );
    if (mounted && result == true) _reload();
  }

  Future<void> _react(Json post, String action) async {
    if (!await socialSignIn(context, widget.api) || !mounted) return;
    try {
      await widget.api.social(
        '/guides/entries/${post['id']}/action',
        method: 'PUT',
        body: {'action': action, 'saved': true},
      );
      if (mounted) {
        socialNotice(
          context,
          action == 'save'
              ? 'Публикация сохранена.'
              : 'Место добавлено в планы.',
        );
      }
    } catch (_) {
      if (mounted) socialNotice(context, 'Действие не выполнено.');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Гид недели')),
    body: SocialLoad(
      future: _data,
      reload: _reload,
      builder: (context, data) {
        final period = data['period'] as Json?;
        if (period == null) {
          return const Center(child: Text('Сейчас акция не проводится.'));
        }
        final progress = data['mine'] as Json?;
        final posts = socialRows(data['public']);
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              period['title'] as String,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            Text(
              'До ${bookingLabel(DateTime.parse(period['endsAt'] as String))}',
            ),
            Text(
              'Одобренные публикации о ${period['targetPosts']} разных местах, из них '
              '${period['minVisits']} с подтверждённым визитом. Порог действий других пользователей на публикацию: '
              '${period['engagement']}. Лимит победителей: ${period['winnersLimit']}.',
            ),
            const Text(
              'Модератор подтверждает победителей. Подарок — месяц подписки. Оценка и тон публикации на зачёт не влияют.',
            ),
            if (progress != null)
              Text(
                'Ваш прогресс: ${progress['posts']} из ${period['targetPosts']} · визитов ${progress['visits']} из ${period['minVisits']}${progress['rewarded'] == true ? ' · подарок начислен' : ''}',
              ),
            FilledButton(
              onPressed: () => _write(period),
              child: const Text('Написать о месте'),
            ),
            if (progress == null)
              TextButton(
                onPressed: () async {
                  if (await socialSignIn(context, widget.api) && mounted) {
                    _reload();
                  }
                },
                child: const Text('Посмотреть мой прогресс'),
              ),
            for (final mine in socialRows(progress?['entries'] ?? []))
              ListTile(
                title: Text(mine['brand'] as String),
                subtitle: Text(switch (mine['state']) {
                  'approved' => 'Одобрено',
                  'rejected' => 'Отклонено: ${mine['reason']}',
                  'deleted' => 'Удалено',
                  _ => 'На модерации',
                }),
                trailing: mine['state'] == 'deleted'
                    ? null
                    : IconButton(
                        tooltip: 'Удалить публикацию',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          try {
                            await widget.api.social(
                              '/me/guides/entries/${mine['id']}',
                              method: 'DELETE',
                            );
                            if (mounted) _reload();
                          } catch (_) {
                            if (context.mounted) {
                              socialNotice(context, 'Публикация не удалена.');
                            }
                          }
                        },
                      ),
              ),
            const Divider(),
            if (posts.isEmpty)
              const Text('В этом городе пока нет одобренных публикаций.'),
            for (final post in posts)
              Card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ListTile(
                      title: Text(post['brand'] as String),
                      subtitle: Text(
                        '${post['visited'] == true ? 'Визит подтверждён\n' : ''}${post['rewarded'] == true ? 'Автор получил подарок\n' : ''}${post['body']}',
                      ),
                      onTap: () => openBrand(
                        context,
                        widget.api,
                        post['brandId'] as String,
                      ),
                    ),
                    Wrap(
                      children: [
                        TextButton(
                          onPressed: () => _react(post, 'save'),
                          child: const Text('Сохранить'),
                        ),
                        TextButton(
                          onPressed: () => _react(post, 'plan'),
                          child: const Text('Добавить в планы'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    ),
  );
}

class _GuideEditor extends StatefulWidget {
  const _GuideEditor({
    required this.api,
    required this.city,
    required this.period,
  });
  final ApiCatalog api;
  final String city, period;
  @override
  State<_GuideEditor> createState() => _GuideEditorState();
}

class _GuideEditorState extends State<_GuideEditor> {
  late Future<dynamic> _brands = _load();
  Future<List<dynamic>>? _details;
  String? _brand, _branch;
  Json? _visit;
  String _body = '';
  bool _saving = false;
  Future<dynamic> _load() => widget.api.social(
    '/brands?city=${Uri.encodeQueryComponent(widget.city)}',
    authenticated: false,
  );
  void _select(String? id) {
    setState(() {
      _brand = id;
      _branch = null;
      _visit = null;
      _details = id == null
          ? null
          : Future.wait([
              widget.api.social('/brands/$id', authenticated: false),
              widget.api.social('/me/brands/$id/visits'),
            ]);
    });
  }

  Future<void> _save() async {
    if (_branch == null || _body.trim().isEmpty) {
      socialNotice(context, 'Выберите филиал и напишите о месте.');
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.api.social(
        '/me/guides/${widget.period}/entries',
        method: 'POST',
        body: {
          'branchId': _branch,
          'body': _body.trim(),
          'visitId': _visit?['id'],
          'kind': _visit?['kind'],
        },
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        socialNotice(
          context,
          error is ApiException && error.code == 'guide_duplicate'
              ? 'Вы уже отправили публикацию об этом заведении.'
              : 'Публикация не отправлена.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Публикация для гида'),
    content: SingleChildScrollView(
      child: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SocialLoad(
              future: _brands,
              reload: () => setState(() => _brands = _load()),
              builder: (context, data) => DropdownButtonFormField<String>(
                initialValue: _brand,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Заведение'),
                items: [
                  for (final brand in socialRows(data))
                    DropdownMenuItem(
                      value: brand['id'] as String,
                      child: Text(brand['name'] as String),
                    ),
                ],
                onChanged: _saving ? null : _select,
              ),
            ),
            if (_details case final details?)
              SocialLoad(
                future: details,
                reload: () => _select(_brand),
                builder: (context, values) {
                  final branches = socialRows(
                    values[0]['branches'],
                  ).where((b) => b['cityId'] == widget.city).toList();
                  final visits = socialRows(
                    values[1],
                  ).where((visit) => visit['branchId'] == _branch).toList();
                  return Column(
                    children: [
                      DropdownButtonFormField<String>(
                        key: ValueKey(_brand),
                        initialValue: _branch,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Филиал'),
                        items: [
                          for (final branch in branches)
                            DropdownMenuItem(
                              value: branch['id'] as String,
                              child: Text(branch['name'] as String),
                            ),
                        ],
                        onChanged: (value) => setState(() {
                          _branch = value;
                          _visit = null;
                        }),
                      ),
                      if (visits.isNotEmpty)
                        DropdownButtonFormField<Json>(
                          key: ValueKey(_branch),
                          initialValue: _visit,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Подтверждённый визит (необязательно)',
                          ),
                          items: [
                            for (final visit in visits)
                              DropdownMenuItem(
                                value: visit,
                                child: Text(
                                  bookingLabel(
                                    DateTime.parse(visit['at'] as String),
                                  ),
                                ),
                              ),
                          ],
                          onChanged: (value) => setState(() => _visit = value),
                        ),
                    ],
                  );
                },
              ),
            TextField(
              onChanged: (value) => _body = value,
              maxLength: 1500,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Что стоит знать об этом месте?',
              ),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _saving ? null : _save,
        child: const Text('На модерацию'),
      ),
    ],
  );
}
