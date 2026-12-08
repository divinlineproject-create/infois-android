import 'dart:async';
import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../domain/models.dart';

/// Database HP sedang dimuat ulang (perusahaan diganti, keluar, atau dibuka
/// ulang setelah tertutup): pekerjaan diulang sebentar lagi.
class LocalDbClosedException implements Exception {
  const LocalDbClosedException([this.message = 'Data kasir sedang dimuat ulang. Coba lagi sebentar lagi.']);

  final String message;

  @override
  String toString() => message;
}

/// Database lokal per user + perusahaan (data perusahaan terpisah). Menyimpan
/// salinan data master, outbox transaksi, riwayat nota, dan pengaturan sinkron.
class LocalDb {
  LocalDb(this.db);

  final Database db;

  int _holds = 0;
  bool _closeRequested = false;
  Completer<void>? _waiting;
  Future<void>? _closed;

  /// Masih bisa dipakai (belum diminta tutup dan koneksinya terbuka).
  bool get isOpen => !_closeRequested && db.isOpen;

  /// 2: tabel `held_orders` (pesanan tersimpan kasir).
  /// 3: kolom `barcode` + `category_id` di `products` (scan kamera, chip Kategori).
  /// 4: harga level pelanggan (`level_tiers` barang, `level_id` pelanggan) —
  ///    tanpa kolom baru, hanya tarikan berikutnya penuh.
  /// 5: paket / bundling (`is_bundle`, `bundle_items` barang, aplikasi
  ///    1.0.18) — tanpa kolom baru (isi barang disimpan sebagai JSON), hanya
  ///    tarikan berikutnya penuh supaya paket yang sudah ada ikut terisi.
  static const int version = 5;

  /// Kunci meta daftar kategori barang (JSON, dari sync/pull).
  static const String categoriesKey = 'product_categories';

  static String fileName(int userId, int tenantId) => 'infois_u${userId}_t$tenantId.db';

  static Future<LocalDb> open(String path, {DatabaseFactory? factory}) async {
    final options = OpenDatabaseOptions(version: version, onCreate: (db, _) => _create(db), onUpgrade: _upgrade);
    // Koneksi pribadi, bukan "single instance" bersama: tanpa ini sinkron
    // latar (WorkManager, engine Flutter lain di proses yang sama) atau
    // pembuka kedua mendapat koneksi yang SAMA lalu menutupnya, sehingga
    // aplikasi gagal dengan `database_closed 1`.
    options.singleInstance = false;
    return LocalDb(await (factory ?? databaseFactory).openDatabase(path, options: options));
  }

  static Future<void> _create(Database db) async {
    final batch = db.batch();
    batch.execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)');
    batch.execute(
      'CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT NOT NULL, sku TEXT, search TEXT NOT NULL, is_active INTEGER NOT NULL, data TEXT NOT NULL, '
      'barcode TEXT, category_id INTEGER)',
    );
    batch.execute('CREATE INDEX products_search ON products (search)');
    batch.execute('CREATE INDEX products_barcode ON products (barcode)');
    batch.execute('CREATE TABLE customers (key TEXT PRIMARY KEY, id INTEGER, client_uuid TEXT, name TEXT NOT NULL, search TEXT NOT NULL, data TEXT NOT NULL)');
    batch.execute(
      'CREATE TABLE outbox (seq INTEGER PRIMARY KEY AUTOINCREMENT, client_uuid TEXT NOT NULL UNIQUE, type TEXT NOT NULL, data TEXT NOT NULL, '
      "status TEXT NOT NULL DEFAULT 'pending', attempts INTEGER NOT NULL DEFAULT 0, last_error TEXT, result TEXT, created_at TEXT NOT NULL, sent_at TEXT)",
    );
    batch.execute(
      'CREATE TABLE sales (client_uuid TEXT PRIMARY KEY, number TEXT, created_at TEXT NOT NULL, total TEXT NOT NULL, '
      "sync_status TEXT NOT NULL DEFAULT 'menunggu', message TEXT, data TEXT NOT NULL)",
    );
    batch.execute('CREATE INDEX sales_created ON sales (created_at)');
    batch.execute(
      'CREATE TABLE shifts (client_uuid TEXT PRIMARY KEY, opened_at TEXT NOT NULL, closed_at TEXT, opening_cash TEXT NOT NULL, '
      'closing_cash TEXT, data TEXT NOT NULL)',
    );
    _createHeldOrders(batch);
    await batch.commit(noResult: true);
  }

  static Future<void> _upgrade(Database db, int from, int to) async {
    final batch = db.batch();
    if (from < 2) {
      _createHeldOrders(batch);
    }
    await batch.commit(noResult: true);
    if (from < 3) {
      await _addCatalogColumns(db);
    }
    if (from < 5) {
      await _forceFullPull(db);
    }
  }

  /// Data barang & pelanggan di HP disimpan dari versi aplikasi yang belum
  /// mengenal isinya (harga level di versi 4, isi paket di versi 5), jadi
  /// isinya belum ada: cursor sinkron dihapus supaya tarikan berikutnya
  /// penuh dan mengisi semuanya.
  static Future<void> _forceFullPull(Database db) async {
    final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'meta'");
    if (tables.isNotEmpty) {
      await db.delete('meta', where: 'key IN (?, ?)', whereArgs: ['sync_cursor', 'last_full_pull']);
    }
  }

  /// Versi 3: barcode & kategori. Data barang lama belum punya isinya, jadi
  /// cursor sinkron dihapus: tarikan berikutnya penuh dan mengisi semuanya.
  static Future<void> _addCatalogColumns(Database db) async {
    final columns = {for (final row in await db.rawQuery('PRAGMA table_info(products)')) row['name'].toString()};
    if (columns.isEmpty) {
      return;
    }
    if (!columns.contains('barcode')) {
      await db.execute('ALTER TABLE products ADD COLUMN barcode TEXT');
    }
    if (!columns.contains('category_id')) {
      await db.execute('ALTER TABLE products ADD COLUMN category_id INTEGER');
    }
    await db.execute('CREATE INDEX IF NOT EXISTS products_barcode ON products (barcode)');
    await db.delete('meta', where: 'key IN (?, ?)', whereArgs: ['sync_cursor', 'last_full_pull']);
  }

  /// Pesanan tersimpan (open bill): isi keranjang sebagai JSON, dilanjutkan nanti.
  static void _createHeldOrders(Batch batch) {
    batch.execute(
      'CREATE TABLE IF NOT EXISTS held_orders (id TEXT PRIMARY KEY, name TEXT NOT NULL, total TEXT NOT NULL, '
      'item_count INTEGER NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, data TEXT NOT NULL)',
    );
  }

  /// Tahan database tetap terbuka selama [action] berjalan (mis. satu siklus
  /// sinkron). [close] yang diminta di tengah jalan menunggu sampai selesai.
  Future<T> hold<T>(Future<T> Function() action) async {
    _holds++;
    try {
      return await action();
    } finally {
      _holds--;
      if (_holds == 0 && _closeRequested) {
        unawaited(_closeNow());
      }
    }
  }

  /// Pekerjaan pengguna (bayar, simpan pesanan, shift, pelanggan baru):
  /// database tetap terbuka sampai [action] selesai walau perusahaan diganti
  /// / pengguna keluar di tengah jalan. Bila database sudah ditutup (workspace
  /// diganti), [LocalDbClosedException] berbahasa sehari-hari, bukan
  /// `database_closed`.
  Future<T> guard<T>(Future<T> Function() action) async {
    if (!isOpen) {
      throw const LocalDbClosedException();
    }
    try {
      return await hold(action);
    } on DatabaseException catch (error) {
      if (error.isDatabaseClosedError()) {
        throw const LocalDbClosedException();
      }
      rethrow;
    }
  }

  /// Tutup database. Aman dipanggil berkali-kali; bila masih dipakai
  /// ([hold]), penutupan ditunda sampai pemakaian terakhir selesai.
  Future<void> close() {
    _closeRequested = true;
    if (_holds > 0) {
      return (_waiting ??= Completer<void>()).future;
    }
    return _closeNow();
  }

  Future<void> _closeNow() => _closed ??= () async {
        try {
          if (db.isOpen) {
            await db.close();
          }
        } catch (_) {
          // Sudah tertutup dari luar: tidak ada lagi yang perlu ditutup.
        } finally {
          final waiting = _waiting;
          if (waiting != null && !waiting.isCompleted) {
            waiting.complete();
          }
        }
      }();

  // ---------------------------------------------------------------- meta

  Future<String?> getMeta(String key) async {
    final rows = await db.query('meta', where: 'key = ?', whereArgs: [key], limit: 1);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  Future<void> setMeta(String key, String? value) async {
    if (value == null) {
      await db.delete('meta', where: 'key = ?', whereArgs: [key]);
      return;
    }
    await db.insert('meta', {'key': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Map<String, dynamic>?> getJson(String key) async {
    final value = await getMeta(key);
    return value == null ? null : Map<String, dynamic>.from(jsonDecode(value) as Map);
  }

  Future<void> setJson(String key, Object? value) => setMeta(key, value == null ? null : jsonEncode(value));

  // ------------------------------------------------------------ products

  Future<void> upsertProducts(List<Product> products) async {
    final batch = db.batch();
    for (final product in products) {
      batch.insert(
        'products',
        {
          'id': product.id,
          'name': product.name,
          'sku': product.sku,
          'barcode': product.barcode,
          'category_id': product.categoryId,
          'search': '${product.name} ${product.sku ?? ''} ${product.barcode ?? ''} ${product.categoryName ?? ''}'.toLowerCase(),
          'is_active': product.isActive ? 1 : 0,
          'data': jsonEncode(product.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  /// Hapus barang yang tidak ada lagi di server.
  Future<void> keepProducts(List<int> ids) async {
    final existing = (await db.query('products', columns: ['id'])).map((row) => row['id'] as int).toSet();
    final remove = existing.difference(ids.toSet());
    if (remove.isEmpty) {
      return;
    }
    final batch = db.batch();
    for (final id in remove) {
      batch.delete('products', where: 'id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Product>> products({String query = '', bool activeOnly = true, int limit = 500}) async {
    final where = <String>[];
    final args = <Object>[];
    if (activeOnly) {
      where.add('is_active = 1');
    }
    for (final word in query.toLowerCase().split(RegExp(r'\s+')).where((word) => word.isNotEmpty)) {
      where.add('search LIKE ?');
      args.add('%$word%');
    }
    final rows = await db.query('products', where: where.isEmpty ? null : where.join(' AND '), whereArgs: args, orderBy: 'name COLLATE NOCASE', limit: limit);
    return [for (final row in rows) Product.fromJson(Map<String, dynamic>.from(jsonDecode(row['data'] as String) as Map))];
  }

  /// Barang dengan id tertentu (aktif maupun nonaktif), mis. hasil Input AI.
  Future<Map<int, Product>> productsByIds(Iterable<int> ids) async {
    final unique = ids.toSet().toList();
    if (unique.isEmpty) {
      return const {};
    }
    final rows = await db.query('products', where: 'id IN (${List.filled(unique.length, '?').join(',')})', whereArgs: unique);
    return {
      for (final row in rows) row['id'] as int: Product.fromJson(Map<String, dynamic>.from(jsonDecode(row['data'] as String) as Map)),
    };
  }

  /// Barang untuk kode hasil scan / ketik: barcode dulu, lalu SKU (huruf
  /// besar/kecil tidak dibedakan). Barang aktif selalu didahulukan (barcode
  /// aktif → SKU aktif); kode yang hanya cocok dengan barang nonaktif tidak
  /// dijual ([CodeLookup.inactive]). Server tetap menerima penjualan offline
  /// lama yang memuat barang nonaktif (dengan peringatan).
  Future<CodeLookup> lookupCode(String code) async {
    final text = code.trim().toLowerCase();
    if (text.isEmpty) {
      return CodeLookup.none;
    }
    Product decode(Map<String, Object?> row) => Product.fromJson(Map<String, dynamic>.from(jsonDecode(row['data'] as String) as Map));
    final byBarcode = await db.query('products', where: 'LOWER(barcode) = ?', whereArgs: [text], orderBy: 'is_active DESC, id');
    final bySku = await db.query('products', where: 'LOWER(sku) = ?', whereArgs: [text], orderBy: 'is_active DESC, id');
    for (final row in [...byBarcode, ...bySku]) {
      if (row['is_active'] == 1) {
        return CodeLookup(product: decode(row));
      }
    }
    final inactive = [...byBarcode, ...bySku].firstOrNull;
    return inactive == null ? CodeLookup.none : CodeLookup(inactive: decode(inactive));
  }

  /// Barang AKTIF untuk kode scan/ketik (lihat [lookupCode]), atau null.
  Future<Product?> productByCode(String code) async => (await lookupCode(code)).product;

  // ---------------------------------------------------------- categories

  Future<void> saveCategories(List<ProductCategory> categories) =>
      setMeta(categoriesKey, jsonEncode([for (final category in categories) category.toJson()]));

  /// Kategori barang tersimpan, urut seperti di web (urutan lalu nama).
  Future<List<ProductCategory>> categories() async {
    final raw = await getMeta(categoriesKey);
    if (raw == null) {
      return const [];
    }
    final list = [for (final item in jsonDecode(raw) as List) ProductCategory.fromJson(Map<String, dynamic>.from(item as Map))];
    list.sort((a, b) => a.sort != b.sort ? a.sort.compareTo(b.sort) : a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  Future<int> productCount() async => Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM products')) ?? 0;

  // ----------------------------------------------------------- customers

  Future<void> upsertCustomers(List<Customer> customers) async {
    final batch = db.batch();
    for (final customer in customers) {
      if (customer.id != null && customer.clientUuid != null) {
        // Pelanggan yang dibuat di HP sudah punya id server: hapus versi sementara.
        batch.delete('customers', where: 'key = ?', whereArgs: ['uuid:${customer.clientUuid}']);
      }
      batch.insert(
        'customers',
        {
          'key': customer.key,
          'id': customer.id,
          'client_uuid': customer.clientUuid,
          'name': customer.name,
          'search': '${customer.name} ${customer.phone ?? ''}'.toLowerCase(),
          'data': jsonEncode(customer.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  /// Hapus pelanggan server yang sudah dihapus (pelanggan baru dari HP tetap).
  Future<void> keepCustomers(List<int> ids) async {
    final keep = ids.toSet();
    final rows = await db.query('customers', columns: ['key', 'id'], where: 'id IS NOT NULL');
    final batch = db.batch();
    for (final row in rows) {
      if (!keep.contains(row['id'] as int)) {
        batch.delete('customers', where: 'key = ?', whereArgs: [row['key']]);
      }
    }
    await batch.commit(noResult: true);
  }

  /// Data terbaru pelanggan [customer] di HP: cocok `id`, atau `client_uuid`
  /// untuk pelanggan buatan HP. Null bila sudah tidak ada.
  Future<Customer?> customerFor(Customer customer) async {
    final rows = customer.id != null
        ? await db.query('customers', where: 'id = ?', whereArgs: [customer.id], limit: 1)
        : customer.clientUuid != null
            ? await db.query('customers', where: 'client_uuid = ?', whereArgs: [customer.clientUuid], limit: 1)
            : const <Map<String, Object?>>[];
    return rows.isEmpty ? null : Customer.fromJson(Map<String, dynamic>.from(jsonDecode(rows.first['data'] as String) as Map));
  }

  Future<List<Customer>> customers({String query = '', int limit = 100}) async {
    final where = <String>[];
    final args = <Object>[];
    for (final word in query.toLowerCase().split(RegExp(r'\s+')).where((word) => word.isNotEmpty)) {
      where.add('search LIKE ?');
      args.add('%$word%');
    }
    final rows = await db.query('customers', where: where.isEmpty ? null : where.join(' AND '), whereArgs: args, orderBy: 'name COLLATE NOCASE', limit: limit);
    return [for (final row in rows) Customer.fromJson(Map<String, dynamic>.from(jsonDecode(row['data'] as String) as Map))];
  }

  // ---------------------------------------------------------------- sales

  Future<void> saveSale(String clientUuid, {required String? number, required DateTime createdAt, required String total, required Map<String, dynamic> data}) async {
    await db.insert(
      'sales',
      {'client_uuid': clientUuid, 'number': number, 'created_at': createdAt.toIso8601String(), 'total': total, 'sync_status': 'menunggu', 'data': jsonEncode(data)},
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  /// Satu penjualan di HP menurut `client_uuid` (data struk terbaru).
  Future<Map<String, dynamic>?> sale(String clientUuid) async {
    final rows = await db.query('sales', where: 'client_uuid = ?', whereArgs: [clientUuid], limit: 1);
    return rows.isEmpty ? null : Map<String, dynamic>.from(jsonDecode(rows.first['data'] as String) as Map);
  }

  Future<void> updateSaleSync(String clientUuid, {required String status, String? number, String? message, Map<String, dynamic>? patch}) async {
    final rows = await db.query('sales', where: 'client_uuid = ?', whereArgs: [clientUuid], limit: 1);
    if (rows.isEmpty) {
      return;
    }
    final data = Map<String, dynamic>.from(jsonDecode(rows.first['data'] as String) as Map)..addAll(patch ?? const {});
    if (number != null) {
      data['number'] = number;
    }
    await db.update(
      'sales',
      {'sync_status': status, 'message': message, if (number != null) 'number': number, 'data': jsonEncode(data)},
      where: 'client_uuid = ?',
      whereArgs: [clientUuid],
    );
  }

  /// Tandai nota HP ini Dibatalkan (Batalkan transaksi di server berhasil):
  /// status sinkron tetap, struk menampilkan Dibatalkan + waktu & alasannya,
  /// tidak dihitung di ringkasan kasir. [voidedAt] = waktu batal dari
  /// server, atau saat ini bila server tidak mengirimnya.
  Future<void> markSaleVoid(String clientUuid, {int? invoiceId, String? reason, DateTime? voidedAt}) async {
    final rows = await db.query('sales', where: 'client_uuid = ?', whereArgs: [clientUuid], limit: 1);
    if (rows.isEmpty) {
      return;
    }
    final data = Map<String, dynamic>.from(jsonDecode(rows.first['data'] as String) as Map)
      ..['invoice_status'] = 'void'
      ..['void_reason'] = reason
      ..['voided_at'] = (voidedAt ?? DateTime.now()).toUtc().toIso8601String();
    if (invoiceId != null) {
      data['invoice_id'] = invoiceId;
    }
    await db.update('sales', {'data': jsonEncode(data)}, where: 'client_uuid = ?', whereArgs: [clientUuid]);
  }

  Future<List<Map<String, dynamic>>> recentSales({int limit = 100, String? shiftClientUuid}) async {
    final rows = await db.query('sales', orderBy: 'created_at DESC', limit: limit);
    final sales = [
      for (final row in rows)
        {
          ...Map<String, dynamic>.from(jsonDecode(row['data'] as String) as Map),
          'sync_status': row['sync_status'],
          'sync_message': row['message'],
        },
    ];
    return shiftClientUuid == null ? sales : sales.where((sale) => sale['shift_client_uuid'] == shiftClientUuid).toList();
  }

  // --------------------------------------------------------------- shifts

  Future<void> saveShift(Map<String, dynamic> shift) async {
    await db.insert(
      'shifts',
      {
        'client_uuid': shift['client_uuid'],
        'opened_at': shift['opened_at'],
        'closed_at': shift['closed_at'],
        'opening_cash': shift['opening_cash'],
        'closing_cash': shift['closing_cash'],
        'data': jsonEncode(shift),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Satu shift di HP menurut `client_uuid` (sudah ditutup atau belum).
  Future<Map<String, dynamic>?> shift(String clientUuid) async {
    final rows = await db.query('shifts', where: 'client_uuid = ?', whereArgs: [clientUuid], limit: 1);
    return rows.isEmpty ? null : Map<String, dynamic>.from(jsonDecode(rows.first['data'] as String) as Map);
  }

  Future<Map<String, dynamic>?> openShift() async {
    final rows = await db.query('shifts', where: 'closed_at IS NULL', orderBy: 'opened_at DESC', limit: 1);
    return rows.isEmpty ? null : Map<String, dynamic>.from(jsonDecode(rows.first['data'] as String) as Map);
  }

  // ------------------------------------------------- hapus semua transaksi

  /// Owner menekan "Hapus semua transaksi" di web: buang penjualan, shift,
  /// pesanan tersimpan, dan antrean penjualan/shift di HP yang dibuat
  /// sebelum [cutoff] (server menolaknya). Pelanggan baru di antrean tetap
  /// dikirim karena pelanggan tidak ikut dihapus. Mengembalikan jumlah baris
  /// yang dibuang.
  Future<int> dropTransactionsBefore(DateTime cutoff) => db.transaction((txn) async {
        var removed = 0;

        Future<List<Object?>> stale(String table, String key, String time, {String? where}) async {
          final rows = await txn.query(table, columns: [key, time], where: where);
          return [
            for (final row in rows)
              if (_isBefore(row[time], cutoff)) row[key],
          ];
        }

        Future<void> drop(String table, String key, List<Object?> ids) async {
          for (var start = 0; start < ids.length; start += 500) {
            final chunk = ids.sublist(start, (start + 500).clamp(0, ids.length));
            removed += await txn.delete(table, where: '$key IN (${List.filled(chunk.length, '?').join(', ')})', whereArgs: chunk);
          }
        }

        final shifts = await stale('shifts', 'client_uuid', 'opened_at');
        await drop('sales', 'client_uuid', await stale('sales', 'client_uuid', 'created_at'));
        await drop('shifts', 'client_uuid', shifts);
        await drop('held_orders', 'id', await stale('held_orders', 'id', 'updated_at'));
        await drop('outbox', 'client_uuid', await stale('outbox', 'client_uuid', 'created_at', where: "type IN ('sale', 'shift_open', 'shift_close')"));

        // Tutup shift lama yang baru dicatat sesudahnya: shift-nya sudah tidak ada di server.
        final closes = await txn.query('outbox', columns: ['client_uuid', 'data'], where: "type = 'shift_close'");
        await drop('outbox', 'client_uuid', [
          for (final row in closes)
            if (shifts.contains((jsonDecode(row['data'] as String) as Map)['shift_client_uuid'])) row['client_uuid'],
        ]);

        return removed;
      });

  static bool _isBefore(Object? value, DateTime cutoff) {
    final time = value is String ? DateTime.tryParse(value) : null;
    return time != null && time.isBefore(cutoff);
  }
}
