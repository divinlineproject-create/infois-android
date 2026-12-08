/// Konfigurasi aplikasi.
class AppConfig {
  AppConfig._();

  static const String name = 'Infois POS';

  /// Versi aplikasi (samakan dengan pubspec.yaml); dikirim di header X-App-Version.
  static const String version = '1.0.18';

  /// Alamat server produksi.
  static const String productionServerUrl = 'https://dashboard.infois.ai';

  /// Server aplikasi, PERMANEN sejak build (semua mode, termasuk debug).
  /// Tidak bisa diganti dari aplikasi: pindah server = rilis baru di Play
  /// Store. Pengembang menguji ke server lain dengan
  /// `--dart-define=INFOIS_SERVER=http://127.0.0.1:8099` (emulator Android:
  /// `http://10.0.2.2:8000`).
  static const String serverUrl = String.fromEnvironment('INFOIS_SERVER', defaultValue: productionServerUrl);

  /// Halaman aplikasi di Google Play (bila server tidak mengirim `store_url`).
  static const String storeUrl = 'https://play.google.com/store/apps/details?id=id.infois.infois';

  /// Batas waktu cek internet ke /ping.
  static const Duration pingTimeout = Duration(seconds: 5);

  /// Minta jatah nomor baru bila sisa nomor kurang dari ini.
  static const int numberBlockLowWatermark = 100;
}

/// Bandingkan versi "1.2.3": negatif bila a < b.
int compareVersions(String a, String b) {
  List<int> parts(String value) => value.split(RegExp(r'[.+-]')).take(3).map((part) => int.tryParse(part) ?? 0).toList();
  final left = parts(a);
  final right = parts(b);
  for (var i = 0; i < 3; i++) {
    final l = i < left.length ? left[i] : 0;
    final r = i < right.length ? right[i] : 0;
    if (l != r) {
      return l.compareTo(r);
    }
  }
  return 0;
}

/// Pembaruan aplikasi menurut `GET /ping` (aplikasi ≥ 1.0.18): versi minimal
/// (wajib update), versi terbaru di Play Store, catatan pembaruan, dan
/// tautan toko. Versi dibandingkan dengan [compareVersions] tanpa nomor build.
class AppUpdate {
  const AppUpdate({this.mustUpdate = false, this.latest, this.notes = '', this.storeUrl = AppConfig.storeUrl});

  /// [current] = versi aplikasi ini (`AppConfig.version`). Kunci yang tidak
  /// ada (server lama) = tanpa catatan & tautan bawaan Play Store.
  factory AppUpdate.evaluate({required String current, String? min, String? latest, String? notes, String? storeUrl}) {
    bool newer(String? version) => version != null && version.trim().isNotEmpty && compareVersions(current, version.trim()) < 0;
    final url = Uri.tryParse(storeUrl?.trim() ?? '');
    final text = (notes ?? '').trim();
    return AppUpdate(
      mustUpdate: newer(min),
      latest: newer(latest) ? latest!.trim() : null,
      notes: text.length > 500 ? text.substring(0, 500) : text,
      storeUrl: url != null && url.scheme == 'https' && url.host.isNotEmpty ? url.toString() : AppConfig.storeUrl,
    );
  }

  /// Versi aplikasi ini di bawah versi minimal server.
  final bool mustUpdate;

  /// Versi terbaru di Play Store bila lebih baru dari aplikasi ini, atau null.
  final String? latest;

  /// Catatan pembaruan dari admin (teks biasa, boleh kosong).
  final String notes;
  final String storeUrl;

  /// Ada versi lebih baru di Play Store.
  bool get available => latest != null;

  /// Dialog "Versi baru Infois POS tersedia" boleh tampil: ada versi baru,
  /// belum wajib update (yang wajib memakai spanduk), dan versi terbaru ini
  /// belum pernah ditutup ([dismissed] = versi yang terakhir ditutup).
  bool offerDialog(String? dismissed) => available && !mustUpdate && dismissed != latest;

  @override
  bool operator ==(Object other) => other is AppUpdate && other.mustUpdate == mustUpdate && other.latest == latest && other.notes == notes && other.storeUrl == storeUrl;

  @override
  int get hashCode => Object.hash(mustUpdate, latest, notes, storeUrl);
}
