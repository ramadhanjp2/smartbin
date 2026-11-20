import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/format/formatters.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/common.dart';
import '../../data/models.dart';
import '../../state/providers.dart';

part 'admin_management_summary.dart';
part 'admin_management_users.dart';
part 'admin_management_machines.dart';
part 'admin_management_history.dart';

class AdminManagementScreen extends ConsumerStatefulWidget {
  const AdminManagementScreen({super.key, this.initialTab = 0});
  final int initialTab;

  @override
  ConsumerState<AdminManagementScreen> createState() => _AdminManagementScreenState();
}

class _AdminManagementScreenState extends ConsumerState<AdminManagementScreen> {
  late int _tab;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab;
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final machines = ref.watch(machinesProvider);
    final users = ref.watch(adminUsersProvider);
    final appBar = SmartbinAppBar(title: 'Manajemen Admin', showBack: true, onBack: () => context.go('/admin'));
    if (_tab == 3) return Scaffold(appBar: appBar, body: const _HistoryAll());
    return Scaffold(
      appBar: appBar,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        children: [
          const SizedBox(height: 4),
          switch (_tab) {
            0 => _Summary(machines: machines.value ?? const []),
            1 => switch (users) {
              AsyncValue(:final value?) => _Users(users: value, loading: false, search: _search),
              AsyncValue(:final error?) => _Users(users: const [], loading: false, error: error, search: _search),
              _ => _Users(users: const [], loading: true, search: _search),
            },
            _ => _MachineManagement(machines: machines.value ?? const []),
          },
        ],
      ),
    );
  }
}
