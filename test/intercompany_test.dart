import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infois/app.dart';
import 'package:infois/core/format.dart';
import 'package:infois/data/app_storage.dart';
import 'package:infois/data/stock_ops_api.dart';
import 'package:infois/domain/models.dart';
import 'package:infois/services/file_downloads.dart';
import 'package:infois/state/printer_controller.dart';
import 'package:infois/state/session.dart';
import 'package:infois/state/sync_controller.dart';
import 'package:infois/state/workspace.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';
import 'support/file_fakes.dart';

/// Kirim stok antar perusahaan dalam satu Akun Usaha (1.0.18): daftar
/// Dikirim / Masuk, kirim (langsung dikirim), Terima sebagian + barang baru,
/// Tolak (alasan wajib), Batalkan, Tutup kiriman, dan tampil tidaknya menu.
void main() {
  setUpAll(() async {
    await initializeDateFormatting('id_ID');
    await preloadEscPosProfile();
  });

  const permissions = ['ViewAny:StockOpname', 'Create:StockOpname', 'post-stock-opname'];
  const menus = Menus(pos: true, shift: true, records: true, stockOpname: true, intercompanyStock: true);

  Future<void> pumpApp(WidgetTester tester, IcServer ic, {Menus menus = menus, Size size = const Size(1080, 2340)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    ic.menus = menus;
    SharedPreferences.setMockInitialValues({
      'session': jsonEncode({
        'user': {'id': 1, 'name': 'Sari', 'email': 'sari@tes.id'},
        'tenants': [TenantSummary(id: 1, name: 'Warung Tes', roleLabel: 'Pemilik', menus: menus, permissions: permissions).toJson()],
      }),
      'tenant_id': 1,
    });
    FlutterSecureStorage.setMockInitialValues({'auth_token': 'token-tes', 'device_uid': 'hp-tes'});
    final storage = await AppStorage.load();
    final local = await tester.runAsync(() async {
      final db = await memoryDb();
      await seedMaster(db, menus: menus.toJson());
      return db;
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        storageProvider.overrideWithValue(storage),
        localDbOpenerProvider.overrideWithValue((_) async => local!),
        apiFactoryProvider.overrideWithValue((_, __, ___, ____) => fakeApi(ic.server)),
        connectivityStreamProvider.overrideWithValue(const Stream.empty()),
        printerTransportProvider.overrideWithValue(FakePrinter()),
        filePlatformProvider.overrideWithValue(FakeFilePlatform()),
      ],
      child: const InfoisApp(),
    ));
    await settle(tester);
  }

  Future<void> openCatatan(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('nav-catatan')));
    await settle(tester);
  }

  Future<void> openSection(WidgetTester tester, String name) async {
    await openCatatan(tester);
    await tester.tap(find.byKey(const Key('catatan-menu')));
    await settle(tester);
    await tester.ensureVisible(find.byKey(Key('section-$name')));
    await tester.pump();
    await tester.tap(find.byKey(Key('section-$name')));
    await settle(tester);
  }

  /// Menu "Catat" dari tab Catatan.
  Future<void> openRecordSheet(WidgetTester tester) async {
    await openCatatan(tester);
    await tester.tap(find.byKey(const Key('catatan-ops')));
    await settle(tester);
  }

  int count(IcServer ic, String path, [String method = 'GET']) => ic.server.requests.where((request) => request.path == path && request.method == method).length;

  group('API', () {
    test('pilihan, kiriman, dan menu dibaca dari server', () {
      final options = IntercompanyOptions.fromJson({
        'available': true,
        'locked': [],
        'warehouses': [
          {'id': 1, 'code': 'UTM', 'name': 'Gudang Utama', 'is_default': true},
          {'id': 2, 'code': 'BLK', 'name': 'Gudang Belakang', 'is_default': false},
        ],
        'default_warehouse_id': 1,
        'companies': [
          {'id': 2, 'name': 'CV Cabang Dua'},
        ],
        'incoming_count': 3,
        'can': {'create': true, 'send': true, 'receive': true},
      });
      expect(options.available, isTrue);
      expect(options.featureLocked, isNull, reason: 'PHP mengirim [] bila tidak dikunci.');
      expect(options.warehouses.map((item) => item.name), ['Gudang Utama', 'Gudang Belakang']);
      expect(options.companies.single.name, 'CV Cabang Dua');
      expect(options.incomingCount, 3);
      expect(options.canStart, isTrue);
      final locked = IntercompanyOptions.fromJson({
        'locked': {'intercompany_stock': {'label': 'Kirim stok antar perusahaan', 'message': 'Kirim stok antar perusahaan tidak tersedia pada paket ini.'}},
        'can': {'create': false, 'send': true},
      });
      expect(locked.featureLocked?.message, 'Kirim stok antar perusahaan tidak tersedia pada paket ini.');
      expect(locked.canStart, isFalse);

      final transfer = IntercompanyTransfer.fromJson(IcServer().incoming(status: 'received'));
      expect(transfer.isIncoming, isTrue);
      expect(transfer.title, 'Dari PT Pusat');
      expect(transfer.statusLabel, 'Diterima');
      expect(transfer.counterpartName, 'PT Pusat');
      expect(transfer.warehouseName, 'Gudang Utama');
      expect(transfer.shortageValue, '12000.00');
      expect(transfer.sentAt, isNotNull);
      expect(transfer.items.first.receivedQuantity, '4.000000');
      expect(transfer.items.first.shortQuantity, '1.000000');
      expect(transfer.items.last.shortQuantity, '0.000000');
      final open = IntercompanyTransfer.fromJson(IcServer().incoming());
      expect(open.items.first.suggestedProduct?.id, 8);
      expect(open.items.last.suggestedProduct, isNull);
      expect(open.warehouseName, isNull, reason: 'Gudang penerima baru diisi saat Terima.');
      expect([open.canReceive, open.canReject, open.canCancel, open.canDismiss], [true, true, false, false]);

      expect(Menus.fromJson({'intercompany_stock': true}).intercompanyStock, isTrue);
      expect(Menus.fromJson({'pos': true}).intercompanyStock, isFalse, reason: 'Server lama: menu tersembunyi.');
      expect(Menus.fromJson(menus.toJson()).intercompanyStock, isTrue);
    });
  });

  testWidgets('daftar: tab Masuk terbuka dulu bila ada yang menunggu Terima, angka di menu Catatan, tab Dikirim', (tester) async {
    final ic = IcServer();
    await pumpApp(tester, ic);
    await openCatatan(tester);
    await tester.tap(find.byKey(const Key('catatan-menu')));
    await settle(tester);
    expect(find.byKey(const Key('section-intercompany')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('section-intercompany-count'))).data, '1', reason: 'Kiriman masuk yang menunggu Terima.');
    await tester.tap(find.byKey(const Key('section-intercompany')));
    await settle(tester);

    final lists = ic.server.requests.where((request) => request.path == 'ops/intercompany').toList();
    expect(lists.map((request) => request.queryParameters['direction']), ['in'], reason: 'Ada yang menunggu Terima: tab Masuk dulu.');
    expect(find.text('Masuk (1)'), findsOneWidget);
    expect(find.byKey(const Key('ic-row-51')), findsOneWidget);
    expect(find.text('Dari PT Pusat'), findsOneWidget);
    expect(find.text('Dalam perjalanan'), findsOneWidget, reason: 'Status dari server.');
    expect(find.byKey(const Key('ic-add')), findsOneWidget);

    await tester.tap(find.byKey(const Key('ic-direction-out')));
    await settle(tester);
    expect(ic.server.requests.where((request) => request.path == 'ops/intercompany').last.queryParameters['direction'], 'out');
    expect(find.byKey(const Key('ic-row-41')), findsOneWidget);
    expect(find.text('Kirim ke CV Cabang Dua'), findsOneWidget);
    expect(find.text('Rp 48.000'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('kirim: dari menu Catat, pilih perusahaan & barang, jumlah tidak boleh melebihi stok, konfirmasi → POST lalu rincian', (tester) async {
    final ic = IcServer();
    await pumpApp(tester, ic);
    await openRecordSheet(tester);
    expect(find.byKey(const Key('ops-intercompany')), findsOneWidget);
    await tester.tap(find.byKey(const Key('ops-intercompany')));
    await settle(tester);
    expect(find.text('Kirim stok ke perusahaan lain'), findsWidgets);
    expect(find.byKey(const Key('ic-warehouse')), findsNothing, reason: 'Satu gudang: tidak dipilih.');

    // Belum memilih perusahaan.
    await reveal(tester, find.byKey(const Key('ic-save')));
    await tester.tap(find.byKey(const Key('ic-save')));
    await settle(tester);
    expect(find.text('Pilih perusahaan tujuan.'), findsOneWidget);

    await reveal(tester, find.byKey(const Key('ic-company')), delta: -150);
    await tester.tap(find.byKey(const Key('ic-company')));
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(BottomSheet), matching: find.text('CV Cabang Dua')));
    await settle(tester);

    await reveal(tester, find.byKey(const Key('ic-add-product')));
    await tester.tap(find.byKey(const Key('ic-add-product')));
    await settle(tester);
    expect(ic.server.requests.where((request) => request.path == 'ops/intercompany/products'), hasLength(1), reason: 'Barang berstok dari gudang asal.');
    expect(find.text('TPG · Bahan baku · Stok 10 kg'), findsOneWidget);
    await tester.tap(find.byKey(const Key('pick-product-5')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('pick-product-done')));
    await settle(tester);
    expect(find.text('TPG · Bahan baku · Stok di gudang: 10 kg'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('ic-qty-0')), '12');
    await settle(tester);
    await reveal(tester, find.byKey(const Key('ic-save')));
    await tester.tap(find.byKey(const Key('ic-save')));
    await settle(tester);
    expect(find.text('Tepung: Stok di gudang hanya 10 kg.'), findsOneWidget);
    expect(find.byKey(const Key('ic-confirm')), findsNothing);

    await reveal(tester, find.byKey(const Key('ic-qty-0')), delta: -150);
    await tester.enterText(find.byKey(const Key('ic-qty-0')), '4');
    await settle(tester);
    expect(find.descendant(of: find.byKey(const Key('ic-total')), matching: find.text('Rp 48.000')), findsOneWidget);
    await reveal(tester, find.byKey(const Key('ic-notes')));
    await tester.enterText(find.byKey(const Key('ic-notes')), 'Untuk cabang baru');
    await reveal(tester, find.byKey(const Key('ic-save')));
    await tester.tap(find.byKey(const Key('ic-save')));
    await settle(tester);
    expect(find.text('Kirim stok ke CV Cabang Dua?'), findsOneWidget);
    expect(find.textContaining('1 barang, nilai sekitar Rp 48.000.'), findsOneWidget);

    final pullsBefore = count(ic, 'sync/pull');
    await tester.tap(find.byKey(const Key('ic-confirm')));
    await settle(tester);
    expect(ic.posts['ops/intercompany'], {
      'target_tenant_id': 2,
      'warehouse_id': 1,
      'date': isoDate(DateTime.now()),
      'notes': 'Untuk cabang baru',
      'items': [
        {'product_id': 5, 'quantity': '4.000000'},
      ],
    });
    expect(find.text('Stok dikirim ke CV Cabang Dua. Menunggu CV Cabang Dua menekan Terima.'), findsOneWidget);
    expect(count(ic, 'ops/intercompany/42'), 1, reason: 'Setelah kirim: rincian kiriman.');
    expect(find.byKey(const Key('ic-title')), findsOneWidget);
    expect(find.text('Kirim ke CV Cabang Dua'), findsOneWidget);
    expect(find.byKey(const Key('ic-waiting')), findsOneWidget);
    expect(count(ic, 'sync/pull'), greaterThan(pullsBefore), reason: 'Stok gudang berubah: kasir HP ikut diperbarui.');
    await reveal(tester, find.byKey(const Key('ic-cancel')));
    expect(find.byKey(const Key('ic-cancel')), findsOneWidget);
    expect(find.byKey(const Key('ic-receive')), findsNothing, reason: 'Pengirim tidak bisa menerima.');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('terima: jumlah lebih sedikit (selisih), barang baru & barang lain → POST receive, rincian diperbarui', (tester) async {
    final ic = IcServer();
    await pumpApp(tester, ic);
    await openSection(tester, 'intercompany');
    await tester.tap(find.byKey(const Key('ic-row-51')));
    await settle(tester);
    expect(find.byKey(const Key('ic-check')), findsOneWidget);
    expect(find.byKey(const Key('ic-cancel')), findsNothing, reason: 'Penerima tidak bisa membatalkan.');

    await reveal(tester, find.byKey(const Key('ic-receive')));
    await tester.tap(find.byKey(const Key('ic-receive')));
    await settle(tester);
    expect(count(ic, 'ops/intercompany/51'), 1, reason: 'Layar Terima memakai rincian yang sudah dimuat.');
    expect(find.byKey(const Key('ic-receive-help')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('ic-receive-qty-0')), matching: find.text('5')), findsOneWidget, reason: 'Awal = jumlah dikirim.');
    expect(find.descendant(of: find.byKey(const Key('ic-receive-product-0')), matching: find.text('Gula pasir')), findsOneWidget, reason: 'Barang yang cocok terpilih.');
    expect(find.descendant(of: find.byKey(const Key('ic-receive-product-1')), matching: find.text('Buat barang baru: Tepung terigu')), findsOneWidget, reason: 'Tidak ada yang cocok: barang baru.');

    // Lebih dari yang dikirim: ditolak di HP.
    await tester.enterText(find.byKey(const Key('ic-receive-qty-0')), '6');
    await settle(tester);
    await reveal(tester, find.byKey(const Key('ic-receive-save')));
    await tester.tap(find.byKey(const Key('ic-receive-save')));
    await settle(tester);
    expect(find.text('Gula pasir: Paling banyak 5 kg (jumlah dikirim).'), findsOneWidget);
    expect(ic.posts.containsKey('ops/intercompany/51/receive'), isFalse);

    await reveal(tester, find.byKey(const Key('ic-receive-qty-0')), delta: -150);
    await tester.enterText(find.byKey(const Key('ic-receive-qty-0')), '4');
    await settle(tester);
    expect(find.text('Kurang 1 kg, dicatat sebagai selisih stok'), findsOneWidget);
    await tester.tap(find.byKey(const Key('ic-receive-product-0')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('ic-target-new')));
    await settle(tester);
    expect(find.descendant(of: find.byKey(const Key('ic-receive-product-0')), matching: find.text('Buat barang baru: Gula pasir')), findsOneWidget);

    await reveal(tester, find.byKey(const Key('ic-receive-product-1')));
    await tester.tap(find.byKey(const Key('ic-receive-product-1')));
    await settle(tester);
    expect(find.byKey(const Key('ic-target-suggested')), findsNothing);
    await tester.tap(find.byKey(const Key('ic-target-other')));
    await settle(tester);
    expect(find.byKey(const Key('pick-product-done')), findsNothing, reason: 'Pilih satu barang: ketuk langsung memilih.');
    expect(find.byKey(const Key('pick-product-12')), findsNothing, reason: 'Barang tanpa kelola stok tidak bisa dipilih.');
    await tester.tap(find.byKey(const Key('pick-product-5')));
    await settle(tester);
    expect(find.descendant(of: find.byKey(const Key('ic-receive-product-1')), matching: find.text('Tepung')), findsOneWidget);

    final pullsBefore = count(ic, 'sync/pull');
    await reveal(tester, find.byKey(const Key('ic-receive-save')));
    await tester.tap(find.byKey(const Key('ic-receive-save')));
    await settle(tester);
    expect(ic.posts['ops/intercompany/51/receive'], {
      'warehouse_id': 1,
      'date': isoDate(DateTime.now()),
      'items': [
        {'id': 71, 'received_quantity': '4.000000', 'product_id': 'new'},
        {'id': 72, 'received_quantity': '2.500000', 'product_id': 5},
      ],
    });
    expect(find.text('Kiriman diterima. Stok sudah masuk ke gudang.'), findsOneWidget);
    expect(find.byKey(const Key('ic-title')), findsOneWidget, reason: 'Kembali ke rincian.');
    expect(find.descendant(of: find.byKey(const Key('ic-status')), matching: find.text('Diterima')), findsOneWidget);
    expect(find.text('Kurang 1 kg'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('ic-shortage-value')), matching: find.text('Rp 12.000')), findsOneWidget);
    expect(find.byKey(const Key('ic-receive')), findsNothing);
    expect(count(ic, 'sync/pull'), greaterThan(pullsBefore), reason: 'Stok bertambah: kasir HP ikut diperbarui.');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tolak: alasan wajib → POST reject; batalkan kiriman keluar: alasan boleh kosong', (tester) async {
    final ic = IcServer();
    await pumpApp(tester, ic);
    await openSection(tester, 'intercompany');
    await tester.tap(find.byKey(const Key('ic-row-51')));
    await settle(tester);
    await reveal(tester, find.byKey(const Key('ic-reject')));
    await tester.tap(find.byKey(const Key('ic-reject')));
    await settle(tester);
    expect(tester.widget<FilledButton>(find.byKey(const Key('ic-reject-confirm'))).onPressed, isNull, reason: 'Alasan wajib.');
    await tester.enterText(find.byKey(const Key('ic-reject-reason')), 'Barang tidak sesuai pesanan');
    await tester.pump();
    await tester.tap(find.byKey(const Key('ic-reject-confirm')));
    await settle(tester);
    expect(ic.posts['ops/intercompany/51/reject'], {'reason': 'Barang tidak sesuai pesanan'});
    expect(find.text('Kiriman ditolak. Stoknya kembali ke pengirim.'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('ic-status')), matching: find.text('Ditolak')), findsOneWidget);
    expect(find.text('Barang tidak sesuai pesanan'), findsOneWidget, reason: 'Alasan tampil di rincian.');
    expect(find.byKey(const Key('ic-reject')), findsNothing);
    await tester.tap(find.byType(BackButton));
    await settle(tester);
    tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first).removeCurrentSnackBar();
    await settle(tester);

    await tester.tap(find.byKey(const Key('ic-direction-out')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('ic-row-41')));
    await settle(tester);
    await reveal(tester, find.byKey(const Key('ic-cancel')));
    await tester.tap(find.byKey(const Key('ic-cancel')));
    await settle(tester);
    expect(find.text('Alasan (opsional)'), findsOneWidget);
    await tester.tap(find.byKey(const Key('ic-cancel-confirm')));
    await settle(tester);
    expect(ic.posts['ops/intercompany/41/cancel'], <String, dynamic>{});
    expect(find.text('Kiriman dibatalkan. Barangnya sudah kembali ke stok.'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('ic-status')), matching: find.text('Dibatalkan')), findsOneWidget);
    expect(find.byKey(const Key('ic-cancel')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('pengirim sudah tidak ada: keterangan + Tutup kiriman saja', (tester) async {
    final ic = IcServer()..senderMissing = true;
    await pumpApp(tester, ic);
    await openSection(tester, 'intercompany');
    await tester.tap(find.byKey(const Key('ic-row-51')));
    await settle(tester);
    expect(find.text('PT Pusat sudah ditutup, jadi kiriman ini tidak bisa diterima lagi. Tekan Tutup kiriman.'), findsOneWidget);
    expect(find.byKey(const Key('ic-receive')), findsNothing);
    expect(find.byKey(const Key('ic-reject')), findsNothing);
    await reveal(tester, find.byKey(const Key('ic-dismiss')));
    await tester.tap(find.byKey(const Key('ic-dismiss')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('ic-dismiss-confirm')));
    await settle(tester);
    expect(count(ic, 'ops/intercompany/51/dismiss', 'POST'), 1);
    expect(find.text('Kiriman ditutup.'), findsOneWidget);
    expect(find.byKey(const Key('ic-dismiss')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('HP miring: daftar di samping bilah Catatan, form kirim, dan layar Terima tanpa meluap', (tester) async {
    final ic = IcServer();
    await pumpApp(tester, ic, size: const Size(2340, 1080));
    await openCatatan(tester);
    expect(find.byKey(const Key('catatan-sidebar')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('section-intercompany-count'))).data, '1');
    await tester.tap(find.byKey(const Key('section-intercompany')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('ic-row-51')));
    await settle(tester);
    await reveal(tester, find.byKey(const Key('ic-receive')));
    await tester.tap(find.byKey(const Key('ic-receive')));
    await settle(tester);
    await reveal(tester, find.byKey(const Key('ic-receive-save')));
    expect(find.byKey(const Key('ic-receive-save')), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await settle(tester);
    await tester.tap(find.byType(BackButton));
    await settle(tester);
    await tester.tap(find.byKey(const Key('ic-add')));
    await settle(tester);
    await reveal(tester, find.byKey(const Key('ic-add-product')));
    await tester.tap(find.byKey(const Key('ic-add-product')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('pick-product-5')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('pick-product-done')));
    await settle(tester);
    expect(find.byKey(const Key('ic-qty-0')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('menu: tanpa intercompany_stock (Akun Usaha tanpa perusahaan lain / server lama) tidak tampil', (tester) async {
    final ic = IcServer();
    await pumpApp(tester, ic, menus: const Menus(pos: true, shift: true, records: true, stockOpname: true));
    await openRecordSheet(tester);
    expect(find.byKey(const Key('ops-opname')), findsOneWidget);
    expect(find.byKey(const Key('ops-intercompany')), findsNothing);
    Navigator.of(tester.element(find.byKey(const Key('ops-opname')))).pop();
    await settle(tester);
    await tester.tap(find.byKey(const Key('catatan-menu')));
    await settle(tester);
    expect(find.byKey(const Key('section-opnames')), findsOneWidget);
    expect(find.byKey(const Key('section-intercompany')), findsNothing);
    expect(ic.server.requests.where((request) => request.path.startsWith('ops/intercompany')), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('menu ada tapi can.create false: tanpa Kirim stok, kiriman masuk tetap tampil', (tester) async {
    final ic = IcServer()..canCreate = false;
    await pumpApp(tester, ic);
    await openRecordSheet(tester);
    expect(find.byKey(const Key('ops-intercompany')), findsNothing);
    Navigator.of(tester.element(find.byKey(const Key('ops-opname')))).pop();
    await settle(tester);
    await tester.tap(find.byKey(const Key('catatan-menu')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('section-intercompany')));
    await settle(tester);
    expect(find.byKey(const Key('ic-row-51')), findsOneWidget, reason: 'Kiriman masuk tetap bisa dilihat & diterima.');
    expect(find.byKey(const Key('ic-add')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('paket tanpa fitur ini: keterangan terkunci, bukan galat', (tester) async {
    final ic = IcServer()..locked = true;
    await pumpApp(tester, ic);
    await openSection(tester, 'intercompany');
    expect(find.byKey(const Key('ic-locked')), findsOneWidget);
    expect(find.text('Fitur tidak tersedia pada paket ini'), findsOneWidget);
    expect(find.byKey(const Key('ic-add')), findsNothing);
    expect(find.byKey(const Key('section-intercompany-count')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('offline: menu Catat tetap ada, form memberi tahu butuh internet', (tester) async {
    final ic = IcServer()..offline = true;
    await pumpApp(tester, ic);
    await openRecordSheet(tester);
    await tester.tap(find.byKey(const Key('ops-intercompany')));
    await settle(tester);
    expect(find.text('Kirim stok butuh internet'), findsOneWidget);
    expect(find.byKey(const Key('ic-save')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}

/// Server palsu: ping + sinkron minimal, stok opname (bagian pertama
/// Catatan), dan `/ops/intercompany/*` seperti IntercompanyTransferController.
class IcServer {
  IcServer() {
    server = FakeServer(_handle);
  }

  late final FakeServer server;
  Menus menus = const Menus();

  /// Body terakhir per path POST.
  final Map<String, Map<String, dynamic>?> posts = {};

  bool canCreate = true;
  bool locked = false;
  bool senderMissing = false;

  /// `/ops/intercompany/*` tidak terjangkau.
  bool offline = false;

  String incomingStatus = 'in_transit';
  String outgoingStatus = 'in_transit';
  String? incomingReason;

  /// Kiriman 42 sudah dibuat dari HP.
  bool sent = false;

  static String label(String status) => switch (status) {
        'received' => 'Diterima',
        'rejected' => 'Ditolak',
        'canceled' => 'Dibatalkan',
        _ => 'Dalam perjalanan',
      };

  Map<String, dynamic>? _handle(RequestOptions options, Map<String, dynamic>? body) {
    final path = options.path;
    if (options.method == 'POST') {
      posts[path] = body;
    }
    if (offline && path.startsWith('ops/intercompany')) {
      return null;
    }
    switch (path) {
      case 'ping':
        return {'ok': true, 'min_app_version': '1.0.0'};
      case 'sync/pull':
        return {
          'cursor': 'c1',
          'full': true,
          'tenant': {'id': 1, 'name': 'Warung Tes', 'prices_include_tax': false, 'sales_tax_name': 'PPN', 'sales_tax_rate': '11.00'},
          'receipt': {'width': 58, 'company': {'name': 'Warung Tes'}},
          'device': {'id': 3, 'code': 'K1', 'name': 'HP Tes'},
          'menus': menus.toJson(),
          'products': {'items': [], 'ids': [1, 2]},
          'customers': {'items': [], 'ids': [7]},
          'accounts': {'items': [], 'ids': [], 'default_cash_id': null, 'default_transfer_id': null},
          'warehouses': {'items': [], 'ids': []},
          'number_blocks': [],
          'open_shift': null,
        };
      case 'sync/push':
        return {'results': []};
      case 'ops/stock/options':
        return {
          'warehouses': [
            {'id': 1, 'code': 'UTM', 'name': 'Gudang Utama', 'is_default': true},
          ],
          'default_warehouse_id': 1,
          'reasons': [],
          'locked': [],
          'can': {'create': true, 'post': true},
        };
      case 'ops/stock/opnames':
        return {'data': [], 'next_cursor': null};
      case 'ops/stock/products':
        return {
          'warehouse_id': 1,
          'data': [
            {'id': 5, 'name': 'Tepung', 'sku': 'TPG', 'kind': 'raw_material', 'kind_label': 'Bahan baku', 'unit': 'kg', 'tracks_stock': true, 'stock': '10.000000', 'unit_cost': '12000.000000', 'units': [{'name': 'kg', 'factor': '1.000000'}]},
            {'id': 12, 'name': 'Gelas plastik (tanpa stok)', 'sku': null, 'unit': 'pcs', 'tracks_stock': false, 'stock': '0.000000', 'unit_cost': '0.000000', 'units': [{'name': 'pcs', 'factor': '1.000000'}]},
          ],
        };
      case 'ops/intercompany/options':
        return {
          'available': true,
          'locked': locked ? {'intercompany_stock': {'label': 'Kirim stok antar perusahaan', 'message': 'Kirim stok antar perusahaan tidak tersedia pada paket ini. Tersedia di paket Pro.'}} : [],
          'warehouses': [
            {'id': 1, 'code': 'UTM', 'name': 'Gudang Utama', 'is_default': true},
          ],
          'default_warehouse_id': 1,
          'companies': [
            {'id': 2, 'name': 'CV Cabang Dua'},
            {'id': 3, 'name': 'PT Pusat'},
          ],
          'incoming_count': _incomingCount,
          'can': {'create': canCreate && !locked, 'send': true, 'receive': true},
        };
      case 'ops/intercompany/products':
        return {
          'warehouse_id': 1,
          'data': [
            {'id': 5, 'name': 'Tepung', 'sku': 'TPG', 'barcode': null, 'kind': 'raw_material', 'kind_label': 'Bahan baku', 'unit': 'kg', 'stock': '10.000000', 'unit_cost': '12000.000000'},
          ],
        };
      case 'ops/intercompany':
        if (locked) {
          return {'_status': 403, 'code': 'fitur_terkunci', 'message': 'Kirim stok antar perusahaan tidak tersedia pada paket ini.'};
        }
        if (options.method == 'POST') {
          sent = true;
          return {'_status': 201, 'transfer': outgoing(42), 'message': 'Stok dikirim ke CV Cabang Dua. Menunggu CV Cabang Dua menekan Terima.'};
        }
        final incoming = options.queryParameters['direction'] == 'in';
        return {
          'data': incoming ? [this.incoming(status: incomingStatus)] : [if (sent) outgoing(42), outgoing(41, status: outgoingStatus)],
          'next_cursor': null,
          'incoming_count': _incomingCount,
        };
      case 'ops/intercompany/41':
        return {'transfer': outgoing(41, status: outgoingStatus)};
      case 'ops/intercompany/42':
        return {'transfer': outgoing(42)};
      case 'ops/intercompany/51':
        return {'transfer': incoming(status: incomingStatus)};
      case 'ops/intercompany/51/receive':
        incomingStatus = 'received';
        return {'transfer': incoming(status: incomingStatus), 'message': 'Kiriman diterima. Stok sudah masuk ke gudang.'};
      case 'ops/intercompany/51/reject':
        if ((body?['reason'] ?? '').toString().isEmpty) {
          return {'_status': 422, 'message': 'Tuliskan alasan menolak kiriman ini.', 'errors': {'reason': ['Tuliskan alasan menolak kiriman ini.']}};
        }
        incomingStatus = 'rejected';
        incomingReason = body!['reason'].toString();
        return {'transfer': incoming(status: incomingStatus), 'message': 'Kiriman ditolak. Stoknya kembali ke pengirim.'};
      case 'ops/intercompany/51/dismiss':
        incomingStatus = 'canceled';
        senderMissing = false;
        return {'transfer': incoming(status: incomingStatus), 'message': 'Kiriman ditutup.'};
      case 'ops/intercompany/41/cancel':
        outgoingStatus = 'canceled';
        return {'transfer': outgoing(41, status: outgoingStatus), 'message': 'Kiriman dibatalkan. Barangnya sudah kembali ke stok.'};
    }
    if (path.startsWith('records/')) {
      return {'data': [], 'next_cursor': null};
    }
    return {'_status': 404, 'message': 'Tidak ditemukan: $path', 'code': 'tidak_ditemukan'};
  }

  int get _incomingCount => incomingStatus == 'in_transit' ? 1 : 0;

  Map<String, dynamic> outgoing(int id, {String status = 'in_transit'}) => {
        'id': id,
        'number': 'KRM/2026/12/00${id - 40}',
        'direction': 'out',
        'direction_label': 'Kirim ke CV Cabang Dua',
        'status': status,
        'status_label': label(status),
        'date': '2026-12-09',
        'counterpart': {'id': 2, 'name': 'CV Cabang Dua'},
        'warehouse': {'id': 1, 'name': 'Gudang Utama'},
        'total_value': '48000.00',
        'items_count': 1,
        'reference_number': 'TRM/2026/12/00${id - 40}',
        'notes': id == 42 ? 'Untuk cabang baru' : null,
        'reason': null,
        'received_date': null,
        'received_value': null,
        'shortage_value': null,
        'sent_by': 'Sari',
        'sent_at': '2026-12-09T07:00:00+07:00',
        'received_by': null,
        'received_at': null,
        'closed_by': status == 'canceled' ? 'Sari' : null,
        'closed_at': status == 'canceled' ? '2026-12-09T08:00:00+07:00' : null,
        'sender_missing': null,
        'receiver_missing': null,
        'items': [
          {'id': 61, 'product_id': 5, 'name': 'Tepung', 'sku': 'TPG', 'barcode': null, 'unit': 'kg', 'quantity': '4.000000', 'received_quantity': null, 'unit_cost': '12000.000000', 'total_cost': '48000.00', 'received_value': null, 'suggested_product': null},
        ],
        'can': {'send': false, 'cancel': status == 'in_transit', 'receive': false, 'reject': false, 'dismiss': false},
      };

  Map<String, dynamic> incoming({String status = 'in_transit'}) {
    final received = status == 'received';
    final open = status == 'in_transit';
    return {
      'id': 51,
      'number': 'TRM/2026/12/0001',
      'direction': 'in',
      'direction_label': 'Dari PT Pusat',
      'status': status,
      'status_label': label(status),
      'date': '2026-12-08',
      'counterpart': {'id': 3, 'name': 'PT Pusat'},
      'warehouse': received ? {'id': 1, 'name': 'Gudang Utama'} : null,
      'total_value': '90000.00',
      'items_count': 2,
      'reference_number': 'KRM/2026/12/0007',
      'notes': null,
      'reason': status == 'rejected' ? incomingReason : null,
      'received_date': received ? isoDate(DateTime.now()) : null,
      'received_value': received ? '78000.00' : null,
      'shortage_value': received ? '12000.00' : null,
      'sent_by': 'Budi',
      'sent_at': '2026-12-08T09:00:00+07:00',
      'received_by': received ? 'Sari' : null,
      'received_at': received ? '2026-12-09T10:00:00+07:00' : null,
      'closed_by': status == 'rejected' || status == 'canceled' ? 'Sari' : null,
      'closed_at': status == 'rejected' || status == 'canceled' ? '2026-12-09T10:00:00+07:00' : null,
      'sender_missing': senderMissing && open ? 'PT Pusat sudah ditutup, jadi kiriman ini tidak bisa diterima lagi. Tekan Tutup kiriman.' : null,
      'receiver_missing': null,
      'items': [
        {
          'id': 71,
          'product_id': received ? 90 : null,
          'name': 'Gula pasir',
          'sku': 'GLA',
          'barcode': '899100',
          'unit': 'kg',
          'quantity': '5.000000',
          'received_quantity': received ? '4.000000' : null,
          'unit_cost': '12000.000000',
          'total_cost': '60000.00',
          'received_value': received ? '48000.00' : null,
          'suggested_product': open ? {'id': 8, 'name': 'Gula pasir', 'sku': 'GL-01'} : null,
        },
        {
          'id': 72,
          'product_id': received ? 5 : null,
          'name': 'Tepung terigu',
          'sku': null,
          'barcode': null,
          'unit': 'kg',
          'quantity': '2.500000',
          'received_quantity': received ? '2.500000' : null,
          'unit_cost': '12000.000000',
          'total_cost': '30000.00',
          'received_value': received ? '30000.00' : null,
          'suggested_product': null,
        },
      ],
      'can': {'send': false, 'cancel': false, 'receive': open && !senderMissing, 'reject': open && !senderMissing, 'dismiss': open && senderMissing},
    };
  }
}

/// Gulir layar teratas sampai [finder] terlihat (pesan bawah layar ditutup
/// dulu supaya tidak menutupi tombol).
/// [delta] negatif = gulir ke atas.
Future<void> reveal(WidgetTester tester, Finder finder, {double delta = 150}) async {
  tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first).removeCurrentSnackBar();
  await tester.pump();
  await tester.scrollUntilVisible(finder, delta, scrollable: find.descendant(of: find.byType(ListView).last, matching: find.byType(Scrollable)).first);
  await tester.pump();
}

/// Pump beberapa frame (tanpa pumpAndSettle karena indikator berputar).
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}
