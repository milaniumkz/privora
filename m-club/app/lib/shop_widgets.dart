import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'account_widgets.dart';
import 'catalog.dart';

String shopBank(Object? bank) => bank == 'halyk' ? 'Halyk' : 'Kaspi';

String shopStatus(Object? status) => switch (status) {
  'requested' => 'Ожидает продавца',
  'confirmed' => 'Бронь подтверждена',
  'sent' => 'Счёт отправлен',
  'paid' => 'Оплата подтверждена продавцом',
  'completed' => 'Выполнен',
  'cancelled' => 'Отменён',
  _ => 'Статус неизвестен',
};

const _venueOffset = Duration(hours: 5);

String bookingLabel(DateTime utc) {
  final time = utc.toUtc().add(_venueOffset);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(time.day)}.${two(time.month)}.${time.year} · ${two(time.hour)}:${two(time.minute)} (UTC+5)';
}

Future<DateTime?> chooseVenueTime(
  BuildContext context,
  String title, {
  int maxDays = 365,
}) async {
  final local = DateTime.now().toUtc().add(const Duration(hours: 5));
  final today = DateTime(local.year, local.month, local.day);
  final day = await showDatePicker(
    context: context,
    initialDate: today,
    firstDate: today,
    lastDate: today.add(Duration(days: maxDays)),
    helpText: title,
  );
  if (day == null || !context.mounted) return null;
  final time = await showTimePicker(
    context: context,
    initialTime: const TimeOfDay(hour: 12, minute: 0),
    helpText: 'Время (UTC+5)',
  );
  if (time == null) return null;
  return DateTime.utc(
    day.year,
    day.month,
    day.day,
    time.hour,
    time.minute,
  ).subtract(const Duration(hours: 5));
}

String orderPrice(Json order) => order['price'] == 0
    ? 'Без предоплаты'
    : '${order['price']} ₸ · ${shopBank(order['bank'])}';

String shopError(Object error) => switch (error is ApiException
    ? error.code
    : null) {
  'booking_required' => 'Условия брони изменились. Обновите каталог.',
  'booking_slot_taken' => 'Это время уже занято. Согласуйте другой слот.',
  'invalid_booking' => 'Выберите будущее время в пределах 90 дней.',
  'shop_price_changed' => 'Цена изменилась. Обновите список товаров.',
  'invalid_phone' => 'Введите номер в международном формате, начиная с +.',
  'invalid_payment_link' => 'Введите действительную HTTPS-ссылку для оплаты.',
  'invalid_qr_image' => 'Выберите изображение PNG или JPEG.',
  'invoice_not_editable' ||
  'order_closed' ||
  'invalid_order_transition' => 'Статус заказа изменился. Обновите чат.',
  'invalid_session' ||
  'authentication_required' => 'Войдите в аккаунт повторно.',
  _ => actionError(error),
};

String newShopOrderId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

class PartnerShop extends StatefulWidget {
  const PartnerShop({
    super.key,
    required this.api,
    required this.branch,
    required this.reviews,
    required this.onSessionChanged,
  });

  final ApiCatalog api;
  final String branch;
  final bool reviews;
  final VoidCallback onSessionChanged;

  @override
  State<PartnerShop> createState() => _PartnerShopState();
}

class _PartnerShopState extends State<PartnerShop> {
  late Future<List<Json>> _data = _load();

  Future<List<Json>> _load() => widget.reviews
      ? widget.api.shopReviews(widget.branch)
      : widget.api.shopItems(widget.branch);

  void _refresh() => setState(() => _data = _load());

  Future<bool> _signIn() async {
    if (widget.api.signedIn) return true;
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => SignInPage(api: widget.api)),
    );
    if (!mounted || changed != true) return false;
    widget.onSessionChanged();
    return true;
  }

  Future<void> _buy(Json item) async {
    if (!await _signIn() || !mounted) return;
    final order = await showDialog<Json>(
      context: context,
      builder: (_) => InvoiceRequest(api: widget.api, item: item),
    );
    if (!mounted || order == null) return;
    await openShopChat(context, widget.api, order);
  }

  Future<void> _review() async {
    if (!await _signIn() || !mounted) return;
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => ReviewEditor(api: widget.api, branch: widget.branch),
    );
    if (mounted && saved == true) _refresh();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Json>>(
    future: _data,
    builder: (context, snapshot) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.reviews)
          OutlinedButton.icon(
            onPressed: _review,
            icon: const Icon(Icons.rate_review_outlined),
            label: const Text('Оставить или обновить отзыв'),
          ),
        if (snapshot.hasError)
          TextButton(
            onPressed: _refresh,
            child: const Text('Повторить загрузку'),
          )
        else if (!snapshot.hasData)
          const LinearProgressIndicator()
        else if (snapshot.data!.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              widget.reviews
                  ? 'Отзывов пока нет.'
                  : 'Партнёр пока не добавил товары и услуги.',
            ),
          )
        else
          for (final row in snapshot.data!)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: widget.reviews
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '★ ${row['rating']} из 5',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          const SizedBox(height: 5),
                          Text(row['body'] as String),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(row['kind'] == 'service' ? 'Услуга' : 'Товар'),
                          Text(
                            row['title'] as String,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text(row['description'] as String),
                          const SizedBox(height: 7),
                          FilledButton(
                            onPressed: () => _buy(row),
                            child: Text(
                              row['bookingMinutes'] != null
                                  ? row['price'] == 0
                                        ? 'Забронировать'
                                        : 'Забронировать за ${row['price']} ₸'
                                  : 'Заказать за ${row['price']} ₸',
                            ),
                          ),
                        ],
                      ),
              ),
            ),
      ],
    ),
  );
}

class InvoiceRequest extends StatefulWidget {
  const InvoiceRequest({
    super.key,
    required this.api,
    required this.item,
    this.bookingAt,
    this.requestId,
    this.partySize,
  });
  final ApiCatalog api;
  final Json item;
  final DateTime? bookingAt;
  final String? requestId;
  final int? partySize;

  @override
  State<InvoiceRequest> createState() => _InvoiceRequestState();
}

class _InvoiceRequestState extends State<InvoiceRequest> {
  late final _phone = TextEditingController(text: widget.api.phone);
  late final _id = widget.requestId ?? newShopOrderId();
  String _bank = 'kaspi';
  bool _busy = false;
  String? _error;
  Json? _submitted;
  late DateTime? _booking = widget.bookingAt;
  bool get _bookable => widget.item['bookingMinutes'] != null;
  bool get _hasPayment => widget.item['price'] != 0;

  Future<void> _pickBooking() async {
    final utc = await chooseVenueTime(
      context,
      'Дата и время бронирования',
      maxDays: 89,
    );
    if (mounted && utc != null) setState(() => _booking = utc);
  }

  Future<void> _submit() async {
    if (_bookable && (_booking == null || !_booking!.isAfter(DateTime.now()))) {
      setState(() => _error = 'Выберите будущие дату и время.');
      return;
    }
    final phone = _phone.text.trim().replaceAll(RegExp(r'[ ()-]'), '');
    if (!RegExp(r'^\+[1-9][0-9]{7,14}$').hasMatch(phone)) {
      setState(() => _error = 'Введите номер телефона в формате +7…');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final order = await widget.api.createShopOrder(
        _submitted ??= {
          'id': _id,
          'itemId': widget.item['id'],
          'price': widget.item['price'],
          'bank': _hasPayment ? _bank : null,
          'bookingAt': _booking?.toIso8601String(),
          if (widget.partySize != null) 'partySize': widget.partySize,
          'phone': phone,
        },
      );
      if (mounted) Navigator.pop(context, order);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = shopError(error);
          // On a timeout, retry the same payload and order ID.
          if (error is ApiException && error.status < 500) _submitted = null;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _phone.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_bookable ? 'Запросить бронь' : 'Запросить счёт'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.item['title'] as String),
          if (widget.partySize != null) Text('Гостей: ${widget.partySize}'),
          Text(_hasPayment ? '${widget.item['price']} ₸' : 'Без предоплаты'),
          const SizedBox(height: 12),
          if (_bookable)
            OutlinedButton.icon(
              onPressed: _busy || _submitted != null || widget.bookingAt != null
                  ? null
                  : _pickBooking,
              icon: const Icon(Icons.calendar_month_outlined),
              label: Text(
                _booking == null ? 'Дата и время' : bookingLabel(_booking!),
              ),
            ),
          if (_hasPayment)
            DropdownButtonFormField<String>(
              initialValue: _bank,
              decoration: const InputDecoration(labelText: 'Выставить счёт на'),
              items: const [
                DropdownMenuItem(value: 'kaspi', child: Text('Kaspi')),
                DropdownMenuItem(value: 'halyk', child: Text('Halyk')),
              ],
              onChanged: _busy || _submitted != null
                  ? null
                  : (value) => setState(() => _bank = value!),
            ),
          TextField(
            controller: _phone,
            enabled: !_busy && _submitted == null,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: 'Номер телефона',
              hintText: '+7…',
            ),
          ),
          const SizedBox(height: 10),
          Text(
            _bookable
                ? 'Продавец подтвердит время в разделе «Мои заказы».'
                : 'Продавец получит запрос. Счёт и переписка будут в разделе «Мои заказы».',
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
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _busy ? null : _submit,
        child: Text(_busy ? 'Отправляем…' : 'Отправить запрос'),
      ),
    ],
  );
}

class ReviewEditor extends StatefulWidget {
  const ReviewEditor({super.key, required this.api, required this.branch});
  final ApiCatalog api;
  final String branch;

  @override
  State<ReviewEditor> createState() => _ReviewEditorState();
}

class _ReviewEditorState extends State<ReviewEditor> {
  final _text = TextEditingController();
  int _rating = 5;
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    if (_text.text.trim().isEmpty) {
      setState(() => _error = 'Напишите текст отзыва.');
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.api.saveShopReview(
        widget.branch,
        _rating,
        _text.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) setState(() => _error = shopError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Отзыв о партнёре'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<int>(
            initialValue: _rating,
            decoration: const InputDecoration(labelText: 'Оценка'),
            items: [
              for (var i = 5; i > 0; i--)
                DropdownMenuItem(value: i, child: Text('★ $i из 5')),
            ],
            onChanged: _busy
                ? null
                : (value) => setState(() => _rating = value!),
          ),
          TextField(
            controller: _text,
            maxLines: 4,
            maxLength: 1000,
            decoration: InputDecoration(labelText: 'Отзыв', errorText: _error),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _busy ? null : _save,
        child: const Text('Опубликовать'),
      ),
    ],
  );
}

Future<void> openShopChat(
  BuildContext context,
  ApiCatalog api,
  Json order, {
  bool seller = false,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => ShopChat(api: api, initial: order, seller: seller),
  ),
);

class ShopOrdersPage extends StatefulWidget {
  const ShopOrdersPage({super.key, required this.api});
  final ApiCatalog api;

  @override
  State<ShopOrdersPage> createState() => _ShopOrdersPageState();
}

class _ShopOrdersPageState extends State<ShopOrdersPage> {
  List<Json>? _orders;
  String? _error;
  Timer? _timer;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(const Duration(seconds: 8), (_) => _refresh());
  }

  Future<void> _refresh() async {
    if (_loading) return;
    _loading = true;
    try {
      final orders = await widget.api.shopOrders();
      if (mounted) {
        setState(() {
          _orders = orders;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = shopError(error));
    } finally {
      _loading = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Мои заказы')),
    body: RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (_error != null) Text(_error!),
          if (_orders == null && _error == null)
            const LinearProgressIndicator(),
          if (_orders?.isEmpty == true) const Text('Заказов пока нет.'),
          for (final order in _orders ?? const <Json>[])
            ShopOrderTile(
              order: order,
              onOpen: () async {
                await openShopChat(context, widget.api, order);
                if (mounted) await _refresh();
              },
            ),
        ],
      ),
    ),
  );
}

class ShopOrderTile extends StatelessWidget {
  const ShopOrderTile({super.key, required this.order, required this.onOpen});
  final Json order;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      title: Text(order['title'] as String),
      subtitle: Text('${orderPrice(order)}\n${shopStatus(order['status'])}'),
      trailing: Icon(
        order['unread'] == true
            ? Icons.mark_chat_unread_outlined
            : Icons.chevron_right,
      ),
      onTap: onOpen,
    ),
  );
}

class ShopChat extends StatefulWidget {
  const ShopChat({
    super.key,
    required this.api,
    required this.initial,
    required this.seller,
  });
  final ApiCatalog api;
  final Json initial;
  final bool seller;

  @override
  State<ShopChat> createState() => _ShopChatState();
}

class _ShopChatState extends State<ShopChat> {
  late Json _order = widget.initial;
  final _draft = TextEditingController();
  final _images = <String, Future<Uint8List>>{};
  List<Json> _messages = [];
  Timer? _timer;
  bool _loading = false;
  bool _sending = false;
  String? _error;
  String get _id => _order['id'] as String;
  String get _status => _order['status'] as String;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        unawaited(_refresh());
      }
    });
  }

  Future<void> _refresh() async {
    if (_loading) return;
    _loading = true;
    try {
      final data = await widget.api.shopChat(_id);
      if (mounted) {
        setState(() {
          _order = data['order'] as Json;
          _messages = (data['messages'] as List).cast<Json>();
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = shopError(error));
    } finally {
      _loading = false;
    }
  }

  Future<void> _perform(Future<void> Function() action) async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await action();
      if (mounted) await _refresh();
    } catch (error) {
      if (mounted) setState(() => _error = shopError(error));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _sendText() async {
    final text = _draft.text.trim();
    if (text.isEmpty) return;
    await _perform(() async {
      await widget.api.sendChat(_id, 'text', text);
      if (mounted && _draft.text.trim() == text) _draft.clear();
    });
  }

  Future<void> _sendLink() async {
    final link = await showDialog<String>(
      context: context,
      builder: (_) => const _LinkDialog(),
    );
    if (link == null || !mounted) return;
    await _perform(() => widget.api.sendChat(_id, 'link', link));
  }

  Future<void> _sendQr() async {
    await _perform(() async {
      const images = XTypeGroup(
        label: 'PNG/JPEG',
        extensions: ['png', 'jpg', 'jpeg'],
        mimeTypes: ['image/png', 'image/jpeg'],
        uniformTypeIdentifiers: ['public.png', 'public.jpeg'],
      );
      final file = await openFile(acceptedTypeGroups: [images]);
      if (file == null) return;
      if (await file.length() > 512 * 1024) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Размер QR должен быть не больше 512 КБ.'),
            ),
          );
        }
        return;
      }
      await widget.api.sendShopQr(
        _id,
        await file.readAsBytes(),
        file.name.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg',
      );
    });
  }

  Future<void> _requestReschedule() async {
    final time = await chooseVenueTime(
      context,
      'Предложить новое время',
      maxDays: 89,
    );
    if (time == null || !mounted) return;
    await _perform(() async {
      await widget.api.social(
        '/shop/orders/$_id/reschedule',
        method: 'PUT',
        body: {'startsAt': time.toIso8601String()},
      );
    });
  }

  Future<void> _respondToReschedule(bool approve) => _perform(() async {
    await widget.api.social(
      '/shop/orders/$_id/reschedule',
      method: 'POST',
      body: {'approve': approve},
    );
  });

  Future<void> _change(String status, String question) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(question),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Назад'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Подтвердить'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) {
      await _perform(
        () => status == 'booking'
            ? widget.api.confirmShopBooking(_id)
            : widget.api.setShopStatus(_id, status),
      );
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final closed = ['cancelled', 'completed'].contains(_status);
    final booking = DateTime.tryParse(_order['bookingAt'] as String? ?? '');
    final reschedule = DateTime.tryParse(
      _order['rescheduleAt'] as String? ?? '',
    );
    final bookingConfirmed = _order['bookingConfirmed'] == true;
    final awaitingBooking =
        booking != null && !bookingConfirmed && _status == 'requested';
    final awaitingPayment =
        _order['price'] != 0 &&
        (booking == null || bookingConfirmed) &&
        ['requested', 'sent'].contains(_status);
    return Scaffold(
      appBar: AppBar(
        title: Text(_order['title'] as String),
        actions: [
          IconButton(
            onPressed: _refresh,
            tooltip: 'Обновить чат',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('${orderPrice(_order)} · ${shopStatus(_status)}'),
                  if (booking != null)
                    Text(
                      '${bookingConfirmed ? 'Бронь подтверждена' : 'Запрошенное время'} · ${bookingLabel(booking)}',
                    ),
                  if (booking != null && _order['partySize'] != null)
                    Text('Гостей: ${_order['partySize']}'),
                  if (!closed && reschedule != null)
                    Text(
                      'Предложено новое время · ${bookingLabel(reschedule)}',
                    ),
                  if (!closed && booking != null && !widget.seller)
                    TextButton(
                      onPressed: _sending ? null : _requestReschedule,
                      child: const Text('Попросить перенос'),
                    ),
                  if (!closed && reschedule != null && widget.seller)
                    Wrap(
                      children: [
                        TextButton(
                          onPressed: _sending
                              ? null
                              : () => _respondToReschedule(true),
                          child: const Text('Подтвердить перенос'),
                        ),
                        TextButton(
                          onPressed: _sending
                              ? null
                              : () => _respondToReschedule(false),
                          child: const Text('Отклонить перенос'),
                        ),
                      ],
                    ),
                  if (_order['phone'] case final String phone)
                    SelectableText(phone),
                  if (_error != null)
                    Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  if (widget.seller && !closed)
                    Wrap(
                      spacing: 5,
                      children: [
                        if (awaitingBooking)
                          TextButton(
                            onPressed: _sending
                                ? null
                                : () => _change(
                                    'booking',
                                    'Подтвердить выбранное время?',
                                  ),
                            child: const Text('Подтвердить бронь'),
                          ),
                        if (awaitingPayment) ...[
                          TextButton(
                            onPressed: _sending ? null : _sendLink,
                            child: const Text('Отправить ссылку'),
                          ),
                          TextButton(
                            onPressed: _sending ? null : _sendQr,
                            child: const Text('Отправить QR'),
                          ),
                          TextButton(
                            onPressed: _sending
                                ? null
                                : () => _change(
                                    'paid',
                                    'Вы проверили поступление оплаты?',
                                  ),
                            child: const Text('Подтвердить оплату'),
                          ),
                        ],
                        if ([
                          'requested',
                          'confirmed',
                          'sent',
                        ].contains(_status))
                          TextButton(
                            onPressed: _sending
                                ? null
                                : () => _change('cancelled', 'Отменить заказ?'),
                            child: const Text('Отменить заказ'),
                          ),
                        if (['paid', 'confirmed'].contains(_status))
                          TextButton(
                            onPressed: _sending
                                ? null
                                : () => _change(
                                    'completed',
                                    'Отметить заказ выполненным?',
                                  ),
                            child: const Text('Завершить заказ'),
                          ),
                      ],
                    )
                  else if (!widget.seller &&
                      ['requested', 'confirmed'].contains(_status))
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: _sending
                            ? null
                            : () => _change(
                                'cancelled',
                                'Отменить запрос счёта?',
                              ),
                        child: const Text('Отменить запрос'),
                      ),
                    ),
                ],
              ),
            ),
            const Divider(),
            Expanded(
              child: ListView.builder(
                reverse: true,
                padding: const EdgeInsets.all(12),
                itemCount: _messages.length,
                itemBuilder: (context, index) {
                  final message = _messages[_messages.length - 1 - index];
                  final mine =
                      message['sender'] == (widget.seller ? 'seller' : 'buyer');
                  return Align(
                    alignment: mine
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: Card(
                      color: mine
                          ? Theme.of(context).colorScheme.primaryContainer
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: switch (message['kind']) {
                          'qr' => _qr(message['id'] as String),
                          'link' => TextButton.icon(
                            onPressed: () =>
                                _openPayment(message['body'] as String),
                            icon: const Icon(Icons.open_in_new),
                            label: const Text('Открыть счёт'),
                          ),
                          _ => Text(message['body'] as String),
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
            if (!closed)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 8, 10),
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
                      onPressed: _sending ? null : _sendText,
                      tooltip: 'Отправить сообщение',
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

  Future<void> _openPayment(String link) async {
    final uri = Uri.tryParse(link);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return;
    }
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // Keep the order chat open if the browser couldn't launch the link.
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не удалось открыть ссылку.')),
      );
    }
  }

  Widget _qr(String message) => FutureBuilder<Uint8List>(
    future: _images.putIfAbsent(message, () => widget.api.shopQr(_id, message)),
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return TextButton(
          onPressed: () => setState(() => _images.remove(message)),
          child: const Text('Повторить загрузку QR'),
        );
      }
      if (!snapshot.hasData) {
        return const SizedBox.square(
          dimension: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      }
      return Image.memory(
        snapshot.data!,
        width: 220,
        errorBuilder: (_, _, _) => const Text('Не удалось открыть QR'),
      );
    },
  );
}

class _LinkDialog extends StatefulWidget {
  const _LinkDialog();
  @override
  State<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends State<_LinkDialog> {
  final _link = TextEditingController();
  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Ссылка на оплату'),
    content: TextField(
      controller: _link,
      keyboardType: TextInputType.url,
      decoration: const InputDecoration(hintText: 'https://…'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _link.text.trim()),
        child: const Text('Отправить'),
      ),
    ],
  );
}
