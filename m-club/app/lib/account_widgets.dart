import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:url_launcher/url_launcher.dart';

import 'catalog.dart';
import 'loyalty.dart' show loyaltyPercent;
import 'shop_widgets.dart';

String actionError(Object error) {
  final code = error is ApiException ? error.code : null;
  return switch (code) {
    'invalid_phone' =>
      'Введите номер WhatsApp в международном формате, начиная с +.',
    'invalid_whatsapp_code' => 'Код неверен, просрочен или исчерпаны попытки.',
    'whatsapp_unavailable' => 'Вход через WhatsApp пока недоступен.',
    'whatsapp_delivery_unavailable' =>
      'Код не доставлен. Проверьте номер и повторите через минуту.',
    'whatsapp_resend_wait' => 'Подождите минуту перед повторной отправкой.',
    'entitlement_required' => 'Для тестового чека нужно тестовое право.',
    'challenge_expired' => 'Срок действия кода истёк.',
    'challenge_not_found' => 'Тестовый чек не найден.',
    'invalid_demo_code' => 'Проверьте тестовый код.',
    'demo_disabled' => 'Тестовая касса отключена на сервере.',
    _ => 'Не удалось выполнить действие. Попробуйте ещё раз.',
  };
}

class AccountActions extends StatefulWidget {
  const AccountActions({
    super.key,
    required this.api,
    required this.onSessionChanged,
  });
  final ApiCatalog api;
  final VoidCallback onSessionChanged;

  @override
  State<AccountActions> createState() => _AccountActionsState();
}

class _AccountActionsState extends State<AccountActions> {
  Future<Json>? _entitlement;
  ApiCatalog get api => widget.api;
  VoidCallback get onSessionChanged => widget.onSessionChanged;

  bool _deleting = false;

  Future<void> _deleteAccount() async {
    setState(() => _deleting = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Удалить аккаунт M Club?'),
          content: const Text(
            'Избранное и доступ по подписке будут удалены. При повторном входе по этому номеру создастся новый профиль.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Удалить аккаунт'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      await api.deleteAccount();
      if (!mounted) return;
      _entitlement = null;
      onSessionChanged();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Аккаунт удалён')));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(actionError(error))));
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (api.signedIn) ...[
        Text(api.phone ?? ''),
        const SizedBox(height: 12),
        FutureBuilder<Json>(
          future: _entitlement ??= api.entitlement(),
          builder: (context, snapshot) => Text(
            snapshot.hasError
                ? 'Статус членства недоступен.'
                : snapshot.data == null
                ? 'Проверяем статус членства…'
                : snapshot.data!['active'] == true
                ? 'Право на скидку активно.'
                : 'Активного права на скидку пока нет.',
          ),
        ),
        SubscriptionCheckout(
          key: ValueKey(api.phone),
          api: api,
          onPaid: () {
            if (mounted) {
              setState(() {
                _entitlement = api.entitlement();
              });
            }
          },
        ),
        OutlinedButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (context) => HistoryDialog(api: api),
          ),
          child: const Text('История скидок'),
        ),
        OutlinedButton(
          onPressed: () async {
            try {
              await api.signOut();
              if (context.mounted) {
                _entitlement = null;
                onSessionChanged();
              }
            } catch (error) {
              if (context.mounted) {
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text(actionError(error))));
              }
            }
          },
          child: const Text('Выйти'),
        ),
        TextButton(
          onPressed: _deleting ? null : _deleteAccount,
          child: const Text('Удалить аккаунт'),
        ),
      ] else
        Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: const Color(0xfff3f9f6),
            borderRadius: BorderRadius.circular(24),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Align(
                alignment: Alignment.centerLeft,
                child: Icon(
                  Icons.person_rounded,
                  color: Color(0xff25664c),
                  size: 34,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Войдите в M Club',
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              const Text(
                'Ваше избранное и история скидок будут доступны на любом устройстве.',
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: () async {
                  final changed = await Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (context) => SignInPage(api: api),
                    ),
                  );
                  if (context.mounted && changed == true) onSessionChanged();
                },
                icon: const Icon(Icons.chat_bubble_outline_rounded),
                label: const Text('Войти через WhatsApp'),
              ),
            ],
          ),
        ),
      OutlinedButton.icon(
        onPressed: () async {
          if (!api.signedIn) {
            final changed = await Navigator.of(context).push<bool>(
              MaterialPageRoute(builder: (_) => SignInPage(api: api)),
            );
            if (!context.mounted || changed != true) return;
            onSessionChanged();
          }
          if (context.mounted) {
            await Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (_) => ShopOrdersPage(api: api)),
            );
          }
        },
        icon: const Icon(Icons.receipt_long_outlined),
        label: const Text('Мои заказы'),
      ),
      TextButton(
        onPressed: () => showDialog<void>(
          context: context,
          builder: (context) => SupportDialog(api: api),
        ),
        child: const Text('Написать в поддержку'),
      ),
    ],
  );
}

class SignInPage extends StatefulWidget {
  const SignInPage({super.key, required this.api});
  final ApiCatalog api;

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  final _phone = TextEditingController();
  final _code = TextEditingController();
  String? _challenge;
  bool _busy = false;
  String? _error;

  late Future<bool> _available = widget.api.whatsAppAvailable();

  String get _number {
    final clean = _phone.text.trim().replaceAll(RegExp(r'[\s()-]'), '');
    if (RegExp(r'^8\d{10}$').hasMatch(clean)) return '+7${clean.substring(1)}';
    if (RegExp(r'^7\d{9}$').hasMatch(clean)) return '+7$clean';
    if (RegExp(r'^7\d{10}$').hasMatch(clean)) return '+$clean';
    return clean;
  }

  Future<void> _submit() async {
    if (_busy) return;
    final number = _number;
    if (_challenge == null && !RegExp(r'^\+[1-9]\d{7,14}$').hasMatch(number)) {
      setState(
        () => _error = actionError(const ApiException(400, 'invalid_phone')),
      );
      return;
    }
    if (_challenge != null && !RegExp(r'^\d{8}$').hasMatch(_code.text.trim())) {
      setState(() => _error = 'Введите все 8 цифр кода.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final challenge = _challenge;
      if (challenge != null) {
        await widget.api.verifyWhatsAppCode(
          challenge,
          _code.text.trim(),
          number,
        );
        if (mounted) Navigator.pop(context, true);
      } else {
        final next = await widget.api.requestWhatsAppCode(number);
        if (mounted) setState(() => _challenge = next);
      }
    } catch (error) {
      if (mounted) setState(() => _error = actionError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: const Text('M Club'),
        backgroundColor: Colors.white,
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 456),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 32, 24, 28),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.all(17),
                    decoration: BoxDecoration(
                      color: const Color(0xffe9f5ee),
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: const Icon(
                      Icons.chat_bubble_outline_rounded,
                      size: 34,
                      color: Color(0xff25664c),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  _challenge == null ? 'Вход в M Club' : 'Подтвердите номер',
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _challenge == null
                      ? 'Отправим одноразовый код в WhatsApp.'
                      : 'Код отправлен в WhatsApp на $_number.',
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
                const SizedBox(height: 25),
                TextField(
                  key: ValueKey(_challenge == null ? 'phone' : 'code'),
                  controller: _challenge == null ? _phone : _code,
                  enabled: !_busy,
                  keyboardType: _challenge == null
                      ? TextInputType.phone
                      : TextInputType.number,
                  autofillHints: _challenge == null
                      ? const [AutofillHints.telephoneNumber]
                      : const [AutofillHints.oneTimeCode],
                  maxLength: _challenge == null ? null : 8,
                  decoration: InputDecoration(
                    labelText: _challenge == null
                        ? 'Номер WhatsApp'
                        : 'Код из WhatsApp',
                    hintText: _challenge == null
                        ? '+7 700 000 00 00'
                        : '8 цифр',
                    prefixIcon: Icon(
                      _challenge == null
                          ? Icons.phone_rounded
                          : Icons.lock_outline_rounded,
                    ),
                    filled: true,
                    fillColor: const Color(0xfff7faf8),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                    errorText: _error,
                    errorMaxLines: 3,
                  ),
                ),
                const SizedBox(height: 14),
                FutureBuilder<bool>(
                  future: _available,
                  builder: (context, snapshot) {
                    final ready = snapshot.data == true || _challenge != null;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (snapshot.connectionState == ConnectionState.done &&
                            !ready)
                          Container(
                            padding: const EdgeInsets.all(13),
                            margin: const EdgeInsets.only(bottom: 12),
                            decoration: BoxDecoration(
                              color: const Color(0xfff3f6f4),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Text(
                              snapshot.hasError
                                  ? 'Не удалось проверить сервис входа.'
                                  : 'Отправка кодов WhatsApp пока недоступна.',
                            ),
                          ),
                        FilledButton(
                          onPressed: _busy || !ready ? null : _submit,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(52),
                          ),
                          child: Text(
                            _busy
                                ? 'Подождите…'
                                : _challenge == null
                                ? 'Получить код'
                                : 'Подтвердить',
                          ),
                        ),
                        if (snapshot.connectionState == ConnectionState.done &&
                            !ready)
                          TextButton(
                            onPressed: () => setState(() {
                              _available = widget.api.whatsAppAvailable();
                            }),
                            child: const Text('Проверить ещё раз'),
                          ),
                      ],
                    );
                  },
                ),
                if (_challenge != null)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                            _challenge = null;
                            _error = null;
                            _code.clear();
                          }),
                    child: const Text('Изменить номер'),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class HistoryDialog extends StatefulWidget {
  const HistoryDialog({super.key, required this.api});
  final ApiCatalog api;

  @override
  State<HistoryDialog> createState() => _HistoryDialogState();
}

class _HistoryDialogState extends State<HistoryDialog> {
  late final _history = widget.api.history();

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('История скидок'),
    content: FutureBuilder<List<Json>>(
      future: _history,
      builder: (context, snapshot) {
        if (snapshot.hasError) return Text(actionError(snapshot.error!));
        final rows = snapshot.data;
        if (rows == null) {
          return const Center(child: CircularProgressIndicator());
        }
        if (rows.isEmpty) return const Text('Подтверждённых чеков пока нет.');
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final row in rows)
              ListTile(
                title: Text(
                  row['percent'] is num
                      ? 'Скидка ${loyaltyPercent(row['percent'] as num)}% · ${tenge(row['discount'] as int)}'
                      : 'Скидка ${tenge(row['discount'] as int)}',
                ),
                subtitle: Text(
                  '${row['status'] == 'reversed' ? 'Скидка отменена' : 'Скидка подтверждена'}\n'
                  'До скидки: ${tenge(row['amount'] as int)} · Итого: ${tenge((row['total'] ?? (row['amount'] as int) - (row['discount'] as int)) as int)}',
                ),
              ),
          ],
        );
      },
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Закрыть'),
      ),
    ],
  );
}

class SupportDialog extends StatefulWidget {
  const SupportDialog({super.key, required this.api});
  final ApiCatalog api;

  @override
  State<SupportDialog> createState() => _SupportDialogState();
}

class _SupportDialogState extends State<SupportDialog> {
  final _message = TextEditingController();
  bool _busy = false;
  String? _status;
  bool _sent = false;

  Future<void> _send() async {
    if (_message.text.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      await widget.api.sendSupport(_message.text);
      if (mounted) {
        setState(() {
          _status = 'Обращение отправлено.';
          _sent = true;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = actionError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Поддержка'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!_sent)
          TextField(
            controller: _message,
            maxLength: 2000,
            maxLines: 4,
            decoration: const InputDecoration(labelText: 'Сообщение'),
          ),
        if (_status != null) Text(_status!),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Закрыть'),
      ),
      if (!_sent)
        FilledButton(
          onPressed: _busy ? null : _send,
          child: const Text('Отправить'),
        ),
    ],
  );
}

class DemoReceiptForm extends StatefulWidget {
  const DemoReceiptForm({
    super.key,
    required this.api,
    required this.commercial,
  });
  final ApiCatalog api;
  final bool commercial;

  @override
  State<DemoReceiptForm> createState() => _DemoReceiptFormState();
}

class _DemoReceiptFormState extends State<DemoReceiptForm> {
  final _code = TextEditingController();
  Json? _receipt;
  String? _error;
  bool _busy = false;

  Future<void> _fetch({bool reserve = false}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final receipt = await widget.api.receipt(
        _code.text.trim(),
        reserve: reserve,
        commercial: widget.commercial,
      );
      if (mounted) setState(() => _receipt = receipt);
    } catch (error) {
      if (mounted) setState(() => _error = actionError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _scan() async {
    final code = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (context) => const _QrScannerPage()),
    );
    if (!mounted || code == null) return;
    _code.text = code;
    setState(() => _receipt = null);
    await _fetch();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final receipt = _receipt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.commercial)
          FilledButton.icon(
            onPressed: _busy ? null : _scan,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('Сканировать QR'),
          ),
        TextField(
          controller: _code,
          enabled: !_busy,
          decoration: InputDecoration(
            labelText: widget.commercial
                ? 'Код чека вручную'
                : 'Текстовый код тестовой кассы',
          ),
          onChanged: (_) => setState(() {
            _receipt = null;
            _error = null;
          }),
        ),
        OutlinedButton(
          onPressed: _busy ? null : _fetch,
          child: Text(
            receipt?['status'] == 'reserved'
                ? 'Проверить статус'
                : 'Проверить код',
          ),
        ),
        if (receipt != null) ...[
          Text('Обычная цена: ${tenge(receipt['amount'] as int)}'),
          Text(
            receipt['percent'] is num
                ? 'Скидка ${loyaltyPercent(receipt['percent'] as num)}%: ${tenge(receipt['discount'] as int)}'
                : 'Скидка: ${tenge(receipt['discount'] as int)}',
          ),
          Text('Итого: ${tenge(receipt['total'] as int)}'),
          if (receipt['status'] == 'issued')
            FilledButton(
              onPressed: _busy ? null : () => _fetch(reserve: true),
              child: const Text('Зарезервировать скидку'),
            ),
          if (receipt['status'] == 'reserved')
            const Text('Ожидаем подтверждения кассира.'),
          if (receipt['status'] == 'confirmed')
            Text(
              widget.commercial
                  ? 'Скидка подтверждена.'
                  : 'Тестовая скидка подтверждена.',
            ),
        ],
        if (_error != null) Text(_error!),
      ],
    );
  }
}

class _QrScannerPage extends StatefulWidget {
  const _QrScannerPage();

  @override
  State<_QrScannerPage> createState() => _QrScannerPageState();
}

class _QrScannerPageState extends State<_QrScannerPage> {
  var _handled = false;
  final _format = RegExp(r'^mclub:v1:([A-Za-z0-9_-]{24})$');

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Сканирование QR')),
    body: MobileScanner(
      errorBuilder: (context, error) => const Center(
        child: Text('Камера недоступна. Вернитесь и введите код вручную.'),
      ),
      onDetect: (capture) {
        if (_handled) return;
        for (final barcode in capture.barcodes) {
          final code = _format.firstMatch(barcode.rawValue ?? '')?.group(1);
          if (code == null) continue;
          _handled = true;
          Navigator.pop(context, code);
          return;
        }
      },
    ),
  );
}

class SubscriptionCheckout extends StatefulWidget {
  const SubscriptionCheckout({
    super.key,
    required this.api,
    required this.onPaid,
  });
  final ApiCatalog api;
  final VoidCallback onPaid;

  @override
  State<SubscriptionCheckout> createState() => _SubscriptionCheckoutState();
}

class _SubscriptionCheckoutState extends State<SubscriptionCheckout> {
  late final _plans = widget.api.subscriptionPlans();
  Json? _payment;
  Timer? _timer;
  bool _busy = false;
  bool _checking = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_check());
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (['creating', 'pending'].contains(_payment?['status'])) {
        unawaited(_check());
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _check() async {
    if (_checking || _busy) return;
    _checking = true;
    try {
      final payment = await widget.api.subscriptionPayment();
      if (mounted) {
        final newlyPaid =
            _payment?['status'] != 'paid' && payment?['status'] == 'paid';
        setState(() => _payment = payment);
        if (newlyPaid) widget.onPaid();
      }
    } catch (_) {
      // Keep the last confirmed state and retry while the payment is open.
    } finally {
      _checking = false;
    }
  }

  Uri? _paymentLink(Json? payment) {
    final raw = payment?['paymentUrl'];
    final link = raw is String ? Uri.tryParse(raw) : null;
    if (link == null ||
        link.scheme != 'https' ||
        link.host != 'pay.kaspi.kz' ||
        link.userInfo.isNotEmpty ||
        link.hasPort) {
      return null;
    }
    return link;
  }

  Future<void> _open(Uri link) async {
    try {
      final opened = await launchUrl(
        link,
        mode: LaunchMode.externalApplication,
        webOnlyWindowName: '_blank',
      );
      if (opened) return;
    } catch (_) {
      // The displayed link remains available for a direct retry.
    }
    if (mounted) {
      setState(
        () => _error =
            'Не удалось открыть Kaspi. Нажмите «Открыть Kaspi» ещё раз.',
      );
    }
  }

  Future<void> _pay(int months) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final payment = await widget.api.subscriptionPayment(months: months);
      if (!mounted) return;
      setState(() => _payment = payment);
      final link = _paymentLink(payment);
      if (link != null) await _open(link);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Оплата пока недоступна. Попробуйте позже.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Json>(
    future: _plans,
    builder: (context, snapshot) {
      final data = snapshot.data;
      if (data == null || (!kIsWeb && data['nativeEnabled'] != true)) {
        return const SizedBox.shrink();
      }
      final status = _payment?['status'];
      final pending = ['creating', 'pending', 'unknown'].contains(status);
      final link = _paymentLink(_payment);
      final plans = (data['plans'] as List).cast<Json>();
      if (plans.isEmpty && !pending) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Подписка M Club'),
          if (status == 'paid')
            const Text('Оплата подтверждена. Подписка зачислена.'),
          if (status == 'creating') const Text('Готовим ссылку Kaspi…'),
          if (status == 'pending')
            const Text('Проверяем оплату автоматически.'),
          if (status == 'unknown')
            const Text(
              'Статус проверяет поддержка. Повторная оплата недоступна.',
            ),
          if (link != null)
            FilledButton(
              onPressed: _busy ? null : () => _open(link),
              child: const Text('Открыть Kaspi'),
            ),
          if (pending)
            TextButton(onPressed: _check, child: const Text('Проверить статус'))
          else if (data['available'] == true)
            for (final plan in plans)
              OutlinedButton(
                onPressed: _busy ? null : () => _pay(plan['months'] as int),
                child: Text(
                  'Оплатить в Kaspi · ${plan['months']} мес. · ${tenge(plan['amount'] as int)}',
                ),
              )
          else
            const Text('Касса Kaspi пока не подключена.'),
          if (_error != null) Text(_error!),
        ],
      );
    },
  );
}
