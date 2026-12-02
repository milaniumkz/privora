import 'dart:ui' show SemanticsRole;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

enum ClubTab {
  home('Главная', LucideIcons.house),
  map('Места', LucideIcons.compass),
  qr('Сканер', LucideIcons.scanLine),
  saved('Избранное', LucideIcons.bookmark),
  feed('Лента', LucideIcons.newspaper),
  profile('Профиль', LucideIcons.userRound);

  const ClubTab(this.label, this.icon);
  final String label;
  final IconData icon;
}

class ClubDock extends StatelessWidget {
  const ClubDock({
    super.key,
    required this.selected,
    required this.onSelect,
    this.social = false,
  });

  final ClubTab selected;
  final bool social;
  final ValueChanged<ClubTab> onSelect;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    minimum: const EdgeInsets.fromLTRB(12, 0, 12, 12),
    child: Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Container(
          height: 66,
          decoration: BoxDecoration(
            color: const Color(0xfff9fcf8),
            borderRadius: BorderRadius.circular(26),
            border: Border.all(color: const Color(0xffdde7de)),
            boxShadow: const [
              BoxShadow(
                color: Color(0x20183e32),
                blurRadius: 24,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            role: SemanticsRole.tabBar,
            label: 'Нижнее меню',
            child: Row(
              children: [
                for (final tab in [
                  ClubTab.home,
                  ClubTab.map,
                  ClubTab.qr,
                  social ? ClubTab.feed : ClubTab.saved,
                  ClubTab.profile,
                ])
                  Expanded(
                    child: _DockButton(
                      tab: tab,
                      selected: selected == tab,
                      onTap: () => onSelect(tab),
                    ),
                  ),
              ],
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
    required this.selected,
    required this.onTap,
  });

  final ClubTab tab;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scanner = tab == ClubTab.qr;
    final foreground = selected
        ? const Color(0xff23775f)
        : const Color(0xff4d625d);
    return Semantics(
      key: ValueKey('club-tab-${tab.name}'),
      role: SemanticsRole.tab,
      selected: selected,
      label: tab.label,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: onTap,
          child: Stack(
            alignment: Alignment.topCenter,
            clipBehavior: Clip.none,
            children: [
              Positioned(
                top: scanner ? -8 : 7,
                child: Container(
                  width: scanner ? 48 : 40,
                  height: scanner ? 48 : 26,
                  decoration: BoxDecoration(
                    color: scanner
                        ? const Color(0xff23775f)
                        : selected
                        ? const Color(0xffdceddf)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(scanner ? 15 : 18),
                    boxShadow: scanner
                        ? const [
                            BoxShadow(
                              color: Color(0x30183e32),
                              blurRadius: 9,
                              offset: Offset(0, 4),
                            ),
                          ]
                        : null,
                  ),
                  child: Icon(
                    tab.icon,
                    color: scanner ? Colors.white : foreground,
                    size: scanner ? 25 : 20,
                  ),
                ),
              ),
              Positioned(
                left: 2,
                right: 2,
                bottom: 10,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    tab.label,
                    maxLines: 1,
                    style: TextStyle(
                      color: scanner ? const Color(0xff142b24) : foreground,
                      fontSize: 10,
                      fontWeight: selected || scanner
                          ? FontWeight.w700
                          : FontWeight.w400,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
