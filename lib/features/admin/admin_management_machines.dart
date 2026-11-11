part of 'admin_management_screen.dart';

class _MachineManagement extends ConsumerWidget {
  const _MachineManagement({required this.machines});
  final List<Machine> machines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (machines.isEmpty)
          const SectionCard(child: Text('Mesin belum tersedia pada database. Setelah backend dijalankan ulang, mesin utama akan dibuat otomatis.')),
        for (final machine in machines) ...[
          SectionCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    IconTile(icon: Icons.delete_sweep_outlined, size: 48),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            machine.name,
                            style: context.text.titleMedium?.copyWith(color: p.textPrimary, fontWeight: FontWeight.w800),
                          ),
                          Text(
                            machine.location.isEmpty ? 'Lokasi belum diatur' : machine.location,
                            style: context.text.bodySmall?.copyWith(color: p.textMuted),
                          ),
                        ],
                      ),
                    ),
                    StatusPill(label: machine.status.label, tone: _adminMachineTone(machine.status), dot: true),
                  ],
                ),
                const SizedBox(height: 16),
                Text('Heartbeat perangkat', style: context.text.labelLarge?.copyWith(color: p.textSecondary)),
                const SizedBox(height: 8),
                if (machine.devices.isEmpty) Text('Perangkat ESP belum terdaftar.', style: context.text.bodySmall?.copyWith(color: p.textMuted)),
                for (final device in machine.devices)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      children: [
                        Icon(
                          device.online ? Icons.check_circle_outline : Icons.cloud_off_outlined,
                          size: 18,
                          color: device.online ? p.success : p.error,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(device.label, style: context.text.labelMedium?.copyWith(color: p.textSecondary)),
                        ),
                        Text(
                          device.lastSeen == null ? 'Belum ada heartbeat' : Fmt.ago(device.lastSeen!, DateTime.now()),
                          style: context.text.labelSmall?.copyWith(color: p.textMuted),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 8),
                Text('Kapasitas kompartemen', style: context.text.labelLarge?.copyWith(color: p.textSecondary)),
                const SizedBox(height: 8),
                _MachineCapacityIndicator(label: 'Organik', fill: machine.organicFill, cmLeft: machine.organicCmLeft),
                _MachineCapacityIndicator(label: 'Anorganik', fill: machine.inorganicFill, cmLeft: machine.inorganicCmLeft),
                _MachineCapacityIndicator(label: 'Residu', fill: machine.residuFill, cmLeft: machine.residuCmLeft),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () => _configure(context, ref, machine),
                  icon: const Icon(Icons.tune),
                  label: const Text('Konfigurasi mesin'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Future<void> _configure(BuildContext context, WidgetRef ref, Machine? machine) async {
    if (machine == null) return;
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => _MachineConfigDialog(
        machine: machine,
        interval: ref.read(sharedPrefsProvider).getString('machine_telemetry_interval_${machine.id}') ?? '60',
      ),
    );
    if (result == null || !context.mounted) return;
    try {
      await ref.read(repositoryProvider).configureMachine(machine.id, name: result['name']!.trim(), location: result['location']!.trim());
      await ref.read(sharedPrefsProvider).setString('machine_telemetry_interval_${machine.id}', result['interval']!);
      ref.invalidate(machinesProvider);
      if (context.mounted) showSnack(context, 'Konfigurasi mesin tersimpan ke database');
    } catch (e) {
      if (context.mounted) showSnack(context, errorText(e));
    }
  }
}

PillTone _adminMachineTone(MachineStatus status) => switch (status) {
  MachineStatus.idle || MachineStatus.siap => PillTone.success,
  MachineStatus.sibuk => PillTone.brand,
  MachineStatus.penuh => PillTone.warning,
  MachineStatus.gangguan || MachineStatus.offline => PillTone.error,
};

class _MachineCapacityIndicator extends StatelessWidget {
  const _MachineCapacityIndicator({required this.label, required this.fill, required this.cmLeft});

  final String label;
  final int fill;
  final int cmLeft;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final value = fill.clamp(0, 100);
    final color = value >= 90
        ? p.error
        : value >= 75
        ? p.warning
        : p.success;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(label, style: context.text.bodySmall?.copyWith(color: p.textSecondary)),
              ),
              Text(
                '$value% terisi',
                style: context.text.labelSmall?.copyWith(color: p.textPrimary, fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 8),
              Text(cmLeft > 0 ? 'Sisa $cmLeft cm' : '— cm', style: context.text.labelSmall?.copyWith(color: p.textMuted)),
            ],
          ),
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(value: value / 100, minHeight: 7, color: color, backgroundColor: color.withValues(alpha: .14)),
          ),
        ],
      ),
    );
  }
}

class _MachineConfigDialog extends StatefulWidget {
  const _MachineConfigDialog({required this.machine, required this.interval});
  final Machine machine;
  final String interval;

  @override
  State<_MachineConfigDialog> createState() => _MachineConfigDialogState();
}

class _MachineConfigDialogState extends State<_MachineConfigDialog> {
  late final TextEditingController _name;
  late final TextEditingController _location;
  late final TextEditingController _interval;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.machine.name);
    _location = TextEditingController(text: widget.machine.location);
    _interval = TextEditingController(text: widget.interval);
  }

  @override
  void dispose() {
    _name.dispose();
    _location.dispose();
    _interval.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Konfigurasi mesin'),
    content: SizedBox(
      width: 360,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _name,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: 'Nama mesin', alignLabelWithHint: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _location,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: 'Lokasi', alignLabelWithHint: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _interval,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Interval telemetry (detik)', alignLabelWithHint: true),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Batal')),
      FilledButton(
        onPressed: () => Navigator.of(context).pop({
          'name': _name.text.trim(),
          'location': _location.text.trim(),
          'interval': _interval.text.trim().isEmpty ? '60' : _interval.text.trim(),
        }),
        child: const Text('Simpan'),
      ),
    ],
  );
}
