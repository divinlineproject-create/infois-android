import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infois/app.dart';
import 'package:infois/core/format.dart';
import 'package:infois/data/app_storage.dart';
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

/// Stok opname & penyesuaian (hitung, rusak, pemakaian) dan Pesanan
/// pembelian (buat, terima sebagian, tutup) dari Catatan (1.0.13).
void main() {
  setUpAll(() async {
    await initializeDateFormatting('id_ID');
    await preloadEscPosProfile();
  });

  const permissions = ['ViewAny:StockOpname', 'Create:StockOpname', 'post-stock-opname', 'ViewAny:Bill', 'Create:Bill', 'Update:Bill'];
  const menus = Menus(pos: true, shift: true, records: true, stockOpname: true, purchaseOrders: true);
  const owner = TenantSummary(id: 1, name: 'Warung Tes', roleLabel: 'Pemilik', menus: menus, permissions: permissions);

  Future<void> pumpApp(WidgetTester tester, StockServer stock, {Size size = const Size(1080, 2340)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'session': jsonEncode({
        'user': {'id': 1, 'name': 'Sari', 'email': 'sari@tes.id'},
        'tenants': [owner.toJson()],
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
        apiFactoryProvider.overrideWithValue((_, __, ___, ____) => fakeApi(stock.server)),
        connectivityStreamProvider.overrideWithValue(const Stream.empty()),
        printerTransportProvider.overrideWithValue(FakePrinter()),
        filePlatformProvider.overrideWithValue(FakeFilePlatform()),
      ],
      child: const InfoisApp(),
    ));
    await settle(tester);
  }

  Future<void> openSection(WidgetTester tester, String name) async {
    await tester.tap(find.byKey(const Key('nav-catatan')));
    await settle(tester);
    if (find.byKey(const Key('catatan-menu')).evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const Key('catatan-menu')));
      await settle(tester);
    }
    await tester.ensureVisible(find.byKey(Key('section-$name')));
    await tester.pump();
    await tester.tap(find.byKey(Key('section-$name')));
    await settle(tester);
  }

  /// Pilih barang di lembar "Tambah barang".
  Future<void> pickProduct(WidgetTester tester, String addKey, int id) async {
    await reveal(tester, find.byKey(Key(addKey)));
    await tester.tap(find.byKey(Key(addKey)));
    await settle(tester);
    await tester.tap(find.byKey(Key('pick-product-$id')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('pick-product-done')));
    await settle(tester);
  }

  testWidgets('hitung stok: jumlah fisik, selisih, harga modal → POST counted + unit_cost, lalu rincian', (tester) async {
    final stock = StockServer();
    await pumpApp(tester, stock);
    await openSection(tester, 'opnames');
    expect(stock.server.requests.where((request) => request.path == 'ops/stock/opnames'), hasLength(1));
    expect(find.byKey(const Key('opname-row-7')), findsOneWidget);
    expect(find.text('Pemakaian bahan'), findsOneWidget, reason: 'Jenis dibaca dari catatan opname.');

    await tester.tap(find.byKey(const Key('opname-add')));
    await settle(tester);
    expect(find.byKey(const Key('opname-new-rusak')), findsOneWidget);
    await tester.tap(find.byKey(const Key('opname-new-hitung')));
    await settle(tester);
    expect(find.text('Hitung stok (opname)'), findsWidgets);

    await pickProduct(tester, 'opname-add-product', 5);
    expect(find.text('TPG · Bahan baku · Stok di sistem: 10 kg'), findsOneWidget, reason: 'Kode & jenis barang tampil (1.0.15).');
    await tester.enterText(find.byKey(const Key('opname-qty-0')), '12');
    await settle(tester);
    expect(find.text('Selisih +2 kg'), findsOneWidget);
    // Stok bertambah: harga modal diisi dari HPP.
    expect(find.byKey(const Key('opname-cost-0')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('opname-cost-0')), matching: find.text('12.000')), findsOneWidget);

    await reveal(tester, find.byKey(const Key('opname-save')));
    expect(find.text('Simpan & sesuaikan stok'), findsOneWidget);
    final pullsBefore = stock.server.requests.where((request) => request.path == 'sync/pull').length;
    await tester.tap(find.byKey(const Key('opname-save')));
    await settle(tester);
    expect(stock.server.requests.where((request) => request.path == 'sync/pull').length, greaterThan(pullsBefore), reason: 'Stok di kasir HP ikut diperbarui, tidak tetap "Habis" sampai sinkron 15 menit berikutnya.');

    final body = stock.posts['ops/stock/opnames']!;
    expect(body['reason'], 'hitung');
    expect(body['date'], isoDate(DateTime.now()));
    expect(body.containsKey('warehouse_id'), isFalse, reason: 'Satu gudang: tidak dipilih.');
    expect(body['items'], [
      {'product_id': 5, 'counted': '12.000000', 'unit': 'kg', 'unit_cost': '12000'},
    ]);
    expect(find.text('Stok opname SO/2026/12/0008 diposting · selisih Rp 24.000'), findsOneWidget);
    expect(stock.server.requests.where((request) => request.path == 'ops/stock/opnames/8'), hasLength(1), reason: 'Setelah simpan: rincian opname.');
    expect(find.byKey(const Key('opname-number')), findsOneWidget);
    expect(find.text('+2 kg'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('barang rusak: jumlah positif dikirim sebagai change negatif dalam satuan pilihan; 422 server tampil', (tester) async {
    final stock = StockServer()..rejectNext = 'Stok Tepung hanya 2 karung, tidak bisa dikurangi sebanyak itu.';
    await pumpApp(tester, stock);
    await openSection(tester, 'opnames');
    await tester.tap(find.byKey(const Key('opname-add')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('opname-new-hitung')));
    await settle(tester);

    // Ganti jenis di form: rusak / hilang.
    await tester.tap(find.byKey(const Key('opname-kind-rusak')));
    await settle(tester);
    expect(find.textContaining('rusak, kedaluwarsa, atau hilang'), findsWidgets);
    await pickProduct(tester, 'opname-add-product', 5);
    await tester.tap(find.byKey(const Key('opname-unit-0-karung')));
    await settle(tester);
    expect(find.text('TPG · Bahan baku · Stok di sistem: 0,4 karung'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('opname-qty-0')), '3');
    await settle(tester);
    expect(find.text('Melebihi stok sistem (0,4 karung)'), findsOneWidget);

    await reveal(tester, find.byKey(const Key('opname-save')));
    await tester.tap(find.byKey(const Key('opname-save')));
    await settle(tester);
    expect(stock.posts['ops/stock/opnames']!['items'], [
      {'product_id': 5, 'change': '-3.000000', 'unit': 'karung'},
    ]);
    await reveal(tester, find.byKey(const Key('opname-error')));
    expect(find.text('Stok Tepung hanya 2 karung, tidak bisa dikurangi sebanyak itu.'), findsOneWidget, reason: 'Pesan 422 ditolak_pembukuan dari server.');

    // Perbaiki jumlahnya: tersimpan.
    await reveal(tester, find.byKey(const Key('opname-qty-0')));
    await tester.enterText(find.byKey(const Key('opname-qty-0')), '0,2');
    await settle(tester);
    expect(find.text('Stok jadi 0,2 karung'), findsOneWidget);
    await reveal(tester, find.byKey(const Key('opname-save')));
    await tester.tap(find.byKey(const Key('opname-save')));
    await settle(tester);
    final body = stock.posts['ops/stock/opnames']!;
    expect(body['reason'], 'rusak');
    expect(body['items'], [
      {'product_id': 5, 'change': '-0.200000', 'unit': 'karung'},
    ]);
    expect(find.text('Barang rusak tercatat (SO/2026/12/0008) · kerugian Rp 60.000'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('rincian draf: posting lalu batalkan dengan alasan', (tester) async {
    final stock = StockServer();
    await pumpApp(tester, stock);
    await openSection(tester, 'opnames');
    await tester.tap(find.byKey(const Key('opname-row-7')));
    await settle(tester);
    expect(find.text('Draf'), findsWidgets);
    expect(find.text('Untuk menu baru'), findsOneWidget, reason: 'Catatan tanpa awalan otomatis server.');
    expect(find.text('-1,5 kg'), findsOneWidget);
    expect(find.byKey(const Key('opname-delete')), findsOneWidget);

    await reveal(tester, find.byKey(const Key('opname-post')));
    await tester.tap(find.byKey(const Key('opname-post')));
    await settle(tester);
    expect(stock.server.requests.where((request) => request.path == 'ops/stock/opnames/7/post' && request.method == 'POST'), hasLength(1));
    expect(find.text('Stok opname SO/2026/12/0007 diposting'), findsOneWidget);
    expect(find.text('Diposting'), findsWidgets);
    expect(find.byKey(const Key('opname-post')), findsNothing);
    expect(find.byKey(const Key('opname-delete')), findsNothing);

    await reveal(tester, find.byKey(const Key('opname-void')));
    await tester.tap(find.byKey(const Key('opname-void')));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('opname-void-reason')), 'Salah catat');
    await tester.pump();
    await tester.tap(find.byKey(const Key('opname-void-confirm')));
    await settle(tester);
    expect(stock.posts['ops/stock/opnames/7/void'], {'reason': 'Salah catat'});
    expect(find.text('Stok opname dibatalkan; stok kembali seperti sebelumnya'), findsOneWidget);
    expect(find.text('Dibatalkan'), findsWidgets);
    expect(find.byKey(const Key('opname-void')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('PO baru: pemasok baru diketik, barang + harga modal → POST, lalu terima sebagian dan tutup', (tester) async {
    final stock = StockServer();
    await pumpApp(tester, stock);
    await openSection(tester, 'purchaseOrders');
    final list = stock.server.requests.where((request) => request.path == 'ops/purchase-orders').toList();
    expect(list, hasLength(1));
    expect(list.single.queryParameters['status'], 'open', reason: 'Chip "Berjalan" bawaan.');
    expect(find.text('Belum ada PO berjalan'), findsOneWidget);

    await tester.tap(find.byKey(const Key('po-add')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('po-supplier')));
    await settle(tester);
    await tester.enterText(find.descendant(of: find.byType(BottomSheet), matching: find.byType(TextField)), 'Roastery Lembang');
    await tester.pump();
    await tester.tap(find.byKey(const Key('choice-new')));
    await settle(tester);
    expect(find.text('Roastery Lembang'), findsOneWidget);

    await pickProduct(tester, 'po-add-product', 9);
    expect(find.descendant(of: find.byKey(const Key('po-price-0')), matching: find.text('150.000')), findsOneWidget, reason: 'Harga beli diisi dari harga modal.');
    await tester.enterText(find.byKey(const Key('po-qty-0')), '10');
    await settle(tester);
    expect(find.descendant(of: find.byKey(const Key('po-total')), matching: find.text('Rp 1.500.000')), findsOneWidget);

    await reveal(tester, find.byKey(const Key('po-save')));
    await tester.tap(find.byKey(const Key('po-save')));
    await settle(tester);
    final body = stock.posts['ops/purchase-orders']!;
    expect(body['supplier_name'], 'Roastery Lembang');
    expect(body.containsKey('supplier_id'), isFalse);
    expect(body['date'], isoDate(DateTime.now()));
    expect(body['lines'], [
      {'product_id': 9, 'quantity': '10.000000', 'unit': 'kg', 'unit_price': '150000'},
    ]);
    expect(find.text('PO PO/2026/12/0001 dikirim ke pemasok · Rp 1.500.000'), findsOneWidget);
    expect(find.byKey(const Key('po-supplier-name')), findsOneWidget, reason: 'Setelah simpan: rincian PO.');
    expect(find.text('Menunggu barang'), findsOneWidget);

    // Terima 4 dari 10 kg dengan no. surat jalan.
    await reveal(tester, find.byKey(const Key('po-receive')));
    await tester.tap(find.byKey(const Key('po-receive')));
    await settle(tester);
    expect(find.descendant(of: find.byKey(const Key('po-receive-qty-0')), matching: find.text('10')), findsOneWidget, reason: 'Awal = sisa pesanan.');
    await tester.enterText(find.byKey(const Key('po-receive-qty-0')), '4');
    await tester.enterText(find.byKey(const Key('po-receive-ref')), 'SJ-01');
    await tester.tap(find.byKey(const Key('po-receive-save')));
    await settle(tester);
    expect(stock.posts['ops/purchase-orders/21/receive'], {
      'lines': [
        {'id': 31, 'quantity': '4.000000'},
      ],
      'supplier_reference': 'SJ-01',
    });
    expect(find.text('Barang diterima · tagihan BILL/2026/12/0001 · stok bertambah'), findsOneWidget);
    expect(find.text('Diterima sebagian'), findsOneWidget);
    expect(find.text('Diterima 4 · sisa 6 kg'), findsOneWidget);
    expect(find.byKey(const Key('po-bill-55')), findsOneWidget);

    // Tutup PO: sisa tidak jadi dikirim.
    await reveal(tester, find.byKey(const Key('po-close')));
    await tester.tap(find.byKey(const Key('po-close')));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('po-close-reason')), 'Sisa tidak jadi');
    await tester.pump();
    await tester.tap(find.byKey(const Key('po-close-confirm')));
    await settle(tester);
    expect(stock.posts['ops/purchase-orders/21/close'], {'reason': 'Sisa tidak jadi'});
    expect(find.text('PO ditutup'), findsOneWidget);
    expect(find.text('Ditutup'), findsWidgets);
    expect(find.byKey(const Key('po-receive')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('PO: chip status & terima barang melebihi sisa ditolak di HP', (tester) async {
    final stock = StockServer()..orderStatus = 'ordered';
    await pumpApp(tester, stock);
    await openSection(tester, 'purchaseOrders');
    expect(find.byKey(const Key('po-row-21')), findsOneWidget);
    await tester.tap(find.byKey(const Key('filter-po-2')));
    await settle(tester);
    expect(stock.server.requests.where((request) => request.path == 'ops/purchase-orders' && request.queryParameters['status'] == 'done'), hasLength(1));

    await tester.tap(find.byKey(const Key('filter-po-0')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('po-row-21')));
    await settle(tester);
    await reveal(tester, find.byKey(const Key('po-receive')));
    await tester.tap(find.byKey(const Key('po-receive')));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('po-receive-qty-0')), '11');
    await tester.tap(find.byKey(const Key('po-receive-save')));
    await settle(tester);
    expect(find.text('Jumlah Biji kopi melebihi sisa pesanan (10 kg).'), findsOneWidget);
    expect(stock.posts.containsKey('ops/purchase-orders/21/receive'), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('HP miring: form opname, pilih barang, dan terima barang tanpa meluap', (tester) async {
    final stock = StockServer()..orderStatus = 'ordered';
    await pumpApp(tester, stock, size: const Size(2340, 1080));
    await openSection(tester, 'opnames');
    expect(find.byKey(const Key('catatan-sidebar')), findsOneWidget, reason: 'Layar lebar: bilah samping tetap tampil.');
    await tester.tap(find.byKey(const Key('opname-add')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('opname-new-pemakaian')));
    await settle(tester);
    await pickProduct(tester, 'opname-add-product', 5);
    await tester.enterText(find.byKey(const Key('opname-qty-0')), '1,5');
    await settle(tester);
    expect(find.text('Stok jadi 8,5 kg'), findsOneWidget);
    await reveal(tester, find.byKey(const Key('opname-save')));
    await tester.tap(find.byKey(const Key('opname-save')));
    await settle(tester);
    expect(stock.posts['ops/stock/opnames']!['items'], [
      {'product_id': 5, 'change': '-1.500000', 'unit': 'kg'},
    ]);
    await tester.tap(find.byType(BackButton));
    await settle(tester);

    await openSection(tester, 'purchaseOrders');
    await tester.tap(find.byKey(const Key('po-row-21')));
    await settle(tester);
    await reveal(tester, find.byKey(const Key('po-receive')));
    await tester.tap(find.byKey(const Key('po-receive')));
    await settle(tester);
    expect(find.byKey(const Key('po-receive-save')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('paket tanpa stok & PO: keterangan terkunci, bukan galat', (tester) async {
    final stock = StockServer()..locked = true;
    await pumpApp(tester, stock);
    await openSection(tester, 'opnames');
    expect(find.byKey(const Key('opname-locked')), findsOneWidget);
    expect(find.text('Fitur tidak tersedia pada paket ini'), findsOneWidget);
    expect(find.textContaining('Stok opname tidak tersedia pada paket ini.'), findsOneWidget);
    expect(find.byKey(const Key('opname-add')), findsNothing);

    await openSection(tester, 'purchaseOrders');
    expect(find.byKey(const Key('po-locked')), findsOneWidget);
    expect(find.textContaining('Pesanan pembelian tidak tersedia pada paket ini.'), findsOneWidget);
    expect(find.byKey(const Key('po-add')), findsNothing);
    expect(find.text('Pesanan pembelian belum bisa dimuat'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}

/// Server palsu: ping + sinkron minimal, pilihan Operasional, dan endpoint
/// stok opname & PO (perilaku seperti InventoryOpsController /
/// PurchaseOrderController).
class StockServer {
  StockServer() {
    server = FakeServer(_handle);
  }

  late final FakeServer server;

  /// Body terakhir per path POST.
  final Map<String, Map<String, dynamic>> posts = {};

  /// Pesan 422 untuk simpan opname berikutnya.
  String? rejectNext;

  /// Paket tanpa stok & PO.
  bool locked = false;

  String opnameStatus = 'draft';

  /// Status PO 21 (null = belum dibuat).
  String? orderStatus;
  String received = '0.000000';

  Map<String, dynamic>? _handle(RequestOptions options, Map<String, dynamic>? body) {
    final path = options.path;
    if (options.method == 'POST' && body != null) {
      posts[path] = body;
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
          'menus': const Menus(pos: true, shift: true, records: true, stockOpname: true, purchaseOrders: true).toJson(),
          'products': {'items': [], 'ids': [1, 2]},
          'customers': {'items': [], 'ids': [7]},
          'accounts': {'items': [], 'ids': [], 'default_cash_id': null, 'default_transfer_id': null},
          'warehouses': {'items': [], 'ids': []},
          'number_blocks': [],
          'open_shift': null,
        };
      case 'sync/push':
        return {'results': []};
      case 'ops/options':
        return {
          'expense_categories': [],
          'cash_accounts': [],
          'income_accounts': [],
          'spending_accounts': [],
          'suppliers': [
            {'id': 3, 'name': 'Toko Lama'},
          ],
          'tax': {'name': 'PPN', 'rate': '11.00'},
          'can': {'bill': true, 'add_supplier': true},
        };
      case 'ops/stock/options':
        return {
          'warehouses': [
            {'id': 1, 'code': 'UTM', 'name': 'Gudang Utama', 'is_default': true},
          ],
          'default_warehouse_id': 1,
          'reasons': [
            {'value': 'hitung', 'label': 'Hitung fisik (stok opname)'},
            {'value': 'rusak', 'label': 'Rusak, kedaluwarsa, atau hilang'},
            {'value': 'pemakaian', 'label': 'Pemakaian bahan (dapur/produksi)'},
          ],
          'locked': locked ? {'stock': {'label': 'Stok opname', 'message': 'Stok opname tidak tersedia pada paket ini. Tersedia di paket Pro.'}} : [],
          'can': {'create': true, 'post': true},
        };
      case 'ops/stock/products':
        return {
          'warehouse_id': 1,
          'data': [
            {'id': 5, 'name': 'Tepung', 'sku': 'TPG', 'kind': 'raw_material', 'kind_label': 'Bahan baku', 'unit': 'kg', 'tracks_stock': true, 'stock': '10.000000', 'unit_cost': '12000.000000', 'units': [{'name': 'kg', 'factor': '1.000000'}, {'name': 'karung', 'factor': '25.000000'}]},
            {'id': 9, 'name': 'Biji kopi', 'sku': null, 'unit': 'kg', 'tracks_stock': true, 'stock': '0.000000', 'unit_cost': '150000.000000', 'units': [{'name': 'kg', 'factor': '1.000000'}]},
            {'id': 12, 'name': 'Gelas plastik (tanpa stok)', 'sku': null, 'unit': 'pcs', 'tracks_stock': false, 'stock': '0.000000', 'unit_cost': '0.000000', 'units': [{'name': 'pcs', 'factor': '1.000000'}]},
          ],
        };
      case 'ops/stock/opnames':
        if (options.method == 'POST') {
          if (rejectNext != null) {
            final message = rejectNext!;
            rejectNext = null;
            return {'_status': 422, 'code': 'ditolak_pembukuan', 'message': message};
          }
          final reason = body!['reason'];
          return {
            '_status': 201,
            'opname': _opname(8, status: 'posted', reason: reason.toString()),
            'message': reason == 'rusak' ? 'Barang rusak tercatat (SO/2026/12/0008) · kerugian Rp 60.000' : 'Stok opname SO/2026/12/0008 diposting · selisih Rp 24.000',
          };
        }
        return {'data': [_opname(7, status: opnameStatus, reason: 'pemakaian')], 'next_cursor': null};
      case 'ops/stock/opnames/7':
        return {'opname': _opname(7, status: opnameStatus, reason: 'pemakaian')};
      case 'ops/stock/opnames/8':
        return {'opname': _opname(8, status: 'posted', reason: 'hitung')};
      case 'ops/stock/opnames/7/post':
        opnameStatus = 'posted';
        return {'opname': _opname(7, status: opnameStatus, reason: 'pemakaian'), 'message': 'Stok opname SO/2026/12/0007 diposting'};
      case 'ops/stock/opnames/7/void':
        opnameStatus = 'void';
        return {'opname': _opname(7, status: opnameStatus, reason: 'pemakaian'), 'message': 'Stok opname dibatalkan; stok kembali seperti sebelumnya'};
      case 'ops/purchase-orders':
        if (locked) {
          return {'_status': 403, 'code': 'fitur_terkunci', 'message': 'Pesanan pembelian tidak tersedia pada paket ini. Tersedia di paket Pro.'};
        }
        if (options.method == 'POST') {
          orderStatus = 'ordered';
          return {'_status': 201, 'order': _order(), 'message': 'PO PO/2026/12/0001 dikirim ke pemasok · Rp 1.500.000'};
        }
        final status = options.queryParameters['status'];
        final open = orderStatus == 'ordered' || orderStatus == 'partially_billed';
        final shown = orderStatus != null && (status == 'all' || (status == 'open' && open) || (status == 'done' && !open && orderStatus != 'draft'));
        return {'data': [if (shown) _order()], 'next_cursor': null};
      case 'ops/purchase-orders/21':
        return {'order': _order()};
      case 'ops/purchase-orders/21/receive':
        received = '4.000000';
        orderStatus = 'partially_billed';
        return {
          '_status': 201,
          'order': _order(),
          'bill': {'id': 55, 'number': 'BILL/2026/12/0001', 'status': 'open', 'total': '600000.00'},
          'message': 'Barang diterima · tagihan BILL/2026/12/0001 · stok bertambah',
        };
      case 'ops/purchase-orders/21/close':
        orderStatus = 'closed';
        return {'order': _order(), 'message': 'PO ditutup'};
    }
    if (path.startsWith('records/')) {
      return {'data': [], 'next_cursor': null};
    }
    return {'_status': 404, 'message': 'Tidak ditemukan: $path', 'code': 'tidak_ditemukan'};
  }

  Map<String, dynamic> _opname(int id, {required String status, required String reason}) => {
        'id': id,
        'number': status == 'draft' ? 'Draft #$id' : 'SO/2026/12/000$id',
        'date': '2026-12-03',
        'status': status,
        'status_label': switch (status) {
          'posted' => 'Diposting',
          'void' => 'Dibatalkan',
          _ => 'Draf',
        },
        'warehouse': 'Gudang Utama',
        'notes': '${switch (reason) {
          'rusak' => 'Barang rusak/kedaluwarsa/hilang',
          'pemakaian' => 'Pemakaian bahan',
          _ => 'Hitung fisik',
        }} (aplikasi HP) · Untuk menu baru',
        'items_count': 1,
        'total_adjustment': reason == 'hitung' ? '24000.00' : '-18000.00',
        'created_by': 'Sari',
        'items': [
          reason == 'hitung'
              ? {'product_id': 5, 'name': 'Tepung', 'unit': 'kg', 'base_unit': 'kg', 'system_quantity': '10.000000', 'counted_quantity': '12.000000', 'difference': '2.000000', 'adjustment_value': '24000.00', 'notes': null}
              : {'product_id': 5, 'name': 'Tepung', 'unit': 'kg', 'base_unit': 'kg', 'system_quantity': '10.000000', 'counted_quantity': '8.500000', 'difference': '-1.500000', 'adjustment_value': '-18000.00', 'notes': null},
        ],
        'can': {'post': status == 'draft', 'void': status == 'posted', 'delete': status == 'draft'},
      };

  Map<String, dynamic> _order() {
    final status = orderStatus ?? 'draft';
    final open = status == 'ordered' || status == 'partially_billed';
    return {
      'id': 21,
      'number': 'PO/2026/12/0001',
      'date': '2026-12-03',
      'expected_date': '2026-12-05',
      'status': status,
      'status_label': switch (status) {
        'ordered' => 'Menunggu barang',
        'partially_billed' => 'Diterima sebagian',
        'billed' => 'Sudah diterima',
        'closed' => 'Ditutup',
        _ => 'Draft',
      },
      'supplier': 'Roastery Lembang',
      'total': '1500000.00',
      'items_count': 1,
      'received_percent': received == '4.000000' ? 40 : 0,
      'supplier_id': 4,
      'warehouse': 'Gudang Utama',
      'notes': null,
      'subtotal': '1500000.00',
      'tax_total': '0.00',
      'pending_approval': false,
      'close_reason': status == 'closed' ? 'Sisa tidak jadi' : null,
      'items': [
        {
          'id': 31,
          'product_id': 9,
          'description': 'Biji kopi',
          'unit': 'kg',
          'quantity': '10.000000',
          'received_quantity': received,
          'remaining_quantity': status == 'closed' ? '6.000000' : (received == '4.000000' ? '6.000000' : '10.000000'),
          'unit_price': '150000.00',
          'tax_rate': '0.00',
          'line_total': '1500000.00',
        },
      ],
      'bills': [
        if (received != '0.000000') {'id': 55, 'number': 'BILL/2026/12/0001', 'date': '2026-12-03', 'status': 'open', 'total': '600000.00'},
      ],
      'can': {'order': status == 'draft', 'receive': open, 'close': open, 'delete': status == 'draft'},
    };
  }
}

/// Gulir layar teratas sampai [finder] terlihat (pesan bawah layar ditutup
/// dulu supaya tidak menutupi tombol).
Future<void> reveal(WidgetTester tester, Finder finder) async {
  tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first).removeCurrentSnackBar();
  await tester.pump();
  await tester.scrollUntilVisible(finder, 150, scrollable: find.descendant(of: find.byType(ListView).last, matching: find.byType(Scrollable)).first);
  await tester.pump();
}

/// Pump beberapa frame (tanpa pumpAndSettle karena indikator berputar).
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}
