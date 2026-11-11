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

class _MachineInsights extends StatelessWidget {
  const _MachineInsights({required this.machines, required this.selectedId, required this.onSelected});
  final List<Machine> machines;
  final String? selectedId;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final machine = machines.firstWhere((item) => item.id == selectedId, orElse: () => machines.first);
    return SectionCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionHeader(title: 'Kapasitas Kompartemen', icon: Icons.donut_large_outlined),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final item in machines)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(item.name.replaceFirst('SmartBIN ', '')),
                      selected: item.id == machine.id,
                      showCheckmark: false,
                      onSelected: (_) => onSelected(item.id),
                      selectedColor: p.accentSoft,
                      backgroundColor: p.card,
                      side: BorderSide(color: p.border),
                      shape: const StadiumBorder(),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              _CompartmentGauge(label: 'Organik', value: machine.organicFill, cmLeft: machine.organicCmLeft),
              _CompartmentGauge(label: 'Anorganik', value: machine.inorganicFill, cmLeft: machine.inorganicCmLeft),
              _CompartmentGauge(label: 'Residu', value: machine.residuFill, cmLeft: machine.residuCmLeft),
            ],
          ),
          if (machine.devices.isNotEmpty) ...[
            const SizedBox(height: 16),
            Divider(color: p.border.withValues(alpha: .7), height: 1),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final device in machine.devices)
                  Container(
                    constraints: const BoxConstraints(minWidth: 140),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(color: p.cardMuted, borderRadius: BorderRadius.circular(14)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        StatusPill(
                          label: '${device.label} · ${device.online ? device.state : 'Offline'}',
                          tone: device.online ? PillTone.success : PillTone.error,
                          icon: device.online ? Icons.check_circle_outline : Icons.cloud_off_outlined,
                        ),
                        const SizedBox(height: 5),
                        Text(
                          device.lastSeen == null ? 'Belum ada heartbeat' : 'Heartbeat ${Fmt.ago(device.lastSeen!, DateTime.now())}',
                          style: context.text.labelSmall?.copyWith(color: p.textMuted),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _CompartmentGauge extends StatelessWidget {
  const _CompartmentGauge({required this.label, required this.value, required this.cmLeft});
  final String label;
  final int value;
  final int cmLeft;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final safeValue = value.clamp(0, 100);
    final color = safeValue >= 90
        ? p.error
        : safeValue >= 75
        ? p.warning
        : p.success;
    final status = safeValue >= 90
        ? 'Penuh'
        : safeValue >= 75
        ? 'Waspada'
        : 'Aman';
    return Expanded(
      child: Semantics(
        label: '$label, $safeValue persen, $status',
        child: Column(
          children: [
            SizedBox(
              width: 76,
              height: 76,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox(
                    width: 68,
                    height: 68,
                    child: CircularProgressIndicator(
                      value: safeValue / 100,
                      strokeWidth: 7,
                      strokeCap: StrokeCap.round,
                      backgroundColor: color.withValues(alpha: .14),
                      color: color,
                    ),
                  ),
                  Text(
                    '$safeValue%',
                    style: context.text.titleSmall?.copyWith(color: p.textPrimary, fontWeight: FontWeight.w800),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.text.labelMedium?.copyWith(color: p.textSecondary),
            ),
            Text(status, style: context.text.labelSmall?.copyWith(color: color)),
            Text(cmLeft > 0 ? 'Sisa $cmLeft cm' : 'Jarak belum tersedia', style: context.text.labelSmall?.copyWith(color: p.textMuted)),
          ],
        ),
      ),
    );
  }
}

class _WeeklyDepositCard extends StatelessWidget {
  const _WeeklyDepositCard({required this.state, required this.onRetry});
  final AsyncValue<List<DailyWeight>> state;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final weights = state.value;
    final total = weights?.fold<int>(0, (sum, day) => sum + day.depositCount);
    final totalWeight = weights?.fold<double>(0, (sum, day) => sum + day.weightKg);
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
                      Text('$total setoran', style: context.text.titleSmall?.copyWith(color: p.textPrimary)),
                      Text('${totalWeight?.toStringAsFixed(1) ?? '0.0'} kg', style: context.text.labelSmall?.copyWith(color: p.textMuted)),
                      Text('7 hari terakhir', style: context.text.labelSmall?.copyWith(color: p.textMuted)),
                    ],
                  ),
          ),
          const SizedBox(height: 12),
          switch (state) {
            AsyncValue(:final value?) when value.isNotEmpty => _WeeklyDepositChart(days: value),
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

class _WeeklyDepositChart extends StatefulWidget {
  const _WeeklyDepositChart({required this.days});
  final List<DailyWeight> days;

  @override
  State<_WeeklyDepositChart> createState() => _WeeklyDepositChartState();
}

class _WeeklyDepositChartState extends State<_WeeklyDepositChart> {
  int? _selectedIndex;

  void _selectAt(double dx, double width, int count) {
    if (count < 2) {
      setState(() => _selectedIndex = 0);
      return;
    }

    const leftInset = 42.0;
    const rightInset = 12.0;
    final plotWidth = (width - leftInset - rightInset).clamp(1.0, double.infinity);
    final index = ((dx - leftInset).clamp(0.0, plotWidth) / plotWidth * (count - 1)).round();
    setState(() => _selectedIndex = index);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final sorted = [...widget.days]..sort((a, b) => a.date.compareTo(b.date));
    final visible = sorted.length > 7 ? sorted.sublist(sorted.length - 7) : sorted;
    final values = [for (final day in visible) day.depositCount.toDouble()];
    final total = values.fold<int>(0, (sum, value) => sum + value.toInt());
    final selectedIndex = (_selectedIndex ?? visible.length - 1).clamp(0, visible.length - 1).toInt();
    final selected = visible[selectedIndex];
    final selectedDate = intl.DateFormat('EEEE, d MMMM', 'id_ID').format(selected.date);

    return Semantics(
      label: 'Grafik jumlah setoran tujuh hari, total $total setoran',
      value: '$selectedDate, ${selected.depositCount} setoran',
      liveRegion: true,
      child: Column(
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              return MouseRegion(
                onHover: (event) => _selectAt(event.localPosition.dx, constraints.maxWidth, visible.length),
                child: GestureDetector(
                  key: const ValueKey('admin-deposit-trend-chart'),
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (details) => _selectAt(details.localPosition.dx, constraints.maxWidth, visible.length),
                  onPanUpdate: (details) => _selectAt(details.localPosition.dx, constraints.maxWidth, visible.length),
                  child: SizedBox(
                    height: 204,
                    width: constraints.maxWidth,
                    child: CustomPaint(
                      painter: _DepositCountChartPainter(
                        values: values,
                        dates: [for (final day in visible) day.date],
                        selectedIndex: selectedIndex,
                        lineColor: p.brand,
                        gridColor: p.border,
                        labelColor: p.textMuted,
                        textDirection: Directionality.of(context),
                      ),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 150),
            child: Container(
              key: ValueKey(selected.date),
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(color: p.cardMuted, borderRadius: BorderRadius.circular(14)),
              child: Row(
                children: [
                  Icon(Icons.touch_app_outlined, size: 18, color: p.brand),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      selectedDate,
                      key: const ValueKey('admin-deposit-trend-date'),
                      style: context.text.labelMedium?.copyWith(color: p.textSecondary),
                    ),
                  ),
                  Text(
                    '${selected.depositCount} setoran · ${selected.weightKg.toStringAsFixed(1)} kg',
                    style: context.text.titleSmall?.copyWith(color: p.textPrimary, fontWeight: FontWeight.w800),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DepositCountChartPainter extends CustomPainter {
  const _DepositCountChartPainter({
    required this.values,
    required this.dates,
    required this.selectedIndex,
    required this.lineColor,
    required this.gridColor,
    required this.labelColor,
    required this.textDirection,
  });
  final List<double> values;
  final List<DateTime> dates;
  final int selectedIndex;
  final Color lineColor, gridColor, labelColor;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || size.isEmpty) return;

    const leftInset = 42.0;
    const rightInset = 12.0;
    const topInset = 30.0;
    const bottomInset = 30.0;
    final left = leftInset;
    final right = size.width - rightInset;
    final top = topInset;
    final bottom = size.height - bottomInset;
    final height = bottom - top;
    final maxValue = values.fold<double>(0, (max, value) => value > max ? value : max);
    final scale = maxValue <= 0 ? 1.0 : maxValue * 1.15;

    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: .6)
      ..strokeWidth = 1;
    for (var index = 0; index < 4; index++) {
      final y = top + height * index / 3;
      canvas.drawLine(Offset(left, y), Offset(right, y), gridPaint);
      final tick = scale * (3 - index) / 3;
      _drawText(canvas, tick.round().toString(), Offset(0, y - 6), color: labelColor, fontSize: 10, maxWidth: leftInset - 6, align: TextAlign.right);
    }

    final points = [
      for (var index = 0; index < values.length; index++)
        Offset(
          values.length == 1 ? (left + right) / 2 : left + (right - left) * index / (values.length - 1),
          bottom - height * values[index].clamp(0.0, scale).toDouble() / scale,
        ),
    ];
    final selected = points[selectedIndex.clamp(0, points.length - 1).toInt()];
    canvas.drawLine(
      Offset(selected.dx, top),
      Offset(selected.dx, bottom),
      Paint()
        ..color = lineColor.withValues(alpha: .3)
        ..strokeWidth = 1,
    );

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
    final dotPaint = Paint()..color = lineColor.withValues(alpha: .6);
    for (var index = 0; index < points.length; index++) {
      final point = points[index];
      canvas.drawCircle(point, index == selectedIndex ? 7 : 4, dotPaint);
      canvas.drawCircle(point, index == selectedIndex ? 3.5 : 2, Paint()..color = Colors.white);
      _drawText(
        canvas,
        intl.DateFormat('E d', 'id_ID').format(dates[index]),
        Offset(point.dx - 22, bottom + 8),
        color: labelColor,
        fontSize: 9,
        maxWidth: 44,
        align: TextAlign.center,
      );
    }

    final valueText = '${values[selectedIndex].toStringAsFixed(1)} kg';
    final valuePainter = _textPainter(valueText, color: Colors.white, fontSize: 11, bold: true);
    valuePainter.layout();
    const bubbleHeight = 24.0;
    final bubbleWidth = valuePainter.width + 16;
    final bubbleLeft = (selected.dx - bubbleWidth / 2).clamp(left, right - bubbleWidth).toDouble();
    final above = selected.dy - bubbleHeight - 12 >= top;
    final bubbleTop = above ? selected.dy - bubbleHeight - 12 : selected.dy + 12;
    final bubbleRect = RRect.fromRectAndRadius(Rect.fromLTWH(bubbleLeft, bubbleTop, bubbleWidth, bubbleHeight), const Radius.circular(8));
    canvas.drawRRect(bubbleRect, Paint()..color = lineColor);
    valuePainter.paint(canvas, Offset(bubbleLeft + 8, bubbleTop + (bubbleHeight - valuePainter.height) / 2));
  }

  void _drawText(
    Canvas canvas,
    String text,
    Offset offset, {
    required Color color,
    required double fontSize,
    required double maxWidth,
    TextAlign align = TextAlign.left,
  }) {
    final painter = _textPainter(text, color: color, fontSize: fontSize, align: align);
    painter.layout(maxWidth: maxWidth);
    painter.paint(canvas, offset);
  }

  TextPainter _textPainter(String text, {required Color color, required double fontSize, bool bold = false, TextAlign align = TextAlign.left}) =>
      TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(color: color, fontSize: fontSize, fontWeight: bold ? FontWeight.w700 : FontWeight.normal),
        ),
        textDirection: textDirection,
        textAlign: align,
        maxLines: 1,
        ellipsis: '…',
      );

  @override
  bool shouldRepaint(covariant _DepositCountChartPainter oldDelegate) =>
      oldDelegate.values != values ||
      oldDelegate.dates != dates ||
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.lineColor != lineColor ||
      oldDelegate.gridColor != gridColor ||
      oldDelegate.labelColor != labelColor ||
      oldDelegate.textDirection != textDirection;
}
