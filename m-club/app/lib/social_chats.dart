import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'catalog.dart';
import 'shop_widgets.dart';
import 'social_widgets.dart';

Future<void> openSocialChats(BuildContext context, ApiCatalog api) async {
  if (!await socialSignIn(context, api) || !context.mounted) return;
  await Navigator.push<void>(
    context,
    MaterialPageRoute(builder: (_) => ChatsPage(api: api)),
  );
}

Future<void> shareToChat(
  BuildContext context,
  ApiCatalog api,
  String brand, {
  String? post,
}) async {
  if (!await socialSignIn(context, api) || !context.mounted) return;
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => ChatsPage(api: api, brand: brand, post: post),
    ),
  );
}

class ChatsPage extends StatefulWidget {
  const ChatsPage({super.key, required this.api, this.brand, this.post});
  final ApiCatalog api;
  final String? brand, post;
  @override
  State<ChatsPage> createState() => _ChatsPageState();
}

class _ChatsPageState extends State<ChatsPage> {
  late Future<dynamic> _data = _load();
  List<Json>? _rows;
  Timer? _timer;
  bool _polling = false;
  Future<List<Json>> _load() async =>
      socialRows(await widget.api.social('/me/chats'));

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 8), (_) async {
      if (_polling || !mounted || ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      _polling = true;
      try {
        final next = await _load();
        if (!mounted) return;
        final previous = _rows;
        if (previous != null &&
            next.any(
              (row) =>
                  row['muted'] != true &&
                  (row['unread'] as int) >
                      (previous
                                  .where((old) => old['id'] == row['id'])
                                  .firstOrNull?['unread']
                              as int? ??
                          0),
            )) {
          socialNotice(context, 'Новое сообщение');
        }
        setState(() => _data = Future.value(next));
      } catch (_) {
        /* Keep the previous list during a transient failure. */
      } finally {
        _polling = false;
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _reload() => setState(() => _data = _load());

  Future<void> _open(Json chat) async {
    final id = chat['id'] as String;
    try {
      if (widget.brand != null) {
        await widget.api.social(
          '/me/chats/$id/messages',
          method: 'POST',
          body: {'brandId': widget.brand, 'postId': widget.post},
        );
        if (mounted) Navigator.pop(context);
        return;
      }
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => SocialThread(
            api: widget.api,
            id: id,
            title: chat['title'] as String,
          ),
        ),
      );
      if (mounted) _reload();
    } catch (_) {
      if (mounted) {
        socialNotice(context, 'Не удалось открыть чат или отправить карточку.');
      }
    }
  }

  Future<void> _newChat() async {
    final draft = await showDialog<Json>(
      context: context,
      builder: (_) => const ChatCreateDialog(),
    );
    if (draft == null || !mounted) return;
    try {
      final chat =
          await widget.api.social('/me/chats', method: 'POST', body: draft)
              as Json;
      if (mounted) await _open(chat);
    } catch (_) {
      if (mounted) {
        socialNotice(
          context,
          'Проверьте коды участников и их настройки приглашений.',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.brand == null ? 'Чаты' : 'Куда отправить?'),
      actions: [
        IconButton(
          tooltip: 'Настройки чатов',
          icon: const Icon(Icons.settings_outlined),
          onPressed: () => Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => ChatSettingsPage(api: widget.api),
            ),
          ),
        ),
        IconButton(
          tooltip: 'Создать чат',
          icon: const Icon(Icons.add_comment_outlined),
          onPressed: _newChat,
        ),
      ],
    ),
    body: SocialLoad(
      future: _data,
      reload: _reload,
      builder: (context, data) {
        final rows = _rows = socialRows(data);
        if (rows.isEmpty) {
          return Center(
            child: FilledButton(
              onPressed: _newChat,
              child: const Text('Создать первый чат'),
            ),
          );
        }
        return ListView(
          children: [
            for (final row in rows)
              ListTile(
                leading: Icon(
                  row['muted'] == true
                      ? Icons.notifications_off_outlined
                      : Icons.chat_bubble_outline,
                ),
                title: Text(row['title'] as String),
                trailing: row['unread'] == 0
                    ? null
                    : Badge(label: Text('${row['unread']}')),
                onTap: () => _open(row),
              ),
          ],
        );
      },
    ),
  );
}

class ChatCreateDialog extends StatefulWidget {
  const ChatCreateDialog({super.key, this.groupOnly = false});
  final bool groupOnly;
  @override
  State<ChatCreateDialog> createState() => _ChatCreateDialogState();
}

class _ChatCreateDialogState extends State<ChatCreateDialog> {
  bool _direct = false;
  String _name = '', _people = '';
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Новый чат'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.groupOnly)
            SwitchListTile(
              value: _direct,
              title: const Text('Личный чат'),
              onChanged: (value) => setState(() => _direct = value),
            ),
          if (!_direct)
            TextField(
              onChanged: (value) => _name = value,
              decoration: const InputDecoration(labelText: 'Название группы'),
            ),
          TextField(
            onChanged: (value) => _people = value,
            decoration: const InputDecoration(
              labelText: 'Коды друзей через пробел',
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, {
          'direct': _direct,
          'title': _name.trim(),
          'people': _people
              .trim()
              .split(RegExp(r'[ ,]+'))
              .where((code) => code.isNotEmpty)
              .toList(),
        }),
        child: const Text('Создать'),
      ),
    ],
  );
}

class ChatSettingsPage extends StatefulWidget {
  const ChatSettingsPage({super.key, required this.api});
  final ApiCatalog api;
  @override
  State<ChatSettingsPage> createState() => _ChatSettingsPageState();
}

class _ChatSettingsPageState extends State<ChatSettingsPage> {
  late Future<dynamic> _data = _load();
  bool _direct = true, _groups = true;
  String _name = '';
  Future<dynamic> _load() async {
    final data = await widget.api.social('/me/chat-settings') as Json;
    _direct = data['allowDirect'] == true;
    _groups = data['allowGroups'] == true;
    _name = data['displayName'] as String;
    return data;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Настройки чатов')),
    body: SocialLoad(
      future: _data,
      reload: () => setState(() => _data = _load()),
      builder: (context, data) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SelectableText('Ваш код: ${data['handle']}'),
          TextFormField(
            initialValue: _name,
            onChanged: (value) => _name = value,
            decoration: const InputDecoration(labelText: 'Имя в чатах'),
          ),
          SwitchListTile(
            value: _direct,
            title: const Text('Разрешить личные сообщения по коду'),
            onChanged: (value) => setState(() => _direct = value),
          ),
          SwitchListTile(
            value: _groups,
            title: const Text('Разрешить приглашения в группы'),
            onChanged: (value) => setState(() => _groups = value),
          ),
          FilledButton(
            onPressed: () async {
              try {
                await widget.api.social(
                  '/me/chat-settings',
                  method: 'PUT',
                  body: {
                    'displayName': _name,
                    'allowDirect': _direct,
                    'allowGroups': _groups,
                  },
                );
                if (context.mounted) {
                  socialNotice(context, 'Настройки сохранены.');
                }
              } catch (_) {
                if (context.mounted) {
                  socialNotice(context, 'Не удалось сохранить настройки.');
                }
              }
            },
            child: const Text('Сохранить'),
          ),
          TextButton(
            onPressed: () async {
              final code = await socialPrompt(
                context,
                'Разблокировать пользователя',
                label: 'Код участника',
              );
              if (code == null || code.isEmpty || !context.mounted) return;
              try {
                await widget.api.social(
                  '/me/chat-blocks/${Uri.encodeComponent(code)}',
                  method: 'PUT',
                  body: {'blocked': false},
                );
                if (context.mounted) {
                  socialNotice(context, 'Пользователь разблокирован.');
                }
              } catch (_) {
                if (context.mounted) {
                  socialNotice(context, 'Проверьте код пользователя.');
                }
              }
            },
            child: const Text('Разблокировать по коду'),
          ),
        ],
      ),
    ),
  );
}

class SocialThread extends StatefulWidget {
  const SocialThread({
    super.key,
    required this.api,
    required this.id,
    required this.title,
  });
  final ApiCatalog api;
  final String id, title;
  @override
  State<SocialThread> createState() => _SocialThreadState();
}

class _SocialThreadState extends State<SocialThread> {
  final _draft = TextEditingController();
  Json? _data;
  String? _error;
  Timer? _timer;
  bool _loading = false, _sending = false;
  String get _base => '/me/chats/${widget.id}';
  @override
  void initState() {
    super.initState();
    unawaited(_reload());
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        unawaited(_reload());
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _draft.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    if (_loading) return;
    _loading = true;
    try {
      final row = await widget.api.social('$_base/messages') as Json;
      if (mounted) {
        setState(() {
          _data = row;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Чат временно недоступен.');
    } finally {
      _loading = false;
    }
  }

  Future<void> _send() async {
    final value = _draft.text.trim();
    if (value.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await widget.api.social(
        '$_base/messages',
        method: 'POST',
        body: {'body': value},
      );
      if (mounted && _draft.text.trim() == value) _draft.clear();
      if (mounted) await _reload();
    } catch (_) {
      if (mounted) socialNotice(context, 'Сообщение не отправлено.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _muting() async {
    final muted = _data?['muted'] == true;
    try {
      await widget.api.social(_base, method: 'PATCH', body: {'muted': !muted});
      if (mounted) await _reload();
    } catch (_) {
      if (mounted) socialNotice(context, 'Настройка не сохранена.');
    }
  }

  Future<void> _addGuests() async {
    final codes = await socialPrompt(
      context,
      'Пригласить в группу',
      label: 'Коды друзей через пробел',
    );
    if (codes == null || codes.isEmpty || !mounted) return;
    try {
      await widget.api.social(
        '$_base/members',
        method: 'POST',
        body: {'people': codes.split(RegExp(r'[ ,]+'))},
      );
      if (mounted) socialNotice(context, 'Участники добавлены.');
    } catch (_) {
      if (mounted) {
        socialNotice(context, 'Нет прав или приглашение недоступно.');
      }
    }
  }

  Future<void> _newMeeting() async {
    final created = await showDialog<bool>(
      context: context,
      builder: (_) => MeetingEditor(api: widget.api, chat: widget.id),
    );
    if (mounted && created == true) await _reload();
  }

  Future<void> _messageAction(String action, Json row) async {
    try {
      if (action == 'report') {
        final reason = await socialPrompt(context, 'Причина жалобы');
        if (reason == null || reason.isEmpty || !mounted) return;
        await widget.api.social(
          '$_base/report/${row['id']}',
          method: 'PUT',
          body: {'reason': reason},
        );
        if (mounted) socialNotice(context, 'Жалоба отправлена.');
      } else {
        await widget.api.social(
          '/me/chat-blocks/${row['handle']}',
          method: 'PUT',
          body: {'blocked': true},
        );
        if (mounted) await _reload();
      }
    } catch (_) {
      if (mounted) socialNotice(context, 'Действие не выполнено.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = socialRows(_data?['messages'] ?? []);
    final meetings = socialRows(_data?['meetings'] ?? []);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (_data != null)
            IconButton(
              tooltip: 'Уведомления чата',
              onPressed: _muting,
              icon: Icon(
                _data?['muted'] == true
                    ? Icons.notifications_off
                    : Icons.notifications_outlined,
              ),
            ),
          if (_data?['direct'] == false)
            PopupMenuButton<String>(
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'meeting',
                  child: Text('Собрать компанию'),
                ),
                PopupMenuItem(value: 'invite', child: Text('Добавить друзей')),
              ],
              onSelected: (action) {
                if (action == 'meeting') {
                  _newMeeting();
                } else {
                  _addGuests();
                }
              },
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_error != null)
              TextButton(onPressed: _reload, child: Text(_error!)),
            if (_data == null && _error == null)
              const LinearProgressIndicator(),
            if (meetings.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(8),
                child: DropdownButton<String>(
                  hint: const Text('Встречи и голосования'),
                  isExpanded: true,
                  items: [
                    for (final row in meetings)
                      DropdownMenuItem(
                        value: row['id'] as String,
                        child: Text(row['title'] as String),
                      ),
                  ],
                  onChanged: (id) async {
                    if (id == null) return;
                    await Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => MeetingPage(api: widget.api, id: id),
                      ),
                    );
                    if (mounted) await _reload();
                  },
                ),
              ),
            Expanded(
              child: ListView.builder(
                reverse: true,
                padding: const EdgeInsets.all(12),
                itemCount: rows.length,
                itemBuilder: (context, index) {
                  final row = rows[rows.length - 1 - index];
                  return Align(
                    alignment: row['mine'] == true
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: Card(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 430),
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    row['author'] as String,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  if (row['mine'] != true)
                                    PopupMenuButton<String>(
                                      itemBuilder: (_) => [
                                        const PopupMenuItem(
                                          value: 'report',
                                          child: Text('Пожаловаться'),
                                        ),
                                        if (row['handle'] != null)
                                          const PopupMenuItem(
                                            value: 'block',
                                            child: Text('Заблокировать'),
                                          ),
                                      ],
                                      onSelected: (action) =>
                                          _messageAction(action, row),
                                    ),
                                ],
                              ),
                              if (row['body'] != null)
                                Text(row['body'] as String),
                              if (row['brand'] != null)
                                TextButton.icon(
                                  onPressed: () => openBrand(
                                    context,
                                    widget.api,
                                    row['brandId'] as String,
                                  ),
                                  icon: const Icon(Icons.storefront),
                                  label: Text(row['brand'] as String),
                                ),
                              if (row['postBody'] != null)
                                Text(
                                  row['postBody'] as String,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _draft,
                      maxLength: 2000,
                      maxLines: 3,
                      minLines: 1,
                      decoration: const InputDecoration(
                        hintText: 'Сообщение',
                        counterText: '',
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: _sending ? null : _send,
                    tooltip: 'Отправить',
                    icon: const Icon(Icons.send),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> gatherCompany(
  BuildContext context,
  ApiCatalog api, {
  String? brand,
}) async {
  if (!await socialSignIn(context, api) || !context.mounted) return;
  final choice = await Navigator.push<Json>(
    context,
    MaterialPageRoute(builder: (_) => MeetingChatPicker(api: api)),
  );
  if (choice == null || !context.mounted) return;
  if (brand != null) {
    await showDialog<bool>(
      context: context,
      builder: (_) =>
          MeetingEditor(api: api, chat: choice['id'] as String, brand: brand),
    );
    if (!context.mounted) return;
  }
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => SocialThread(
        api: api,
        id: choice['id'] as String,
        title: choice['title'] as String,
      ),
    ),
  );
}

class MeetingChatPicker extends StatefulWidget {
  const MeetingChatPicker({super.key, required this.api});
  final ApiCatalog api;
  @override
  State<MeetingChatPicker> createState() => _MeetingChatPickerState();
}

class _MeetingChatPickerState extends State<MeetingChatPicker> {
  late Future<dynamic> _data = widget.api.social('/me/chats');
  Future<void> _create() async {
    final draft = await showDialog<Json>(
      context: context,
      builder: (_) => const ChatCreateDialog(groupOnly: true),
    );
    if (draft == null || !mounted) return;
    try {
      final result =
          await widget.api.social('/me/chats', method: 'POST', body: draft)
              as Json;
      if (mounted) Navigator.pop(context, result);
    } catch (_) {
      if (mounted) socialNotice(context, 'Не удалось создать группу.');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Собрать компанию')),
    body: SocialLoad(
      future: _data,
      reload: () => setState(() => _data = widget.api.social('/me/chats')),
      builder: (context, data) => ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.group_add),
            title: const Text('Новая группа'),
            onTap: _create,
          ),
          for (final row in socialRows(
            data,
          ).where((chat) => chat['direct'] != true))
            ListTile(
              title: Text(row['title'] as String),
              onTap: () => Navigator.pop(context, row),
            ),
        ],
      ),
    ),
  );
}

class MeetingEditor extends StatefulWidget {
  const MeetingEditor({
    super.key,
    required this.api,
    required this.chat,
    this.brand,
  });
  final ApiCatalog api;
  final String chat;
  final String? brand;
  @override
  State<MeetingEditor> createState() => _MeetingEditorState();
}

class _MeetingEditorState extends State<MeetingEditor> {
  String _title = '', _date = '';
  Json? _brand, _branch, _item;
  final _options = <Json>[];
  late Future<List<Json>> _brands = _load();
  bool _saving = false;
  Future<List<Json>> _load() async {
    final list = socialRows(
      await widget.api.social('/brands', authenticated: false),
    );
    if (widget.brand != null) {
      _brand =
          await widget.api.social(
                '/brands/${widget.brand}',
                authenticated: false,
              )
              as Json;
      _branch = socialRows(_brand!['branches']).firstOrNull;
    }
    return list;
  }

  List<Json> _branches() => socialRows(_brand?['branches'] ?? []);
  Future<void> _select(String id) async {
    try {
      final value =
          await widget.api.social('/brands/$id', authenticated: false) as Json;
      if (mounted) {
        setState(() {
          _brand = value;
          _branch = socialRows(value['branches']).firstOrNull;
          _item = null;
        });
      }
    } catch (_) {
      if (mounted) socialNotice(context, 'Заведение недоступно.');
    }
  }

  void _add() {
    final local = DateTime.tryParse(
      '${_date.trim().replaceFirst(' ', 'T')}:00Z',
    );
    if (local == null ||
        _branch == null ||
        !RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$').hasMatch(_date.trim())) {
      socialNotice(
        context,
        'Укажите филиал и время в формате ГГГГ-ММ-ДД ЧЧ:ММ.',
      );
      return;
    }
    final utc = local.subtract(const Duration(hours: 5));
    if (!utc.isAfter(DateTime.now())) {
      socialNotice(context, 'Выберите будущее время.');
      return;
    }
    setState(
      () => _options.add({
        'branchId': _branch!['id'],
        'itemId': _item?['id'],
        'startsAt': utc.toIso8601String(),
        'label': '${_branch!['name']} · ${bookingLabel(utc)}',
      }),
    );
  }

  Future<void> _save() async {
    if (_options.isEmpty || _title.trim().isEmpty) {
      socialNotice(context, 'Введите название и добавьте варианты.');
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.api.social(
        '/me/chats/${widget.chat}/meetings',
        method: 'POST',
        body: {'title': _title, 'options': _options},
      );
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) socialNotice(context, 'Не удалось сохранить встречу.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Собрать компанию'),
    content: SingleChildScrollView(
      child: SizedBox(
        width: 360,
        child: SocialLoad(
          future: _brands,
          reload: () => setState(() => _brands = _load()),
          builder: (context, data) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                onChanged: (value) => _title = value,
                decoration: const InputDecoration(
                  labelText: 'Название встречи',
                ),
              ),
              DropdownButtonFormField<String>(
                initialValue: _brand?['id'] as String?,
                isExpanded: true,
                items: [
                  for (final brand in data as List<Json>)
                    DropdownMenuItem(
                      value: brand['id'] as String,
                      child: Text(brand['name'] as String),
                    ),
                ],
                onChanged: (id) {
                  if (id != null) _select(id);
                },
                decoration: const InputDecoration(labelText: 'Заведение'),
              ),
              DropdownButtonFormField<Json>(
                key: ValueKey(_brand?['id']),
                initialValue: _branch,
                isExpanded: true,
                items: [
                  for (final branch in _branches())
                    DropdownMenuItem(
                      value: branch,
                      child: Text(branch['name'] as String),
                    ),
                ],
                onChanged: (value) => setState(() {
                  _branch = value;
                  _item = null;
                }),
                decoration: const InputDecoration(labelText: 'Филиал'),
              ),
              DropdownButtonFormField<Json>(
                key: ValueKey(_branch?['id']),
                initialValue: _item,
                isExpanded: true,
                items: [
                  for (final item in socialRows(
                    _branch?['items'] ?? [],
                  ).where((item) => item['bookingMinutes'] != null))
                    DropdownMenuItem(
                      value: item,
                      child: Text(item['title'] as String),
                    ),
                ],
                onChanged: (value) => setState(() => _item = value),
                decoration: const InputDecoration(
                  labelText: 'Услуга с бронью (если есть)',
                ),
              ),
              TextField(
                onChanged: (value) => _date = value,
                decoration: const InputDecoration(
                  labelText: 'Дата и время UTC+5',
                  hintText: 'ГГГГ-ММ-ДД ЧЧ:ММ',
                ),
              ),
              OutlinedButton(
                onPressed: _options.length >= 8 ? null : _add,
                child: const Text('Добавить вариант'),
              ),
              for (final option in _options)
                ListTile(
                  dense: true,
                  title: Text(option['label'] as String),
                  trailing: IconButton(
                    tooltip: 'Убрать вариант',
                    onPressed: () => setState(() => _options.remove(option)),
                    icon: const Icon(Icons.close),
                  ),
                ),
            ],
          ),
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
        child: const Text('Открыть голосование'),
      ),
    ],
  );
}

class MeetingPage extends StatefulWidget {
  const MeetingPage({super.key, required this.api, required this.id});
  final ApiCatalog api;
  final String id;
  @override
  State<MeetingPage> createState() => _MeetingPageState();
}

class _MeetingPageState extends State<MeetingPage> {
  late Future<dynamic> _data = _load();
  String get _path => '/me/meetings/${widget.id}';
  Future<dynamic> _load() => widget.api.social(_path);
  void _reload() => setState(() => _data = _load());
  Future<void> _request(String path, String method, Json value) async {
    try {
      await widget.api.social(path, method: method, body: value);
      if (mounted) _reload();
    } catch (_) {
      if (mounted) {
        socialNotice(
          context,
          'Действие недоступно. Проверьте голосование и время.',
        );
      }
    }
  }

  Future<void> _book(Json option, int count) async {
    final item = {
      'id': option['itemId'],
      'title': option['title'],
      'price': option['price'],
      'bookingMinutes': option['bookingMinutes'],
    };
    final order = await showDialog<Json>(
      context: context,
      builder: (_) => InvoiceRequest(
        api: widget.api,
        item: item,
        requestId: widget.id,
        bookingAt: DateTime.parse(option['startsAt'] as String).toUtc(),
        partySize: count.clamp(1, 50),
      ),
    );
    if (order == null || !mounted) return;
    await _request(_path, 'PATCH', {'bookingId': order['id']});
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Встреча'),
      actions: [
        IconButton(
          onPressed: _reload,
          tooltip: 'Обновить',
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: SocialLoad(
      future: _data,
      reload: _reload,
      builder: (context, data) {
        final meeting = data as Json;
        final options = socialRows(meeting['options']);
        final winner = options
            .where((option) => option['id'] == meeting['winnerId'])
            .firstOrNull;
        final vote = meeting['vote'] as Json?;
        final proposal = meeting['booking'] as Json?;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              meeting['title'] as String,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            Text('Идут: ${meeting['going']}'),
            if (proposal?['bookingAt'] case final String scheduled)
              Text('Время брони: ${bookingLabel(DateTime.parse(scheduled))}'),
            if (proposal?['rescheduleAt'] case final String proposed)
              Text(
                'Ожидает согласования перенос на ${bookingLabel(DateTime.parse(proposed))}',
              ),

            if (proposal != null)
              Text(
                proposal['confirmed'] == true &&
                        proposal['status'] != 'cancelled'
                    ? 'Бронь подтверждена · ${shopStatus(proposal['status'])}'
                    : proposal['status'] == 'cancelled'
                    ? 'Бронь отменена'
                    : 'Ожидаем подтверждения',
              ),
            Wrap(
              spacing: 6,
              children: [
                for (final code in {
                  'going': 'Иду',
                  'maybe': 'Под вопросом',
                  'no': 'Не смогу',
                }.entries)
                  ChoiceChip(
                    label: Text(code.value),
                    selected: vote?['rsvp'] == code.key,
                    onSelected: (_) => _request('$_path/vote', 'PUT', {
                      'rsvp': code.key,
                      'optionId': vote?['optionId'],
                    }),
                  ),
              ],
            ),
            for (final option in options)
              Card(
                child: Column(
                  children: [
                    if (option['coverId'] != null)
                      AspectRatio(
                        aspectRatio: 2.5,
                        child: Image.network(
                          widget.api.brandMedia(option['coverId']).toString(),
                          fit: BoxFit.cover,
                        ),
                      ),
                    ListTile(
                      title: Text(
                        '${option['brand']} · ${bookingLabel(DateTime.parse(option['startsAt'] as String))}',
                      ),
                      subtitle: Text(
                        '${option['address']}\n${option['description']}\n${option['clubTerms']}\nГолосов: ${option['votes']}${option['price'] == null ? '' : ' · ${option['price']} ₸'}',
                      ),
                      onTap: () => openBrand(
                        context,
                        widget.api,
                        option['brandId'] as String,
                        branch: option['branchId'] as String,
                      ),
                    ),
                    if (winner == null)
                      Wrap(
                        children: [
                          TextButton(
                            onPressed: () => _request('$_path/vote', 'PUT', {
                              'rsvp': vote?['rsvp'] ?? 'going',
                              'optionId': option['id'],
                            }),
                            child: Text(
                              vote?['optionId'] == option['id']
                                  ? 'Ваш голос'
                                  : 'Голосовать',
                            ),
                          ),
                          if (meeting['organizer'] == true)
                            TextButton(
                              onPressed: () => _request(_path, 'PATCH', {
                                'winnerId': option['id'],
                              }),
                              child: const Text('Закрепить решение'),
                            ),
                        ],
                      )
                    else if (winner['id'] == option['id'])
                      const Text('Выбранный вариант'),
                  ],
                ),
              ),
            if (winner != null &&
                winner['itemId'] != null &&
                proposal == null &&
                meeting['organizer'] == true)
              FilledButton(
                onPressed: () => _book(winner, meeting['going'] as int),
                child: const Text('Забронировать'),
              ),
            if (meeting['joinCode'] != null)
              OutlinedButton(
                onPressed: () async {
                  final ref = await widget.api.social('/me/referrals') as Json;
                  final uri = Uri.parse(widget.api.baseUrl).replace(
                    path: '/',
                    queryParameters: {
                      'meeting': meeting['joinCode'],
                      'ref': ref['code'],
                    },
                  );
                  await Clipboard.setData(ClipboardData(text: uri.toString()));
                  if (context.mounted) {
                    socialNotice(context, 'Ссылка скопирована.');
                  }
                },
                child: const Text('Скопировать приглашение'),
              ),
            if (meeting['joinCode'] != null && meeting['organizer'] == true)
              TextButton(
                onPressed: () => _request(_path, 'PATCH', {'revoke': true}),
                child: const Text('Отключить ссылку'),
              ),
          ],
        );
      },
    ),
  );
}

class MeetingInvite extends StatefulWidget {
  const MeetingInvite({super.key, required this.api, required this.code});
  final ApiCatalog api;
  final String code;
  @override
  State<MeetingInvite> createState() => _MeetingInviteState();
}

class _MeetingInviteState extends State<MeetingInvite> {
  late Future<dynamic> _data = _load();
  String get _path => '/meetings/invite/${Uri.encodeComponent(widget.code)}';
  Future<dynamic> _load() => widget.api.social(_path, authenticated: false);
  Future<void> _join() async {
    if (!await socialSignIn(context, widget.api) || !mounted) return;
    try {
      final result =
          await widget.api.social('$_path/join', method: 'POST') as Json;
      if (mounted) {
        await Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) =>
                MeetingPage(api: widget.api, id: result['id'] as String),
          ),
        );
      }
    } catch (_) {
      if (mounted) socialNotice(context, 'Приглашение больше недоступно.');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Приглашение')),
    body: SocialLoad(
      future: _data,
      reload: () => setState(() => _data = _load()),
      builder: (context, data) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (data['coverId'] != null)
            AspectRatio(
              aspectRatio: 2.4,
              child: Image.network(
                widget.api.brandMedia(data['coverId']).toString(),
                fit: BoxFit.cover,
              ),
            ),
          Text(
            data['title'] as String,
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          Text('${data['brand']} · ${data['address']}'),
          Text(bookingLabel(DateTime.parse(data['startsAt'] as String))),
          Text(data['description'] as String),
          Text(data['clubTerms'] as String),
          FilledButton(onPressed: _join, child: const Text('Присоединиться')),
        ],
      ),
    ),
  );
}

class ReferralsPage extends StatefulWidget {
  const ReferralsPage({super.key, required this.api});
  final ApiCatalog api;
  @override
  State<ReferralsPage> createState() => _ReferralsPageState();
}

class _ReferralsPageState extends State<ReferralsPage> {
  late Future<dynamic> _data = widget.api.social('/me/referrals');
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Пригласить друзей')),
    body: SocialLoad(
      future: _data,
      reload: () => setState(() => _data = widget.api.social('/me/referrals')),
      builder: (context, data) {
        final credited = data['credited'] as int,
            rewards = data['rewards'] as int,
            goal = data['goal'] as int;
        final current = credited % goal;
        final link = Uri.parse(widget.api.baseUrl)
            .replace(
              path: '/',
              queryParameters: {'ref': data['code'] as String},
            )
            .toString();
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Приглашено $current из $goal',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: current / goal),
            const SizedBox(height: 8),
            Text(
              'Всего подтвердили номер: $credited · подарочных месяцев: $rewards',
            ),
            const Text(
              'За каждые 10 новых пользователей, подтвердивших номер по вашей ссылке, начисляется месяц M Club.',
            ),
            SelectableText(link),
            FilledButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: link));
                if (context.mounted) {
                  socialNotice(context, 'Ссылка скопирована.');
                }
              },
              child: const Text('Скопировать ссылку'),
            ),
          ],
        );
      },
    ),
  );
}
