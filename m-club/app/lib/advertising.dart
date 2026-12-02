import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart' as ads;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yandex_mobileads/mobile_ads.dart' as yandex;

import 'catalog.dart';
import 'account_widgets.dart' show SupportDialog;
import 'shop_widgets.dart' show newShopOrderId;
import 'social_widgets.dart'
    show openBrand, socialRows, SocialLoad, SocialPostCard;

String get advertisingPlatform => kIsWeb
    ? 'web'
    : switch (defaultTargetPlatform) {
        TargetPlatform.android => 'android',
        TargetPlatform.iOS => 'ios',
        _ => 'web',
      };

Future<bool>? _consent;

Future<bool> get _safeConsent => _consent ??= _requestConsent();

Future<bool> _requestConsent() async {
  if (advertisingPlatform == 'web') return false;
  final ready = Completer<bool>();
  final manager = ads.ConsentInformation.instance;
  Future<void> finish() async {
    try {
      final allowed = await manager.canRequestAds();

      if (!ready.isCompleted) ready.complete(allowed);
    } catch (_) {
      if (!ready.isCompleted) ready.complete(false);
    }
  }

  try {
    manager.requestConsentInfoUpdate(
      ads.ConsentRequestParameters(),
      () => ads.ConsentForm.loadAndShowConsentFormIfRequired(
        (_) => unawaited(finish()),
      ),
      (_) => unawaited(finish()),
    );
    return await ready.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () => false,
    );
  } catch (_) {
    return false;
  }
}

Future<void>? _googleInitialized;
Future<void> _initializeGoogle() async {
  await (_googleInitialized ??= ads.MobileAds.instance.initialize().then<void>(
    (_) {},
  ));
}

Future<Json> adDelivery(ApiCatalog api) async =>
    await api.social('/me/ad-delivery?platform=$advertisingPlatform') as Json;

Future<List<Json>> ownPlacement(
  ApiCatalog api,
  String city,
  String surface,
) async => socialRows(
  await api.social(
    '/ad-slots?surface=$surface&city=${Uri.encodeQueryComponent(city)}',
    authenticated: false,
  ),
);

class MobileAdSlot extends StatefulWidget {
  const MobileAdSlot({super.key, required this.unit, required this.surface});
  final String unit, surface;
  @override
  State<MobileAdSlot> createState() => _MobileAdSlotState();
}

class _MobileAdSlotState extends State<MobileAdSlot> {
  ads.AdWithView? _ad;
  bool _loaded = false;
  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!await _safeConsent || !mounted) return;
    try {
      await _initializeGoogle();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    const request = ads.AdRequest(nonPersonalizedAds: true);
    void loaded(ads.Ad _) {
      if (mounted) setState(() => _loaded = true);
    }

    void failed(ads.Ad ad, ads.LoadAdError _) {
      ad.dispose();
      if (identical(_ad, ad)) _ad = null;
    }

    final ad = widget.surface == 'feed'
        ? ads.NativeAd(
            adUnitId: widget.unit,
            request: request,
            listener: ads.NativeAdListener(
              onAdLoaded: loaded,
              onAdFailedToLoad: failed,
            ),
            nativeTemplateStyle: ads.NativeTemplateStyle(
              templateType: ads.TemplateType.medium,
            ),
            nativeAdOptions: ads.NativeAdOptions(
              videoOptions: ads.VideoOptions(startMuted: true),
            ),
          )
        : ads.BannerAd(
            adUnitId: widget.unit,
            request: request,
            size: widget.surface == 'hero'
                ? ads.AdSize.mediumRectangle
                : ads.AdSize.banner,
            listener: ads.BannerAdListener(
              onAdLoaded: loaded,
              onAdFailedToLoad: failed,
            ),
          );
    _ad = ad;
    try {
      await ad.load();
    } catch (_) {
      if (identical(_ad, ad)) _ad = null;
      await ad.dispose();
    }
  }

  @override
  void dispose() {
    _ad?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded || _ad == null) return const SizedBox.shrink();
    final ad = _ad!;
    final height = ad is ads.BannerAd ? ad.size.height.toDouble() : 330.0;
    if (ad is ads.BannerAd &&
        MediaQuery.sizeOf(context).width < ad.size.width) {
      return const SizedBox.shrink();
    }
    return Center(
      child: SizedBox(
        width: ad is ads.BannerAd ? ad.size.width.toDouble() : 360,
        height: height,
        child: ads.AdWidget(ad: ad),
      ),
    );
  }
}

class YandexAdSlot extends StatefulWidget {
  const YandexAdSlot({super.key, required this.unit, required this.surface});
  final String unit, surface;
  @override
  State<YandexAdSlot> createState() => _YandexAdSlotState();
}

class _YandexAdSlotState extends State<YandexAdSlot> {
  yandex.BannerAd? _banner;
  StreamSubscription<yandex.BannerAdLoadState>? _listener;
  bool _loading = false, _loaded = false;
  static Future<void>? _initialization;
  Future<void> _load(int width) async {
    if (_loading) return;
    _loading = true;
    if (!await _safeConsent || !mounted) return;
    try {
      await (_initialization ??= () async {
        await yandex.YandexAds.setLocationTracking(false);
        await yandex.YandexAds.setUserConsent(false);
        await yandex.YandexAds.initialize();
      }());
      if (!mounted) return;
      final banner = yandex.BannerAd(
        adSize: widget.surface == 'hero'
            ? yandex.BannerAdSize.inline(width: width, maxHeight: 240)
            : yandex.BannerAdSize.sticky(width: width),
      );
      _banner = banner;
      _listener = banner.loadStateStream.listen((state) {
        if (!mounted) return;
        if (state is yandex.BannerAdLoadStateLoaded) {
          setState(() => _loaded = true);
        }
        if (state is yandex.BannerAdLoadStateError) {
          setState(() => _loaded = false);
        }
      });
      await banner.load(yandex.AdRequest(adUnitId: widget.unit));
    } catch (_) {
      if (mounted) setState(() => _loaded = false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final width = (MediaQuery.sizeOf(context).width - 28).floor().clamp(
      250,
      490,
    );
    unawaited(_load(width));
  }

  @override
  void dispose() {
    _listener?.cancel();
    _banner?.destroy();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => !_loaded || _banner == null
      ? const SizedBox.shrink()
      : Center(child: yandex.AdWidget(bannerAd: _banner!));
}

class AdPanel extends StatefulWidget {
  const AdPanel({
    super.key,
    required this.api,
    required this.city,
    required this.surface,
    this.onSubscribe,
  });
  final ApiCatalog api;
  final String city, surface;
  final VoidCallback? onSubscribe;
  @override
  State<AdPanel> createState() => _AdPanelState();
}

class _AdPanelState extends State<AdPanel> {
  Timer? _timer;
  Json? _delivery;
  List<Json> _own = [];
  bool _dismissed = false, _loading = false;
  int? _price;
  final _storage = SharedPreferencesAsync();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _timer = Timer.periodic(const Duration(seconds: 45), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final cfg = await adDelivery(widget.api);
      final items = cfg['own'] == true && widget.surface != 'offer'
          ? await ownPlacement(widget.api, widget.city, widget.surface)
          : <Json>[];
      int? price;
      final dismissUntil =
          await _storage.getInt('privora.upsell.dismissedUntil') ?? 0;
      if (widget.onSubscribe != null &&
          cfg['upsell'] == true &&
          dismissUntil < DateTime.now().millisecondsSinceEpoch &&
          items.isEmpty) {
        final plans = await widget.api.subscriptionPlans();
        final monthly = socialRows(
          plans['plans'] ?? [],
        ).where((row) => row['months'] == 1).firstOrNull;
        if (plans['available'] == true) price = monthly?['amount'] as int?;
      }
      if (mounted) {
        setState(() {
          _delivery = cfg;
          _own = items;
          _price = price;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _delivery = null;
          _own = [];
          _price = null;
        });
      }
    } finally {
      _loading = false;
    }
  }

  Future<void> _dismiss() async {
    final hours = _delivery?['upsellCooldownHours'] as int? ?? 24;
    setState(() => _dismissed = true);
    await _storage.setInt(
      'privora.upsell.dismissedUntil',
      DateTime.now().add(Duration(hours: hours)).millisecondsSinceEpoch,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_own.isNotEmpty) {
      final row = _own.first;
      final media = socialRows(row['media'] ?? []);
      final image = media
          .where((item) => item['type'].toString().startsWith('image/'))
          .firstOrNull;
      if (widget.surface == 'hero') {
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: SocialPostCard(
            api: widget.api,
            post: {
              ...row,
              'objective': row['bookingItemId'] == null ? 'profile' : 'booking',
            },
          ),
        );
      }
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Material(
            color: Theme.of(context).colorScheme.surfaceContainer,
            child: InkWell(
              onTap: () => openBrand(
                context,
                widget.api,
                row['brandId'] as String,
                branch: row['branchId'] as String,
                bookingItem: row['bookingItemId'] as String?,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
                child: Row(
                  children: [
                    if (image != null) ...[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.network(
                          widget.api.brandMedia(image['id']!).toString(),
                          width: 34,
                          height: 34,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Реклама',
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                          Text(
                            row['body'] as String,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right, size: 18),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    final placement = (_delivery?['slots'] as Json?)?[widget.surface] as Json?;
    if (placement != null) {
      final unit = placement['unit'] as String;
      return placement['network'] == 'yandex'
          ? YandexAdSlot(
              key: ValueKey(unit),
              unit: unit,
              surface: widget.surface,
            )
          : MobileAdSlot(
              key: ValueKey(unit),
              unit: unit,
              surface: widget.surface,
            );
    }
    final price = _price;
    if (price == null || _dismissed) return const SizedBox.shrink();
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'M Club · ${tenge(price)} в месяц',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const Text(
                    'Больше скидка на каждом статусе, без сетевой рекламы.',
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: widget.onSubscribe,
              child: const Text('Подключить'),
            ),
            IconButton(
              tooltip: 'Скрыть предложение',
              onPressed: _dismiss,
              icon: const Icon(Icons.close, size: 19),
            ),
          ],
        ),
      ),
    );
  }
}

class RewardLink extends StatefulWidget {
  const RewardLink({super.key, required this.api, required this.onReturn});
  final ApiCatalog api;
  final Future<void> Function() onReturn;
  @override
  State<RewardLink> createState() => _RewardLinkState();
}

class _RewardLinkState extends State<RewardLink> {
  late Future<dynamic> _status = _load();
  Future<dynamic> _load() =>
      widget.api.social('/me/reward?platform=$advertisingPlatform');
  @override
  Widget build(BuildContext context) => FutureBuilder<dynamic>(
    future: _status,
    builder: (context, snapshot) {
      final value = snapshot.data;
      if (value is! Json) return const SizedBox.shrink();
      final active = value['trialUntil'] != null;
      final eligible =
          value['available'] == true &&
          (value['remaining'] as int) > 0 &&
          value['member'] != true;
      if (!active && !eligible) return const SizedBox.shrink();
      return OutlinedButton.icon(
        onPressed: () async {
          await Navigator.push<void>(
            context,
            MaterialPageRoute(builder: (_) => RewardTrialPage(api: widget.api)),
          );
          if (!mounted) return;
          setState(() => _status = _load());
          await widget.onReturn();
        },
        icon: const Icon(Icons.play_circle_outline),
        label: Text(active ? 'Мой пробный доступ' : 'Получить 24 часа'),
      );
    },
  );
}

class RewardTrialPage extends StatefulWidget {
  const RewardTrialPage({super.key, required this.api});
  final ApiCatalog api;
  @override
  State<RewardTrialPage> createState() => _RewardTrialPageState();
}

class _RewardTrialPageState extends State<RewardTrialPage> {
  late Future<dynamic> _status = _load();
  bool _busy = false, _checking = false;
  String? _message;
  Timer? _timer;
  int _polls = 0;
  final _storage = SharedPreferencesAsync();
  static const _channel = MethodChannel('kz.privora/reward_device');
  Future<dynamic> _load() =>
      widget.api.social('/me/reward?platform=$advertisingPlatform');
  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _refresh() => setState(() => _status = _load());

  Future<String> _device() async {
    const key = 'privora.reward.installation';
    final installation = await _storage.getString(key) ?? newShopOrderId();
    await _storage.setString(key, installation);
    final nonce =
        await widget.api.social(
              '/me/reward/nonce',
              method: 'POST',
              body: {
                'platform': advertisingPlatform,
                'installation': installation,
              },
            )
            as Json;
    final proof = await _channel.invokeMapMethod<String, dynamic>('prove', {
      'nonce': nonce['nonce'],
      'installation': installation,
      'projectNumber':
          nonce['projectNumber'] ??
          const String.fromEnvironment('MCLUB_PLAY_PROJECT_NUMBER'),
      'enroll': true,
    });
    if (proof == null) throw StateError('device');
    final result =
        await widget.api.social(
              '/me/reward/attest',
              method: 'POST',
              body: {'nonce': nonce['nonce'], 'proof': proof},
            )
            as Json;
    return result['device'] as String;
  }

  void _check(int views) {
    _timer?.cancel();
    setState(() {
      _checking = true;
      _message = 'Проверяем просмотр…';
    });
    _polls = 0;
    _timer = Timer.periodic(const Duration(seconds: 3), (_) async {
      try {
        final status = await _load() as Json;
        if (!mounted) return;
        final count = (status['attempt'] as Json?)?['views'] as int? ?? 0;
        if (count > views ||
            status['trialUntil'] != null ||
            (status['attempt'] as Json?)?['state'] == 'ready') {
          _timer?.cancel();
          setState(() {
            _checking = false;
            _message = null;
            _status = Future.value(status);
          });
        } else if (++_polls >= 20) {
          _timer?.cancel();
          setState(() {
            _checking = false;
            _message =
                'Подтверждение ещё не получено. Проверьте прогресс позже.';
          });
        }
      } catch (_) {
        if (mounted && ++_polls >= 20) {
          _timer?.cancel();
          setState(() => _checking = false);
        }
      }
    });
  }

  Future<void> _start(Json status) async {
    if (_busy || _checking) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final isPending = (status['attempt'] as Json?)?['state'] == 'ready';
      if (!isPending && !await _safeConsent) throw StateError('consent');
      final device = await _device();
      final attempt =
          await widget.api.social(
                '/me/reward/attempt',
                method: 'POST',
                body: {'device': device},
              )
              as Json;
      if (!mounted) return;
      if (attempt['ready'] == true) {
        _refresh();
        return;
      }
      await _initializeGoogle();
      final id = attempt['id'];
      final view =
          await widget.api.social('/me/reward/attempt/$id/view', method: 'POST')
              as Json;
      final custom = view['customData'] as String;
      final requested = Completer<ads.RewardedAd?>();
      await ads.RewardedAd.load(
        adUnitId: view['adUnit'] as String,
        request: const ads.AdRequest(nonPersonalizedAds: true),
        rewardedAdLoadCallback: ads.RewardedAdLoadCallback(
          onAdLoaded: (ad) {
            if (requested.isCompleted) {
              ad.dispose();
            } else {
              requested.complete(ad);
            }
          },
          onAdFailedToLoad: (_) {
            if (!requested.isCompleted) requested.complete(null);
          },
        ),
      );
      final ad = await requested.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () {
          if (!requested.isCompleted) requested.complete(null);
          return null;
        },
      );
      Future<void> abandon() async {
        try {
          await widget.api.social(
            '/me/reward/attempt/$id/abandon-view',
            method: 'POST',
            body: {'viewId': custom.split(':').last},
          );
        } catch (_) {}
      }

      if (ad == null || !mounted) {
        await ad?.dispose();
        await abandon();
        if (mounted) setState(() => _message = 'Сейчас нет объявлений.');
        return;
      }
      // A platform completion only changes local UI. Credit comes from signed SSV.
      var earned = false;
      final closed = Completer<void>();
      ad.fullScreenContentCallback = ads.FullScreenContentCallback(
        onAdDismissedFullScreenContent: (ad) {
          ad.dispose();
          if (!closed.isCompleted) closed.complete();
        },
        onAdFailedToShowFullScreenContent: (ad, _) {
          ad.dispose();
          if (!closed.isCompleted) closed.complete();
        },
      );
      await ad.setServerSideOptions(
        ads.ServerSideVerificationOptions(
          userId: view['userId'] as String,
          customData: custom,
        ),
      );
      try {
        await ad.show(onUserEarnedReward: (_, _) => earned = true);
        await closed.future.timeout(const Duration(minutes: 3));
      } catch (_) {
        await ad.dispose();
      }
      if (earned && mounted) {
        _check((status['attempt'] as Json?)?['views'] as int? ?? 0);
      } else {
        await abandon();
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _message = switch (error is ApiException ? error.code : null) {
            'device_other_account' || 'device_review_required' =>
              'Это устройство уже участвовало или проверка недоступна. Войдите в прежний аккаунт или напишите в поддержку.',
            'reward_view_pending' =>
              'Предыдущий просмотр ещё проверяется. Обновите прогресс чуть позже.',
            _ =>
              'Не удалось запустить просмотр. Проверьте устройство и доступность акции.',
          },
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Получить 24 часа')),
    body: SocialLoad(
      future: _status,
      reload: _refresh,
      builder: (context, value) {
        final status = value as Json;
        final attempt = status['attempt'] as Json?;
        final remaining = status['remaining'] as int;
        final expiration = DateTime.tryParse(
          status['trialUntil'] as String? ?? '',
        );
        return ListView(
          padding: const EdgeInsets.all(18),
          children: [
            const Text(
              '24 часа без внешних объявлений',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
            ),
            const Text(
              'Скидки по QR остаются на вашем тарифе. Карта и автопродление не нужны.',
            ),
            const SizedBox(height: 12),
            Text('Доступно $remaining из ${status['max']} активаций'),
            if (expiration != null)
              Text(
                'Активно до ${MaterialLocalizations.of(context).formatMediumDate(expiration.toLocal())} · ${TimeOfDay.fromDateTime(expiration.toLocal()).format(context)}',
              ),
            if (remaining > 0 && expiration == null) ...[
              Text(
                'Нужно ${status['threshold']} просмотров · подтверждено ${attempt?['views'] ?? 0}',
              ),
              if (attempt?['state'] == 'ready' && status['member'] == true)
                const Text(
                  'Награда сохранена. Активируйте её после окончания текущего доступа.',
                ),
              if (status['available'] != true)
                const Text('Акция пока недоступна.'),
              if (status['available'] == true && status['member'] != true)
                FilledButton(
                  onPressed: _busy || _checking ? null : () => _start(status),
                  child: Text(
                    attempt?['state'] == 'ready'
                        ? 'Активировать 24 часа'
                        : 'Смотреть объявление',
                  ),
                ),
            ],
            if (_message != null) Text(_message!),
            OutlinedButton(
              onPressed: _busy ? null : _refresh,
              child: const Text('Обновить прогресс'),
            ),
            TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => SupportDialog(api: widget.api),
              ),
              child: const Text('Поддержка акции'),
            ),
          ],
        );
      },
    ),
  );
}
