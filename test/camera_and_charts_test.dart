import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartbin/core/theme/app_theme.dart';
import 'package:smartbin/data/mjpeg.dart';
import 'package:smartbin/data/mock_smartbin_repository.dart';
import 'package:smartbin/data/models.dart';
import 'package:smartbin/features/admin/admin_camera_screen.dart';
import 'package:smartbin/features/admin/admin_dashboard_screen.dart';
import 'package:smartbin/state/providers.dart';

/// PNG 1x1 valid, cukup untuk dipakai sebagai "frame" di Image.memory.
final _pixel = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');

Uint8List _part(Uint8List body) => Uint8List.fromList([
  ...ascii.encode('--frame\r\nContent-Type: image/jpeg\r\nContent-Length: ${body.length}\r\n\r\n'),
  ...body,
  ...ascii.encode('\r\n'),
]);

class _CameraRepository extends MockSmartbinRepository {
  _CameraRepository() : super(latency: Duration.zero);

  final frames = StreamController<Uint8List>.broadcast();

  @override
  Future<CameraInfo> cameraInfo() async => CameraInfo(
    cameraOk: true,
    serialOpen: true,
    confidenceThreshold: 0.6,
    model: 'mobilenetv2_detector.keras',
    classified: 2,
    uptimeSeconds: 100,
    last: ClassificationResult(kelas: 'anorganik', confidence: 0.991, agree: 5, frames: 5, reason: 'ok', ms: 980, time: DateTime.now()),
    recent: [
      ClassificationResult(kelas: 'anorganik', confidence: 0.991, agree: 5, frames: 5, reason: 'ok', ms: 980, time: DateTime.now()),
      ClassificationResult(kelas: 'residu', kelasModel: 'organik', confidence: 0.52, agree: 3, frames: 5, reason: 'low_conf', ms: 900, time: DateTime.now()),
    ],
  );

  @override
  Future<Uint8List?> cameraLastPhoto() async => _pixel;

  @override
  Stream<Uint8List> cameraStream({int fps = 5, int width = 640}) => frames.stream;
}

void main() {
  setUpAll(() => initializeDateFormatting('id_ID'));

  group('mjpegFrames', () {
    test('memecah frame, termasuk yang terpotong di tengah chunk', () async {
      final a = Uint8List.fromList([1, 2, 3, 4, 5]);
      final b = Uint8List.fromList([9, 8, 7]);
      final bytes = Uint8List.fromList([..._part(a), ..._part(b)]);
      // Dipecah di tengah header dan di tengah isi frame.
      final chunks = [bytes.sublist(0, 20), bytes.sublist(20, 70), bytes.sublist(70)];
      final frames = await mjpegFrames(Stream.fromIterable(chunks)).toList();
      expect(frames, [a, b]);
    });

    test('menolak ukuran frame tak wajar', () async {
      final bad = Uint8List.fromList(ascii.encode('--frame\r\nContent-Length: 999999999\r\n\r\n'));
      expect(mjpegFrames(Stream.value(bad)).toList(), throwsFormatException);
    });
  });

  group('niceCountScale', () {
    test('selalu bilangan bulat dan mencakup nilai maksimum', () {
      for (final max in <double>[0, 1, 2, 3, 7, 13, 48, 120, 999]) {
        final (top, step) = niceCountScale(max);
        expect(top, greaterThanOrEqualTo(max), reason: 'max=$max');
        expect(step, greaterThanOrEqualTo(1));
        expect(top % step, 0, reason: 'skala harus kelipatan selisih (max=$max)');
        expect(top ~/ step, inInclusiveRange(2, 10), reason: 'jumlah garis wajar (max=$max)');
      }
    });
  });

  test('label setoran kosong diganti nama jenis', () {
    Deposit make(String label, WasteType type) => Deposit(
      transactionId: 't',
      machineId: 'm',
      machineName: 'Unit',
      type: type,
      itemLabel: label,
      weightG: 100,
      points: 1,
      ratePerKg: 10,
      deviceTime: DateTime(2026),
      receivedAt: DateTime(2026),
      status: DepositStatus.credited,
    );
    expect(make('', WasteType.anorganik).displayLabel, 'Sampah Anorganik');
    expect(make('  ', WasteType.organik).displayLabel, 'Sampah Organik');
    expect(make('Botol plastik', WasteType.anorganik).displayLabel, 'Botol plastik');
  });

  testWidgets('layar kamera menampilkan stream live dan hasil klasifikasi', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 1400);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo = _CameraRepository();
    addTearDown(repo.frames.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPrefsProvider.overrideWithValue(prefs), repositoryProvider.overrideWithValue(repo)],
        child: MaterialApp(
          theme: AppTheme.light(fontFamily: 'Roboto'),
          locale: const Locale('id', 'ID'),
          supportedLocales: const [Locale('id', 'ID')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: const AdminCameraScreen(),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Menghubungkan…'), findsOneWidget);

    repo.frames.add(_pixel);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('LIVE'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Klasifikasi Terakhir'), findsOneWidget);
    expect(find.text('Anorganik'), findsWidgets);
    expect(find.text('99.1%'), findsOneWidget);
    expect(find.text('5/5 frame sepakat'), findsOneWidget);
    expect(find.text('ESP1 terhubung'), findsOneWidget);
    expect(find.text('Riwayat Klasifikasi'), findsOneWidget);
    expect(find.textContaining('Keyakinan rendah'), findsWidgets);

    // Jeda menutup langganan stream.
    await tester.tap(find.byTooltip('Jeda'));
    await tester.pump();
    expect(repo.frames.hasListener, isFalse);
    expect(find.text('Dijeda'), findsOneWidget);

    await tester.tap(find.byTooltip('Lanjutkan'));
    await tester.pump();
    expect(repo.frames.hasListener, isTrue);

    await tester.pumpWidget(const SizedBox());
    expect(repo.frames.hasListener, isFalse, reason: 'stream ditutup saat layar ditutup');
  });

  testWidgets('dashboard: total setoran tampil di atas grafik dan periode dapat diganti', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 3000);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo = _TrendRepository();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          repositoryProvider.overrideWithValue(repo),
          machinesRefreshIntervalProvider.overrideWithValue(null),
        ],
        child: MaterialApp(
          theme: AppTheme.light(fontFamily: 'Roboto'),
          locale: const Locale('id', 'ID'),
          supportedLocales: const [Locale('id', 'ID')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: const AdminDashboardScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 7 hari x (hari ke-i punya i+1 setoran) = 1+2+...+7 = 28.
    expect(tester.widget<Text>(find.byKey(const ValueKey('admin-deposit-trend-total'))).data, '28');
    final totalY = tester.getTopLeft(find.byKey(const ValueKey('admin-deposit-trend-total'))).dy;
    final chartY = tester.getTopLeft(find.byKey(const ValueKey('admin-deposit-trend-chart'))).dy;
    expect(totalY, lessThan(chartY), reason: 'total setoran berada di atas grafik');

    await tester.tap(find.text('14 hari'));
    await tester.pumpAndSettle();
    expect(repo.requestedDays, containsAll([7, 14]));
    // 14 hari: 1+2+...+14 = 105.
    expect(tester.widget<Text>(find.byKey(const ValueKey('admin-deposit-trend-total'))).data, '105');
  });
}

class _TrendRepository extends MockSmartbinRepository {
  _TrendRepository() : super(latency: Duration.zero);

  final requestedDays = <int>[];

  @override
  Future<List<DailyWeight>> adminDailyWeights({int days = 7}) async {
    requestedDays.add(days);
    final today = DateTime.utc(2026, 11, 19);
    return [
      for (var i = 0; i < days; i++)
        DailyWeight(date: today.subtract(Duration(days: days - 1 - i)), weightKg: (i + 1) / 2, depositCount: i + 1),
    ];
  }
}
