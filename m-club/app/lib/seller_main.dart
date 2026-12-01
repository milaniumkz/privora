import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'catalog.dart';
import 'shop_widgets.dart';
import 'publisher.dart';

void main() {
  const configured = String.fromEnvironment('MCLUB_API_URL');
  final fallback = kIsWeb
      ? Uri.base.origin
      : 'https://mclub.89.126.192.185.sslip.io';
  runApp(
    SellerApp(api: ApiCatalog(configured.isEmpty ? fallback : configured)),
  );
}

class SellerApp extends StatefulWidget {
  const SellerApp({super.key, required this.api});

  final ApiCatalog api;

  @override
  State<SellerApp> createState() => _SellerAppState();
}

class _SellerAppState extends State<SellerApp> {
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Privora Партнёр',
    debugShowCheckedModeBanner: false,
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: const [Locale('ru'), Locale('kk')],
    theme: ThemeData(
      fontFamily: 'Noto Sans',
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff23775f)),
      scaffoldBackgroundColor: const Color(0xfff3f6f2),
    ),
    home: widget.api.signedIn
        ? SellerOffice(api: widget.api, onLogout: () => setState(() {}))
        : SellerLogin(api: widget.api, onLogin: () => setState(() {})),
  );
}

class SellerLogin extends StatefulWidget {
  const SellerLogin({super.key, required this.api, required this.onLogin});

  final ApiCatalog api;
  final VoidCallback onLogin;

  @override
  State<SellerLogin> createState() => _SellerLoginState();
}

class _SellerLoginState extends State<SellerLogin> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  String? _challenge;
  String? _error;
  bool _busy = false;

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final session = await widget.api.staffSignIn(
        email: _email.text.trim(),
        password: _password.text,
        challenge: _challenge,
        code: _code.text.trim(),
      );
      if (!mounted) return;
      if (widget.api.signedIn) {
        widget.onLogin();
      } else if (session['challengeId'] case final String challenge) {
        setState(() {
          _challenge = challenge;
          _password.clear();
        });
      } else {
        setState(() => _error = 'Войдите под учётной записью партнёра.');
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = _challenge == null
              ? 'Проверьте почту и пароль владельца.'
              : 'Проверьте код из письма или войдите заново.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(24),
            children: [
              const Icon(
                Icons.storefront_rounded,
                size: 44,
                color: Color(0xff23775f),
              ),
              Text(
                'Privora Партнёр',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 12),
              if (_challenge == null) ...[
                TextField(
                  controller: _email,
                  enabled: !_busy,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Почта сотрудника',
                  ),
                ),
                TextField(
                  controller: _password,
                  enabled: !_busy,
                  obscureText: true,
                  onSubmitted: (_) {
                    if (!_busy) _submit();
                  },
                  decoration: const InputDecoration(labelText: 'Пароль'),
                ),
              ] else ...[
                TextField(
                  controller: _code,
                  enabled: !_busy,
                  keyboardType: TextInputType.number,
                  onSubmitted: (_) {
                    if (!_busy) _submit();
                  },
                  decoration: const InputDecoration(labelText: 'Код из письма'),
                ),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                          _challenge = null;
                          _code.clear();
                          _error = null;
                        }),
                  child: const Text('Начать заново'),
                ),
              ],
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 14),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: Text(
                  _busy
                      ? 'Проверяем…'
                      : _challenge == null
                      ? 'Войти'
                      : 'Подтвердить',
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class SellerOffice extends StatefulWidget {
  const SellerOffice({super.key, required this.api, required this.onLogout});

  final ApiCatalog api;
  final VoidCallback onLogout;

  @override
  State<SellerOffice> createState() => _SellerOfficeState();
}

class _SellerOfficeState extends State<SellerOffice> {
  Timer? _poll;
  bool _fetching = false;
  late Future<List<Json>> _branches;
  List<Json>? _orders;
  String? _orderError;
  int _tab = 0;
  final _seenUpdates = <String, String>{};

  @override
  void initState() {
    super.initState();
    if (widget.api.staffRole == 'cashier') return;
    _branches = widget.api.staffBranches();
    // Attach a listener immediately even when the catalog tab is not built yet.
    unawaited(_branches.then<void>((_) {}, onError: (Object _) {}));
    unawaited(_refreshOrders());
    _poll = Timer.periodic(const Duration(seconds: 8), (_) => _refreshOrders());
  }

  Future<void> _refreshOrders() async {
    if (_fetching) return;
    _fetching = true;
    try {
      final orders = await widget.api.shopOrders(seller: true);
      if (!mounted) return;
      final changes = orders
          .where(
            (order) =>
                order['unread'] == true &&
                _seenUpdates[order['id']] != order['updatedAt'],
          )
          .toList();
      for (final order in orders) {
        _seenUpdates[order['id'] as String] = order['updatedAt'] as String;
      }
      if (changes.isNotEmpty) {
        final count = changes.length;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              count == 1
                  ? 'Новый заказ или сообщение'
                  : 'Обновлений по заказам: $count',
            ),
            action: SnackBarAction(
              label: 'Заказы',
              onPressed: () {
                if (mounted) setState(() => _tab = 0);
              },
            ),
          ),
        );
      }
      setState(() {
        _orders = orders;
        _orderError = null;
      });
    } catch (error) {
      if (mounted) setState(() => _orderError = shopError(error));
    } finally {
      _fetching = false;
    }
  }

  Future<void> _logout() async {
    await widget.api.signOut();
    if (mounted) widget.onLogout();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.api.staffRole == 'cashier') {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Privora Партнёр'),
          actions: [
            IconButton(
              onPressed: _logout,
              tooltip: 'Выйти',
              icon: const Icon(Icons.logout),
            ),
          ],
        ),
        body: PublisherPanel(api: widget.api),
      );
    }
    final unread = (_orders ?? [])
        .where((order) => order['unread'] == true)
        .length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Privora Партнёр'),
        actions: [
          IconButton(
            onPressed: _logout,
            tooltip: 'Выйти',
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: _tab == 2
              ? PublisherPanel(api: widget.api)
              : _tab == 0
              ? RefreshIndicator(
                  onRefresh: _refreshOrders,
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      if (_orderError != null)
                        TextButton(
                          onPressed: _refreshOrders,
                          child: Text(_orderError!),
                        )
                      else if (_orders == null)
                        const LinearProgressIndicator()
                      else if (_orders!.isEmpty)
                        const Text('Новых заказов пока нет.'),
                      for (final order in _orders ?? const <Json>[])
                        ShopOrderTile(
                          order: order,
                          onOpen: () async {
                            await openShopChat(
                              context,
                              widget.api,
                              order,
                              seller: true,
                            );
                            if (mounted) await _refreshOrders();
                          },
                        ),
                    ],
                  ),
                )
              : FutureBuilder<List<Json>>(
                  future: _branches,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return TextButton(
                        onPressed: () => setState(
                          () => _branches = widget.api.staffBranches(),
                        ),
                        child: const Text('Повторить загрузку филиалов'),
                      );
                    }
                    if (!snapshot.hasData) {
                      return const CircularProgressIndicator();
                    }
                    return SellerItems(
                      api: widget.api,
                      branches: snapshot.data!,
                    );
                  },
                ),
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (index) => setState(() => _tab = index),
        destinations: [
          NavigationDestination(
            icon: unread == 0
                ? const Icon(Icons.receipt_long_outlined)
                : Badge(
                    label: Text('$unread'),
                    child: const Icon(Icons.receipt_long),
                  ),
            label: 'Заказы',
          ),
          const NavigationDestination(
            icon: Icon(Icons.inventory_2_outlined),
            label: 'Товары и услуги',
          ),
          const NavigationDestination(
            icon: Icon(Icons.storefront_outlined),
            label: 'Страница и реклама',
          ),
        ],
      ),
    );
  }
}

class SellerItems extends StatefulWidget {
  const SellerItems({super.key, required this.api, required this.branches});

  final ApiCatalog api;
  final List<Json> branches;

  @override
  State<SellerItems> createState() => _SellerItemsState();
}

class _SellerItemsState extends State<SellerItems> {
  late String? _branch = widget.branches.firstOrNull?['id'] as String?;
  Future<List<Json>>? _items;
  Future<List<Json>> _load() => widget.api.shopItems(_branch!, seller: true);

  Future<void> _edit([Json? item]) async {
    final branch = _branch;
    if (branch == null) return;
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) =>
          SellerItemEditor(api: widget.api, branch: branch, item: item),
    );
    if (mounted && saved == true) setState(() => _items = _load());
  }

  @override
  Widget build(BuildContext context) {
    if (_branch == null) {
      return const Center(child: Text('Вам пока не назначен филиал.'));
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        DropdownButtonFormField<String>(
          initialValue: _branch,
          decoration: const InputDecoration(labelText: 'Филиал'),
          isExpanded: true,
          items: [
            for (final branch in widget.branches)
              DropdownMenuItem(
                value: branch['id'] as String,
                child: Text(branch['name'] as String),
              ),
          ],
          onChanged: (value) => setState(() {
            _branch = value;
            _items = _load();
          }),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) =>
                _ClubDiscountEditor(api: widget.api, branch: _branch!),
          ),
          icon: const Icon(Icons.percent),
          label: const Text('Скидка по подписке'),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: () => _edit(),
          icon: const Icon(Icons.add),
          label: const Text('Добавить позицию'),
        ),
        const SizedBox(height: 12),
        FutureBuilder<List<Json>>(
          future: _items ??= _load(),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return TextButton(
                onPressed: () => setState(() => _items = _load()),
                child: const Text('Повторить загрузку каталога'),
              );
            }
            if (!snapshot.hasData ||
                snapshot.connectionState != ConnectionState.done) {
              return const LinearProgressIndicator();
            }
            if (snapshot.data!.isEmpty) {
              return const Text('В филиале пока нет товаров и услуг.');
            }
            return Column(
              children: [
                for (final item in snapshot.data!)
                  Card(
                    child: ListTile(
                      title: Text(item['title'] as String),
                      subtitle: Text(
                        '${item['price']} ₸ · ${item['active'] == true ? 'Опубликовано' : 'Скрыто'}',
                      ),
                      trailing: const Icon(Icons.edit_outlined),
                      onTap: () => _edit(item),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class SellerItemEditor extends StatefulWidget {
  const SellerItemEditor({
    super.key,
    required this.api,
    required this.branch,
    required this.item,
  });

  final ApiCatalog api;
  final String branch;
  final Json? item;

  @override
  State<SellerItemEditor> createState() => _SellerItemEditorState();
}

class _SellerItemEditorState extends State<SellerItemEditor> {
  late final _title = TextEditingController(
    text: widget.item?['title'] as String?,
  );
  late final _details = TextEditingController(
    text: widget.item?['description'] as String?,
  );
  late final _price = TextEditingController(
    text: widget.item?['price']?.toString(),
  );
  late String _kind = widget.item?['kind'] as String? ?? 'product';
  late bool _active = widget.item?['active'] as bool? ?? true;
  late bool _bookable = widget.item?['bookingMinutes'] != null;
  late final _bookingMinutes = TextEditingController(
    text: (widget.item?['bookingMinutes'] ?? 60).toString(),
  );

  String? _error;
  bool _saving = false;

  Future<void> _save() async {
    final price = int.tryParse(_price.text.trim());
    final bookable = _kind == 'service' && _bookable;
    final minutes = int.tryParse(_bookingMinutes.text.trim());
    if (bookable && (minutes == null || minutes < 15 || minutes > 480)) {
      setState(() => _error = 'Укажите длительность брони от 15 до 480 минут.');
      return;
    }
    if (price == null ||
        price < (bookable ? 0 : 1) ||
        price > 1000000 ||
        _title.text.trim().isEmpty ||
        _details.text.trim().isEmpty) {
      setState(
        () => _error =
            'Заполните название, описание и цену. Для бронирования можно указать 0 ₸.',
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.api.saveShopItem(widget.branch, {
        'title': _title.text.trim(),
        'description': _details.text.trim(),
        'price': price,
        'kind': _kind,
        'active': _active,
        'bookingMinutes': bookable ? minutes : null,
      }, id: widget.item?['id'] as String?);
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) setState(() => _error = shopError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _details.dispose();
    _price.dispose();
    _bookingMinutes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.item == null ? 'Новая позиция' : 'Редактирование позиции',
    ),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<String>(
            initialValue: _kind,
            decoration: const InputDecoration(labelText: 'Тип'),
            items: const [
              DropdownMenuItem(value: 'product', child: Text('Товар')),
              DropdownMenuItem(value: 'service', child: Text('Услуга')),
            ],
            onChanged: _saving
                ? null
                : (value) => setState(() => _kind = value!),
          ),
          TextField(
            controller: _title,
            enabled: !_saving,
            maxLength: 120,
            decoration: const InputDecoration(labelText: 'Название'),
          ),
          TextField(
            controller: _details,
            enabled: !_saving,
            maxLength: 1500,
            maxLines: 3,
            decoration: const InputDecoration(labelText: 'Описание'),
          ),
          TextField(
            controller: _price,
            enabled: !_saving,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Цена, ₸'),
          ),
          if (_kind == 'service')
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Принимать бронирования'),
              value: _bookable,
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _bookable = value),
            ),
          if (_kind == 'service' && _bookable)
            TextField(
              controller: _bookingMinutes,
              enabled: !_saving,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Длительность брони, минут',
              ),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Показывать покупателям'),
            value: _active,
            onChanged: _saving
                ? null
                : (value) => setState(() => _active = value),
          ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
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
        child: const Text('Сохранить'),
      ),
    ],
  );
}

class _ClubDiscountEditor extends StatefulWidget {
  const _ClubDiscountEditor({required this.api, required this.branch});
  final ApiCatalog api;
  final String branch;

  @override
  State<_ClubDiscountEditor> createState() => _ClubDiscountEditorState();
}

class _ClubDiscountEditorState extends State<_ClubDiscountEditor> {
  final _percent = TextEditingController();
  late Future<Json> _current = _load();
  bool _saving = false;
  String? _notice;

  Future<Json> _load() async {
    final data = await widget.api.branchDiscount(widget.branch);
    if (mounted) _percent.text = data['clubPercent']?.toString() ?? '';
    return data;
  }

  Future<void> _save() async {
    final input = _percent.text.trim();
    final percent = int.tryParse(input);
    if (input.isNotEmpty && (percent == null || percent < 1 || percent > 100)) {
      setState(
        () => _notice = 'Введите процент от 1 до 100 или оставьте поле пустым.',
      );
      return;
    }
    setState(() {
      _saving = true;
      _notice = null;
    });
    try {
      final saved = await widget.api.branchDiscount(
        widget.branch,
        save: true,
        savingPercent: percent,
      );
      if (mounted) {
        setState(() {
          _notice = 'Скидка сохранена.';
          _current = Future.value(saved);
        });
      }
    } catch (error) {
      if (mounted) setState(() => _notice = shopError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _percent.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Json>(
    future: _current,
    builder: (context, snapshot) {
      final data = snapshot.data;
      return AlertDialog(
        title: const Text('Скидки филиала'),
        content: data == null
            ? snapshot.hasError
                  ? TextButton(
                      onPressed: () => setState(() => _current = _load()),
                      child: const Text('Повторить загрузку'),
                    )
                  : const LinearProgressIndicator()
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Базовая скидка: ${data['basePercent']}%'),
                  TextField(
                    controller: _percent,
                    enabled: !_saving,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Максимум для VIP с подпиской, %',
                      helperText: 'Пустое поле оставляет базовую скидку',
                    ),
                  ),
                  if (data['warning'] == true)
                    const Text('Клубная скидка не выше базовой.'),
                  if (_notice != null) Text(_notice!),
                ],
              ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
          FilledButton(
            onPressed: data == null || _saving ? null : _save,
            child: const Text('Сохранить'),
          ),
        ],
      );
    },
  );
}
