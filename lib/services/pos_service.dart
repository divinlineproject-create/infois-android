import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../core/format.dart';
import '../core/money.dart';
import '../data/local_db.dart';
import '../data/outbox_store.dart';
import '../domain/cart.dart';
import '../domain/master_data.dart';
import '../domain/models.dart';
import '../domain/numbering.dart';
import 'sync_engine.dart';

enum PayMode { cash, transfer, bon, mixed, qris }

/// Pilihan bayar dari layar Bayar.
class PaymentInput {
  const PaymentInput({required this.mode, this.cashReceived, this.transferAccountId, this.transferAccountName, this.qrisPaymentId});

  final PayMode mode;

  /// Uang tunai yang diterima (tunai: ≥ total; campuran: bagian tunai).
  final String? cashReceived;
  final int? transferAccountId;
  final String? transferAccountName;

  /// QR QRIS yang sudah dibayar (`/pos/qris/{id}`).
  final int? qrisPaymentId;
}

class CheckoutException implements Exception {
  const CheckoutException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Simpan penjualan kasir ke HP (riwayat + outbox) dengan nomor nota offline.
/// Tidak butuh internet; sinkron & cetak dijalankan setelahnya.
class PosService {
  PosService({required this.local, required this.user, required this.master});

  final LocalDb local;
  final SessionUser user;
  final MasterData master;

  static const _uuid = Uuid();

  static String newUuid() => _uuid.v4();

  /// Susun pembayaran dari pilihan kasir. Kembalikan (pembayaran, kembalian).
  (List<Map<String, dynamic>>, String) buildPayments(String total, PaymentInput input) {
    final cashAccount = master.defaultCashId;
    switch (input.mode) {
      case PayMode.cash:
        final received = Money.normalize(input.cashReceived ?? total);
        if (Money.compare(received, total) < 0) {
          throw const CheckoutException('Uang yang diterima kurang dari total.');
        }
        if (cashAccount == null) {
          throw const CheckoutException('Akun kas belum tersedia. Sinkronkan data dulu.');
        }
        return (
          [
            {'client_uuid': newUuid(), 'method': 'cash', 'amount': Money.normalize(total), 'account_id': cashAccount, 'tendered': received},
          ],
          Money.sub(received, total),
        );
      case PayMode.transfer:
        if (input.transferAccountId == null) {
          throw const CheckoutException('Pilih rekening tujuan transfer.');
        }
        return (
          [
            {'client_uuid': newUuid(), 'method': 'transfer', 'amount': Money.normalize(total), 'account_id': input.transferAccountId, 'account_name': input.transferAccountName},
          ],
          '0.00',
        );
      case PayMode.bon:
        return (const [], '0.00');
      case PayMode.qris:
        if (input.qrisPaymentId == null) {
          throw const CheckoutException('Pembayaran QRIS belum diterima.');
        }
        // Server memakai akun Kas QRIS dari pengaturan QRIS; akun kas di sini hanya cadangan.
        return (
          [
            {'client_uuid': newUuid(), 'method': 'qris', 'amount': Money.normalize(total), 'account_id': cashAccount, 'qris_payment_id': input.qrisPaymentId},
          ],
          '0.00',
        );
      case PayMode.mixed:
        final cash = Money.normalize(input.cashReceived ?? '0');
        if (!Money.isPositive(cash) || Money.compare(cash, total) >= 0) {
          throw const CheckoutException('Isi bagian tunai lebih kecil dari total; sisanya transfer.');
        }
        if (input.transferAccountId == null) {
          throw const CheckoutException('Pilih rekening tujuan transfer.');
        }
        if (cashAccount == null) {
          throw const CheckoutException('Akun kas belum tersedia. Sinkronkan data dulu.');
        }
        return (
          [
            {'client_uuid': newUuid(), 'method': 'cash', 'amount': cash, 'account_id': cashAccount, 'tendered': cash},
            {'client_uuid': newUuid(), 'method': 'transfer', 'amount': Money.sub(total, cash), 'account_id': input.transferAccountId, 'account_name': input.transferAccountName},
          ],
          '0.00',
        );
    }
  }

  /// Baris penjualan: barang dengan diskon efektif, lalu biaya tambahan
  /// sebagai baris `charge` (tanpa barang, 1 × nominal, tanpa diskon &
  /// pajak). Sama dengan `saleItems` kasir web.
  static List<Map<String, dynamic>> saleItems(Cart cart, {required bool pricesIncludeTax}) => [
        for (final line in cart.lines)
          () {
            final amounts = cart.amountsFor(line, pricesIncludeTax: pricesIncludeTax);
            return <String, dynamic>{
              'product_id': line.product?.id,
              'description': line.description,
              'quantity': amounts.quantity,
              'unit': line.unit,
              'unit_price': amounts.unitPrice,
              'discount_percent': amounts.discountPercent,
              'tax_rate': amounts.taxRate,
              'gross_amount': amounts.grossAmount,
              'discount_amount': amounts.discountAmount,
              'line_total': amounts.lineTotal,
              if (line.note != null) 'note': line.note,
              if (line.addons.isNotEmpty) 'addons': [for (final addon in line.addons) addon.toJson()],
            };
          }(),
        for (final charge in cart.charges)
          () {
            final amounts = charge.amounts(pricesIncludeTax: pricesIncludeTax);
            return <String, dynamic>{
              'product_id': null,
              'description': charge.name,
              'quantity': amounts.quantity,
              'unit': null,
              'unit_price': amounts.unitPrice,
              'discount_percent': amounts.discountPercent,
              'tax_rate': amounts.taxRate,
              'gross_amount': amounts.grossAmount,
              'discount_amount': amounts.discountAmount,
              'line_total': amounts.lineTotal,
              'charge': true,
            };
          }(),
      ];

  /// Data cetak sebelum dibayar (tagihan / list pesanan): bentuknya sama
  /// dengan penjualan, tanpa nomor & pembayaran. Tidak disimpan dan tidak
  /// dikirim ke server. [title] = nama pesanan tersimpan (bila ada).
  Map<String, dynamic> draft(Cart cart, {String? title, DateTime? now}) {
    final inclusive = master.tenant.pricesIncludeTax;
    final totals = cart.totals(pricesIncludeTax: inclusive);
    final customer = cart.customer;
    final dining = master.tenant.posDining;
    return {
      'draft': true,
      'title': cleanNote(title, 60),
      'number': null,
      'created_at': (now ?? DateTime.now()).toUtc().toIso8601String(),
      'customer_name': customer == null || customer.isWalkIn ? 'Pelanggan Umum' : customer.name,
      'notes': cart.note,
      'order_type': dining ? cart.orderType?.code : null,
      'order_label': dining ? cart.orderLabel : null,
      'queue_number': dining ? cart.queueNumber : null,
      'delivery_address': cart.deliveryAddressFor(dining: dining),
      'items': saleItems(cart, pricesIncludeTax: inclusive),
      'payments': const [],
      if (Money.isPositive(cart.bookingDeposit(totals.total))) 'booking_deposit': cart.bookingDeposit(totals.total),
      'subtotal': totals.subtotal,
      'discount_total': totals.discountTotal,
      'tax_total': totals.taxTotal,
      'total': totals.total,
      'paid': '0.00',
      'change': '0.00',
      'cashier': user.name,
      'tax_name': master.tenant.salesTaxName,
      'prices_include_tax': inclusive,
      'verification_url': null,
    };
  }

  /// Simpan penjualan. [clientUuid] dibuat sekali saat layar Bayar dibuka,
  /// sehingga tombol Bayar yang ditekan dua kali tidak membuat nota dobel.
  Future<Map<String, dynamic>> checkout({required String clientUuid, required Cart cart, required PaymentInput payment, String? shiftClientUuid, DateTime? now}) => local.guard(() async {
    if (cart.isEmpty) {
      throw const CheckoutException('Keranjang masih kosong.');
    }
    final inclusive = master.tenant.pricesIncludeTax;
    final totals = cart.totals(pricesIncludeTax: inclusive);
    if (!Money.isPositive(totals.total)) {
      throw const CheckoutException('Total belanja harus lebih dari nol.');
    }
    // DP booking (pelanggan sama dengan pelanggan booking) dipakai server
    // untuk melunasi nota: yang dibayar di kasir hanya sisanya. Sisa 0 =
    // tanpa pembayaran (`payments: []`, lunas dengan DP).
    final deposit = cart.bookingDeposit(totals.total);
    final due = Money.sub(totals.total, deposit);
    final (payments, change) = Money.isZero(due) && Money.isPositive(deposit) ? (const <Map<String, dynamic>>[], '0.00') : buildPayments(due, payment);
    final paid = Money.add([for (final item in payments) item['amount'], deposit]);
    final customer = cart.customer;
    if (Money.compare(paid, totals.total) < 0 && (customer == null || customer.isWalkIn)) {
      throw const CheckoutException('Pilih pelanggan untuk penjualan bon (bayar nanti).');
    }

    final createdAt = now ?? DateTime.now();
    final items = saleItems(cart, pricesIncludeTax: inclusive);

    final receipt = master.receipt;
    final sale = <String, dynamic>{
      'client_uuid': clientUuid,
      'number': null,
      'number_seq': null,
      'date': isoDate(createdAt),
      'created_at': createdAt.toUtc().toIso8601String(),
      'shift_client_uuid': shiftClientUuid,
      'customer_id': customer?.isWalkIn == true ? null : customer?.id,
      'customer_client_uuid': customer?.id == null ? customer?.clientUuid : null,
      'customer_name': customer?.name ?? 'Pelanggan Umum',
      'notes': cart.note,
      // Fitur rumah makan mati: jenis pesanan & meja tidak dikirim, walau
      // keranjang/pesanan tersimpan lama masih membawanya.
      'order_type': master.tenant.posDining ? cart.orderType?.code : null,
      'order_label': master.tenant.posDining ? cart.orderLabel : null,
      'queue_number': master.tenant.posDining ? cart.queueNumber : null,
      // Hanya bila barang dikirim (Pesan antar / ada ongkos kirim).
      'delivery_address': cart.deliveryAddressFor(dining: master.tenant.posDining),
      'items': items,
      'payments': payments,
      'subtotal': totals.subtotal,
      'discount_total': totals.discountTotal,
      'tax_total': totals.taxTotal,
      'total': totals.total,
      'paid': paid,
      'change': change,
      'cashier': user.name,
      'cashier_user_id': user.id,
      'tax_name': master.tenant.salesTaxName,
      'prices_include_tax': inclusive,
      'verification_url': receipt.showQr && receipt.verifyBaseUrl != null ? '${receipt.verifyBaseUrl}/$clientUuid' : null,
      // Booking yang dibayar lewat nota ini ("Bayar di kasir"); DP yang dipakai
      // tercetak di struk. Penjualan tanpa booking: kunci-kunci ini tidak ada.
      if (cart.booking != null) ...{
        'booking_id': cart.booking!.id,
        'booking_number': cart.booking!.number,
        if (cart.booking!.unit != null) 'booking_unit': cart.booking!.unit,
        if (Money.isPositive(deposit)) 'booking_deposit': deposit,
      },
    };

    return local.db.transaction((txn) async {
      final existing = await txn.query('sales', where: 'client_uuid = ?', whereArgs: [clientUuid], limit: 1);
      if (existing.isNotEmpty) {
        return Map<String, dynamic>.from(jsonDecode(existing.first['data'] as String) as Map);
      }

      final blocks = await _numberBlocks(txn);
      final lastUsed = int.tryParse(await _meta(txn, MetaKeys.lastNumberSeq) ?? '') ?? 0;
      final number = NumberAllocator.next(blocks, lastUsed, createdAt);
      if (number != null) {
        sale['number'] = number.number;
        sale['number_seq'] = number.sequence;
        await txn.insert('meta', {'key': MetaKeys.lastNumberSeq, 'value': number.sequence.toString()}, conflictAlgorithm: ConflictAlgorithm.replace);
      }

      await txn.insert('sales', {
        'client_uuid': clientUuid,
        'number': sale['number'],
        'created_at': createdAt.toIso8601String(),
        'total': totals.total,
        'sync_status': 'menunggu',
        'data': jsonEncode(sale),
      });
      await txn.insert('outbox', {
        'client_uuid': clientUuid,
        'type': 'sale',
        'data': jsonEncode(pushData(sale)),
        'status': OutboxStatus.pending,
        'created_at': createdAt.toIso8601String(),
      });
      // Pesanan tersimpan yang dibayar tidak perlu ada lagi di daftar.
      if (cart.heldId != null) {
        await txn.delete('held_orders', where: 'id = ?', whereArgs: [cart.heldId]);
      }
      return sale;
    });
  });

  /// Bagian penjualan yang dikirim ke server (API.md › item "sale").
  static Map<String, dynamic> pushData(Map<String, dynamic> sale) => {
        'client_uuid': sale['client_uuid'],
        'number': sale['number'],
        'number_seq': sale['number_seq'],
        'date': sale['date'],
        'created_at': sale['created_at'],
        'shift_client_uuid': sale['shift_client_uuid'],
        'customer_id': sale['customer_id'],
        'customer_client_uuid': sale['customer_client_uuid'],
        'notes': sale['notes'],
        if (sale['order_type'] != null) 'order_type': sale['order_type'],
        if (sale['order_label'] != null) 'order_label': sale['order_label'],
        if (sale['delivery_address'] != null) 'delivery_address': sale['delivery_address'],
        if (sale['queue_number'] != null) 'queue_number': sale['queue_number'],
        // Tablet kasir bersama: tercatat atas nama kasir yang membuat nota.
        if (sale['cashier_user_id'] != null) 'cashier_user_id': sale['cashier_user_id'],
        // Booking: server menautkan nota, memakai DP, dan menandai Selesai.
        if (sale['booking_id'] != null) 'booking_id': sale['booking_id'],
        'total': sale['total'],
        'items': [
          for (final item in sale['items'] as List)
            {
              'product_id': item['product_id'],
              'description': item['description'],
              'quantity': item['quantity'],
              'unit': item['unit'],
              'unit_price': item['unit_price'],
              'discount_percent': item['discount_percent'],
              'tax_rate': item['tax_rate'],
              if (item['note'] != null) 'note': item['note'],
              // Add-on pilihan kasir: server mengurangi stoknya, harga baris tetap.
              if (item['addons'] is List && (item['addons'] as List).isNotEmpty) 'addons': item['addons'],
              // Biaya tambahan: server (`items.*.charge`) membukukan ke Pendapatan Jasa.
              if (item['charge'] == true) 'charge': true,
            },
        ],
        'payments': [
          for (final payment in sale['payments'] as List)
            {
              'client_uuid': payment['client_uuid'],
              'method': payment['method'],
              'amount': payment['amount'],
              'account_id': payment['account_id'],
              if (payment['tendered'] != null) 'tendered': payment['tendered'],
              if (payment['qris_payment_id'] != null) 'qris_payment_id': payment['qris_payment_id'],
            },
        ],
      };

  Future<List<NumberBlock>> _numberBlocks(Transaction txn) async {
    final raw = await _meta(txn, MetaKeys.numberBlocks);
    return raw == null ? const [] : [for (final block in jsonDecode(raw) as List) NumberBlock.fromJson(Map<String, dynamic>.from(block as Map))];
  }

  Future<String?> _meta(Transaction txn, String key) async {
    final rows = await txn.query('meta', where: 'key = ?', whereArgs: [key], limit: 1);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  // ------------------------------------------------------------- pelanggan

  /// Pelanggan baru (bisa offline); dikirim lewat outbox sebelum penjualannya.
  Future<Customer> addCustomer({required String name, String? phone, String? address}) => local.guard(() async {
    final clientUuid = newUuid();
    final customer = Customer(clientUuid: clientUuid, name: name.trim(), phone: phone?.trim(), address: address?.trim(), pending: true);
    await local.upsertCustomers([customer]);
    await OutboxStore(local).enqueue('customer', clientUuid, {
      'client_uuid': clientUuid,
      'cashier_user_id': user.id,
      'name': customer.name,
      if ((customer.phone ?? '').isNotEmpty) 'phone': customer.phone,
      if ((customer.address ?? '').isNotEmpty) 'address': customer.address,
    });
    return customer;
  });

  /// Nomor antrian berikutnya: 6 angka ("000001"), per HP, mulai lagi dari 1
  /// setiap tengah malam (waktu HP). Disimpan di database HP.
  Future<String> nextQueueNumber({DateTime? now}) => local.guard(() async {
    final today = isoDate(now ?? DateTime.now());
    return local.db.transaction((txn) async {
      final date = await _meta(txn, MetaKeys.queueDate);
      final last = date == today ? int.tryParse(await _meta(txn, MetaKeys.queueSeq) ?? '') ?? 0 : 0;
      final next = last >= 999999 ? 1 : last + 1;
      await txn.insert('meta', {'key': MetaKeys.queueDate, 'value': today}, conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.insert('meta', {'key': MetaKeys.queueSeq, 'value': '$next'}, conflictAlgorithm: ConflictAlgorithm.replace);
      return next.toString().padLeft(6, '0');
    });
  });

  // ------------------------------------------------------------------ shift

  Future<Map<String, dynamic>> openShift(String openingCash, {DateTime? now}) => local.guard(() async {
    final clientUuid = newUuid();
    final openedAt = (now ?? DateTime.now()).toUtc().toIso8601String();
    final shift = {
      'client_uuid': clientUuid,
      'opened_at': openedAt,
      'closed_at': null,
      'opening_cash': Money.normalize(openingCash),
      'closing_cash': null,
      'cashier': user.name,
    };
    await local.saveShift(shift);
    await OutboxStore(local).enqueue('shift_open', clientUuid, {'client_uuid': clientUuid, 'cashier_user_id': user.id, 'opened_at': openedAt, 'opening_cash': shift['opening_cash']});
    return shift;
  });

  /// Ringkasan shift dari penjualan di HP ini.
  Future<Map<String, dynamic>> shiftSummary(Map<String, dynamic> shift) async {
    // Nota yang sudah dibatalkan (Batalkan transaksi): uangnya sudah kembali ke pelanggan.
    final sales = (await local.recentSales(limit: 100000, shiftClientUuid: shift['client_uuid'] as String)).where((sale) => sale['invoice_status'] != 'void').toList();
    var total = '0';
    var cash = '0';
    var transfer = '0';
    var qris = '0';
    var paid = '0';
    for (final sale in sales) {
      total = Money.add([total, sale['total']]);
      // DP booking yang melunasi nota: sudah dibayar, bukan bon.
      paid = Money.add([paid, sale['booking_deposit']]);
      for (final payment in (sale['payments'] as List? ?? const [])) {
        paid = Money.add([paid, payment['amount']]);
        switch (payment['method']) {
          case 'cash':
            cash = Money.add([cash, payment['amount']]);
          case 'qris':
            qris = Money.add([qris, payment['amount']]);
          default:
            transfer = Money.add([transfer, payment['amount']]);
        }
      }
    }
    // DP booking tunai yang diterima di HP ini selama kasir dibuka: masuk laci.
    final depositCash = Money.add([
      for (final entry in (shift['booking_deposits'] as List? ?? const []))
        if (entry is Map && entry['method'] == 'cash') entry['amount'],
    ]);
    return {
      'sales_count': sales.length,
      'sales_total': Money.normalize(total),
      'cash_total': Money.normalize(cash),
      'transfer_total': Money.normalize(transfer),
      'qris_total': Money.normalize(qris),
      'unpaid_total': Money.sub(total, paid),
      'opening_cash': Money.normalize(shift['opening_cash']),
      'booking_deposit_cash': depositCash,
      'expected_cash': Money.add([shift['opening_cash'], cash, depositCash]),
    };
  }

  /// DP booking tunai diterima (online, `POST /pos/bookings/{id}/deposit`)
  /// selama kasir [shiftClientUuid] dibuka: dicatat di shift HP supaya ikut
  /// "Seharusnya di laci" saat tutup kasir. False bila shift sudah ditutup.
  Future<bool> addBookingDeposit(String shiftClientUuid, {required int bookingId, String? number, required String amount, DateTime? now}) => local.guard(() async {
    final shift = await local.shift(shiftClientUuid);
    if (shift == null || shift['closed_at'] != null || !Money.isPositive(amount)) {
      return false;
    }
    await local.saveShift({
      ...shift,
      'booking_deposits': [
        ...(shift['booking_deposits'] as List? ?? const []),
        {'booking_id': bookingId, 'number': number, 'amount': Money.normalize(amount), 'method': 'cash', 'at': (now ?? DateTime.now()).toUtc().toIso8601String()},
      ],
    });
    return true;
  });

  /// Tutup shift dengan uang fisik yang dihitung. Kembalikan laporan untuk dicetak.
  Future<Map<String, dynamic>> closeShift(Map<String, dynamic> shift, String closingCash, {DateTime? now, String? notes}) => local.guard(() async {
    final summary = await shiftSummary(shift);
    final closedAt = (now ?? DateTime.now()).toUtc().toIso8601String();
    final counted = Money.normalize(closingCash);
    final note = cleanNote(notes, 500);
    final closed = {
      ...shift,
      'closed_at': closedAt,
      'closing_cash': counted,
      'summary': summary,
      if (note != null) 'notes': note,
    };
    await local.saveShift(closed);
    final closeUuid = newUuid();
    await OutboxStore(local).enqueue('shift_close', closeUuid, {
      'shift_client_uuid': shift['client_uuid'],
      'closed_at': closedAt,
      'closing_cash': counted,
      if (note != null) 'notes': note,
    });
    return {
      ...summary,
      'cashier': shift['cashier'] ?? user.name,
      'opened_at': shift['opened_at'],
      'closed_at': closedAt,
      'closing_cash': counted,
      'difference': Money.sub(counted, summary['expected_cash']),
      if (note != null) 'notes': note,
    };
  });
}

/// Ringkasan satu pesanan tersimpan untuk daftar "Pesanan tersimpan".
class HeldOrder {
  const HeldOrder({required this.id, required this.name, required this.total, required this.itemCount, required this.createdAt, required this.updatedAt, required this.cart});

  final String id;
  final String name;
  final String total;
  final int itemCount;
  final DateTime createdAt;
  final DateTime updatedAt;
  final Cart cart;
}

/// Pesanan tersimpan (open bill) di database HP: simpan keranjang, lanjutkan
/// nanti, hapus. Tidak dikirim ke server sampai dibayar.
class HeldOrderStore {
  HeldOrderStore(this.local);

  final LocalDb local;

  /// Nama bawaan. Rumah makan (ada nomor pesanan): nomor, meja (atau
  /// "Tanpa meja"), lalu nama pelanggan bila ada, mis. "000001-Meja
  /// 01-Firmawan". Selain itu: meja, pelanggan, atau "Pesanan HH:mm". Sama
  /// dengan `heldNameFor` kasir web dan `WebPosService::defaultHeldName`.
  static String defaultName(Cart cart, DateTime now, {String tableLabel = 'Meja'}) {
    final queue = cleanNote(cart.queueNumber, 10);
    final label = cleanNote(cart.orderLabel, 40);
    final customer = cart.customer;
    final customerName = customer != null && !customer.isWalkIn && customer.name != 'Pelanggan Umum' ? cleanNote(customer.name, 60) : null;
    if (queue != null) {
      final name = [queue, label ?? 'Tanpa ${tableLabel.toLowerCase()}', if (customerName != null) customerName].join('-');
      return name.length > 60 ? name.substring(0, 60) : name;
    }
    if (label != null) {
      return label;
    }
    if (customerName != null) {
      return customerName;
    }
    return 'Pesanan ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  /// Nama buatan otomatis (diawali nomor pesanan): diperbarui saat disimpan
  /// lagi supaya ikut meja & pelanggan terbaru. Nama ketikan kasir tetap.
  static bool isAutoName(String name, Cart cart) {
    final queue = cleanNote(cart.queueNumber, 10);
    return queue != null && name.startsWith('$queue-');
  }

  /// Cari pesanan tersimpan: nama, nomor pesanan, meja, atau pelanggan.
  static bool matches(HeldOrder order, String query) {
    final words = query.trim().toLowerCase().split(RegExp(r'\s+')).where((word) => word.isNotEmpty);
    final text = [order.name, order.cart.queueNumber, order.cart.orderLabel, order.cart.customer?.name].whereType<String>().join(' ').toLowerCase();
    return words.every(text.contains);
  }

  /// Simpan (atau perbarui bila [Cart.heldId] sudah ada). Kembalikan id-nya.
  Future<String> save(Cart cart, {required String name, required String total, DateTime? now}) => local.guard(() => _save(cart, name: name, total: total, now: now));

  Future<String> _save(Cart cart, {required String name, required String total, DateTime? now}) async {
    if (cart.isEmpty) {
      throw const CheckoutException('Keranjang masih kosong.');
    }
    final at = (now ?? DateTime.now()).toIso8601String();
    final id = cart.heldId ?? PosService.newUuid();
    final existing = await local.db.query('held_orders', columns: ['created_at'], where: 'id = ?', whereArgs: [id], limit: 1);
    final stored = cart.copyWith(heldId: id);
    await local.db.insert(
      'held_orders',
      {
        'id': id,
        'name': cleanNote(name, 60) ?? defaultName(cart, DateTime.parse(at)),
        'total': Money.normalize(total),
        'item_count': cart.itemCount,
        'created_at': existing.isEmpty ? at : existing.first['created_at'],
        'updated_at': at,
        'data': jsonEncode(stored.toJson()),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return id;
  }

  Future<List<HeldOrder>> all() async => [for (final row in await local.db.query('held_orders', orderBy: 'created_at ASC')) _fromRow(row)];

  Future<HeldOrder?> find(String id) async {
    final rows = await local.db.query('held_orders', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  static HeldOrder _fromRow(Map<String, Object?> row) => HeldOrder(
        id: row['id'] as String,
        name: row['name'] as String,
        total: row['total'] as String,
        itemCount: row['item_count'] as int,
        createdAt: DateTime.parse(row['created_at'] as String),
        updatedAt: DateTime.parse(row['updated_at'] as String),
        cart: Cart.fromJson(Map<String, dynamic>.from(jsonDecode(row['data'] as String) as Map)),
      );

  Future<void> delete(String id) => local.guard(() => local.db.delete('held_orders', where: 'id = ?', whereArgs: [id]));

  /// Jumlah pesanan tersimpan (peringatan sebelum keluar).
  Future<int> count() async => Sqflite.firstIntValue(await local.db.rawQuery('SELECT COUNT(*) FROM held_orders')) ?? 0;
}
