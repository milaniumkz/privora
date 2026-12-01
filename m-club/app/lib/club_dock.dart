import 'dart:ui' show SemanticsRole;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

enum ClubTab {
  home('Главная', LucideIcons.house),
  map('Карта', LucideIcons.mapPin),
  qr('QR', LucideIcons.scanLine),
  saved('Избранное', LucideIcons.heart),
  profile('Профиль', LucideIcons.userRound);

  const ClubTab(this.label, this.icon);
  final String label;
  final IconData icon;
}

class ClubDock extends StatelessWidget {
  const ClubDock({super.key, required this.selected, required this.onSelect});

  final ClubTab selected;
  final ValueChanged<ClubTab> onSelect;

  @override
  Widget build(BuildContext context) => SafeArea(
    minimum: const EdgeInsets.fromLTRB(12, 0, 12, 12),
    child: Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 404),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(44),
            border: Border.all(color: const Color(0xffe2ebe5)),
            boxShadow: const [
              BoxShadow(
                color: Color(0x25183e32),
                blurRadius: 26,
                offset: Offset(0, 9),
              ),
              BoxShadow(
                color: Color(0x0c183e32),
                blurRadius: 8,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            child: Semantics(
              container: true,
              explicitChildNodes: true,
              role: SemanticsRole.tabBar,
              label: 'Нижнее меню',
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final diameter = ((constraints.maxWidth - 20) / 5).clamp(
                    0.0,
                    56.0,
                  );
                  return Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      for (final tab in ClubTab.values)
                        _DockButton(
                          tab: tab,
                          diameter: diameter,
                          selected: tab == selected,
                          onTap: () => onSelect(tab),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _DockButton extends StatelessWidget {
  const _DockButton({
    required this.tab,
    required this.diameter,
    required this.selected,
    required this.onTap,
  });

  final ClubTab tab;
  final double diameter;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final foreground = selected ? Colors.white : const Color(0xff244a3b);
    return Semantics(
      key: ValueKey('club-tab-${tab.name}'),
      role: SemanticsRole.tab,
      selected: selected,
      label: tab.label,
      onTap: onTap,
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: diameter,
        child: Material(
          color: selected ? const Color(0xff20533e) : const Color(0xfff0f6f2),
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      tab.icon,
                      color: foreground,
                      size: diameter < 54 ? 18 : 20,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      tab.label,
                      maxLines: 1,
                      style: TextStyle(
                        color: foreground,
                        fontSize: diameter < 54 ? 8.8 : 9.6,
                        fontWeight: FontWeight.w700,
                        height: 1,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
