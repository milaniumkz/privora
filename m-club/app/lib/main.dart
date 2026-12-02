import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'account_widgets.dart';
import 'club_dock.dart';
import 'catalog.dart';
import 'partner_map.dart';
import 'street_map.dart';
import 'shop_widgets.dart';
import 'social_widgets.dart';
import 'social_chats.dart';
import 'loyalty.dart';
import 'advertising.dart';

const jade = Color(0xff183e32);
const pearl = Color(0xfff3f6f2);
const ink = Color(0xff142b24);
const leaf = Color(0xff23775f);
const muted = Color(0xff516760);
const outline = Color(0xffdce7de);
const champagne = Color(0xffecd6a4);

void main() {
  const configured = String.fromEnvironment('MCLUB_API_URL');
  const sameOrigin = bool.fromEnvironment('MCLUB_SAME_ORIGIN');
  final local = kIsWeb && sameOrigin
      ? Uri.base.origin
      : !kIsWeb && defaultTargetPlatform == TargetPlatform.android
      ? 'http://10.0.2.2:8080'
      : 'http://127.0.0.1:8080';
  runApp(
    MClubApp(catalog: ApiCatalog(configured.isEmpty ? local : configured)),
  );
}

class MClubApp extends StatelessWidget {
  const MClubApp({super.key, required this.catalog});
  final Catalog catalog;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'M Club',
    debugShowCheckedModeBanner: false,
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: const [Locale('ru'), Locale('kk')],
    theme: ThemeData(
      fontFamily: 'Noto Sans',
      colorScheme: ColorScheme.fromSeed(seedColor: leaf, surface: pearl),
      scaffoldBackgroundColor: pearl,
      appBarTheme: const AppBarTheme(backgroundColor: pearl),
      cardTheme: const CardThemeData(
        color: Colors.white,
        margin: EdgeInsets.zero,
      ),
      chipTheme: const ChipThemeData(backgroundColor: Colors.white),
    ),
    home: switch ((catalog, Uri.base.queryParameters['meeting'])) {
      (final ApiCatalog api, final String code) => MeetingInvite(
        api: api,
        code: code,
      ),
      _ => ClubShell(catalog: catalog),
    },
  );
}

class ClubShell extends StatefulWidget {
  const ClubShell({super.key, required this.catalog});
  final Catalog catalog;

  @override
  State<ClubShell> createState() => _ClubShellState();
}

class _ClubShellState extends State<ClubShell> {
  final _camera = TransformationController();
  final _streetViewports = <String, StreetViewport>{};
  bool _allowAutomaticLocation = true;
  late Future<CatalogData> _load;
  String? _chosenCity;
  Future<Json>? _cashierCapabilities;
  Future<MembershipSummary?>? _membership;

  void _loadMembership() {
    if (widget.catalog case final ApiCatalog api when api.signedIn) {
      _membership = api.membershipSummary().then<MembershipSummary?>(
        (summary) => summary,
        onError: (Object _) => null,
      );
    } else {
      _membership = null;
    }
  }

  String _cityId(CatalogData data) {
    final preferred = _chosenCity ?? data.config['defaultCityId'] ?? 'almaty';
    return data.cities.where((city) => city.id == preferred).firstOrNull?.id ??
        data.cities.firstOrNull?.id ??
        'almaty';
  }

  PartnerCategory _category = PartnerCategory.all;
  ClubTab _tab = ClubTab.home;
  bool _showList = false;

  @override
  void initState() {
    super.initState();
    _load = widget.catalog.load();
    _loadMembership();
    if (widget.catalog case final ApiCatalog api) {
      api.sessionChanges.addListener(_onSessionChanged);
    }
  }

  void _onSessionChanged() => unawaited(_refresh());

  @override
  void dispose() {
    if (widget.catalog case final ApiCatalog api) {
      api.sessionChanges.removeListener(_onSessionChanged);
    }
    _camera.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final next = widget.catalog.load();
    setState(() {
      _load = next;
      _loadMembership();
    });
    await next.then<void>((_) {}, onError: (Object _) {});
  }

  void _selectTab(ClubTab tab) => setState(() {
    _tab = tab;
    if (widget.catalog case final ApiCatalog api when tab == ClubTab.qr) {
      _cashierCapabilities = api.capabilities();
    }
  });

  void _openCatalog({PartnerCategory? category, bool list = false}) =>
      setState(() {
        _tab = ClubTab.map;
        _showList = list;
        if (category != null) _category = category;
      });

  Future<void> _chooseCity(List<City> cities, String current) async {
    final cityId = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Выберите город')),
            for (final city in cities)
              ListTile(
                title: Text(city.name),
                trailing: city.id == current ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(context, city.id),
              ),
          ],
        ),
      ),
    );
    if (!mounted || cityId == null || cityId == current) return;
    setState(() {
      _chosenCity = cityId;
      _allowAutomaticLocation = false;
      _showList = false;
      _category = PartnerCategory.all;
      _camera.value = Matrix4.identity();
      _tab = ClubTab.map;
    });
  }

  Future<void> _toggleFavorite(Partner partner, CatalogData data) async {
    final save = !data.favorites.contains(partner.id);
    try {
      await widget.catalog.setFavorite(partner.id, save);
      if (!mounted) return;
      setState(() {
        if (save) {
          data.favorites.add(partner.id);
        } else {
          data.favorites.remove(partner.id);
        }
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не удалось обновить избранное.')),
      );
    }
  }

  void _openPartner(Partner partner, CatalogData data) {
    if ((widget.catalog, partner.brandId) case (
      final ApiCatalog api,
      final String brand,
    )) {
      openBrand(
        context,
        api,
        brand,
        branch: partner.branchId,
        onSessionChanged: _refresh,
        favorite: data.favorites.contains(partner.id),
        onFavorite: (value) async {
          await widget.catalog.setFavorite(partner.id, value);
          if (!mounted) return;
          setState(() {
            if (value) {
              data.favorites.add(partner.id);
            } else {
              data.favorites.remove(partner.id);
            }
          });
        },
      );
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => PartnerPage(
          partner: partner,
          api: widget.catalog is ApiCatalog
              ? widget.catalog as ApiCatalog
              : null,
          onSessionChanged: _refresh,
          saved: data.favorites.contains(partner.id),
          onSave: (value) async {
            await widget.catalog.setFavorite(partner.id, value);
            if (!mounted) return;
            setState(() {
              if (value) {
                data.favorites.add(partner.id);
              } else {
                data.favorites.remove(partner.id);
              }
            });
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<CatalogData>(
    future: _load,
    builder: (context, snapshot) {
      final data = snapshot.data;
      final city = data?.cities
          .where((city) => city.id == _cityId(data))
          .firstOrNull;
      return Scaffold(
        appBar: AppBar(
          toolbarHeight: 68,
          centerTitle: false,
          titleSpacing: 0,
          title: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 22),
                child: Row(
                  children: [
                    const Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: ClubBrand(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (city != null)
                      Flexible(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                backgroundColor: const Color(0xfff9fcf8),
                                side: const BorderSide(color: outline),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                foregroundColor: ink,
                              ),
                              onPressed: () =>
                                  _chooseCity(data!.cities, _cityId(data)),
                              icon: const Icon(
                                LucideIcons.mapPin,
                                size: 15,
                                color: leaf,
                              ),
                              label: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    city.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const Icon(
                                    Icons.chevron_right,
                                    size: 15,
                                    color: muted,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (widget.catalog case final ApiCatalog api)
                      IconButton(
                        tooltip: 'Чаты',
                        onPressed: () => openSocialChats(context, api),
                        icon: const Icon(
                          LucideIcons.messageCircle,
                          size: 20,
                          color: leaf,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        body: data != null
            ? _content(data)
            : snapshot.hasError
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Не удалось загрузить каталог'),
                    TextButton(
                      onPressed: _refresh,
                      child: const Text('Повторить'),
                    ),
                  ],
                ),
              )
            : const Center(child: CircularProgressIndicator()),
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if ((widget.catalog, data) case (
              final ApiCatalog api,
              final CatalogData catalog,
            ) when _tab != ClubTab.qr)
              AdPanel(
                key: ValueKey((
                  'footer',
                  _cityId(catalog),
                  _tab,
                  api.signedIn,
                  _load,
                )),
                api: api,
                city: _cityId(catalog),
                surface: 'footer',
              ),
            ClubDock(
              selected: _tab,
              onSelect: _selectTab,
              social: widget.catalog is ApiCatalog,
            ),
          ],
        ),
      );
    },
  );

  Widget _content(CatalogData data) {
    final cityId = _cityId(data);
    final cityPartners = data.partners.where((p) => p.cityId == cityId);
    final featured =
        cityPartners
            .where((p) => p.id == data.config['featuredOfferId'])
            .firstOrNull ??
        cityPartners.firstOrNull;
    final filtered = cityPartners
        .where(
          (p) => _category == PartnerCategory.all || p.category == _category,
        )
        .toList();
    final mapControls = <Widget>[
      Align(
        alignment: Alignment.centerLeft,
        child: SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: true, label: Text('Список')),
            ButtonSegment(
              value: false,
              label: Text('Карта'),
              tooltip: 'Показать карту',
            ),
          ],
          selected: {_showList},
          onSelectionChanged: (selected) =>
              setState(() => _showList = selected.single),
        ),
      ),
      CategoryPicker(
        selected: _category,
        onSelect: (category) => setState(() => _category = category),
      ),
    ];
    return switch (_tab) {
      ClubTab.home => PageContent(
        onRefresh: _refresh,
        children: [
          HomeHeading(
            data.config['homeTitle'] as String? ?? 'Твои привилегии',
            data.config['homeSubtitle'] as String? ??
                'Открывай места. Экономь на любимом.',
          ),
          if (data.config['showMembershipCard'] != false)
            FutureBuilder<MembershipSummary?>(
              future: _membership,
              builder: (context, snapshot) => MembershipCard(
                summary: snapshot.data,
                onScan: () => _selectTab(ClubTab.qr),
              ),
            ),
          if (widget.catalog case final ApiCatalog api)
            AdPanel(
              key: ValueKey(('hero', cityId, api.signedIn, _load)),
              api: api,
              city: cityId,
              surface: 'hero',
            ),
          if (widget.catalog case final ApiCatalog api)
            AdPanel(
              key: ValueKey(('offer', cityId, api.signedIn, _load)),
              api: api,
              city: cityId,
              surface: 'offer',
              onSubscribe: () => _selectTab(ClubTab.profile),
            ),
          if (data.config['announcement'] case final String announcement
              when announcement.isNotEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(announcement),
              ),
            ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Рядом с тобой',
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                        color: ink,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        _openCatalog(category: PartnerCategory.all, list: true),
                    child: const Row(
                      children: [
                        Text('Все'),
                        Icon(Icons.chevron_right, size: 16),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              CategoryPicker(
                selected: PartnerCategory.all,
                onSelect: (category) =>
                    _openCatalog(category: category, list: true),
              ),
            ],
          ),
          if (featured != null)
            FeaturedPartner(
              partner: featured,
              city: data.cities
                  .where((city) => city.id == cityId)
                  .firstOrNull
                  ?.name,
              saved: data.favorites.contains(featured.id),
              onSave: () => _toggleFavorite(featured, data),
              onTap: () => _openPartner(featured, data),
            )
          else
            const Text('В этом городе пока нет партнёров.'),
          if (widget.catalog case final ApiCatalog api)
            OutlinedButton.icon(
              onPressed: () => gatherCompany(context, api),
              icon: const Icon(Icons.group_add_outlined),
              label: const Text('Собрать компанию'),
            ),
        ],
      ),
      ClubTab.map =>
        _showList
            ? PageContent(
                key: const PageStorageKey('catalog-scroll'),
                children: [
                  const SectionHeading(
                    'Все места',
                    'Предложения партнёров клуба.',
                  ),
                  ...mapControls,
                  if (filtered.isEmpty)
                    const Text('Здесь пока нет мест по выбранным фильтрам.'),
                  for (final partner in filtered)
                    PartnerTile(
                      partner: partner,
                      onTap: () => _openPartner(partner, data),
                    ),
                ],
              )
            : Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Карта партнёров',
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        color: ink,
                      ),
                    ),
                    ...mapControls,
                    if (filtered.isEmpty)
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Здесь пока нет мест по выбранным фильтрам.',
                            ),
                          ),
                          TextButton(
                            onPressed: () => setState(() => _showList = true),
                            child: const Text('Перейти к списку'),
                          ),
                        ],
                      ),
                    const SizedBox(height: 4),
                    Expanded(
                      child: widget.catalog is ApiCatalog
                          ? StreetMap(
                              key: ValueKey('street-map-$cityId'),
                              city: cityId,
                              partners: filtered,
                              initialViewport: _streetViewports[cityId],
                              locateAutomatically:
                                  _allowAutomaticLocation &&
                                  !_streetViewports.containsKey(cityId),
                              onAutomaticLocation: () =>
                                  _allowAutomaticLocation = false,
                              onViewport: (viewport) {
                                _streetViewports[cityId] = viewport;
                              },
                              onPartner: (partner) =>
                                  _openPartner(partner, data),
                            )
                          : PartnerMap(
                              partners: filtered,
                              camera: _camera,
                              onPartner: (partner) =>
                                  _openPartner(partner, data),
                            ),
                    ),
                  ],
                ),
              ),
      ClubTab.qr => PageContent(
        children: [
          const SectionHeading('QR', 'Скидка у партнёра M Club.'),
          if (widget.catalog case final ApiCatalog api)
            if (api.signedIn)
              FutureBuilder<Json>(
                future: _cashierCapabilities,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return const Text(
                      'Не удалось проверить доступность кассы.',
                    );
                  }
                  if (!snapshot.hasData) return const LinearProgressIndicator();
                  if (snapshot.data?['checkoutEnabled'] == false) {
                    return const Text('Касса временно приостановлена.');
                  }
                  final commercial = snapshot.data?['commercialQr'] == true;
                  if (!commercial &&
                      snapshot.data?['demoRedemptions'] != true) {
                    return const Text('Касса пока недоступна.');
                  }
                  return DemoReceiptForm(api: api, commercial: commercial);
                },
              )
            else
              OutlinedButton(
                onPressed: () => _selectTab(ClubTab.profile),
                child: const Text('Войти в аккаунт клиента'),
              ),
        ],
      ),
      ClubTab.saved => PageContent(
        children: [
          const SectionHeading('Избранное', 'Места, куда хочется вернуться.'),
          if (data.favorites.isEmpty) const Text('Пока нет сохранённых мест.'),
          for (final partner in data.partners.where(
            (p) => data.favorites.contains(p.id),
          ))
            PartnerTile(
              partner: partner,
              onTap: () => _openPartner(partner, data),
            ),
          OutlinedButton(
            onPressed: _openCatalog,
            child: const Text('Открыть карту'),
          ),
        ],
      ),
      ClubTab.feed =>
        widget.catalog is ApiCatalog
            ? CityFeed(
                key: ValueKey((
                  cityId,
                  (widget.catalog as ApiCatalog).sessionChanges.value,
                )),
                api: widget.catalog as ApiCatalog,
                city: cityId,
              )
            : const Center(child: Text('Публикаций пока нет.')),
      ClubTab.profile => PageContent(
        children: [
          const SectionHeading('Профиль', 'Аккаунт и поддержка M Club.'),
          if (widget.catalog case final ApiCatalog api)
            AccountActions(api: api, onSessionChanged: _refresh),
          if (widget.catalog case final ApiCatalog api) ...[
            if (api.signedIn && advertisingPlatform != 'web')
              RewardLink(api: api, onReturn: _refresh),
            OutlinedButton.icon(
              onPressed: () async {
                final navigator = Navigator.of(context);
                if (!await socialSignIn(context, api) || !navigator.mounted) {
                  return;
                }
                await navigator.push<void>(
                  MaterialPageRoute(builder: (_) => LoyaltyPage(api: api)),
                );
              },
              icon: const Icon(Icons.stars_outlined),
              label: const Text('Накопительная скидка'),
            ),
            OutlinedButton.icon(
              onPressed: () => _selectTab(ClubTab.saved),
              icon: const Icon(Icons.bookmark_outline),
              label: const Text('Избранное'),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                if (!await socialSignIn(context, api) ||
                    !mounted ||
                    !context.mounted) {
                  return;
                }
                await Navigator.push<void>(
                  context,
                  MaterialPageRoute(builder: (_) => ReferralsPage(api: api)),
                );
              },
              icon: const Icon(Icons.person_add_outlined),
              label: const Text('Пригласить друзей'),
            ),
            OutlinedButton.icon(
              onPressed: () => showSearch<void>(
                context: context,
                delegate: BrandSearch(api, cityId),
              ),
              icon: const Icon(Icons.search),
              label: const Text('Поиск заведений'),
            ),
          ],
        ],
      ),
    };
  }
}

class PageContent extends StatelessWidget {
  const PageContent({super.key, required this.children, this.onRefresh});
  final List<Widget> children;
  final RefreshCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final list = ListView(
      physics: onRefresh == null ? null : const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(22, 12, 22, 24),
      children: [
        for (var index = 0; index < children.length; index++) ...[
          if (index > 0) SizedBox(height: onRefresh == null ? 14 : 18),
          children[index],
        ],
      ],
    );
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: onRefresh == null
            ? list
            : RefreshIndicator(onRefresh: onRefresh!, child: list),
      ),
    );
  }
}

class SectionHeading extends StatelessWidget {
  const SectionHeading(this.title, this.subtitle, {super.key});
  final String title, subtitle;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: Theme.of(context).textTheme.headlineMedium?.copyWith(
          fontWeight: FontWeight.w800,
          color: jade,
        ),
      ),
      const SizedBox(height: 5),
      Text(subtitle, style: Theme.of(context).textTheme.bodyLarge),
    ],
  );
}

class ClubBrand extends StatelessWidget {
  const ClubBrand({super.key});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 37,
        height: 37,
        decoration: BoxDecoration(
          color: const Color(0xffd9eade),
          borderRadius: BorderRadius.circular(12),
        ),
        alignment: Alignment.center,
        child: SvgPicture.asset('assets/brand-pin.svg', width: 24, height: 24),
      ),
      const SizedBox(width: 10),
      const Text(
        'M Club',
        style: TextStyle(color: ink, fontSize: 20, fontWeight: FontWeight.w700),
      ),
    ],
  );
}

class HomeHeading extends StatelessWidget {
  const HomeHeading(this.title, this.subtitle, {super.key});

  final String title, subtitle;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'КЛУБ ПРИВИЛЕГИЙ',
          style: TextStyle(
            color: leaf,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
        Text(
          title,
          style: TextStyle(
            color: ink,
            fontSize: (MediaQuery.sizeOf(context).width * .088).clamp(
              26.0,
              42.0,
            ),
            height: 1.08,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 13),
        Text(subtitle, style: const TextStyle(color: muted, fontSize: 14)),
      ],
    ),
  );
}

class MembershipCard extends StatelessWidget {
  const MembershipCard({
    super.key,
    required this.summary,
    required this.onScan,
  });

  final MembershipSummary? summary;
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context) {
    final active = summary?.active == true;
    final expires = summary?.expires;
    final expiration = expires == null
        ? null
        : MaterialLocalizations.of(context).formatMediumDate(expires.toLocal());
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(27),
        gradient: const LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [Color(0xff28785e), Color(0xff185645)],
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x2b183e32),
            blurRadius: 20,
            offset: Offset(0, 9),
          ),
        ],
      ),
      child: Stack(
        children: [
          Positioned(
            right: -36,
            top: 6,
            bottom: 0,
            child: SvgPicture.asset('assets/card-lines.svg', width: 200),
          ),
          Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'КАРТА УЧАСТНИКА',
                        style: TextStyle(
                          color: Color(0xffdcefe3),
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xffd7efe1),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.circle,
                            size: 7,
                            color: active ? leaf : muted,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            active ? 'Активна' : 'Не активна',
                            style: const TextStyle(
                              color: jade,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const Text(
                  'M Club',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 27,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  active && expiration != null
                      ? 'Подписка до $expiration'
                      : 'Карта привилегий клуба',
                  style: const TextStyle(
                    color: Color(0xffd8eee1),
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 11),
                const Divider(color: Color(0xff74a58f)),
                const SizedBox(height: 3),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'ЭКОНОМИЯ ЗА МЕСЯЦ',
                            style: TextStyle(
                              color: Color(0xffdcefe3),
                              fontSize: 9,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            summary == null
                                ? '—'
                                : '${MaterialLocalizations.of(context).formatDecimal(summary!.savings)} ₸',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 24,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xfff7f4e8),
                        foregroundColor: jade,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 11,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: onScan,
                      icon: const Icon(LucideIcons.scanLine, size: 19),
                      label: const Text(
                        'Сканировать',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class CategoryPicker extends StatelessWidget {
  const CategoryPicker({
    super.key,
    required this.selected,
    required this.onSelect,
  });
  final PartnerCategory selected;
  final ValueChanged<PartnerCategory> onSelect;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: constraints.maxWidth),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (final category in PartnerCategory.values)
              Padding(
                padding: EdgeInsets.only(
                  right: category == PartnerCategory.auto ? 0 : 6,
                ),
                child: ChoiceChip(
                  key: ValueKey('category-${category.name}'),
                  label: Text(
                    category == PartnerCategory.coffee
                        ? 'Кофе'
                        : category.label,
                  ),
                  avatar: switch (category) {
                    PartnerCategory.all => null,
                    PartnerCategory.coffee => const Icon(
                      LucideIcons.coffee,
                      size: 15,
                      color: leaf,
                    ),
                    PartnerCategory.beauty => const Icon(
                      LucideIcons.sparkles,
                      size: 15,
                      color: leaf,
                    ),
                    PartnerCategory.auto => const Icon(
                      LucideIcons.carFront,
                      size: 15,
                      color: leaf,
                    ),
                  },
                  showCheckmark: false,
                  selected: selected == category,
                  onSelected: (_) => onSelect(category),
                  backgroundColor: const Color(0xfffafcf9),
                  selectedColor: const Color(0xffdeede2),
                  side: BorderSide(
                    color: selected == category
                        ? const Color(0xffb8d8c5)
                        : outline,
                  ),
                  shape: const StadiumBorder(),
                  padding: EdgeInsets.symmetric(
                    horizontal: (5 + (constraints.maxWidth - 276) / 8).clamp(
                      5.0,
                      14.0,
                    ),
                    vertical: 8,
                  ),
                  labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                  labelStyle: TextStyle(
                    color: ink,
                    fontSize: 12,
                    fontWeight: selected == category
                        ? FontWeight.w700
                        : FontWeight.w400,
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

class FeaturedPartner extends StatelessWidget {
  const FeaturedPartner({
    super.key,
    required this.partner,
    required this.city,
    required this.saved,
    required this.onSave,
    required this.onTap,
  });

  final Partner partner;
  final String? city;
  final bool saved;
  final VoidCallback onSave, onTap;

  @override
  Widget build(BuildContext context) => Card(
    elevation: 4,
    shadowColor: const Color(0x33183e32),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(23)),
    clipBehavior: Clip.antiAlias,
    child: Stack(
      children: [
        InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: 2.47,
                child: Image.asset(
                  'assets/${partner.image}',
                  fit: BoxFit.cover,
                  alignment: const Alignment(0, -.42),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(15, 8, 14, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            partner.name,
                            style: const TextStyle(
                              color: ink,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            [partner.description, ?city].join(' · '),
                            style: const TextStyle(color: muted, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                    const CircleAvatar(
                      radius: 15,
                      backgroundColor: Color(0xffe3f0e6),
                      child: Icon(Icons.chevron_right, color: leaf, size: 19),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Positioned(
          top: 12,
          left: 12,
          child: DecoratedBox(
            decoration: const ShapeDecoration(
              color: Color(0xffdef2e1),
              shape: StadiumBorder(),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Text(
                '−${partner.percent}%',
                style: const TextStyle(
                  color: jade,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
        Positioned(
          top: 8,
          right: 8,
          child: IconButton.filledTonal(
            style: IconButton.styleFrom(
              backgroundColor: const Color(0xfff5f7ec),
              foregroundColor: jade,
            ),
            onPressed: onSave,
            tooltip: saved ? 'Убрать из избранного' : 'Сохранить в избранное',
            icon: Icon(saved ? Icons.bookmark : LucideIcons.bookmark, size: 18),
          ),
        ),
      ],
    ),
  );
}

class PartnerTile extends StatelessWidget {
  const PartnerTile({super.key, required this.partner, required this.onTap});
  final Partner partner;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PartnerPhoto(partner),
          ListTile(
            title: Text(
              partner.name,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Text(partner.description),
            trailing: const Icon(Icons.chevron_right),
          ),
        ],
      ),
    ),
  );
}

class PartnerPhoto extends StatelessWidget {
  const PartnerPhoto(this.partner, {super.key});
  final Partner partner;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      AspectRatio(
        aspectRatio: 2.2,
        child: Image.asset('assets/${partner.image}', fit: BoxFit.cover),
      ),
      Positioned(
        right: 12,
        bottom: 12,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: champagne,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            '−${partner.percent}%',
            style: const TextStyle(color: jade, fontWeight: FontWeight.bold),
          ),
        ),
      ),
    ],
  );
}

class PartnerPage extends StatefulWidget {
  const PartnerPage({
    super.key,
    required this.partner,
    required this.saved,
    required this.onSave,
    this.api,
    required this.onSessionChanged,
  });
  final Partner partner;
  final ApiCatalog? api;
  final VoidCallback onSessionChanged;
  final bool saved;
  final Future<void> Function(bool) onSave;

  @override
  State<PartnerPage> createState() => _PartnerPageState();
}

class _PartnerPageState extends State<PartnerPage> {
  late bool _saved = widget.saved;
  bool _saving = false;
  int _tab = 0;

  Future<void> _toggle() async {
    setState(() => _saving = true);
    try {
      await widget.onSave(!_saved);
      if (mounted) setState(() => _saved = !_saved);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Не удалось изменить избранное. Попробуйте ещё раз.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final partner = widget.partner;
    String day(DateTime value) =>
        MaterialLocalizations.of(context).formatCompactDate(value.toLocal());

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Назад к местам',
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.pop(context),
        ),
        title: const Text('Партнёр клуба'),
      ),
      body: PageContent(
        children: [
          SectionHeading(partner.name, partner.description),
          ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: PartnerPhoto(partner),
          ),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: 0,
                  label: Text('Информация', textAlign: TextAlign.center),
                ),
                ButtonSegment(
                  value: 1,
                  label: Text('Отзывы', textAlign: TextAlign.center),
                ),
                ButtonSegment(
                  value: 2,
                  label: Text('Товары и услуги', textAlign: TextAlign.center),
                ),
              ],
              style: SegmentedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 8),
                textStyle: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
              selected: {_tab},
              onSelectionChanged: (selected) =>
                  setState(() => _tab = selected.single),
            ),
          ),
          if (_tab != 0)
            if ((widget.api, partner.branchId) case (
              final ApiCatalog api,
              final String branch,
            ))
              PartnerShop(
                key: ValueKey(_tab),
                api: api,
                branch: branch,
                reviews: _tab == 1,
                onSessionChanged: widget.onSessionChanged,
              )
            else
              Text(
                _tab == 1
                    ? 'Отзывов пока нет.'
                    : 'Партнёр пока не добавил товары и услуги.',
              )
          else ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Филиал и контакты',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text('Адрес: ${partner.address}'),
                    Text('График: ${partner.hours}'),
                    Text('Телефон: ${partner.phone}'),
                  ],
                ),
              ),
            ),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Условия скидки',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text('Без подписки −${partner.basePercent ?? 1}%'),
                    if ((partner.basePercent == null
                            ? partner.percent
                            : partner.clubPercent)
                        case final int club)
                      Text('Максимум с подпиской на VIP −$club%'),
                    const SizedBox(height: 6),
                    Text(partner.terms),
                    if (partner.basePercent == null) ...[
                      Text(
                        partner.minimum == 0
                            ? 'Без минимальной суммы'
                            : 'Чек от ${tenge(partner.minimum)}',
                      ),
                      if (partner.maximumDiscount case final limit?)
                        Text('Максимальная скидка: ${tenge(limit)}'),
                      if (partner.startsAt case final starts?)
                        Text('Действует с ${day(starts)}'),
                      if (partner.endsAt case final ends?)
                        Text('Действует до ${day(ends)}'),
                    ],
                    Text(partner.restrictions),
                  ],
                ),
              ),
            ),
            FilledButton.icon(
              onPressed: _saving ? null : _toggle,
              icon: Icon(_saved ? Icons.bookmark : Icons.bookmark_outline),
              label: Text(
                _saved ? 'Убрать из избранного' : 'Сохранить в избранное',
              ),
            ),
          ],
        ],
      ),
    );
  }
}
