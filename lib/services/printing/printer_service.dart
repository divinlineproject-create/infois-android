import 'dart:io';

import 'package:permission_handler/permission_handler.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';

class PrinterDevice {
  const PrinterDevice({required this.name, required this.mac});

  final String name;
  final String mac;
}

/// Waktu tunggu printer Bluetooth.
///
/// Plugin Bluetooth hanya memegang satu sambungan, dan `writeBytes` sudah
/// kembali saat data baru masuk antrean Bluetooth HP (belum sampai ke
/// printer). Bila sambungan langsung ditutup, sisa data hilang: struk
/// terpotong, atau printer menunggu sisa perintah gambar sehingga cetakan
/// berikutnya tidak keluar. Karena itu setelah menulis selalu ditunggu
/// sampai data terkirim, sebelum pindah printer atau memutus sambungan.
class BluetoothTiming {
  const BluetoothTiming({
    this.connectTimeout = const Duration(seconds: 12),
    this.connectAttempts = 3,
    this.retryPause = const Duration(milliseconds: 800),
    this.settle = const Duration(milliseconds: 300),
    this.switchPause = const Duration(milliseconds: 500),
    this.drainBase = const Duration(milliseconds: 700),
    this.drainBytesPerSecond = 6000,
    this.drainMax = const Duration(seconds: 15),
    this.writeTimeout = const Duration(seconds: 20),
    this.callTimeout = const Duration(seconds: 5),
    this.keepAlive = const Duration(seconds: 20),
  });

  /// Tanpa jeda dan tanpa batas waktu (tes).
  static const instant = BluetoothTiming(
    connectTimeout: null,
    connectAttempts: 3,
    retryPause: Duration.zero,
    settle: Duration.zero,
    switchPause: Duration.zero,
    drainBase: Duration.zero,
    drainBytesPerSecond: 0,
    drainMax: Duration.zero,
    writeTimeout: null,
    callTimeout: null,
    keepAlive: Duration.zero,
  );

  /// Batas waktu menyambung satu kali (null = tanpa batas).
  final Duration? connectTimeout;

  /// Berapa kali mencoba menyambung sebelum dinyatakan gagal.
  final int connectAttempts;

  /// Jeda antar percobaan menyambung (dikali nomor percobaan).
  final Duration retryPause;

  /// Jeda setelah tersambung sebelum mengirim data.
  final Duration settle;

  /// Jeda setelah memutus satu printer sebelum menyambung printer lain.
  final Duration switchPause;

  /// Waktu tunggu dasar setelah menulis, sebelum sambungan boleh diputus.
  final Duration drainBase;

  /// Perkiraan kecepatan kirim Bluetooth printer murah (byte per detik).
  final int drainBytesPerSecond;
  final Duration drainMax;

  /// Batas waktu menulis satu pekerjaan (null = tanpa batas).
  final Duration? writeTimeout;

  /// Batas waktu panggilan lain ke plugin (null = tanpa batas).
  final Duration? callTimeout;

  /// Sambungan dibiarkan terbuka sebentar untuk cetak ulang; setelah itu
  /// diputus supaya printer bisa dipakai HP/tablet lain. Nol = langsung.
  final Duration keepAlive;

  /// Lama menunggu sampai [bytes] terkirim ke printer.
  Duration drainFor(int bytes) {
    if (drainBytesPerSecond <= 0) {
      return drainBase > drainMax ? drainMax : drainBase;
    }
    final wait = drainBase + Duration(milliseconds: bytes * 1000 ~/ drainBytesPerSecond);
    return wait > drainMax ? drainMax : wait;
  }
}

/// Jalur ke printer (diganti di tes).
abstract class PrinterTransport {
  /// Waktu tunggu yang dipakai pengendali printer.
  BluetoothTiming get timing;

  Future<bool> requestPermissions();

  /// Izin Bluetooth sudah ada (tanpa menampilkan dialog).
  Future<bool> hasPermission();
  Future<bool> bluetoothOn();
  Future<List<PrinterDevice>> pairedDevices();
  Future<bool> connect(String mac);
  Future<bool> write(List<int> bytes);
  Future<void> disconnect();
}

/// Printer termal Bluetooth (Android: printer yang sudah dipasangkan di
/// pengaturan Bluetooth HP, SPP/Classic; iOS: BLE).
class BluetoothPrinterTransport implements PrinterTransport {
  @override
  BluetoothTiming get timing => const BluetoothTiming();

  @override
  Future<bool> hasPermission() async {
    if (!Platform.isAndroid) {
      return true;
    }
    final status = await Permission.bluetoothConnect.status;
    // Android 11 ke bawah tidak punya izin ini: dianggap diizinkan.
    return status.isGranted || status.isLimited || await PrintBluetoothThermal.isPermissionBluetoothGranted;
  }

  @override
  Future<bool> requestPermissions() async {
    if (!Platform.isAndroid) {
      return true;
    }
    // Hanya printer yang sudah dipasangkan (tanpa memindai): lokasi tidak
    // perlu. BLUETOOTH_SCAN tetap diminta (Android 12+) karena plugin
    // memanggil cancelDiscovery() sebelum menyambung. Android 11 ke bawah:
    // keduanya dianggap diizinkan oleh permission_handler.
    final statuses = await [Permission.bluetoothConnect, Permission.bluetoothScan].request();
    final connect = statuses[Permission.bluetoothConnect];
    // Android 11 ke bawah tidak punya izin BLUETOOTH_CONNECT (dianggap diizinkan).
    return connect == null || connect.isGranted || connect.isLimited || await PrintBluetoothThermal.isPermissionBluetoothGranted;
  }

  @override
  Future<bool> bluetoothOn() => PrintBluetoothThermal.bluetoothEnabled;

  @override
  Future<List<PrinterDevice>> pairedDevices() async => [for (final device in await PrintBluetoothThermal.pairedBluetooths) PrinterDevice(name: device.name, mac: device.macAdress)];

  @override
  Future<bool> connect(String mac) => PrintBluetoothThermal.connect(macPrinterAddress: mac);

  @override
  Future<bool> write(List<int> bytes) => PrintBluetoothThermal.writeBytes(bytes);

  @override
  Future<void> disconnect() async {
    await PrintBluetoothThermal.disconnect;
  }
}

/// Printer jaringan (Wi-Fi / LAN): perintah ESC/POS mentah lewat TCP
/// (umumnya port 9100). Diganti di tes.
abstract class NetworkPrinterTransport {
  Future<bool> send(String host, int port, List<int> bytes);

  /// Alamat IP printer di jaringan yang sama dengan HP (port [port] terbuka).
  Future<List<String>> discover({int port = 9100});
}

class SocketPrinterTransport implements NetworkPrinterTransport {
  const SocketPrinterTransport({this.connectTimeout = const Duration(seconds: 4), this.probeTimeout = const Duration(milliseconds: 700)});

  final Duration connectTimeout;
  final Duration probeTimeout;

  @override
  Future<bool> send(String host, int port, List<int> bytes) async {
    Socket? socket;
    try {
      socket = await Socket.connect(host, port, timeout: connectTimeout);
      socket.add(bytes);
      await socket.flush().timeout(const Duration(seconds: 10));
      // Sebagian printer tidak menutup sambungannya: cukup tunggu sebentar.
      await socket.close().timeout(const Duration(seconds: 2), onTimeout: () => socket);
      return true;
    } on Object {
      return false;
    } finally {
      socket?.destroy();
    }
  }

  @override
  Future<List<String>> discover({int port = 9100}) async {
    final own = <String>{};
    final prefixes = <String>{};
    for (final interface in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      for (final address in interface.addresses) {
        final parts = address.address.split('.');
        if (parts.length == 4 && isPrivateIPv4(address.address)) {
          own.add(address.address);
          prefixes.add(parts.take(3).join('.'));
        }
      }
    }
    final candidates = [
      for (final prefix in prefixes)
        for (var host = 1; host < 255; host++)
          if (!own.contains('$prefix.$host')) '$prefix.$host',
    ];
    final found = <String>[];
    // Dicoba bertahap (48 sekaligus) supaya jaringan & HP tidak terbebani.
    for (var start = 0; start < candidates.length; start += 48) {
      final batch = candidates.skip(start).take(48);
      final open = await Future.wait(
        batch.map((host) async {
          try {
            final socket = await Socket.connect(host, port, timeout: probeTimeout);
            socket.destroy();
            return host;
          } on Object {
            return null;
          }
        }),
      );
      found.addAll(open.whereType<String>());
    }
    return found;
  }

  static bool isPrivateIPv4(String address) {
    final parts = [for (final part in address.split('.')) int.tryParse(part) ?? -1];
    if (parts.length != 4) {
      return false;
    }
    return parts[0] == 10 || (parts[0] == 172 && parts[1] >= 16 && parts[1] <= 31) || (parts[0] == 192 && parts[1] == 168);
  }
}
