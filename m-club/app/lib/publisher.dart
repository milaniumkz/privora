import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'catalog.dart';
import 'shop_widgets.dart' show bookingLabel, chooseVenueTime;
import 'social_widgets.dart';

class PublisherPanel extends StatefulWidget {
  const PublisherPanel({super.key, required this.api});
  final ApiCatalog api;
  @override
  State<PublisherPanel> createState() => _PublisherPanelState();
}

class _PublisherPanelState extends State<PublisherPanel> {
  late Future<dynamic> _data = widget.api.social('/partner/brands');
  @override
  Widget build(BuildContext context) => SocialLoad(
    future: _data,
    reload: () => setState(() => _data = widget.api.social('/partner/brands')),
    builder: (context, data) {
      final brands = socialRows(data);
      if (brands.isEmpty) {
        return const Center(child: Text('У вас пока нет доступных страниц.'));
      }
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          for (final brand in brands)
            Card(
              child: ListTile(
                leading: const Icon(Icons.storefront),
                title: Text(brand['name'] as String),
                subtitle: Text(
                  brand['owner'] == true
                      ? 'Владелец'
                      : brand['editorial'] == true
                      ? 'Редактор'
                      : 'Сотрудник филиала',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        PublisherBrand(api: widget.api, brand: brand),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}

class PublisherBrand extends StatefulWidget {
  const PublisherBrand({super.key, required this.api, required this.brand});
  final ApiCatalog api;
  final Json brand;
  @override
  State<PublisherBrand> createState() => _PublisherBrandState();
}

class _PublisherBrandState extends State<PublisherBrand> {
  late Json _brand = widget.brand;
  String get _id => _brand['id'] as String;
  String get _base => '/partner/brands/$_id';
  late Future<List<dynamic>> _data = _load();
  Future<List<dynamic>> _load() async => Future.wait([
    widget.api.social('/brands/$_id', authenticated: false),
    if (_brand['editorial'] == true)
      widget.api.social('$_base/posts')
    else
      Future.value(<Json>[]),
    if (_brand['advertising'] == true)
      widget.api.social('$_base/promotions')
    else
      Future.value(<String, dynamic>{
        'campaigns': <Json>[],
        'bankAvailable': false,
      }),
    if (_brand['editorial'] == true)
      widget.api.social('/brands/$_id/reviews', authenticated: false)
    else
      Future.value(<Json>[]),
  ]);
  void _reload() => setState(() => _data = _load());
  Future<void> _editProfile() async {
    final changes = await showDialog<Json>(
      context: context,
      builder: (_) => BrandProfileEditor(api: widget.api, brand: _brand),
    );
    if (changes != null && mounted) {
      setState(() => _brand = {..._brand, ...changes});
    }
  }

  Future<void> _editPost(List<Json> branches, [Json? post]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => PostEditor(
        api: widget.api,
        brand: _brand,
        branches: branches,
        post: post,
      ),
    );
    if (mounted && saved == true) _reload();
  }

  Future<void> _delete(Json post) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Удалить публикацию?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.api.social('$_base/posts/${post['id']}', method: 'DELETE');
      if (mounted) _reload();
    } catch (_) {
      if (mounted) socialNotice(context, 'Не удалось удалить публикацию.');
    }
  }

  Future<void> _promote(List<Json> branches, [Json? post]) async {
    final created = await showDialog<Json>(
      context: context,
      builder: (_) => PromotionEditor(
        api: widget.api,
        brand: _brand,
        branches: branches,
        post: post,
      ),
    );
    if (created == null || !mounted) return;
    _reload();
    await _preview(created);
  }

  Future<void> _preview(Json campaign) async {
    final id = campaign['id'];
    try {
      final card =
          await widget.api.social('/partner/promotions/$id/preview') as Json;
      if (!mounted) return;
      final submit = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Предпросмотр объявления'),
          content: SingleChildScrollView(
            child: SizedBox(
              width: 380,
              child: SocialPostCard(api: widget.api, post: card, preview: true),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Закрыть'),
            ),
            if (campaign['state'] == 'draft')
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('На модерацию'),
              ),
          ],
        ),
      );
      if (mounted && submit == true) await _state(campaign, 'submitted');
    } catch (_) {
      if (mounted) socialNotice(context, 'Предпросмотр недоступен.');
    }
  }

  Future<void> _state(Json campaign, String state) async {
    try {
      await widget.api.social(
        '/partner/promotions/${campaign['id']}/state',
        method: 'PATCH',
        body: {'state': state},
      );
      if (mounted) _reload();
    } catch (_) {
      if (mounted) {
        socialNotice(
          context,
          'Состояние кампании пока не позволяет выполнить действие.',
        );
      }
    }
  }

  Future<void> _payment(Json campaign) async {
    try {
      final payment =
          await widget.api.social(
                '/partner/promotions/${campaign['id']}/payment',
                method: 'POST',
              )
              as Json;
      if (payment['paymentUrl'] case final String link) {
        final uri = Uri.tryParse(link);
        if (uri?.scheme == 'https' && uri?.host == 'pay.kaspi.kz') {
          await launchUrl(uri!, mode: LaunchMode.externalApplication);
        }
      } else if (mounted) {
        socialNotice(
          context,
          payment['status'] == 'paid'
              ? 'Оплата подтверждена.'
              : 'Платёж проверяется.',
        );
      }
      if (mounted) _reload();
    } catch (_) {
      if (mounted) socialNotice(context, 'Ссылка на оплату пока недоступна.');
    }
  }

  Future<void> _report(Json campaign) async {
    try {
      final data =
          await widget.api.social(
                '/partner/promotions/${campaign['id']}/report',
              )
              as Json;
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Отчёт кампании'),
          content: Text(
            'Обычные показы: ${data['organicViews']}\nПлатные показы: ${data['paidViews']}\nРасход: ${data['spend']} ₸\nПереходы: ${data['clicks']}\nПодтверждённые брони: ${data['bookings']}\nВизиты: ${data['visits']}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Закрыть'),
            ),
          ],
        ),
      );
    } catch (_) {
      if (mounted) socialNotice(context, 'Отчёт недоступен.');
    }
  }

  Future<void> _reply(Json review, {bool report = false}) async {
    final input = await socialPrompt(
      context,
      report ? 'Сообщить о нарушении' : 'Ответить на отзыв',
      initial: report ? '' : review['reply'] as String? ?? '',
    );
    if (input == null || input.isEmpty || !mounted) return;
    try {
      await widget.api.social(
        report
            ? '/reviews/${review['id']}/report'
            : '$_base/reviews/${review['id']}/reply',
        method: 'PUT',
        body: report ? {'reason': input} : {'body': input},
      );
      if (mounted) {
        if (report) {
          socialNotice(context, 'Модератор получит жалобу.');
        } else {
          _reload();
        }
      }
    } catch (_) {
      if (mounted) socialNotice(context, 'Не удалось выполнить действие.');
    }
  }

  Future<void> _permissions(List<Json> branches) async {
    final draft = await showDialog<Json>(
      context: context,
      builder: (_) => BrandAccessEditor(api: widget.api, branches: branches),
    );
    if (draft == null || !mounted) return;
    try {
      await widget.api.social(
        '$_base/staff/${draft['id']}',
        method: 'PUT',
        body: draft,
      );
      if (mounted) socialNotice(context, 'Права обновлены.');
    } catch (_) {
      if (mounted) socialNotice(context, 'Не удалось изменить права.');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(_brand['name'] as String),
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
      builder: (context, values) {
        final details = values[0] as Json;
        final reviews = socialRows(values[3]);
        final branches = socialRows(details['branches']);
        final posts = socialRows(values[1]);
        final promo = values[2] as Json;
        final campaigns = socialRows(promo['campaigns']);
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: () => openBrand(context, widget.api, _id),
                      child: const Text('Открыть страницу'),
                    ),
                    if (_brand['editorial'] == true)
                      OutlinedButton(
                        onPressed: _editProfile,
                        child: const Text('Оформление профиля'),
                      ),
                    if (_brand['owner'] == true)
                      OutlinedButton(
                        onPressed: () => _permissions(branches),
                        child: const Text('Права сотрудников'),
                      ),
                  ],
                ),
                if (_brand['editorial'] == true) ...[
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: () => _editPost(branches),
                    icon: const Icon(Icons.add),
                    label: const Text('Новая публикация'),
                  ),
                  if (posts.isEmpty)
                    const Text('Публикаций и черновиков пока нет.'),
                  for (final post in posts)
                    ListTile(
                      title: Text(
                        (post['body'] as String).isEmpty
                            ? 'Медиапубликация'
                            : post['body'] as String,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        post['state'] == 'draft'
                            ? 'Черновик'
                            : DateTime.parse(
                                post['publishAt'] as String,
                              ).isAfter(DateTime.now())
                            ? 'Запланировано: ${bookingLabel(DateTime.parse(post['publishAt'] as String))}'
                            : post['pinned'] == true
                            ? 'Опубликовано · закреплено'
                            : 'Опубликовано',
                      ),
                      onTap: () => _editPost(branches, post),
                      trailing: PopupMenuButton<String>(
                        itemBuilder: (_) => [
                          if (_brand['advertising'] == true &&
                              post['state'] == 'published' &&
                              !DateTime.parse(
                                post['publishAt'] as String,
                              ).isAfter(DateTime.now()))
                            const PopupMenuItem(
                              value: 'promote',
                              child: Text('Продвигать'),
                            ),
                          const PopupMenuItem(
                            value: 'delete',
                            child: Text('Удалить'),
                          ),
                        ],
                        onSelected: (action) {
                          if (action == 'promote') {
                            _promote(branches, post);
                          } else {
                            _delete(post);
                          }
                        },
                      ),
                    ),
                  if (reviews.isNotEmpty) const Divider(),
                  for (final review in reviews)
                    ListTile(
                      title: Text('★ ${review['rating']} · ${review['body']}'),
                      subtitle: review['reply'] == null
                          ? null
                          : Text('Ответ: ${review['reply']}'),
                      trailing: PopupMenuButton<String>(
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: 'reply',
                            child: Text('Ответить'),
                          ),
                          PopupMenuItem(
                            value: 'report',
                            child: Text('Пожаловаться'),
                          ),
                        ],
                        onSelected: (action) =>
                            _reply(review, report: action == 'report'),
                      ),
                    ),
                ],
                if (_brand['advertising'] == true) ...[
                  const Divider(),
                  Text(
                    'Продвижение',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const Text(
                    '1 ₸ за выданный показ. Оплата и модерация обязательны перед запуском.',
                  ),
                  FilledButton.tonal(
                    onPressed: () => _promote(branches),
                    child: const Text('Создать объявление'),
                  ),
                  for (final campaign in campaigns)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              campaign['body'] as String? ??
                                  'Продвижение публикации',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              '${promotionState(campaign['state'])} · ${campaign['daily_budget']} ₸ в день · Всего ${campaign['total_budget']} ₸',
                            ),
                            if (campaign['moderation_reason'] != null)
                              Text(campaign['moderation_reason'] as String),
                            Wrap(
                              spacing: 4,
                              children: [
                                TextButton(
                                  onPressed: () => _preview(campaign),
                                  child: const Text('Предпросмотр'),
                                ),
                                TextButton(
                                  onPressed: () => _report(campaign),
                                  child: const Text('Отчёт'),
                                ),
                                if (campaign['state'] == 'approved' &&
                                    campaign['bank_paid'] != true &&
                                    campaign['manual_paid_at'] == null)
                                  if (promo['bankAvailable'] == true)
                                    TextButton(
                                      onPressed: () => _payment(campaign),
                                      child: const Text('Оплатить через Kaspi'),
                                    )
                                  else
                                    const Text(
                                      'Ожидает ручного подтверждения оплаты администратором.',
                                    ),
                                if ([
                                      'approved',
                                      'paused',
                                    ].contains(campaign['state']) &&
                                    (campaign['bank_paid'] == true ||
                                        campaign['manual_paid_at'] != null))
                                  TextButton(
                                    onPressed: () => _state(campaign, 'active'),
                                    child: const Text('Запустить'),
                                  ),
                                if (campaign['state'] == 'active')
                                  TextButton(
                                    onPressed: () => _state(campaign, 'paused'),
                                    child: const Text('Пауза'),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    ),
  );
}

String promotionState(Object? state) => switch (state) {
  'draft' => 'Черновик',
  'submitted' => 'На проверке',
  'approved' => 'Одобрено',
  'rejected' => 'Отклонено',
  'active' => 'Активна',
  'paused' => 'На паузе',
  _ => 'Неизвестно',
};

Future<Json?> pickBrandMedia(
  ApiCatalog api,
  String brand, {
  bool photosOnly = false,
  bool advertising = false,
}) async {
  final formats = XTypeGroup(
    label: photosOnly ? 'Фото' : 'Фото и видео',
    extensions: ['jpg', 'jpeg', 'png', 'webp', if (!photosOnly) 'mp4'],
    mimeTypes: [
      'image/jpeg',
      'image/png',
      'image/webp',
      if (!photosOnly) 'video/mp4',
    ],
    uniformTypeIdentifiers: [
      'public.jpeg',
      'public.png',
      'org.webmproject.webp',
      if (!photosOnly) 'public.mpeg-4',
    ],
  );
  final file = await openFile(acceptedTypeGroups: [formats]);
  if (file == null) return null;
  final suffix = file.name.toLowerCase().split('.').last;
  final type = switch (suffix) {
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'webp' => 'image/webp',
    'mp4' => 'video/mp4',
    _ => null,
  };
  if (type == null ||
      await file.length() > (type == 'video/mp4' ? 12 : 2) * 1024 * 1024) {
    throw const FormatException('media');
  }
  return api.uploadBrandMedia(
    brand,
    await file.readAsBytes(),
    type,
    advertising: advertising,
  );
}

class BrandProfileEditor extends StatefulWidget {
  const BrandProfileEditor({super.key, required this.api, required this.brand});
  final ApiCatalog api;
  final Json brand;
  @override
  State<BrandProfileEditor> createState() => _BrandProfileEditorState();
}

class _BrandProfileEditorState extends State<BrandProfileEditor> {
  late String _description = widget.brand['description'] as String;
  late String _terms = widget.brand['clubTerms'] as String;
  late Object? _avatar = widget.brand['avatarId'],
      _cover = widget.brand['coverId'];
  String? _avatarPreview, _coverPreview;
  bool _busy = false;
  Future<void> _add(bool cover) async {
    setState(() => _busy = true);
    try {
      final item = await pickBrandMedia(
        widget.api,
        widget.brand['id'] as String,
        photosOnly: true,
      );
      if (item != null && mounted) {
        setState(() {
          if (cover) {
            _cover = item['id'];
            _coverPreview = item['preview'] as String?;
          } else {
            _avatar = item['id'];
            _avatarPreview = item['preview'] as String?;
          }
        });
      }
    } catch (_) {
      if (mounted) {
        socialNotice(context, 'Выберите PNG, JPEG или WebP до 2 МБ.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    final data = {
      'description': _description.trim(),
      'clubTerms': _terms.trim(),
      'avatarId': _avatar,
      'coverId': _cover,
    };
    try {
      await widget.api.social(
        '/partner/brands/${widget.brand['id']}/profile',
        method: 'PUT',
        body: data,
      );
      if (mounted) Navigator.pop(context, data);
    } catch (_) {
      if (mounted) socialNotice(context, 'Профиль не сохранён.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Оформление страницы'),
    content: SingleChildScrollView(
      child: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_cover != null)
              AspectRatio(
                aspectRatio: 2.5,
                child: Image.network(
                  widget.api
                      .brandMedia(_cover!, preview: _coverPreview)
                      .toString(),
                  fit: BoxFit.cover,
                ),
              ),
            if (_avatar != null)
              CircleAvatar(
                backgroundImage: NetworkImage(
                  widget.api
                      .brandMedia(_avatar!, preview: _avatarPreview)
                      .toString(),
                ),
              ),
            Wrap(
              children: [
                TextButton(
                  onPressed: _busy ? null : () => _add(false),
                  child: const Text('Загрузить аватар'),
                ),
                TextButton(
                  onPressed: _busy ? null : () => _add(true),
                  child: const Text('Загрузить обложку'),
                ),
              ],
            ),
            TextFormField(
              initialValue: _description,
              onChanged: (value) => _description = value,
              maxLines: 3,
              maxLength: 2000,
              decoration: const InputDecoration(labelText: 'Описание'),
            ),
            TextFormField(
              initialValue: _terms,
              onChanged: (value) => _terms = value,
              maxLines: 3,
              maxLength: 2000,
              decoration: const InputDecoration(labelText: 'Условия клуба'),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _busy ? null : _save,
        child: const Text('Сохранить'),
      ),
    ],
  );
}

class PostEditor extends StatefulWidget {
  const PostEditor({
    super.key,
    required this.api,
    required this.brand,
    required this.branches,
    this.post,
  });
  final ApiCatalog api;
  final Json brand;
  final List<Json> branches;
  final Json? post;
  @override
  State<PostEditor> createState() => _PostEditorState();
}

class _PostEditorState extends State<PostEditor> {
  late String _text = widget.post?['body'] as String? ?? '';
  late String? _branch = widget.post?['branchId'] as String?;
  late bool _pinned = widget.post?['pinned'] == true;
  late DateTime? _when = DateTime.tryParse(
    widget.post?['publishAt'] as String? ?? '',
  );
  late final _media = [...socialRows(widget.post?['media'] ?? [])];
  bool _busy = false;
  Future<void> _upload() async {
    setState(() => _busy = true);
    try {
      final item = await pickBrandMedia(
        widget.api,
        widget.brand['id'] as String,
      );
      if (item != null && mounted) setState(() => _media.add(item));
    } catch (_) {
      if (mounted) {
        socialNotice(context, 'Фото до 2 МБ, MP4 H.264 до 12 МБ и 30 секунд.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save(String state) async {
    if (_text.trim().isEmpty && _media.isEmpty) {
      socialNotice(context, 'Добавьте текст или медиа.');
      return;
    }
    setState(() => _busy = true);
    try {
      final id = widget.post?['id'];
      final path = '/partner/brands/${widget.brand['id']}/posts';
      await widget.api.social(
        id == null ? path : '$path/$id',
        method: id == null ? 'POST' : 'PUT',
        body: {
          'body': _text,
          'branchId': _branch,
          'media': _media.map((item) => item['id']).toList(),
          'state': state,
          'pinned': _pinned,
          'publishAt': _when?.toUtc().toIso8601String(),
        },
      );
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        socialNotice(
          context,
          'Не удалось сохранить публикацию. Если она продвигается, сначала завершите кампанию.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.post == null ? 'Новая публикация' : 'Редактировать публикацию',
    ),
    content: SingleChildScrollView(
      child: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_media.isNotEmpty)
              MediaCarousel(api: widget.api, media: _media),
            Wrap(
              spacing: 3,
              children: [
                for (var i = 0; i < _media.length; i++)
                  InputChip(
                    label: Text('Медиа ${i + 1}'),
                    onDeleted: _busy
                        ? null
                        : () {
                            setState(() => _media.removeAt(i));
                          },
                  ),
              ],
            ),
            OutlinedButton.icon(
              onPressed: _busy || _media.length >= 8 ? null : _upload,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: const Text('Добавить медиа'),
            ),
            TextFormField(
              initialValue: _text,
              onChanged: (value) => _text = value,
              enabled: !_busy,
              maxLines: 3,
              maxLength: 3000,
              decoration: const InputDecoration(labelText: 'Текст'),
            ),
            DropdownButtonFormField<String>(
              initialValue: _branch ?? '',
              isExpanded: true,
              items: [
                const DropdownMenuItem(value: '', child: Text('Весь бренд')),
                for (final branch in widget.branches)
                  DropdownMenuItem(
                    value: branch['id'] as String,
                    child: Text(branch['name'] as String),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (value) =>
                        setState(() => _branch = value == '' ? null : value),
              decoration: const InputDecoration(labelText: 'Филиал'),
            ),
            SwitchListTile(
              value: _pinned,
              title: const Text('Закрепить'),
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _pinned = value),
            ),
            TextButton(
              onPressed: _busy
                  ? null
                  : () async {
                      final next = await chooseVenueTime(
                        context,
                        'Время публикации',
                      );
                      if (mounted && next != null) setState(() => _when = next);
                    },
              child: Text(
                _when == null
                    ? 'Запланировать на дату и время'
                    : bookingLabel(_when!),
              ),
            ),
            if (_when != null)
              TextButton(
                onPressed: _busy ? null : () => setState(() => _when = null),
                child: const Text('Опубликовать без расписания'),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      TextButton(
        onPressed: _busy ? null : () => _save('draft'),
        child: const Text('В черновики'),
      ),
      FilledButton(
        onPressed: _busy ? null : () => _save('published'),
        child: Text(
          _when?.isAfter(DateTime.now()) == true
              ? 'Запланировать'
              : 'Опубликовать',
        ),
      ),
    ],
  );
}

class PromotionEditor extends StatefulWidget {
  const PromotionEditor({
    super.key,
    required this.api,
    required this.brand,
    required this.branches,
    this.post,
  });
  final ApiCatalog api;
  final Json brand;
  final List<Json> branches;
  final Json? post;
  @override
  State<PromotionEditor> createState() => _PromotionEditorState();
}

class _PromotionEditorState extends State<PromotionEditor> {
  late final _branches = widget.branches
      .where(
        (branch) =>
            widget.post?['branchId'] == null ||
            branch['id'] == widget.post?['branchId'],
      )
      .toList();
  late Json? _branch = _branches.firstOrNull;
  Json? _item;
  late Future<dynamic> _availableDistricts = _districts();
  String _body = '', _objective = 'profile', _daily = '', _total = '';
  DateTime? _start, _end;
  bool _busy = false;
  final _audience = <String>{}, _pickedDistricts = <String>{};
  final _media = <Json>[];
  Future<dynamic> _districts() => _branch == null
      ? Future.value(<String>[])
      : widget.api.social(
          '/feed/districts?city=${Uri.encodeComponent(_branch!['cityId'] as String)}',
          authenticated: false,
        );
  Future<void> _save() async {
    final daily = int.tryParse(_daily), total = int.tryParse(_total);
    if (_branch == null ||
        daily == null ||
        total == null ||
        daily < 1 ||
        total < daily ||
        _end == null ||
        (_objective == 'booking' && _item == null)) {
      socialNotice(
        context,
        'Проверьте филиал, даты, бюджет и услугу бронирования.',
      );
      return;
    }
    setState(() => _busy = true);
    try {
      final row =
          await widget.api.social(
                '/partner/brands/${widget.brand['id']}/promotions',
                method: 'POST',
                body: {
                  'branchId': _branch!['id'],
                  'cityId': _branch!['cityId'],
                  'postId': widget.post?['id'],
                  'body': _body,
                  'objective': _objective,
                  'bookingItemId': _item?['id'],
                  'interests': _audience.toList(),
                  'districts': _pickedDistricts.toList(),
                  'startsAt': (_start ?? DateTime.now())
                      .toUtc()
                      .toIso8601String(),
                  'endsAt': _end!.toUtc().toIso8601String(),
                  'dailyBudget': daily,
                  'totalBudget': total,
                  'media': _media.map((item) => item['id']).toList(),
                },
              )
              as Json;
      if (mounted) Navigator.pop(context, row);
    } catch (_) {
      if (mounted) {
        socialNotice(
          context,
          'Не удалось создать объявление. Проверьте настройки.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _upload() async {
    setState(() => _busy = true);
    try {
      final item = await pickBrandMedia(
        widget.api,
        widget.brand['id'] as String,
        advertising: true,
      );
      if (item != null && mounted) setState(() => _media.add(item));
    } catch (_) {
      if (mounted) {
        socialNotice(
          context,
          'Фото до 2 МБ, видео MP4 H.264 до 12 МБ и 30 секунд.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _date(bool start) async {
    final date = await chooseVenueTime(
      context,
      start ? 'Старт кампании' : 'Окончание кампании',
    );
    if (date != null && mounted) {
      setState(() {
        if (start) {
          _start = date;
        } else {
          _end = date;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Настройки продвижения'),
    content: SingleChildScrollView(
      child: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.post == null) ...[
              TextField(
                onChanged: (value) => _body = value,
                maxLines: 3,
                maxLength: 3000,
                decoration: const InputDecoration(
                  labelText: 'Текст объявления',
                ),
              ),
              if (_media.isNotEmpty)
                MediaCarousel(api: widget.api, media: _media),
              OutlinedButton(
                onPressed: _busy || _media.length >= 8 ? null : _upload,
                child: const Text('Добавить медиа'),
              ),
            ],
            DropdownButtonFormField<Json>(
              initialValue: _branch,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Филиал'),
              items: [
                for (final branch in _branches)
                  DropdownMenuItem(
                    value: branch,
                    child: Text(branch['name'] as String),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() {
                      _branch = value;
                      _item = null;
                      _pickedDistricts.clear();
                      _availableDistricts = _districts();
                    }),
            ),
            DropdownButtonFormField<String>(
              initialValue: _objective,
              decoration: const InputDecoration(labelText: 'Цель'),
              items: const [
                DropdownMenuItem(
                  value: 'profile',
                  child: Text('Просмотры страницы'),
                ),
                DropdownMenuItem(
                  value: 'booking',
                  child: Text('Переходы к брони'),
                ),
                DropdownMenuItem(
                  value: 'visit',
                  child: Text('Подтверждённые визиты'),
                ),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() {
                      _objective = value!;
                      if (value != 'booking') _item = null;
                    }),
            ),
            if (_objective == 'booking')
              DropdownButtonFormField<Json>(
                key: ValueKey(_branch?['id']),
                initialValue: _item,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Услуга для брони',
                ),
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
              ),
            const SizedBox(height: 8),
            const Text('Интересы (пусто — весь город)'),
            Wrap(
              spacing: 4,
              children: [
                for (final interest in socialInterestNames.entries)
                  FilterChip(
                    label: Text(interest.value),
                    selected: _audience.contains(interest.key),
                    onSelected: (value) => setState(() {
                      if (value) {
                        _audience.add(interest.key);
                      } else {
                        _audience.remove(interest.key);
                      }
                    }),
                  ),
              ],
            ),
            SocialLoad(
              future: _availableDistricts,
              reload: () => setState(() => _availableDistricts = _districts()),
              builder: (context, data) => Wrap(
                spacing: 4,
                children: [
                  for (final district in (data as List).cast<String>())
                    FilterChip(
                      label: Text(district),
                      selected: _pickedDistricts.contains(district),
                      onSelected: (value) => setState(() {
                        if (value) {
                          _pickedDistricts.add(district);
                        } else {
                          _pickedDistricts.remove(district);
                        }
                      }),
                    ),
                ],
              ),
            ),
            TextField(
              keyboardType: TextInputType.number,
              onChanged: (value) => _daily = value,
              decoration: const InputDecoration(labelText: 'Лимит в день, ₸'),
            ),
            TextField(
              keyboardType: TextInputType.number,
              onChanged: (value) => _total = value,
              decoration: const InputDecoration(labelText: 'Общий бюджет, ₸'),
            ),
            TextButton(
              onPressed: _busy ? null : () => _date(true),
              child: Text(
                _start == null
                    ? 'Старт: сразу после запуска'
                    : bookingLabel(_start!),
              ),
            ),
            TextButton(
              onPressed: _busy ? null : () => _date(false),
              child: Text(
                _end == null ? 'Дата окончания' : bookingLabel(_end!),
              ),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _busy ? null : _save,
        child: const Text('Предпросмотр'),
      ),
    ],
  );
}

class BrandAccessEditor extends StatefulWidget {
  const BrandAccessEditor({
    super.key,
    required this.api,
    required this.branches,
  });
  final ApiCatalog api;
  final List<Json> branches;
  @override
  State<BrandAccessEditor> createState() => _BrandAccessEditorState();
}

class _BrandAccessEditorState extends State<BrandAccessEditor> {
  late Future<List<Json>> _staff = _load();
  bool _editor = true, _advertising = false;
  String? _id;
  Future<List<Json>> _load() async {
    final results = await Future.wait(
      widget.branches.map(
        (branch) => widget.api
            .social('/partner/branches/${branch['id']}/staff')
            .then(socialRows, onError: (Object _) => <Json>[]),
      ),
    );
    return {
      for (final row in results.expand((rows) => rows)) row['id']: row,
    }.values.toList();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Права сотрудника'),
    content: SingleChildScrollView(
      child: SizedBox(
        width: 350,
        child: SocialLoad(
          future: _staff,
          reload: () => setState(() => _staff = _load()),
          builder: (context, data) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _id,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Сотрудник'),
                items: [
                  for (final staff in data as List<Json>)
                    DropdownMenuItem(
                      value: staff['id'] as String,
                      child: Text(
                        staff['email'] as String? ?? staff['id'] as String,
                      ),
                    ),
                ],
                onChanged: (value) => setState(() => _id = value),
              ),
              SwitchListTile(
                value: _editor,
                title: const Text('Редактировать страницу и публикации'),
                onChanged: (value) => setState(() => _editor = value),
              ),
              SwitchListTile(
                value: _advertising,
                title: const Text('Управлять рекламным бюджетом'),
                onChanged: (value) => setState(() => _advertising = value),
              ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _id == null
            ? null
            : () => Navigator.pop(context, {
                'id': _id,
                'editorial': _editor,
                'advertising': _advertising,
              }),
        child: const Text('Сохранить'),
      ),
    ],
  );
}
