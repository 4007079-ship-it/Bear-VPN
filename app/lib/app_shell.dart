import 'package:flutter/material.dart';

import 'nodes_store.dart';
import 'screens/home_screen.dart';
import 'screens/logs_screen.dart';
import 'screens/about_screen.dart';
import 'screens/profiles_screen.dart';
import 'screens/settings_screen.dart';
import 'updater.dart';
import 'vpn_controller.dart';
import 'widgets/logo.dart';
import 'widgets/traffic_card.dart';
import 'widgets/update_card.dart';

/// Каркас: боковое меню на широком экране (Windows), нижнее — на телефоне.
class AppShell extends StatefulWidget {
  final NodesStore store;
  final VpnController vpn;
  final Updater updater;
  const AppShell(
      {super.key,
      required this.store,
      required this.vpn,
      required this.updater});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _index = 0;

  static const _items = [
    (Icons.power_settings_new, 'Главная'),
    (Icons.view_list_rounded, 'Профили'),
    (Icons.tune, 'Настройки'),
    (Icons.article_outlined, 'Логи'),
    (Icons.info_outline, 'О программе'),
  ];

  Widget _page(bool wide) => switch (_index) {
        0 => HomeScreen(
            store: widget.store, vpn: widget.vpn, showTraffic: !wide),
        1 => ProfilesScreen(store: widget.store, vpn: widget.vpn),
        2 => SettingsScreen(vpn: widget.vpn),
        3 => LogsScreen(vpn: widget.vpn),
        _ => AboutScreen(updater: widget.updater),
      };

  Widget _updateBanner() => UpdateBanner(
        updater: widget.updater,
        onUpdate: () {
          setState(() => _index = _items.length - 1);
          widget.updater.install();
        },
      );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    if (!wide) {
      return Scaffold(
        body: _page(false),
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _updateBanner(),
            NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: (i) => setState(() => _index = i),
              destinations: [
                for (final (icon, label) in _items)
                  NavigationDestination(
                      icon: Icon(icon),
                      // На телефоне «О программе» не помещается в одну строку.
                      label: label == 'О программе' ? 'Инфо' : label),
              ],
            ),
          ],
        ),
      );
    }

    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      body: Row(
        children: [
          Container(
            width: 240,
            color: cs.surfaceContainerLow,
            padding: const EdgeInsets.fromLTRB(12, 16, 12, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(10, 4, 0, 20),
                  child: Row(children: [
                    AppLogo(size: 28),
                    SizedBox(width: 10),
                    Flexible(
                      child: Text(appName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 20, fontWeight: FontWeight.w700)),
                    ),
                  ]),
                ),
                for (var i = 0; i < _items.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: _NavTile(
                      icon: _items[i].$1,
                      label: _items[i].$2,
                      selected: _index == i,
                      onTap: () => setState(() => _index = i),
                    ),
                  ),
                const Spacer(),
                TrafficCards(vpn: widget.vpn),
              ],
            ),
          ),
          Expanded(
            child: Column(children: [
              Expanded(child: _page(true)),
              _updateBanner(),
            ]),
          ),
        ],
      ),
    );
  }
}

class _NavTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _NavTile(
      {required this.icon,
      required this.label,
      required this.selected,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: Row(children: [
          Container(
            width: 56,
            height: 40,
            decoration: BoxDecoration(
              color: selected ? cs.secondaryContainer : Colors.transparent,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Icon(icon,
                color: selected ? cs.onSecondaryContainer : cs.onSurfaceVariant),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
          ),
        ]),
      ),
    );
  }
}
