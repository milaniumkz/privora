import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'catalog.dart';

class PartnerMap extends StatelessWidget {
  const PartnerMap({
    super.key,
    required this.partners,
    required this.camera,
    required this.onPartner,
  });

  final List<Partner> partners;
  final TransformationController camera;
  final ValueChanged<Partner> onPartner;

  void _zoom(double factor, Offset center) {
    final current = camera.value.getMaxScaleOnAxis();
    final next = (current * factor).clamp(1.0, 2.5);
    if (next == 1) {
      camera.value = Matrix4.identity();
      return;
    }
    final scene = camera.toScene(center);
    final viewport = Size(center.dx * 2, center.dy * 2);
    camera.value = Matrix4.diagonal3Values(next, next, next)
      ..setTranslationRaw(
        (center.dx - scene.dx * next).clamp(viewport.width * (1 - next), 0.0),
        (center.dy - scene.dy * next).clamp(viewport.height * (1 - next), 0.0),
        0,
      );
  }

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 360 / 390,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final center = constraints.biggest.center(Offset.zero);
          return Stack(
            fit: StackFit.expand,
            children: [
              InteractiveViewer(
                key: const ValueKey('partner-map'),
                transformationController: camera,
                minScale: 1,
                maxScale: 2.5,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.asset('assets/map.png', fit: BoxFit.fill),
                    for (final partner in partners)
                      Positioned(
                        key: ValueKey('pin-${partner.id}'),
                        left: (partner.x * constraints.maxWidth - 35).clamp(
                          0.0,
                          constraints.maxWidth - 70,
                        ),
                        top: (partner.y * constraints.maxHeight - 24).clamp(
                          0.0,
                          constraints.maxHeight - 48,
                        ),
                        width: 70,
                        height: 48,
                        child: Semantics(
                          label: '${partner.name}, скидка ${partner.percent}%',
                          excludeSemantics: true,
                          button: true,
                          onTap: () => onPartner(partner),
                          child: TextButton(
                            style: TextButton.styleFrom(
                              backgroundColor: const Color(0xff214b3d),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              textStyle: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            onPressed: () => onPartner(partner),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SvgPicture.asset(
                                    'assets/brand-pin.svg',
                                    width: 16,
                                  ),
                                  Text('−${partner.percent}%'),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Positioned(
                top: 8,
                right: 8,
                child: Material(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(18),
                  child: Column(
                    children: [
                      IconButton(
                        tooltip: 'Увеличить карту',
                        onPressed: () => _zoom(1.25, center),
                        icon: const Icon(Icons.add),
                      ),
                      IconButton(
                        tooltip: 'Уменьшить карту',
                        onPressed: () => _zoom(0.8, center),
                        icon: const Icon(Icons.remove),
                      ),
                      IconButton(
                        tooltip: 'Вернуться к обзору карты',
                        onPressed: () => camera.value = Matrix4.identity(),
                        icon: const Icon(Icons.center_focus_weak),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                bottom: 10,
                left: 10,
                right: 10,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                      child: Text('Схема · демонстрационные точки'),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}
