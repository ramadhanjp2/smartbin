import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/common.dart';
import '../../state/providers.dart';

class AdminProfileScreen extends ConsumerWidget {
  const AdminProfileScreen({super.key});

  Future<void> _logout(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Keluar dari akun admin?'),
        content: const Text('Sesi admin pada perangkat ini akan diakhiri.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Keluar')),
        ],
      ),
    );
    if (confirmed == true) await ref.read(authProvider.notifier).logout();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    final user = ref.watch(currentUserProvider);
    if (user == null) return const SizedBox.shrink();

    return Scaffold(
      appBar: SmartbinAppBar(title: 'Profil Admin', showBack: true, onBack: () => context.go('/admin')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        children: [
          SectionCard(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                UserAvatar(user: user, size: 88),
                const SizedBox(height: 14),
                Text(
                  user.name,
                  textAlign: TextAlign.center,
                  style: context.text.headlineMedium?.copyWith(color: p.textPrimary),
                ),
                const SizedBox(height: 4),
                Text(
                  user.email,
                  textAlign: TextAlign.center,
                  style: context.text.bodyMedium?.copyWith(color: p.textMuted),
                ),
                const SizedBox(height: 12),
                StatusPill(label: 'Administrator', tone: PillTone.brand, icon: Icons.admin_panel_settings_outlined),
              ],
            ),
          ),
          const SizedBox(height: 16),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SectionHeader(title: 'Akses Admin', icon: Icons.dashboard_customize_outlined),
                _AdminProfileLink(
                  icon: Icons.dashboard_outlined,
                  title: 'Dashboard',
                  subtitle: 'Pantau operasional SmartBIN',
                  onTap: () => context.go('/admin'),
                ),
                _AdminProfileLink(
                  icon: Icons.people_outline,
                  title: 'Manajemen pengguna',
                  subtitle: 'Kelola akun dan akses',
                  onTap: () => context.go('/admin/users'),
                ),
                _AdminProfileLink(
                  icon: Icons.precision_manufacturing_outlined,
                  title: 'Manajemen mesin',
                  subtitle: 'Status perangkat dan kapasitas',
                  onTap: () => context.go('/admin/machines'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: p.errorSoft, foregroundColor: p.error),
            onPressed: () => _logout(context, ref),
            icon: const Icon(Icons.logout),
            label: const Text('Keluar dari akun admin'),
          ),
        ],
      ),
    );
  }
}

class _AdminProfileLink extends StatelessWidget {
  const _AdminProfileLink({required this.icon, required this.title, required this.subtitle, required this.onTap});

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: IconTile(icon: icon, size: 44),
    title: Text(title),
    subtitle: Text(subtitle),
    trailing: const Icon(Icons.chevron_right),
    onTap: onTap,
  );
}
