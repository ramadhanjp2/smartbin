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

class _DepositTrendCard extends StatelessWidget {
  const _DepositTrendCard({required this.state, required this.days, required this.onDaysChanged, required this.onRetry});
  final AsyncValue<List<DailyWeight>> state;
  final int days;
  final ValueChanged<int> onDaysChanged;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final weights = state.value;
    final totalCount = weights?.fold<int>(0, (sum, day) => sum + day.depositCount);
    final totalWeight = weights?.fold<double>(0, (sum, day) => sum + day.weightKg);
    final average = totalCount == null ? null : totalCount / days;
    return SectionCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionHeader(title: 'Tren Setoran', icon: Icons.show_chart),
          SegmentedButton<int>(
            key: const ValueKey('admin-deposit-trend-period'),
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: const [
              ButtonSegment(value: 7, label: Text('7 hari')),
              ButtonSegment(value: 14, label: Text('14 hari')),
              ButtonSegment(value: 30, label: Text('30 hari')),
            ],
            selected: {days},
            onSelectionChanged: (selection) => onDaysChanged(selection.first),
          ),
          const SizedBox(height: 16),
          // Total setoran tepat di atas grafik.
          Semantics(
            container: true,
            label: totalCount == null ? 'Total setoran sedang dimuat' : 'Total setoran $days hari terakhir: $totalCount',
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Total setoran · $days hari terakhir', style: context.text.labelMedium?.copyWith(color: p.textMuted)),
                      const SizedBox(height: 2),
                      if (totalCount == null)
                        const Skeleton(width: 90, height: 30)
                      else
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.baseline,
                            textBaseline: TextBaseline.alphabetic,
                            children: [
                              Text(
                                Fmt.points(totalCount),
                                key: const ValueKey('admin-deposit-trend-total'),
                                style: context.text.displaySmall?.copyWith(color: p.textPrimary, fontWeight: FontWeight.w800),
                              ),
                              const SizedBox(width: 6),
                              Text('setoran', style: context.text.titleSmall?.copyWith(color: p.textMuted)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                if (totalCount != null)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('${(totalWeight ?? 0).toStringAsFixed(1)} kg', style: context.text.titleSmall?.copyWith(color: p.textSecondary)),
                      Text('${average!.toStringAsFixed(1)} / hari', style: context.text.labelSmall?.copyWith(color: p.textMuted)),
                    ],
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          switch (state) {
            AsyncValue(:final value?) when value.isNotEmpty => _DepositTrendChart(days: value),
            AsyncValue(:final error?) => ErrorView(error: error, onRetry: onRetry),
            AsyncValue(hasValue: true) => Text(
              'Belum ada data setoran untuk ditampilkan.',
              textAlign: TextAlign.center,
              style: context.text.bodySmall?.copyWith(color: p.textMuted),
            ),
            _ => const SizedBox(height: 204, child: Center(child: CircularProgressIndicator())),
          },
        ],
      ),
    );
  }
}

class _DepositTrendChart extends StatefulWidget {
  const _DepositTrendChart({required this.days});
  final List<DailyWeight> days;

  @override
  State<_DepositTrendChart> createState() => _DepositTrendChartState();
}

class _DepositTrendChartState extends State<_DepositTrendChart> {
  int? _selectedIndex;

  void _selectAt(double dx, double width, int count) {
    if (count < 2) {
      if (_selectedIndex != 0) setState(() => _selectedIndex = 0);
      return;
    }
    final plotWidth = (width - _DepositChartPainter.leftInset - _DepositChartPainter.rightInset).clamp(1.0, double.infinity);
    final index = ((dx - _DepositChartPainter.leftInset).clamp(0.0, plotWidth) / plotWidth * (count - 1)).round();
    if (index != _selectedIndex) setState(() => _selectedIndex = index);
  }

  @override
  void didUpdateWidget(covariant _DepositTrendChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.days.length != widget.days.length) _selectedIndex = null; // ganti periode: kembali ke hari terakhir
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final visible = [...widget.days]..sort((a, b) => a.date.compareTo(b.date));
    final values = [for (final day in visible) day.depositCount.toDouble()];
    final selectedIndex = (_selectedIndex ?? visible.length - 1).clamp(0, visible.length - 1).toInt();
    final selected = visible[selectedIndex];
    final selectedDate = intl.DateFormat('EEEE, d MMMM', 'id_ID').format(selected.date);

    return Semantics(
      label: 'Grafik jumlah setoran ${visible.length} hari',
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
                  // Geser horizontal saja, agar daftar tetap bisa di-scroll vertikal dan tarik-untuk-muat-ulang berfungsi.
                  onHorizontalDragUpdate: (details) => _selectAt(details.localPosition.dx, constraints.maxWidth, visible.length),
                  child: SizedBox(
                    height: 216,
                    width: constraints.maxWidth,
                    child: TweenAnimationBuilder<double>(
                      // Animasi gambar ulang hanya saat datanya berubah, bukan saat titik dipilih.
                      key: ValueKey(Object.hashAll([visible.length, ...values])),
                      tween: Tween(begin: 0, end: 1),
                      duration: const Duration(milliseconds: 650),
                      curve: Curves.easeOutCubic,
                      builder: (context, progress, _) => CustomPaint(
                        painter: _DepositChartPainter(
                          values: values,
                          dates: [for (final day in visible) day.date],
                          selectedIndex: selectedIndex,
                          progress: progress,
                          lineColor: p.brand,
                          gridColor: p.border,
                          labelColor: p.textMuted,
                          textDirection: Directionality.of(context),
                        ),
                        child: const SizedBox.expand(),
                      ),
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
                  Flexible(
                    child: Text(
                      '${selected.depositCount} setoran · ${selected.weightKg.toStringAsFixed(1)} kg',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text.titleSmall?.copyWith(color: p.textPrimary, fontWeight: FontWeight.w800),
                    ),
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

/// Skala sumbu Y berupa bilangan bulat: (nilai maksimum, selisih antar garis bantu).
(int, int) niceCountScale(double maxValue) {
  if (maxValue <= 0) return (4, 1);
  var step = (maxValue / 4).ceil();
  if (step < 1) step = 1;
  const nice = [1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000, 2000, 5000, 10000];
  step = nice.firstWhere((n) => n >= step, orElse: () => step);
  final intervals = (maxValue / step).ceil().clamp(2, 1 << 20);
  return (step * intervals, step);
}

class _DepositChartPainter extends CustomPainter {
  const _DepositChartPainter({
    required this.values,
    required this.dates,
    required this.selectedIndex,
    required this.progress,
    required this.lineColor,
    required this.gridColor,
    required this.labelColor,
    required this.textDirection,
  });
  final List<double> values;
  final List<DateTime> dates;
  final int selectedIndex;
  final double progress;
  final Color lineColor, gridColor, labelColor;
  final TextDirection textDirection;

  static const leftInset = 34.0;
  static const rightInset = 14.0;
  static const topInset = 46.0; // ruang untuk tooltip di atas titik tertinggi
  static const bottomInset = 28.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || size.isEmpty) return;

    final left = leftInset;
    final right = size.width - rightInset;
    final top = topInset;
    final bottom = size.height - bottomInset;
    final height = bottom - top;
    final maxValue = values.fold<double>(0, (max, value) => value > max ? value : max);
    final (scaleMax, step) = niceCountScale(maxValue);

    // Sumbu Y: hanya jumlah setoran (bilangan bulat).
    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: .55)
      ..strokeWidth = 1;
    for (var tick = 0; tick <= scaleMax; tick += step) {
      final y = bottom - height * tick / scaleMax;
      canvas.drawLine(Offset(left, y), Offset(right, y), gridPaint);
      _drawText(canvas, '$tick', Offset(0, y - 6), color: labelColor, fontSize: 10, maxWidth: leftInset - 6, align: TextAlign.right);
    }

    final points = [
      for (var index = 0; index < values.length; index++)
        Offset(
          values.length == 1 ? (left + right) / 2 : left + (right - left) * index / (values.length - 1),
          bottom - height * values[index].clamp(0.0, scaleMax.toDouble()).toDouble() / scaleMax,
        ),
    ];
    final selected = points[selectedIndex.clamp(0, points.length - 1).toInt()];

    // Garis, area, dan titik muncul bertahap dari kiri ke kanan.
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0, 0, left + (size.width - left) * progress, size.height));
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
          colors: [lineColor.withValues(alpha: .26), lineColor.withValues(alpha: .01)],
        ).createShader(Rect.fromLTRB(left, top, right, bottom)),
    );
    canvas.drawPath(
      linePath,
      Paint()
        ..color = lineColor
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke,
    );
    // Titik hanya untuk data yang tidak padat; pada 30 hari cukup titik terpilih.
    final showDots = values.length <= 14;
    for (var index = 0; index < points.length; index++) {
      if (index == selectedIndex || !showDots) continue;
      canvas.drawCircle(points[index], 3.6, Paint()..color = lineColor.withValues(alpha: .65));
      canvas.drawCircle(points[index], 1.8, Paint()..color = Colors.white);
    }
    canvas.restore();

    // Label sumbu X: dijarangkan agar tidak bertumpuk.
    final labelEvery = values.length <= 8 ? 1 : (values.length <= 16 ? 2 : 5);
    for (var index = 0; index < points.length; index++) {
      // Dihitung mundur dari hari terakhir, sehingga hari ini selalu berlabel.
      if ((points.length - 1 - index) % labelEvery != 0) continue;
      _drawText(
        canvas,
        intl.DateFormat(values.length <= 8 ? 'E d' : 'd MMM', 'id_ID').format(dates[index]),
        Offset(points[index].dx - 24, bottom + 8),
        color: labelColor,
        fontSize: 9,
        maxWidth: 48,
        align: TextAlign.center,
      );
    }

    // Penanda titik terpilih + tooltip (tanggal & jumlah setoran).
    canvas.drawLine(
      Offset(selected.dx, top),
      Offset(selected.dx, bottom),
      Paint()
        ..color = lineColor.withValues(alpha: .35)
        ..strokeWidth = 1,
    );
    canvas.drawCircle(selected, 7, Paint()..color = lineColor.withValues(alpha: .25));
    canvas.drawCircle(selected, 4.5, Paint()..color = lineColor);
    canvas.drawCircle(selected, 2, Paint()..color = Colors.white);

    final count = values[selectedIndex.clamp(0, values.length - 1).toInt()].round();
    final dateText = intl.DateFormat('EEE, d MMM', 'id_ID').format(dates[selectedIndex.clamp(0, dates.length - 1).toInt()]);
    final datePainter = _textPainter(dateText, color: Colors.white.withValues(alpha: .8), fontSize: 9);
    final valuePainter = _textPainter('${Fmt.points(count)} setoran', color: Colors.white, fontSize: 12, bold: true);
    datePainter.layout();
    valuePainter.layout();
    final bubbleWidth = (datePainter.width > valuePainter.width ? datePainter.width : valuePainter.width) + 20;
    const bubbleHeight = 38.0;
    final bubbleLeft = (selected.dx - bubbleWidth / 2).clamp(0.0, size.width - bubbleWidth).toDouble();
    final above = selected.dy - bubbleHeight - 12 >= 2;
    final bubbleTop = above ? selected.dy - bubbleHeight - 12 : selected.dy + 12;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(bubbleLeft, bubbleTop, bubbleWidth, bubbleHeight), const Radius.circular(10)),
      Paint()..color = lineColor,
    );
    datePainter.paint(canvas, Offset(bubbleLeft + 10, bubbleTop + 5));
    valuePainter.paint(canvas, Offset(bubbleLeft + 10, bubbleTop + 5 + datePainter.height + 1));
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
    painter.layout(minWidth: align == TextAlign.left ? 0 : maxWidth, maxWidth: maxWidth);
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
  bool shouldRepaint(covariant _DepositChartPainter oldDelegate) =>
      oldDelegate.values != values ||
      oldDelegate.dates != dates ||
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.progress != progress ||
      oldDelegate.lineColor != lineColor ||
      oldDelegate.gridColor != gridColor ||
      oldDelegate.labelColor != labelColor ||
      oldDelegate.textDirection != textDirection;
}
