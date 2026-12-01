import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'catalog.dart';

class HomeBanners extends StatefulWidget {
  const HomeBanners({
    super.key,
    required this.api,
    required this.city,
    required this.onOpen,
  });
  final ApiCatalog api;
  final String city;
  final ValueChanged<String> onOpen;

  @override
  State<HomeBanners> createState() => _HomeBannersState();
}

class _HomeBannersState extends State<HomeBanners> {
  late final Future<List<Json>> _ads = widget.api.ads(widget.city);
  final _reported = <String>{};

  Future<void> _report(String id, String kind) async {
    try {
      await widget.api.adEvent(id, widget.city, kind);
    } catch (_) {
      if (kind == 'view') _reported.remove(id);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Json>>(
    future: _ads,
    builder: (context, snapshot) => Column(
      children: [
        for (final ad in snapshot.data ?? const <Json>[])
          VisibilityDetector(
            key: ValueKey('ad-${ad['id']}-${widget.city}'),
            onVisibilityChanged: (info) {
              final id = ad['id'] as String;
              if (info.visibleFraction >= .5 && _reported.add(id)) {
                unawaited(_report(id, 'view'));
              }
            },
            child: Card(
              clipBehavior: Clip.antiAlias,
              margin: const EdgeInsets.only(bottom: 10),
              child: InkWell(
                onTap: () {
                  unawaited(_report(ad['id'] as String, 'click'));
                  widget.onOpen(ad['offerId'] as String);
                },
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AspectRatio(
                      aspectRatio: 3,
                      child: Image.network(
                        widget.api.bannerUrl(ad['id'] as String, widget.city),
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) =>
                            const Center(child: Icon(Icons.campaign_outlined)),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(10),
                      child: Text('Реклама · ${ad['title']}'),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );
}
