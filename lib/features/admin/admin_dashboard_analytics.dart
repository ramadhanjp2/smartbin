part of 'admin_dashboard_screen.dart';

class _FleetOverview extends StatelessWidget {
  const _FleetOverview({required this.machines});
  final List<Machine> machines;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final online = machines.where((machine) => machine.status != MachineStatus.offline).length;
    final busy = machines.where((machine) => machine.status == MachineStatus.sibuk).length;
    final attention = machines
        .where(
          (machine) => machine.status == MachineStatus.penuh || machine.status == MachineStatus.gangguan || machine.status == MachineStatus.offline,
        )
        .length;

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [p.brandDark, p.brand]),
        boxShadow: [BoxShadow(color: p.brand.withValues(alpha: .2), blurRadius: 20, offset: const Offset(0, 8))],
      ),
      child: Stack(
        children: [
          Positioned(right: -30, top: -45, child: Icon(Icons.sensors, size: 170, color: Colors.white.withValues(alpha: .06))),
          Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(color: Colors.white.withValues(alpha: .14), borderRadius: BorderRadius.circular(14)),
                      child: const Icon(Icons.admin_panel_settings_outlined, color: Colors.white),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'PANEL OPERASIONAL',
                            style: context.text.labelSmall?.copyWith(color: Colors.white.withValues(alpha: .75), letterSpacing: 1),
                          ),
                          Text('Ringkasan Mesin', style: context.text.titleMedium?.copyWith(color: Colors.white)),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(color: Colors.white.withValues(alpha: .14), borderRadius: BorderRadius.circular(999)),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.circle, size: 8, color: attention == 0 ? const Color(0xFF9BE7A9) : const Color(0xFFFFC078)),
                          const SizedBox(width: 6),
                          Text(attention == 0 ? 'Normal' : '$attention perhatian', style: context.text.labelSmall?.copyWith(color: Colors.white)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 22),
                Row(
                  children: [
                    _FleetMetric(label: 'Online', value: '$online/${machines.length}', icon: Icons.cloud_done_outlined),
                    _FleetMetric(label: 'Digunakan', value: '$busy', icon: Icons.sync),
                    _FleetMetric(label: 'Perhatian', value: '$attention', icon: Icons.warning_amber_rounded),
                  ],
                ),
                if (machines.isEmpty) ...[
                  const SizedBox(height: 12),
                  Text('Belum ada mesin terdaftar.', style: context.text.bodySmall?.copyWith(color: Colors.white.withValues(alpha: .8))),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FleetMetric extends StatelessWidget {
  const _FleetMetric({required this.label, required this.value, required this.icon});
  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Expanded(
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
}

class _WeeklyWeightCard extends StatelessWidget {
  const _WeeklyWeightCard({required this.state, required this.onRetry});
  final AsyncValue<List<DailyWeight>> state;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final weights = state.value;
    final total = weights?.fold<double>(0, (sum, day) => sum + day.weightKg);
    return SectionCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionHeader(
            title: 'Tren Setoran',
            icon: Icons.show_chart,
            trailing: total == null
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('${total.toStringAsFixed(1)} kg', style: context.text.titleSmall?.copyWith(color: p.textPrimary)),
                      Text('7 hari terakhir', style: context.text.labelSmall?.copyWith(color: p.textMuted)),
                    ],
                  ),
          ),
          const SizedBox(height: 12),
          switch (state) {
            AsyncValue(:final value?) when value.isNotEmpty => _WeeklyWeightChart(weights: value),
            AsyncValue(:final error?) => ErrorView(error: error, onRetry: onRetry),
            AsyncValue(hasValue: true) => Text(
              'Belum ada data setoran untuk ditampilkan.',
              textAlign: TextAlign.center,
              style: context.text.bodySmall?.copyWith(color: p.textMuted),
            ),
            _ => const SizedBox(height: 144, child: Center(child: CircularProgressIndicator())),
          },
        ],
      ),
    );
  }
}

class _WeeklyWeightChart extends StatelessWidget {
  const _WeeklyWeightChart({required this.weights});
  final List<DailyWeight> weights;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final sorted = [...weights]..sort((a, b) => a.date.compareTo(b.date));
    final visible = sorted.length > 7 ? sorted.sublist(sorted.length - 7) : sorted;
    final values = [for (final day in visible) day.weightKg];
    final total = values.fold<double>(0, (sum, value) => sum + value);
    return Semantics(
      label: 'Grafik berat setoran tujuh hari, total ${total.toStringAsFixed(1)} kilogram',
      child: Column(
        children: [
          ExcludeSemantics(
            child: SizedBox(
              height: 132,
              child: CustomPaint(
                painter: _WeightChartPainter(values: values, lineColor: p.brand, gridColor: p.border),
                child: const SizedBox.expand(),
              ),
            ),
          ),
          Row(
            children: [
              for (final day in visible)
                Expanded(
                  child: Text(
                    DateFormat('E', 'id_ID').format(day.date),
                    textAlign: TextAlign.center,
                    style: context.text.labelSmall?.copyWith(color: p.textMuted),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _WeightChartPainter extends CustomPainter {
  const _WeightChartPainter({required this.values, required this.lineColor, required this.gridColor});
  final List<double> values;
  final Color lineColor;
  final Color gridColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || size.isEmpty) return;

    const horizontalInset = 7.0;
    const topInset = 10.0;
    const bottomInset = 10.0;
    final left = horizontalInset;
    final right = size.width - horizontalInset;
    final top = topInset;
    final bottom = size.height - bottomInset;
    final height = bottom - top;
    final maxValue = values.fold<double>(0, (max, value) => value > max ? value : max);
    final scale = maxValue == 0 ? 1.0 : maxValue * 1.15;

    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: .6)
      ..strokeWidth = 1;
    for (var index = 0; index < 4; index++) {
      final y = top + height * index / 3;
      canvas.drawLine(Offset(left, y), Offset(right, y), gridPaint);
    }

    final points = [
      for (var index = 0; index < values.length; index++)
        Offset(
          values.length == 1 ? (left + right) / 2 : left + (right - left) * index / (values.length - 1),
          bottom - height * values[index].clamp(0.0, scale).toDouble() / scale,
        ),
    ];
    final linePath = Path()..moveTo(points.first.dx, points.first.dy);
    for (final point in points.skip(1)) {
      linePath.lineTo(point.dx, point.dy);
    }
    final areaPath = Path.from(linePath)
      ..lineTo(points.last.dx, bottom)
      ..lineTo(points.first.dx, bottom)
      ..close();
    canvas.drawPath(
      areaPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [lineColor.withValues(alpha: .24), lineColor.withValues(alpha: .01)],
        ).createShader(Rect.fromLTRB(left, top, right, bottom)),
    );
    canvas.drawPath(
      linePath,
      Paint()
        ..color = lineColor
        ..strokeWidth = 2.8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke,
    );
    final dotPaint = Paint()..color = lineColor;
    final centerPaint = Paint()..color = Colors.white;
    for (final point in points) {
      canvas.drawCircle(point, 4.5, dotPaint);
      canvas.drawCircle(point, 2, centerPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _WeightChartPainter oldDelegate) =>
      oldDelegate.values != values || oldDelegate.lineColor != lineColor || oldDelegate.gridColor != gridColor;
}
