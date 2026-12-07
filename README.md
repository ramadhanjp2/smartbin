# SmartBIN — Aplikasi Flutter dan Backend

Aplikasi publik untuk membuat akun dengan NIK dan email, melihat saldo poin/riwayat setoran, menautkan KTP ke akun, dan memantau mesin SmartBIN. Admin bisa memantau mesin dan mengatur nilai poin.

Dokumen ini adalah **acuan kerja tim**. Baca sampai habis sebelum mulai coding, dan ikuti aturannya supaya kode kita tetap seragam dan tidak saling menimpa.

> Status saat ini: Flutter memakai API publik sebagai default (`https://api-smartbin.ramadhanjp.my.id/api/v1`). URL bisa diganti ke backend lokal lewat `--dart-define`; mock tetap tersedia untuk demo. REST telemetri, status/reset MQTT, dukungan setoran residu, foto lokal persisten, pembacaan UID NFC Android, dan alur push FCM tersedia di kode. FCM perlu konfigurasi Firebase dan kredensial server sebelum diaktifkan. Lihat [Notifikasi push FCM](#notifikasi-push-fcm).

---

## Daftar isi

1. [Sumber acuan](#sumber-acuan)
2. [Menyiapkan lingkungan](#menyiapkan-lingkungan)
3. [Menjalankan aplikasi](#menjalankan-aplikasi)
4. [Akun demo](#akun-demo)
5. [Struktur proyek](#struktur-proyek)
6. [Arsitektur dan aliran data](#arsitektur-dan-aliran-data)
7. [Aturan penulisan kode](#aturan-penulisan-kode)
8. [Panduan UI](#panduan-ui)
9. [Cara menambah fitur](#cara-menambah-fitur)
10. [Pengujian](#pengujian)
11. [Alur kerja tim](#alur-kerja-tim)
12. [Status pekerjaan](#status-pekerjaan)
13. [Backend NestJS + MySQL](#backend-nestjs--mysql)
14. [Masalah umum](#masalah-umum)

---

## Sumber acuan

Kalau ada perbedaan, urutan prioritasnya adalah sebagai berikut:

1. **PRD** — [design/stitch/04_PRD_SmartBIN_Aplikasi_Mobile_Flutter_md_code.md](design/stitch/04_PRD_SmartBIN_Aplikasi_Mobile_Flutter_md_code.md). Isinya kebutuhan fungsional (ID `FR-…`), daftar layar (`S01`–`S16`), endpoint API, dan aturan format.
2. **Desain Google Stitch** — [design/stitch/](design/stitch/). Tiap layar punya screenshot (`.png`/`.jpg`) dan HTML Tailwind aslinya (`_code.html`). Pakai HTML-nya untuk melihat warna, ukuran, dan teks yang persis.
3. **README ini** untuk aturan teknis dan konvensi kode.

Kalau desain Stitch bertentangan dengan PRD, ikuti **PRD**. Contohnya, tab ke-4 navigasi bawah adalah **Profil** sesuai PRD.

Pemetaan layar ke file kode:

| PRD | Layar | Desain Stitch | File |
| --- | --- | --- | --- |
| S01 | Onboarding | – (dari PRD) | `features/onboarding/onboarding_screen.dart` |
| S02 | Login | `09_Masuk_Akun` | `features/auth/login_screen.dart` |
| S03 | Registrasi | `10_Registrasi_Mahasiswa` | `features/auth/register_screen.dart` |
| S04 | Tautkan KTP | `01_Tautkan_KTM` | `features/card/link_ktp_screen.dart` |
| S05 | Beranda | `08_Beranda`, `11_Memuat_Data` | `features/home/home_screen.dart` |
| S06 | Riwayat | `05_Riwayat_Setoran` | `features/history/history_screen.dart` |
| S07 | Detail setoran | `02_Detail_Transaksi_Setoran` | `features/history/deposit_detail_screen.dart` |
| S08 | Daftar mesin | `06_Status_Mesin` | `features/machines/machines_screen.dart` |
| S10 | Notifikasi | `07_Notifikasi` | `features/notifications/notifications_screen.dart` |
| S11 | Profil | `12_Profil_Pengguna` | `features/profile/profile_screen.dart` |
| S12 | Nilai poin & panduan | – (dari PRD) | `features/profile/rates_guide_screen.dart` |
| S16 | Admin | `13_Admin_Dashboard_Status_Mesin` | `features/admin/admin_dashboard_screen.dart` |

---

## Menyiapkan lingkungan

| Kebutuhan | Versi yang dipakai |
| --- | --- |
| Flutter | **3.47.6** (channel stable) |
| Dart | 3.13.5 |
| Android | minimal Android 8.0 (API 26) |
| JDK | JDK bawaan Android Studio (`Android Studio\jbr`) |

Semua anggota tim **harus memakai versi Flutter yang sama** supaya `pubspec.lock` tidak berubah-ubah. Cek dengan `flutter --version`.

### Wajib: letakkan Flutter SDK di path tanpa spasi

Flutter versi ini gagal build kalau **path SDK-nya mengandung spasi**, misalnya `D:\Polijesip\APK MOBILE\flutter`. Error yang muncul:

```
'D:\Polijesip\APK' is not recognized as an internal or external command
Building native assets for package:objective_c failed.
```

Solusi permanen: pindahkan folder SDK ke path tanpa spasi, misalnya `C:\flutter`, lalu perbarui entri Flutter di PATH Windows.

Kalau belum sempat memindahkan SDK, pakai drive virtual sementara:

```powershell
subst S: "D:\Polijesip\APK MOBILE"
cd S:\smartbin
S:\flutter-develop\flutter\bin\flutter.bat run
# setelah selesai:
subst S: /D
```

Dengan cara ini, selalu panggil `flutter.bat` lewat path lengkap `S:\...`. Perintah `flutter` biasa tetap mengarah ke SDK di path yang ada spasinya.

Untuk build Android, path project dan `flutter.sdk` di `android/local.properties` juga harus memakai drive yang sama. Jika project dibuka lewat `S:`, sementara `flutter.sdk` masih menunjuk ke `D:\Polijesip\APK MOBILE\...`, Gradle dapat menghilangkan asset Flutter dari APK release. Contoh build release yang menyamakan path dan membundel seluruh font Material Icons:

```powershell
subst S: "D:\Polijesip\APK MOBILE"
Set-Location S:\smartbin
$localProperties = "android\local.properties"
$original = [IO.File]::ReadAllText($localProperties)
try {
  $updated = [regex]::Replace($original, '(?m)^flutter\.sdk=.*$', 'flutter.sdk=S:\flutter-develop\flutter')
  [IO.File]::WriteAllText($localProperties, $updated)
  & "S:\flutter-develop\flutter\bin\flutter.bat" build apk --release --no-tree-shake-icons --dart-define=FCM_ENABLED=true
  if ($LASTEXITCODE -ne 0) { throw "Flutter release build failed with exit code $LASTEXITCODE" }
} finally {
  [IO.File]::WriteAllText($localProperties, $original)
  Set-Location D:\
  subst S: /D
}
```

### JAVA_HOME

Kalau muncul `JAVA_HOME is not set`, arahkan ke JDK bawaan Android Studio:

```powershell
$env:JAVA_HOME = 'D:\Polijesip\Android Studio\jbr'   # sesuaikan dengan lokasi di laptopmu
```

Atau jalankan `flutter config --jdk-dir="<path ke jbr>"` sekali saja.

### Langkah pertama setelah clone

```powershell
flutter pub get
flutter analyze      # harus "No issues found!"
flutter test         # semua harus lulus
```

---

## Menjalankan aplikasi

| Target | Perintah | Catatan |
| --- | --- | --- |
| HP Android | `flutter run` | Memakai API publik default. Aktifkan USB debugging di HP. |
| Chrome | `flutter run -d chrome` | Memakai API publik default. Tekan F12 → ikon HP untuk ukuran ponsel. |

Pilih API lokal dengan `--dart-define=API_BASE_URL=...`, atau jalankan mode mock dengan `--dart-define=SMARTBIN_USE_MOCK=true`. Panduan alamat lokal ada di [Menyambungkan aplikasi ke API](#menyambungkan-aplikasi-ke-api).

Saat aplikasi berjalan: tekan `r` untuk hot reload, `R` untuk hot restart, dan `q` untuk keluar.

Pemindaian NFC nyata hanya tersedia di ponsel Android yang mendukung NFC. Pada saat pengembangan desktop/web tidak ada pembacaan kartu; jalankan aplikasi di HP untuk menguji. Aplikasi hanya membaca UID NFC, bukan data identitas e-KTP. Keberhasilan bergantung pada apakah chip e-KTP dan ponsel mengekspos UID; cocokkan hasilnya dengan UID yang dibaca PN532 mesin sebelum dipakai di produksi.

---

## Akun demo

Mode mock memakai data dari [lib/data/mock_smartbin_repository.dart](lib/data/mock_smartbin_repository.dart) dan kembali ke awal setiap kali aplikasi di-restart. Aktifkan dengan `--dart-define=SMARTBIN_USE_MOCK=true`. Mode default memakai API publik sehingga akun demo mock di tabel ini tidak berlaku di server.

| Peran | Login | Kata sandi | Kondisi awal |
| --- | --- | --- | --- |
| Pengguna demo | NIK `1234567890123456` atau email `ramadhan@example.com` | `smartbin123` | KTP belum tertaut, saldo 1.450, ada 120 poin tertahan dari 2 setoran |
| Admin | `admin@smartbin.id` (pilih tab **Admin / Teknisi**) | `admin1234` | 4 mesin: Siap, Penuh, Gangguan, Offline |

Skenario yang bisa dicoba:

- **Gagal login:** pada mode mock, sandi salah 5 kali mengunci login selama 5 menit. Backend asli mengunci setelah `LOGIN_MAX_ATTEMPTS` percobaan (default 3) selama 5 menit.
- **Tautkan KTP:** dari banner Beranda pilih Tautkan Sekarang, lalu Mulai Pindai NFC pada HP Android dengan NFC. Mode API menautkan UID kartu yang terbaca ke backend; mode mock menggunakan data demo dan mengkreditkan 120 poin tertahan.
- **Registrasi baru:** daftar dengan NIK 16 digit, nama, email umum, dan kata sandi. Setelah daftar, aplikasi membuka layar tautkan KTP.
- **Admin:** pilih Unit #04 yang berstatus Gangguan untuk mencoba tombol reset.

---

## Struktur proyek

```
lib/
├── main.dart                     # entry point: ProviderScope, tema, router, locale id_ID
├── core/                         # dipakai lintas fitur, tidak berisi logika bisnis
│   ├── format/formatters.dart    # Fmt: format poin, kg, waktu WIB — WAJIB dipakai
│   ├── router/
│   │   ├── app_router.dart       # semua rute + aturan redirect (login, onboarding, admin)
│   │   └── main_shell.dart       # bottom navigation 4 tab
│   ├── theme/app_theme.dart      # warna (AppPalette), font, tema terang & gelap
│   └── widgets/common.dart       # komponen UI bersama (kartu, pill, skeleton, error, dll.)
├── data/                         # lapisan data
│   ├── models.dart               # model: AppUser, Deposit, Machine, Rates, dll.
│   ├── smartbin_repository.dart  # INTERFACE (kontrak) ke backend
│   ├── mock_smartbin_repository.dart  # implementasi mock (data palsu)
│   └── nfc_reader.dart           # pembacaan UID NFC Android + implementasi mock
├── state/providers.dart          # semua provider Riverpod (auth, data, preferensi)
└── features/<fitur>/             # satu folder per fitur, berisi layar & widget khususnya
    ├── auth/  card/  home/  history/  machines/
    └── notifications/  onboarding/  profile/  admin/

> Layar besar (admin, profil, login, tautkan KTP) dipecah memakai `part`/`part of`: widget privatnya tinggal di berkas samping, misalnya `admin_management_summary.dart`, dan tetap satu library dengan layar utamanya. Tambahkan widget baru ke berkas yang sesuai, bukan ke layar utama.

design/stitch/                    # desain Stitch + PRD (referensi, jangan diubah)
test/
├── widget_test.dart              # unit test formatter
├── app_flow_test.dart            # test alur utama + screenshot
└── goldens/                      # screenshot hasil test (acuan visual)
```

---

## Arsitektur dan aliran data

```
Layar (features/)  →  Provider (state/)  →  Repository (data/)  →  Backend REST / Mock
     ConsumerWidget      Riverpod             interface              /api/v1
```

Aturan yang **tidak boleh dilanggar**:

1. **Layar tidak boleh memanggil HTTP atau API langsung.** Layar hanya membaca provider, dan provider memanggil `SmartbinRepository`.
2. **Aplikasi tidak menghitung poin sendiri** (NFR-04). Semua angka poin berasal dari API. Rumus di layar Detail Setoran hanya menampilkan data dari server.
3. **NIK dan UID kartu tidak boleh disimpan mentah atau di-log.** Backend menyimpan HMAC NIK/UID dengan secret berbeda; UID dari NFC hanya diteruskan sekali ke `repository.linkCard(uid)`.
4. **Tidak ada rahasia di dalam aplikasi**: tidak ada API key broker MQTT dan tidak ada secret HMAC.
5. **Aplikasi tidak bicara ke MQTT atau mesin.** Semua lewat backend REST.

### Teknologi

| Kebutuhan | Paket |
| --- | --- |
| State management | `flutter_riverpod` 3.x |
| Navigasi | `go_router` 18.x |
| Format tanggal/angka | `intl` (locale `id_ID`) |
| Font | `google_fonts` (Plus Jakarta Sans, dibundel di folder `google_fonts/`, tanpa unduhan runtime) |
| Preferensi lokal | `shared_preferences` (tema, onboarding, notifikasi) |

Tambahkan paket baru hanya setelah **disepakati tim**, dan cek dulu kompatibilitasnya dengan Flutter 3.47.

> **google_fonts 9.x:** jangan pakai `GoogleFonts.xxxTextTheme(...)` karena tipenya bentrok dengan `TextTheme` Flutter. Pakai `GoogleFonts.plusJakartaSans(...)` (TextStyle) seperti di `app_theme.dart`.

### Provider yang tersedia (`state/providers.dart`)

| Provider | Isi |
| --- | --- |
| `authProvider` | sesi login: `login`, `register`, `logout`, `linkCard`, `unlinkCard`, `updateName` |
| `currentUserProvider` | user yang sedang login (`AppUser?`) |
| `pointsSummaryProvider` | saldo, poin tertahan, ringkasan bulan ini |
| `depositsProvider(type)` | riwayat setoran (`null` = semua jenis) |
| `depositDetailProvider(id)` | detail satu setoran |
| `ratesProvider` | nilai poin per kg (fallback ke nilai tersimpan kalau gagal) |
| `machinesProvider`, `telemetryProvider(id)` | status mesin dan log telemetri |
| `notificationsProvider`, `unreadCountProvider` | notifikasi dan jumlah yang belum dibaca |
| `themeModeProvider`, `onboardingSeenProvider`, `notificationSoundProvider` | preferensi perangkat |

Setelah aksi tulis (misalnya tautkan KTP), muat ulang data dengan `ref.invalidate(xxxProvider)`.

---

## Aturan penulisan kode

### Umum

- Kode harus lolos `flutter analyze` **tanpa warning** sebelum di-push.
- Format dengan `dart format lib test`. Lebar baris **150** sudah diatur di `analysis_options.yaml`, jadi hasilnya sama di semua laptop.
- Nama class, variabel, dan fungsi dalam **bahasa Inggris** (`DepositTile`, `heldPoints`).
- **Semua teks yang tampil ke pengguna dalam bahasa Indonesia** (`'Tautkan Sekarang'`).
- Komentar boleh dalam bahasa Indonesia. Tulis seperlunya, untuk menjelaskan *kenapa*, bukan *apa*.
- Sertakan ID PRD di komentar kalau kode memenuhi aturan khusus, contoh: `// FR-AUTH-04: cache dibersihkan saat logout`.

### Format data — WAJIB lewat `Fmt`

Jangan memformat angka atau tanggal sendiri. Selalu pakai [lib/core/format/formatters.dart](lib/core/format/formatters.dart):

| Data | Fungsi | Hasil |
| --- | --- | --- |
| Poin | `Fmt.points(1450)` | `1.450` |
| Poin bertanda | `Fmt.signedPoints(120)` | `+120` |
| Berat (API dalam gram) | `Fmt.kg(1200)` | `1,20` |
| Jam | `Fmt.time(t)` | `10:15 WIB` |
| Tanggal | `Fmt.date(t)` / `Fmt.dateTime(t)` | `24 Okt 2026` / `24 Okt 2026, 10:15 WIB` |
| Judul grup hari | `Fmt.dayHeader(t, now)` | `Hari Ini, 24 Okt 2026` |

Waktu dari API berformat UTC dan `Fmt` yang mengonversinya ke WIB. Waktu setoran yang ditampilkan adalah `deviceTime` (jam RTC mesin), **bukan** `receivedAt`.

Zona waktu tampilan aplikasi dan log API adalah `Asia/Jakarta` (WIB/UTC+7). Timestamp API dan penyimpanan database tetap memakai UTC agar kontrak antarservice dan urutan waktu tetap konsisten; Flutter mengonversi waktu ke WIB saat menampilkan tanggal/jam, termasuk filter tanggal dan ringkasan harian.

### Penamaan file

- `snake_case.dart`. Layar diakhiri `_screen.dart`, contoh `history_screen.dart`.
- Widget yang hanya dipakai di satu layar ditulis sebagai class privat (`_NamaWidget`) di file layar itu.
- Widget yang dipakai di dua fitur atau lebih dipindah ke `core/widgets/common.dart`.

### Penanganan error

- Lempar `AppException('pesan untuk pengguna')` dari repository. Pakai `field:` untuk error per kolom form.
- Di layar, tampilkan pesannya dengan `errorText(e)` atau `ErrorView`. **Jangan pernah menampilkan pesan teknis mentah** (stack trace, kode HTTP).

---

## Panduan UI

Semua nilai berasal dari desain Stitch dan sudah tersedia di tema. **Jangan menulis kode warna hex langsung di layar.**

### Warna

Ambil warna lewat `context.palette`. Warna ini otomatis menyesuaikan mode gelap.

| Token | Terang | Dipakai untuk |
| --- | --- | --- |
| `brand` | `#1B5E20` | tombol utama, aksen |
| `textPrimary` | `#1B5E20` | judul, angka penting |
| `textSecondary` | `#2E4732` | teks isi |
| `textMuted` | `#527357` | keterangan, label kecil |
| `background` | `#F0FDF1` | latar layar |
| `card` / `cardMuted` | `#FFFFFF` / `#E8F5E9` | kartu / kotak di dalam kartu |
| `accentSoft` | `#A5D6A7` | chip aktif, latar ikon |
| `success` / `warning` / `error` | `#388E3C` / `#F57C00` / `#D32F2F` | status |

Palet acuan: `#E8F5E9`, `#A5D6A7`, `#66BB6A`, `#1B5E20`.

### Teks

Ambil gaya teks lewat `context.text`, misalnya `context.text.headlineLarge`. Ukurannya sudah mengikuti token Stitch: `display-lg` 40, `headline-lg-mobile` 26, `headline-md` 22, `headline-sm` 18, `body-lg` 16, `body-md` 14, `body-sm` 12, `label-*` 11–14.

### Komponen bersama (`core/widgets/common.dart`)

| Komponen | Kegunaan |
| --- | --- |
| `SmartbinAppBar` | app bar standar: logo, judul, lonceng notifikasi, avatar |
| `EyebrowAppBar` | app bar halaman login, daftar, dan admin |
| `SectionCard` | kartu putih membulat (radius 24) dengan border tipis |
| `IconTile` | ikon di dalam kotak membulat |
| `StatusPill` | label status (`PillTone.success / warning / error / neutral / brand`) |
| `SectionHeader` | judul bagian + ikon + aksi di kanan |
| `Skeleton`, `SkeletonCard`, `SkeletonList` | tampilan saat memuat |
| `ErrorView` | pesan error + tombol **Coba lagi** |
| `EmptyView` | tampilan saat data kosong |
| `FillBar` | bar kapasitas tong (warna otomatis sesuai persen) |
| `showSnack(context, msg)` | snackbar standar |

### Aturan layar (dari PRD)

- **Loading** memakai skeleton, **bukan** spinner layar penuh.
- **Error** menampilkan pesan singkat dan tombol Coba lagi.
- Setiap daftar punya **tampilan kosong**.
- Layar data mendukung **pull-to-refresh** (`RefreshIndicator`).
- Layout harus muat di lebar **360–430 dp** dan dengan ukuran font sistem sampai **130%**.
- Tombol yang hanya berupa ikon wajib diberi `tooltip` atau `Semantics` untuk pembaca layar.

Pola standar menampilkan data async:

```dart
switch (ref.watch(depositsProvider(null))) {
  AsyncValue(:final value?) when value.isEmpty => const EmptyView(...),
  AsyncValue(:final value?) => DaftarSetoran(value),
  AsyncValue(:final error?) => ErrorView(error: error, onRetry: () => ref.invalidate(depositsProvider(null))),
  _ => const SkeletonList(),
}
```

---

## Cara menambah fitur

Contoh: menambah layar **Katalog Reward (S13)**.

1. **Model** — tambahkan `Reward` di `data/models.dart`.
2. **Kontrak** — tambahkan method di `SmartbinRepository`, misalnya `Future<List<Reward>> rewards();`. Ikuti endpoint di PRD (`GET /rewards`).
3. **Mock** — implementasikan method itu di `MockSmartbinRepository` dengan data palsu dan `await _delay();`.
4. **Provider** — tambahkan `rewardsProvider` di `state/providers.dart`.
5. **Layar** — buat `features/rewards/rewards_screen.dart`. Pakai komponen bersama dan pola async di atas.
6. **Rute** — daftarkan di `core/router/app_router.dart`. Kalau jadi tab baru, tambahkan juga di `main_shell.dart`.
7. **Test** — tambahkan skenario di `test/app_flow_test.dart`, lalu perbarui screenshot.
8. **Cek** — jalankan `flutter analyze` dan `flutter test`, keduanya harus bersih.

### Menyambungkan ke backend sungguhan

Integrasi API kini tersedia melalui `ApiSmartbinRepository`; lihat [Menyambungkan aplikasi ke API](#menyambungkan-aplikasi-ke-api) untuk memilih base URL. Layar tidak perlu diubah saat base URL diganti. Hal yang sama berlaku untuk NFC: buat implementasi `NfcReader` dengan `flutter_nfc_kit`, lalu ganti `nfcReaderProvider`.

### Menyambungkan aplikasi ke API

Repository API otomatis menjadi default. Base URL publik bawaan adalah `https://api-smartbin.ramadhanjp.my.id/api/v1`. Ganti hanya nilai `API_BASE_URL` ketika menjalankan atau membangun aplikasi—jangan tambahkan `/` di akhir:

```powershell
# API publik (default; nilai eksplisit juga didukung)
flutter run --dart-define=API_BASE_URL=https://api-smartbin.ramadhanjp.my.id/api/v1

# Android Emulator: port 3000 diarahkan ke komputer host melalui 10.0.2.2
flutter run --dart-define=API_BASE_URL=http://10.0.2.2:3000/api/v1

# HP fisik: ganti alamat IP dengan IP LAN komputer yang menjalankan backend
flutter run --dart-define=API_BASE_URL=http://192.168.1.10:3000/api/v1

# Browser di komputer yang menjalankan backend
flutter run -d chrome --dart-define=API_BASE_URL=http://localhost:3000/api/v1

# Demo UI dengan data mock
flutter run --dart-define=SMARTBIN_USE_MOCK=true
```

Build APK dengan pilihan URL yang sama:

```powershell
flutter build apk --dart-define=API_BASE_URL=https://api-smartbin.ramadhanjp.my.id/api/v1
```

Token akses dan refresh disimpan menggunakan `flutter_secure_storage`, lalu sesi dicoba dipulihkan saat aplikasi dibuka kembali. Android release hanya mengizinkan koneksi HTTPS; HTTP cleartext untuk alamat lokal diaktifkan **khusus manifest debug**, bukan APK release. Untuk HP fisik, pastikan backend mendengarkan di `0.0.0.0`, firewall membuka port API, dan HP berada pada jaringan yang dapat menjangkau komputer. Chrome juga memerlukan konfigurasi CORS backend yang mengizinkan origin aplikasi.

API publik `/api/v1/health` telah diverifikasi merespons. Akun tetap harus terdaftar pada backend tersebut. Pembacaan UID NFC Android sudah aktif (lihat [Uji pemindaian NFC e-KTP](#uji-pemindaian-nfc-e-ktp)); mesin harus mengirim UID KTP yang sama dengan yang ditautkan ke backend. Endpoint telemetri dan status realtime tersedia di backend.

### Notifikasi push FCM

Push hanya aktif setelah konfigurasi Firebase dipasang. Alur ini mendukung Android/iOS, notifikasi saat aplikasi di latar depan, pembukaan detail setoran dari notifikasi, serta sinkronisasi/penghapusan token pada login/logout dan pengaturan notifikasi.

1. Buat project Firebase, daftarkan aplikasi Android dengan application ID `com.example.smartbin`, lalu unduh `google-services.json` ke `android/app/`.
2. Daftarkan bundle ID iOS dari Xcode project, tambahkan `GoogleService-Info.plist` ke target `Runner`, aktifkan capability **Push Notifications** pada target Runner di Xcode, dan unggah APNs authentication key di Firebase Console untuk push iOS.
3. Aktifkan Firebase Cloud Messaging pada project tersebut. File konfigurasi aplikasi hanya untuk klien; jangan memasukkan kredensial service account server ke aplikasi.
4. Jalankan aplikasi dengan `--dart-define=FCM_ENABLED=true`. Tanpa flag ini push dinonaktifkan sehingga build/demo yang belum dikonfigurasi tetap dapat berjalan.
5. Untuk backend, atur `FIREBASE_PROJECT_ID` dan kredensial Google Application Default Credentials (ADC). Pada server non-Google, isi `GOOGLE_APPLICATION_CREDENTIALS` dengan path file service account yang disimpan aman di server/container; jangan commit file tersebut atau mengirimkannya ke klien.
6. Terapkan [`20261104_fcm_push_devices.sql`](backend/docs/migrations/20261104_fcm_push_devices.sql) satu kali pada database production sebelum deploy backend yang baru. Setoran yang sudah tercatat dan setoran tertahan yang baru dikreditkan akan membuat notifikasi inbox dan mengirim push jika FCM backend sudah dikonfigurasi.

Token perangkat disimpan per pengguna dan token invalid dihapus setelah FCM menolaknya. Pengaturan push di halaman Profil/Notifikasi juga menonaktifkan pendaftaran token pada backend.

---

## Pengujian

```powershell
flutter test                                   # jalankan semua test
flutter test --update-goldens                  # perbarui screenshot di test/goldens/
```

- `test/widget_test.dart` menguji format poin, kg, dan WIB.
- `test/app_flow_test.dart` menjalankan alur nyata dengan repository mock: onboarding, login NIK, semua tab, tautkan KTP, registrasi publik, admin, dan cek tidak ada layout terpotong di lebar 360 dp.
- Screenshot di `test/goldens/` dipakai sebagai **acuan visual**. Kalau kamu sengaja mengubah tampilan, jalankan `--update-goldens` dan sertakan PNG yang berubah di commit supaya teman bisa melihat perubahannya. Screenshot ini memakai font Roboto, jadi wajar kalau berbeda sedikit dari aplikasi asli.

Aturan: **jangan push kode yang membuat test gagal.** Kalau test perlu diubah karena perilaku memang berubah, jelaskan alasannya di pesan commit.

---

## Alur kerja tim

> Repository: https://github.com/ramadhanjp2/smartbin — clone dengan `git clone https://github.com/ramadhanjp2/smartbin.git`, lalu ikuti [Langkah pertama setelah clone](#langkah-pertama-setelah-clone).

### Pembagian kerja

Satu orang memegang satu fitur (satu folder di `features/`). Ini mengurangi konflik. File di bawah ini **dipakai bersama**, jadi beri tahu tim sebelum mengubahnya:

- `core/theme/app_theme.dart`, `core/widgets/common.dart`
- `core/router/app_router.dart`
- `data/models.dart`, `data/smartbin_repository.dart`
- `state/providers.dart`
- `pubspec.yaml`

### Branch

- `main` selalu dalam kondisi bisa di-build dan semua test lulus. **Jangan commit langsung ke `main`.**
- Buat branch per tugas:
  - `feat/<nama-fitur>` — fitur baru, contoh `feat/reward-katalog`
  - `fix/<masalah>` — perbaikan bug, contoh `fix/riwayat-filter-tanggal`
  - `chore/<hal>` — konfigurasi, dependensi, dokumentasi

### Pesan commit

Format: `<jenis>: <ringkasan singkat>`, ditulis dalam bahasa Indonesia.

```
feat: tambah layar katalog reward (S13)
fix: tanggal riwayat tidak dikonversi ke WIB
chore: naikkan versi go_router
```

### Sebelum membuat Pull Request

- [ ] `flutter analyze` → No issues found
- [ ] `flutter test` → semua lulus
- [ ] Sudah dicoba di HP atau Chrome, mode terang **dan** gelap
- [ ] Teks UI berbahasa Indonesia, angka dan tanggal lewat `Fmt`
- [ ] Tidak ada warna hex baru di layar (pakai `context.palette`)
- [ ] Screenshot golden diperbarui kalau tampilan berubah
- [ ] Deskripsi PR menyebut ID PRD yang dikerjakan (mis. `FR-HIST-02`)

Minimal satu teman me-review sebelum PR di-merge.

---

## Status pekerjaan

| Area | Status | Catatan |
| --- | --- | --- |
| Semua layar Rilis 1 (S01–S08, S10–S12) | ✅ Selesai (mock) | Sesuai desain Stitch |
| Dashboard admin (S16) | 🟡 API tersedia | Ubah nilai poin, reset MQTT, log telemetri; bergantung pada backend/broker |
| Tema terang / gelap / sistem | ✅ Selesai | Tersimpan di perangkat |
| Login, registrasi, validasi form | ✅ Terhubung API | Mode mock tersedia melalui `SMARTBIN_USE_MOCK=true` |
| Pemindaian UID NFC e-KTP (Android) | 🟡 Implementasi aktif | Membaca UID NFC-A asli; perlu diuji dengan kartu e-KTP dan pembaca mesin yang digunakan |
| Backend REST NestJS + MySQL (`/api/v1`) | 🟡 MVP tersedia | API publik default; URL lokal dapat dipilih via `API_BASE_URL` |
| Token di secure storage + refresh token | ✅ Selesai | `flutter_secure_storage`; sesi dipulihkan saat aplikasi dibuka |
| Push notification | 🟡 Implementasi siap konfigurasi | Registrasi FID, push setoran, dan notifikasi foreground tersedia; perlu konfigurasi Firebase klien, kredensial ADC backend, dan migrasi tabel perangkat |
| Status mesin realtime | ✅ Selesai | SSE `/machines/realtime` + polling cadangan 60 detik; berhenti saat layar tidak tampil |
| Riwayat berhalaman | ✅ Selesai | Setoran dimuat 20 per halaman (cursor); total dan ringkasan dari `/deposits/stats`. Riwayat admin 50 per halaman |
| Cache offline 50 riwayat | ⏳ Belum | `drift` atau `hive` (FR-HIST-04) |
| Banner offline otomatis | ⏳ Belum | `connectivity_plus` |
| Flavor `mock` / `dev` / `prod` | ⏳ Belum | |
| Reward, voucher, leaderboard (S13–S15) | 🔜 Rilis 2 | |
| Detail mesin & petunjuk arah (S09) | 🔜 Rilis 2 | |

Perbarui tabel ini setiap kali menyelesaikan atau mulai mengerjakan sesuatu, supaya semua orang tahu siapa mengerjakan apa.

### Uji pemindaian NFC e-KTP

1. Pastikan HP Android memiliki NFC dan NFC diaktifkan pada Pengaturan.
2. Masuk ke **Profil → Scan / Tautkan KTP**, aktifkan sakelar NFC di aplikasi, lalu pilih **Mulai Pindai NFC**.
3. Tempelkan e-KTP ke area NFC pada bagian belakang HP sampai aplikasi mendeteksi kartu.
4. Pastikan UID yang dipakai firmware mesin sama byte-for-byte dengan UID aplikasi. Keduanya dinormalisasi sebagai rangkaian byte hex huruf besar tanpa pemisah sebelum backend membuat HMAC.

Pemindaian standar ini tidak membaca NIK atau data pribadi dari chip dan bukan autentikasi kriptografis kartu. Tidak semua model e-KTP/ponsel membuka UID yang sama; jika chip tidak mengekspos UID melalui NFC Android, diperlukan metode pembaca/perangkat lain yang disepakati bersama firmware.

---

## Backend NestJS + MySQL

Backend berada di [`backend/`](backend/) dan menggunakan NestJS: MySQL 8.4 menyimpan akun, kartu, metadata/master mesin, transaksi, ledger, tarif, sesi, dan notifikasi; MongoDB 8 menyimpan event MQTT, snapshot status mesin terkini, serta riwayat command. MongoDB menjadi sumber kebenaran untuk status, kapasitas, jarak sensor, dan heartbeat; endpoint daftar mesin menggabungkan snapshot MongoDB dengan metadata mesin MySQL. API memakai prefix `/api/v1`. Identitas awal aplikasi tetap NIK 16 digit yang disimpan sebagai HMAC berkunci, tanpa NIM atau relasi kampus. Aplikasi lintas lokasi hanya menggunakan endpoint REST/SSE backend dan tidak menyimpan kredensial broker MQTT.

### Menjalankan dengan Docker Compose

Prasyarat: Docker Engine dan Docker Compose.

```powershell
cd backend
Copy-Item .env.example .env
```

Ganti seluruh nilai `replace-with-...` di `backend/.env` dengan secret unik. Jangan commit `.env`. Kemudian bangun dan jalankan API serta database:

```powershell
docker compose up --build -d
```

API tersedia di `http://localhost:3000/api/v1`; endpoint kesehatan di `/api/v1/health`. Lihat log API dengan `docker compose logs -f api`. `NIK_HMAC_SECRET` harus tetap sama sepanjang masa akun digunakan, karena pergantian kunci tanpa proses migrasi akan membuat login NIK tidak cocok. Saat `DB_SYNCHRONIZE=true`, TypeORM membuat/memperbarui tabel untuk pengembangan lokal. **Jangan aktifkan `DB_SYNCHRONIZE` di production**; terapkan migrasi yang telah ditinjau. Sebelum deploy backend publik, tinjau dan jalankan [`20261027_public_nik_accounts.sql`](backend/docs/migrations/20261027_public_nik_accounts.sql) untuk menambahkan NIK hash, indeks MySQL, serta menghapus kolom legacy `nim`/`campus`. Seed nilai poin awal dan dua mesin demo (`bin-01` dan `bin-02`, sesuai pemetaan gateway contoh):

```powershell
Get-Content -Raw docs/seed.sql | docker compose exec -T mysql mysql -usmartbin -psmartbin smartbin
```

### Redeploy backend pada server terpisah

Jalankan perintah berikut di server Linux melalui SSH, dari checkout repository pada branch `main`. Jangan menimpa `.env` server dengan `.env.example`; pertahankan secret dan konfigurasi database, broker, serta URL publik yang sudah aktif.

```bash
cd /path/ke/smartbin/backend
git status --short
git fetch origin
git pull --ff-only origin main
```

Sebelum migrasi, salin `.env` sebagai cadangan di lokasi aman dan buat backup database. Pastikan `DB_SYNCHRONIZE=false` di `.env` production dan semua secret production tetap sama. Backend API sekarang membaca `.env` dari bind mount, jadi file itu harus ada di direktori `backend` pada host sebelum Compose dijalankan; jangan membagikan atau memasukkan `.env`/backup ke Git.

```bash
env_backup="$HOME/smartbin-backend.env.$(date +%Y%m%d-%H%M%S).backup"
cp .env "$env_backup"
chmod 600 "$env_backup"
docker compose exec -T mysql sh -c 'exec mysqldump -uroot -p"$MYSQL_ROOT_PASSWORD" "$MYSQL_DATABASE"' > "smartbin-db-$(date +%Y%m%d-%H%M%S).sql"
```

Jika migrasi identitas NIK lama `20261027_public_nik_accounts.sql` belum pernah diterapkan, tinjau lalu jalankan sekali lebih dahulu. Kemudian jalankan migrasi schema MQTT v2 berikut satu kali; migrasi ini menambah status/kolom kapasitas dan jarak sensor serta tipe setoran `RESIDU`:

```bash
docker compose exec -T mysql sh -c 'exec mysql -uroot -p"$MYSQL_ROOT_PASSWORD" "$MYSQL_DATABASE"' < docs/migrations/20261031_mqtt_v2_alignment.sql
```

Sebelum deploy backend FCM, tinjau dan jalankan migrasi token perangkat satu kali:

```bash
docker compose exec -T mysql sh -c 'exec mysql -uroot -p"$MYSQL_ROOT_PASSWORD" "$MYSQL_DATABASE"' < docs/migrations/20261104_fcm_push_devices.sql
```

Jika mengaktifkan pengiriman push di server, simpan service account di lokasi yang tidak berada di repository, atur `FIREBASE_PROJECT_ID` dan `GOOGLE_APPLICATION_CREDENTIALS` pada `.env`, lalu pastikan file tersebut tersedia di dalam container API. Backend tetap menyimpan notifikasi inbox walau FCM belum dikonfigurasi.

Jalankan migrasi tabel pemetaan device sebelum deploy API. Pada database yang sudah berisi mesin, pastikan kode `bin-01` tersedia sebelum migrasi agar pemetaan otomatis terisi:

```bash
docker compose exec -T mysql sh -c 'exec mysql -uroot -p"$MYSQL_ROOT_PASSWORD" "$MYSQL_DATABASE"' < docs/migrations/20261110_machine_devices.sql
```

Migrasi menautkan `esp1` sebagai `CONTROLLER` dan `esp2` sebagai `CARD_READER` ke mesin fisik `bin-01`. Pada instalasi baru, jalankan `docs/seed.sql` setelah migrasi untuk membuat mesin dan pemetaan demo. Setelah backup dan migrasi yang diperlukan sukses, build dan recreate **hanya API** agar MySQL, MongoDB, serta volume foto/telemetri tetap berjalan:

```bash
mkdir -p logs
docker compose up -d --build --force-recreate api
docker compose ps
docker compose logs --tail=100 api
tail -n 100 logs/api.log
curl --fail https://api-smartbin.ramadhanjp.my.id/api/v1/health
```

Pastikan snapshot status terbaru sudah ada di MongoDB dan API baru berfungsi sebelum menghapus kolom telemetry lama dari MySQL. Setelah versi API baru aktif, jalankan migrasi pembersihan berikut satu kali; migrasi ini menghapus kolom status/kapasitas/jarak/heartbeat dari tabel `machines` beserta indeks yang bergantung pada kolom-kolom tersebut, tetapi mempertahankan `id`, `code`, `name`, `location`, serta relasi setoran. MySQL otomatis menyesuaikan indeks saat kolom dihapus. Nilai kolom MySQL yang dihapus tidak dapat dipulihkan kecuali dari backup:

```bash
docker compose exec -T mysql sh -c 'exec mysql -uroot -p"$MYSQL_ROOT_PASSWORD" "$MYSQL_DATABASE"' < docs/migrations/20261031_mongodb_machine_telemetry.sql
```

Terakhir, jalankan migrasi performa satu kali. Migrasi ini menambah indeks `deposits(uid_hash, status)` untuk pencarian setoran tertahan saat KTP ditautkan, indeks `refresh_sessions(expires_at)`, dan kolom `deposits.has_photo` (NULL = belum diperiksa; diisi otomatis oleh API sehingga daftar riwayat tidak memeriksa filesystem per baris):

```bash
docker compose exec -T mysql sh -c 'exec mysql -uroot -p"$MYSQL_ROOT_PASSWORD" "$MYSQL_DATABASE"' < docs/migrations/20261101_performance_indexes.sql
```

Tambahkan juga `TRUST_PROXY=1` ke `.env` server bila API berada di belakang satu reverse proxy (lihat `.env.example`); tanpa itu pembatas laju (throttler) memakai IP proxy dan semua klien berbagi satu kuota. Port MySQL dan MongoDB di Compose kini hanya mendengarkan `127.0.0.1`; ubah `DB_BIND_ADDRESS` di `.env` bila memang perlu akses dari host lain.
```

Setelah migrasi, cek `GET /api/v1/machines` dan log API sekali lagi.

Jika pengecekan gagal, periksa log API dan konfigurasi `.env` sebelum mengambil tindakan pemulihan. Jangan gunakan `docker compose down -v`: perintah itu menghapus volume data persisten.

Untuk memberi akun admin, daftar lebih dulu lewat API, lalu ubah role akun yang memang berwenang melalui MySQL:

```sql
UPDATE users SET role = 'admin' WHERE email = 'admin@example.com';
```

ESP1 (controller mekanik) dan ESP2 (card reader) memakai koneksi dan credential MQTT terpisah, tetapi terdaftar pada satu mesin fisik melalui tabel MySQL `machine_devices`. ESP2 mengirim validasi kartu; ESP1 mengirim sensor dan setoran. Backend hanya menerima jenis telemetry yang sesuai dengan role device, menyimpan status setiap ESP secara terpisah, dan memakai snapshot ESP1 untuk status serta kapasitas mesin. Endpoint REST ingest dengan `X-Machine-Api-Key` tetap tersedia untuk kompatibilitas dan tidak boleh dipanggil dari aplikasi mobile. UID mentah diproses hanya untuk HMAC; MQTT mengirim HMAC-SHA256 hex yang dihitung ESP2 dengan `CARD_HMAC_SECRET`. `RESIDU` tercatat tanpa poin.

Unggah foto laptop menggunakan `POST /api/v1/captures`, `X-Machine-Api-Key`, dan `Idempotency-Key` yang sama dengan UUID transaksi. Multipart memakai field `transaction_id`, `bin_id`, `class`, `confidence`, dan file `photo`. Backend menyimpan JPEG/PNG/WebP hingga 5 MiB di `CAPTURE_STORAGE_DIR`; Docker Compose memasang named volume `smartbin_captures`. Foto pada riwayat hanya dapat dibaca pemilik setoran atau admin dengan JWT melalui `GET /api/v1/captures/:transactionId`. Penyimpanan ini lokal persisten, bukan CDN; backup dan kebijakan retensi diperlukan sebelum produksi.

**Kunci mesin per perangkat.** `MACHINE_API_KEY` adalah kunci bersama. Untuk membatasi dampak bila satu perangkat bocor, isi `MACHINE_API_KEYS=esp1=kunci-1,esp2=kunci-2` di `.env`: perangkat yang tercantum hanya menerima kunci miliknya (kunci bersama ditolak untuknya, begitu pula kunci perangkat lain), sedangkan perangkat yang tidak tercantum tetap memakai `MACHINE_API_KEY`. Berlaku untuk REST ingest setoran, status, dan unggah foto; jalur MQTT diamankan oleh kredensial broker. Migrasi bertahap: isi `MACHINE_API_KEYS` untuk satu perangkat, perbarui firmware/skrip perangkat itu, lalu lanjut ke perangkat berikutnya.

**SSE di belakang Nginx.** Endpoint `/machines/realtime` mengirim header `X-Accel-Buffering: no` sehingga Nginx tidak menahan event. Bila memakai proxy lain, matikan buffering untuk path itu dan naikkan `proxy_read_timeout` (koneksi bersifat panjang).

**Hash kata sandi.** Backend memakai `bcrypt` native (sebelumnya `bcryptjs`). Hash lama tetap valid (format `$2b$` sama), jadi tidak ada migrasi data. Paket `bcrypt` menyediakan binary prebuilt untuk musl (Alpine) x64/arm64, sehingga build image `node:24-alpine` tidak butuh compiler; cek log `docker compose build` saat deploy pertama.

Validasi backend: jalankan `npm run build` dan `npm test` dari folder `backend`. Error API dinormalisasi menjadi `{ "code": "...", "message": "..." }` (error validasi juga menyertakan `details`).

Untuk production yang sebelumnya memakai schema lama, jalankan [`20261027_public_nik_accounts.sql`](backend/docs/migrations/20261027_public_nik_accounts.sql) bila belum diterapkan, lalu [`20261031_mqtt_v2_alignment.sql`](backend/docs/migrations/20261031_mqtt_v2_alignment.sql) untuk jenis setoran `RESIDU` dan schema MQTT v2. Setelah snapshot status setiap device diverifikasi di MongoDB dan backup database sukses, jalankan [`20261031_mongodb_machine_telemetry.sql`](backend/docs/migrations/20261031_mongodb_machine_telemetry.sql) untuk menghapus kolom telemetry usang dari MySQL `machines`. Setelah itu jalankan [`20261101_performance_indexes.sql`](backend/docs/migrations/20261101_performance_indexes.sql). Jalankan setiap migrasi satu kali dalam urutan ini; jangan mengaktifkan `DB_SYNCHRONIZE` di production.

### Endpoint yang tersedia

Semua endpoint selain registrasi, login, refresh, health-check, dan endpoint mesin mensyaratkan token akses JWT pada header HTTP `Authorization`. Endpoint admin juga memeriksa role di server.

| Metode | Path | Akses |
| --- | --- | --- |
| GET | `/api/v1/health` | Publik |
| POST | `/api/v1/auth/register`, `/api/v1/auth/login`, `/api/v1/auth/refresh` | Publik |
| POST | `/api/v1/auth/logout` | Pengguna |
| GET, PATCH | `/api/v1/me` | Pengguna |
| POST, DELETE | `/api/v1/cards/link`, `/api/v1/cards/me` | Pengguna |
| GET | `/api/v1/points/summary`, `/api/v1/deposits`, `/api/v1/deposits/stats`, `/api/v1/deposits/:id`, `/api/v1/rates`, `/api/v1/machines`, `/api/v1/notifications` | Pengguna |
| GET | `/api/v1/captures/:transactionId` | Pemilik setoran atau admin (JWT) |
| POST, DELETE | `/api/v1/notifications/device-token` | Pengguna (token perangkat FCM) |
| POST | `/api/v1/notifications/:id/read`, `/api/v1/notifications/read-all` | Pengguna |
| GET | `/api/v1/admin/history` | Admin (semua setoran, termasuk setoran tanpa KTP tertaut) |
| DELETE | `/api/v1/admin/history` | Admin (hapus riwayat setoran: body `{ids:[...]}` untuk satu/banyak, atau `{all:true, type?, machineId?, from?, to?, q?}` untuk semua hasil filter; `reversePoints:true` ikut menarik poin dari saldo, default saldo dipertahankan; foto dan notifikasi setoran ikut dihapus; membalas `{deleted}`) |
| GET | `/api/v1/admin/stats/daily` | Admin (berat per hari, WIB; `days` 1–31, default 7) |
| PUT, POST | `/api/v1/admin/rates`, `/api/v1/machines/:id/reset` | Admin |
| POST | `/api/v1/machines/:id/deposits`, `/api/v1/machines/:id/status` | Mesin (`X-Machine-Api-Key`) |
| POST | `/api/v1/captures` | Laptop AI (`X-Machine-Api-Key`) |
| GET | `/api/v1/machines/telemetry`, `/api/v1/machines/:deviceId/telemetry` | Pengguna |
| GET | `/api/v1/machines/realtime` | Pengguna (SSE) |
| POST | `/api/v1/machines/:deviceId/command` | Admin |

Riwayat admin mengambil setoran terbaru dari MySQL (parameter `limit`, default 500, maksimum 1.000; `from` opsional berformat ISO 8601; `paged=true` mengubah respons menjadi `{ "data": [...], "nextCursor": "..." }` dan menerima `cursor` untuk halaman berikutnya, sedangkan tanpa `paged` respons tetap berupa array agar APK lama kompatibel), termasuk status `HELD`/`CREDITED` dan transaksi yang belum terkait ke pengguna. Setelah setoran MQTT baru masuk, tekan **Muat ulang riwayat** pada menu admin. Jenis `RESIDU` ditampilkan terpisah dan bernilai nol poin.

`GET /api/v1/deposits/stats` (opsional `from`/`to`) mengembalikan jumlah, berat (gram), dan poin per jenis (`organik`, `anorganik`, `residu`) dari **seluruh** riwayat pengguna pada rentang itu, sehingga angka di layar Riwayat tetap benar walau daftar baru termuat sebagian. Poin hanya menghitung setoran `CREDITED`.

Contoh registrasi:

```json
{
  "nik": "1234567890123456",
  "name": "Nama Pengguna",
  "email": "pengguna@example.com",
  "password": "kata-sandi-minimal-8"
}
```

Registrasi memvalidasi NIK tepat 16 angka dan alamat email umum. Login menerima NIK atau email. NIK mentah hanya dikirim melalui HTTPS saat registrasi/login; server menghitung HMAC SHA-256 dan hanya menyimpan hasil hash. Response profil tidak pernah mengembalikan NIK.

### ERD

Sumber Mermaid tersedia di [`backend/docs/erd.mmd`](backend/docs/erd.mmd).

```mermaid
erDiagram
    USERS ||--o| CARDS : links
    USERS ||--o{ DEPOSITS : owns
    MACHINES ||--o{ DEPOSITS : receives
    USERS ||--o{ POINT_LEDGER : earns_or_spends
    USERS ||--o{ NOTIFICATIONS : receives
    USERS ||--o{ REFRESH_SESSIONS : authenticates
    USERS {
        varchar id PK
        varchar nik_hash UK
        varchar email UK
        varchar name
        varchar password_hash
        enum role
    }
    CARDS {
        varchar user_id PK, FK
        varchar uid_hash UK
        datetime linked_at
    }
    MACHINES {
        varchar id PK
        varchar code UK
        varchar name
        varchar location
        datetime created_at
        datetime updated_at
    }
    DEPOSITS {
        varchar id PK
        varchar transaction_id UK
        varchar machine_id FK
        varchar user_id FK
        varchar uid_hash
        enum type
        int weight_g
        int points
        int rate_per_kg
        datetime device_time
        datetime received_at
        enum status
    }
    POINT_LEDGER {
        varchar id PK
        varchar user_id FK
        int delta
        enum reason
        varchar reference_id UK
        datetime created_at
    }
    RATES {
        tinyint id PK
        int organik_per_kg
        int anorganik_per_kg
        datetime updated_at
    }
    NOTIFICATIONS {
        varchar id PK
        varchar user_id FK
        varchar kind
        varchar title
        text body
        boolean is_read
        datetime created_at
    }
    REFRESH_SESSIONS {
        varchar id PK
        varchar user_id FK
        varchar token_hash UK
        datetime expires_at
        datetime revoked_at
    }
```

`point_ledger` menyimpan perubahan saldo sebagai audit trail; saldo dihitung dari jumlah `delta`. Setoran yang datang sebelum KTP tertaut disimpan `HELD`, lalu dikreditkan dan ditulis ke ledger dalam transaksi saat kartu ditautkan. Nilai poin dan rate yang dipakai saat transaksi ikut disimpan agar riwayat tidak berubah saat rate diperbarui.

### MQTT, MongoDB, dan realtime mobile

Backend terhubung ke broker melalui WSS/TLS 443 (`MQTT_URL=wss://mqtt-smartbin.ramadhanjp.my.id:443/mqtt`), berlangganan `smartbin/+/telemetry/#`, dan menyimpan telemetry di koleksi MongoDB terpisah per perangkat: `machine_events_esp1`/`machine_latest_esp1` serta `machine_events_esp2`/`machine_latest_esp2`. Saat backend pertama kali diperbarui, data ESP yang sudah ada di koleksi bersama `machine_events` dan `machine_latest` disalin satu kali ke koleksi masing-masing; koleksi lama tidak dihapus. Endpoint daftar mesin menggabungkan snapshot MongoDB dengan metadata mesin MySQL; heartbeat MQTT tidak lagi memperbarui row MySQL. Snapshot juga menyiarkan perubahan melalui SSE `GET /api/v1/machines/realtime`. Mobile memakai REST dengan JWT dan tidak menyimpan credential MQTT. API menyediakan riwayat `GET /api/v1/machines/{deviceId}/telemetry`; foto memakai endpoint JWT yang sama di semua layar setoran.

```dart
final response = await http.get(
  Uri.parse('$api/machines/telemetry'),
  headers: {'Authorization': 'Bearer $accessToken'},
);
// SSE: EventSource dari package komunitas, URL $api/machines/realtime
// headers Authorization dapat diset pada klien HTTP/SSE yang dipakai proyek.
```

Pengaturan koneksi backend ke broker ada di `MQTT_URL`, `MQTT_CLIENT_ID`, `MQTT_USERNAME`, `MQTT_PASSWORD`, dan `MQTT_SUBSCRIBE_TOPIC` pada `backend/.env`. Pemetaan ID device, mesin, dan role berada di tabel `machine_devices`, bukan konfigurasi `.env`. ESP2 memakai `telemetry/auth`; ESP1 memakai `telemetry/deposit`, `telemetry/sensor`, dan `telemetry/status`; balasan dan command memakai topic `command/...` per device. Setelah konfigurasi berubah, jalankan `docker compose up -d --build api`. Detail payload, QoS, ACL dan LWT ada di [`backend/docs/mqtt-smartbin.md`](backend/docs/mqtt-smartbin.md); flow perangkat yang diselaraskan ada di [`backend/docs/Alur SmartBIN v2 — Spesifikasi Lengkap.md`](backend/docs/Alur%20SmartBIN%20v2%20%E2%80%94%20Spesifikasi%20Lengkap.md).

### Firmware ESP32-A dan ESP32-B (Arduino IDE)

Firmware Arduino untuk kedua ESP kini ada di repository. ESP32-A adalah controller dan memakai koneksi MQTT `esp1` sendiri; ESP32-B adalah pembaca kartu, memakai MQTT `esp2` sendiri, lalu mengirim hasil autentikasi ke ESP32-A melalui UART. Varian ESP-IDF di `firmware/esp32-b` adalah implementasi uji lama; gunakan sketch Arduino di bawah untuk integrasi dual-ESP ini.

ESP32-A: buka [`firmware/esp32-a-arduino/esp32_a`](firmware/esp32-a-arduino/esp32_a) di Arduino IDE, pilih **ESP32 Dev Module**, dan pasang library **WebSockets** (Markus Sattler) versi 2+, **ArduinoJson**, **HX711** (bogde), **LiquidCrystal_I2C**, dan **ESP32Servo**. Salin `secrets.example.h` menjadi `secrets.h`, lalu isi Wi-Fi dan kredensial MQTT `esp1` secara lokal. Jangan commit `secrets.h`. Buka Serial Monitor ESP32-A pada 115200 baud: log proses ESP1 dan event UART ESP2 yang ringkas muncul di sini; pada mode simulasi, ketik `SIM_WASTE` setelah kartu lolos autentikasi untuk memulai satu transaksi uji. USB Serial ESP1 tidak dapat dipakai bersamaan dengan terminal AI eksternal saat mode ini digunakan. UART2 ESP1 memakai RX16/TX17.

Mode uji tanpa wiring sensor aktif secara default lewat `SMARTBIN_SIMULATION_MODE 1`; aktuator tetap nonaktif (`SMARTBIN_ENABLE_ACTUATORS 0`). Setelah kartu dinyatakan valid, buka Serial Monitor ESP32-A pada 115200 baud dan kirim `SIM_WASTE` untuk membuat sampah mock 128 g. Hanya load cell, proximity, dan klasifikasi AI disimulasikan; HC-SR04 kompartemen serta limit switch pintu tetap membaca perangkat nyata. ESP1 tetap mengirim transaksi sungguhan ke backend dan poin dihitung backend. Gunakan hanya kartu/test user dan backend yang memang boleh menerima data uji. Sebelum pemakaian mesin nyata, ubah mode simulasi ke `0`, kalibrasikan HX711, ukur jarak sekat kosong dan sesuaikan `SMARTBIN_EMPTY_*_CM`; aktuator jangan diaktifkan sebelum pemeriksaan mekanik dan E-stop.

Urutan uji transaksi: pastikan ESP1 dan ESP2 tersambung ke Wi-Fi/broker, UART silang TX/RX dan GND terhubung, dan kartu uji sudah tertaut ke akun. Buka Serial Monitor **ESP1** pada 115200 baud dengan line ending `Newline`, tempel kartu, lalu tunggu autentikasi backend berhasil dan LCD menampilkan `Ketik SIM_WASTE`. Kirim `SIM_WASTE`. ESP1 akan membuat UUID transaksi, memakai berat/class/label mock dari `config.h`, lalu mengirim deposit MQTT. Balasan poin tampil di LCD; setoran terlihat di riwayat aplikasi/backend. Opsional, MQTTX dengan akun backend dapat subscribe ke `smartbin/esp1/telemetry/deposit` dan `smartbin/esp1/command/deposit`. Jangan melakukan uji ini terhadap backend produksi kecuali memang ingin membuat data setoran nyata.

LCD ESP32-A memakai SDA/SCL GPIO21/22 dan alamat default `0x27` (`SMARTBIN_LCD_I2C_ADDRESS`). Saat boot, buka Serial Monitor 115200 dan lihat hasil scan I2C; jika backpack ditemukan di `0x3F`, ubah alamat tersebut di `config.h` lalu build ulang. Jika alamat yang dikonfigurasi terdeteksi tetapi LCD hanya menampilkan kotak, atur perlahan potensiometer kontras pada backpack; periksa juga 5V, GND bersama, SDA, dan SCL. Pastikan tegangan pull-up I2C tidak melebihi 3.3V pada pin ESP32.

Dalam mode simulasi, Serial ESP1 mencetak jarak tiga HC-SR04 setiap 1 detik dan mengirim telemetri MQTT sensor setiap 5 detik. Pembacaan sensor dijeda 60 ms untuk mengurangi crosstalk; echo di atas `SMARTBIN_HCSR04_MAX_VALID_CM` (default 100 cm) ditandai `0` sebagai invalid. Nilai `0 cm` berarti echo tidak diterima/di luar rentang—periksa pasangan TRIG/ECHO, target, dan suplai 5 V sensor. Pin ECHO HC-SR04 5V harus diturunkan ke level maksimum 3.3V sebelum masuk ESP32.

ESP32-B: gunakan sketch [`firmware/esp32-b-arduino/esp32_b`](firmware/esp32-b-arduino/esp32_b). Pilih board **ESP32 Dev Module** dengan Arduino-ESP32 core 3.0.4+, lalu pasang library **WebSockets** (Markus Sattler) versi 2+, **Adafruit PN532**, dan **ArduinoJson**. Salin `secrets.example.h` menjadi `secrets.h`, isi Wi-Fi, MQTT `esp2`, dan `CARD_HMAC_SECRET` yang sama persis dengan backend secara lokal. Sketch menggunakan PN532 I2C SDA/SCL GPIO21/22, microswitch NO GPIO4 (INPUT_PULLUP, aktif LOW), dan UART silang B TX17 → A RX16 serta GND bersama pada 115200 baud. ESP2 mengirim hanya event pendek (boot, PN532/Wi-Fi/NTP/MQTT, slot, hasil auth), `CARD_IN <uid_hash>`, `CARD_AUTH 0|1`, `CARD_OUT`, dan `NET 0|1`; log verbose hanya keluar dari USB ESP2. UID mentah/hash tidak pernah dicetak. ESP32-B hanya subscribe balasan auth; setelah mencocokkan `request_id`, ia meneruskan status terdaftar/tidak terdaftar tanpa JSON panjang. ESP32-A tidak memakai ESP32-B sebagai proxy publish. Credential MQTT dan secret HMAC terkompilasi di perangkat dan bisa diekstrak—batasi ACL masing-masing akun ke topic yang diperlukan dan rotasi credential sebelum pemakaian produksi.

Kedua sketch memakai WSS `/mqtt` dengan validasi TLS GTS Root R4. Perbarui file CA sebelum kedaluwarsa pada Juni 2036 atau jika rantai sertifikat broker berubah. ESP32-A dicatu dari USB laptop; jangan hubungkan VIN 5 V saat USB tersambung. Servo memakai suplai 6 V terpisah dengan ground bersama, dan E-stop harus memutus daya servo. Cabut suplai VIN ESP32-B sebelum memprogram lewat USB agar tidak ada dua sumber 5 V.

UART ESP32-B → ESP32-A memakai baris pendek: `E2 <event>`, `NET 0|1`, `CARD_IN <uid_hash>`, `CARD_AUTH 0|1`, dan `CARD_OUT`. Hanya hash 64 karakter dikirim karena ESP1 memerlukannya untuk transaksi; balasan auth berisi boolean saja setelah ESP2 memvalidasi `request_id`. UID mentah, JSON auth penuh, dan log verbose tidak dikirim lewat UART. Pada mode simulasi, USB Serial ESP32-A dipakai untuk log diagnostik dan perintah `SIM_WASTE`; layanan AI disimulasikan internal. Saat beralih ke AI eksternal, ESP32-A memakai USB Serial yang sama untuk protokol `PING`/`CLASSIFY`, sehingga jangan menjalankan monitor/perintah simulasi bersamaan dengan terminal AI. Perintah MQTT kontrol dan setoran ditangani langsung oleh ESP32-A.

Implementasi ESP-IDF lama tidak lagi disertakan; firmware dual-ESP yang didukung adalah dua sketch Arduino di atas.

Untuk tes koneksi dan tampilan status perangkat di mobile tanpa PN532 dan ESP32-A, gunakan sketch mandiri [`firmware/esp32-b-arduino/mqtt_test`](firmware/esp32-b-arduino/mqtt_test). Pasang library **WebSockets** (Markus Sattler) versi 2+, pilih **ESP32 Dev Module**, salin `secrets.example.h` menjadi `secrets.h`, lalu isi Wi-Fi dan credential MQTT `esp2` yang sama dengan konfigurasi broker. Buka `mqtt_test.ino`, pilih port COM, dan upload; Serial Monitor memakai 115200 baud. Sketch mengirim heartbeat simulasi ESP2 ke `smartbin/esp2/telemetry/status` tiap 10 detik. Backend menampilkan status card reader terpisah dan tidak memakai heartbeat ini untuk mengubah status atau gauge mesin. Kapasitas dan jarak bukan data ESP2. Pastikan `esp2` terdaftar sebagai `CARD_READER` di `machine_devices`, dan jangan jalankan sketch ini bersamaan dengan firmware ESP2 aktif.

Backend API membaca konfigurasi langsung dari `backend/.env` yang dipasang read-only sebagai `/app/.env` di container; Compose juga memakai file lokal tersebut untuk konfigurasi service database. Pertahankan `.env` di host dan jangan masukkan ke Git. Log API ditulis ke `backend/logs/api.log` (bind mount) sekaligus tetap tersedia melalui `docker compose logs`; log Docker memakai rotasi 10 MiB × 5 file. Atur `API_LOG_DIR` pada `.env` jika direktori log host ingin dipindahkan. Terapkan kebijakan rotasi/retensi host pada file bind-mount sesuai kebutuhan disk.

Log request HTTP mencatat JSON event `http.request` saat request mulai dan selesai, dengan `requestId`, metode, route template, fitur/menu, status HTTP, durasi, serta ID akun internal/role bila sudah terautentikasi. ID korelasi dikirim kembali pada header `X-Request-Id`; klien dapat mengirim header yang sama (1–80 karakter alfanumerik, titik, garis bawah, atau strip) untuk menyambungkan log dengan laporan pengguna. Error HTTP memiliki event `http.exception`; alur MQTT mencatat koneksi, subscription, dan keberhasilan/kegagalan pemrosesan per device/topic tanpa mencatat isi payload. Token, kata sandi, NIK, UID kartu, dan body request tidak dicatat.

Contoh penelusuran pada host:

```bash
grep '"requestId":"ID_DARI_HEADER_X_REQUEST_ID"' logs/api.log
grep '"feature":"deposits"' logs/api.log | tail -n 50
grep '"event":"mqtt.telemetry_persist_failed"' logs/api.log | tail -n 20
```

MongoDB 8 otomatis membuat indeks di setiap koleksi event perangkat pada `(kind, receivedAt)`, `(topic, receivedAt)`, dan TTL `receivedAt`; koleksi snapshot memiliki indeks unik `deviceId` dan `updatedAt`. Koleksi command memakai indeks `(deviceId, createdAt)`/unik `commandId`. Data event kedaluwarsa mengikuti `MONGO_TELEMETRY_TTL_SECONDS` (default 90 hari).

### Batas MVP backend

- Broker MQTT eksternal harus tersedia agar ingestion dan command realtime aktif.
- Push FCM berjalan setelah Firebase klien, kredensial ADC backend, dan migrasi tabel `push_devices` dikonfigurasi. Pemicu push saat ini adalah notifikasi setoran.
- Firmware ESP32, layanan AI laptop, serta ACK aplikasi untuk penyelesaian aksi fisik belum ada di repository ini. Samakan implementasi perangkat dengan topic/payload dokumentasi sebelum mengaktifkan mesin.
- Skema lokal dibuat otomatis untuk development; production harus menerapkan migrasi versioned sebelum deploy.
- Lockout login disimpan di memori proses; gunakan penyimpanan pembatasan terdistribusi sebelum menjalankan banyak replika atau deployment produksi. Terminasikan HTTPS di reverse proxy.
- Akun yang dinonaktifkan admin langsung kehilangan refresh token (tidak bisa memperpanjang sesi), tetapi access token yang sudah terbit tetap berlaku sampai kedaluwarsa (maksimal 15 menit). Sesi kedaluwarsa dibersihkan otomatis setiap 6 jam.

---

## Masalah umum

| Gejala | Penyebab | Solusi |
| --- | --- | --- |
| `'D:\...\APK' is not recognized` / `Building native assets ... objective_c failed` | Path Flutter SDK mengandung spasi | Pindahkan SDK ke path tanpa spasi, atau pakai `subst` (lihat [Menyiapkan lingkungan](#menyiapkan-lingkungan)) |
| `JAVA_HOME is not set` | JDK tidak ditemukan | Set `JAVA_HOME` ke folder `jbr` Android Studio |
| `Could not close incremental caches ... compileDebugKotlin` | Proyek dan Pub cache di drive berbeda | Sudah diatasi dengan `kotlin.incremental=false` di `android/gradle.properties`. Jalankan `.\android\gradlew.bat --stop` lalu `flutter clean` |
| `The argument type 'TextTheme' can't be assigned to 'TextTheme?'` | Memakai `GoogleFonts.xxxTextTheme()` | Pakai `GoogleFonts.plusJakartaSans()` per gaya teks |
| Font masih default / tidak muncul | Berkas di `google_fonts/` hilang atau belum terdaftar di `pubspec.yaml` (unduhan runtime dimatikan) | Pastikan folder `google_fonts/` ada dan terdaftar di `assets`, lalu `flutter clean`; `test/bundled_fonts_test.dart` memeriksanya |
| HP tidak muncul di `flutter devices` | USB debugging mati atau izin belum diberikan | Aktifkan Opsi Pengembang → USB debugging, lalu izinkan pop-up di HP |
| MQTT tersambung tetapi event tidak masuk; log broker menunjukkan subscription `smartbin/+/telemetry/` | Karakter `#` pada `MQTT_SUBSCRIBE_TOPIC` tanpa tanda kutip dianggap komentar oleh parser `.env` | Tulis `MQTT_SUBSCRIBE_TOPIC="smartbin/+/telemetry/#"` di `.env`, lalu recreate API |
| `Performing an update on the path '_id' would modify the immutable field '_id'` | Snapshot MongoDB menerima `_id` milik event telemetry | Perbarui backend ke versi terbaru; event dan snapshot kini disimpan memakai dokumen update yang terpisah |
