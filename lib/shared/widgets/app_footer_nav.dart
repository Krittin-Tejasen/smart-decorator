import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/constants/app_colors.dart';
import '../../core/theme/app_theme.dart';

enum FooterTab { home, history, none }

/// Shared bottom footer (Home / History) used on the Home, Results and
/// History screens, so all three look and behave the same way.
class AppFooterNav extends StatelessWidget {
  final FooterTab current;

  const AppFooterNav({super.key, this.current = FooterTab.none});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(color: AppColors.background),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Expanded(
              child: _FooterItem(
                icon: Icons.home_outlined,
                label: 'Home',
                active: current == FooterTab.home,
                onTap: () {
                  if (current == FooterTab.home) return;
                  context.go('/home');
                },
              ),
            ),
            Expanded(
              child: _FooterItem(
                icon: Icons.filter_none,
                label: 'History',
                active: current == FooterTab.history,
                onTap: () {
                  if (current == FooterTab.history) return;
                  context.push('/history');
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FooterItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _FooterItem({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = active ? AppColors.ink : AppColors.faint;
    return Semantics(
      button: true,
      selected: active,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 58),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 21, color: color),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(label, style: context.text.labelSmall?.copyWith(color: color)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
