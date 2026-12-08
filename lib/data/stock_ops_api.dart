import '../core/bcmath.dart';
import '../core/money.dart';
import '../domain/models.dart' show LockedFeature;
import 'api_client.dart';

// Stok opname & penyesuaian stok + Pesanan pembelian (PO) dari HP
// (aplikasi ≥ 1.0.13): `/api/v1/ops/stock/*` dan `/api/v1/ops/purchase-orders/*`;
// Kirim stok antar perusahaan (1.0.18): `/api/v1/ops/intercompany/*`.

/// Jenis penyesuaian stok: hitung fisik, barang rusak/hilang, pemakaian bahan.
const List<String> opnameReasons = ['hitung', 'rusak', 'pemakaian'];

/// Nama jenis untuk pemilik usaha.
String opnameReasonLabel(String reason) => switch (reason) {
      'rusak' => 'Barang rusak / hilang',
      'pemakaian' => 'Pemakaian bahan',
      _ => 'Hitung stok (opname)',
    };

/// Jenis dari catatan opname: server menulis "Barang rusak/…", "Pemakaian
/// bahan …", atau "Hitung fisik …" di depan catatan (opname dari web:
/// dianggap hitung stok).
String opnameReasonOf(String? notes) {
  final text = (notes ?? '').trimLeft().toLowerCase();
  if (text.startsWith('barang rusak')) {
    return 'rusak';
  }
  if (text.startsWith('pemakaian bahan')) {
    return 'pemakaian';
  }
  return 'hitung';
}

/// Catatan tanpa awalan otomatis server ("Pemakaian bahan (aplikasi HP) · ").
String opnameUserNotes(String? notes) {
  final text = (notes ?? '').trim();
  final marker = text.indexOf('(aplikasi HP)');
  if (marker < 0) {
    return text;
  }
  final rest = text.substring(marker + '(aplikasi HP)'.length).trim();
  return rest.startsWith('·') ? rest.substring(1).trim() : rest;
}

Map<String, dynamic> _map(Object? value) => value is Map ? Map<String, dynamic>.from(value) : const {};

List<Map<String, dynamic>> _list(Object? value) => [for (final item in value is List ? value : const []) if (item is Map) Map<String, dynamic>.from(item)];

int _int(Object? value) => value is num ? value.toInt() : int.tryParse(value?.toString() ?? '') ?? 0;

String? _text(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

Map<String, bool> _can(Object? value) => {for (final entry in _map(value).entries) entry.key: entry.value == true};

class StockWarehouse {
  const StockWarehouse({required this.id, required this.name, this.code, this.isDefault = false});

  factory StockWarehouse.fromJson(Map<String, dynamic> json) => StockWarehouse(id: _int(json['id']), name: _text(json['name']) ?? '-', code: _text(json['code']), isDefault: json['is_default'] == true);

  final int id;
  final String name;
  final String? code;
  final bool isDefault;
}

/// Satuan hitung/beli barang: [factor] = isi dalam satuan dasar.
class StockUnit {
  const StockUnit({required this.name, this.factor = '1.000000'});

  factory StockUnit.fromJson(Map<String, dynamic> json) => StockUnit(name: _text(json['name']) ?? 'unit', factor: _factor(json['factor']));

  static String _factor(Object? value) {
    final factor = Money.normalize(value ?? '1', 6);
    return Money.isPositive(factor) ? factor : '1.000000';
  }

  final String name;
  final String factor;

  bool get isBase => factor == '1.000000';
}

/// Barang yang bisa dihitung / dipesan beserta stok gudang & HPP.
class StockProduct {
  const StockProduct({required this.id, required this.name, required this.unit, this.sku, this.kindLabel, this.tracksStock = true, this.stock = '0.000000', this.unitCost = '0.00', this.units = const []});

  factory StockProduct.fromJson(Map<String, dynamic> json) {
    final unit = _text(json['unit']) ?? 'unit';
    final units = [for (final item in _list(json['units'])) StockUnit.fromJson(item)];
    return StockProduct(
      id: _int(json['id']),
      name: _text(json['name']) ?? '-',
      sku: _text(json['sku']),
      // Server ≥ 1.0.15: "Barang" / "Bahan baku".
      kindLabel: _text(json['kind_label']),
      unit: unit,
      tracksStock: json['tracks_stock'] != false,
      stock: Money.normalize(json['stock'], 6),
      unitCost: Money.normalize(json['unit_cost'], 6),
      units: units.any((item) => item.name.toLowerCase() == unit.toLowerCase()) ? units : [StockUnit(name: unit), ...units],
    );
  }

  final int id;
  final String name;
  final String? sku;

  /// Jenis untuk pemilik usaha ("Barang", "Bahan baku"); server lama: null.
  final String? kindLabel;

  /// Satuan dasar.
  final String unit;
  final bool tracksStock;

  /// Stok di gudang yang diminta, dalam satuan dasar.
  final String stock;

  /// HPP rata-rata (atau harga modal) per satuan dasar.
  final String unitCost;

  /// Satuan hitung/beli; yang pertama satuan dasar.
  final List<StockUnit> units;

  StockProduct withStock(String value) => StockProduct(id: id, name: name, sku: sku, kindLabel: kindLabel, unit: unit, tracksStock: tracksStock, stock: value, unitCost: unitCost, units: units);

  /// "SKU · Jenis" untuk daftar pilihan barang (yang kosong dilewati).
  String get codeAndKind => [if (sku != null) sku!, if (kindLabel != null) kindLabel!].join(' · ');
}

/// `GET ops/stock/options`.
class StockOptions {
  const StockOptions({this.warehouses = const [], this.defaultWarehouseId, this.reasons = const {}, this.locked = const {}, this.canCreate = false, this.canPost = false});

  factory StockOptions.fromJson(Map<String, dynamic> json) {
    final can = _can(json['can']);
    return StockOptions(
      warehouses: [for (final item in _list(json['warehouses'])) StockWarehouse.fromJson(item)],
      defaultWarehouseId: json['default_warehouse_id'] == null ? null : _int(json['default_warehouse_id']),
      reasons: {for (final item in _list(json['reasons'])) item['value'].toString(): _text(item['label']) ?? opnameReasonLabel(item['value'].toString())},
      // PHP mengirim [] bila tidak ada yang dikunci.
      locked: {for (final entry in _map(json['locked']).entries) if (entry.value is Map) entry.key: LockedFeature.fromJson(Map<String, dynamic>.from(entry.value as Map))},
      canCreate: can['create'] ?? false,
      canPost: can['post'] ?? false,
    );
  }

  final List<StockWarehouse> warehouses;
  final int? defaultWarehouseId;
  final Map<String, String> reasons;
  final Map<String, LockedFeature> locked;
  final bool canCreate;
  final bool canPost;

  /// Fitur stok dikunci paket langganan.
  LockedFeature? get stockLocked => locked['stock'];
}

class OpnameLine {
  const OpnameLine({required this.productId, required this.name, required this.unit, required this.baseUnit, this.systemQuantity = '0.000000', this.countedQuantity = '0.000000', this.difference = '0.000000', this.adjustmentValue = '0.00', this.notes});

  factory OpnameLine.fromJson(Map<String, dynamic> json) {
    final base = _text(json['base_unit']) ?? _text(json['unit']) ?? 'unit';
    return OpnameLine(
      productId: _int(json['product_id']),
      name: _text(json['name']) ?? '-',
      unit: _text(json['unit']) ?? base,
      baseUnit: base,
      systemQuantity: Money.normalize(json['system_quantity'], 6),
      countedQuantity: Money.normalize(json['counted_quantity'], 6),
      difference: Money.normalize(json['difference'], 6),
      adjustmentValue: Money.normalize(json['adjustment_value']),
      notes: _text(json['notes']),
    );
  }

  final int productId;
  final String name;

  /// Satuan saat dihitung; angka di bawah dalam [baseUnit].
  final String unit;
  final String baseUnit;
  final String systemQuantity;
  final String countedQuantity;
  final String difference;
  final String adjustmentValue;
  final String? notes;
}

class Opname {
  const Opname({required this.id, required this.number, required this.status, this.statusLabel = '', this.date, this.warehouse, this.notes, this.itemsCount = 0, this.totalAdjustment = '0.00', this.createdBy, this.items = const [], this.can = const {}});

  factory Opname.fromJson(Map<String, dynamic> json) => Opname(
        id: _int(json['id']),
        number: _text(json['number']) ?? 'Draf',
        status: _text(json['status']) ?? 'draft',
        statusLabel: _text(json['status_label']) ?? '',
        date: _text(json['date']),
        warehouse: _text(json['warehouse']),
        notes: _text(json['notes']),
        itemsCount: _int(json['items_count']),
        totalAdjustment: Money.normalize(json['total_adjustment']),
        createdBy: _text(json['created_by']),
        items: [for (final item in _list(json['items'])) OpnameLine.fromJson(item)],
        can: _can(json['can']),
      );

  final int id;
  final String number;
  final String status;
  final String statusLabel;
  final String? date;
  final String? warehouse;
  final String? notes;
  final int itemsCount;
  final String totalAdjustment;
  final String? createdBy;
  final List<OpnameLine> items;
  final Map<String, bool> can;

  String get reason => opnameReasonOf(notes);
  bool get isDraft => status == 'draft';
  bool get canPost => can['post'] ?? false;
  bool get canVoid => can['void'] ?? false;
  bool get canDelete => can['delete'] ?? false;
}

class PurchaseOrderLine {
  const PurchaseOrderLine({required this.id, required this.description, this.productId, this.unit, this.quantity = '0.000000', this.receivedQuantity = '0.000000', this.remainingQuantity = '0.000000', this.unitPrice = '0.00', this.taxRate = '0.00', this.lineTotal = '0.00'});

  factory PurchaseOrderLine.fromJson(Map<String, dynamic> json) => PurchaseOrderLine(
        id: _int(json['id']),
        productId: json['product_id'] == null ? null : _int(json['product_id']),
        description: _text(json['description']) ?? '-',
        unit: _text(json['unit']),
        quantity: Money.normalize(json['quantity'], 6),
        receivedQuantity: Money.normalize(json['received_quantity'], 6),
        remainingQuantity: Money.normalize(json['remaining_quantity'], 6),
        unitPrice: Money.normalize(json['unit_price']),
        taxRate: Money.normalize(json['tax_rate']),
        lineTotal: Money.normalize(json['line_total']),
      );

  final int id;
  final int? productId;
  final String description;
  final String? unit;
  final String quantity;
  final String receivedQuantity;
  final String remainingQuantity;
  final String unitPrice;
  final String taxRate;
  final String lineTotal;
}

class PurchaseOrderBill {
  const PurchaseOrderBill({required this.id, this.number, this.date, this.status, this.total = '0.00'});

  factory PurchaseOrderBill.fromJson(Map<String, dynamic> json) =>
      PurchaseOrderBill(id: _int(json['id']), number: _text(json['number']), date: _text(json['date']), status: _text(json['status']), total: Money.normalize(json['total']));

  final int id;
  final String? number;
  final String? date;
  final String? status;
  final String total;
}

class PurchaseOrder {
  const PurchaseOrder({
    required this.id,
    required this.number,
    required this.status,
    this.statusLabel = '',
    this.date,
    this.expectedDate,
    this.supplier,
    this.supplierId,
    this.total = '0.00',
    this.subtotal = '0.00',
    this.taxTotal = '0.00',
    this.itemsCount = 0,
    this.receivedPercent = 0,
    this.warehouse,
    this.notes,
    this.pendingApproval = false,
    this.closeReason,
    this.items = const [],
    this.bills = const [],
    this.can = const {},
  });

  factory PurchaseOrder.fromJson(Map<String, dynamic> json) => PurchaseOrder(
        id: _int(json['id']),
        number: _text(json['number']) ?? 'Draf',
        status: _text(json['status']) ?? 'draft',
        statusLabel: _text(json['status_label']) ?? '',
        date: _text(json['date']),
        expectedDate: _text(json['expected_date']),
        supplier: _text(json['supplier']),
        supplierId: json['supplier_id'] == null ? null : _int(json['supplier_id']),
        total: Money.normalize(json['total']),
        subtotal: Money.normalize(json['subtotal'] ?? json['total']),
        taxTotal: Money.normalize(json['tax_total']),
        itemsCount: _int(json['items_count']),
        receivedPercent: json['received_percent'] is num ? (json['received_percent'] as num).round() : int.tryParse(json['received_percent']?.toString().split('.').first ?? '') ?? 0,
        warehouse: _text(json['warehouse']),
        notes: _text(json['notes']),
        pendingApproval: json['pending_approval'] == true,
        closeReason: _text(json['close_reason']),
        items: [for (final item in _list(json['items'])) PurchaseOrderLine.fromJson(item)],
        bills: [for (final item in _list(json['bills'])) PurchaseOrderBill.fromJson(item)],
        can: _can(json['can']),
      );

  final int id;
  final String number;

  /// draft · ordered · partially_billed · billed · closed
  final String status;
  final String statusLabel;
  final String? date;
  final String? expectedDate;
  final String? supplier;
  final int? supplierId;
  final String total;
  final String subtotal;
  final String taxTotal;
  final int itemsCount;
  final int receivedPercent;
  final String? warehouse;
  final String? notes;
  final bool pendingApproval;
  final String? closeReason;
  final List<PurchaseOrderLine> items;
  final List<PurchaseOrderBill> bills;
  final Map<String, bool> can;

  bool get canOrder => can['order'] ?? false;
  bool get canReceive => can['receive'] ?? false;
  bool get canClose => can['close'] ?? false;
  bool get canDelete => can['delete'] ?? false;
}

// ─────────────────────────────────────── Kirim stok antar perusahaan

/// Perusahaan tujuan: perusahaan lain yang masih buka di Akun Usaha yang sama.
class IntercompanyCompany {
  const IntercompanyCompany({required this.id, required this.name});

  factory IntercompanyCompany.fromJson(Map<String, dynamic> json) => IntercompanyCompany(id: _int(json['id']), name: _text(json['name']) ?? '-');

  final int id;
  final String name;
}

/// `GET ops/intercompany/options` (aplikasi 1.0.18).
class IntercompanyOptions {
  const IntercompanyOptions({
    this.available = false,
    this.locked = const {},
    this.warehouses = const [],
    this.defaultWarehouseId,
    this.companies = const [],
    this.incomingCount = 0,
    this.canCreate = false,
    this.canSend = false,
    this.canReceive = false,
  });

  factory IntercompanyOptions.fromJson(Map<String, dynamic> json) {
    final can = _can(json['can']);
    return IntercompanyOptions(
      available: json['available'] == true,
      // PHP mengirim {} / [] bila tidak ada yang dikunci.
      locked: {for (final entry in _map(json['locked']).entries) if (entry.value is Map) entry.key: LockedFeature.fromJson(Map<String, dynamic>.from(entry.value as Map))},
      warehouses: [for (final item in _list(json['warehouses'])) StockWarehouse.fromJson(item)],
      defaultWarehouseId: json['default_warehouse_id'] == null ? null : _int(json['default_warehouse_id']),
      companies: [for (final item in _list(json['companies'])) IntercompanyCompany.fromJson(item)],
      incomingCount: _int(json['incoming_count']),
      canCreate: can['create'] ?? false,
      canSend: can['send'] ?? false,
      canReceive: can['receive'] ?? false,
    );
  }

  final bool available;
  final Map<String, LockedFeature> locked;

  /// Gudang perusahaan ini (gudang asal saat kirim, gudang penerima saat terima).
  final List<StockWarehouse> warehouses;
  final int? defaultWarehouseId;
  final List<IntercompanyCompany> companies;

  /// Kiriman masuk yang menunggu Terima.
  final int incomingCount;

  /// Ada perusahaan tujuan, berhak, dan paket membuka fitur ini.
  final bool canCreate;
  final bool canSend;
  final bool canReceive;

  /// Fitur dikunci paket langganan.
  LockedFeature? get featureLocked => locked['intercompany_stock'];

  /// Boleh membuat kiriman baru (langsung dikirim, tanpa draf).
  bool get canStart => canCreate && canSend;
}

/// Barang penerima yang cocok (barcode sama, atau nama + jenis sama).
class IntercompanyProductRef {
  const IntercompanyProductRef({required this.id, required this.name, this.sku});

  factory IntercompanyProductRef.fromJson(Map<String, dynamic> json) => IntercompanyProductRef(id: _int(json['id']), name: _text(json['name']) ?? '-', sku: _text(json['sku']));

  final int id;
  final String name;
  final String? sku;
}

/// Satu baris kiriman; jumlah dalam satuan dasar barang pengirim.
class IntercompanyItem {
  const IntercompanyItem({
    required this.id,
    required this.name,
    required this.unit,
    this.productId,
    this.sku,
    this.barcode,
    this.quantity = '0.000000',
    this.receivedQuantity,
    this.unitCost,
    this.totalCost,
    this.receivedValue,
    this.suggestedProduct,
  });

  factory IntercompanyItem.fromJson(Map<String, dynamic> json) => IntercompanyItem(
        id: _int(json['id']),
        productId: json['product_id'] == null ? null : _int(json['product_id']),
        name: _text(json['name']) ?? '-',
        sku: _text(json['sku']),
        barcode: _text(json['barcode']),
        unit: _text(json['unit']) ?? 'unit',
        quantity: Money.normalize(json['quantity'], 6),
        receivedQuantity: json['received_quantity'] == null ? null : Money.normalize(json['received_quantity'], 6),
        unitCost: json['unit_cost'] == null ? null : Money.normalize(json['unit_cost'], 6),
        totalCost: json['total_cost'] == null ? null : Money.normalize(json['total_cost']),
        receivedValue: json['received_value'] == null ? null : Money.normalize(json['received_value']),
        suggestedProduct: json['suggested_product'] is Map ? IntercompanyProductRef.fromJson(_map(json['suggested_product'])) : null,
      );

  final int id;

  /// Barang perusahaan ini (baris masuk: null sebelum Terima).
  final int? productId;
  final String name;
  final String? sku;
  final String? barcode;
  final String unit;

  /// Jumlah dikirim.
  final String quantity;
  final String? receivedQuantity;
  final String? unitCost;
  final String? totalCost;
  final String? receivedValue;

  /// Hanya kiriman masuk yang belum diterima; null = buat barang baru.
  final IntercompanyProductRef? suggestedProduct;

  /// Kurang dari yang dikirim (0 bila belum diterima / diterima penuh).
  String get shortQuantity {
    if (receivedQuantity == null) {
      return '0.000000';
    }
    final short = bcsub(quantity, receivedQuantity!, 6);
    return bccomp(short, '0', 6) > 0 ? short : '0.000000';
  }
}

/// Kiriman stok antar perusahaan: baris `out` (Dikirim, nomor KRM/…) di
/// pengirim dan baris `in` (Masuk, nomor TRM/…) di penerima.
class IntercompanyTransfer {
  const IntercompanyTransfer({
    required this.id,
    required this.number,
    required this.direction,
    required this.status,
    this.directionLabel = '',
    this.statusLabel = '',
    this.date,
    this.counterpartId,
    this.counterpartName = '-',
    this.warehouseId,
    this.warehouseName,
    this.totalValue = '0.00',
    this.itemsCount = 0,
    this.referenceNumber,
    this.notes,
    this.reason,
    this.receivedDate,
    this.receivedValue,
    this.shortageValue,
    this.sentBy,
    this.sentAt,
    this.receivedBy,
    this.receivedAt,
    this.closedBy,
    this.closedAt,
    this.senderMissing,
    this.receiverMissing,
    this.items = const [],
    this.can = const {},
  });

  factory IntercompanyTransfer.fromJson(Map<String, dynamic> json) {
    final counterpart = _map(json['counterpart']);
    final warehouse = _map(json['warehouse']);
    return IntercompanyTransfer(
      id: _int(json['id']),
      number: _text(json['number']) ?? 'Draf',
      direction: _text(json['direction']) ?? 'out',
      directionLabel: _text(json['direction_label']) ?? '',
      status: _text(json['status']) ?? 'in_transit',
      statusLabel: _text(json['status_label']) ?? '',
      date: _text(json['date']),
      counterpartId: counterpart['id'] == null ? null : _int(counterpart['id']),
      counterpartName: _text(counterpart['name']) ?? '-',
      warehouseId: warehouse['id'] == null ? null : _int(warehouse['id']),
      warehouseName: _text(warehouse['name']),
      totalValue: Money.normalize(json['total_value']),
      itemsCount: _int(json['items_count']),
      referenceNumber: _text(json['reference_number']),
      notes: _text(json['notes']),
      reason: _text(json['reason']),
      receivedDate: _text(json['received_date']),
      receivedValue: json['received_value'] == null ? null : Money.normalize(json['received_value']),
      shortageValue: json['shortage_value'] == null ? null : Money.normalize(json['shortage_value']),
      sentBy: _text(json['sent_by']),
      sentAt: DateTime.tryParse(json['sent_at']?.toString() ?? ''),
      receivedBy: _text(json['received_by']),
      receivedAt: DateTime.tryParse(json['received_at']?.toString() ?? ''),
      closedBy: _text(json['closed_by']),
      closedAt: DateTime.tryParse(json['closed_at']?.toString() ?? ''),
      senderMissing: _text(json['sender_missing']),
      receiverMissing: _text(json['receiver_missing']),
      items: [for (final item in _list(json['items'])) IntercompanyItem.fromJson(item)],
      can: _can(json['can']),
    );
  }

  final int id;
  final String number;

  /// `out` = dikirim perusahaan ini, `in` = masuk dari perusahaan lain.
  final String direction;

  /// "Kirim ke PT X" / "Dari PT X".
  final String directionLabel;

  /// draft (web) · in_transit · received · rejected · canceled.
  final String status;

  /// Selalu dari server ("Dalam perjalanan", "Diterima", ...).
  final String statusLabel;
  final String? date;
  final int? counterpartId;
  final String counterpartName;
  final int? warehouseId;
  final String? warehouseName;
  final String totalValue;
  final int itemsCount;

  /// Nomor kiriman ini di perusahaan pasangannya.
  final String? referenceNumber;
  final String? notes;

  /// Alasan tolak / batal.
  final String? reason;
  final String? receivedDate;
  final String? receivedValue;
  final String? shortageValue;
  final String? sentBy;
  final DateTime? sentAt;
  final String? receivedBy;
  final DateTime? receivedAt;
  final String? closedBy;
  final DateTime? closedAt;

  /// Kiriman masuk: data pengirim sudah tidak ada (hanya bisa Tutup kiriman).
  final String? senderMissing;

  /// Kiriman keluar: penerima sudah tidak ada (sebaiknya Batalkan).
  final String? receiverMissing;
  final List<IntercompanyItem> items;
  final Map<String, bool> can;

  bool get isOutgoing => direction == 'out';
  bool get isIncoming => direction == 'in';
  bool get inTransit => status == 'in_transit';

  /// Label untuk tampilan: dari server, atau arah + nama pasangan (server lama).
  String get title => directionLabel.isNotEmpty ? directionLabel : (isOutgoing ? 'Kirim ke $counterpartName' : 'Dari $counterpartName');

  bool get canCancel => can['cancel'] ?? false;
  bool get canReceive => can['receive'] ?? false;
  bool get canReject => can['reject'] ?? false;
  bool get canDismiss => can['dismiss'] ?? false;
}

/// Halaman daftar kiriman + jumlah kiriman masuk yang menunggu Terima.
typedef IntercompanyPage = ({List<IntercompanyTransfer> items, String? next, int incomingCount});

/// Satu halaman daftar berkursor.
typedef StockPage<T> = ({List<T> items, String? next});

class StockOpsApi {
  const StockOpsApi(this.client);

  final ApiClient client;

  // ─────────────────────────────────────────────── Stok opname & penyesuaian

  Future<StockOptions> options() async => StockOptions.fromJson(await client.get('ops/stock/options'));

  Future<List<StockProduct>> products({String? q, int? warehouseId}) async {
    final response = await client.get('ops/stock/products', query: {if (q != null && q.trim().isNotEmpty) 'q': q.trim(), if (warehouseId != null) 'warehouse_id': warehouseId});
    return [for (final item in _list(response['data'])) StockProduct.fromJson(item)];
  }

  Future<StockPage<Opname>> opnames({String? cursor}) async {
    final response = await client.get('ops/stock/opnames', query: {if (cursor != null) 'cursor': cursor});
    return (items: [for (final item in _list(response['data'])) Opname.fromJson(item)], next: _text(response['next_cursor']));
  }

  Future<Opname> opname(int id) async => Opname.fromJson(_map((await client.get('ops/stock/opnames/$id'))['opname']));

  /// Simpan hitung fisik / rusak / pemakaian; tanpa hak posting jadi draf.
  Future<({Opname opname, String message})> createOpname(Map<String, dynamic> data) => _opnameResult(client.post('ops/stock/opnames', data: data));

  Future<({Opname opname, String message})> postOpname(int id) => _opnameResult(client.post('ops/stock/opnames/$id/post'));

  Future<({Opname opname, String message})> voidOpname(int id, String reason) => _opnameResult(client.post('ops/stock/opnames/$id/void', data: {'reason': reason}));

  Future<String> deleteOpname(int id) async => _text((await client.delete('ops/stock/opnames/$id'))['message']) ?? 'Draf stok opname dihapus';

  Future<({Opname opname, String message})> _opnameResult(Future<Map<String, dynamic>> request) async {
    final response = await request;
    return (opname: Opname.fromJson(_map(response['opname'])), message: _text(response['message']) ?? 'Tersimpan.');
  }

  // ─────────────────────────────────────────────── Pesanan pembelian (PO)

  /// [status] open (berjalan) · draft · done (diterima/ditutup) · all.
  Future<StockPage<PurchaseOrder>> purchaseOrders({String status = 'open', String? q, String? cursor}) async {
    final response = await client.get('ops/purchase-orders', query: {'status': status, if (q != null && q.trim().isNotEmpty) 'q': q.trim(), if (cursor != null) 'cursor': cursor});
    return (items: [for (final item in _list(response['data'])) PurchaseOrder.fromJson(item)], next: _text(response['next_cursor']));
  }

  Future<PurchaseOrder> purchaseOrder(int id) async => PurchaseOrder.fromJson(_map((await client.get('ops/purchase-orders/$id'))['order']));

  Future<({PurchaseOrder order, String message})> createPurchaseOrder(Map<String, dynamic> data) => _orderResult(client.post('ops/purchase-orders', data: data));

  /// Kirim PO draf ke pemasok.
  Future<({PurchaseOrder order, String message})> sendPurchaseOrder(int id) => _orderResult(client.post('ops/purchase-orders/$id/order'));

  /// Terima barang: `lines[{id, quantity}]`, `supplier_reference?` → tagihan pemasok.
  Future<({PurchaseOrder order, PurchaseOrderBill? bill, String message})> receivePurchaseOrder(int id, Map<String, dynamic> data) async {
    final response = await client.post('ops/purchase-orders/$id/receive', data: data);
    return (
      order: PurchaseOrder.fromJson(_map(response['order'])),
      bill: response['bill'] is Map ? PurchaseOrderBill.fromJson(_map(response['bill'])) : null,
      message: _text(response['message']) ?? 'Barang diterima.',
    );
  }

  Future<({PurchaseOrder order, String message})> closePurchaseOrder(int id, String reason) => _orderResult(client.post('ops/purchase-orders/$id/close', data: {'reason': reason}));

  Future<String> deletePurchaseOrder(int id) async => _text((await client.delete('ops/purchase-orders/$id'))['message']) ?? 'Draf PO dihapus';

  // ─────────────────────────────────────── Kirim stok antar perusahaan

  Future<IntercompanyOptions> intercompanyOptions() async => IntercompanyOptions.fromJson(await client.get('ops/intercompany/options'));

  /// Barang yang ada stoknya (> 0) di gudang asal, untuk form Kirim.
  Future<List<StockProduct>> intercompanyProducts({String? q, int? warehouseId}) async {
    final response = await client.get('ops/intercompany/products', query: {if (q != null && q.trim().isNotEmpty) 'q': q.trim(), if (warehouseId != null) 'warehouse_id': warehouseId});
    return [for (final item in _list(response['data'])) StockProduct.fromJson(item)];
  }

  /// [direction] out (Dikirim) · in (Masuk); terbaru dulu.
  Future<IntercompanyPage> intercompanyTransfers({required String direction, String? status, String? cursor}) async {
    final response = await client.get('ops/intercompany', query: {'direction': direction, if (status != null) 'status': status, if (cursor != null) 'cursor': cursor});
    return (
      items: [for (final item in _list(response['data'])) IntercompanyTransfer.fromJson(item)],
      next: _text(response['next_cursor']),
      incomingCount: _int(response['incoming_count']),
    );
  }

  Future<IntercompanyTransfer> intercompanyTransfer(int id) async => IntercompanyTransfer.fromJson(_map((await client.get('ops/intercompany/$id'))['transfer']));

  /// Buat lalu langsung kirim: `target_tenant_id`, `warehouse_id?`, `date?`,
  /// `notes?`, `items[{product_id, quantity}]` (satuan dasar).
  Future<({IntercompanyTransfer transfer, String message})> sendIntercompany(Map<String, dynamic> data) => _transferResult(client.post('ops/intercompany', data: data));

  /// Terima: `warehouse_id?`, `date?`, `items[{id, received_quantity, product_id (id | "new")}]`.
  Future<({IntercompanyTransfer transfer, String message})> receiveIntercompany(int id, Map<String, dynamic> data) => _transferResult(client.post('ops/intercompany/$id/receive', data: data));

  /// Tolak kiriman masuk (alasan wajib).
  Future<({IntercompanyTransfer transfer, String message})> rejectIntercompany(int id, String reason) => _transferResult(client.post('ops/intercompany/$id/reject', data: {'reason': reason}));

  /// Batalkan kiriman keluar sebelum diterima (alasan boleh kosong).
  Future<({IntercompanyTransfer transfer, String message})> cancelIntercompany(int id, {String? reason}) =>
      _transferResult(client.post('ops/intercompany/$id/cancel', data: {if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim()}));

  /// Tutup kiriman masuk yang pengirimnya sudah tidak ada.
  Future<({IntercompanyTransfer transfer, String message})> dismissIntercompany(int id) => _transferResult(client.post('ops/intercompany/$id/dismiss'));

  Future<({IntercompanyTransfer transfer, String message})> _transferResult(Future<Map<String, dynamic>> request) async {
    final response = await request;
    return (transfer: IntercompanyTransfer.fromJson(_map(response['transfer'])), message: _text(response['message']) ?? 'Tersimpan.');
  }

  Future<({PurchaseOrder order, String message})> _orderResult(Future<Map<String, dynamic>> request) async {
    final response = await request;
    return (order: PurchaseOrder.fromJson(_map(response['order'])), message: _text(response['message']) ?? 'Tersimpan.');
  }
}
