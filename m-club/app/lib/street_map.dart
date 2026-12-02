import 'dart:async';

import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'catalog.dart';

typedef StreetViewport = ({LatLng center, double zoom});

class StreetMap extends StatefulWidget {
  const StreetMap({
    super.key,
    required this.city,
    required this.partners,
    required this.initialViewport,
    required this.locateAutomatically,
    required this.onAutomaticLocation,
    required this.onViewport,
    required this.onPartner,
  });

  final String city;
  final List<Partner> partners;
  final StreetViewport? initialViewport;
  final bool locateAutomatically;
  final VoidCallback onAutomaticLocation;
  final ValueChanged<StreetViewport> onViewport;
  final ValueChanged<Partner> onPartner;

  @override
  State<StreetMap> createState() => _StreetMapState();
}

class _StreetMapState extends State<StreetMap> {
  final _controller = MapController();
  LatLng? _position;
  bool _locating = false;
  bool _mapReady = false;
  String? _locationMessage;

  static const _cities = {
    'almaty': LatLng(43.2389, 76.9457),
    'astana': LatLng(51.1694, 71.4491),
    'shymkent': LatLng(42.3417, 69.5901),
    'pavlodar': LatLng(52.2873, 76.9674),
  };

  LatLng get _cityCenter {
    for (final partner in widget.partners) {
      if (partner.latitude != null && partner.longitude != null) {
        return _cities[widget.city] ??
            LatLng(partner.latitude!, partner.longitude!);
      }
    }
    return _cities[widget.city] ?? const LatLng(48.02, 66.92);
  }

  Future<void> _locate({bool quiet = false}) async {
    if (_locating) return;
    setState(() {
      _locating = true;
      _locationMessage = null;
    });
    try {
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (!quiet && mounted) {
          setState(
            () => _locationMessage =
                'Разрешите геолокацию в настройках браузера или устройства.',
          );
        }
        return;
      }
      final result = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 10),
        ),
      );
      if (!mounted || !_mapReady) return;
      final point = LatLng(
        result.latitude.clamp(-85.0511, 85.0511),
        result.longitude,
      );
      setState(() => _position = point);
      _controller.move(point, 15);
    } catch (_) {
      if (!quiet && mounted) {
        setState(
          () => _locationMessage =
              'Не удалось определить местоположение. Попробуйте ещё раз.',
        );
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final initial = widget.initialViewport;
    final partnerPoints = [
      for (final partner in widget.partners)
        if (partner.latitude != null && partner.longitude != null)
          LatLng(partner.latitude!, partner.longitude!),
    ];
    final startingView = partnerPoints.isEmpty
        ? null
        : CameraFit.coordinates(
            coordinates: [_cityCenter, ...partnerPoints],
            padding: const EdgeInsets.all(54),
            maxZoom: 14,
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: Stack(
              fit: StackFit.expand,
              children: [
                FlutterMap(
                  key: const ValueKey('osm-map'),
                  mapController: _controller,
                  options: MapOptions(
                    initialCameraFit: initial == null ? startingView : null,
                    initialCenter: initial?.center ?? _cityCenter,
                    initialZoom:
                        initial?.zoom ??
                        (_cities.containsKey(widget.city) ||
                                widget.partners.any((p) => p.latitude != null)
                            ? 13
                            : 5),
                    backgroundColor: const Color(0xffe8eee5),
                    minZoom: 4,
                    maxZoom: 19,
                    onMapReady: () {
                      _mapReady = true;
                      if (widget.locateAutomatically) {
                        widget.onAutomaticLocation();
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) unawaited(_locate(quiet: true));
                        });
                      }
                    },
                    onPositionChanged: (camera, _) => widget.onViewport((
                      center: camera.center,
                      zoom: camera.zoom,
                    )),
                  ),
                  children: [
                    TileLayer(
                      urlTemplate:
                          'https://a.tile.openstreetmap.fr/hot/{z}/{x}/{y}.png',
                      userAgentPackageName: 'kz.milanium.m_club',
                    ),
                    MarkerLayer(
                      markers: [
                        for (final partner in widget.partners)
                          if (partner.latitude != null &&
                              partner.longitude != null)
                            Marker(
                              point: LatLng(
                                partner.latitude!,
                                partner.longitude!,
                              ),
                              width: 68,
                              height: 48,
                              child: Tooltip(
                                message: partner.name,
                                child: FilledButton(
                                  key: ValueKey('osm-pin-${partner.id}'),
                                  style: FilledButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                    ),
                                  ),
                                  onPressed: () => widget.onPartner(partner),
                                  child: Text('−${partner.percent}%'),
                                ),
                              ),
                            ),
                        if (_position case final LatLng point)
                          Marker(
                            width: 26,
                            height: 26,
                            point: point,
                            child: const Icon(
                              Icons.my_location_rounded,
                              color: Color(0xff1761b1),
                            ),
                          ),
                      ],
                    ),
                    SimpleAttributionWidget(
                      source: const Text(
                        'OpenStreetMap contributors · HOT',
                        style: TextStyle(fontSize: 10),
                      ),
                      onTap: () => launchUrl(
                        Uri.https('www.openstreetmap.org', '/copyright'),
                      ),
                    ),
                  ],
                ),
                Positioned(
                  right: 12,
                  top: 12,
                  child: Column(
                    children: [
                      IconButton.filledTonal(
                        onPressed: _locating ? null : () => _locate(),
                        tooltip: 'Моё местоположение',
                        icon: _locating
                            ? const SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.my_location_rounded),
                      ),
                      const SizedBox(height: 6),
                      IconButton.filledTonal(
                        onPressed: () {
                          if (_mapReady) _controller.move(_cityCenter, 13);
                        },
                        tooltip: 'Центр выбранного города',
                        icon: const Icon(Icons.location_city_rounded),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_locationMessage != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_locationMessage!),
          ),
      ],
    );
  }
}
