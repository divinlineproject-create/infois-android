import 'dart:convert';

import 'package:dio/dio.dart' show RequestOptions;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:infois/app.dart';
import 'package:infois/core/format.dart';
import 'package:infois/data/app_storage.dart';
import 'package:infois/data/local_db.dart';
import 'package:infois/domain/models.dart';
import 'package:infois/domain/record_models.dart';
import 'package:infois/domain/report_models.dart';
import 'package:infois/services/file_downloads.dart';
import 'package:infois/services/printing/receipt_builder.dart';
import 'package:infois/state/printer_controller.dart';
import 'package:infois/state/session.dart';
import 'package:infois/state/sync_controller.dart';
import 'package:infois/state/workspace.dart';
import 'package:infois/ui/screens/home_shell.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';
import 'support/file_fakes.dart';

/// Aplikasi 1.0.15: tagihan pemasok memakai daftar barang stok dari server
/// (bahan baku yang tidak tampil di kasir ikut, kode & jenis tampil), jenis
/// biaya baru dari form, Rekonsiliasi Kas & Bank, dan cetak mutasi kas
/// (tutup kasir / tutup hari).
void main() {
  setUpAll(() async {
    await initializeDateFormatting('id_ID');
    await preloadEscPosProfile();
  });

  const menus = Menus(pos: true, shift: true, printer: true, records: true, operations: true, reports: true, reconciliation: true);
  const permissions = ['Create:Bill', 'ViewAny:Bill', 'Create:CashTransaction', 'pay-bill', 'post-journal', 'view-reports', 'issue-invoice', 'record-payment', 'Create:Invoice'];

  Map<String, dynamic> simpleReport({bool withBalances = false}) => {
        'period': {'preset': 'hari_ini', 'from': isoDate(DateTime.now()), 'to': isoDate(DateTime.now()), 'days': 1, 'label': 'Hari ini'},
        'inflow': '500000.00',
        'outflow': '270000.00',
        'net': '230000.00',
        'opening': withBalances ? '1000000.00' : null,
        'closing': withBalances ? '1230000.00' : null,
        'income': [
          {'label': 'Pendapatan Penjualan', 'amount': '500000.00', 'count': 12},
        ],
        'expense': [
          {'label': 'Beban Sewa', 'amount': '250000.00', 'count': 1},
          {'label': 'Pembayaran ke pemasok', 'amount': '20000.00', 'count': 1},
        ],
        'transactions': [
          {'id': 9, 'date': isoDate(DateTime.now()), 'time': '11:30', 'number': 'JU/9', 'description': 'Sewa kios', 'inflow': '0.00', 'outflow': '250000.00', 'category': 'Beban Sewa', 'user': 'Sari'},
          {'id': 8, 'date': isoDate(DateTime.now()), 'time': '10:15', 'number': 'BP/8', 'description': 'Bayar tagihan es batu', 'inflow': '0.00', 'outflow': '20000.00', 'category': 'Pembayaran ke pemasok', 'user': 'Sari'},
        ],
        'transaction_count': 2,
        'filters': {'user_id': null, 'shift_id': null, 'users': [], 'shifts': []},
      };

  group('data & cetak', () {
    test('struk mutasi kas: masuk per kelompok, keluar dirinci dengan jam, saldo hanya tanpa filter', () async {
      final builder = await ReceiptBuilder.create();
      const config = ReceiptConfig(companyName: 'Warung Tes');
      final shift = latin1.decode(builder.cashMutation(SimpleCashReport.fromJson(simpleReport()), config, scope: 'Shift Sari, buka 08:00', width: 58), allowInvalid: true);
      for (final expected in ['MUTASI KAS', 'Hari ini', 'Shift Sari, buka 08:00', 'UANG MASUK', 'Pendapatan Penjualan (12x)', '500.000', 'UANG KELUAR', '11:30 Sewa kios', 'Beban Sewa - Sari', '10:15 Bayar tagihan es batu', 'Pembayaran ke pemasok - Sari', 'Total keluar', '270.000', 'Masuk - keluar', '230.000']) {
        expect(shift, contains(expected), reason: expected);
      }
      expect(shift.indexOf('UANG KELUAR'), greaterThan(shift.indexOf('Total masuk')));
      expect(shift, isNot(contains('Saldo kas & bank')), reason: 'Per shift/orang: tanpa saldo.');

      final day = latin1.decode(builder.cashMutation(SimpleCashReport.fromJson(simpleReport(withBalances: true)), config, scope: 'Semua pengguna', width: 80), allowInvalid: true);
      expect(day, allOf(contains('Saldo kas & bank awal'), contains('1.000.000'), contains('Saldo kas & bank akhir'), contains('1.230.000')));
    });

    test('jenis barang & stok dari server; server lama tanpa jenis', () {
      expect(StockLevel.fromJson({'id': 1, 'name': 'Tepung', 'sku': 'TPG', 'kind_label': 'Bahan baku'}).kindLabel, 'Bahan baku');
      expect(StockLevel.fromJson({'id': 1, 'name': 'Tepung'}).kindLabel, isNull);
      expect(SimpleReportEntry.fromJson({'id': 1, 'date': '2026-12-05', 'number': 'X', 'description': 'Y'}).time, isNull);
      expect(Menus.fromJson({'reconciliation': true}).reconciliation, isTrue);
      expect(Menus.fromJson(const {}).reconciliation, isFalse, reason: 'Server lama: menu tersembunyi.');
    });
  });

  group('aplikasi', () {
    Future<(LocalDb, FakePrinter)> pumpApp(WidgetTester tester, OpsServer backend, {bool seedShift = false}) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({
        'session': jsonEncode({
          'user': {'id': 1, 'name': 'Sari', 'email': 'sari@tes.id'},
          'tenants': [const TenantSummary(id: 1, name: 'Warung Tes', roleLabel: 'Pemilik', menus: menus, permissions: permissions).toJson()],
        }),
        'tenant_id': 1,
        'printer_mac': '00:11:22:33:44:55',
        'printer_name': 'RPP02N',
        'printer_width': 58,
      });
      FlutterSecureStorage.setMockInitialValues({'auth_token': 'token-tes', 'device_uid': 'hp-tes'});
      final storage = await AppStorage.load();
      final local = (await tester.runAsync(() async {
        final db = await memoryDb();
        await seedMaster(db, menus: menus.toJson());
        if (seedShift) {
          await db.saveShift({'client_uuid': 'shift-1', 'opened_at': '2026-11-24T01:00:00Z', 'closed_at': null, 'opening_cash': '200000.00', 'closing_cash': null, 'cashier': 'Sari'});
        }
        return db;
      }))!;
      final printer = FakePrinter();
      await tester.pumpWidget(ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(storage),
          localDbOpenerProvider.overrideWithValue((_) async => local),
          apiFactoryProvider.overrideWithValue((_, __, ___, ____) => fakeApi(backend.server)),
          connectivityStreamProvider.overrideWithValue(const Stream.empty()),
          printerTransportProvider.overrideWithValue(printer),
          filePlatformProvider.overrideWithValue(FakeFilePlatform()),
        ],
        child: const InfoisApp(),
      ));
      await settle(tester);
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await settle(tester);
      }
      return (local, printer);
    }

    Future<void> push(WidgetTester tester, String path) async {
      GoRouter.of(tester.element(find.byType(HomeShell))).push(path);
      await settle(tester);
    }

    Future<void> waitFor(WidgetTester tester, bool Function() done) async {
      for (var i = 0; i < 10 && !done(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await settle(tester);
      }
    }

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pump();
      await tester.tap(finder);
      await settle(tester);
    }

    String fieldText(WidgetTester tester, String key) => tester.widget<EditableText>(find.descendant(of: find.byKey(Key(key)), matching: find.byType(EditableText))).controller.text;

    testWidgets('tagihan pemasok: barang stok dari server (bahan baku di luar kasir ikut, tanpa barang tak berstok), kode & jenis, satuan beli, lalu jenis biaya baru', (tester) async {
      final backend = OpsServer();
      final (local, _) = await pumpApp(tester, backend);
      await push(tester, '/ops/tagihan/baru');
      await tap(tester, find.byKey(const Key('ops-bill-supplier')));
      await tester.tap(find.text('Toko Lama'));
      await settle(tester);

      await tap(tester, find.byKey(const Key('ops-bill-add-product')));
      expect(backend.server.requests.where((request) => request.path == 'ops/stock/products'), hasLength(1), reason: 'Daftar dari server, bukan katalog kasir di HP.');
      expect(find.byKey(const Key('pick-product-5')), findsOneWidget);
      expect(find.text('TPG · Bahan baku · Stok 10 kg · modal Rp 12.000/kg'), findsOneWidget);
      expect(find.byKey(const Key('pick-product-12')), findsNothing, reason: 'Barang tanpa Kelola stok tidak bisa masuk tagihan sebagai barang stok.');
      await tester.tap(find.byKey(const Key('pick-product-5')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('pick-product-done')));
      await settle(tester);

      expect(tester.widget<Text>(find.byKey(const Key('ops-bill-code-0'))).data, 'TPG · Bahan baku');
      expect(fieldText(tester, 'ops-bill-price-0'), '12.000', reason: 'Harga beli awal = HPP per satuan dasar.');
      await tap(tester, find.byKey(const Key('ops-bill-unit-0-karung')));
      expect(fieldText(tester, 'ops-bill-price-0'), '300.000', reason: '1 karung = 25 kg.');

      // Baris biaya lain dengan jenis biaya baru.
      await tap(tester, find.byKey(const Key('ops-bill-add-cost')));
      await tap(tester, find.byKey(const Key('ops-bill-category-1')));
      await tester.enterText(find.descendant(of: find.byType(BottomSheet), matching: find.byType(TextField)), 'Kebersihan');
      await tester.pump();
      await tester.tap(find.byKey(const Key('choice-new')));
      await settle(tester);
      expect(find.text('Jenis biaya baru'), findsOneWidget);
      await tester.tap(find.byKey(const Key('new-category-other')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('new-category-save')));
      await settle(tester);
      await waitFor(tester, () => backend.posts.containsKey('ops/expense-categories'));
      expect(backend.posts['ops/expense-categories'], {'name': 'Kebersihan', 'subtype': 'other_expense'});
      expect(find.descendant(of: find.byKey(const Key('ops-bill-category-1')), matching: find.text('Biaya Kebersihan')), findsOneWidget);
      await tester.enterText(find.descendant(of: find.byKey(const Key('ops-bill-price-1')), matching: find.byType(EditableText)), '15000');
      await settle(tester);

      // Pesan "siap dipakai" menutupi tombol simpan; tutup dulu.
      ScaffoldMessenger.of(tester.element(find.byKey(const Key('ops-save')))).removeCurrentSnackBar();
      await settle(tester);
      await tap(tester, find.byKey(const Key('ops-save')));
      await waitFor(tester, () => backend.posts.containsKey('ops/bills'));
      final items = backend.posts['ops/bills']!['items'] as List;
      expect(items.first, {'product_id': 5, 'description': 'Tepung', 'quantity': '1.000000', 'unit': 'karung', 'unit_factor': '25.000000', 'unit_price': '300000'});
      expect((items.last as Map)['account_id'], 77);
      expect((items.last as Map)['unit_price'], '15000');
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(local.close);
    });

    testWidgets('jenis biaya: tanpa hak tambah akun → tidak ada pilihan "Tambah"', (tester) async {
      final backend = OpsServer()..canAddCategory = false;
      final (local, _) = await pumpApp(tester, backend);
      await push(tester, '/ops/biaya/baru');
      await tap(tester, find.byKey(const Key('ops-category-0')));
      await tester.enterText(find.descendant(of: find.byType(BottomSheet), matching: find.byType(TextField)), 'Kebersihan');
      await tester.pump();
      expect(find.byKey(const Key('choice-new')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(local.close);
    });

    testWidgets('rekonsiliasi: dari menu Catat, saldo di buku, selisih langsung tampil, simpan, lalu batalkan yang terakhir', (tester) async {
      final backend = OpsServer();
      final (local, _) = await pumpApp(tester, backend);
      await tester.tap(find.byKey(const Key('nav-catatan')));
      await settle(tester);
      await tap(tester, find.byKey(const Key('catatan-ops')));
      await tap(tester, find.byKey(const Key('ops-list-recon')));
      expect(find.text('Rekonsiliasi Kas & Bank'), findsWidgets);
      expect(find.descendant(of: find.byKey(const Key('recon-account-11')), matching: find.text('Rp 500.000')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('recon-account-12')), matching: find.text('Terakhir 1 Des 2026 · Cocok')), findsOneWidget);
      expect(find.byKey(const Key('recon-row-3')), findsOneWidget);

      await tap(tester, find.byKey(const Key('recon-new')));
      await waitFor(tester, () => backend.server.requests.any((request) => request.path == 'ops/reconciliations/preview'));
      expect(find.textContaining('Saldo di buku: Rp 500.000. Isi saldo sebenarnya'), findsOneWidget);
      await tester.enterText(find.descendant(of: find.byKey(const Key('recon-actual')), matching: find.byType(EditableText)), '480000');
      await tester.pump(const Duration(milliseconds: 500));
      await waitFor(tester, () => find.textContaining('Uang kurang').evaluate().isNotEmpty);
      expect(backend.server.requests.last.queryParameters['actual_balance'], '480000.00');
      expect(find.textContaining('Uang kurang Rp 20.000: dicatat sebagai beban di 7-3000 — Selisih Rekonsiliasi Kas'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('recon-notes')), 'Salah kembalian');
      await tap(tester, find.byKey(const Key('recon-save')));
      await waitFor(tester, () => backend.posts.containsKey('ops/reconciliations'));
      expect(backend.posts['ops/reconciliations'], {'account_id': 11, 'date': isoDate(DateTime.now()), 'actual_balance': '480000.00', 'notes': 'Salah kembalian'});
      expect(find.text('Tercatat. Uang kurang Rp 20.000 dicatat sebagai beban selisih kas.'), findsOneWidget);

      await tap(tester, find.byKey(const Key('recon-row-3')));
      await tester.enterText(find.byKey(const Key('recon-cancel-reason')), 'Salah hitung');
      await tap(tester, find.byKey(const Key('recon-cancel')));
      await waitFor(tester, () => backend.posts.containsKey('ops/reconciliations/3/cancel'));
      expect(backend.posts['ops/reconciliations/3/cancel'], {'reason': 'Salah hitung'});
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(local.close);
    });

    testWidgets('cetak mutasi kas: dari Rekap kasir untuk shift ini (ID shift HP, daftar pengeluaran saja), dan dari Laporan simpel untuk tutup hari', (tester) async {
      final backend = OpsServer();
      final (local, printer) = await pumpApp(tester, backend, seedShift: true);
      await push(tester, '/rekap-kasir');
      await waitFor(tester, () => find.byKey(const Key('shift-cash-mutation')).evaluate().isNotEmpty);
      await tap(tester, find.byKey(const Key('shift-cash-mutation')));
      await waitFor(tester, () => printer.printed.isNotEmpty);
      final request = backend.server.requests.lastWhere((request) => request.path == 'reports/simple');
      expect(request.queryParameters['shift_uuid'], 'shift-1');
      expect(request.queryParameters['list'], 'out');
      expect(request.queryParameters['period'], 'custom', reason: 'Shift dibuka 24 Nov: periode sejak hari itu.');
      expect(request.queryParameters['from'], '2026-11-24');
      final slip = latin1.decode(printer.printed.last, allowInvalid: true);
      expect(slip, allOf(contains('MUTASI KAS'), contains('Shift Sari, buka'), contains('11:30 Sewa kios'), contains('Bayar tagihan es batu')));
      expect(find.text('Mutasi kas tercetak.'), findsOneWidget);

      Navigator.of(tester.element(find.byKey(const Key('shift-cash-mutation')))).pop();
      await settle(tester);
      await push(tester, '/laporan/simpel');
      await waitFor(tester, () => find.byKey(const Key('print-cash-mutation')).evaluate().isNotEmpty);
      await tester.tap(find.byKey(const Key('print-cash-mutation')));
      await waitFor(tester, () => printer.printed.length > 1);
      final day = backend.server.requests.lastWhere((request) => request.path == 'reports/simple');
      expect((day.queryParameters['period'], day.queryParameters['list'], day.queryParameters.containsKey('shift_uuid')), ('hari_ini', 'out', false));
      expect(latin1.decode(printer.printed.last, allowInvalid: true), allOf(contains('Semua pengguna'), contains('Saldo kas & bank akhir')));
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(local.close);
    });
  });
}

/// Server palsu: sinkron minimal, Operasional, daftar barang stok, jenis
/// biaya baru, rekonsiliasi, dan Laporan simpel.
class OpsServer {
  OpsServer() {
    server = FakeServer(_handle);
  }

  late final FakeServer server;
  final Map<String, Map<String, dynamic>> posts = {};
  bool canAddCategory = true;
  bool recorded = false;

  Map<String, dynamic>? _handle(RequestOptions options, Map<String, dynamic>? body) {
    final path = options.path;
    if (options.method == 'POST' && body != null) {
      posts[path] = body;
    }
    Map<String, dynamic> recon(int id, String date, String difference) => {
          'id': id,
          'account': {'id': 11, 'name': 'Kas'},
          'date': date,
          'book_balance': '500000.00',
          'actual_balance': '480000.00',
          'difference': difference,
          'status': 'completed',
          'status_label': 'Tercatat',
          'notes': null,
          'journal_number': 'JU/1',
          'recorded_by': 'Sari',
          'can_cancel': true,
          'cancel_blocker': null,
        };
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
          'menus': const Menus(pos: true, shift: true, printer: true, records: true, operations: true, reports: true, reconciliation: true).toJson(),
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
          'expense_categories': [
            {'id': 60, 'name': 'Biaya Listrik', 'group': 'Biaya usaha'},
          ],
          'cash_accounts': [
            {'id': 11, 'code': '1-1100', 'name': 'Kas'},
          ],
          'income_accounts': [],
          'spending_accounts': [],
          'suppliers': [
            {'id': 3, 'name': 'Toko Lama'},
          ],
          'tax': {'name': 'PPN', 'rate': '11.00'},
          'can': {'bill': true, 'expense_paid': true, 'cash': true, 'add_supplier': true, 'add_expense_category': canAddCategory},
        };
      case 'ops/expense-categories':
        return {
          '_status': 201,
          'category': {'id': 77, 'name': 'Biaya Kebersihan', 'group': 'Biaya lain-lain (di luar usaha utama)'},
          'message': 'Jenis biaya "Biaya Kebersihan" siap dipakai.',
        };
      case 'ops/stock/products':
        return {
          'warehouse_id': 1,
          'data': [
            {'id': 5, 'name': 'Tepung', 'sku': 'TPG', 'kind': 'raw_material', 'kind_label': 'Bahan baku', 'unit': 'kg', 'tracks_stock': true, 'stock': '10.000000', 'unit_cost': '12000.000000', 'units': [{'name': 'kg', 'factor': '1.000000'}, {'name': 'karung', 'factor': '25.000000'}]},
            {'id': 12, 'name': 'Gelas plastik (tanpa stok)', 'sku': null, 'kind': 'product', 'kind_label': 'Barang', 'unit': 'pcs', 'tracks_stock': false, 'stock': '0.000000', 'unit_cost': '0.000000', 'units': [{'name': 'pcs', 'factor': '1.000000'}]},
          ],
        };
      case 'ops/bills':
        return {
          '_status': 201,
          'result': {'type': 'bill', 'id': 40, 'number': 'BILL/2026/12/0040', 'status': 'open', 'total': '315000.00', 'message': 'Tagihan tersimpan.'},
        };
      case 'ops/reconciliations/options':
        return {
          'accounts': [
            {'id': 11, 'code': '1-1100', 'name': 'Kas', 'book_balance': recorded ? '480000.00' : '500000.00', 'last': null},
            {'id': 12, 'code': '1-1200', 'name': 'Bank BCA', 'book_balance': '2000000.00', 'last': {'date': '2026-12-01', 'actual_balance': '2000000.00', 'difference': '0.00'}},
          ],
          'default_account_id': 11,
          'difference_account': '7-3000 — Selisih Rekonsiliasi Kas',
          'locked': [],
          'can': {'create': true},
        };
      case 'ops/reconciliations/preview':
        final actual = options.queryParameters['actual_balance']?.toString();
        return {'book_balance': '500000.00', 'difference': actual == null ? null : (double.parse(actual) - 500000).toStringAsFixed(2)};
      case 'ops/reconciliations':
        if (options.method == 'POST') {
          recorded = true;
          return {'_status': 201, 'reconciliation': recon(4, isoDate(DateTime.now()), '-20000.00'), 'message': 'Tercatat. Uang kurang Rp 20.000 dicatat sebagai beban selisih kas.'};
        }
        return {
          'data': [recon(3, '2026-11-30', '-5000.00')],
          'next_cursor': null,
        };
      case 'ops/reconciliations/3/cancel':
        return {'reconciliation': {...recon(3, '2026-11-30', '-5000.00'), 'status': 'canceled', 'status_label': 'Dibatalkan', 'can_cancel': false}, 'message': 'Rekonsiliasi dibatalkan. Saldo Kas kembali seperti sebelum dicatat.'};
      case 'reports/simple':
        final unfiltered = options.queryParameters['shift_uuid'] == null && options.queryParameters['user_id'] == null;
        return {
          'period': {'preset': options.queryParameters['period'] ?? 'hari_ini', 'from': isoDate(DateTime.now()), 'to': isoDate(DateTime.now()), 'days': 1, 'label': 'Hari ini'},
          'inflow': '500000.00',
          'outflow': '270000.00',
          'net': '230000.00',
          'opening': unfiltered ? '1000000.00' : null,
          'closing': unfiltered ? '1230000.00' : null,
          'income': [
            {'label': 'Pendapatan Penjualan', 'amount': '500000.00', 'count': 12},
          ],
          'expense': [
            {'label': 'Beban Sewa', 'amount': '250000.00', 'count': 1},
          ],
          'transactions': [
            {'id': 9, 'date': isoDate(DateTime.now()), 'time': '11:30', 'number': 'JU/9', 'description': 'Sewa kios', 'inflow': '0.00', 'outflow': '250000.00', 'category': 'Beban Sewa', 'user': 'Sari'},
            {'id': 8, 'date': isoDate(DateTime.now()), 'time': '10:15', 'number': 'BP/8', 'description': 'Bayar tagihan es batu', 'inflow': '0.00', 'outflow': '20000.00', 'category': 'Pembayaran ke pemasok', 'user': 'Sari'},
          ],
          'transaction_count': 2,
          'filters': {'user_id': null, 'shift_id': null, 'users': [], 'shifts': []},
        };
    }
    if (path.startsWith('records/') || path.startsWith('reports/')) {
      return {'data': [], 'next_cursor': null};
    }
    return {'_status': 404, 'message': 'Tidak ditemukan: $path', 'code': 'tidak_ditemukan'};
  }
}

/// Pump beberapa frame (tanpa pumpAndSettle karena indikator berputar).
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}
