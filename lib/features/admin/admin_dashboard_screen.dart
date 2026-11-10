import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' as intl;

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
    final dailyWeights = ref.watch(adminDailyWeightsProvider);
    final machinesNeedingReset = switch (machines) {
      AsyncValue(:final value?) => value.where((machine) => machine.status == MachineStatus.gangguan).toList(),
      _ => const <Machine>[],
    };

    return Scaffold(
      appBar: SmartbinAppBar(
        title: 'Dashboard Admin',
        actions: [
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
          ref.invalidate(adminDailyWeightsProvider);
          try {
            await Future.wait([ref.read(machinesProvider.future), ref.read(adminDailyWeightsProvider.future)]);
          } on Exception {
            if (mounted) {
              ScaffoldMessenger.of(this.context)
                  .showSnackBar(const SnackBar(content: Text('Gagal memperbarui dashboard. Periksa koneksi dan coba lagi.')));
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
            if (machinesNeedingReset.isNotEmpty) ...[
              for (final machine in machinesNeedingReset) ...[_Controls(machine: machine), const SizedBox(height: 12)],
            ],
            _WeeklyDepositCard(state: dailyWeights, onRetry: () => ref.invalidate(adminDailyWeightsProvider)),
            const SizedBox(height: 12),
            const _RatesConfig(),
          ],
        ),
      ),
    );
  }
}
