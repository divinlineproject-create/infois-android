import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infois/app.dart';
import 'package:infois/data/app_storage.dart';
import 'package:infois/data/catalog_api.dart';
import 'package:infois/domain/ai_models.dart';
import 'package:infois/domain/models.dart';
import 'package:infois/services/ai_media.dart';
import 'package:infois/services/file_downloads.dart';
import 'package:infois/state/printer_controller.dart';
import 'package:infois/state/session.dart';
import 'package:infois/state/sync_controller.dart';
import 'package:infois/state/workspace.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';
import 'support/file_fakes.dart';

/// Katalog di HP (1.0.13): daftar dengan filter jenis/kategori, tambah
/// barang dengan kategori baru, satuan, komposisi dalam satuan lain, dan
/// add-on berharga; bagian terkunci paket; ubah + hapus diblokir; kategori.
void main() {
  setUpAll(() async {
    await initializeDateFormatting('id_ID');
    await preloadEscPosProfile();
  });

  test('komposisi: Formula stok dari server; server lama (tanpa kunci) = dihitung', () {
    expect(CatalogMeasure.fromJson({'component_id': 11, 'name': 'Box kardus', 'unit': 'pcs', 'quantity': '1', 'stock_formula': false}, 'component_id').stockFormula, isFalse);
    expect(CatalogMeasure.fromJson({'component_id': 11, 'name': 'Ayam', 'unit': 'potong', 'quantity': '1'}, 'component_id').stockFormula, isTrue);
  });

  const permissions = ['ViewAny:ProductService', 'View:ProductService', 'Create:ProductService', 'Update:ProductService', 'Delete:ProductService'];
  const menus = {'pos': true, 'shift': true, 'records': true, 'catalog': true};
  const owner = TenantSummary(id: 1, name: 'Warung Tes', roleLabel: 'Pemilik', menus: Menus(pos: true, shift: true, records: true, catalog: true), permissions: permissions);

  Future<void> pumpApp(WidgetTester tester, {required _CatalogServer server, AiMediaPicker? picker}) async {
    tester.view.physicalSize = const Size(1080, 2340);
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
      await seedMaster(db, menus: menus);
      return db;
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        storageProvider.overrideWithValue(storage),
        localDbOpenerProvider.overrideWithValue((_) async => local!),
        apiFactoryProvider.overrideWithValue((_, __, ___, ____) => fakeApi(server.fake)),
        connectivityStreamProvider.overrideWithValue(const Stream.empty()),
        printerTransportProvider.overrideWithValue(FakePrinter()),
        filePlatformProvider.overrideWithValue(FakeFilePlatform()),
        if (picker != null) aiMediaPickerProvider.overrideWithValue(picker),
      ],
      child: const InfoisApp(),
    ));
    await settle(tester);
  }

  Future<void> openCatalog(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(NavigationDestination, 'Catatan'));
    await settle(tester);
    expect(find.byKey(const Key('catalog-search')), findsOneWidget, reason: 'Katalog = bagian pertama Catatan untuk hak ini.');
  }

  Future<void> openNewProduct(WidgetTester tester) async {
    await openCatalog(tester);
    await tester.tap(find.byKey(const Key('catalog-add')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('catalog-new-product')));
    await settle(tester);
    expect(find.text('Tambah barang'), findsOneWidget);
  }

  testWidgets('daftar katalog: baris foto/SKU/stok, filter jenis, kategori, dan cari', (tester) async {
    final server = _CatalogServer();
    await pumpApp(tester, server: server);
    expect(server.requests('catalog/products'), isEmpty, reason: 'Belum dibuka: belum memanggil server.');

    await openCatalog(tester);
    expect(server.requests('catalog/products'), hasLength(1));
    expect(find.byKey(const Key('catalog-row-7')), findsOneWidget);
    expect(find.byKey(const Key('catalog-row-11')), findsOneWidget);
    expect(find.text('Roti bakar'), findsOneWidget);
    expect(find.textContaining('BRG-00007'), findsOneWidget);
    expect(find.textContaining('Stok 5 pcs'), findsOneWidget);
    expect(find.text('Rp 15.000'), findsOneWidget);
    expect(find.text('Nonaktif'), findsOneWidget, reason: 'Barang nonaktif ditandai.');

    await tapVisible(tester, find.byKey(const Key('catalog-type-raw_material')));
    await settle(tester);
    final raw = server.requests('catalog/products').last;
    expect(raw.queryParameters['type'], 'raw_material');
    expect(find.byKey(const Key('catalog-row-11')), findsOneWidget);
    expect(find.byKey(const Key('catalog-row-7')), findsNothing);

    await tapVisible(tester, find.byKey(const Key('catalog-category-filter')));
    await settle(tester);
    await tester.tap(find.text('Minuman').last);
    await settle(tester);
    expect(server.requests('catalog/products').last.queryParameters, containsPair('category_id', '3'));
    expect(server.requests('catalog/products').last.queryParameters, containsPair('type', 'raw_material'));

    await tester.enterText(find.byKey(const Key('catalog-search')), 'susu');
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    expect(server.requests('catalog/products').last.queryParameters['q'], 'susu');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tambah barang: kategori baru, satuan, resep 200 ml dari bahan per liter, add-on +Rp, lalu foto AI', (tester) async {
    final server = _CatalogServer();
    await pumpApp(tester, server: server);
    await openNewProduct(tester);
    expect(find.text('Foto bisa ditambahkan setelah disimpan.'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('catalog-name')), 'Kopi susu');
    await tester.tap(find.byKey(const Key('catalog-category')));
    await settle(tester);
    await tester.enterText(find.descendant(of: find.byType(BottomSheet), matching: find.byType(TextField)), 'Kopi');
    await settle(tester);
    await tester.tap(find.byKey(const Key('choice-new')));
    await settle(tester);
    expect(find.text('Kategori baru "Kopi" dibuat saat disimpan.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('catalog-unit-pick')));
    await settle(tester);
    await tester.tap(find.text('gelas').last);
    await settle(tester);
    await tester.enterText(find.descendant(of: find.byKey(const Key('catalog-price')), matching: find.byType(EditableText)), '18000');
    await settle(tester);
    expect(find.text('18.000'), findsOneWidget);

    // Komposisi: 200 ml susu (bahan bersatuan liter).
    await tapVisible(tester, find.byKey(const Key('catalog-section-recipes')));
    await settle(tester);
    await tapVisible(tester, find.byKey(const Key('catalog-add-component')));
    await settle(tester);
    expect(find.text('Bahan baku'), findsWidgets, reason: 'Pilihan bahan dikelompokkan per jenis.');
    await tester.tap(find.text('Susu UHT (liter)'));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('catalog-component-qty-0')), '200');
    await tapVisible(tester, find.byKey(const Key('catalog-component-unit-0')));
    await settle(tester);
    await tester.tap(find.text('ml').last);
    await settle(tester);
    // Formula stok (bawaan dicentang): tidak dicentang = tetap berkurang, tidak membuat menu habis.
    expect(find.text('Formula stok: menentukan stok menu'), findsOneWidget);
    await tapVisible(tester, find.byKey(const Key('catalog-component-formula-0')));
    await settle(tester);
    expect(find.text('Formula stok: tidak dicentang, tetap berkurang tapi tidak membuat menu habis'), findsOneWidget);

    // Add-on/topping dengan harga tambahan.
    await tapVisible(tester, find.byKey(const Key('catalog-section-addons')));
    await settle(tester);
    await tapVisible(tester, find.byKey(const Key('catalog-add-addon')));
    await settle(tester);
    await tester.tap(find.text('Keju parut (porsi)'));
    await settle(tester);
    expect(find.text('gratis'), findsOneWidget, reason: 'Harga tambahan bawaan 0.');
    await tester.enterText(find.descendant(of: find.byKey(const Key('catalog-addon-price-0')), matching: find.byType(EditableText)), '3000');
    await settle(tester);
    expect(find.text('+Rp 3.000'), findsOneWidget);

    await tapVisible(tester, find.byKey(const Key('catalog-save')));
    await settle(tester);

    final body = server.saved.single;
    expect(server.fake.requests.where((request) => request.path == 'catalog/products' && request.method == 'POST'), hasLength(1));
    expect(body['type'], 'product');
    expect(body['name'], 'Kopi susu');
    expect(body['category_name'], 'Kopi');
    expect(body.containsKey('category_id'), isFalse);
    expect(body['unit'], 'gelas');
    expect(body['price'], '18000');
    expect(body['show_in_pos'], isTrue);
    expect(body['is_active'], isTrue);
    expect(body['uses_company_tax'], isTrue);
    expect(body['track_inventory'], isFalse, reason: 'Barang baru dengan resep: stok dihitung dari bahan (seperti web).');
    expect(body['sku'], isNull, reason: 'SKU dibuat server.');
    expect(body['components'], [
      {'component_id': 11, 'quantity': '200.000000', 'unit': 'ml', 'stock_formula': false},
    ]);
    expect(body['addons'], [
      {'addon_id': 12, 'quantity': '1.000000', 'unit': 'porsi', 'price': '3000'},
    ]);
    expect(body['price_tiers'], isEmpty);
    expect(body['units'], isEmpty);

    // Setelah disimpan: form ubah barang baru dengan blok foto.
    expect(server.requests('catalog/products/5'), hasLength(1));
    expect(find.text('Ubah barang'), findsOneWidget);
    expect(find.textContaining('Sekarang Anda bisa menambah foto'), findsOneWidget);
    expect(find.byKey(const Key('catalog-photo-gallery')), findsOneWidget);
    expect(find.byKey(const Key('catalog-photo-camera')), findsOneWidget);
    expect(find.text('Komposisi / resep (1)'), findsOneWidget);
    expect(find.text('+Rp 3.000'), findsOneWidget);

    // Foto AI: gaya + catatan, biaya koin tampil.
    await tapVisible(tester, find.byKey(const Key('catalog-photo-ai')));
    await settle(tester);
    expect(find.text('Koin dipotong hanya bila foto berhasil dibuat.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('catalog-ai-style-table')));
    await tester.enterText(find.byKey(const Key('catalog-ai-notes')), 'gelas bening');
    await tester.tap(find.byKey(const Key('catalog-photo-ai-go')));
    await settle(tester);
    expect(server.aiBodies.single, {'style': 'table', 'notes': 'gelas bening'});
    expect(find.text('Foto AI dipasang'), findsOneWidget);
    expect(find.byKey(const Key('catalog-photo-remove')), findsOneWidget, reason: 'Sudah ada foto: bisa dihapus.');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('foto dari galeri diunggah sebagai multipart "photo"', (tester) async {
    final server = _CatalogServer();
    final picker = _FakePicker();
    await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('katalog-foto');
      picker.file = File('${directory.path}/roti.jpg')..writeAsBytesSync(List<int>.filled(64, 7));
    });
    addTearDown(() => picker.file?.parent.deleteSync(recursive: true));
    await pumpApp(tester, server: server, picker: picker);
    await openCatalog(tester);
    await tester.tap(find.byKey(const Key('catalog-row-7')));
    await settle(tester);

    await tester.tap(find.byKey(const Key('catalog-photo-gallery')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await settle(tester);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await settle(tester);
    expect(picker.camera, [false]);
    final upload = server.fake.requests.where((request) => request.path == 'catalog/products/7/photo' && request.method == 'POST').single;
    expect(upload.data, isA<FormData>());
    expect((upload.data as FormData).files.single.key, 'photo');
    expect((upload.data as FormData).files.single.value.filename, 'roti.jpg');
    expect(find.text('Foto disimpan'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('bagian yang dikunci paket tampil bergembok dan tidak dikirim', (tester) async {
    final server = _CatalogServer(locked: {
      'recipes': {'label': 'Komposisi / resep', 'message': 'Komposisi / resep tidak tersedia pada paket ini. Tersedia di paket Pro.'},
      'ai_product_photos': {'label': 'Foto barang AI', 'message': 'Foto barang AI tidak tersedia pada paket ini.'},
    });
    await pumpApp(tester, server: server);
    await openNewProduct(tester);
    await tester.enterText(find.byKey(const Key('catalog-name')), 'Gula aren');
    await tester.enterText(find.descendant(of: find.byKey(const Key('catalog-price')), matching: find.byType(EditableText)), '5000');
    await hideKeyboard(tester);

    await tester.ensureVisible(find.byKey(const Key('catalog-locked-recipes')));
    await settle(tester);
    expect(find.text('Fitur tidak tersedia pada paket ini. Tersedia di paket Pro.'), findsOneWidget);
    expect(find.byKey(const Key('catalog-section-recipes')), findsNothing);
    expect(find.byKey(const Key('catalog-add-component')), findsNothing);
    expect(find.byKey(const Key('catalog-section-addons')), findsOneWidget, reason: 'Add-on tidak dikunci.');
    await tapVisible(tester, find.byKey(const Key('catalog-locked-recipes')));
    await settle(tester);
    expect(find.byKey(const Key('locked-feature-dialog')), findsOneWidget);
    await tester.tap(find.text('Tutup'));
    await settle(tester);

    await tapVisible(tester, find.byKey(const Key('catalog-save')));
    await settle(tester);
    expect(server.saved.single.containsKey('components'), isFalse, reason: 'Bagian terkunci tidak dikirim: data lama tetap.');
    expect(server.saved.single.containsKey('addons'), isTrue);

    // Form ubah: foto AI juga bergembok.
    await tester.ensureVisible(find.byKey(const Key('catalog-locked-ai_product_photos')));
    expect(find.byKey(const Key('catalog-photo-ai')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('ubah barang: isian terisi, simpan mengirim semua bagian; hapus diblokir karena sudah dipakai', (tester) async {
    final server = _CatalogServer();
    await pumpApp(tester, server: server);
    await openCatalog(tester);
    await tester.tap(find.byKey(const Key('catalog-row-7')));
    await settle(tester);

    expect(server.requests('catalog/products/7'), hasLength(1));
    expect(find.text('Ubah barang'), findsOneWidget);
    expect(find.text('Jenis tidak bisa diganti karena barang ini sudah punya mutasi stok.'), findsOneWidget);
    expect(find.text('15.000'), findsOneWidget);
    expect(find.textContaining('Stok sekarang 5 pcs'), findsOneWidget);
    expect(find.text('Satuan lain (1)'), findsOneWidget);
    expect(find.text('Harga bertingkat (1)'), findsOneWidget);
    expect(find.text('Add-on/Topping (1)'), findsOneWidget);
    expect(find.text('+Rp 2.000'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('catalog-delete-blocker')));
    expect(find.textContaining('sudah dipakai di penjualan'), findsOneWidget);
    expect(find.byKey(const Key('catalog-delete')), findsNothing);

    await tester.enterText(find.byKey(const Key('catalog-name')), 'Roti bakar cokelat');
    await hideKeyboard(tester);
    await tapVisible(tester, find.byKey(const Key('catalog-active')));
    await settle(tester);
    final listCalls = server.requests('catalog/products').length;
    await tapVisible(tester, find.byKey(const Key('catalog-save')));
    await settle(tester);

    final put = server.fake.requests.where((request) => request.path == 'catalog/products/7' && request.method == 'PUT').single;
    expect(put.method, 'PUT');
    final body = server.saved.single;
    expect(body['name'], 'Roti bakar cokelat');
    expect(body['is_active'], isFalse);
    expect(body['category_id'], 3);
    expect(body['price'], '15000');
    expect(body['units'], [
      {'name': 'lusin', 'factor': '12.000000', 'price': '150000'},
    ]);
    expect(body['price_tiers'], [
      {'customer_level_id': 1, 'min_quantity': '10.000000', 'price': '14000'},
    ]);
    expect(body['addons'], [
      {'addon_id': 12, 'quantity': '1.000000', 'unit': 'porsi', 'price': '2000'},
    ]);
    expect(body['components'], isEmpty);
    expect(find.text('Roti bakar cokelat disimpan'), findsOneWidget);
    expect(find.byKey(const Key('catalog-search')), findsOneWidget, reason: 'Kembali ke daftar.');
    expect(server.requests('catalog/products').length, greaterThan(listCalls), reason: 'Daftar dimuat ulang setelah disimpan.');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('hapus barang yang belum dipakai', (tester) async {
    final server = _CatalogServer();
    await pumpApp(tester, server: server);
    await openCatalog(tester);
    await tester.tap(find.byKey(const Key('catalog-row-11')));
    await settle(tester);
    expect(find.text('Ubah bahan baku'), findsOneWidget);
    expect(find.byKey(const Key('catalog-price')), findsNothing, reason: 'Bahan baku yang tidak dijual: tanpa harga jual.');

    await tapVisible(tester, find.byKey(const Key('catalog-delete')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('catalog-delete-confirm')));
    await settle(tester);
    expect(server.fake.requests.where((request) => request.path == 'catalog/products/11' && request.method == 'DELETE'), hasLength(1));
    expect(find.text('Susu UHT dihapus dari katalog'), findsOneWidget);
    expect(find.byKey(const Key('catalog-search')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('kategori: tambah (nama kembar ditolak), ganti nama, hapus', (tester) async {
    final server = _CatalogServer();
    await pumpApp(tester, server: server);
    await openCatalog(tester);
    await tester.tap(find.byKey(const Key('catalog-categories')));
    await settle(tester);

    expect(find.text('Kategori barang'), findsOneWidget);
    expect(find.text('Minuman'), findsOneWidget);
    expect(find.text('2 barang'), findsOneWidget);

    await tester.tap(find.byKey(const Key('category-add')));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('category-name')), 'Minuman');
    await tester.tap(find.byKey(const Key('category-save')));
    await settle(tester);
    expect(find.text('Kategori dengan nama ini sudah ada.'), findsOneWidget, reason: 'Dialog tetap terbuka dengan pesan server.');
    await tester.enterText(find.byKey(const Key('category-name')), 'Perlengkapan');
    await tester.tap(find.byKey(const Key('category-save')));
    await settle(tester);
    expect(server.categoryBodies, [
      {'name': 'Minuman'},
      {'name': 'Perlengkapan'},
    ]);
    expect(find.byKey(const Key('category-name')), findsNothing);
    expect(find.text('Perlengkapan'), findsOneWidget, reason: 'Daftar dimuat ulang.');

    await tester.tap(find.byKey(const Key('category-edit-3')));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('category-name')), 'Minuman dingin');
    await tester.tap(find.byKey(const Key('category-save')));
    await settle(tester);
    final rename = server.fake.requests.where((request) => request.path == 'catalog/categories/3' && request.method == 'PUT').single;
    expect(rename.data, {'name': 'Minuman dingin'});
    expect(find.text('Minuman dingin'), findsOneWidget);

    await tester.tap(find.byKey(const Key('category-delete-4')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('category-delete-confirm')));
    await settle(tester);
    expect(server.fake.requests.where((request) => request.path == 'catalog/categories/4' && request.method == 'DELETE'), hasLength(1));
    expect(find.text('Perlengkapan'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('pilih banyak: tekan lama, centang, pilih semua, pindah ke Tanpa kategori atau kategori baru', (tester) async {
    final server = _CatalogServer();
    await pumpApp(tester, server: server);
    await openCatalog(tester);
    expect(find.byKey(const Key('catalog-selection')), findsNothing);

    await tester.longPress(find.byKey(const Key('catalog-row-7')));
    await settle(tester);
    expect(find.text('1 barang dipilih'), findsOneWidget);
    expect(find.byKey(const Key('catalog-selection-duplicate')), findsOneWidget, reason: 'Satu barang: bisa diduplikat.');
    await tester.tap(find.byKey(const Key('catalog-check-11')));
    await settle(tester);
    expect(find.text('2 barang dipilih'), findsOneWidget);
    expect(find.byKey(const Key('catalog-selection-duplicate')), findsNothing);
    await tester.tap(find.byKey(const Key('catalog-row-11')));
    await settle(tester);
    expect(find.text('1 barang dipilih'), findsOneWidget, reason: 'Saat memilih, ketuk baris = pilih / lepas (form tidak dibuka).');
    expect(find.text('Ubah bahan baku'), findsNothing);

    await tester.tap(find.byKey(const Key('catalog-select-all')));
    await settle(tester);
    expect(find.text('3 barang dipilih'), findsOneWidget);
    await tester.tap(find.byKey(const Key('catalog-select-all')));
    await settle(tester);
    expect(find.byKey(const Key('catalog-selection')), findsNothing, reason: 'Semua sudah terpilih: Pilih semua melepas semuanya.');

    await tester.longPress(find.byKey(const Key('catalog-row-7')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('catalog-select-all')));
    await settle(tester);
    final listCalls = server.requests('catalog/products').length;
    await tester.tap(find.byKey(const Key('catalog-move-category')));
    await settle(tester);
    expect(find.widgetWithText(TextField, 'Cari kategori'), findsOneWidget);
    await tester.tap(find.text('Tanpa kategori').last);
    await settle(tester);
    expect(server.moveBodies.single, {
      'ids': [7, 11, 8],
      'category_id': null,
    });
    expect(find.text('3 barang dipindah ke Tanpa kategori'), findsOneWidget, reason: 'Pesan server tampil.');
    expect(find.byKey(const Key('catalog-selection')), findsNothing);
    expect(server.requests('catalog/products').length, greaterThan(listCalls), reason: 'Daftar dimuat ulang.');

    // Kategori baru dibuat dulu, lalu barang dipindah ke sana.
    await tester.longPress(find.byKey(const Key('catalog-row-7')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('catalog-move-category')));
    await settle(tester);
    await tester.enterText(find.descendant(of: find.byType(BottomSheet), matching: find.byType(TextField)), 'Roti');
    await settle(tester);
    await tester.tap(find.byKey(const Key('choice-new')));
    await settle(tester);
    expect(server.categoryBodies.single, {'name': 'Roti'});
    expect(server.moveBodies.last, {
      'ids': [7],
      'category_id': 4,
    });
    expect(find.text('1 barang dipindah ke Roti'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('duplikat dari form: nama "(salinan)", lalu form salinannya terbuka', (tester) async {
    final server = _CatalogServer();
    await pumpApp(tester, server: server);
    await openCatalog(tester);
    await tester.tap(find.byKey(const Key('catalog-row-7')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('catalog-more')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('catalog-duplicate')));
    await settle(tester);
    final field = tester.widget<TextField>(find.byKey(const Key('catalog-duplicate-name')));
    expect(field.controller!.text, 'Roti bakar (salinan)');
    expect(find.textContaining('Stok mulai dari 0'), findsOneWidget);
    await tester.tap(find.byKey(const Key('catalog-duplicate-save')));
    await settle(tester);

    expect(server.duplicateBodies.single, {'name': 'Roti bakar (salinan)'});
    expect(find.text('Roti bakar (salinan) ditambahkan ke katalog'), findsOneWidget);
    expect(server.requests('catalog/products/20'), hasLength(1), reason: 'Form ubah salinannya dibuka.');
    expect(find.text('Ubah barang'), findsOneWidget);
    expect(tester.widget<TextFormField>(find.byKey(const Key('catalog-name'))).controller!.text, 'Roti bakar (salinan)');
    await tester.tap(find.byType(BackButton));
    await settle(tester);
    expect(find.byKey(const Key('catalog-search')), findsOneWidget, reason: 'Form asli diganti: kembali langsung ke daftar.');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('paket / bundling: Kelola stok mati & terkunci, isi wajib, terkirim is_bundle', (tester) async {
    final server = _CatalogServer();
    await pumpApp(tester, server: server);
    await openNewProduct(tester);
    await tester.enterText(find.byKey(const Key('catalog-name')), 'Paket Hemat');
    await tester.enterText(find.descendant(of: find.byKey(const Key('catalog-price')), matching: find.byType(EditableText)), '25000');
    await hideKeyboard(tester);

    await tapVisible(tester, find.byKey(const Key('catalog-section-recipes')));
    await settle(tester);
    await tapVisible(tester, find.byKey(const Key('catalog-bundle')));
    await settle(tester);
    expect(find.text('Isi paket'), findsOneWidget, reason: 'Judul bagian jadi Isi paket.');
    expect(find.byKey(const Key('catalog-bundle-empty')), findsOneWidget);
    expect(find.text('Tambah isi paket'), findsOneWidget);
    final track = tester.widget<SwitchListTile>(find.byKey(const Key('catalog-track')));
    expect((track.value, track.onChanged), (false, null), reason: 'Paket tidak punya stok sendiri.');

    await tapVisible(tester, find.byKey(const Key('catalog-save')));
    await settle(tester);
    expect(server.saved, isEmpty, reason: 'Paket tanpa isi tidak dikirim.');
    expect(find.byKey(const Key('catalog-error')), findsOneWidget);

    await tapVisible(tester, find.byKey(const Key('catalog-add-component')));
    await settle(tester);
    await tester.tap(find.text('Keju parut (porsi)'));
    await settle(tester);
    expect(find.byKey(const Key('catalog-bundle-empty')), findsNothing);
    await tester.enterText(find.byKey(const Key('catalog-component-qty-0')), '2');
    await hideKeyboard(tester);
    await tapVisible(tester, find.byKey(const Key('catalog-save')));
    await settle(tester);
    final body = server.saved.single;
    expect(body['is_bundle'], isTrue);
    expect(body['track_inventory'], isFalse);
    expect([for (final component in body['components'] as List) '${(component as Map)['component_id']}:${component['quantity']}'], ['12:2.000000']);
    await tester.pumpWidget(const SizedBox());
  });
}

/// Pemilih foto palsu: mengembalikan [file] tanpa kamera/galeri.
class _FakePicker implements AiMediaPicker {
  File? file;
  final List<bool> camera = [];

  @override
  Future<AiDraftAttachment?> pickImage({required bool camera}) async {
    this.camera.add(camera);
    final picked = file;
    return picked == null ? null : AiDraftAttachment(path: picked.path, name: 'roti.jpg', size: 64, kind: 'image');
  }

  @override
  Future<List<AiDraftAttachment>> pickFiles() async => const [];
}

/// Server palsu Katalog (API.md › Katalog) + ping/sinkron minimal.
class _CatalogServer {
  _CatalogServer({this.locked = const {}}) {
    fake = FakeServer(_handle);
  }

  final Map<String, dynamic> locked;
  late final FakeServer fake;
  final List<Map<String, dynamic>> saved = [];
  final List<Map<String, dynamic>?> aiBodies = [];
  final List<Map<String, dynamic>?> categoryBodies = [];
  final List<Map<String, dynamic>?> moveBodies = [];
  final List<Map<String, dynamic>?> duplicateBodies = [];
  final Map<int, String> categories = {3: 'Minuman'};
  bool photo = false;

  List<RequestOptions> requests(String path) => fake.requests.where((request) => request.path == path && request.method == 'GET').toList();

  static Map<String, dynamic> row(int id, String name, {String type = 'product', String unit = 'pcs', String price = '15000.00', String? stock, bool active = true, bool showInPos = true, int? categoryId, String? category, bool hasPhoto = false, int addons = 0}) => {
        'id': id,
        'name': name,
        'sku': '${type == 'raw_material' ? 'BHN' : 'BRG'}-${id.toString().padLeft(5, '0')}',
        'type': type,
        'kind_label': type == 'raw_material' ? 'Bahan baku' : (type == 'service' ? 'Jasa' : 'Barang'),
        'category': categoryId == null ? null : {'id': categoryId, 'name': category},
        'unit': unit,
        'price': price,
        'stock': stock,
        'is_active': active,
        'show_in_pos': showInPos,
        'has_composition': false,
        'addons_count': addons,
        'has_photo': hasPhoto,
        'photo_url': hasPhoto ? 'http://tes/api/v1/products/$id/photo' : null,
        'photo_thumb_url': null,
        'photo_version': hasPhoto ? 'v$id' : null,
        'updated_at': '2026-12-03T10:00:00+07:00',
      };

  static Map<String, dynamic> detail(Map<String, dynamic> row, {Map<String, dynamic> extra = const {}, Map<String, dynamic> can = const {}}) => {
        ...row,
        'category_id': (row['category'] as Map?)?['id'],
        'barcode': null,
        'uses_company_tax': true,
        'tax_rate': '11.00',
        'cost_price': null,
        'track_inventory': row['stock'] != null,
        'minimum_stock': null,
        'description': null,
        'recipe_stock': null,
        'type_locked': false,
        'track_inventory_locked': row['type'] == 'raw_material',
        'units': [],
        'price_tiers': [],
        'components': [],
        'addons': [],
        ...extra,
        'can': {'update': true, 'delete': true, 'delete_blocker': null, 'ai_photo': true, ...can},
      };

  Map<String, dynamic> get _roti => row(7, 'Roti bakar', stock: '5.000000', categoryId: 3, category: 'Minuman', addons: 1, hasPhoto: photo);

  Map<String, dynamic> get _rotiDetail => detail(_roti, extra: {
        'type_locked': true,
        'track_inventory_locked': true,
        'units': [
          {'name': 'lusin', 'factor': '12.000000', 'price': '150000.00', 'purchase_price': null},
        ],
        'price_tiers': [
          {'unit': null, 'customer_level_id': 1, 'level': 'Reseller', 'min_quantity': '10.000000', 'price': '14000.00'},
        ],
        'addons': [
          {'addon_id': 12, 'name': 'Keju parut', 'base_unit': 'porsi', 'unit': 'porsi', 'unit_factor': '1.000000', 'quantity': '1.000000', 'price': '2000.00'},
        ],
      }, can: {
        'delete_blocker': 'Barang ini sudah dipakai di penjualan, jadi tidak bisa dihapus. Nonaktifkan saja supaya tidak muncul lagi.',
      });

  /// Salinan Roti bakar: stok 0, SKU baru.
  Map<String, dynamic> _copy(String name) => detail(row(20, name, stock: '0.000000', categoryId: 3, category: 'Minuman'));

  Map<String, dynamic> get _susu => row(11, 'Susu UHT', type: 'raw_material', unit: 'liter', price: '0.00', stock: '0.000000', showInPos: false);

  Map<String, dynamic> get _kopi => detail(row(5, 'Kopi susu', unit: 'gelas', price: '18000.00', categoryId: 9, category: 'Kopi', addons: 1, hasPhoto: photo), extra: {
        'components': [
          {'component_id': 11, 'name': 'Susu UHT', 'base_unit': 'liter', 'unit': 'ml', 'unit_factor': '0.001000', 'quantity': '200.000000'},
        ],
        'addons': [
          {'addon_id': 12, 'name': 'Keju parut', 'base_unit': 'porsi', 'unit': 'porsi', 'unit_factor': '1.000000', 'quantity': '1.000000', 'price': '3000.00'},
        ],
      });

  Map<String, dynamic> get _options => {
        'types': [
          {'value': 'product', 'label': 'Barang', 'goods': true, 'show_in_pos': true},
          {'value': 'service', 'label': 'Jasa', 'goods': false, 'show_in_pos': true},
          {'value': 'raw_material', 'label': 'Bahan baku', 'goods': true, 'show_in_pos': false},
        ],
        'categories': [for (final entry in categories.entries) {'id': entry.key, 'name': entry.value, 'sort': entry.key, 'products_count': entry.key == 3 ? 2 : 0}],
        'units': ['gelas', 'liter', 'pcs', 'porsi', 'kg'],
        'customer_levels': [
          {'id': 1, 'name': 'Reseller'},
        ],
        'pickable': [
          {'id': 12, 'name': 'Keju parut', 'sku': 'BRG-00012', 'type': 'product', 'goods': true, 'unit': 'porsi', 'price': '0.00', 'units': [{'name': 'porsi', 'factor': '1.000000'}]},
          {'id': 13, 'name': 'Antar ke rumah', 'sku': 'JSA-00013', 'type': 'service', 'goods': false, 'unit': 'kali', 'price': '10000.00', 'units': [{'name': 'kali', 'factor': '1.000000'}]},
          {'id': 11, 'name': 'Susu UHT', 'sku': 'BHN-00011', 'type': 'raw_material', 'goods': true, 'unit': 'liter', 'price': '0.00', 'units': [{'name': 'liter', 'factor': '1.000000'}, {'name': 'ml', 'factor': '0.001000'}]},
        ],
        'tax': {'name': 'PPN', 'rate': '11.00'},
        'locked': locked,
        'ai_photo': {
          'available': true,
          'coins': '15',
          'styles': [
            {'value': 'studio', 'label': 'Latar putih bersih (katalog)'},
            {'value': 'table', 'label': 'Disajikan di meja'},
          ],
        },
        'can': {'create': true, 'update': true, 'delete': true, 'manage_categories': true},
      };

  Map<String, dynamic>? _handle(RequestOptions options, Map<String, dynamic>? body) {
    final path = options.path;
    final method = options.method;
    final query = options.queryParameters;
    switch ((method, path)) {
      case ('GET', 'ping'):
        return {'ok': true, 'min_app_version': '1.0.0'};
      case ('GET', 'sync/pull'):
        return {
          'cursor': 'c1',
          'full': true,
          'tenant': {'id': 1, 'name': 'Warung Tes', 'prices_include_tax': false, 'sales_tax_name': 'PPN', 'sales_tax_rate': '11.00'},
          'receipt': {'width': 58, 'company': {'name': 'Warung Tes'}},
          'device': {'id': 3, 'code': 'K1', 'name': 'HP Tes'},
          'menus': {'pos': true, 'shift': true, 'records': true, 'catalog': true},
          'products': {'items': [], 'ids': [1, 2]},
          'customers': {'items': [], 'ids': [7]},
          'accounts': {'items': [], 'ids': [], 'default_cash_id': null, 'default_transfer_id': null},
          'warehouses': {'items': [], 'ids': []},
          'number_blocks': [],
          'open_shift': null,
        };
      case ('POST', 'sync/push'):
        return {'results': []};
      case ('GET', 'catalog/options'):
        return _options;
      case ('GET', 'catalog/products'):
        final rows = [_roti, _susu, row(8, 'Teh botol lama', price: '6000.00', active: false)];
        final type = query['type'];
        final q = query['q']?.toString().toLowerCase();
        return {
          'data': [
            for (final item in rows)
              if ((type == null || item['type'] == type) && (q == null || item['name'].toString().toLowerCase().contains(q))) item,
          ],
          'next_cursor': null,
        };
      case ('POST', 'catalog/products'):
        saved.add(body!);
        return {'_status': 201, 'product': body['name'] == 'Kopi susu' ? _kopi : detail(row(5, body['name'].toString())), 'message': '${body['name']} ditambahkan ke katalog'};
      case ('GET', 'catalog/products/5'):
        return {'product': _kopi};
      case ('GET', 'catalog/products/7'):
        return {'product': _rotiDetail};
      case ('PUT', 'catalog/products/7'):
        saved.add(body!);
        return {'product': _rotiDetail, 'message': '${body['name']} disimpan'};
      case ('GET', 'catalog/products/11'):
        return {'product': detail(_susu)};
      case ('POST', 'catalog/products/bulk-category'):
        moveBodies.add(body);
        final ids = (body?['ids'] as List?) ?? const [];
        final target = body?['category_id'] == null ? null : {'id': body!['category_id'], 'name': categories[body['category_id']]};
        return {'ok': true, 'count': ids.length, 'category': target, 'message': '${ids.length} barang dipindah ke ${target?['name'] ?? 'Tanpa kategori'}'};
      case ('POST', 'catalog/products/7/duplicate'):
        duplicateBodies.add(body);
        final name = body?['name']?.toString() ?? 'Roti bakar (salinan)';
        return {'_status': 201, 'product': _copy(name), 'message': '$name ditambahkan ke katalog'};
      case ('GET', 'catalog/products/20'):
        return {'product': _copy(duplicateBodies.lastOrNull?['name']?.toString() ?? 'Roti bakar (salinan)')};
      case ('DELETE', 'catalog/products/11'):
        return {'ok': true, 'message': 'Susu UHT dihapus dari katalog'};
      case ('POST', 'catalog/products/5/photo/ai'):
        aiBodies.add(body);
        photo = true;
        return {'product': row(5, 'Kopi susu', unit: 'gelas', price: '18000.00', hasPhoto: true), 'message': 'Foto AI dipasang'};
      case ('POST', 'catalog/products/7/photo'):
        photo = true;
        return {'product': _roti, 'message': 'Foto disimpan'};
      case ('GET', 'catalog/categories'):
        return {
          'data': [for (final entry in categories.entries) {'id': entry.key, 'name': entry.value, 'sort': entry.key, 'products_count': entry.key == 3 ? 2 : 0}],
        };
      case ('POST', 'catalog/categories'):
        categoryBodies.add(body);
        final name = body?['name']?.toString() ?? '';
        if (categories.values.any((existing) => existing.toLowerCase() == name.toLowerCase())) {
          return {
            '_status': 422,
            'message': 'Kategori dengan nama ini sudah ada.',
            'errors': {
              'name': ['Kategori dengan nama ini sudah ada.'],
            },
          };
        }
        categories[4] = name;
        return {'_status': 201, 'category': {'id': 4, 'name': name, 'sort': 4, 'products_count': 0}, 'message': 'Kategori $name ditambahkan'};
      case ('PUT', 'catalog/categories/3'):
        categories[3] = body?['name']?.toString() ?? '';
        return {'category': {'id': 3, 'name': categories[3], 'sort': 3, 'products_count': 2}, 'message': 'Kategori disimpan'};
      case ('DELETE', 'catalog/categories/4'):
        final name = categories.remove(4);
        return {'ok': true, 'message': 'Kategori $name dihapus; barangnya menjadi tanpa kategori'};
    }
    if (path.startsWith('products/')) {
      return {'_status': 404, 'message': 'Foto tidak ada', 'code': 'tidak_ditemukan'};
    }
    return {'_status': 404, 'message': 'Tidak ditemukan: $method $path', 'code': 'tidak_ditemukan'};
  }
}

/// Tutup keyboard: isian yang fokus tidak menggulir layar kembali ke dirinya.
Future<void> hideKeyboard(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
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
