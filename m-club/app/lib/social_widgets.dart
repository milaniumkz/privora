import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'account_widgets.dart';
import 'catalog.dart';
import 'advertising.dart';
import 'guides.dart';
import 'loyalty.dart';
import 'shop_widgets.dart';
import 'social_chats.dart';

List<Json> socialRows(Object? data) => (data as List).cast<Json>();
const socialInterestNames = {
  'coffee': 'Кофе',
  'beauty': 'Красота',
  'auto': 'Авто',
  'family': 'Семейный отдых',
  'sport': 'Спорт',
  'food': 'Еда',
  'culture': 'Культура',
  'shopping': 'Покупки',
};

Future<bool> socialSignIn(BuildContext context, ApiCatalog api) async {
  if (api.signedIn) return true;
  return await Navigator.of(
        context,
      ).push<bool>(MaterialPageRoute(builder: (_) => SignInPage(api: api))) ==
      true;
}

Future<void> openBrand(
  BuildContext context,
  ApiCatalog api,
  String id, {
  String? branch,
  String? bookingItem,
  String? adView,
  VoidCallback? onSessionChanged,
  bool? favorite,
  Future<void> Function(bool)? onFavorite,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => BrandPage(
      api: api,
      id: id,
      initialBranch: branch,
      initialBookingItem: bookingItem,
      adView: adView,
      onSessionChanged: onSessionChanged,
      favorite: favorite,
      onFavorite: onFavorite,
    ),
  ),
);

void socialNotice(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

Future<String?> socialPrompt(
  BuildContext context,
  String title, {
  String initial = '',
  String label = 'Введите текст',
}) async {
  var value = initial;
  return showDialog<String>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(title),
      content: TextFormField(
        initialValue: initial,
        maxLines: 3,
        decoration: InputDecoration(labelText: label),
        onChanged: (text) => value = text,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, value.trim()),
          child: const Text('Сохранить'),
        ),
      ],
    ),
  );
}

class SocialLoad extends StatelessWidget {
  const SocialLoad({
    super.key,
    required this.future,
    required this.reload,
    required this.builder,
  });
  final Future<dynamic> future;
  final VoidCallback reload;
  final Widget Function(BuildContext, dynamic) builder;

  @override
  Widget build(BuildContext context) => FutureBuilder<dynamic>(
    future: future,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Center(
          child: TextButton(
            onPressed: reload,
            child: const Text('Не удалось загрузить. Повторить'),
          ),
        );
      }
      if (!snapshot.hasData ||
          snapshot.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      return builder(context, snapshot.data);
    },
  );
}

class CityFeed extends StatefulWidget {
  const CityFeed({super.key, required this.api, required this.city});
  final ApiCatalog api;
  final String city;

  @override
  State<CityFeed> createState() => _CityFeedState();
}

class _CityFeedState extends State<CityFeed> {
  bool _following = false;
  final _hidden = <String>{};
  late Future<dynamic> _future = _load();
  Future<Json> _load() async {
    final posts = socialRows(
      await widget.api.social(
        '/feed',
        method: 'POST',
        body: {'city': widget.city, 'mode': _following ? 'following' : 'city'},
      ),
    );
    if (_following) return {'posts': posts};
    try {
      final delivery = await adDelivery(widget.api);
      final own = delivery['own'] == true
          ? await ownPlacement(widget.api, widget.city, 'feed')
          : <Json>[];
      return {
        'posts': posts,
        'own': own,
        'unit': ((delivery['slots'] as Json)['feed'] as Json?)?['unit'],
      };
    } catch (_) {
      return {'posts': posts};
    }
  }

  void _reload() => setState(() => _future = _load());

  Future<void> _settings() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => InterestPage(api: widget.api, city: widget.city),
      ),
    );
    if (mounted && changed == true) _reload();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        child: Row(
          children: [
            IconButton(
              onPressed: () => showSearch<void>(
                context: context,
                delegate: BrandSearch(widget.api, widget.city),
              ),
              tooltip: 'Поиск заведений',
              icon: const Icon(Icons.search),
            ),
            Expanded(
              child: Center(
                child: SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: false, label: Text('В городе')),
                    ButtonSegment(value: true, label: Text('Подписки')),
                  ],
                  selected: {_following},
                  onSelectionChanged: (selection) => setState(() {
                    _following = selection.single;
                    _future = _load();
                  }),
                ),
              ),
            ),
            IconButton(
              onPressed: _settings,
              tooltip: 'Интересы и персонализация',
              icon: const Icon(Icons.tune),
            ),
            IconButton(
              onPressed: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => GuidePage(api: widget.api, city: widget.city),
                ),
              ),
              tooltip: 'Гид недели',
              icon: const Icon(Icons.emoji_events_outlined),
            ),
          ],
        ),
      ),
      Expanded(
        child: SocialLoad(
          future: _future,
          reload: _reload,
          builder: (context, data) {
            final loaded = data as Json;
            final posts = socialRows(
              loaded['posts'],
            ).where((row) => !_hidden.contains(row['id'])).toList();
            final own = socialRows(
              loaded['own'] ?? [],
            ).where((row) => !_hidden.contains(row['id'])).firstOrNull;
            final organic = posts
                .where((row) => row['sponsored'] != true)
                .toList();
            final hasPaid = posts.any((row) => row['sponsored'] == true);
            final unit = loaded['unit'] as String?;
            if (!hasPaid && own != null) {
              posts.insert(posts.length.clamp(0, 8), own);
            }
            final networkAfter = organic.length >= 9 ? organic[8]['id'] : null;
            return RefreshIndicator(
              onRefresh: () async {
                _reload();
                await _future.then<void>((_) {}, onError: (Object _) {});
              },
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 20),
                children: [
                  if (posts.isEmpty)
                    Center(
                      child: Text(
                        _following
                            ? 'Здесь появятся публикации ваших подписок.'
                            : 'В этом городе пока нет публикаций.',
                      ),
                    ),
                  for (final post in posts) ...[
                    SocialPostCard(
                      key: ValueKey(post['id']),
                      api: widget.api,
                      post: post,
                      onHide: () =>
                          setState(() => _hidden.add(post['id'] as String)),
                    ),
                    if (unit != null && post['id'] == networkAfter)
                      MobileAdSlot(
                        key: ValueKey(unit),
                        unit: unit,
                        surface: 'feed',
                      ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    ],
  );
}

class SocialPostCard extends StatefulWidget {
  const SocialPostCard({
    super.key,
    required this.api,
    required this.post,
    this.onHide,
    this.preview = false,
  });
  final ApiCatalog api;
  final Json post;
  final VoidCallback? onHide;
  final bool preview;

  @override
  State<SocialPostCard> createState() => _SocialPostCardState();
}

class _SocialPostCardState extends State<SocialPostCard> {
  late bool _liked = widget.post['liked'] == true;
  late bool _saved = widget.post['saved'] == true;
  late int _likes = widget.post['likes'] as int? ?? 0;
  bool _working = false;
  bool get _ad => widget.post['sponsored'] == true;

  Future<void> _action(String action) async {
    if (_working) return;
    setState(() => _working = true);
    try {
      if (!await socialSignIn(context, widget.api) || !mounted) return;
      final target = action == 'like' ? !_liked : !_saved;
      await widget.api.social(
        '/posts/${widget.post['id']}/action',
        method: 'PUT',
        body: {'action': action, 'active': target},
      );
      if (mounted) {
        setState(() {
          if (action == 'like') {
            _liked = target;
            _likes += target ? 1 : -1;
          } else {
            _saved = target;
          }
        });
      }
    } catch (_) {
      if (mounted) socialNotice(context, 'Действие не выполнено.');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _open() async {
    if (widget.preview) return;
    if (_ad && widget.post['viewId'] != null) {
      try {
        await widget.api.social(
          '/feed/ad-views/${widget.post['viewId']}/click',
          method: 'POST',
        );
      } catch (_) {
        if (mounted) socialNotice(context, 'Не удалось сохранить переход.');
      }
    }
    if (!mounted) return;
    await openBrand(
      context,
      widget.api,
      widget.post['brandId'] as String,
      branch: widget.post['branchId'] as String?,
      bookingItem: widget.post['bookingItemId'] as String?,
      adView: widget.post['viewId'] as String?,
    );
  }

  @override
  Widget build(BuildContext context) {
    final post = widget.post;
    final media = socialRows(post['media'] ?? []);
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            leading: post['avatarId'] == null
                ? const CircleAvatar(child: Icon(Icons.storefront_outlined))
                : CircleAvatar(
                    backgroundImage: NetworkImage(
                      widget.api.brandMedia(post['avatarId']).toString(),
                    ),
                  ),
            title: Text(post['brand'] as String? ?? 'Партнёр'),
            subtitle: _ad
                ? const Text('Реклама')
                : post['pinned'] == true
                ? const Text('Закреплено')
                : null,
            onTap: widget.preview ? null : _open,
            trailing: _ad && !widget.preview && widget.onHide != null
                ? PopupMenuButton<String>(
                    tooltip: 'Об объявлении',
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'why',
                        child: Text('Почему я это вижу'),
                      ),
                      PopupMenuItem(
                        value: 'hide',
                        child: Text('Скрыть объявление'),
                      ),
                    ],
                    onSelected: (choice) async {
                      if (choice == 'why') {
                        await showDialog<void>(
                          context: context,
                          builder: (dialog) => AlertDialog(
                            title: const Text('Почему я это вижу'),
                            content: Text(
                              post['why'] as String? ?? 'Выбранный город',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(dialog),
                                child: const Text('Закрыть'),
                              ),
                            ],
                          ),
                        );
                      } else {
                        try {
                          if (post['viewId'] != null) {
                            await widget.api.social(
                              '/feed/ad-views/${post['viewId']}/hide',
                              method: 'PUT',
                            );
                          }
                          if (mounted) widget.onHide?.call();
                        } catch (_) {
                          if (context.mounted) {
                            socialNotice(context, 'Объявление не скрыто.');
                          }
                        }
                      }
                    },
                  )
                : null,
          ),
          if (media.isNotEmpty) MediaCarousel(api: widget.api, media: media),
          if ((post['body'] as String? ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              child: Text(post['body'] as String),
            ),
          if (_ad)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: FilledButton(
                onPressed: widget.preview ? null : _open,
                child: Text(
                  post['objective'] == 'booking'
                      ? 'К бронированию'
                      : 'Открыть заведение',
                ),
              ),
            )
          else if (!widget.preview)
            Row(
              children: [
                IconButton(
                  onPressed: _working ? null : () => _action('like'),
                  tooltip: 'Нравится',
                  icon: Icon(_liked ? Icons.favorite : Icons.favorite_border),
                ),
                Text('$_likes'),
                IconButton(
                  onPressed: () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CommentsPage(
                        api: widget.api,
                        id: post['id'] as String,
                      ),
                    ),
                  ),
                  tooltip: 'Комментарии',
                  icon: const Icon(Icons.chat_bubble_outline),
                ),
                const Spacer(),
                IconButton(
                  onPressed: _working ? null : () => _action('save'),
                  tooltip: 'Сохранить публикацию',
                  icon: Icon(_saved ? Icons.bookmark : Icons.bookmark_outline),
                ),
                IconButton(
                  onPressed: () => shareToChat(
                    context,
                    widget.api,
                    post['brandId'] as String,
                    post: post['id'] as String,
                  ),
                  tooltip: 'Предложить друзьям',
                  icon: const Icon(Icons.send_outlined),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class MediaCarousel extends StatefulWidget {
  const MediaCarousel({super.key, required this.api, required this.media});
  final ApiCatalog api;
  final List<Json> media;
  @override
  State<MediaCarousel> createState() => _MediaCarouselState();
}

class _MediaCarouselState extends State<MediaCarousel> {
  int _current = 0;
  @override
  Widget build(BuildContext context) => Column(
    children: [
      AspectRatio(
        aspectRatio: 1.55,
        child: PageView.builder(
          itemCount: widget.media.length,
          onPageChanged: (page) => setState(() => _current = page),
          itemBuilder: (context, index) {
            final item = widget.media[index];
            final uri = widget.api.brandMedia(
              item['id']!,
              preview: item['preview'] as String?,
            );
            return item['type'] == 'video/mp4'
                ? PostVideo(uri: uri)
                : Image.network(
                    uri.toString(),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const Center(
                      child: Icon(Icons.image_not_supported_outlined),
                    ),
                  );
          },
        ),
      ),
      if (widget.media.length > 1)
        Padding(
          padding: const EdgeInsets.only(top: 5),
          child: Text('${_current + 1} / ${widget.media.length}'),
        ),
    ],
  );
}

class PostVideo extends StatefulWidget {
  const PostVideo({super.key, required this.uri});
  final Uri uri;
  @override
  State<PostVideo> createState() => _PostVideoState();
}

class _PostVideoState extends State<PostVideo> {
  VideoPlayerController? _video;
  bool _failed = false;
  bool _starting = false;

  Future<void> _toggle() async {
    if (_starting) return;
    final existing = _video;
    if (existing != null && existing.value.isInitialized) {
      if (existing.value.isPlaying) {
        await existing.pause();
      } else {
        await existing.play();
      }
      if (mounted) setState(() {});
      return;
    }
    setState(() {
      _starting = true;
      _failed = false;
    });
    final video = VideoPlayerController.networkUrl(widget.uri);
    _video = video;
    try {
      await video.initialize();
      if (mounted) await video.play();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
      await video.dispose();
      if (identical(_video, video)) _video = null;
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  void dispose() {
    _video?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final video = _video;
    return ColoredBox(
      color: const Color(0xff112c24),
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (video?.value.isInitialized == true)
            AspectRatio(
              aspectRatio: video!.value.aspectRatio,
              child: VideoPlayer(video),
            ),
          IconButton.filledTonal(
            onPressed: _starting ? null : _toggle,
            tooltip: _failed
                ? 'Повторить видео'
                : video?.value.isPlaying == true
                ? 'Пауза'
                : 'Смотреть видео',
            icon: _starting
                ? const CircularProgressIndicator()
                : Icon(
                    video?.value.isPlaying == true
                        ? Icons.pause
                        : Icons.play_arrow,
                  ),
          ),
        ],
      ),
    );
  }
}

class BrandPage extends StatefulWidget {
  const BrandPage({
    super.key,
    required this.api,
    required this.id,
    this.initialBranch,
    this.initialBookingItem,
    this.adView,
    this.onSessionChanged,
    this.favorite,
    this.onFavorite,
  });
  final ApiCatalog api;
  final String id;
  final String? initialBranch, initialBookingItem, adView;
  final VoidCallback? onSessionChanged;
  final bool? favorite;
  final Future<void> Function(bool)? onFavorite;
  @override
  State<BrandPage> createState() => _BrandPageState();
}

class _BrandPageState extends State<BrandPage> {
  late Future<dynamic> _brand = _load();
  late Future<dynamic> _section = _loadSection();
  int _tab = 0;
  bool _following = false;
  bool _busy = false;
  late bool? _favorite = widget.favorite;
  String get _path => '/brands/${Uri.encodeComponent(widget.id)}';
  Future<dynamic> _load() => widget.api.social(_path, authenticated: false);
  Future<dynamic> _loadSection() => widget.api.social(
    '$_path/${_tab == 0 ? 'posts' : 'reviews'}',
    authenticated: false,
  );

  @override
  void initState() {
    super.initState();
    if (widget.initialBookingItem != null) _tab = 2;
    if (widget.api.signedIn) unawaited(_readFollow());
  }

  Future<void> _readFollow() async {
    try {
      final result = await widget.api.social('/me$_path/follow') as Json;
      if (mounted) setState(() => _following = result['following'] == true);
    } catch (_) {
      // Public profile remains available without a session.
    }
  }

  Future<void> _follow() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final wasSignedIn = widget.api.signedIn;
      if (!await socialSignIn(context, widget.api) || !mounted) return;
      if (!wasSignedIn) {
        widget.onSessionChanged?.call();
        await _readFollow();
      }
      await widget.api.social(
        '/me$_path/follow',
        method: 'PUT',
        body: {'following': !_following},
      );
      if (mounted) setState(() => _following = !_following);
    } catch (_) {
      if (mounted) socialNotice(context, 'Не удалось изменить подписку.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _review() async {
    if (!await socialSignIn(context, widget.api) || !mounted) return;
    widget.onSessionChanged?.call();
    try {
      final records = socialRows(await widget.api.social('/me$_path/visits'));
      if (!mounted) return;
      if (records.isEmpty) {
        socialNotice(context, 'Отзыв доступен после подтверждённого визита.');
        return;
      }
      final edited = await showDialog<bool>(
        context: context,
        builder: (_) => VerifiedReviewEditor(
          api: widget.api,
          path: '/me$_path/review',
          visits: records,
        ),
      );
      if (mounted && edited == true) setState(() => _section = _loadSection());
    } catch (_) {
      if (mounted) socialNotice(context, 'История визитов недоступна.');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Заведение'),
      leading: BackButton(onPressed: () => Navigator.pop(context)),
    ),
    body: SocialLoad(
      future: _brand,
      reload: () => setState(() => _brand = _load()),
      builder: (context, data) {
        final brand = data as Json;
        final branches = socialRows(brand['branches']);
        final chosen =
            branches
                .where((branch) => branch['id'] == widget.initialBranch)
                .firstOrNull ??
            branches.firstOrNull;
        final booking = branches.any(
          (branch) => socialRows(
            branch['items'],
          ).any((item) => item['bookingMinutes'] != null),
        );
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (brand['coverId'] != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: AspectRatio(
                      aspectRatio: 2.4,
                      child: Image.network(
                        widget.api.brandMedia(brand['coverId']).toString(),
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundImage: brand['avatarId'] == null
                        ? null
                        : NetworkImage(
                            widget.api.brandMedia(brand['avatarId']).toString(),
                          ),
                    child: brand['avatarId'] == null
                        ? const Icon(Icons.storefront_outlined)
                        : null,
                  ),
                  title: Text(
                    brand['name'] as String,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  subtitle: Text('${brand['followers']} подписчиков'),
                ),
                if ((brand['description'] as String).isNotEmpty)
                  Text(brand['description'] as String),
                if (chosen != null) ...[
                  Text('${chosen['address']} · ${chosen['hours']}'),
                  Text(
                    'Без подписки −${chosen['basePercent']}%${chosen['clubPercent'] == null ? '' : ' · VIP с подпиской до ${chosen['clubPercent']}%'}',
                  ),
                  if (widget.api.signedIn)
                    PartnerLoyaltyRate(
                      api: widget.api,
                      branch: chosen['id'] as String,
                    ),
                ],
                if ((brand['clubTerms'] as String).isNotEmpty)
                  Text(brand['clubTerms'] as String),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 3,
                  children: [
                    FilledButton(
                      onPressed: _busy ? null : _follow,
                      child: Text(_following ? 'Вы подписаны' : 'Подписаться'),
                    ),
                    if (booking)
                      OutlinedButton(
                        onPressed: () => setState(() => _tab = 2),
                        child: const Text('Забронировать'),
                      ),
                    OutlinedButton(
                      onPressed: () =>
                          gatherCompany(context, widget.api, brand: widget.id),
                      child: const Text('Собрать компанию'),
                    ),
                    if (_favorite != null && widget.onFavorite != null)
                      IconButton(
                        tooltip: _favorite!
                            ? 'Убрать из избранного'
                            : 'Сохранить в избранное',
                        icon: Icon(
                          _favorite! ? Icons.bookmark : Icons.bookmark_outline,
                        ),
                        onPressed: () async {
                          final target = !_favorite!;
                          try {
                            await widget.onFavorite!(target);
                            if (mounted) setState(() => _favorite = target);
                          } catch (_) {
                            if (context.mounted) {
                              socialNotice(
                                context,
                                'Не удалось изменить избранное.',
                              );
                            }
                          }
                        },
                      ),
                    OutlinedButton(
                      onPressed: () =>
                          shareToChat(context, widget.api, widget.id),
                      child: const Text('Предложить друзьям'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<int>(
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      textStyle: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    segments: const [
                      ButtonSegment(
                        value: 0,
                        label: Text('Публикации', textAlign: TextAlign.center),
                      ),
                      ButtonSegment(
                        value: 1,
                        label: Text(
                          'Подтверждённые отзывы',
                          textAlign: TextAlign.center,
                        ),
                      ),
                      ButtonSegment(
                        value: 2,
                        label: Text('Филиалы', textAlign: TextAlign.center),
                      ),
                    ],
                    selected: {_tab},
                    onSelectionChanged: (chosen) => setState(() {
                      _tab = chosen.single;
                      if (_tab != 2) _section = _loadSection();
                    }),
                  ),
                ),
                const SizedBox(height: 12),
                if (_tab == 2)
                  for (final branch in branches)
                    _BranchBlock(
                      key: ValueKey(branch['id']),
                      api: widget.api,
                      branch: branch,
                      expanded:
                          branch['id'] == widget.initialBranch ||
                          branches.length == 1,
                      initialBookingItem: widget.initialBookingItem,
                      adView: widget.adView,
                      onSessionChanged: widget.onSessionChanged,
                    )
                else ...[
                  if (_tab == 1)
                    OutlinedButton(
                      onPressed: _review,
                      child: const Text('Оставить или изменить отзыв'),
                    ),
                  SocialLoad(
                    future: _section,
                    reload: () => setState(() => _section = _loadSection()),
                    builder: (context, values) {
                      final rows = socialRows(values);
                      if (rows.isEmpty) {
                        return Text(
                          _tab == 0
                              ? 'Публикаций пока нет.'
                              : 'Подтверждённых отзывов пока нет.',
                        );
                      }
                      return Column(
                        children: [
                          for (final row in rows)
                            if (_tab == 0)
                              SocialPostCard(api: widget.api, post: row)
                            else
                              ListTile(
                                title: Text(
                                  '★ ${row['rating']} · ${row['branch']}',
                                ),
                                subtitle: Text(
                                  '${row['body']}${row['reply'] == null ? '' : '\nОтвет партнёра: ${row['reply']}'}',
                                ),
                                trailing: IconButton(
                                  tooltip: 'Пожаловаться',
                                  icon: const Icon(Icons.flag_outlined),
                                  onPressed: () async {
                                    if (!await socialSignIn(
                                          context,
                                          widget.api,
                                        ) ||
                                        !context.mounted) {
                                      return;
                                    }
                                    final reason = await socialPrompt(
                                      context,
                                      'Причина жалобы',
                                    );
                                    if (reason == null ||
                                        reason.isEmpty ||
                                        !context.mounted) {
                                      return;
                                    }
                                    try {
                                      await widget.api.social(
                                        '/reviews/${row['id']}/report',
                                        method: 'PUT',
                                        body: {'reason': reason},
                                      );
                                      if (context.mounted) {
                                        socialNotice(
                                          context,
                                          'Жалоба направлена модератору.',
                                        );
                                      }
                                    } catch (_) {
                                      if (context.mounted) {
                                        socialNotice(
                                          context,
                                          'Не удалось отправить жалобу.',
                                        );
                                      }
                                    }
                                  },
                                ),
                              ),
                        ],
                      );
                    },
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

class _BranchBlock extends StatelessWidget {
  const _BranchBlock({
    super.key,
    required this.api,
    required this.branch,
    required this.expanded,
    this.initialBookingItem,
    this.adView,
    this.onSessionChanged,
  });
  final ApiCatalog api;
  final Json branch;
  final bool expanded;
  final String? initialBookingItem, adView;
  final VoidCallback? onSessionChanged;

  Future<void> _buy(BuildContext context, Json item) async {
    if (!await socialSignIn(context, api) || !context.mounted) return;
    onSessionChanged?.call();
    if (adView case final String id) {
      try {
        await api.claimGuestAd(id);
      } catch (_) {
        /* Checkout remains available if attribution fails. */
      }
    }
    if (!context.mounted) return;
    final order = await showDialog<Json>(
      context: context,
      builder: (_) => InvoiceRequest(api: api, item: item),
    );
    if (order != null && context.mounted) {
      await openShopChat(context, api, order);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = socialRows(branch['items']);
    final ordered = [...items]
      ..sort(
        (a, b) => (a['id'] == initialBookingItem ? 0 : 1).compareTo(
          b['id'] == initialBookingItem ? 0 : 1,
        ),
      );
    return Card(
      child: ExpansionTile(
        initiallyExpanded: expanded,
        title: Text(branch['name'] as String),
        subtitle: Text(branch['address'] as String),
        children: [
          ListTile(
            title: Text(branch['hours'] as String),
            subtitle: Text(branch['phone'] as String),
          ),
          if (branch['basePercent'] != null)
            ListTile(
              title: Text('Без подписки −${branch['basePercent']}%'),
              subtitle: branch['clubPercent'] == null
                  ? null
                  : Text(
                      'Максимум с подпиской на VIP −${branch['clubPercent']}%',
                    ),
            ),
          for (final item in ordered)
            ListTile(
              title: Text(item['title'] as String),
              subtitle: Text(
                '${item['description']}\n${item['price'] == 0 ? 'Без предоплаты' : '${item['price']} ₸'}',
              ),
              trailing: IconButton.filledTonal(
                onPressed: () => _buy(context, item),
                tooltip: item['bookingMinutes'] == null
                    ? 'Заказать'
                    : 'Забронировать',
                icon: Icon(
                  item['bookingMinutes'] == null
                      ? Icons.shopping_bag_outlined
                      : Icons.event_available,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class BrandSearch extends SearchDelegate<void> {
  BrandSearch(this.api, this.city) : super(searchFieldLabel: 'Поиск заведений');
  final ApiCatalog api;
  final String city;
  @override
  List<Widget> buildActions(BuildContext context) => [
    IconButton(onPressed: () => query = '', icon: const Icon(Icons.clear)),
  ];
  @override
  Widget buildLeading(BuildContext context) =>
      BackButton(onPressed: () => close(context, null));
  @override
  Widget buildResults(BuildContext context) => _results(context);
  @override
  Widget buildSuggestions(BuildContext context) => _results(context);
  Widget _results(BuildContext context) => _BrandSearchResults(
    key: ValueKey(query),
    api: api,
    city: city,
    query: query,
    onOpen: (brand) {
      final nav = Navigator.of(context);
      close(context, null);
      nav.push<void>(
        MaterialPageRoute(
          builder: (_) => BrandPage(api: api, id: brand),
        ),
      );
    },
  );
}

class _BrandSearchResults extends StatefulWidget {
  const _BrandSearchResults({
    super.key,
    required this.api,
    required this.city,
    required this.query,
    required this.onOpen,
  });
  final ApiCatalog api;
  final String city, query;
  final ValueChanged<String> onOpen;
  @override
  State<_BrandSearchResults> createState() => _BrandSearchResultsState();
}

class _BrandSearchResultsState extends State<_BrandSearchResults> {
  late Future<dynamic> _future = _load();
  Future<dynamic> _load() => widget.api.social(
    '/brands?${Uri(queryParameters: {'city': widget.city, 'q': widget.query}).query}',
    authenticated: false,
  );
  @override
  Widget build(BuildContext context) => SocialLoad(
    future: _future,
    reload: () => setState(() => _future = _load()),
    builder: (context, data) => ListView(
      children: [
        for (final row in socialRows(data))
          ListTile(
            title: Text(row['name'] as String),
            subtitle: Text(row['description'] as String),
            onTap: () => widget.onOpen(row['id'] as String),
          ),
      ],
    ),
  );
}

class CommentsPage extends StatefulWidget {
  const CommentsPage({super.key, required this.api, required this.id});
  final ApiCatalog api;
  final String id;
  @override
  State<CommentsPage> createState() => _CommentsPageState();
}

class _CommentsPageState extends State<CommentsPage> {
  late Future<dynamic> _future = _load();
  String get path => '/posts/${widget.id}/comments';
  Future<dynamic> _load() => widget.api.social(path, authenticated: false);
  void _reload() => setState(() => _future = _load());
  Future<void> _add() async {
    if (!await socialSignIn(context, widget.api) || !mounted) return;
    final message = await socialPrompt(context, 'Комментарий');
    if (message == null || message.isEmpty || !mounted) return;
    try {
      await widget.api.social(path, method: 'POST', body: {'body': message});
      if (mounted) _reload();
    } catch (_) {
      if (mounted) socialNotice(context, 'Комментарий не отправлен.');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Комментарии')),
    floatingActionButton: FloatingActionButton(
      onPressed: _add,
      tooltip: 'Добавить комментарий',
      child: const Icon(Icons.add_comment_outlined),
    ),
    body: SocialLoad(
      future: _future,
      reload: _reload,
      builder: (context, data) {
        final rows = socialRows(data);
        return rows.isEmpty
            ? const Center(child: Text('Комментариев пока нет.'))
            : ListView(
                children: [
                  for (final row in rows)
                    ListTile(title: Text(row['body'] as String)),
                ],
              );
      },
    ),
  );
}

class VerifiedReviewEditor extends StatefulWidget {
  const VerifiedReviewEditor({
    super.key,
    required this.api,
    required this.path,
    required this.visits,
  });
  final ApiCatalog api;
  final String path;
  final List<Json> visits;
  @override
  State<VerifiedReviewEditor> createState() => _VerifiedReviewEditorState();
}

class _VerifiedReviewEditorState extends State<VerifiedReviewEditor> {
  late Json _visit = widget.visits.first;
  late int _rating = _visit['rating'] as int? ?? 5;
  late final _body = TextEditingController(text: _visit['body'] as String?);
  bool _saving = false;
  String? _error;
  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await widget.api.social(
        widget.path,
        method: 'PUT',
        body: {
          'visitId': _visit['id'],
          'kind': _visit['kind'],
          'rating': _rating,
          'body': _body.text.trim(),
        },
      );
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Проверьте текст и подтверждение визита.');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _body.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Подтверждённый отзыв'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<Json>(
            initialValue: _visit,
            isExpanded: true,
            items: [
              for (final visit in widget.visits)
                DropdownMenuItem(
                  value: visit,
                  child: Text(
                    '${visit['branch']} · ${bookingLabel(DateTime.parse(visit['at'] as String))}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: _saving
                ? null
                : (value) => setState(() {
                    _visit = value!;
                    _rating = _visit['rating'] as int? ?? 5;
                    _body.text = _visit['body'] as String? ?? '';
                  }),
          ),
          DropdownButtonFormField<int>(
            key: ValueKey(_visit['id']),
            initialValue: _rating,
            items: [
              for (var rating = 5; rating >= 1; rating--)
                DropdownMenuItem(value: rating, child: Text('★ $rating')),
            ],
            onChanged: _saving
                ? null
                : (value) => setState(() => _rating = value!),
          ),
          TextField(
            controller: _body,
            maxLines: 3,
            maxLength: 1000,
            decoration: InputDecoration(labelText: 'Отзыв', errorText: _error),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _saving ? null : _save,
        child: const Text('Опубликовать'),
      ),
    ],
  );
}

class InterestPage extends StatefulWidget {
  const InterestPage({super.key, required this.api, required this.city});
  final ApiCatalog api;
  final String city;
  @override
  State<InterestPage> createState() => _InterestPageState();
}

class _InterestPageState extends State<InterestPage> {
  late Future<dynamic> _future = _load();
  bool _personal = true, _saving = false;
  String? _district;
  Set<String> _interests = {};
  Future<List<dynamic>> _load() async {
    final data = await Future.wait([
      widget.api.social('/me/feed/preferences'),
      widget.api.social(
        '/feed/districts?city=${Uri.encodeQueryComponent(widget.city)}',
        authenticated: false,
      ),
    ]);
    final pref = data[0] as Json;
    final districts = (data[1] as List).cast<String>();
    _personal = pref['personalization'] == true;
    _interests = (pref['interests'] as List).cast<String>().toSet();
    _district = districts.contains(pref['district'])
        ? pref['district'] as String
        : null;
    return districts;
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await widget.api.social(
        '/me/feed/preferences',
        method: 'PUT',
        body: {
          'city': widget.city,
          'personalization': _personal,
          'interests': _interests.toList(),
          'district': _district,
        },
      );
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) socialNotice(context, 'Настройки не сохранены.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Интересы')),
    body: SocialLoad(
      future: _future,
      reload: () => setState(() => _future = _load()),
      builder: (context, data) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SwitchListTile(
            value: _personal,
            title: const Text('Персонализировать рекламу'),
            onChanged: _saving
                ? null
                : (value) => setState(() => _personal = value),
          ),
          Wrap(
            spacing: 6,
            children: [
              for (final choice in socialInterestNames.entries)
                FilterChip(
                  label: Text(choice.value),
                  selected: _interests.contains(choice.key),
                  onSelected: _saving
                      ? null
                      : (selected) => setState(() {
                          if (selected) {
                            _interests.add(choice.key);
                          } else {
                            _interests.remove(choice.key);
                          }
                        }),
                ),
            ],
          ),
          DropdownButtonFormField<String>(
            initialValue: _district ?? '',
            decoration: const InputDecoration(labelText: 'Выбранный район'),
            items: [
              const DropdownMenuItem(value: '', child: Text('Весь город')),
              for (final district in data as List<String>)
                DropdownMenuItem(value: district, child: Text(district)),
            ],
            onChanged: _saving
                ? null
                : (value) =>
                      setState(() => _district = value == '' ? null : value),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: const Text('Сохранить'),
          ),
        ],
      ),
    ),
  );
}
