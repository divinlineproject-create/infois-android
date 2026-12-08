import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/app_storage.dart';
import '../domain/models.dart';
import '../domain/report_models.dart' show SimpleCashReport;
import '../services/printing/printer_service.dart';
import '../services/printing/receipt_builder.dart';
import 'session.dart';
import 'workspace.dart';

enum PrinterStatus { none, disconnected, connecting, connected, printing }

enum PrintResult { printed, noPrinter, failed }

/// Hasil "Cetak list" ke printer produksi (dapur / bar / checker).
class ProductionResult {
  const ProductionResult({this.printed = const [], this.failed = const [], this.unrouted = const [], this.noPrinter = false});

  /// Nama printer yang sudah mencetak.
  final List<String> printed;

  /// Printer yang belum mencetak (bisa dicetak ulang).
  final List<SavedPrinter> failed;

  /// Barang yang kategorinya tidak dicetak printer mana pun.
  final List<String> unrouted;
  final bool noPrinter;

  bool get ok => !noPrinter && failed.isEmpty;

  String get failedNames => [for (final printer in failed) printer.name].join(', ');
}

class PrinterState {
  const PrinterState({
    this.printer,
    this.status = PrinterStatus.none,
    this.message,
    this.hasFailedJob = false,
    this.production = const [],
    this.productionStatus = const {},
    this.productionFailed = const {},
  });

  /// Printer kasir (struk, tagihan, laporan shift).
  final SavedPrinter? printer;
  final PrinterStatus status;
  final String? message;

  /// Ada struk yang gagal tercetak dan bisa dicetak ulang.
  final bool hasFailedJob;

  /// Printer produksi (dapur / bar / checker); kosong = list ke printer kasir.
  final List<SavedPrinter> production;

  /// Status terakhir tiap printer produksi (menurut ID).
  final Map<String, PrinterStatus> productionStatus;

  /// ID printer produksi yang list terakhirnya belum tercetak.
  final Set<String> productionFailed;

  PrinterStatus statusOf(SavedPrinter printer) =>
      printer.id == AppStorage.kasirPrinterId && printer.id == this.printer?.id ? status : (productionStatus[printer.id] ?? PrinterStatus.disconnected);

  PrinterState copyWith({
    SavedPrinter? printer,
    bool clearPrinter = false,
    PrinterStatus? status,
    String? message,
    bool clearMessage = false,
    bool? hasFailedJob,
    List<SavedPrinter>? production,
    Map<String, PrinterStatus>? productionStatus,
    Set<String>? productionFailed,
  }) =>
      PrinterState(
        printer: clearPrinter ? null : (printer ?? this.printer),
        status: status ?? this.status,
        message: clearMessage ? null : (message ?? this.message),
        hasFailedJob: hasFailedJob ?? this.hasFailedJob,
        production: production ?? this.production,
        productionStatus: productionStatus ?? this.productionStatus,
        productionFailed: productionFailed ?? this.productionFailed,
      );
}

final printerTransportProvider = Provider<PrinterTransport>((ref) => BluetoothPrinterTransport());

final networkPrinterProvider = Provider<NetworkPrinterTransport>((ref) => const SocketPrinterTransport());

final receiptBuilderProvider = FutureProvider<ReceiptBuilder>((ref) => ReceiptBuilder.create());

/// Printer kasir dan printer produksi (dapur / bar / checker), lewat
/// Bluetooth atau Wi-Fi. Printer Wi-Fi mencetak bersamaan.
///
/// Bluetooth hanya satu sambungan, jadi pekerjaan Bluetooth dijalankan
/// berurutan. Tiap pekerjaan: sambung (dicoba ulang beberapa kali), tulis,
/// tunggu sampai data benar-benar terkirim, baru boleh pindah printer.
/// Sambungan dilepas setelah sebentar tidak dipakai supaya printer bisa
/// dipakai HP/tablet lain dan tidak "tersambung" padahal printer sudah tidur.
class PrinterController extends Notifier<PrinterState> {
  List<int>? _failedJob;

  /// List produksi yang belum tercetak: penjualan → (ID printer → byte).
  final Map<String, Map<String, List<int>>> _failedProduction = {};

  /// Printer Bluetooth yang sedang tersambung (satu sambungan).
  String? _connectedMac;

  /// Terakhir kali sambungan [_connectedMac] berhasil dipakai.
  DateTime? _lastUsed;

  /// Pelepas sambungan setelah tidak dipakai.
  Timer? _idleTimer;

  /// Antrean Bluetooth: satu pekerjaan selesai dulu sebelum berikutnya.
  Future<void> _queue = Future<void>.value();

  PrinterTransport get _bluetooth => ref.read(printerTransportProvider);

  BluetoothTiming get _timing => _bluetooth.timing;

  NetworkPrinterTransport get _network => ref.read(networkPrinterProvider);

  AppStorage get _storage => ref.read(storageProvider);

  @override
  PrinterState build() {
    final storage = ref.read(storageProvider);
    final printer = storage.printer;
    // Tidak langsung menyambung saat aplikasi dibuka: sambungan dibuat
    // ketika mencetak, supaya printer tidak dikunci HP ini terus-menerus.
    ref.onDispose(() => _idleTimer?.cancel());
    return PrinterState(
      printer: printer,
      status: printer == null ? PrinterStatus.none : PrinterStatus.disconnected,
      production: storage.productionPrinters,
    );
  }

  Future<T> _serial<T>(Future<T> Function() job) {
    _idleTimer?.cancel();
    final result = _queue.then((_) => job());
    _queue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Selesai setelah semua pekerjaan Bluetooth di antrean (termasuk
  /// menunggu data terkirim dan melepas sambungan) selesai.
  Future<void> settled() async {
    while (true) {
      final queue = _queue;
      await queue;
      if (identical(queue, _queue)) {
        return;
      }
    }
  }

  /// Panggilan plugin dengan batas waktu; galat atau lewat waktu = [fallback].
  Future<T> _call<T>(Future<T> Function() call, Duration? timeout, T fallback) async {
    try {
      final future = call();
      return await (timeout == null ? future : future.timeout(timeout, onTimeout: () => fallback));
    } on Object {
      return fallback;
    }
  }

  static Future<void> _pause(Duration duration) => duration == Duration.zero ? Future<void>.value() : Future<void>.delayed(duration);

  /// Daftar printer yang sudah dipasangkan di Bluetooth HP.
  Future<List<PrinterDevice>> scan() async {
    if (!await _bluetooth.requestPermissions()) {
      throw const PrinterException('Izin Bluetooth belum diberikan. Izinkan di pengaturan aplikasi.');
    }
    if (!await _bluetooth.bluetoothOn()) {
      throw const PrinterException('Bluetooth HP mati. Nyalakan Bluetooth lalu coba lagi.');
    }
    return _bluetooth.pairedDevices();
  }

  /// Printer Wi-Fi di jaringan yang sama dengan HP ini.
  Future<List<String>> discoverWifi() => _network.discover();

  // ---------------------------------------------------------------- kasir

  Future<void> setKasir(SavedPrinter printer) async {
    final saved = printer.copyWith(id: AppStorage.kasirPrinterId);
    await _storage.setPrinter(saved);
    state = state.copyWith(printer: saved, status: PrinterStatus.disconnected, clearMessage: true);
    if (!saved.isWifi) {
      await connect();
    }
  }

  Future<void> forgetKasir() async {
    final printer = state.printer;
    if (printer != null && printer.mac == _connectedMac) {
      // Lewat antrean: jangan memutus sambungan di tengah pekerjaan lain.
      await _serial(_release);
    }
    await _storage.setPrinter(null);
    _failedJob = null;
    state = PrinterState(production: state.production, productionStatus: state.productionStatus, productionFailed: state.productionFailed);
  }

  /// Coba sambungkan printer kasir Bluetooth (Wi-Fi tidak perlu disambung
  /// dulu). Sambungan dilepas lagi setelah sebentar tidak dipakai.
  Future<bool> connect() async {
    final printer = state.printer;
    if (printer == null) {
      return false;
    }
    if (printer.isWifi) {
      return true;
    }
    final ok = await _serial(() => _connectBluetooth(printer));
    _scheduleRelease();
    return ok;
  }

  // ----------------------------------------------------------- produksi

  Future<void> _saveProduction(List<SavedPrinter> printers) async {
    await _storage.setProductionPrinters(printers);
    final ids = {for (final printer in printers) printer.id};
    for (final failed in _failedProduction.values) {
      failed.removeWhere((id, _) => !ids.contains(id));
    }
    _failedProduction.removeWhere((_, failed) => failed.isEmpty);
    state = state.copyWith(
      production: printers,
      productionStatus: {for (final entry in state.productionStatus.entries) if (ids.contains(entry.key)) entry.key: entry.value},
      productionFailed: state.productionFailed.intersection(ids),
    );
  }

  /// Tambah satu atau beberapa printer produksi sekaligus.
  Future<void> addProduction(List<SavedPrinter> printers) => _saveProduction([
        ...state.production,
        for (final (index, printer) in printers.indexed)
          printer.copyWith(id: printer.id.isEmpty ? 'p${DateTime.now().microsecondsSinceEpoch}$index' : printer.id),
      ]);

  Future<void> updateProduction(SavedPrinter printer) =>
      _saveProduction([for (final item in state.production) item.id == printer.id ? printer : item]);

  Future<void> removeProduction(String id) async {
    final target = state.production.where((printer) => printer.id == id).firstOrNull;
    if (target != null && target.mac == _connectedMac && target.mac != state.printer?.mac) {
      await _serial(_release);
    }
    await _saveProduction([for (final item in state.production) if (item.id != id) item]);
  }

  // -------------------------------------------------------------- kirim

  void _setStatus(SavedPrinter target, PrinterStatus status, {String? message, bool clearMessage = false}) {
    if (target.id == AppStorage.kasirPrinterId) {
      state = state.copyWith(status: status, message: message, clearMessage: clearMessage);
    } else {
      state = state.copyWith(productionStatus: {...state.productionStatus, target.id: status});
    }
  }

  /// Tandai printer Bluetooth lain yang berstatus tersambung jadi tidak
  /// tersambung (hanya satu sambungan Bluetooth).
  void _markOthersDisconnected(SavedPrinter target) {
    final kasir = state.printer;
    if (kasir != null && kasir.mac != target.mac && state.status == PrinterStatus.connected && !kasir.isWifi) {
      state = state.copyWith(status: PrinterStatus.disconnected);
    }
    state = state.copyWith(productionStatus: {
      for (final entry in state.productionStatus.entries)
        entry.key: entry.value == PrinterStatus.connected && state.production.any((printer) => printer.id == entry.key && !printer.isWifi && printer.mac != target.mac)
            ? PrinterStatus.disconnected
            : entry.value,
    });
  }

  /// Lepas sambungan Bluetooth yang sedang terbuka (dipanggil di antrean).
  Future<void> _release() async {
    if (_connectedMac == null) {
      return;
    }
    _connectedMac = null;
    _lastUsed = null;
    await _call(_bluetooth.disconnect, _timing.callTimeout, null);
  }

  /// Setelah [BluetoothTiming.keepAlive] tanpa pekerjaan, sambungan dilepas.
  void _scheduleRelease() {
    _idleTimer?.cancel();
    if (_connectedMac == null) {
      return;
    }
    final keepAlive = _timing.keepAlive;
    if (keepAlive == Duration.zero) {
      _queue = _queue.then((_) => _release());
      return;
    }
    _idleTimer = Timer(keepAlive, () {
      _queue = _queue.then((_) => _release(), onError: (Object _) => _release());
    });
  }

  /// Pastikan HP tersambung ke [target]: pakai sambungan yang baru saja
  /// berhasil, atau putus sambungan lama lalu sambung ulang (beberapa kali).
  Future<bool> _connectBluetooth(SavedPrinter target) async {
    final timing = _timing;
    final lastUsed = _lastUsed;
    if (_connectedMac == target.mac && lastUsed != null && DateTime.now().difference(lastUsed) < timing.keepAlive) {
      _setStatus(target, PrinterStatus.connected, clearMessage: true);
      return true;
    }
    if (!await _call(_bluetooth.hasPermission, timing.callTimeout, true)) {
      _setStatus(target, PrinterStatus.disconnected, message: 'Izin Bluetooth belum diberikan. Buka Pengaturan printer lalu izinkan Bluetooth.');
      return false;
    }
    if (!await _call(_bluetooth.bluetoothOn, timing.callTimeout, true)) {
      _setStatus(target, PrinterStatus.disconnected, message: 'Bluetooth HP mati. Nyalakan Bluetooth lalu coba lagi.');
      return false;
    }
    if (_connectedMac != null) {
      // Sambungan lama (printer lain, atau sudah lama tidak dipakai).
      await _release();
      await _pause(timing.switchPause);
    }
    _markOthersDisconnected(target);
    _setStatus(target, PrinterStatus.connecting);
    var ok = false;
    for (var attempt = 1; attempt <= timing.connectAttempts && !ok; attempt++) {
      ok = await _call(() => _bluetooth.connect(target.mac), timing.connectTimeout, false);
      if (!ok) {
        // Plugin menolak menyambung bila masih memegang sambungan lama:
        // lepas dulu, beri jeda, lalu coba lagi.
        await _call(_bluetooth.disconnect, timing.callTimeout, null);
        if (attempt < timing.connectAttempts) {
          await _pause(timing.retryPause * attempt);
        }
      }
    }
    if (!ok) {
      _connectedMac = null;
      _lastUsed = null;
      _setStatus(target, PrinterStatus.disconnected, message: '${target.name} tidak tersambung. Pastikan printer menyala dan dekat dengan HP.');
      return false;
    }
    _connectedMac = target.mac;
    _lastUsed = DateTime.now();
    // Sebagian printer membuang byte pertama bila langsung dikirimi data.
    await _pause(timing.settle);
    _setStatus(target, PrinterStatus.connected, clearMessage: true);
    return true;
  }

  Future<bool> _writeOnce(List<int> bytes) => _call(() => _bluetooth.write(bytes), _timing.writeTimeout, false);

  Future<bool> _writeBluetooth(SavedPrinter target, List<int> bytes) async {
    if (!await _connectBluetooth(target)) {
      return false;
    }
    _setStatus(target, PrinterStatus.printing);
    var ok = await _writeOnce(bytes);
    if (!ok) {
      // Sambungan ternyata putus: sambung ulang sekali lalu kirim lagi.
      await _release();
      await _pause(_timing.switchPause);
      if (await _connectBluetooth(target)) {
        _setStatus(target, PrinterStatus.printing);
        ok = await _writeOnce(bytes);
      }
    }
    if (ok) {
      _lastUsed = DateTime.now();
    } else {
      await _release();
    }
    _setStatus(target, ok ? PrinterStatus.connected : PrinterStatus.disconnected, message: ok ? null : '${target.name} belum mencetak.', clearMessage: ok);
    return ok;
  }

  /// Kirim lewat Bluetooth. Hasil diberikan begitu data terkirim ke HP;
  /// antrean baru lanjut setelah data sampai ke printer (lihat
  /// [BluetoothTiming.drainFor]), jadi pekerjaan berikutnya tidak memotong.
  Future<bool> _sendBluetooth(SavedPrinter target, List<int> bytes) {
    _idleTimer?.cancel();
    final done = Completer<bool>();
    _queue = _queue.then((_) async {
      var ok = false;
      try {
        ok = await _writeBluetooth(target, bytes);
      } on Object {
        ok = false;
      }
      done.complete(ok);
      if (ok) {
        await _pause(_timing.drainFor(bytes.length));
        _lastUsed = DateTime.now();
      }
    }).then((_) => _scheduleRelease(), onError: (Object _) {
      if (!done.isCompleted) {
        done.complete(false);
      }
    });
    return done.future;
  }

  Future<bool> _writeWifi(SavedPrinter target, List<int> bytes) async {
    _setStatus(target, PrinterStatus.printing);
    final ok = await _network.send(target.mac, target.port, bytes);
    _setStatus(target, ok ? PrinterStatus.connected : PrinterStatus.disconnected, message: ok ? null : '${target.name} tidak terjangkau.', clearMessage: ok);
    return ok;
  }

  /// Kirim [bytes] ke [target]: Wi-Fi langsung, Bluetooth lewat antrean.
  Future<bool> send(SavedPrinter target, List<int> bytes) => target.isWifi ? _writeWifi(target, bytes) : _sendBluetooth(target, bytes);

  /// Cetak [bytes] ke printer kasir; gagal = bisa dicetak ulang.
  Future<PrintResult> printBytes(List<int> bytes) async {
    final printer = state.printer;
    if (printer == null) {
      return PrintResult.noPrinter;
    }
    if (await send(printer, bytes)) {
      _failedJob = null;
      state = state.copyWith(status: PrinterStatus.connected, hasFailedJob: false, clearMessage: true);
      return PrintResult.printed;
    }
    _failedJob = bytes;
    state = state.copyWith(status: PrinterStatus.disconnected, hasFailedJob: true, message: 'Struk belum tercetak. Periksa printer lalu tekan Cetak ulang.');
    return PrintResult.failed;
  }

  Future<PrintResult> retryFailed() async {
    final job = _failedJob;
    return job == null ? PrintResult.printed : printBytes(job);
  }

  int _width(MasterData master) => state.printer?.width ?? _storage.printerWidth ?? master.receipt.width;

  Future<PrintResult> printSale(Map<String, dynamic> sale, {bool reprint = false}) async {
    if (state.printer == null) {
      return PrintResult.noPrinter;
    }
    final master = await ref.read(masterDataProvider.future);
    if (master == null) {
      return PrintResult.failed;
    }
    final builder = await ref.read(receiptBuilderProvider.future);
    return printBytes(builder.sale(sale, master.receipt, width: _width(master), logo: master.logoBytes, reprint: reprint));
  }

  /// Tagihan sebelum dibayar (lihat `ReceiptBuilder.bill`).
  Future<PrintResult> printBill(Map<String, dynamic> draft) async {
    if (state.printer == null) {
      return PrintResult.noPrinter;
    }
    final master = await ref.read(masterDataProvider.future);
    if (master == null) {
      return PrintResult.failed;
    }
    final builder = await ref.read(receiptBuilderProvider.future);
    return printBytes(builder.bill(draft, master.receipt, width: _width(master), logo: master.logoBytes));
  }

  Future<PrintResult> printShiftReport(Map<String, dynamic> report) async {
    final master = await ref.read(masterDataProvider.future);
    if (master == null || state.printer == null) {
      return PrintResult.noPrinter;
    }
    final builder = await ref.read(receiptBuilderProvider.future);
    return printBytes(builder.shiftReport(report, master.receipt, width: _width(master)));
  }

  /// Mutasi kas (Laporan simpel, daftar = pengeluaran saja) ke printer kasir.
  Future<PrintResult> printCashMutation(SimpleCashReport report, {required String scope}) async {
    final master = await ref.read(masterDataProvider.future);
    if (master == null || state.printer == null) {
      return PrintResult.noPrinter;
    }
    final builder = await ref.read(receiptBuilderProvider.future);
    return printBytes(builder.cashMutation(report, master.receipt, scope: scope, width: _width(master)));
  }

  /// List pesanan ke semua printer produksi sekaligus: tiap printer hanya
  /// barang dari kategorinya (kosong = semua), printer tanpa barang
  /// dilewati. Tanpa printer produksi: satu list ke printer kasir.
  /// [categoryOf] = kategori tiap barang (ID barang → ID kategori).
  ///
  /// Paket / bundling (baris dengan `bundle_contents`, lihat
  /// `ReceiptBuilder.withBundleContents`): tiap isi paket ke printer
  /// kategori isi itu sendiri, di bawah nama paket; printer yang tidak
  /// mendapat satu pun isinya tidak mencetak paket itu.
  Future<ProductionResult> printProduction(Map<String, dynamic> sale, {Map<int, int?> categoryOf = const {}}) async {
    final stations = state.production;
    final targets = stations.isNotEmpty ? stations : [if (state.printer != null) state.printer!];
    if (targets.isEmpty) {
      return const ProductionResult(noPrinter: true);
    }
    final master = await ref.read(masterDataProvider.future);
    final builder = await ref.read(receiptBuilderProvider.future);
    final config = master?.receipt ?? const ReceiptConfig(companyName: '');
    final items = [for (final item in (sale['items'] as List? ?? const [])) if (!ReceiptBuilder.isCharge(item)) Map<String, dynamic>.from(item as Map)];
    int? categoryFor(Map<String, dynamic> item) {
      final productId = item['product_id'];
      return productId is int ? categoryOf[productId] : null;
    }

    final jobs = <(SavedPrinter, List<int>)>[];
    final routed = <int>{};
    // Isi paket yang sudah dapat printer: (baris, isi ke-).
    final routedContents = <(int, int)>{};
    for (final target in targets) {
      final lines = <Map<String, dynamic>>[];
      for (final (index, item) in items.indexed) {
        final contents = ReceiptBuilder.bundleContents(item);
        if (contents.isEmpty) {
          if (stations.isEmpty || target.printsCategory(categoryFor(item))) {
            lines.add(item);
            routed.add(index);
          }
          continue;
        }
        final mine = [
          for (final (position, content) in contents.indexed)
            if (stations.isEmpty || target.printsCategory(content['category_id'] is int ? content['category_id'] as int : null)) position,
        ];
        if (mine.isNotEmpty) {
          lines.add({...item, 'bundle_contents': [for (final position in mine) contents[position]]});
          routedContents.addAll([for (final position in mine) (index, position)]);
        }
      }
      if (lines.isNotEmpty) {
        jobs.add((target, builder.orderList({...sale, 'items': lines}, config, width: target.width, station: stations.isEmpty ? null : target.name)));
      }
    }
    final results = await Future.wait([for (final (target, bytes) in jobs) send(target, bytes)]);
    final key = saleKey(sale);
    final failed = <SavedPrinter>[];
    final printed = <String>[];
    final failedJobs = <String, List<int>>{};
    for (final (index, ok) in results.indexed) {
      final (target, bytes) = jobs[index];
      if (ok) {
        printed.add(target.name);
      } else {
        failed.add(target);
        failedJobs[target.id] = bytes;
      }
    }
    // Hasil terbaru untuk penjualan ini menggantikan hasil sebelumnya.
    _failedProduction.remove(key);
    if (failedJobs.isNotEmpty) {
      _failedProduction[key] = failedJobs;
      while (_failedProduction.length > 10) {
        _failedProduction.remove(_failedProduction.keys.first);
      }
    }
    _publishProductionFailed();
    return ProductionResult(
      printed: printed,
      failed: failed,
      unrouted: [for (final (index, item) in items.indexed) ..._unroutedNames(index, item, routed, routedContents)],
    );
  }

  /// Nama yang tidak dicetak printer mana pun: barang biasa, atau isi paket
  /// ("Es teh (Paket Hemat)") yang kategorinya tidak punya printer.
  static List<String> _unroutedNames(int index, Map<String, dynamic> item, Set<int> routed, Set<(int, int)> routedContents) {
    final contents = ReceiptBuilder.bundleContents(item);
    if (contents.isEmpty) {
      return routed.contains(index) ? const [] : [item['description']?.toString() ?? ''];
    }
    return [
      for (final (position, content) in contents.indexed)
        if (!routedContents.contains((index, position))) '${content['name'] ?? ''} (${item['description'] ?? ''})',
    ];
  }

  /// Penanda penjualan untuk list yang belum tercetak.
  static String saleKey(Map<String, dynamic> sale) => (sale['client_uuid'] ?? sale['number'] ?? 'draft').toString();

  /// Penjualan [sale] punya list yang belum tercetak.
  bool hasFailedProduction(Map<String, dynamic> sale) => _failedProduction[saleKey(sale)]?.isNotEmpty ?? false;

  void _publishProductionFailed() {
    state = state.copyWith(productionFailed: {for (final failed in _failedProduction.values) ...failed.keys});
  }

  /// Cetak ulang list yang belum tercetak (hanya printer yang gagal):
  /// milik [sale] saja, atau semua bila [sale] kosong.
  Future<ProductionResult> retryProduction({Map<String, dynamic>? sale}) async {
    final all = [...state.production, if (state.printer != null) state.printer!];
    final keys = sale == null ? [..._failedProduction.keys] : [saleKey(sale)];
    final jobs = [
      for (final key in keys)
        for (final entry in (_failedProduction[key] ?? const <String, List<int>>{}).entries)
          if (all.where((printer) => printer.id == entry.key).firstOrNull case final target?) (key, target, entry.value),
    ];
    final results = await Future.wait([for (final (_, target, bytes) in jobs) send(target, bytes)]);
    final failed = <SavedPrinter>[];
    final printed = <String>[];
    for (final (index, ok) in results.indexed) {
      final (key, target, _) = jobs[index];
      if (ok) {
        printed.add(target.name);
        _failedProduction[key]?.remove(target.id);
      } else {
        failed.add(target);
      }
    }
    _failedProduction.removeWhere((_, failed) => failed.isEmpty);
    _publishProductionFailed();
    return ProductionResult(printed: printed, failed: failed);
  }

  /// Tes cetak ke [target].
  Future<PrintResult> testPrint(SavedPrinter target) async {
    final master = await ref.read(masterDataProvider.future);
    final builder = await ref.read(receiptBuilderProvider.future);
    final receipt = master?.receipt ?? const ReceiptConfig(companyName: 'Infois');
    final ok = await send(target, builder.testPage(receipt, width: target.width, logo: master?.logoBytes, title: target.name));
    return ok ? PrintResult.printed : PrintResult.failed;
  }
}

class PrinterException implements Exception {
  const PrinterException(this.message);

  final String message;

  @override
  String toString() => message;
}

final printerProvider = NotifierProvider<PrinterController, PrinterState>(PrinterController.new);
