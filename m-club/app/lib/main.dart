import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'account_widgets.dart';
import 'home_banners.dart';
import 'catalog.dart';
import 'partner_map.dart';
import 'street_map.dart';

const jade = Color(0xff183e32);
const pearl = Colors.white;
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
    theme: ThemeData(
      fontFamily: 'Noto Sans',
      colorScheme: ColorScheme.fromSeed(seedColor: jade, surface: pearl),
      scaffoldBackgroundColor: pearl,
      appBarTheme: const AppBarTheme(backgroundColor: pearl),
      cardTheme: const CardThemeData(
        color: Colors.white,
        margin: EdgeInsets.zero,
      ),
      chipTheme: const ChipThemeData(backgroundColor: Colors.white),
    ),
    home: ClubShell(catalog: catalog),
  );
}

enum ClubTab {
  home(
    'Главная',
    Icons.space_dashboard_outlined,
    Icons.space_dashboard_rounded,
  ),
  map('Карта', Icons.explore_outlined, Icons.explore_rounded),
  qr('QR', Icons.qr_code_scanner_rounded, Icons.qr_code_scanner_rounded),
  saved('Избранное', Icons.favorite_border_rounded, Icons.favorite_rounded),
  profile('Профиль', Icons.person_outline_rounded, Icons.person_rounded);

  const ClubTab(this.label, this.icon, this.selectedIcon);
  final String label;
  final IconData icon, selectedIcon;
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
  }

  @override
  void dispose() {
    _camera.dispose();
    super.dispose();
  }

  int _bannerRefresh = 0;

  void _refresh() {
    final next = widget.catalog.load();
    setState(() {
      _load = next;
      _bannerRefresh++;
    });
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

  void _openPartner(Partner partner, CatalogData data) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => PartnerPage(
          partner: partner,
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
          title: SvgPicture.asset(
            'assets/logo.svg',
            width: 106,
            semanticsLabel: 'M Club',
          ),
          actions: [
            if (city != null)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: TextButton.icon(
                  onPressed: () => _chooseCity(data!.cities, _cityId(data)),
                  icon: const Icon(Icons.location_on_outlined),
                  label: Text(city.name),
                ),
              ),
          ],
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
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Align(
            alignment: Alignment.bottomCenter,
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(color: const Color(0xffe7eee9)),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x26183e32),
                      blurRadius: 28,
                      offset: Offset(0, 8),
                    ),
                    BoxShadow(
                      color: Color(0x0d183e32),
                      blurRadius: 10,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(28),
                  child: NavigationBar(
                    height: 68,
                    elevation: 0,
                    backgroundColor: Colors.transparent,
                    indicatorColor: const Color(0xffdcefe6),
                    selectedIndex: _tab.index,
                    onDestinationSelected: (index) =>
                        _selectTab(ClubTab.values[index]),
                    destinations: [
                      for (final tab in ClubTab.values)
                        NavigationDestination(
                          icon: Icon(tab.icon),
                          selectedIcon: Icon(tab.selectedIcon, color: jade),
                          label: tab.label,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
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
    return switch (_tab) {
      ClubTab.home => PageContent(
        children: [
          SectionHeading(
            data.config['homeTitle'] as String? ?? 'Твои привилегии',
            data.config['homeSubtitle'] as String? ??
                'Открывай места. Экономь на любимом.',
          ),
          if (data.config['announcement'] case final String announcement
              when announcement.isNotEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(announcement),
              ),
            ),
          if (widget.catalog case final ApiCatalog api)
            HomeBanners(
              key: ValueKey((_cityId(data), _bannerRefresh)),
              api: api,
              city: _cityId(data),
              onOpen: (offerId) {
                final partner = cityPartners
                    .where((p) => p.id == offerId)
                    .firstOrNull;
                if (partner != null) _openPartner(partner, data);
              },
            ),
          if (data.config['showMembershipCard'] == true) const MembershipCard(),
          TextButton(onPressed: _refresh, child: const Text('Обновить')),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Партнёры города',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
              ),
              TextButton(
                onPressed: () =>
                    _openCatalog(category: PartnerCategory.all, list: true),
                child: const Text('Все места'),
              ),
            ],
          ),
          CategoryPicker(
            selected: PartnerCategory.all,
            onSelect: (category) =>
                _openCatalog(category: category, list: true),
          ),
          if (featured != null)
            PartnerTile(
              partner: featured,
              onTap: () => _openPartner(featured, data),
            )
          else
            const Text('В этом городе пока нет партнёров.'),
        ],
      ),
      ClubTab.map => PageContent(
        key: const PageStorageKey('catalog-scroll'),
        children: [
          SectionHeading(
            _showList ? 'Все места' : 'Карта партнёров',
            _showList
                ? 'Предложения партнёров клуба.'
                : 'Выберите метку, чтобы открыть карточку.',
          ),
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
          if (!_showList && widget.catalog is ApiCatalog)
            StreetMap(
              key: ValueKey('street-map-$cityId'),
              city: cityId,
              partners: filtered,
              initialViewport: _streetViewports[cityId],
              locateAutomatically:
                  _allowAutomaticLocation &&
                  !_streetViewports.containsKey(cityId),
              onAutomaticLocation: () => _allowAutomaticLocation = false,
              onViewport: (viewport) {
                _streetViewports[cityId] = viewport;
              },
              onPartner: (partner) => _openPartner(partner, data),
            ),
          if (filtered.isEmpty) ...[
            const Text('Здесь пока нет мест по выбранным фильтрам.'),
            if (!_showList)
              OutlinedButton(
                onPressed: () => setState(() => _showList = true),
                child: const Text('Перейти к списку'),
              ),
          ] else if (_showList)
            for (final partner in filtered)
              PartnerTile(
                partner: partner,
                onTap: () => _openPartner(partner, data),
              )
          else if (widget.catalog is! ApiCatalog)
            PartnerMap(
              partners: filtered,
              camera: _camera,
              onPartner: (partner) => _openPartner(partner, data),
            ),
        ],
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
      ClubTab.profile => PageContent(
        children: [
          const SectionHeading('Профиль', 'Аккаунт и поддержка M Club.'),
          if (widget.catalog case final ApiCatalog api)
            AccountActions(api: api, onSessionChanged: _refresh),
        ],
      ),
    };
  }
}

class PageContent extends StatelessWidget {
  const PageContent({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        children: [
          for (var index = 0; index < children.length; index++) ...[
            if (index > 0) const SizedBox(height: 14),
            children[index],
          ],
        ],
      ),
    ),
  );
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

class MembershipCard extends StatelessWidget {
  const MembershipCard({super.key});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(22),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(24),
      gradient: const LinearGradient(
        colors: [Color(0xff245745), Color(0xff102f27)],
      ),
    ),
    child: const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'КАРТА УЧАСТНИКА · ДЕМО',
          style: TextStyle(color: champagne, fontWeight: FontWeight.w700),
        ),
        SizedBox(height: 8),
        Text('M Club', style: TextStyle(fontSize: 37, color: Colors.white)),
        Text('Пример экономии за месяц', style: TextStyle(color: Colors.white)),
        SizedBox(height: 8),
        Text(
          '1 800 ₸',
          style: TextStyle(
            fontSize: 24,
            color: champagne,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    ),
  );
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
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    children: [
      for (final category in PartnerCategory.values)
        ChoiceChip(
          key: ValueKey('category-${category.name}'),
          label: Text(category.label),
          selected: selected == category,
          onSelected: (_) => onSelect(category),
        ),
    ],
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
  });
  final Partner partner;
  final bool saved;
  final Future<void> Function(bool) onSave;

  @override
  State<PartnerPage> createState() => _PartnerPageState();
}

class _PartnerPageState extends State<PartnerPage> {
  late bool _saved = widget.saved;
  bool _saving = false;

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
                    'Условия · скидка ${partner.percent}%',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(partner.terms),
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
      ),
    );
  }
}
