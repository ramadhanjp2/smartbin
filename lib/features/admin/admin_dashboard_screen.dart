import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' as intl;

import '../../core/format/formatters.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/common.dart';
import '../../data/models.dart';
import '../../state/providers.dart';

part 'admin_dashboard_analytics.dart';
part 'admin_dashboard_controls.dart';

/// Dashboard admin: ringkasan operasional, tren setoran, dan nilai poin.
/// Peran admin juga diperiksa di server pada setiap endpoint `/admin/*`.
class AdminDashboardScreen extends ConsumerStatefulWidget {
  const AdminDashboardScreen({super.key});

  @override
  ConsumerState<AdminDashboardScreen> createState() => _AdminDashboardScreenState();
}

class _AdminDashboardScreenState extends ConsumerState<AdminDashboardScreen> {
  String? _selectedMachineId;
  int _trendDays = 7;

  Future<void> _logout() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Keluar dari mode admin?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Keluar')),
        ],
      ),
    );
    if (ok == true) await ref.read(authProvider.notifier).logout();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final machines = ref.watch(machinesProvider);
    final dailyWeights = ref.watch(adminDailyWeightsProvider(_trendDays));
    return Scaffold(
      appBar: SmartbinAppBar(
        title: 'Dashboard Admin',
        actions: [
          IconButton(
            tooltip: 'Profil admin',
            onPressed: () => context.go('/admin/profile'),
            icon: Icon(Icons.account_circle_outlined, color: p.textPrimary),
          ),
          IconButton(
            tooltip: 'Keluar',
            onPressed: _logout,
            icon: Icon(Icons.logout, color: p.textPrimary),
          ),
        ],
      ),
      body: RefreshIndicator(
        color: p.brand,
        onRefresh: () async {
          ref.invalidate(machinesProvider);
          ref.invalidate(ratesProvider);
          ref.invalidate(adminDailyWeightsProvider(_trendDays));
          try {
            await Future.wait([ref.read(machinesProvider.future), ref.read(adminDailyWeightsProvider(_trendDays).future)]);
          } on Exception {
            if (mounted) {
              ScaffoldMessenger.of(this.context)
                  .showSnackBar(const SnackBar(content: Text('Dashboard gagal diperbarui. Periksa status server atau coba lagi.')));
            }
          }
        },
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          children: [
            switch (machines) {
              AsyncValue(:final value?) => Column(
                children: [
                  _FleetOverview(machines: value),
                  if (value.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _MachineInsights(machines: value, selectedId: _selectedMachineId, onSelected: (id) => setState(() => _selectedMachineId = id)),
                  ],
                ],
              ),
              AsyncValue(:final error?) => ErrorView(error: error, onRetry: () => ref.invalidate(machinesProvider)),
              _ => const SkeletonCard(height: 150),
            },
            const SizedBox(height: 20),
            if (machines case AsyncValue(:final value?) when value.isNotEmpty) ...[
              for (final machine in value) ...[_Controls(machine: machine), const SizedBox(height: 12)],
            ],
            _DepositTrendCard(
              state: dailyWeights,
              days: _trendDays,
              onDaysChanged: (days) => setState(() => _trendDays = days),
              onRetry: () => ref.invalidate(adminDailyWeightsProvider(_trendDays)),
            ),
            const SizedBox(height: 12),
            const _RatesConfig(),
          ],
        ),
      ),
    );
  }
}
