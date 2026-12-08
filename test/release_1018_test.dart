import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infois/app.dart';
import 'package:infois/core/config.dart';
import 'package:infois/data/app_storage.dart';
import 'package:infois/data/local_db.dart';
import 'package:infois/data/outbox_store.dart';
import 'package:infois/domain/models.dart';
import 'package:infois/domain/record_models.dart';
import 'package:infois/services/file_downloads.dart';
import 'package:infois/services/printing/receipt_builder.dart';
import 'package:infois/services/sync_engine.dart';
import 'package:infois/state/pos_state.dart' show cartProvider;
import 'package:infois/state/printer_controller.dart';
import 'package:infois/state/session.dart';
import 'package:infois/state/sync_controller.dart';
import 'package:infois/state/workspace.dart';
import 'package:infois/ui/screens/catatan_screen.dart' show saleTimeLabel;
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fakes.dart';
import 'support/file_fakes.dart';

/// Aplikasi 1.0.18: paket / bundling di list dapur, jam & kasir di nota
/// (DIBATALKAN di struk), Gudang stok kasir, dan pemberitahuan versi baru.
void main() {
  setUpAll(() async {
    await initializeDateFormatting('id_ID');
    await preloadEscPosProfile();
  });

  String text(List<int> bytes) => latin1.decode(bytes, allowInvalid: true);
  const config = ReceiptConfig(companyName: 'Warung Tes');

  const paket = Product(
    id: 30,
    name: 'Paket Hemat',
    unit: 'paket',
    price: '25000.00',
    hasComposition: true,
    isBundle: true,
    units: [UnitOption(name: 'dus', factor: '2.000000', price: '50000.00')],
    bundleItems: [
      BundleItem(productId: 31, name: 'Nasi ayam', quantity: '1.000000', unit: 'porsi', categoryId: 1),
      BundleItem(productId: 32, name: 'Es teh', quantity: '1.000000', unit: 'gelas', categoryId: 2),
      BundleItem(productId: 33, name: 'Kerupuk', quantity: '0.500000', unit: 'bungkus'),
    ],
  );
  const menuResep = Product(id: 40, name: 'Kopi susu', unit: 'gelas', price: '18000.00', hasComposition: true);

  group('paket / bundling', () {
    test('sync/pull: is_bundle + bundle_items tersimpan di HP; cache lama tanpa kunci = bukan paket', () async {
      final parsed = Product.fromJson({
        'id': 30,
        'name': 'Paket Hemat',
        'unit': 'paket',
        'price': '25000.00',
        'is_bundle': true,
        'bundle_items': [
          {'product_id': 31, 'name': 'Nasi ayam', 'quantity': '2.000000', 'unit': 'porsi', 'category_id': 1},
          {'product_id': 32, 'name': 'Es teh', 'quantity': '1', 'unit': 'gelas', 'category_id': null},
          {'product_id': null, 'name': 'rusak'},
        ],
      });
      expect(parsed.isBundle, isTrue);
      expect([for (final item in parsed.bundleItems) '${item.productId}:${item.name}:${item.quantity}:${item.unit}:${item.categoryId}'], ['31:Nasi ayam:2.000000:porsi:1', '32:Es teh:1.000000:gelas:null']);
      final old = Product.fromJson({'id': 1, 'name': 'Kopi', 'unit': 'gelas', 'price': '10000'});
      expect(old.isBundle, isFalse);
      expect(old.bundleItems, isEmpty);

      final local = await memoryDb();
      addTearDown(local.close);
      await local.upsertProducts([parsed]);
      final stored = (await local.productsByIds([30]))[30]!;
      expect(stored.isBundle, isTrue);
      expect(stored.bundleItems.map((item) => item.name), ['Nasi ayam', 'Es teh']);
    });

    test('database versi 4 dinaikkan ke 5: tarikan berikutnya penuh supaya paket yang sudah ada terisi', () async {
      sqfliteFfiInit();
      final dir = await Directory.systemTemp.createTemp('infois_bundle');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/v4.db';
      final old = await databaseFactoryFfiNoIsolate.openDatabase(path, options: OpenDatabaseOptions(version: 4, onCreate: (db, _) async {
        await db.execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)');
        await db.insert('meta', {'key': MetaKeys.cursor, 'value': '2026-12-01T00:00:00Z'});
        await db.insert('meta', {'key': MetaKeys.lastFullPull, 'value': '2026-12-01T00:00:00Z'});
        await db.insert('meta', {'key': 'x', 'value': 'tetap'});
      }));
      await old.close();

      final local = await LocalDb.open(path, factory: databaseFactoryFfiNoIsolate);
      addTearDown(local.close);
      expect(await local.getMeta(MetaKeys.cursor), isNull);
      expect(await local.getMeta(MetaKeys.lastFullPull), isNull);
      expect(await local.getMeta('x'), 'tetap');
    });

    test('list dapur: isi paket di bawah nama paket (jumlah × baris × isi satuan), sebelum add-on & catatan; struk satu baris', () async {
      final builder = await ReceiptBuilder.create();
      final sale = {
        'number': 'POS-K1/000020',
        'created_at': DateTime(2026, 12, 9, 12, 5).toUtc().toIso8601String(),
        'cashier': 'Sari',
        'items': [
          {
            'product_id': 30,
            'description': 'Paket Hemat',
            'quantity': '2.000000',
            'unit': 'paket',
            'unit_price': '25000',
            'line_total': '50000',
            'note': 'es dipisah',
            'addons': [
              {'id': 50, 'name': 'Sambal', 'unit': 'porsi', 'quantity': '1', 'price': '0'},
            ],
          },
          {'product_id': 30, 'description': 'Paket Hemat', 'quantity': '1', 'unit': 'dus', 'unit_price': '50000', 'line_total': '50000'},
          {'product_id': 40, 'description': 'Kopi susu', 'quantity': '1', 'unit': 'gelas', 'unit_price': '18000', 'line_total': '18000'},
          {'product_id': null, 'description': 'Ongkir', 'quantity': '1', 'unit_price': '5000', 'line_total': '5000', 'charge': true},
        ],
        'payments': [
          {'method': 'cash', 'amount': '123000'},
        ],
        'subtotal': '123000',
        'total': '123000',
      };
      final kitchen = ReceiptBuilder.withBundleContents(sale, {30: paket, 40: menuResep});
      expect(sale['items'] is List && (sale['items'] as List).first is Map && ((sale['items'] as List).first as Map).containsKey('bundle_contents'), isFalse, reason: 'Data penjualan asli tidak diubah.');
      final first = ReceiptBuilder.bundleContents(Map<String, dynamic>.from((kitchen['items'] as List)[0] as Map));
      expect([for (final content in first) '${content['quantity']} ${content['unit']} ${content['name']}'], ['2.000000 porsi Nasi ayam', '2.000000 gelas Es teh', '1.000000 bungkus Kerupuk']);
      final perDus = ReceiptBuilder.bundleContents(Map<String, dynamic>.from((kitchen['items'] as List)[1] as Map));
      expect([for (final content in perDus) content['quantity']], ['2.000000', '2.000000', '1.000000'], reason: '1 dus isi 2 paket.');
      expect(ReceiptBuilder.bundleContents(Map<String, dynamic>.from((kitchen['items'] as List)[2] as Map)), isEmpty, reason: 'Bahan menu resep tidak dicetak.');

      final list = text(builder.orderList(kitchen, config, width: 58));
      final order = ['2 paket  Paket Hemat', '   - 2 porsi Nasi ayam', '   - 2 gelas Es teh', '   - 1 bungkus Kerupuk', '   + Sambal', '   >> es dipisah', '1 dus  Paket Hemat'];
      final positions = [for (final part in order) list.indexOf(part)];
      expect(positions.every((position) => position >= 0), isTrue, reason: 'Semua baris tercetak: $positions');
      expect([...positions]..sort(), positions, reason: 'Isi paket di bawah nama paket, sebelum add-on & catatan.');
      expect(list.indexOf('   - 2 porsi Nasi ayam', list.indexOf('1 dus  Paket Hemat')), greaterThan(0), reason: '1 dus isi 2 paket.');
      expect(list, isNot(contains('Ongkir')));

      final half = ReceiptBuilder.withBundleContents({
        'items': [
          {'product_id': 30, 'description': 'Paket Hemat', 'quantity': '1', 'unit': 'paket'},
        ],
      }, {30: paket});
      expect(text(builder.orderList(half, config, width: 58)), contains('- 0,5 bungkus Kerupuk'), reason: 'Desimal gaya Indonesia, nol di belakang dibuang.');

      final receipt = text(builder.sale(kitchen, config, width: 58));
      expect(receipt, contains('Paket Hemat'));
      expect(receipt, isNot(anyOf(contains('Nasi ayam'), contains('Es teh'))), reason: 'Struk tidak pernah memuat isi paket.');
      expect(ReceiptBuilder.plainText(kitchen, config), isNot(contains('Nasi ayam')));
    });
  });

  group('nota: waktu transaksi & kasir', () {
    test('struk HP: tanggal + jam HP dan kasir; struk server: sold_at, atau tanggal saja bila null', () async {
      final builder = await ReceiptBuilder.create();
      final local = {
        'number': 'POS-K1/000001',
        'created_at': DateTime(2026, 12, 9, 14, 5).toUtc().toIso8601String(),
        'cashier': 'Rani',
        'items': const [],
        'payments': const [],
        'total': '0',
      };
      final printed = text(builder.sale(local, config, width: 58));
      expect(printed, allOf(contains('09/12/2026 14:05'), contains('Rani')));
      expect(text(builder.sale(local, const ReceiptConfig(companyName: 'Warung Tes', showCashier: false), width: 58)), isNot(contains('Rani')));

      final known = {...local, 'date': '2026-12-08', 'created_at': DateTime(2026, 12, 8, 21, 30).toUtc().toIso8601String(), 'sold_at': DateTime(2026, 12, 8, 21, 30).toUtc().toIso8601String()};
      expect(text(builder.sale(known, config, width: 58)), contains('08/12/2026 21:30'));
      final unknown = {...local, 'date': '2026-12-08', 'created_at': '2026-12-08T00:00:00+07:00', 'sold_at': null};
      final dateOnly = text(builder.sale(unknown, config, width: 58));
      expect(dateOnly, contains('08/12/2026'));
      expect(dateOnly, isNot(contains('08/12/2026 ')), reason: 'Jam tidak diketahui: tanggal saja.');
      expect(ReceiptBuilder.screenTime(unknown), '8 Des 2026');
      expect(ReceiptBuilder.screenTime(known), '8 Des 2026 21:30');
    });

    test('nota dibatalkan: cap DIBATALKAN + waktu & alasan, tanpa LUNAS / sisa tagihan (HP & server)', () async {
      final builder = await ReceiptBuilder.create();
      final voidedAt = DateTime(2026, 12, 9, 15, 30);
      final server = {
        'number': 'POS-K1/000002',
        'status': 'void',
        'date': '2026-12-09',
        'sold_at': DateTime(2026, 12, 9, 10, 0).toUtc().toIso8601String(),
        'cashier': 'Rani',
        'items': [
          {'description': 'Kopi', 'quantity': '1', 'unit': 'gelas', 'unit_price': '20000', 'line_total': '20000'},
        ],
        'payments': const [],
        'total': '20000',
        'voided_at': voidedAt.toUtc().toIso8601String(),
        'void_reason': 'Salah input',
      };
      final printed = text(builder.sale(server, config, width: 58, reprint: true));
      expect(printed, allOf(contains('DIBATALKAN'), contains('Dibatalkan 09/12/2026 15:30'), contains('Alasan: Salah input'), contains('CETAK ULANG')));
      expect(printed, isNot(anyOf(contains('LUNAS'), contains('Sisa tagihan'))));

      final wa = ReceiptBuilder.plainText(server, config);
      expect(wa, allOf(contains('Kasir: Rani'), contains('*DIBATALKAN*'), contains('Dibatalkan 09/12/2026 15:30'), contains('Alasan: Salah input')));
      expect(wa, isNot(anyOf(contains('LUNAS'), contains('Sisa tagihan'))));
      expect(wa.indexOf('Kasir: Rani'), greaterThan(wa.indexOf('Tanggal: 09/12/2026 10:00')), reason: 'Kasir setelah Tanggal.');
      expect(ReceiptBuilder.plainText(server, const ReceiptConfig(companyName: 'Warung Tes', showCashier: false)), isNot(contains('Kasir:')));

      // Nota HP yang dibatalkan: tanda disimpan di HP beserta waktunya.
      final local = await memoryDb();
      addTearDown(local.close);
      await local.saveSale('uuid-1', number: 'POS-K1/000003', createdAt: DateTime(2026, 12, 9, 9), total: '20000', data: {
        'client_uuid': 'uuid-1',
        'number': 'POS-K1/000003',
        'created_at': DateTime(2026, 12, 9, 9).toUtc().toIso8601String(),
        'items': const [],
        'payments': [
          {'method': 'cash', 'amount': '20000'},
        ],
        'total': '20000',
        'paid': '20000',
      });
      await local.markSaleVoid('uuid-1', invoiceId: 9, reason: 'Pelanggan batal', voidedAt: voidedAt);
      final stored = (await local.sale('uuid-1'))!;
      expect((stored['invoice_status'], stored['void_reason'], DateTime.parse(stored['voided_at'] as String).toLocal()), ('void', 'Pelanggan batal', voidedAt));
      final reprint = text(builder.sale(stored, config, width: 58, reprint: true));
      expect(reprint, allOf(contains('DIBATALKAN'), contains('Dibatalkan 09/12/2026 15:30'), contains('Alasan: Pelanggan batal')));
      expect(reprint, isNot(contains('LUNAS')));

      await local.saveSale('uuid-2', number: 'POS-K1/000004', createdAt: DateTime(2026, 12, 9, 9), total: '0', data: {'client_uuid': 'uuid-2'});
      final before = DateTime.now().subtract(const Duration(seconds: 1));
      await local.markSaleVoid('uuid-2');
      expect(DateTime.parse((await local.sale('uuid-2'))!['voided_at'] as String).isAfter(before), isTrue, reason: 'Server tanpa voided_at: waktu HP.');
    });

    test('daftar & rincian penjualan server: sold_at = tanggal + jam, null / server lama = tanggal saja', () {
      final withTime = SaleRecord.fromJson({'id': 1, 'number': 'POS-K1/000001', 'date': '2026-12-08', 'sold_at': DateTime(2026, 12, 8, 21, 30).toUtc().toIso8601String(), 'cashier': 'Rani'});
      expect(saleTimeLabel(withTime), '8 Des 2026 21:30');
      expect(withTime.cashier, 'Rani');
      expect(saleTimeLabel(SaleRecord.fromJson({'id': 2, 'number': 'X', 'date': '2026-12-08', 'sold_at': null})), '8 Des 2026');
      expect(saleTimeLabel(SaleRecord.fromJson({'id': 3, 'number': 'X', 'date': '2026-12-08'})), '8 Des 2026');
    });
  });

  group('pembaruan aplikasi', () {
    test('versi minimal, versi terbaru, catatan & tautan toko dari ping', () {
      final none = AppUpdate.evaluate(current: '1.0.18', min: '1.0.15', latest: '1.0.18', notes: '', storeUrl: null);
      expect((none.mustUpdate, none.available, none.storeUrl), (false, false, AppConfig.storeUrl));
      expect(AppUpdate.evaluate(current: '1.0.18', min: '1.0', latest: '1.0.18.0').available, isFalse, reason: 'Bagian yang kosong = 0; bagian ke-4 diabaikan.');

      final newer = AppUpdate.evaluate(current: '1.0.17', min: '1.0.15', latest: '1.0.18', notes: '  Paket/bundling di kasir.\nJam & nama kasir di nota.  ', storeUrl: 'https://play.google.com/store/apps/details?id=id.infois.infois&hl=id');
      expect((newer.mustUpdate, newer.available, newer.latest), (false, true, '1.0.18'));
      expect(newer.notes, 'Paket/bundling di kasir.\nJam & nama kasir di nota.');
      expect(newer.storeUrl, endsWith('&hl=id'));
      expect(newer.offerDialog(null), isTrue);
      expect(newer.offerDialog('1.0.17'), isTrue);
      expect(newer.offerDialog('1.0.18'), isFalse, reason: 'Sekali per versi terbaru.');
      expect(AppUpdate.evaluate(current: '1.0.17', latest: '1.0.19').offerDialog('1.0.18'), isTrue, reason: 'Versi terbaru berikutnya ditawarkan lagi.');

      final old = AppUpdate.evaluate(current: '1.0.14', min: '1.0.15', latest: '1.0.18');
      expect((old.mustUpdate, old.available, old.offerDialog(null)), (true, true, false), reason: 'Wajib update memakai spanduk, bukan dialog.');
      expect(AppUpdate.evaluate(current: '1.0.17', latest: '1.0.18', storeUrl: 'market://details?id=x').storeUrl, AppConfig.storeUrl, reason: 'Hanya https.');
      expect(AppUpdate.evaluate(current: '1.0.17', latest: '1.0.18', notes: 'a' * 600).notes.length, 500);
      expect(AppUpdate.evaluate(current: AppConfig.version, min: '1.0.0').mustUpdate, isFalse);
    });

    test('ping: kunci baru dibaca; server lama tanpa kunci = tanpa catatan & tautan bawaan', () async {
      final local = await memoryDb();
      addTearDown(local.close);
      var body = <String, dynamic>{'ok': true, 'min_app_version': '1.0.0', 'latest_app_version': '99.0.0', 'update_notes': 'Baru', 'store_url': 'https://play.google.com/store/apps/details?id=id.infois.infois'};
      final engine = SyncEngine(api: fakeApi(FakeServer((_, __) => Map<String, dynamic>.from(body))), local: local, outbox: OutboxStore(local));
      final ping = await engine.ping();
      expect((ping.update.latest, ping.update.notes, ping.update.mustUpdate), ('99.0.0', 'Baru', false));
      body = {'ok': true, 'min_app_version': '1.0.0'};
      final old = await engine.ping();
      expect((old.update.available, old.update.notes, old.update.storeUrl), (false, '', AppConfig.storeUrl));
    });

    test('versi yang dialognya sudah ditutup disimpan di HP', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({'device_uid': 'hp-tes'});
      final storage = await AppStorage.load();
      expect(storage.dismissedUpdateVersion, isNull);
      await storage.setDismissedUpdateVersion('1.0.18');
      expect((await AppStorage.load()).dismissedUpdateVersion, '1.0.18');
    });

    testWidgets('dialog versi baru sekali per versi + baris di Akun; wajib update: spanduk dengan Perbarui', (tester) async {
      var ping = <String, dynamic>{'ok': true, 'min_app_version': '1.0.0', 'latest_app_version': '99.0.0', 'update_notes': 'Paket di kasir.\nJam di nota.', 'store_url': 'https://play.google.com/store/apps/details?id=id.infois.infois'};
      final server = FakeServer((options, body) => switch (options.path) {
            'ping' => Map<String, dynamic>.from(ping),
            'sync/push' => {'results': []},
            'sync/pull' => _pull(),
            _ => null,
          });
      final files = FakeFilePlatform();
      final app = await _pumpApp(tester, server, files: files);

      expect(find.byKey(const Key('app-update-dialog')), findsOneWidget);
      expect(find.text('Versi baru Infois POS tersedia'), findsOneWidget);
      expect(find.textContaining('Versi 99.0.0 sudah ada di Play Store'), findsOneWidget);
      expect(find.text('Paket di kasir.\nJam di nota.'), findsOneWidget);
      await tester.tap(find.byKey(const Key('app-update-later')));
      await _settle(tester);
      expect(find.byKey(const Key('app-update-dialog')), findsNothing);
      expect(app.storage.dismissedUpdateVersion, '99.0.0');

      // Ping berikutnya (versi sama): tidak ditawarkan lagi.
      await tester.runAsync(() => app.container.read(syncProvider.notifier).syncNow());
      await _settle(tester);
      expect(find.byKey(const Key('app-update-dialog')), findsNothing);

      // Akun: baris versi baru tetap ada selama aplikasi lebih lama.
      await tester.tap(find.widgetWithText(NavigationDestination, 'Akun'));
      await _settle(tester);
      expect(find.text('Versi baru 99.0.0 tersedia'), findsOneWidget);
      await tester.tap(find.byKey(const Key('akun-update-open')));
      await _settle(tester);
      expect(files.urls.last.toString(), 'https://play.google.com/store/apps/details?id=id.infois.infois');

      // Wajib update: spanduk lama + Perbarui; tanpa dialog.
      ping = {...ping, 'min_app_version': '99.0.0', 'latest_app_version': '99.0.1', 'store_url': 'https://play.google.com/store/apps/details?id=id.infois.infois&hl=id'};
      await tester.runAsync(() => app.container.read(syncProvider.notifier).syncNow());
      await _settle(tester);
      expect(find.byKey(const Key('update-banner')), findsOneWidget);
      expect(find.byKey(const Key('app-update-dialog')), findsNothing);
      await tester.tap(find.byKey(const Key('update-banner-open')));
      await _settle(tester);
      expect(files.urls.last.toString(), endsWith('&hl=id'));
      await tester.tap(find.byKey(const Key('update-banner-later')));
      await _settle(tester);
      expect(find.byKey(const Key('update-banner')), findsNothing, reason: 'Nanti: hilang sampai aplikasi dibuka lagi.');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('versi sama dengan Play Store / server lama: tanpa dialog dan tanpa baris Akun', (tester) async {
      final server = FakeServer((options, body) => switch (options.path) {
            'ping' => {'ok': true, 'min_app_version': '1.0.0', 'latest_app_version': AppConfig.version, 'update_notes': '', 'store_url': AppConfig.storeUrl},
            'sync/push' => {'results': []},
            'sync/pull' => _pull(),
            _ => null,
          });
      await _pumpApp(tester, server);
      expect(find.byKey(const Key('app-update-dialog')), findsNothing);
      await tester.tap(find.widgetWithText(NavigationDestination, 'Akun'));
      await _settle(tester);
      expect(find.byKey(const Key('akun-update')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('keranjang berisi (sedang melayani pembeli): dialog menunggu sampai keranjang kosong', (tester) async {
      var latest = AppConfig.version;
      final server = FakeServer((options, body) => switch (options.path) {
            'ping' => {'ok': true, 'min_app_version': '1.0.0', 'latest_app_version': latest, 'update_notes': '', 'store_url': AppConfig.storeUrl},
            'sync/push' => {'results': []},
            'sync/pull' => _pull(),
            _ => null,
          });
      final app = await _pumpApp(tester, server);
      app.container.read(cartProvider.notifier).add(Product.fromJson({'id': 1, 'name': 'Kopi', 'unit': 'gelas', 'price': '10000'}));
      await _settle(tester);
      latest = '99.0.0';
      await tester.runAsync(() => app.container.read(syncProvider.notifier).syncNow());
      await _settle(tester);
      expect(app.container.read(syncProvider).update.latest, '99.0.0');
      expect(find.byKey(const Key('app-update-dialog')), findsNothing, reason: 'Tidak memotong transaksi.');

      app.container.read(cartProvider.notifier).clear();
      await _settle(tester);
      expect(find.byKey(const Key('app-update-dialog')), findsOneWidget);
      expect(find.byKey(const Key('app-update-notes')), findsNothing, reason: 'Catatan kosong: bagiannya tidak tampil.');
      await tester.tap(find.byKey(const Key('app-update-later')));
      await _settle(tester);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('gudang stok kasir', () {
    Map<String, dynamic> settings({int? warehouseId, String deviceSource = 'company'}) {
      final warehouses = [
        {'id': 1, 'code': 'UTAMA', 'name': 'Gudang Utama', 'is_default': true},
        {'id': 12, 'code': 'TOKO', 'name': 'Gudang Toko', 'is_default': false},
      ];
      final chosen = warehouses.firstWhere((warehouse) => warehouse['id'] == (warehouseId ?? 1));
      return {
        'settings': {'shift_required': true, 'dining': false, 'stock_warehouse_id': warehouseId},
        'warehouses': warehouses,
        'stock_warehouse': {...chosen, 'source': warehouseId == null ? 'default' : 'company'},
        'device_warehouse': deviceSource == 'device' ? {'id': 7, 'code': 'BELAKANG', 'name': 'Gudang Belakang', 'source': 'device'} : {...chosen, 'source': warehouseId == null ? 'default' : 'company'},
      };
    }

    test('GET /pos/settings dibaca', () {
      final info = PosSettingsInfo.fromJson(settings(warehouseId: 12, deviceSource: 'device'));
      expect((info.stockWarehouseId, info.warehouses.length, info.defaultWarehouse?.name, info.deviceOverrides, info.deviceWarehouse?.name), (12, 2, 'Gudang Utama', true, 'Gudang Belakang'));
      expect(PosSettingsInfo.fromJson(settings()).stockWarehouseId, isNull);
    });

    testWidgets('Pengaturan kasir: pilih gudang (gudang utama = null), lalu tarik data; HP dengan gudang sendiri diberi catatan', (tester) async {
      var current = <String, dynamic>{...settings()};
      final puts = <Map<String, dynamic>?>[];
      var pulls = 0;
      final server = FakeServer((options, body) {
        switch ((options.method, options.path)) {
          case ('GET', 'ping'):
            return {'ok': true, 'min_app_version': '1.0.0'};
          case ('POST', 'sync/push'):
            return {'results': []};
          case ('GET', 'sync/pull'):
            pulls++;
            return _pull(menus: {'pos': true, 'printer': true, 'pos_settings': true}, device: {'id': 3, 'code': 'K1', 'name': 'HP Tes', 'warehouse_id': 12, 'warehouse_name': 'Gudang Toko', 'warehouse_source': 'company'});
          case ('GET', 'pos/settings'):
            return Map<String, dynamic>.from(current);
          case ('PUT', 'pos/settings'):
            puts.add(body);
            current = settings(warehouseId: body?['stock_warehouse_id'] as int?);
            return Map<String, dynamic>.from(current);
        }
        return null;
      });
      await _pumpApp(tester, server, menus: {'pos': true, 'printer': true, 'pos_settings': true});
      await tester.tap(find.widgetWithText(NavigationDestination, 'Akun'));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('akun-pos-settings')));
      await _settle(tester);

      expect(find.byKey(const Key('pos-settings-warehouse')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('pos-settings-warehouse')), matching: find.text('Gudang utama (Gudang Utama)')), findsOneWidget);
      expect(find.byKey(const Key('pos-settings-warehouse-device')), findsNothing);
      await tester.tap(find.byKey(const Key('pos-settings-warehouse')));
      await _settle(tester);
      await tester.tap(find.text('Gudang Toko').last);
      await _settle(tester);
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await _settle(tester);
      }
      expect(puts, [
        {'stock_warehouse_id': 12},
      ]);
      expect(pulls, greaterThanOrEqualTo(2), reason: 'Tarik data setelah gudang diganti.');
      expect(find.descendant(of: find.byKey(const Key('pos-settings-warehouse')), matching: find.text('Gudang Toko')), findsOneWidget);

      // Kembali ke gudang utama = null.
      await tester.tap(find.byKey(const Key('pos-settings-warehouse')));
      await _settle(tester);
      await tester.tap(find.text('Gudang utama (Gudang Utama)').last);
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await _settle(tester);
      }
      expect(puts.last, {'stock_warehouse_id': null});

      // HP ini memakai gudang sendiri (Tim & Akses › Perangkat).
      current = settings(deviceSource: 'device');
      await tester.tap(find.byType(BackButton));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('akun-pos-settings')));
      await _settle(tester);
      expect(find.textContaining('HP ini diatur memakai Gudang Belakang'), findsOneWidget);

      // Status sinkron menyebut gudang stok kasir.
      await tester.tap(find.byType(BackButton));
      await _settle(tester);
      await tester.tap(find.text('Status sinkron'));
      await _settle(tester);
      expect(find.text('Stok diambil dari'), findsOneWidget);
      expect(find.text('Gudang Toko'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('tidak berhak (403) atau hanya satu gudang: pilihan gudang tidak tampil', (tester) async {
      var forbidden = true;
      final server = FakeServer((options, body) => switch (options.path) {
            'ping' => {'ok': true, 'min_app_version': '1.0.0'},
            'sync/push' => {'results': []},
            'sync/pull' => _pull(menus: {'pos': true, 'printer': true, 'pos_settings': true}),
            'pos/settings' => forbidden
                ? {'_status': 403, 'message': 'Anda tidak berhak.', 'code': 'tidak_berhak'}
                : {
                    'settings': {'stock_warehouse_id': null},
                    'warehouses': [
                      {'id': 1, 'code': 'UTAMA', 'name': 'Gudang Utama', 'is_default': true},
                    ],
                    'stock_warehouse': {'id': 1, 'name': 'Gudang Utama', 'source': 'default'},
                    'device_warehouse': {'id': 1, 'name': 'Gudang Utama', 'source': 'default'},
                  },
            _ => null,
          });
      await _pumpApp(tester, server, menus: {'pos': true, 'printer': true, 'pos_settings': true});
      await tester.tap(find.widgetWithText(NavigationDestination, 'Akun'));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('akun-pos-settings')));
      await _settle(tester);
      expect(find.byKey(const Key('pos-settings-dining')), findsOneWidget);
      expect(find.byKey(const Key('pos-settings-warehouse')), findsNothing);

      forbidden = false;
      await tester.tap(find.byType(BackButton));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('akun-pos-settings')));
      await _settle(tester);
      expect(find.byKey(const Key('pos-settings-warehouse')), findsNothing, reason: 'Satu gudang: tidak ada yang dipilih.');
      await tester.pumpWidget(const SizedBox());
    });
  });
}

Map<String, dynamic> _pull({Map<String, dynamic> menus = const {'pos': true}, Map<String, dynamic>? device}) => {
      'cursor': 'c1',
      'full': true,
      'tenant': {'id': 1, 'name': 'Warung Tes', 'prices_include_tax': false, 'sales_tax_name': 'PPN', 'sales_tax_rate': '11.00'},
      'receipt': {'width': 58, 'company': {'name': 'Warung Tes'}},
      'device': device ?? {'id': 3, 'code': 'K1', 'name': 'HP Tes'},
      'menus': menus,
      'products': {'items': [kopi.toJson(), roti.toJson()], 'ids': [1, 2]},
      'customers': {'items': [], 'ids': [7]},
      'accounts': {'items': [], 'ids': [], 'default_cash_id': 11, 'default_transfer_id': 12},
      'warehouses': {'items': [], 'ids': []},
      'number_blocks': [],
      'open_shift': null,
    };

Future<({ProviderContainer container, AppStorage storage})> _pumpApp(WidgetTester tester, FakeServer server, {Map<String, dynamic> menus = const {'pos': true}, FakeFilePlatform? files}) async {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'session': jsonEncode({
      'user': {'id': 1, 'name': 'Sari', 'email': 'sari@tes.id'},
      'tenants': [TenantSummary(id: 1, name: 'Warung Tes', roleLabel: 'Pemilik', menus: Menus.fromJson(menus)).toJson()],
    }),
    'tenant_id': 1,
  });
  FlutterSecureStorage.setMockInitialValues({'auth_token': 'token-tes', 'device_uid': 'hp-tes'});
  final storage = await AppStorage.load();
  final local = (await tester.runAsync(() async {
    final db = await memoryDb();
    await seedMaster(db, menus: menus);
    return db;
  }))!;
  await tester.pumpWidget(ProviderScope(
    overrides: [
      storageProvider.overrideWithValue(storage),
      localDbOpenerProvider.overrideWithValue((_) async => local),
      apiFactoryProvider.overrideWithValue((_, __, ___, ____) => fakeApi(server)),
      connectivityStreamProvider.overrideWithValue(const Stream.empty()),
      printerTransportProvider.overrideWithValue(FakePrinter()),
      filePlatformProvider.overrideWithValue(files ?? FakeFilePlatform()),
    ],
    child: const InfoisApp(),
  ));
  await _settle(tester);
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await _settle(tester);
  }
  return (container: ProviderScope.containerOf(tester.element(find.byType(InfoisApp))), storage: storage);
}

/// Pump beberapa frame (tanpa pumpAndSettle karena indikator berputar).
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}
