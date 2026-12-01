import 'package:material_ui/material_ui.dart';

import 'catalog.dart';
import 'social_widgets.dart' show SocialLoad, socialRows;

String loyaltyPercent(num value) =>
    '$value'.replaceAll(RegExp(r'\.0$'), '').replaceAll('.', ',');

class LoyaltyPage extends StatefulWidget {
  const LoyaltyPage({super.key, required this.api});
  final ApiCatalog api;
  @override
  State<LoyaltyPage> createState() => _LoyaltyPageState();
}

class _LoyaltyPageState extends State<LoyaltyPage> {
  late Future<dynamic> _data = _load();
  Future<dynamic> _load() => widget.api.social('/me/loyalty');
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Накопительная скидка')),
    body: SocialLoad(
      future: _data,
      reload: () => setState(() => _data = _load()),
      builder: (context, value) {
        final data = value as Json;
        final current = data['tier'] as Json;
        final next = data['next'] as Json?;
        final spent = (data['spent'] as num).toInt();
        final active = data['active'] == true;
        final start = current['threshold'] as int;
        final target = next?['threshold'] as int?;
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: ListView(
              padding: const EdgeInsets.all(18),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          current['name'] as String,
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        Text('Подтверждённые траты: ${tenge(spent)}'),
                        Text(active ? 'Подписка активна' : 'Бесплатный тариф'),
                        if (target != null) ...[
                          const SizedBox(height: 10),
                          LinearProgressIndicator(
                            value: ((spent - start) / (target - start))
                                .clamp(0, 1)
                                .toDouble(),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'До статуса «${next!['name']}» · ${tenge(target - spent)}',
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 15),
                Text(
                  'Доля от максимальной скидки партнёра',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                for (final tier in socialRows(data['tiers']))
                  ListTile(
                    leading: Icon(
                      tier['id'] == current['id']
                          ? Icons.check_circle
                          : Icons.star_outline,
                    ),
                    title: Text(
                      '${tier['name']} · от ${tenge(tier['threshold'] as int)}',
                    ),
                    subtitle: Text(
                      '${tier['freeShare'] == 0 ? 'Бесплатно: базовая скидка' : 'Бесплатно: ${tier['freeShare']}% от максимума'}\n'
                      'С подпиской: ${tier['paidShare']}% от максимума',
                    ),
                    isThreeLine: true,
                  ),
                const SizedBox(height: 6),
                Text(
                  'Базовая скидка — ${data['basePercent']}%. Чем выше статус, тем больше доля скидки партнёра. Заказы и чеки учитываются после подтверждения оплаты. Сторно уменьшает сумму трат.',
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class PartnerLoyaltyRate extends StatefulWidget {
  const PartnerLoyaltyRate({
    super.key,
    required this.api,
    required this.branch,
  });
  final ApiCatalog api;
  final String branch;
  @override
  State<PartnerLoyaltyRate> createState() => _PartnerLoyaltyRateState();
}

class _PartnerLoyaltyRateState extends State<PartnerLoyaltyRate> {
  late final _quote = widget.api.social(
    '/me/branches/${Uri.encodeComponent(widget.branch)}/discount',
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<dynamic>(
    future: _quote,
    builder: (context, snapshot) {
      final data = snapshot.data;
      if (data is! Json || data['percent'] is! num) {
        return const SizedBox.shrink();
      }
      return Text(
        'Ваша скидка сейчас −${loyaltyPercent(data['percent'] as num)}%',
        style: const TextStyle(fontWeight: FontWeight.w700),
      );
    },
  );
}
