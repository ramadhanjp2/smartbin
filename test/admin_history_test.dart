import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartbin/core/theme/app_theme.dart';
import 'package:smartbin/data/mock_smartbin_repository.dart';
import 'package:smartbin/data/models.dart';
import 'package:smartbin/features/admin/admin_management_screen.dart';
import 'package:smartbin/state/providers.dart';

/// 120 baris riwayat admin dengan paginasi cursor dan filter jenis seperti server.
class _AdminRepository extends MockSmartbinRepository {
  _AdminRepository() : super(latency: Duration.zero);

  static const total = 120;
  final requestedCursors = <String?>[];
  final requestedFilters = <AdminHistoryFilter>[];
  final deleteCalls = <({List<String>? ids, bool all, bool reversePoints, AdminHistoryFilter filter})>[];

  @override
  Future<int> deleteAdminHistory({
    List<String>? ids,
    bool all = false,
    bool reversePoints = false,
    AdminHistoryFilter filter = const AdminHistoryFilter(),
  }) async {
    deleteCalls.add((ids: ids, all: all, reversePoints: reversePoints, filter: filter));
    return all ? total : ids!.length;
  }

  @override
  Future<AdminHistoryPage> adminHistoryPage({String? cursor, int limit = 50, AdminHistoryFilter filter = const AdminHistoryFilter()}) async {
    requestedCursors.add(cursor);
    requestedFilters.add(filter);
    final count = filter.type == WasteType.residu ? 30 : total;
    final start = int.tryParse(cursor ?? '') ?? 0;
    final end = start + limit < count ? start + limit : count;
    return AdminHistoryPage(
      items: [
        for (var i = start; i < end; i++)
          AdminHistoryRecord(
            id: 't$i',
            userId: 'u$i',
            userName: 'Pengguna $i',
            machine: 'Unit #01',
            type: filter.type == WasteType.residu ? 'Residu' : 'Organik',
            weightKg: 1,
            points: 40,
            time: DateTime.now().subtract(Duration(minutes: i)),
          ),
      ],
      nextCursor: end < count ? '$end' : null,
      summary: cursor == null ? AdminHistorySummary(count: count, weightKg: count.toDouble(), points: count * 40) : null,
    );
  }
}

Future<_AdminRepository> _pump(WidgetTester tester, {int initialTab = 3, double height = 20000}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(390, height);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final repo = _AdminRepository();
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
        home: AdminManagementScreen(initialTab: initialTab),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return repo;
}

void main() {
  setUpAll(() => initializeDateFormatting('id_ID'));

  testWidgets('riwayat admin dimuat per halaman dan menampilkan total seluruh hasil', (tester) async {
    final repo = await _pump(tester);

    expect(repo.requestedCursors, [null], reason: 'hanya halaman pertama yang diminta');
    // Total berasal dari server (120), bukan dari 50 baris yang termuat.
    expect(find.text('120'), findsOneWidget);
    expect(find.text('Menampilkan 50 dari 120 setoran'), findsOneWidget);

    await tester.ensureVisible(find.text('Muat Lebih Banyak'));
    await tester.tap(find.text('Muat Lebih Banyak'));
    await tester.pumpAndSettle();
    expect(repo.requestedCursors, [null, '50']);
    expect(find.text('Menampilkan 100 dari 120 setoran'), findsOneWidget);

    await tester.ensureVisible(find.text('Muat Lebih Banyak'));
    await tester.tap(find.text('Muat Lebih Banyak'));
    await tester.pumpAndSettle();
    expect(repo.requestedCursors, [null, '50', '100']);
    expect(find.text('Muat Lebih Banyak'), findsNothing, reason: 'tombol hilang di halaman terakhir');
    expect(find.text('Menampilkan 120 dari 120 setoran'), findsOneWidget);
  });

  testWidgets('filter jenis dikirim ke server dan total mengikuti filter; reset mengembalikannya', (tester) async {
    final repo = await _pump(tester);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Residu'));
    await tester.pumpAndSettle();
    expect(repo.requestedFilters.last.type, WasteType.residu);
    expect(repo.requestedCursors.last, isNull, reason: 'filter baru memulai dari halaman pertama');
    expect(find.text('30'), findsOneWidget, reason: 'total setoran sesuai filter');
    expect(find.text('TOTAL SETORAN · SESUAI FILTER'), findsOneWidget);

    await tester.tap(find.text('Reset filter'));
    await tester.pumpAndSettle();
    expect(repo.requestedFilters.last.isActive, isFalse);
    expect(find.text('120'), findsOneWidget);
  });

  testWidgets('hapus satu setoran: pilih lewat mode pilih, konfirmasi, lalu daftar dimuat ulang', (tester) async {
    final repo = await _pump(tester);
    final loads = repo.requestedCursors.length;

    await tester.tap(find.byTooltip('Pilih untuk dihapus'));
    await tester.pumpAndSettle();
    expect(find.text('0 dipilih'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Hapus terpilih (0)')).onPressed, isNull);

    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.text('1 dipilih'), findsOneWidget);

    await tester.tap(find.text('Hapus terpilih (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Hapus 1 setoran?'), findsOneWidget);
    await tester.tap(find.text('Hapus').last);
    await tester.pumpAndSettle();

    expect(repo.deleteCalls, hasLength(1));
    expect(repo.deleteCalls.single.ids, ['t0']);
    expect(repo.deleteCalls.single.all, isFalse);
    expect(repo.deleteCalls.single.reversePoints, isFalse, reason: 'saldo dipertahankan secara default');
    expect(repo.requestedCursors.length, greaterThan(loads), reason: 'daftar dimuat ulang setelah hapus');
    expect(find.text('0 dipilih'), findsNothing, reason: 'mode pilih ditutup');
  });

  testWidgets('hapus banyak: pilih semua yang dimuat, batalkan di dialog tidak menghapus', (tester) async {
    final repo = await _pump(tester);

    await tester.tap(find.byTooltip('Pilih untuk dihapus'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pilih semua yang dimuat'));
    await tester.pumpAndSettle();
    expect(find.text('50 dipilih'), findsOneWidget);

    await tester.tap(find.text('Hapus terpilih (50)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Batal'));
    await tester.pumpAndSettle();
    expect(repo.deleteCalls, isEmpty);
    expect(find.text('50 dipilih'), findsOneWidget, reason: 'pilihan tetap setelah batal');

    await tester.tap(find.text('Hapus terpilih (50)'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hapus').last);
    await tester.pumpAndSettle();

    expect(repo.deleteCalls.single.ids, hasLength(50));
    expect(repo.deleteCalls.single.reversePoints, isTrue);
  });

  testWidgets('hapus semua wajib mengetik HAPUS dan mengirim filter aktif', (tester) async {
    final repo = await _pump(tester);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Residu'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Pilih untuk dihapus'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hapus semua (30)'));
    await tester.pumpAndSettle();
    expect(find.text('Hapus semua riwayat?'), findsOneWidget);

    FilledButton deleteButton() => tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Hapus').last);
    expect(deleteButton().onPressed, isNull, reason: 'terkunci sampai HAPUS diketik');
    await tester.enterText(find.widgetWithText(TextField, 'Ketik HAPUS untuk melanjutkan'), 'hapus');
    await tester.pumpAndSettle();
    expect(deleteButton().onPressed, isNotNull);
    await tester.tap(find.widgetWithText(FilledButton, 'Hapus').last);
    await tester.pumpAndSettle();

    expect(repo.deleteCalls.single.all, isTrue);
    expect(repo.deleteCalls.single.ids, isNull);
    expect(repo.deleteCalls.single.filter.type, WasteType.residu);
  });

  testWidgets('pencarian dikirim ke server setelah jeda', (tester) async {
    final repo = await _pump(tester);

    await tester.enterText(find.byType(TextField), 'rina');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(repo.requestedFilters.last.query, 'rina');
  });

  testWidgets('tarik ke bawah memuat ulang riwayat', (tester) async {
    // Ambang tarik = 25% tinggi layar, jadi pakai layar ponsel biasa.
    final repo = await _pump(tester, height: 800);
    final before = repo.requestedCursors.length;

    await tester.drag(find.byType(ListView).first, const Offset(0, 350));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(repo.requestedCursors.length, greaterThan(before));
  });

  testWidgets('tab ringkasan tidak memuat riwayat admin', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo = _AdminRepository();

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
          home: const AdminManagementScreen(initialTab: 0),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1)); // timer jeda buatan di mock

    expect(repo.requestedCursors, isEmpty);
  });

  testWidgets('tombol batal tambah pengguna menutup dialog tanpa meninggalkan halaman', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          repositoryProvider.overrideWithValue(MockSmartbinRepository(latency: Duration.zero)),
          machinesRefreshIntervalProvider.overrideWithValue(null),
        ],
        child: MaterialApp(
          theme: AppTheme.light(fontFamily: 'Roboto'),
          locale: const Locale('id', 'ID'),
          supportedLocales: const [Locale('id', 'ID')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: const AdminManagementScreen(initialTab: 1),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Tambah Pengguna'));
    await tester.pumpAndSettle();
    expect(find.text('Tambah pengguna'), findsOneWidget);

    await tester.tap(find.text('Batal'));
    await tester.pumpAndSettle();

    expect(find.text('Tambah Pengguna'), findsOneWidget);
    expect(find.text('Tambah pengguna'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
