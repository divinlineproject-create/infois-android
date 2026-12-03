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

/// Hutang & Piutang di HP (1.0.13): daftar gabungan + ringkasan, kasbon
/// karyawan (tambah cepat / ketik bebas), bayar & hapus pinjaman,
/// penjualan bayar nanti — payload sama dengan API web.
void main() {
  setUpAll(() async {
    await initializeDateFormatting('id_ID');
    await preloadEscPosProfile();
  });

  const permissions = ['ViewAny:Invoice', 'View:Invoice', 'ViewAny:Bill', 'ViewAny:Customer', 'Create:CashTransaction', 'Create:Invoice', 'Create:Customer'];
  const menus = Menus(pos: true, shift: true, records: true, operations: true, debts: true);
  const owner = TenantSummary(id: 1, name: 'Warung Tes', roleLabel: 'Pemilik', menus: menus, permissions: permissions);

  final today = isoDate(DateTime.now());

  Future<void> pumpApp(WidgetTester tester, {required FakeServer server, Size size = const Size(1080, 2340), double ratio = 3}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = ratio;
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
        apiFactoryProvider.overrideWithValue((_, __, ___, ____) => fakeApi(server)),
        connectivityStreamProvider.overrideWithValue(const Stream.empty()),
        printerTransportProvider.overrideWithValue(FakePrinter()),
        filePlatformProvider.overrideWithValue(FakeFilePlatform()),
      ],
      child: const InfoisApp(),
    ));
    await settle(tester);
  }

  Future<void> openDebts(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('nav-catatan')));
    await settle(tester);
    await openSections(tester);
    await tapVisible(tester, find.byKey(const Key('section-debts')));
    await settle(tester);
  }

  Future<void> typeRupiah(WidgetTester tester, String key, String value, {String? list}) async {
    if (list != null) {
      await reveal(tester, list, find.byKey(Key(key)));
    }
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.enterText(find.descendant(of: find.byKey(Key(key)), matching: find.byType(EditableText)), value);
    await settle(tester);
  }

  String textOf(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(Key(key))).data ?? '';

  String fieldText(WidgetTester tester, String key) => tester.widget<TextFormField>(find.byKey(Key(key))).controller!.text;

  testWidgets('daftar: ringkasan sisa, ganti Piutang/Hutang, chip status', (tester) async {
    final server = FakeServer(DebtsServer().handle);
    await pumpApp(tester, server: server);
    await openDebts(tester);

    final first = server.requests.where((request) => request.path == 'ops/debts').toList();
    expect(first, hasLength(1));
    expect(first.single.queryParameters['direction'], 'receivable');
    expect(first.single.queryParameters['status'], 'open', reason: 'Bawaan: belum lunas.');
    expect(textOf(tester, 'debts-open-balance'), 'Rp 600.000');
    expect(textOf(tester, 'debts-overdue-balance'), 'Rp 100.000');
    expect(find.text('2 catatan'), findsOneWidget);
    expect(find.byKey(const Key('debt-loan-7')), findsOneWidget);
    expect(find.byKey(const Key('debt-document-1366')), findsOneWidget);
    expect(find.text('Budi Santoso'), findsOneWidget);
    expect(find.text('Jatuh tempo'), findsOneWidget, reason: 'Status dari server (lewat jatuh tempo).');
    expect(find.byKey(const Key('debts-add-loan')), findsOneWidget);
    expect(find.text('Penjualan bayar nanti'), findsOneWidget);

    await tester.tap(find.byKey(const Key('debts-direction-payable')));
    await settle(tester);
    expect(server.requests.where((request) => request.path == 'ops/debts' && request.queryParameters['direction'] == 'payable'), hasLength(1));
    expect(find.text('Bank Rakyat'), findsOneWidget);
    expect(find.text('Budi Santoso'), findsNothing);
    expect(textOf(tester, 'debts-open-balance'), 'Rp 10.000.000');
    expect(find.text('Hutang belum lunas'), findsOneWidget);
    expect(find.text('Terima pinjaman'), findsOneWidget);
    expect(find.text('Pembelian bayar nanti'), findsNothing, reason: 'Tanpa hak tagihan pemasok (record_document false).');

    await tester.tap(find.byKey(const Key('filter-debts-1')));
    await settle(tester);
    expect(server.requests.where((request) => request.path == 'ops/debts' && request.queryParameters['direction'] == 'payable' && request.queryParameters['status'] == 'paid'), hasLength(1));
    expect(find.text('Belum ada yang lunas'), findsOneWidget);

    // Cari (dengan jeda ketik) ikut arah dan status yang dipilih.
    await tester.enterText(find.byKey(const Key('search-debts')), 'rakyat');
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    expect(server.requests.where((request) => request.path == 'ops/debts' && request.queryParameters['q'] == 'rakyat' && request.queryParameters['status'] == 'paid'), hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('kasbon karyawan: tambah karyawan cepat, pilih dari daftar, atau ketik nama bebas', (tester) async {
    final backend = DebtsServer();
    final server = FakeServer(backend.handle);
    await pumpApp(tester, server: server);
    await openDebts(tester);

    // Dari tombol "Catat" di Catatan (rute yang sama dengan tombol di daftar).
    await tester.tap(find.byKey(const Key('catatan-ops')));
    await settle(tester);
    await tapVisible(tester, find.byKey(const Key('ops-loan-out')));
    await settle(tester);
    expect(find.text('Jenis piutang'), findsOneWidget);

    // Belum pilih jenis: pesan ramah, tidak ada yang dikirim.
    await tapIn(tester, 'debts-loan-form', 'debts-loan-save');
    await settle(tester);
    expect(find.text('Pilih jenis piutangnya.'), findsOneWidget);

    await tapIn(tester, 'debts-loan-form', 'debts-loan-account-31');
    await settle(tester);
    expect(find.text('Nama karyawan'), findsOneWidget);
    await tapIn(tester, 'debts-loan-form', 'debts-loan-save');
    await settle(tester);
    expect(find.text('Pilih atau ketik nama karyawan.'), findsOneWidget);

    // Tambah karyawan baru (nama + jabatan) → langsung terpilih.
    await tapIn(tester, 'debts-loan-form', 'debts-employee-add');
    await settle(tester);
    await tester.enterText(find.byKey(const Key('debts-employee-name')), 'Rani');
    await tester.enterText(find.byKey(const Key('debts-employee-position')), 'Kasir');
    await tester.tap(find.byKey(const Key('debts-employee-save')));
    await settle(tester);
    expect(backend.employees, [
      {'name': 'Rani', 'position': 'Kasir'},
    ]);
    await reveal(tester, 'debts-loan-form', find.byKey(const Key('debts-loan-party')));
    expect(fieldText(tester, 'debts-loan-party'), 'Rani');

    await tapIn(tester, 'debts-loan-form', 'debts-loan-save');
    await settle(tester);
    expect(find.text('Isi jumlah pinjaman.'), findsOneWidget);
    expect(backend.loans, isEmpty);

    await typeRupiah(tester, 'debts-loan-amount', '500000', list: 'debts-loan-form');
    await tapIn(tester, 'debts-loan-form', 'debts-loan-save');
    await settle(tester);
    expect(backend.loans, hasLength(1));
    expect(backend.loans.single, {'direction': 'receivable', 'loan_account_id': 31, 'party_name': 'Rani', 'date': today, 'amount': '500000', 'account_id': 11, 'is_opening': false});
    expect(find.text('Pinjaman PK/2026/12/0003 tercatat.'), findsOneWidget);
    expect(find.byKey(const Key('debts-loan-save')), findsNothing, reason: 'Form ditutup setelah tersimpan.');

    // Dari tombol di daftar: pilih dari daftar karyawan, lalu ganti dengan nama yang diketik bebas.
    final listCalls = server.requests.where((request) => request.path == 'ops/debts').length;
    await tapVisible(tester, find.byKey(const Key('debts-add-loan')));
    await settle(tester);
    await tapIn(tester, 'debts-loan-form', 'debts-loan-account-31');
    await settle(tester);
    await tapIn(tester, 'debts-loan-form', 'debts-employee-pick');
    await settle(tester);
    await tester.tap(find.text('Budi Santoso').last);
    await settle(tester);
    expect(fieldText(tester, 'debts-loan-party'), 'Budi Santoso');

    await tester.enterText(find.byKey(const Key('debts-loan-party')), 'Sari Baru');
    await settle(tester);
    await typeRupiah(tester, 'debts-loan-amount', '100000', list: 'debts-loan-form');
    await tapIn(tester, 'debts-loan-form', 'debts-loan-due');
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(DatePickerDialog), matching: find.byType(TextButton)).last);
    await settle(tester);
    await reveal(tester, 'debts-loan-form', find.byKey(const Key('debts-loan-notes')));
    await tester.enterText(find.byKey(const Key('debts-loan-notes')), 'Untuk ongkos pulang');
    await tapIn(tester, 'debts-loan-form', 'debts-loan-save');
    await settle(tester);
    expect(backend.loans, hasLength(2));
    expect(backend.loans.last, {
      'direction': 'receivable',
      'loan_account_id': 31,
      'party_name': 'Sari Baru',
      'date': today,
      'due_date': today,
      'amount': '100000',
      'account_id': 11,
      'is_opening': false,
      'notes': 'Untuk ongkos pulang',
    });
    expect(server.requests.where((request) => request.path == 'ops/debts').length, greaterThan(listCalls), reason: 'Daftar dimuat ulang setelah kembali dari form.');

    // Hutang: pinjaman lama (saldo yang sudah ada) tanpa kas/bank.
    await tester.tap(find.byKey(const Key('debts-direction-payable')));
    await settle(tester);
    await tapVisible(tester, find.byKey(const Key('debts-add-loan')));
    await settle(tester);
    expect(find.text('Terima pinjaman'), findsOneWidget);
    await reveal(tester, 'debts-loan-form', find.byKey(const Key('debts-loan-party')));
    await tester.enterText(find.byKey(const Key('debts-loan-party')), 'Bank Rakyat');
    await typeRupiah(tester, 'debts-loan-amount', '10000000', list: 'debts-loan-form');
    await tapIn(tester, 'debts-loan-form', 'debts-loan-opening');
    await settle(tester);
    expect(find.byKey(const Key('debts-loan-cash')), findsNothing);
    await tapIn(tester, 'debts-loan-form', 'debts-loan-save');
    await settle(tester);
    expect(backend.loans.last, {'direction': 'payable', 'loan_account_id': 51, 'party_name': 'Bank Rakyat', 'date': today, 'amount': '10000000', 'is_opening': true});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('rincian pinjaman: bayar sebagian, hapus terkunci; pinjaman tanpa pembayaran bisa dihapus', (tester) async {
    final backend = DebtsServer();
    final server = FakeServer(backend.handle);
    await pumpApp(tester, server: server);
    await openDebts(tester);

    await tapVisible(tester, find.byKey(const Key('debt-loan-7')));
    await settle(tester);
    expect(server.requests.where((request) => request.path == 'ops/debts/loans/7' && request.method == 'GET'), hasLength(1));
    expect(find.text('Budi Santoso'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('debts-loan-balance')), matching: find.text('Rp 500.000')), findsOneWidget);
    expect(find.text('Uang keluar (dipinjamkan)'), findsOneWidget);
    await reveal(tester, 'debts-loan-detail', find.byKey(const Key('debts-loan-delete')));
    expect(find.byKey(const Key('debts-loan-delete')), findsOneWidget, reason: 'Belum ada pembayaran: boleh dihapus.');

    await tapIn(tester, 'debts-loan-detail', 'debts-loan-pay');
    await settle(tester);
    expect(tester.widget<EditableText>(find.descendant(of: find.byKey(const Key('debts-pay-amount')), matching: find.byType(EditableText))).controller.text, '500.000', reason: 'Jumlah awal = sisa.');

    // Lebih dari sisa: ditolak di HP, tidak dikirim.
    await typeRupiah(tester, 'debts-pay-amount', '600000');
    await tapVisible(tester, find.byKey(const Key('debts-pay-save')));
    await settle(tester);
    expect(find.byKey(const Key('debts-pay-error')), findsOneWidget);
    expect(find.textContaining('Lebih dari sisa pinjaman'), findsOneWidget);
    expect(backend.payments, isEmpty);

    await typeRupiah(tester, 'debts-pay-amount', '200000');
    await tapVisible(tester, find.byKey(const Key('debts-pay-save')));
    await settle(tester);
    expect(backend.payments, [
      {'date': today, 'account_id': 11, 'amount': '200000'},
    ]);
    expect(find.descendant(of: find.byKey(const Key('debts-loan-balance')), matching: find.text('Rp 300.000')), findsOneWidget);
    expect(find.text('Pembayaran diterima · KM/2026/12/0005. Sisa Rp 300.000.'), findsOneWidget);
    await reveal(tester, 'debts-loan-detail', find.text('Pembayaran diterima'));
    expect(find.text('Pembayaran diterima'), findsOneWidget, reason: 'Riwayat bertambah.');
    await reveal(tester, 'debts-loan-detail', find.byKey(const Key('debts-loan-delete-blocked')));
    expect(find.textContaining('sudah ada pembayarannya'), findsOneWidget);
    expect(find.byKey(const Key('debts-loan-delete')), findsNothing);

    // Kembali ke daftar, buka pinjaman tanpa pembayaran, hapus.
    await tester.tap(find.byType(BackButton));
    await settle(tester);
    await tapVisible(tester, find.byKey(const Key('debt-loan-8')));
    await settle(tester);
    expect(find.text('Sari Baru'), findsWidgets);
    await tapIn(tester, 'debts-loan-detail', 'debts-loan-delete');
    await settle(tester);
    await tester.tap(find.byKey(const Key('ops-delete-confirm')));
    await settle(tester);
    expect(server.requests.where((request) => request.path == 'ops/debts/loans/8' && request.method == 'DELETE'), hasLength(1));
    expect(find.text('Pinjaman PK/2026/12/0002 dihapus.'), findsOneWidget);
    expect(find.byKey(const Key('debts-loan-delete')), findsNothing, reason: 'Kembali ke daftar.');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('penjualan bayar nanti: pelanggan, baris pemasukan, pajak → POST ops/debts/sales', (tester) async {
    final backend = DebtsServer();
    final server = FakeServer(backend.handle);
    await pumpApp(tester, server: server);
    await openDebts(tester);
    await tapVisible(tester, find.byKey(const Key('debts-add-document')));
    await settle(tester);
    expect(find.text('Pendapatan Jasa'), findsOneWidget, reason: 'Jenis pemasukan bawaan terisi.');

    await tapIn(tester, 'debts-sale-form', 'debts-sale-save');
    await settle(tester);
    expect(find.text('Pilih pelanggan yang belum membayar.'), findsOneWidget);

    await tapIn(tester, 'debts-sale-form', 'debts-sale-customer');
    await settle(tester);
    await tester.tap(find.text('Bu Rina'));
    await settle(tester);
    await reveal(tester, 'debts-sale-form', find.byKey(const Key('debts-sale-desc-0')));
    await tester.enterText(find.byKey(const Key('debts-sale-desc-0')), 'Katering arisan');
    await typeRupiah(tester, 'debts-sale-amount-0', '750000', list: 'debts-sale-form');
    await tapIn(tester, 'debts-sale-form', 'debts-sale-tax');
    await settle(tester);
    await reveal(tester, 'debts-sale-form', find.byKey(const Key('debts-sale-total')));
    expect(find.descendant(of: find.byKey(const Key('debts-sale-total')), matching: find.text('Rp 832.500')), findsOneWidget);

    // Baris kedua lalu dihapus lagi.
    await tapIn(tester, 'debts-sale-form', 'debts-sale-add-line');
    await settle(tester);
    await reveal(tester, 'debts-sale-form', find.byKey(const Key('debts-sale-amount-1')));
    expect(find.byKey(const Key('debts-sale-amount-1')), findsOneWidget);
    await tapIn(tester, 'debts-sale-form', 'debts-sale-remove-1');
    await settle(tester);
    expect(find.byKey(const Key('debts-sale-amount-1')), findsNothing);

    await tapIn(tester, 'debts-sale-form', 'debts-sale-due-30');
    await settle(tester);
    await tapIn(tester, 'debts-sale-form', 'debts-sale-save');
    await settle(tester);
    final now = DateTime.now();
    expect(backend.sales, [
      {
        'customer_id': 9,
        'date': today,
        'due_date': isoDate(DateTime(now.year, now.month, now.day + 30)),
        'lines': [
          {'account_id': 41, 'description': 'Katering arisan', 'amount': '750000'},
        ],
        'has_tax': true,
      },
    ]);
    expect(find.textContaining('Piutang tercatat sebagai invoice INV/2026/12/0042'), findsOneWidget);
    expect(find.byKey(const Key('debts-sale-save')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('penjualan bayar nanti: pelanggan baru ikut disimpan dulu, lalu dipakai id-nya', (tester) async {
    final backend = DebtsServer();
    final server = FakeServer(backend.handle);
    await pumpApp(tester, server: server);
    await openDebts(tester);
    await tapVisible(tester, find.byKey(const Key('debts-add-document')));
    await settle(tester);

    await tester.tap(find.byKey(const Key('debts-sale-customer')));
    await settle(tester);
    await tester.enterText(find.descendant(of: find.byType(BottomSheet), matching: find.byType(TextField)), 'Pak Joko');
    await settle(tester);
    await tester.tap(find.byKey(const Key('choice-new')));
    await settle(tester);
    expect(find.text('Pelanggan baru, ikut disimpan bersama penjualan ini.'), findsOneWidget);
    await typeRupiah(tester, 'debts-sale-amount-0', '50000', list: 'debts-sale-form');
    await tapIn(tester, 'debts-sale-form', 'debts-sale-save');
    await settle(tester);

    expect(backend.customers, hasLength(1));
    expect(backend.customers.single['type'], 'customer');
    expect((backend.customers.single['data'] as Map)['name'], 'Pak Joko');
    final sale = backend.sales.single!;
    expect(sale['customer_id'], 99);
    expect(sale['has_tax'], false);
    expect((sale['lines'] as List).single, {'account_id': 41, 'amount': '50000'});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tablet & HP miring: daftar di samping menu Catatan, form di tengah, galat server tampil di form', (tester) async {
    final backend = DebtsServer();
    final server = FakeServer(backend.handle);
    await pumpApp(tester, server: server, size: const Size(2560, 1600), ratio: 2);
    await openDebts(tester);
    expect(find.byKey(const Key('catatan-sidebar')), findsOneWidget);
    expect(textOf(tester, 'debts-open-balance'), 'Rp 600.000');

    await tester.tap(find.byKey(const Key('debts-direction-payable')));
    await settle(tester);
    await tapVisible(tester, find.byKey(const Key('debts-add-loan')));
    await settle(tester);
    final form = tester.getRect(find.byKey(const Key('debts-loan-party')));
    expect(form.width, lessThanOrEqualTo(640), reason: 'Form tidak melebar penuh di tablet.');
    expect(form.center.dx, closeTo(640, 1), reason: 'Form di tengah layar.');

    await tester.enterText(find.byKey(const Key('debts-loan-party')), 'Tutup Buku');
    await typeRupiah(tester, 'debts-loan-amount', '250000', list: 'debts-loan-form');
    await tapIn(tester, 'debts-loan-form', 'debts-loan-save');
    await settle(tester);
    expect(find.text('Tanggal ini sudah masuk periode tutup buku. Pakai tanggal setelahnya.'), findsOneWidget);
    expect(find.byKey(const Key('debts-loan-error')), findsOneWidget);
    expect(find.byKey(const Key('debts-loan-save')), findsOneWidget, reason: 'Form tetap terbuka untuk diperbaiki.');
    expect(backend.loans, isEmpty);
    await tester.pumpWidget(const SizedBox());

    // HP miring (pendek): daftar dan form tetap bisa digulir tanpa meluap.
    final phone = FakeServer(DebtsServer().handle);
    await pumpApp(tester, server: phone, size: const Size(2340, 1080));
    await openDebts(tester);
    expect(find.byKey(const Key('debts-direction')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('debt-loan-7'), skipOffstage: false));
    await tester.pump();
    await tester.tap(find.byKey(const Key('debt-loan-7')));
    await settle(tester);
    expect(find.byKey(const Key('debts-loan-name')), findsOneWidget);
    await tapIn(tester, 'debts-loan-detail', 'debts-loan-pay');
    await settle(tester);
    expect(find.byKey(const Key('debts-pay-save')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}

/// Server palsu Hutang & Piutang (bentuk jawaban = DebtController).
class DebtsServer {
  final List<Map<String, dynamic>?> loans = [];
  final List<Map<String, dynamic>?> employees = [];
  final List<Map<String, dynamic>?> payments = [];
  final List<Map<String, dynamic>?> sales = [];
  final List<Map<String, dynamic>> customers = [];
  bool paid = false;

  static const can = {'view_documents': true, 'view_loans': true, 'record_loan': true, 'pay_loan': true, 'record_document': true, 'pay_document': true, 'add_employee': true, 'add_customer': true};

  Map<String, dynamic>? handle(RequestOptions options, Map<String, dynamic>? body) {
    final path = options.path;
    final query = options.queryParameters;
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
          'menus': {'pos': true, 'shift': true, 'records': true, 'operations': true, 'debts': true},
          'products': {'items': [], 'ids': [1, 2]},
          'customers': {'items': [], 'ids': [7]},
          'accounts': {'items': [], 'ids': [], 'default_cash_id': null, 'default_transfer_id': null},
          'warehouses': {'items': [], 'ids': []},
          'number_blocks': [],
          'open_shift': null,
        };
      case 'sync/push':
        final items = [for (final item in body?['items'] as List? ?? const []) Map<String, dynamic>.from(item as Map)];
        customers.addAll(items.where((item) => item['type'] == 'customer'));
        return {
          'results': [
            for (final item in items) {'client_uuid': item['client_uuid'], 'type': item['type'], 'status': 'ok', if (item['type'] == 'customer') 'customer_id': 99},
          ],
        };
      case 'ops/options':
        return {'expense_categories': [], 'cash_accounts': [], 'income_accounts': [], 'spending_accounts': [], 'suppliers': [], 'tax': {'name': 'PPN', 'rate': '11.00'}, 'can': <String, bool>{}};
      case 'ops/debts/options':
        return query['direction'] == 'payable'
            ? {
                'direction': 'payable',
                'loan_accounts': [
                  {'id': 51, 'code': '2-1500', 'name': 'Hutang Bank', 'employee': false},
                ],
                'employees': [],
                'cash_accounts': [
                  {'id': 11, 'code': '1-1100', 'name': 'Kas'},
                ],
                'income_accounts': [],
                'default_income_account_id': null,
                'customers': [],
                'tax': {'name': 'PPN', 'rate': '11.00'},
                'can': {...can, 'record_document': false, 'add_employee': false},
              }
            : {
                'direction': 'receivable',
                'loan_accounts': [
                  {'id': 31, 'code': '1-1350', 'name': 'Piutang Karyawan', 'employee': true},
                  {'id': 32, 'code': '1-1360', 'name': 'Piutang Lain-lain', 'employee': false},
                ],
                'employees': ['Budi Santoso'],
                'cash_accounts': [
                  {'id': 11, 'code': '1-1100', 'name': 'Kas'},
                ],
                'income_accounts': [
                  {'id': 41, 'name': 'Pendapatan Jasa', 'group': 'Sering dipakai'},
                  {'id': 42, 'name': 'Pendapatan Lain-lain', 'group': 'Sering dipakai'},
                ],
                'default_income_account_id': 41,
                'customers': [
                  {'id': 9, 'name': 'Bu Rina'},
                ],
                'tax': {'name': 'PPN', 'rate': '11.00'},
                'can': can,
              };
      case 'ops/debts':
        final payable = query['direction'] == 'payable';
        final status = query['status'] ?? 'open';
        final rows = payable
            ? [debtRow('loan', 9, 'Bank Rakyat', 'Hutang Bank', '10000000.00', number: 'PB/2026/12/0001')]
            : [
                debtRow('loan', 7, 'Budi Santoso', 'Piutang Karyawan', paid ? '300000.00' : '500000.00', total: '500000.00', number: 'PK/2026/12/0001'),
                debtRow('loan', 8, 'Sari Baru', 'Piutang Karyawan', '100000.00', number: 'PK/2026/12/0002'),
                debtRow('document', 1366, 'Bu Rina', 'Penjualan', '100000.00', number: 'INV/2026/11/0040', status: 'overdue', due: '2026-11-20'),
              ];
        return {
          'data': status == 'paid' ? [] : rows,
          'next_cursor': null,
          'summary': payable ? {'open_balance': '10000000.00', 'overdue_balance': '0.00', 'open_count': 1} : {'open_balance': '600000.00', 'overdue_balance': '100000.00', 'open_count': 2},
        };
      case 'ops/debts/loans':
        if (body?['party_name'] == 'Tutup Buku') {
          return {'_status': 422, 'message': 'Tanggal ini sudah masuk periode tutup buku. Pakai tanggal setelahnya.', 'code': 'ditolak_pembukuan'};
        }
        loans.add(body);
        return {'_status': 201, 'loan': loanJson(20, body?['party_name']?.toString() ?? '-', body?['amount']?.toString() ?? '0'), 'message': 'Pinjaman PK/2026/12/0003 tercatat'};
      case 'ops/debts/loans/7':
        return {'loan': loanJson(7, 'Budi Santoso', '500000.00', paid: paid ? '200000.00' : '0.00')};
      case 'ops/debts/loans/7/payments':
        payments.add(body);
        paid = true;
        return {'_status': 201, 'loan': loanJson(7, 'Budi Santoso', '500000.00', paid: '200000.00'), 'message': 'Pembayaran diterima · KM/2026/12/0005'};
      case 'ops/debts/loans/8':
        if (options.method == 'DELETE') {
          return {'ok': true, 'message': 'Pinjaman PK/2026/12/0002 dihapus'};
        }
        return {'loan': loanJson(8, 'Sari Baru', '100000.00', number: 'PK/2026/12/0002')};
      case 'ops/debts/sales':
        sales.add(body);
        return {
          '_status': 201,
          'sale': {'id': 1400, 'number': 'INV/2026/12/0042', 'status': 'issued', 'total': '832500.00', 'due_date': body?['due_date']},
          'message': 'Piutang tercatat sebagai invoice INV/2026/12/0042, jatuh tempo 2 Jan 2027.',
        };
      case 'ops/employees':
        employees.add(body);
        return {'_status': 201, 'employee': {'id': 5, 'name': body?['name']}, 'created': true};
      case 'records/sales':
      case 'records/payments':
      case 'records/purchases':
      case 'records/customers':
        return {'data': [], 'next_cursor': null};
    }
    return {'_status': 404, 'message': 'Tidak ditemukan: $path', 'code': 'tidak_ditemukan'};
  }

  static Map<String, dynamic> debtRow(String source, int id, String party, String kind, String balance, {String? total, String? number, String status = 'unpaid', String? due}) => {
        'source': source,
        'id': id,
        'number': number,
        'kind_label': kind,
        'date': '2026-12-01',
        'due_date': due,
        'party_name': party,
        'description': null,
        'total': total ?? balance,
        'balance': balance,
        'status': status,
        'status_label': switch (status) {
          'overdue' => 'Jatuh tempo',
          'partial' => 'Sebagian',
          'paid' => 'Lunas',
          _ => 'Belum lunas',
        },
        'last_paid_on': null,
      };

  static Map<String, dynamic> loanJson(int id, String party, String amount, {String paid = '0.00', String? number}) {
    final hasPayment = paid != '0.00';
    final balance = (double.parse(amount) - double.parse(paid)).toStringAsFixed(2);
    return {
      'id': id,
      'number': number ?? 'PK/2026/12/000$id',
      'direction': 'receivable',
      'party_name': party,
      'party_kind': 'employee',
      'account': {'id': 31, 'code': '1-1350', 'name': 'Piutang Karyawan'},
      'kind_label': 'Piutang Karyawan',
      'date': '2026-12-01',
      'due_date': null,
      'amount': amount,
      'paid': paid,
      'balance': balance,
      'is_opening': false,
      'notes': null,
      'cash_account': {'id': 11, 'name': 'Kas'},
      'disbursement_status': 'posted',
      'created_by': 'Sari',
      'history': [
        {'type': 'disbursement', 'label': 'Uang keluar (dipinjamkan)', 'cash_id': 100 + id, 'number': 'KK/2026/12/000$id', 'date': '2026-12-01', 'status': 'posted', 'principal': amount, 'interest': '0.00'},
        if (hasPayment) {'type': 'payment', 'label': 'Pembayaran diterima', 'cash_id': 205, 'number': 'KM/2026/12/0005', 'date': '2026-12-03', 'status': 'posted', 'principal': paid, 'interest': '0.00'},
      ],
      'can': {
        'pay': double.parse(balance) > 0,
        'delete': true,
        'delete_blocker': hasPayment ? 'Pinjaman PK/2026/12/000$id sudah ada pembayarannya (KM/2026/12/0005). Hapus atau batalkan dulu pembayarannya di Kas & Bank (lihat Riwayat pembayaran), lalu hapus pinjamannya.' : null,
      },
    };
  }
}

/// Gulir daftar form/rincian [list] dari atas sampai [finder] terbangun dan terlihat.
Future<void> reveal(WidgetTester tester, String list, Finder finder) async {
  final scrollable = find.descendant(of: find.byKey(Key(list)), matching: find.byType(Scrollable)).first;
  tester.state<ScrollableState>(scrollable).position.jumpTo(0);
  await tester.pump();
  await tester.scrollUntilVisible(finder, 200, scrollable: scrollable);
  await tester.pump();
}

/// Gulir lalu ketuk (snackbar sebelumnya disingkirkan supaya tidak menutupi tombol).
Future<void> tapIn(WidgetTester tester, String list, String key) async {
  await reveal(tester, list, find.byKey(Key(key)));
  ScaffoldMessenger.maybeOf(tester.element(find.byKey(Key(key))))?.removeCurrentSnackBar();
  await tester.pump();
  await tester.tap(find.byKey(Key(key)));
}

/// Buka bilah samping Catatan (HP tegak: laci dari tombol menu).
Future<void> openSections(WidgetTester tester) async {
  if (find.byKey(const Key('catatan-menu')).evaluate().isNotEmpty) {
    await tester.tap(find.byKey(const Key('catatan-menu')));
    await settle(tester);
  }
}

Future<void> tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
}

/// Pump beberapa frame (tanpa pumpAndSettle karena indikator berputar).
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}
