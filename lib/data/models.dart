enum UserRole { user, admin }

enum WasteType {
  organik('Organik'),
  anorganik('Anorganik'),
  residu('Residu');

  const WasteType(this.label);
  final String label;
}

/// HELD = setoran dari KTP yang belum tertaut; CREDITED = sudah masuk saldo.
enum DepositStatus { held, credited }

enum MachineStatus {
  idle('Siap'),
  sibuk('Sedang Digunakan'),
  siap('Siap'),
  penuh('Penuh'),
  gangguan('Gangguan'),
  offline('Offline');

  const MachineStatus(this.label);
  final String label;
}

enum NotificationKind { deposit, card, sync, achievement, machine }

class AdminUserSummary {
  const AdminUserSummary({required this.id, required this.name, required this.email, required this.role, required this.active});
  final String id;
  final String name;
  final String email;
  final String role;
  final bool active;
}

class AdminHistoryRecord {
  const AdminHistoryRecord({
    required this.id,
    required this.userId,
    required this.userName,
    required this.machine,
    required this.type,
    required this.weightKg,
    required this.points,
    required this.time,
  });
  final String id;
  final String userId;
  final String userName;
  final String machine;
  final String type;
  final double weightKg;
  final int points;
  final DateTime time;
}

class CardLink {
  const CardLink({required this.linkedAt, required this.uidHashSuffix});
  final DateTime linkedAt;

  /// Hanya potongan akhir hash HMAC untuk ditampilkan; UID mentah tidak pernah disimpan.
  final String uidHashSuffix;
}

class AppUser {
  const AppUser({
    required this.id,
    this.nim,
    required this.name,
    required this.email,
    required this.role,
    this.faculty = 'Pengguna SmartBIN',
    this.card,
  });

  final String id;

  /// Identitas lama dipertahankan untuk kompatibilitas data terdahulu.
  final String? nim;
  final String name;
  final String email;
  final UserRole role;
  final String faculty;
  final CardLink? card;

  bool get isCardLinked => card != null;
  String get firstName => name.split(' ').firstWhere((s) => s.length > 2, orElse: () => name.split(' ').first);
  String get initials {
    final parts = name.trim().split(RegExp(r'\s+'));
    return parts.length == 1 ? parts.first[0].toUpperCase() : (parts.first[0] + parts.last[0]).toUpperCase();
  }

  AppUser copyWith({String? name, CardLink? card, bool clearCard = false}) =>
      AppUser(id: id, nim: nim, name: name ?? this.name, email: email, role: role, faculty: faculty, card: clearCard ? null : (card ?? this.card));
}

class Deposit {
  const Deposit({
    required this.transactionId,
    required this.machineId,
    required this.machineName,
    required this.type,
    required this.itemLabel,
    required this.weightG,
    required this.points,
    required this.ratePerKg,
    required this.deviceTime,
    required this.receivedAt,
    required this.status,
    this.photoUrl,
  });

  final String transactionId;
  final String machineId;
  final String machineName;
  final WasteType type;
  final String itemLabel;
  final int weightG;
  final int points;
  final int ratePerKg;

  /// Waktu dari RTC mesin (DS3231) — ditampilkan sebagai waktu setoran.
  final DateTime deviceTime;
  final DateTime receivedAt;
  final DepositStatus status;
  final String? photoUrl;

  bool get isHeld => status == DepositStatus.held;

  /// Label setoran untuk tampilan. Klasifikasi asli hanya mengirim kelas (tanpa nama benda),
  /// jadi label kosong diganti "Sampah" + jenis agar tidak tampil kosong.
  String get displayLabel => itemLabel.trim().isEmpty ? 'Sampah ${type.label}' : itemLabel.trim();

  /// Selisih besar menandakan mesin sempat offline.
  bool get wasDelayed => receivedAt.difference(deviceTime) > const Duration(minutes: 5);

  Deposit credited() => Deposit(
    transactionId: transactionId,
    machineId: machineId,
    machineName: machineName,
    type: type,
    itemLabel: itemLabel,
    weightG: weightG,
    points: points,
    ratePerKg: ratePerKg,
    deviceTime: deviceTime,
    receivedAt: receivedAt,
    status: DepositStatus.credited,
    photoUrl: photoUrl,
  );
}

class PointsSummary {
  const PointsSummary({
    required this.balance,
    required this.heldPoints,
    required this.heldDeposits,
    required this.month,
    required this.organicG,
    required this.inorganicG,
    required this.organicCount,
    required this.inorganicCount,
    required this.organicPoints,
    required this.inorganicPoints,
    required this.updatedAt,
    this.residuG = 0,
    this.residuCount = 0,
  });

  final int balance;
  final int heldPoints;
  final int heldDeposits;
  final DateTime month;
  final int organicG;
  final int inorganicG;
  final int organicCount;
  final int inorganicCount;
  final int organicPoints;
  final int inorganicPoints;
  final DateTime updatedAt;
  final int residuG;
  final int residuCount;

  int get depositCount => organicCount + inorganicCount + residuCount;
  int get level => 1 + balance ~/ 1000;
}

class Rates {
  const Rates({required this.organikPerKg, required this.anorganikPerKg, required this.updatedAt});
  final int organikPerKg;
  final int anorganikPerKg;
  final DateTime updatedAt;

  int forType(WasteType t) => switch (t) {
    WasteType.organik => organikPerKg,
    WasteType.anorganik => anorganikPerKg,
    WasteType.residu => 0,
  };
}

class MachineModule {
  const MachineModule({required this.name, required this.detail, required this.ok});
  final String name;
  final String detail;
  final bool ok;
}

class MachineDevice {
  const MachineDevice({
    required this.deviceId,
    required this.role,
    required this.state,
    required this.online,
    required this.lastSeen,
  });

  final String deviceId;
  final String role;
  final String state;
  final bool online;
  final DateTime? lastSeen;

  String get label => switch (role) {
    'controller' => 'ESP1 · Kontrol',
    'card_reader' => 'ESP2 · Pembaca KTP',
    _ => deviceId,
  };
}

class Machine {
  const Machine({
    required this.id,
    String? deviceId,
    required this.name,
    required this.campus,
    required this.location,
    required this.status,
    required this.lastSeen,
    required this.organicFill,
    required this.inorganicFill,
    this.residuFill = 0,
    required this.organicCmLeft,
    required this.inorganicCmLeft,
    this.residuCmLeft = 0,
    required this.temperatureC,
    required this.modules,
    this.devices = const [],
  }) : deviceId = deviceId ?? id;

  final String id;
  final String deviceId;
  final String name;
  final String campus;
  final String location;
  final MachineStatus status;
  final DateTime lastSeen;

  /// Persentase isi tong 0–100 (sensor ultrasonik).
  final int organicFill;
  final int inorganicFill;
  final int residuFill;
  final int organicCmLeft;
  final int inorganicCmLeft;
  final int residuCmLeft;
  final int temperatureC;
  final List<MachineModule> modules;
  final List<MachineDevice> devices;
}

class TelemetryLog {
  const TelemetryLog({required this.title, required this.detail, required this.time, required this.kind});
  final String title;
  final String detail;
  final DateTime time;
  final String kind; // 'rfid' | 'servo' | 'heartbeat'
}

class AppNotification {
  const AppNotification({
    required this.id,
    required this.kind,
    required this.title,
    required this.body,
    required this.createdAt,
    required this.read,
    this.tag,
    this.depositId,
    this.points,
  });

  final String id;
  final NotificationKind kind;
  final String title;
  final String body;
  final DateTime createdAt;
  final bool read;
  final String? tag;
  final String? depositId;
  final int? points;

  AppNotification markRead() =>
      AppNotification(id: id, kind: kind, title: title, body: body, createdAt: createdAt, read: true, tag: tag, depositId: depositId, points: points);
}

class LinkResult {
  const LinkResult({required this.creditedPoints, required this.creditedDeposits});
  final int creditedPoints;
  final int creditedDeposits;
}

/// Galat yang aman ditampilkan ke pengguna (tidak ada pesan teknis mentah).
class AppException implements Exception {
  const AppException(this.message, {this.field});
  final String message;
  final String? field;
  @override
  String toString() => message;
}

/// Satu halaman riwayat setoran dari server; [nextCursor] null berarti halaman terakhir.
class DepositPage {
  const DepositPage({required this.items, this.nextCursor});
  final List<Deposit> items;
  final String? nextCursor;
}

class DepositTypeStats {
  const DepositTypeStats({required this.count, required this.weightG, required this.points});
  static const zero = DepositTypeStats(count: 0, weightG: 0, points: 0);
  final int count;
  final int weightG;

  /// Hanya poin dari setoran yang sudah masuk saldo (CREDITED).
  final int points;

  DepositTypeStats operator +(DepositTypeStats other) =>
      DepositTypeStats(count: count + other.count, weightG: weightG + other.weightG, points: points + other.points);
}

/// Ringkasan seluruh riwayat dari server (bukan hanya halaman yang sudah dimuat).
class DepositStats {
  const DepositStats({required this.organik, required this.anorganik, required this.residu});
  static const empty = DepositStats(organik: DepositTypeStats.zero, anorganik: DepositTypeStats.zero, residu: DepositTypeStats.zero);
  final DepositTypeStats organik;
  final DepositTypeStats anorganik;
  final DepositTypeStats residu;

  /// `null` = semua jenis.
  DepositTypeStats of(WasteType? type) => switch (type) {
    WasteType.organik => organik,
    WasteType.anorganik => anorganik,
    WasteType.residu => residu,
    null => organik + anorganik + residu,
  };
}

/// Filter riwayat admin; dikirim ke server sehingga total dan ekspor mencakup seluruh hasil, bukan hanya halaman termuat.
class AdminHistoryFilter {
  const AdminHistoryFilter({this.type, this.machineId, this.from, this.to, this.query = ''});

  final WasteType? type;
  final String? machineId;

  /// Batas waktu absolut (inklusif).
  final DateTime? from;
  final DateTime? to;
  final String query;

  bool get isActive => type != null || machineId != null || from != null || to != null || query.trim().isNotEmpty;

  AdminHistoryFilter copyWith({
    WasteType? type,
    bool clearType = false,
    String? machineId,
    bool clearMachine = false,
    DateTime? from,
    DateTime? to,
    bool clearRange = false,
    String? query,
  }) => AdminHistoryFilter(
    type: clearType ? null : (type ?? this.type),
    machineId: clearMachine ? null : (machineId ?? this.machineId),
    from: clearRange ? null : (from ?? this.from),
    to: clearRange ? null : (to ?? this.to),
    query: query ?? this.query,
  );

  @override
  bool operator ==(Object other) =>
      other is AdminHistoryFilter &&
      other.type == type &&
      other.machineId == machineId &&
      other.from == from &&
      other.to == to &&
      other.query == query;

  @override
  int get hashCode => Object.hash(type, machineId, from, to, query);
}

/// Total seluruh hasil filter (dari server).
class AdminHistorySummary {
  const AdminHistorySummary({required this.count, required this.weightKg, required this.points});
  static const empty = AdminHistorySummary(count: 0, weightKg: 0, points: 0);
  final int count;
  final double weightKg;
  final int points;
}

class AdminHistoryPage {
  const AdminHistoryPage({required this.items, this.nextCursor, this.summary});
  final List<AdminHistoryRecord> items;
  final String? nextCursor;

  /// Hanya ada pada halaman pertama.
  final AdminHistorySummary? summary;
}

/// Hasil satu klasifikasi dari ai_service (untuk layar kamera admin).
class ClassificationResult {
  const ClassificationResult({
    required this.kelas,
    required this.confidence,
    required this.agree,
    required this.frames,
    required this.reason,
    required this.ms,
    this.kelasModel,
    this.time,
  });
  final String kelas;
  final String? kelasModel;
  final double confidence;
  final int agree;
  final int frames;

  /// ok | low_conf | unstable | cam_error
  final String reason;
  final int ms;
  final DateTime? time;

  bool get accepted => reason == 'ok';
}

class CameraInfo {
  const CameraInfo({
    required this.cameraOk,
    required this.serialOpen,
    required this.confidenceThreshold,
    required this.model,
    required this.classified,
    required this.uptimeSeconds,
    this.cameraError,
    this.last,
    this.recent = const [],
  });
  final bool cameraOk;
  final bool serialOpen;
  final double confidenceThreshold;
  final String model;
  final int classified;
  final int uptimeSeconds;
  final String? cameraError;
  final ClassificationResult? last;
  final List<ClassificationResult> recent;
}

class DailyWeight {
  const DailyWeight({required this.date, required this.weightKg, this.depositCount = 0});

  /// Tanggal kalender WIB (jam 00:00 UTC pada tanggal yang sama).
  final DateTime date;
  final double weightKg;
  final int depositCount;
}
