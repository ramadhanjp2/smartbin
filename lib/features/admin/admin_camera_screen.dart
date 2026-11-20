import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format/formatters.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/common.dart';
import '../../data/models.dart';
import '../../state/providers.dart';

/// Monitor kamera mesin untuk admin: video live (MJPEG lewat backend) + hasil klasifikasi AI.
/// Stream hanya berjalan saat layar terlihat dan aplikasi di latar depan, agar hemat data dan beban server.
class AdminCameraScreen extends ConsumerStatefulWidget {
  const AdminCameraScreen({super.key});

  @override
  ConsumerState<AdminCameraScreen> createState() => _AdminCameraScreenState();
}

class _AdminCameraScreenState extends ConsumerState<AdminCameraScreen> with WidgetsBindingObserver {
  static const _infoInterval = Duration(seconds: 3);

  StreamSubscription<Uint8List>? _subscription;
  Timer? _infoTimer;
  Uint8List? _frame;
  Object? _error;
  bool _connecting = false;
  bool _userPaused = false;
  bool _foreground = true;
  bool _visible = true;
  double _fps = 0;
  int _framesInWindow = 0;
  DateTime _windowStart = DateTime.now();
  int? _lastClassified;

  bool get _shouldStream => _visible && _foreground && !_userPaused;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _infoTimer = Timer.periodic(_infoInterval, (_) {
      if (_visible && _foreground) ref.invalidate(cameraInfoProvider);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Cabang navigasi lain disimpan IndexedStack (tetap hidup, tapi TickerMode mati) -> jeda stream di sana.
    _visible = TickerMode.valuesOf(context).enabled;
    _syncStream();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncStream();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _infoTimer?.cancel();
    _subscription?.cancel();
    super.dispose();
  }

  void _syncStream() {
    if (_shouldStream) {
      _start();
    } else {
      _stop();
    }
  }

  void _start() {
    if (_subscription != null) return;
    setState(() {
      _connecting = true;
      _error = null;
    });
    _windowStart = DateTime.now();
    _framesInWindow = 0;
    _subscription = ref
        .read(repositoryProvider)
        .cameraStream()
        .listen(
          (frame) {
            if (!mounted) return;
            _framesInWindow++;
            final elapsed = DateTime.now().difference(_windowStart);
            if (elapsed >= const Duration(seconds: 2)) {
              _fps = _framesInWindow * 1000 / elapsed.inMilliseconds;
              _framesInWindow = 0;
              _windowStart = DateTime.now();
            }
            setState(() {
              _frame = frame;
              _connecting = false;
              _error = null;
            });
          },
          onError: (Object error) {
            if (mounted) {
              setState(() {
                _error = error;
                _connecting = false;
                _fps = 0;
              });
            }
          },
        );
  }

  void _stop() {
    final subscription = _subscription;
    if (subscription == null) return;
    _subscription = null;
    unawaited(subscription.cancel());
    if (mounted) {
      setState(() {
        _connecting = false;
        _fps = 0;
      });
    }
  }

  void _togglePause() {
    setState(() => _userPaused = !_userPaused);
    _syncStream();
  }

  Future<void> _refresh() async {
    ref.invalidate(cameraInfoProvider);
    ref.invalidate(cameraLastPhotoProvider);
    try {
      await ref.read(cameraInfoProvider.future);
    } catch (_) {
      // Galat ditampilkan pada kartu status.
    }
  }

  void _openFullscreen() {
    final frame = _frame;
    if (frame == null) return;
    Navigator.of(context).push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => _FullscreenViewer(source: this)));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final info = ref.watch(cameraInfoProvider);
    // Foto klasifikasi terakhir dimuat ulang hanya saat jumlah klasifikasi bertambah.
    ref.listen(cameraInfoProvider, (_, next) {
      final classified = next.value?.classified;
      if (classified != null && classified != _lastClassified) {
        if (_lastClassified != null) ref.invalidate(cameraLastPhotoProvider);
        _lastClassified = classified;
      }
    });

    return Scaffold(
      appBar: const SmartbinAppBar(title: 'Kamera Mesin'),
      body: RefreshIndicator(
        color: p.brand,
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            _LiveView(
              frame: _frame,
              connecting: _connecting,
              error: _error,
              paused: _userPaused,
              fps: _fps,
              onTogglePause: _togglePause,
              onFullscreen: _openFullscreen,
            ),
            const SizedBox(height: 12),
            switch (info) {
              AsyncValue(:final value?) => _StatusRow(info: value),
              AsyncValue(:final error?) => _InfoError(error: error, onRetry: _refresh),
              _ => const SkeletonCard(height: 96),
            },
            const SizedBox(height: 12),
            if (info.value case final data?) ...[
              _LastClassification(info: data),
              if (data.recent.length > 1) ...[const SizedBox(height: 12), _RecentList(results: data.recent.skip(1).take(8).toList())],
            ],
          ],
        ),
      ),
    );
  }
}

class _LiveView extends StatelessWidget {
  const _LiveView({
    required this.frame,
    required this.connecting,
    required this.error,
    required this.paused,
    required this.fps,
    required this.onTogglePause,
    required this.onFullscreen,
  });

  final Uint8List? frame;
  final bool connecting;
  final Object? error;
  final bool paused;
  final double fps;
  final VoidCallback onTogglePause;
  final VoidCallback onFullscreen;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final live = frame != null && error == null && !paused;
    final label = paused
        ? 'Dijeda'
        : connecting
        ? 'Menghubungkan…'
        : error != null
        ? 'Terputus · mencoba lagi'
        : 'LIVE';
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: Container(
        color: Colors.black,
        child: AspectRatio(
          aspectRatio: 4 / 3,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (frame != null)
                Semantics(
                  label: 'Tampilan kamera mesin',
                  image: true,
                  child: Image.memory(frame!, fit: BoxFit.contain, gaplessPlayback: true, filterQuality: FilterQuality.low),
                )
              else
                Center(
                  child: connecting
                      ? const CircularProgressIndicator(color: Colors.white)
                      : Icon(error != null ? Icons.videocam_off_outlined : Icons.videocam_outlined, color: Colors.white54, size: 48),
                ),
              if (frame != null && !live) ColoredBox(color: Colors.black.withValues(alpha: .45)),
              Positioned(
                left: 12,
                top: 12,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(color: Colors.black.withValues(alpha: .55), borderRadius: BorderRadius.circular(999)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _PulsingDot(active: live, color: live ? const Color(0xFFFF4D4D) : p.warning),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        style: context.text.labelMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w800, letterSpacing: .5),
                      ),
                      if (live && fps > 0) ...[
                        const SizedBox(width: 8),
                        Text('${fps.toStringAsFixed(1)} fps', style: context.text.labelSmall?.copyWith(color: Colors.white70)),
                      ],
                    ],
                  ),
                ),
              ),
              Positioned(
                right: 8,
                bottom: 8,
                child: Row(
                  children: [
                    _OverlayButton(
                      icon: paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                      tooltip: paused ? 'Lanjutkan' : 'Jeda',
                      onTap: onTogglePause,
                    ),
                    const SizedBox(width: 8),
                    _OverlayButton(icon: Icons.fullscreen, tooltip: 'Layar penuh', onTap: frame == null ? null : onFullscreen),
                  ],
                ),
              ),
              if (error != null && frame == null)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 16,
                  child: Text(
                    error is AppException ? error.toString() : 'Stream kamera tidak tersedia. Pastikan layanan kamera aktif.',
                    textAlign: TextAlign.center,
                    style: context.text.bodySmall?.copyWith(color: Colors.white70),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OverlayButton extends StatelessWidget {
  const _OverlayButton({required this.icon, required this.tooltip, required this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.black.withValues(alpha: .55),
    shape: const CircleBorder(),
    child: IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      icon: Icon(icon, color: onTap == null ? Colors.white38 : Colors.white),
    ),
  );
}

class _PulsingDot extends StatefulWidget {
  const _PulsingDot({required this.active, required this.color});
  final bool active;
  final Color color;

  @override
  State<_PulsingDot> createState() => _PulsingDotState();
}

class _PulsingDotState extends State<_PulsingDot> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  @override
  void initState() {
    super.initState();
    if (widget.active) _controller.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _PulsingDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !_controller.isAnimating) {
      _controller.repeat(reverse: true);
    } else if (!widget.active && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: widget.active ? Tween<double>(begin: .35, end: 1).animate(_controller) : const AlwaysStoppedAnimation(1),
    child: Container(
      width: 9,
      height: 9,
      decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
    ),
  );
}

class _StatusRow extends StatelessWidget {
  const _StatusRow({required this.info});
  final CameraInfo info;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return SectionCard(
      padding: const EdgeInsets.all(14),
      radius: 20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              StatusPill(
                label: info.cameraOk ? 'Kamera aktif' : 'Kamera bermasalah',
                tone: info.cameraOk ? PillTone.success : PillTone.error,
                icon: info.cameraOk ? Icons.videocam_outlined : Icons.videocam_off_outlined,
              ),
              StatusPill(
                label: info.serialOpen ? 'ESP1 terhubung' : 'ESP1 terputus',
                tone: info.serialOpen ? PillTone.success : PillTone.warning,
                icon: info.serialOpen ? Icons.usb : Icons.usb_off,
              ),
              StatusPill(label: 'Ambang ${(info.confidenceThreshold * 100).round()}%', tone: PillTone.neutral, icon: Icons.tune),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '${Fmt.points(info.classified)} klasifikasi sejak layanan dimulai · model ${info.model}',
            style: context.text.labelSmall?.copyWith(color: p.textMuted),
          ),
          if (!info.cameraOk && info.cameraError != null) ...[
            const SizedBox(height: 6),
            Text(info.cameraError!, style: context.text.labelSmall?.copyWith(color: p.error)),
          ],
        ],
      ),
    );
  }
}

class _InfoError extends StatelessWidget {
  const _InfoError({required this.error, required this.onRetry});
  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => ErrorView(error: error, onRetry: onRetry);
}

({String label, Color color, IconData icon}) _classStyle(String kelas) => switch (kelas) {
  'organik' => (label: 'Organik', color: const Color(0xFF2E7D32), icon: Icons.eco_outlined),
  'anorganik' => (label: 'Anorganik', color: const Color(0xFFEF8A00), icon: Icons.recycling),
  _ => (label: 'Residu', color: const Color(0xFFC62828), icon: Icons.delete_outline),
};

String _reasonLabel(String reason) => switch (reason) {
  'ok' => 'Diterima',
  'low_conf' => 'Keyakinan rendah',
  'unstable' => 'Hasil tidak stabil',
  'cam_error' => 'Kamera bermasalah',
  _ => reason,
};

class _LastClassification extends ConsumerWidget {
  const _LastClassification({required this.info});
  final CameraInfo info;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    final last = info.last;
    if (last == null) {
      return const EmptyView(
        icon: Icons.image_search_outlined,
        title: 'Belum ada klasifikasi',
        message: 'Hasil klasifikasi AI akan tampil di sini setelah ada setoran sejak layanan kamera dimulai.',
      );
    }
    final style = _classStyle(last.kelas);
    final photo = ref.watch(cameraLastPhotoProvider);
    return SectionCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionHeader(title: 'Klasifikasi Terakhir', icon: Icons.psychology_outlined),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        IconTile(icon: style.icon, size: 44, background: style.color.withValues(alpha: .14), foreground: style.color),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                style.label,
                                style: context.text.titleLarge?.copyWith(color: style.color, fontWeight: FontWeight.w800),
                              ),
                              Text(
                                last.time == null ? 'Waktu tidak diketahui' : Fmt.ago(last.time!, DateTime.now()),
                                style: context.text.labelSmall?.copyWith(color: p.textMuted),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _ConfidenceBar(value: last.confidence, threshold: info.confidenceThreshold, color: style.color),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 112,
                child: switch (photo) {
                  AsyncValue(:final value?) => GestureDetector(
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (_) => Dialog(
                        backgroundColor: Colors.black,
                        insetPadding: const EdgeInsets.all(12),
                        child: InteractiveViewer(child: Image.memory(value, fit: BoxFit.contain)),
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: AspectRatio(
                        aspectRatio: 4 / 3,
                        child: Image.memory(value, fit: BoxFit.cover, gaplessPlayback: true),
                      ),
                    ),
                  ),
                  AsyncValue(hasValue: true) || AsyncValue(hasError: true) => AspectRatio(
                    aspectRatio: 4 / 3,
                    child: DecoratedBox(
                      decoration: BoxDecoration(color: p.cardMuted, borderRadius: BorderRadius.circular(14)),
                      child: Icon(Icons.image_not_supported_outlined, color: p.textMuted),
                    ),
                  ),
                  _ => const AspectRatio(aspectRatio: 4 / 3, child: Skeleton(radius: 14)),
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              StatusPill(
                label: _reasonLabel(last.reason),
                tone: last.accepted ? PillTone.success : PillTone.warning,
                icon: last.accepted ? Icons.check_circle_outline : Icons.warning_amber_rounded,
              ),
              StatusPill(label: '${last.agree}/${last.frames} frame sepakat', tone: PillTone.neutral, icon: Icons.how_to_vote_outlined),
              StatusPill(label: '${last.ms} ms', tone: PillTone.neutral, icon: Icons.timer_outlined),
            ],
          ),
          if (!last.accepted && last.kelasModel != null) ...[
            const SizedBox(height: 8),
            Text(
              'Prediksi model: ${_classStyle(last.kelasModel!).label}, dialihkan ke Residu.',
              style: context.text.labelSmall?.copyWith(color: p.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

class _ConfidenceBar extends StatelessWidget {
  const _ConfidenceBar({required this.value, required this.threshold, required this.color});
  final double value;
  final double threshold;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final safe = value.clamp(0.0, 1.0).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('Keyakinan', style: context.text.labelMedium?.copyWith(color: p.textMuted)),
            const Spacer(),
            Text(
              '${(safe * 100).toStringAsFixed(1)}%',
              style: context.text.titleSmall?.copyWith(color: p.textPrimary, fontWeight: FontWeight.w800),
            ),
          ],
        ),
        const SizedBox(height: 6),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            return SizedBox(
              height: 12,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: safe),
                      duration: const Duration(milliseconds: 500),
                      curve: Curves.easeOutCubic,
                      builder: (_, v, _) =>
                          LinearProgressIndicator(value: v, minHeight: 12, color: color, backgroundColor: color.withValues(alpha: .14)),
                    ),
                  ),
                  // Penanda ambang: di bawah garis ini hasil dialihkan ke Residu.
                  Positioned(
                    left: (width * threshold.clamp(0.0, 1.0)) - 1,
                    top: -2,
                    bottom: -2,
                    child: Container(width: 2, color: p.textPrimary.withValues(alpha: .7)),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

class _RecentList extends StatelessWidget {
  const _RecentList({required this.results});
  final List<ClassificationResult> results;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return SectionCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionHeader(title: 'Riwayat Klasifikasi', icon: Icons.history),
          for (final (index, result) in results.indexed) ...[
            if (index > 0) Divider(height: 1, color: p.border.withValues(alpha: .6)),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  Icon(_classStyle(result.kelas).icon, size: 20, color: _classStyle(result.kelas).color),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_classStyle(result.kelas).label, style: context.text.labelLarge?.copyWith(color: p.textSecondary)),
                        Text(
                          '${_reasonLabel(result.reason)} · ${result.agree}/${result.frames} frame',
                          style: context.text.labelSmall?.copyWith(color: p.textMuted),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '${(result.confidence * 100).toStringAsFixed(0)}%',
                        style: context.text.labelLarge?.copyWith(color: p.textPrimary, fontWeight: FontWeight.w800),
                      ),
                      Text(result.time == null ? '' : Fmt.time(result.time!), style: context.text.labelSmall?.copyWith(color: p.textMuted)),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Layar penuh: menampilkan frame terbaru dari layar kamera yang sama (tanpa koneksi stream kedua).
class _FullscreenViewer extends StatefulWidget {
  const _FullscreenViewer({required this.source});
  final _AdminCameraScreenState source;

  @override
  State<_FullscreenViewer> createState() => _FullscreenViewerState();
}

class _FullscreenViewerState extends State<_FullscreenViewer> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final frame = widget.source._frame;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white, title: const Text('Kamera Mesin')),
      body: Center(
        child: frame == null
            ? const CircularProgressIndicator(color: Colors.white)
            : InteractiveViewer(maxScale: 4, child: Image.memory(frame, fit: BoxFit.contain, gaplessPlayback: true)),
      ),
    );
  }
}
