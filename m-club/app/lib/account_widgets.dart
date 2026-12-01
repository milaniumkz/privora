import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'catalog.dart';

String actionError(Object error) {
  final code = error is ApiException ? error.code : null;
  return switch (code) {
    'invalid_credentials' =>
      'Проверьте почту и пароль. Для регистрации нужен пароль от 12 символов.',
    'conflict' => 'Аккаунт с этой почтой уже существует.',
    'invalid_email_code' => 'Код неверен, просрочен или исчерпаны попытки.',
    'email_delivery_unavailable' =>
      'Не удалось отправить письмо. Повторите вход позже.',
    'client_required' => 'Для приложения нужен аккаунт клиента.',
    'entitlement_required' => 'Для тестового чека нужно тестовое право.',
    'challenge_expired' => 'Срок действия кода истёк.',
    'challenge_not_found' => 'Тестовый чек не найден.',
    'invalid_demo_code' => 'Проверьте тестовый код.',
    'demo_disabled' => 'Тестовая касса отключена на сервере.',
    _ => 'Не удалось выполнить действие. Попробуйте ещё раз.',
  };
}

class AccountActions extends StatelessWidget {
  const AccountActions({
    super.key,
    required this.api,
    required this.onSessionChanged,
  });
  final ApiCatalog api;
  final VoidCallback onSessionChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (api.signedIn) ...[
        Text(api.email ?? ''),
        const SizedBox(height: 12),
        FutureBuilder<Json>(
          future: api.entitlement(),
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
              if (context.mounted) onSessionChanged();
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
      ] else
        FilledButton(
          onPressed: () async {
            final changed = await showDialog<bool>(
              context: context,
              barrierDismissible: false,
              builder: (context) => SignInDialog(api: api),
            );
            if (context.mounted && changed == true) onSessionChanged();
          },
          child: const Text('Вход и регистрация'),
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

class SignInDialog extends StatefulWidget {
  const SignInDialog({super.key, required this.api});
  final ApiCatalog api;

  @override
  State<SignInDialog> createState() => _SignInDialogState();
}

class _SignInDialogState extends State<SignInDialog> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  String? _challenge;
  bool _busy = false;
  String? _error;

  Future<void> _submit({required bool register}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final challenge = _challenge;
      if (challenge != null) {
        await widget.api.verifyEmail(challenge, _code.text.trim(), _email.text);
      } else {
        final nextChallenge = await widget.api.authenticate(
          _email.text,
          _password.text,
          register: register,
        );
        if (!mounted) return;
        if (nextChallenge != null) {
          _password.clear();
          setState(() => _challenge = nextChallenge);
          return;
        }
      }
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) setState(() => _error = actionError(error));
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
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      scrollable: true,
      title: const Text('Аккаунт M Club'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_challenge == null) ...[
            TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Электронная почта'),
            ),
            TextField(
              controller: _password,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Пароль'),
            ),
          ] else
            TextField(
              controller: _code,
              keyboardType: TextInputType.number,
              autofillHints: const [AutofillHints.oneTimeCode],
              decoration: const InputDecoration(labelText: 'Код из письма'),
            ),
          if (_error != null) Text(_error!),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        if (_challenge == null)
          TextButton(
            onPressed: _busy ? null : () => _submit(register: true),
            child: const Text('Регистрация'),
          ),
        FilledButton(
          onPressed: _busy ? null : () => _submit(register: false),
          child: Text(_challenge == null ? 'Войти' : 'Подтвердить'),
        ),
      ],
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
                title: Text(tenge(row['discount'] as int)),
                subtitle: Text(
                  row['status'] == 'reversed'
                      ? 'Скидка отменена'
                      : 'Скидка подтверждена',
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
          Text('Скидка: ${tenge(receipt['discount'] as int)}'),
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
