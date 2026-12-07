part of 'admin_management_screen.dart';

/// Riwayat setoran seluruh pengguna (admin): total, filter di sisi server, ekspor CSV sesuai filter,
/// dan tarik-ke-bawah untuk memuat ulang.
class _HistoryAll extends ConsumerStatefulWidget {
  const _HistoryAll();

  @override
  ConsumerState<_HistoryAll> createState() => _HistoryAllState();
}

enum _Period { all, today, week, month, custom }

class _HistoryAllState extends ConsumerState<_HistoryAll> {
  final _search = TextEditingController();
  Timer? _debounce;
  _Period _period = _Period.all;
  bool _exporting = false;
  bool _selecting = false;
  bool _deleting = false;
  final _selected = <String>{};

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  AdminHistoryFilter get _filter => ref.read(adminHistoryFilterProvider);

  void _setSelecting(bool value) => setState(() {
    _selecting = value;
    if (!value) _selected.clear();
  });

  void _toggle(String id) => setState(() {
    if (!_selected.remove(id)) _selected.add(id);
  });

  /// Dialog konfirmasi hapus. Hapus semua wajib mengetik HAPUS. Mengembalikan pilihan `reversePoints`, atau null bila batal.
  Future<bool?> _confirmDelete({required int count, required bool all}) async {
    var reverse = false;
    var typed = '';
    final filtered = _filter.isActive;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final canDelete = !all || typed.trim().toUpperCase() == 'HAPUS';
          return AlertDialog(
            title: Text(all ? 'Hapus semua riwayat?' : 'Hapus $count setoran?'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    all
                        ? '${Fmt.points(count)} setoran ${filtered ? 'sesuai filter saat ini' : 'dari seluruh riwayat'} akan dihapus permanen beserta fotonya. Tindakan ini tidak dapat dibatalkan.'
                        : '$count setoran terpilih akan dihapus permanen beserta fotonya. Tindakan ini tidak dapat dibatalkan.',
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Tarik poin dari saldo pengguna'),
                    subtitle: Text(
                      reverse ? 'Saldo pengguna berkurang sesuai setoran yang dihapus.' : 'Saldo pengguna tetap, hanya riwayat yang dihapus.',
                    ),
                    value: reverse,
                    onChanged: (value) => setLocal(() => reverse = value),
                  ),
                  if (all)
                    TextField(
                      onChanged: (value) => setLocal(() => typed = value),
                      decoration: const InputDecoration(labelText: 'Ketik HAPUS untuk melanjutkan'),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: ctx.palette.error),
                onPressed: canDelete ? () => Navigator.pop(ctx, true) : null,
                child: const Text('Hapus'),
              ),
            ],
          );
        },
      ),
    );
    return ok == true ? reverse : null;
  }

  Future<void> _delete({required bool all, required int count, required List<String> loadedIds}) async {
    if (_deleting || count == 0) return;
    final reverse = await _confirmDelete(count: count, all: all);
    if (reverse == null || !mounted) return;
    setState(() => _deleting = true);
    try {
      final ids = all ? null : loadedIds.where(_selected.contains).toList();
      final deleted = await ref.read(repositoryProvider).deleteAdminHistory(ids: ids, all: all, reversePoints: reverse, filter: _filter);
      if (!mounted) return;
      _setSelecting(false);
      ref.invalidate(adminDailyWeightsProvider);
      showSnack(context, '${Fmt.points(deleted)} setoran dihapus');
      await ref.read(adminHistoryProvider.notifier).refresh();
    } catch (error) {
      if (mounted) showSnack(context, 'Gagal menghapus: ${errorText(error)}');
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  void _setFilter(AdminHistoryFilter filter) => ref.read(adminHistoryFilterProvider.notifier).set(filter);

  void _onSearchChanged(String value) {
    setState(() {}); // tombol hapus di kolom pencarian
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (mounted) _setFilter(_filter.copyWith(query: value.trim()));
    });
  }

  /// Hari kalender WIB (y/m/d) -> awal hari sebagai waktu absolut.
  static DateTime _wibStart(DateTime day) => DateTime.utc(day.year, day.month, day.day).subtract(const Duration(hours: 7));

  void _applyPeriod(_Period period, {DateTimeRange? custom}) {
    final today = Fmt.dateOnlyWib(DateTime.now());
    DateTime? from;
    DateTime? to;
    switch (period) {
      case _Period.all:
        break;
      case _Period.today:
        from = _wibStart(today);
      case _Period.week:
        from = _wibStart(today.subtract(const Duration(days: 6)));
      case _Period.month:
        from = _wibStart(today.subtract(const Duration(days: 29)));
      case _Period.custom:
        final range = custom!;
        from = _wibStart(range.start);
        to = _wibStart(DateTime(range.end.year, range.end.month, range.end.day + 1)).subtract(const Duration(milliseconds: 1));
    }
    setState(() => _period = period);
    _setFilter(
      from == null
          ? _filter.copyWith(clearRange: true)
          : AdminHistoryFilter(type: _filter.type, machineId: _filter.machineId, from: from, to: to, query: _filter.query),
    );
  }

  Future<void> _pickRange() async {
    final today = Fmt.dateOnlyWib(DateTime.now());
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(today.year - 2),
      lastDate: today,
      locale: const Locale('id', 'ID'),
      helpText: 'Pilih rentang tanggal',
    );
    if (picked != null) _applyPeriod(_Period.custom, custom: picked);
  }

  Future<void> _pickMachine(List<Machine> machines) async {
    final selected = _filter.machineId;
    final result = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: const Icon(Icons.all_inclusive),
              title: const Text('Semua mesin'),
              trailing: selected == null ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(ctx, ''),
            ),
            for (final machine in machines)
              ListTile(
                leading: const Icon(Icons.precision_manufacturing_outlined),
                title: Text(machine.name),
                subtitle: machine.location.isEmpty ? null : Text(machine.location),
                trailing: selected == machine.id ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(ctx, machine.id),
              ),
          ],
        ),
      ),
    );
    if (result == null) return;
    _setFilter(result.isEmpty ? _filter.copyWith(clearMachine: true) : _filter.copyWith(machineId: result));
  }

  void _resetFilters() {
    _debounce?.cancel();
    _search.clear();
    setState(() => _period = _Period.all);
    ref.read(adminHistoryFilterProvider.notifier).clear();
  }

  Future<void> _export() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final rows = await fetchAllAdminHistory(ref.read(repositoryProvider), _filter);
      if (rows.isEmpty) {
        if (mounted) showSnack(context, 'Tidak ada data untuk diekspor.');
        return;
      }
      await _shareCsv(rows);
      if (mounted) showSnack(context, 'CSV siap diekspor (${rows.length} baris)');
    } catch (error) {
      if (mounted) showSnack(context, 'CSV gagal diekspor: ${errorText(error)}');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// Sel yang diawali = + - @ dapat dibaca spreadsheet sebagai rumus; diberi apostrof agar tetap teks.
  static String _csv(Object value) {
    var text = value.toString();
    if (text.isNotEmpty && '=+-@\t\r'.contains(text[0])) text = "'$text";
    return '"${text.replaceAll('"', '""')}"';
  }

  Future<void> _shareCsv(List<AdminHistoryRecord> rows) async {
    const header = 'ID Transaksi,Nama Pengguna,Mesin,Jenis,Berat kg,Poin,Waktu';
    final data = rows.map((h) => [h.id, h.userName, h.machine, h.type, h.weightKg, h.points, Fmt.dateTime(h.time)].map(_csv).join(',')).join('\n');
    final directory = await getTemporaryDirectory();
    final file = File('${directory.path}/smartbin_history_${DateFormat('yyyyMMdd_HHmmss').format(Fmt.nowWib())}.csv');
    await file.writeAsString('﻿$header\n$data', flush: true);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'text/csv')],
        text: 'Data history SmartBIN',
      ),
    );
  }

  String _periodLabel(AdminHistoryFilter filter) => switch (_period) {
    _Period.all => 'Semua waktu',
    _Period.today => 'Hari ini',
    _Period.week => '7 hari terakhir',
    _Period.month => '30 hari terakhir',
    _Period.custom => filter.from == null || filter.to == null ? 'Kustom' : '${Fmt.date(filter.from!)} – ${Fmt.date(filter.to!)}',
  };

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final filter = ref.watch(adminHistoryFilterProvider);
    final history = ref.watch(adminHistoryProvider);
    final machines = ref.watch(machinesProvider).value ?? const <Machine>[];
    final state = history.value;
    final reloading = history.isLoading && state != null;
    final now = DateTime.now();
    ref.listen(adminHistoryFilterProvider, (_, _) {
      if (_selected.isNotEmpty) setState(_selected.clear);
    });

    return RefreshIndicator(
      color: p.brand,
      onRefresh: () async {
        ref.invalidate(machinesProvider);
        try {
          await ref.read(adminHistoryProvider.notifier).refresh();
        } catch (_) {
          // Galat ditampilkan oleh ErrorView; indikator cukup berhenti.
        }
      },
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
        children: [
          _TotalsCard(summary: state?.summary, filtered: filter.isActive, loading: state == null && history.isLoading),
          const SizedBox(height: 14),
          TextField(
            controller: _search,
            onChanged: _onSearchChanged,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: 'Cari pengguna, mesin, atau ID transaksi',
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Hapus pencarian',
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        _search.clear();
                        _onSearchChanged('');
                      },
                    ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            runSpacing: 4,
            children: [
              _FilterChoice(
                label: 'Semua',
                icon: Icons.done_all,
                selected: filter.type == null,
                onTap: () => _setFilter(filter.copyWith(clearType: true)),
              ),
              for (final type in WasteType.values)
                _FilterChoice(
                  label: type.label,
                  icon: switch (type) {
                    WasteType.organik => Icons.eco_outlined,
                    WasteType.anorganik => Icons.recycling,
                    WasteType.residu => Icons.delete_outline,
                  },
                  selected: filter.type == type,
                  onTap: () => _setFilter(filter.copyWith(type: type)),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              PopupMenuButton<_Period>(
                tooltip: 'Pilih periode',
                onSelected: (period) => period == _Period.custom ? _pickRange() : _applyPeriod(period),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: _Period.all, child: Text('Semua waktu')),
                  PopupMenuItem(value: _Period.today, child: Text('Hari ini')),
                  PopupMenuItem(value: _Period.week, child: Text('7 hari terakhir')),
                  PopupMenuItem(value: _Period.month, child: Text('30 hari terakhir')),
                  PopupMenuItem(value: _Period.custom, child: Text('Pilih tanggal…')),
                ],
                child: _FilterButton(icon: Icons.calendar_month_outlined, label: _periodLabel(filter), active: _period != _Period.all),
              ),
              if (machines.length > 1 || filter.machineId != null)
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () => _pickMachine(machines),
                  child: _FilterButton(
                    icon: Icons.precision_manufacturing_outlined,
                    label: filter.machineId == null
                        ? 'Semua mesin'
                        : machines.where((m) => m.id == filter.machineId).map((m) => m.name).firstOrNull ?? 'Mesin dipilih',
                    active: filter.machineId != null,
                  ),
                ),
              if (filter.isActive)
                ActionChip(
                  avatar: Icon(Icons.filter_alt_off_outlined, size: 16, color: p.warning),
                  label: const Text('Reset filter'),
                  onPressed: _resetFilters,
                  backgroundColor: p.warningSoft,
                  side: BorderSide.none,
                  shape: const StadiumBorder(),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  state == null
                      ? ' '
                      : 'Menampilkan ${state.items.length} dari ${Fmt.points(state.summary.count > state.items.length ? state.summary.count : state.items.length)} setoran',
                  style: context.text.labelMedium?.copyWith(color: p.textMuted),
                ),
              ),
              IconButton(
                tooltip: _selecting ? 'Selesai memilih' : 'Pilih untuk dihapus',
                isSelected: _selecting,
                onPressed: state == null || state.items.isEmpty || _deleting ? null : () => _setSelecting(!_selecting),
                icon: const Icon(Icons.checklist_rtl),
                selectedIcon: const Icon(Icons.close),
              ),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
                onPressed: _exporting || state == null || state.items.isEmpty ? null : _export,
                icon: _exporting
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.download_outlined, size: 18),
                label: Text(_exporting ? 'Menyiapkan…' : 'Ekspor CSV'),
              ),
            ],
          ),
          if (_selecting && state != null) _selectionBar(context, state),
          const SizedBox(height: 6),
          // Indikator tak-tentu hanya dipasang saat memuat ulang (animasinya tidak pernah berhenti).
          SizedBox(
            height: 3,
            child: reloading ? ClipRRect(borderRadius: BorderRadius.circular(99), child: const LinearProgressIndicator(minHeight: 3)) : null,
          ),
          const SizedBox(height: 8),
          switch (history) {
            AsyncValue(:final value?) => _list(context, value, now),
            AsyncValue(:final error?) => ErrorView(error: error, onRetry: () => ref.invalidate(adminHistoryProvider)),
            _ => const SkeletonList(count: 5),
          },
        ],
      ),
    );
  }

  Widget _selectionBar(BuildContext context, AdminHistoryState state) {
    final p = context.palette;
    final loadedIds = [for (final item in state.items) item.id];
    final selectedCount = loadedIds.where(_selected.contains).length;
    final allLoadedSelected = loadedIds.isNotEmpty && selectedCount == loadedIds.length;
    final total = state.summary.count > loadedIds.length ? state.summary.count : loadedIds.length;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: p.cardMuted, borderRadius: BorderRadius.circular(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('$selectedCount dipilih', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
              TextButton(
                onPressed: _deleting
                    ? null
                    : () => setState(() {
                        if (allLoadedSelected) {
                          _selected.clear();
                        } else {
                          _selected.addAll(loadedIds);
                        }
                      }),
                child: Text(allLoadedSelected ? 'Batal pilih semua' : 'Pilih semua yang dimuat'),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: p.error, minimumSize: const Size(0, 40)),
                onPressed: _deleting || selectedCount == 0 ? null : () => _delete(all: false, count: selectedCount, loadedIds: loadedIds),
                icon: _deleting
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.delete_outline, size: 18),
                label: Text('Hapus terpilih ($selectedCount)'),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: p.error,
                  minimumSize: const Size(0, 40),
                  side: BorderSide(color: p.error),
                ),
                onPressed: _deleting || total == 0 ? null : () => _delete(all: true, count: total, loadedIds: loadedIds),
                icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                label: Text('Hapus semua (${Fmt.points(total)})'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _list(BuildContext context, AdminHistoryState state, DateTime now) {
    final p = context.palette;
    if (state.items.isEmpty) {
      return EmptyView(
        icon: Icons.receipt_long_outlined,
        title: 'Tidak ada setoran',
        message: ref.read(adminHistoryFilterProvider).isActive
            ? 'Tidak ada setoran yang cocok dengan filter ini. Coba ubah atau reset filter.'
            : 'Belum ada riwayat setoran.',
      );
    }
    final groups = <String, List<AdminHistoryRecord>>{};
    for (final item in state.items) {
      groups.putIfAbsent(Fmt.dayHeader(item.time, now), () => []).add(item);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final entry in groups.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    entry.key,
                    style: context.text.titleSmall?.copyWith(color: p.textSecondary, fontWeight: FontWeight.w800),
                  ),
                ),
                Text('${entry.value.length} setoran', style: context.text.labelSmall?.copyWith(color: p.textMuted)),
              ],
            ),
          ),
          for (final item in entry.value)
            _HistoryTile(
              item: item,
              selecting: _selecting,
              selected: _selected.contains(item.id),
              onToggle: () => _toggle(item.id),
              onLongPress: () {
                if (_selecting) return;
                _setSelecting(true);
                _toggle(item.id);
              },
            ),
        ],
        if (state.loadMoreError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              errorText(state.loadMoreError!),
              textAlign: TextAlign.center,
              style: context.text.labelMedium?.copyWith(color: p.error),
            ),
          ),
        if (state.hasMore)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: TextButton.icon(
              onPressed: state.loadingMore ? null : () => ref.read(adminHistoryProvider.notifier).loadMore(),
              icon: state.loadingMore
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.expand_more),
              label: Text(state.loadMoreError != null ? 'Coba Lagi' : 'Muat Lebih Banyak'),
            ),
          ),
      ],
    );
  }
}

class _TotalsCard extends StatelessWidget {
  const _TotalsCard({required this.summary, required this.filtered, required this.loading});
  final AdminHistorySummary? summary;
  final bool filtered;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final s = summary;
    Widget metric(String label, String value, IconData icon) => Expanded(
      child: Row(
        children: [
          Icon(icon, size: 18, color: Colors.white.withValues(alpha: .8)),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  style: context.text.titleMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w800),
                ),
                Text(label, style: context.text.labelSmall?.copyWith(color: Colors.white.withValues(alpha: .72))),
              ],
            ),
          ),
        ],
      ),
    );

    return Semantics(
      container: true,
      label: s == null ? 'Total setoran sedang dimuat' : 'Total setoran ${s.count}, ${s.weightKg} kilogram, ${s.points} poin',
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(26),
          gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [p.brandDark, p.brand]),
          boxShadow: [BoxShadow(color: p.brand.withValues(alpha: .2), blurRadius: 20, offset: const Offset(0, 8))],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              filtered ? 'TOTAL SETORAN · SESUAI FILTER' : 'TOTAL SETORAN · SEMUA RIWAYAT',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.text.labelSmall?.copyWith(color: Colors.white.withValues(alpha: .75), letterSpacing: .6),
            ),
            const SizedBox(height: 6),
            if (loading || s == null)
              const SizedBox(
                height: 44,
                child: Align(alignment: Alignment.centerLeft, child: Skeleton(width: 110, height: 30)),
              )
            else
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    Fmt.points(s.count),
                    style: context.text.displaySmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(width: 8),
                  Text('setoran', style: context.text.titleMedium?.copyWith(color: Colors.white.withValues(alpha: .8))),
                ],
              ),
            const SizedBox(height: 14),
            Row(
              children: [
                metric('Total berat', s == null ? '–' : '${s.weightKg.toStringAsFixed(2)} kg', Icons.scale_outlined),
                metric('Total poin', s == null ? '–' : Fmt.points(s.points), Icons.stars_outlined),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _FilterChoice extends StatelessWidget {
  const _FilterChoice({required this.label, required this.icon, required this.selected, required this.onTap});
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        avatar: Icon(icon, size: 16, color: p.textPrimary),
        label: Text(label),
        selected: selected,
        showCheckmark: false,
        onSelected: (_) => onTap(),
        selectedColor: p.accentSoft,
        backgroundColor: p.card,
        side: BorderSide(color: selected ? p.brand : p.border),
        shape: const StadiumBorder(),
      ),
    );
  }
}

class _FilterButton extends StatelessWidget {
  const _FilterButton({required this.icon, required this.label, required this.active});
  final IconData icon;
  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: active ? p.accentSoft : p.cardMuted,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: active ? p.brand : Colors.transparent),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: p.textPrimary),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: context.text.labelMedium?.copyWith(color: p.textPrimary),
            ),
          ),
          const SizedBox(width: 2),
          Icon(Icons.arrow_drop_down, size: 18, color: p.textMuted),
        ],
      ),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.item, this.selecting = false, this.selected = false, this.onToggle, this.onLongPress});
  final AdminHistoryRecord item;
  final bool selecting;
  final bool selected;
  final VoidCallback? onToggle;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final icon = switch (item.type) {
      'Organik' => Icons.compost,
      'Residu' => Icons.delete_outline,
      _ => Icons.recycling,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: selecting ? onToggle : null,
        onLongPress: onLongPress,
        child: SectionCard(
          padding: const EdgeInsets.all(14),
          radius: 20,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (selecting)
                Padding(
                  padding: const EdgeInsets.only(right: 8, top: 4),
                  child: Checkbox(value: selected, onChanged: (_) => onToggle?.call()),
                ),
              CircleAvatar(
                backgroundColor: p.accentSoft,
                child: Icon(icon, color: p.brand),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            item.userName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _InfoChip(label: item.type, color: p.brand),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${item.machine} · ${Fmt.time(item.time)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text.bodySmall?.copyWith(color: p.textMuted),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _InfoChip(label: '${item.weightKg} kg', color: p.textSecondary),
                        _InfoChip(label: '${item.points} poin', color: p.success),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
