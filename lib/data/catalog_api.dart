import 'dart:io';

import 'package:dio/dio.dart';

import '../core/money.dart';
import '../domain/models.dart' show LockedFeature, Product;
import '../domain/record_models.dart' show RecordPage;
import 'ai_api.dart' show AiApi;
import 'api_client.dart';
import 'ops_api.dart' show OpsChoice;

/// Jenis katalog: `product` (Barang) · `raw_material` (Bahan baku) ·
/// `service` (Jasa). [goods] = punya stok & satuan lain (bukan jasa).
class CatalogType {
  const CatalogType({required this.value, required this.label, this.goods = true, this.showInPos = true});

  factory CatalogType.fromJson(Map<String, dynamic> json) => CatalogType(
        value: json['value']?.toString() ?? 'product',
        label: json['label']?.toString() ?? 'Barang',
        goods: json['goods'] != false,
        showInPos: json['show_in_pos'] != false,
      );

  final String value;
  final String label;
  final bool goods;

  /// Bawaan "Tampil di kasir" untuk barang baru jenis ini.
  final bool showInPos;

  /// Urutan tetap di aplikasi (server lama tanpa `types`).
  static const defaults = [
    CatalogType(value: 'product', label: 'Barang'),
    CatalogType(value: 'raw_material', label: 'Bahan baku', showInPos: false),
    CatalogType(value: 'service', label: 'Jasa', goods: false),
  ];

  static String labelOf(String type) => defaults.firstWhere((item) => item.value == type, orElse: () => defaults.first).label;
}

class CatalogCategory {
  const CatalogCategory({required this.id, required this.name, this.sort = 0, this.productsCount = 0});

  factory CatalogCategory.fromJson(Map<String, dynamic> json) => CatalogCategory(
        id: (json['id'] as num).toInt(),
        name: json['name']?.toString() ?? '-',
        sort: (json['sort'] as num?)?.toInt() ?? 0,
        productsCount: (json['products_count'] as num?)?.toInt() ?? 0,
      );

  final int id;
  final String name;
  final int sort;
  final int productsCount;
}

/// Satuan takaran bahan/add-on: satuan dasar (isi 1), satuan lain, atau
/// satuan baku sedimensi (mis. ml untuk bahan bersatuan liter).
class CatalogUnitOption {
  const CatalogUnitOption({required this.name, this.factor = '1.000000'});

  factory CatalogUnitOption.fromJson(Map<String, dynamic> json) => CatalogUnitOption(name: json['name']?.toString() ?? 'unit', factor: Money.normalize(json['factor'], 6));

  final String name;
  final String factor;
}

/// Barang aktif yang bisa dipilih sebagai bahan komposisi atau add-on.
class CatalogPickable {
  const CatalogPickable({required this.id, required this.name, required this.type, required this.unit, this.sku, this.goods = true, this.price = '0.00', this.units = const []});

  factory CatalogPickable.fromJson(Map<String, dynamic> json) {
    final unit = json['unit']?.toString() ?? 'unit';
    final units = [for (final item in json['units'] as List? ?? const []) if (item is Map) CatalogUnitOption.fromJson(Map<String, dynamic>.from(item))];
    return CatalogPickable(
      id: (json['id'] as num).toInt(),
      name: json['name']?.toString() ?? '-',
      sku: json['sku']?.toString(),
      type: json['type']?.toString() ?? 'product',
      goods: json['goods'] != false,
      unit: unit,
      price: Money.normalize(json['price']),
      units: units.isEmpty ? [CatalogUnitOption(name: unit)] : units,
    );
  }

  final int id;
  final String name;
  final String? sku;
  final String type;
  final bool goods;
  final String unit;
  final String price;

  /// Satuan takaran; yang pertama = satuan dasar.
  final List<CatalogUnitOption> units;
}

/// Foto barang dibuat AI: tersedia, biaya koin (teks server, mis. "15" /
/// "1,5"), dan pilihan gaya.
class CatalogAiPhoto {
  const CatalogAiPhoto({this.available = false, this.coins = '0', this.styles = const []});

  factory CatalogAiPhoto.fromJson(Map<String, dynamic> json) => CatalogAiPhoto(
        available: json['available'] == true,
        coins: json['coins']?.toString() ?? '0',
        styles: [
          for (final item in json['styles'] as List? ?? const [])
            if (item is Map) (item['value']?.toString() ?? 'studio', item['label']?.toString() ?? '-'),
        ],
      );

  final bool available;
  final String coins;
  final List<(String, String)> styles;

  /// "1.250,5" → 1250.5 (untuk ikon koin).
  num get coinAmount => num.tryParse(coins.replaceAll(RegExp(r'[^0-9,]'), '').replaceAll(',', '.')) ?? 0;
}

/// Pilihan form katalog + fitur dikunci paket + hak (`GET catalog/options`).
class CatalogOptions {
  const CatalogOptions({
    this.types = CatalogType.defaults,
    this.categories = const [],
    this.units = const [],
    this.customerLevels = const [],
    this.pickable = const [],
    this.taxName = 'PPN',
    this.taxRate = '0',
    this.locked = const {},
    this.aiPhoto = const CatalogAiPhoto(),
    this.can = const {},
  });

  factory CatalogOptions.fromJson(Map<String, dynamic> json) {
    final tax = json['tax'] is Map ? Map<String, dynamic>.from(json['tax'] as Map) : const <String, dynamic>{};
    // Urutan tetap Barang · Bahan baku · Jasa (server mengirim urutan enum).
    int order(CatalogType type) => switch (CatalogType.defaults.indexWhere((item) => item.value == type.value)) { -1 => 99, final index => index };
    final types = [for (final item in json['types'] as List? ?? const []) if (item is Map) CatalogType.fromJson(Map<String, dynamic>.from(item))]..sort((a, b) => order(a).compareTo(order(b)));
    return CatalogOptions(
      types: types.isEmpty ? CatalogType.defaults : types,
      categories: [for (final item in json['categories'] as List? ?? const []) if (item is Map) CatalogCategory.fromJson(Map<String, dynamic>.from(item))],
      units: [for (final item in json['units'] as List? ?? const []) if (item != null && item.toString().trim().isNotEmpty) item.toString()],
      customerLevels: [for (final item in json['customer_levels'] as List? ?? const []) if (item is Map) OpsChoice.fromJson(Map<String, dynamic>.from(item))],
      pickable: [for (final item in json['pickable'] as List? ?? const []) if (item is Map) CatalogPickable.fromJson(Map<String, dynamic>.from(item))],
      taxName: tax['name']?.toString() ?? 'PPN',
      taxRate: tax['rate']?.toString() ?? '0',
      // PHP mengirim {} (atau [] dari server lama) bila tidak ada yang dikunci.
      locked: {
        if (json['locked'] is Map)
          for (final entry in (json['locked'] as Map).entries)
            if (entry.value is Map) entry.key.toString(): LockedFeature.fromJson(Map<String, dynamic>.from(entry.value as Map)),
      },
      aiPhoto: json['ai_photo'] is Map ? CatalogAiPhoto.fromJson(Map<String, dynamic>.from(json['ai_photo'] as Map)) : const CatalogAiPhoto(),
      can: {for (final entry in (json['can'] as Map? ?? const {}).entries) entry.key.toString(): entry.value == true},
    );
  }

  final List<CatalogType> types;
  final List<CatalogCategory> categories;
  final List<String> units;
  final List<OpsChoice> customerLevels;
  final List<CatalogPickable> pickable;
  final String taxName;
  final String taxRate;

  /// Fitur yang dikunci paket: `price_tiers`, `recipes`, `addons`,
  /// `ai_product_photos` (server mengabaikan bagian yang dikunci).
  final Map<String, LockedFeature> locked;
  final CatalogAiPhoto aiPhoto;

  /// `create`, `update`, `delete`, `manage_categories`.
  final Map<String, bool> can;

  bool allows(String ability) => can[ability] ?? false;

  CatalogType type(String value) => types.firstWhere((type) => type.value == value, orElse: () => CatalogType.defaults.firstWhere((type) => type.value == value, orElse: () => CatalogType.defaults.first));

  CatalogPickable? pickableById(int id) => pickable.where((item) => item.id == id).firstOrNull;
}

/// Satu baris daftar katalog (juga isi `product` setelah unggah/hapus foto).
class CatalogItem {
  const CatalogItem({
    required this.id,
    required this.name,
    required this.type,
    this.sku,
    this.kindLabel,
    this.categoryId,
    this.categoryName,
    this.unit = 'unit',
    this.price = '0.00',
    this.stock,
    this.isActive = true,
    this.showInPos = true,
    this.hasComposition = false,
    this.addonsCount = 0,
    this.hasPhoto = false,
    this.photoVersion,
    this.isBundle = false,
  });

  factory CatalogItem.fromJson(Map<String, dynamic> json) {
    final category = json['category'] is Map ? Map<String, dynamic>.from(json['category'] as Map) : null;
    final type = json['type']?.toString() ?? 'product';
    return CatalogItem(
      id: (json['id'] as num).toInt(),
      name: json['name']?.toString() ?? '-',
      sku: (json['sku']?.toString() ?? '').trim().isEmpty ? null : json['sku'].toString(),
      type: type,
      kindLabel: json['kind_label']?.toString() ?? CatalogType.labelOf(type),
      categoryId: (category?['id'] as num?)?.toInt(),
      categoryName: category?['name']?.toString(),
      unit: (json['unit']?.toString() ?? '').trim().isEmpty ? 'unit' : json['unit'].toString(),
      price: Money.normalize(json['price']),
      stock: json['stock'] == null ? null : Money.normalize(json['stock'], 6),
      isActive: json['is_active'] != false,
      showInPos: json['show_in_pos'] != false,
      hasComposition: json['has_composition'] == true,
      addonsCount: (json['addons_count'] as num?)?.toInt() ?? 0,
      hasPhoto: json['has_photo'] == true,
      photoVersion: (json['photo_version']?.toString() ?? '').isEmpty ? null : json['photo_version'].toString(),
      isBundle: json['is_bundle'] == true,
    );
  }

  final int id;
  final String name;
  final String? sku;
  final String type;
  final String? kindLabel;
  final int? categoryId;
  final String? categoryName;
  final String unit;
  final String price;

  /// Stok semua gudang; null bila stoknya tidak dikelola (jasa, resep).
  final String? stock;
  final bool isActive;
  final bool showInPos;
  final bool hasComposition;
  final int addonsCount;
  final bool hasPhoto;
  final String? photoVersion;

  /// Paket / bundling (server Desember 2026; server lama = bukan paket).
  final bool isBundle;

  bool get rawMaterial => type == 'raw_material';

  /// Bentuk barang kasir, untuk foto (cache foto HP per id + versi).
  Product get product => Product(id: id, name: name, unit: unit, price: price, sku: sku, type: type, isActive: isActive, hasPhoto: hasPhoto, photoVersion: photoVersion);
}

/// Satuan lain barang: 1 [name] = [factor] satuan dasar.
class CatalogUnit {
  const CatalogUnit({required this.name, required this.factor, this.price, this.purchasePrice});

  factory CatalogUnit.fromJson(Map<String, dynamic> json) => CatalogUnit(
        name: json['name']?.toString() ?? '',
        factor: Money.normalize(json['factor'], 6),
        price: json['price'] == null ? null : Money.normalize(json['price']),
        purchasePrice: json['purchase_price'] == null ? null : Money.normalize(json['purchase_price']),
      );

  final String name;
  final String factor;
  final String? price;
  final String? purchasePrice;
}

/// Harga bertingkat / harga level pelanggan.
class CatalogTier {
  const CatalogTier({required this.minQuantity, required this.price, this.unit, this.customerLevelId, this.level});

  factory CatalogTier.fromJson(Map<String, dynamic> json) => CatalogTier(
        unit: (json['unit']?.toString() ?? '').trim().isEmpty ? null : json['unit'].toString(),
        customerLevelId: (json['customer_level_id'] as num?)?.toInt(),
        level: json['level']?.toString(),
        minQuantity: Money.normalize(json['min_quantity'], 6),
        price: Money.normalize(json['price']),
      );

  final String? unit;
  final int? customerLevelId;
  final String? level;
  final String minQuantity;
  final String price;
}

/// Baris komposisi (`component_id`) atau add-on (`addon_id`): takaran
/// [quantity] dalam satuan pilihan [unit] (server menyimpannya dalam satuan
/// dasar). [price] = harga tambahan add-on. [stockFormula] = bahan resep
/// ikut menentukan stok menu (server Desember 2026; server lama = semua).
class CatalogMeasure {
  const CatalogMeasure({required this.id, required this.name, required this.unit, required this.quantity, this.baseUnit, this.price, this.stockFormula = true});

  factory CatalogMeasure.fromJson(Map<String, dynamic> json, String idKey) => CatalogMeasure(
        id: (json[idKey] as num).toInt(),
        name: json['name']?.toString() ?? '-',
        baseUnit: json['base_unit']?.toString(),
        unit: json['unit']?.toString() ?? json['base_unit']?.toString() ?? 'unit',
        quantity: Money.normalize(json['quantity'], 6),
        price: json['price'] == null ? null : Money.normalize(json['price']),
        stockFormula: json['stock_formula'] != false,
      );

  final int id;
  final String name;
  final String? baseUnit;
  final String unit;
  final String quantity;
  final String? price;
  final bool stockFormula;
}

/// Isi form ubah barang (`GET catalog/products/{id}`).
class CatalogDetail {
  const CatalogDetail({
    required this.item,
    this.categoryId,
    this.barcode,
    this.usesCompanyTax = true,
    this.taxRate = '0.00',
    this.costPrice,
    this.trackInventory = false,
    this.minimumStock,
    this.description,
    this.recipeStock,
    this.typeLocked = false,
    this.trackInventoryLocked = false,
    this.units = const [],
    this.tiers = const [],
    this.components = const [],
    this.addons = const [],
    this.canUpdate = false,
    this.canDelete = false,
    this.deleteBlocker,
    this.canAiPhoto = false,
  });

  factory CatalogDetail.fromJson(Map<String, dynamic> json) {
    List<Map<String, dynamic>> rows(String key) => [for (final item in json[key] as List? ?? const []) if (item is Map) Map<String, dynamic>.from(item)];
    final can = json['can'] is Map ? Map<String, dynamic>.from(json['can'] as Map) : const <String, dynamic>{};
    final item = CatalogItem.fromJson(json);
    return CatalogDetail(
      item: item,
      categoryId: (json['category_id'] as num?)?.toInt() ?? item.categoryId,
      barcode: (json['barcode']?.toString() ?? '').trim().isEmpty ? null : json['barcode'].toString(),
      usesCompanyTax: json['uses_company_tax'] != false,
      taxRate: Money.normalize(json['tax_rate']),
      costPrice: json['cost_price'] == null ? null : Money.normalize(json['cost_price']),
      trackInventory: json['track_inventory'] == true,
      minimumStock: json['minimum_stock'] == null ? null : Money.normalize(json['minimum_stock'], 6),
      description: (json['description']?.toString() ?? '').trim().isEmpty ? null : json['description'].toString(),
      recipeStock: json['recipe_stock'] == null ? null : Money.normalize(json['recipe_stock'], 6),
      typeLocked: json['type_locked'] == true,
      trackInventoryLocked: json['track_inventory_locked'] == true,
      units: [for (final row in rows('units')) CatalogUnit.fromJson(row)],
      tiers: [for (final row in rows('price_tiers')) CatalogTier.fromJson(row)],
      components: [for (final row in rows('components')) if (row['component_id'] is num) CatalogMeasure.fromJson(row, 'component_id')],
      addons: [for (final row in rows('addons')) if (row['addon_id'] is num) CatalogMeasure.fromJson(row, 'addon_id')],
      canUpdate: can['update'] == true,
      canDelete: can['delete'] == true,
      deleteBlocker: (can['delete_blocker']?.toString() ?? '').trim().isEmpty ? null : can['delete_blocker'].toString(),
      canAiPhoto: can['ai_photo'] == true,
    );
  }

  final CatalogItem item;
  final int? categoryId;
  final String? barcode;
  final bool usesCompanyTax;
  final String taxRate;
  final String? costPrice;
  final bool trackInventory;
  final String? minimumStock;
  final String? description;

  /// Stok yang bisa dibuat dari bahan resep (null bila bukan barang resep).
  final String? recipeStock;

  /// Sudah ada mutasi stok: jenis tidak bisa diganti.
  final bool typeLocked;

  /// "Kelola stok" tidak bisa diubah (bahan baku / paket).
  final bool trackInventoryLocked;
  final List<CatalogUnit> units;
  final List<CatalogTier> tiers;
  final List<CatalogMeasure> components;
  final List<CatalogMeasure> addons;
  final bool canUpdate;
  final bool canDelete;

  /// Alasan barang tidak bisa dihapus (sudah dipakai di transaksi/resep).
  final String? deleteBlocker;
  final bool canAiPhoto;
}

/// Kelola katalog ke `/api/v1/catalog/*` (aplikasi ≥ 1.0.13): barang,
/// bahan baku, jasa, kategori, foto (unggah/AI), satuan lain, harga
/// bertingkat, komposisi, dan add-on/topping. Galat aturan katalog → 422
/// `ditolak`; dipakai transaksi → 422 `sudah_dipakai`; validasi → 422
/// `errors`; tidak berhak → 403 `tidak_berhak`.
class CatalogApi {
  const CatalogApi(this.client);

  final ApiClient client;

  Future<CatalogOptions> options() async => CatalogOptions.fromJson(await client.get('catalog/options'));

  /// Filter: `type`, `category_id`, `status` (active/inactive/all), `q`.
  Future<RecordPage<CatalogItem>> products({Map<String, dynamic>? params, String? cursor, int? limit}) async {
    final response = await client.get('catalog/products', query: {
      for (final entry in (params ?? const <String, dynamic>{}).entries)
        if (entry.value != null && entry.value.toString().isNotEmpty) entry.key: entry.value,
      if (limit != null) 'limit': limit,
      if (cursor != null) 'cursor': cursor,
    });
    return RecordPage(
      items: [for (final item in response['data'] as List? ?? const []) if (item is Map) CatalogItem.fromJson(Map<String, dynamic>.from(item))],
      nextCursor: response['next_cursor']?.toString(),
    );
  }

  Future<CatalogDetail> product(int id) async => CatalogDetail.fromJson(Map<String, dynamic>.from((await client.get('catalog/products/$id'))['product'] as Map));

  /// Tambah (tanpa [id]) atau ubah barang. Bagian yang tidak dikirim
  /// (`units`, `price_tiers`, `components`, `addons`) tidak diubah.
  Future<({CatalogDetail product, String message})> saveProduct(Map<String, dynamic> data, {int? id}) async {
    final response = id == null ? await client.post('catalog/products', data: data) : await client.put('catalog/products/$id', data: data);
    return (product: CatalogDetail.fromJson(Map<String, dynamic>.from(response['product'] as Map)), message: response['message']?.toString() ?? 'Tersimpan');
  }

  Future<String> deleteProduct(int id) async => (await client.delete('catalog/products/$id'))['message']?.toString() ?? 'Dihapus dari katalog';

  /// Pindah kategori banyak barang sekaligus ([categoryId] null = Tanpa
  /// kategori). [count] = barang yang benar-benar berpindah. Server
  /// Desember 2026 (aplikasi ≥ 1.0.18); 404 `tidak_ditemukan` bila
  /// kategorinya sudah tidak ada.
  Future<({int count, String message})> moveToCategory(List<int> ids, int? categoryId) async {
    final response = await client.post('catalog/products/bulk-category', data: {'ids': ids, 'category_id': categoryId});
    final count = (response['count'] as num?)?.toInt() ?? 0;
    return (count: count, message: response['message']?.toString() ?? '$count barang dipindah');
  }

  /// Duplikat barang (stok 0, SKU baru, barcode kosong, foto ikut). [name]
  /// kosong = "{nama} (salinan)". Aplikasi ≥ 1.0.18.
  Future<({CatalogDetail product, String message})> duplicateProduct(int id, {String? name}) async {
    final response = await client.post('catalog/products/$id/duplicate', data: {if (name != null && name.trim().isNotEmpty) 'name': name.trim()});
    return (product: CatalogDetail.fromJson(Map<String, dynamic>.from(response['product'] as Map)), message: response['message']?.toString() ?? 'Ditambahkan ke katalog');
  }

  /// Unggah foto (multipart `photo`, JPG/PNG/WebP maks. 2 MB).
  Future<({CatalogItem product, String message})> uploadPhoto(int id, String path, {String? name}) async {
    if (!File(path).existsSync()) {
      throw const ApiException('Foto sudah tidak ada di HP. Ambil atau pilih lagi.', code: 'lampiran_hilang');
    }
    final filename = name ?? path.split(Platform.pathSeparator).last;
    final form = FormData.fromMap({'photo': await MultipartFile.fromFile(path, filename: filename, contentType: AiApi.mimeTypeFor(filename))});
    return _photo(await client.post('catalog/products/$id/photo', data: form, timeout: const Duration(minutes: 2)), 'Foto disimpan');
  }

  Future<({CatalogItem product, String message})> deletePhoto(int id) async => _photo(await client.delete('catalog/products/$id/photo'), 'Foto dihapus');

  /// Foto dibuat AI; koin dipotong hanya bila berhasil. Galat: 422
  /// `koin_kurang` / `foto_gagal`, 403 `fitur_terkunci`.
  /// [useCurrentPhoto] = foto sekarang dipakai sebagai contoh.
  Future<({CatalogItem product, String message})> generatePhoto(int id, {String? style, String? notes, bool useCurrentPhoto = false}) async => _photo(
        await client.post(
          'catalog/products/$id/photo/ai',
          data: {if (style != null) 'style': style, if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(), if (useCurrentPhoto) 'use_current_photo': true},
          timeout: const Duration(minutes: 3),
        ),
        'Foto AI dipasang',
      );

  static ({CatalogItem product, String message}) _photo(Map<String, dynamic> response, String fallback) =>
      (product: CatalogItem.fromJson(Map<String, dynamic>.from(response['product'] as Map)), message: response['message']?.toString() ?? fallback);

  Future<List<CatalogCategory>> categories() async =>
      [for (final item in (await client.get('catalog/categories'))['data'] as List? ?? const []) if (item is Map) CatalogCategory.fromJson(Map<String, dynamic>.from(item))];

  /// Tambah (tanpa [id]) atau ganti nama kategori. Nama sama → 422 `errors.name`.
  Future<({CatalogCategory category, String message})> saveCategory(String name, {int? id}) async {
    final response = id == null ? await client.post('catalog/categories', data: {'name': name}) : await client.put('catalog/categories/$id', data: {'name': name});
    return (category: CatalogCategory.fromJson(Map<String, dynamic>.from(response['category'] as Map)), message: response['message']?.toString() ?? 'Kategori disimpan');
  }

  Future<String> deleteCategory(int id) async => (await client.delete('catalog/categories/$id'))['message']?.toString() ?? 'Kategori dihapus';
}
