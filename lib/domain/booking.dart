import 'dart:math' as math;

import 'package:intl/intl.dart';

import '../core/bcmath.dart';
import '../core/money.dart';
import 'cart.dart';
import 'models.dart';

/// Booking di kasir (`/api/v1/pos/bookings`, selalu online): jadwal unit
/// (meja, kamar, lapangan, ...) dari server, DP, dan "Bayar di kasir".
/// Waktu = jam lokal usaha tanpa zona ("2026-11-30T14:00").

String? _blank(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

int? _int(Object? value) => value == null ? null : (value is int ? value : (value is num ? value.toInt() : int.tryParse(value.toString())));

bool _bool(Object? value) => value == true || value == 1 || value == '1' || value == 'true';

Map<String, dynamic>? _map(Object? value) => value is Map ? Map<String, dynamic>.from(value) : null;

/// "2026-11-30T14:00" / "2026-11-30 14:00" → jam lokal; null bila tidak terbaca.
DateTime? parseBookingTime(Object? value) {
  final text = value?.toString().trim() ?? '';
  if (text.isEmpty) {
    return null;
  }
  final parsed = DateTime.tryParse(text.replaceFirst(' ', 'T'));
  // Tanpa zona: dibaca apa adanya sebagai jam lokal usaha.
  return parsed == null ? null : DateTime(parsed.year, parsed.month, parsed.day, parsed.hour, parsed.minute);
}

/// Format kirim ke server: "2026-11-30 14:00".
String formatBookingTime(DateTime value) => DateFormat('yyyy-MM-dd HH:mm').format(value);

/// Jam gaya Indonesia: "14.00".
String bookingClock(DateTime value) => DateFormat('HH.mm').format(value);

/// Satuan layanan per jam (mis. sewa lapangan "jam").
bool isHourUnit(String? unit) => (unit ?? '').trim().toLowerCase() == 'jam';

/// Satuan layanan per hari / malam (mis. kamar "malam").
bool isDayUnit(String? unit) => const {'hari', 'malam'}.contains((unit ?? '').trim().toLowerCase());

/// Lama booking dalam jam sebagai jumlah layanan (6 desimal, "2.000000",
/// 90 menit = "1.500000"). Nol bila selesai tidak setelah mulai.
String bookingHoursQuantity(DateTime start, DateTime end) {
  final minutes = end.difference(start).inMinutes;
  if (minutes <= 0) {
    return Money.normalize('0', 6);
  }
  return Money.normalize(bcdiv('$minutes', '60', 8), 6);
}

/// Lama booking dalam hari: jam ÷ 24 dibulatkan ke atas, paling sedikit 1
/// (sama dengan Kasir web). Nol bila selesai tidak setelah mulai.
String bookingDaysQuantity(DateTime start, DateTime end) {
  final minutes = end.difference(start).inMinutes;
  if (minutes <= 0) {
    return Money.normalize('0', 6);
  }
  return Money.normalize('${math.max(1, (minutes / (24 * 60)).ceil())}', 6);
}

/// Jumlah layanan otomatis dari lama booking: satuan "jam" = jam (boleh
/// pecahan, 1,5), "hari" / "malam" = hari; satuan lain null (diisi kasir).
String? bookingServiceQuantity(String? unit, DateTime start, DateTime end) {
  if (!end.isAfter(start)) {
    return null;
  }
  if (isHourUnit(unit)) {
    return bookingHoursQuantity(start, end);
  }
  if (isDayUnit(unit)) {
    return bookingDaysQuantity(start, end);
  }
  return null;
}

/// Akses booking dari `sync/pull` (kunci `booking`) dan izin dari jadwal
/// (`access`). [enabled] = paket mengizinkan DAN pengguna boleh melihat
/// booking; [lockedMessage] = paket mengunci fitur (tombol bergembok).
class BookingAccess {
  const BookingAccess({this.enabled = false, this.lockedMessage, this.canCreate = false, this.canUpdate = false, this.canDeposit = false, this.canCheckout = false});

  /// Null bila server lama tidak mengirim kunci `booking` (tombol tidak tampil).
  static BookingAccess? fromJson(Object? json) {
    final data = _map(json);
    if (data == null) {
      return null;
    }
    return BookingAccess(
      enabled: _bool(data['enabled']),
      lockedMessage: _blank(data['locked_message']),
      canCreate: _bool(data['can_create']),
      canUpdate: _bool(data['can_update']),
      canDeposit: _bool(data['can_deposit']),
      canCheckout: _bool(data['can_checkout']),
    );
  }

  final bool enabled;
  final String? lockedMessage;
  final bool canCreate;
  final bool canUpdate;
  final bool canDeposit;
  final bool canCheckout;

  /// Dikunci paket: tombol bergembok, diketuk menampilkan [lockedMessage].
  bool get locked => lockedMessage != null;

  /// Tombol Booking boleh dibuka.
  bool get usable => enabled && !locked;

  /// Hanya kunci paket (untuk pengguna lain di tablet bersama yang belum
  /// menarik datanya sendiri: hak aksesnya belum diketahui).
  BookingAccess get lockOnly => BookingAccess(lockedMessage: lockedMessage);

  /// Izin terbaru dari jawaban jadwal (`access`); kunci yang tidak ada tetap.
  BookingAccess withPermissions(Object? json) {
    final data = _map(json);
    if (data == null) {
      return this;
    }
    bool pick(String key, bool current) => data.containsKey(key) ? _bool(data[key]) : current;
    return BookingAccess(
      enabled: enabled,
      lockedMessage: lockedMessage,
      canCreate: pick('can_create', canCreate),
      canUpdate: pick('can_update', canUpdate),
      canDeposit: pick('can_deposit', canDeposit),
      canCheckout: pick('can_checkout', canCheckout),
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'locked_message': lockedMessage,
        'can_create': canCreate,
        'can_update': canUpdate,
        'can_deposit': canDeposit,
        'can_checkout': canCheckout,
      };
}

/// Status booking di server.
class BookingStatus {
  BookingStatus._();

  static const booked = 'booked';
  static const checkedIn = 'checked_in';
  static const completed = 'completed';
  static const cancelled = 'cancelled';
  static const noShow = 'no_show';

  /// Label bawaan bila server tidak mengirim `status_label`.
  static String label(String status) => switch (status) {
        booked => 'Dipesan',
        checkedIn => 'Sedang dipakai',
        completed => 'Selesai',
        cancelled => 'Batal',
        noShow => 'Tidak datang',
        _ => status,
      };
}

class BookingService {
  const BookingService({required this.id, required this.name, this.unit, this.price = '0.00'});

  static BookingService? fromJson(Object? json) {
    final data = _map(json);
    final id = _int(data?['id']);
    if (data == null || id == null) {
      return null;
    }
    return BookingService(id: id, name: data['name']?.toString() ?? '', unit: _blank(data['unit']), price: Money.normalize(data['price']));
  }

  final int id;
  final String name;
  final String? unit;
  final String price;
}

class BookingDeposit {
  const BookingDeposit({this.number, required this.amount, required this.available});

  static BookingDeposit? fromJson(Object? json) {
    final data = _map(json);
    if (data == null) {
      return null;
    }
    return BookingDeposit(number: _blank(data['number']), amount: Money.normalize(data['amount']), available: Money.normalize(data['available']));
  }

  /// Nomor uang muka, mis. "UM-000003".
  final String? number;

  /// Total DP yang diterima.
  final String amount;

  /// Sisa DP yang belum dipakai nota.
  final String available;
}

class BookingInvoice {
  const BookingInvoice({required this.id, required this.number, this.status});

  static BookingInvoice? fromJson(Object? json) {
    final data = _map(json);
    final id = _int(data?['id']);
    if (data == null || id == null) {
      return null;
    }
    return BookingInvoice(id: id, number: data['number']?.toString() ?? '', status: _blank(data['status']));
  }

  final int id;
  final String number;
  final String? status;
}

/// Tombol yang boleh dipakai untuk satu booking (`can` dari server).
class BookingAbilities {
  const BookingAbilities({this.edit = false, this.checkIn = false, this.complete = false, this.cancel = false, this.noShow = false, this.deposit = false, this.checkout = false});

  factory BookingAbilities.fromJson(Object? json) {
    final data = _map(json) ?? const {};
    return BookingAbilities(
      edit: _bool(data['edit']),
      checkIn: _bool(data['check_in']),
      complete: _bool(data['complete']),
      cancel: _bool(data['cancel']),
      noShow: _bool(data['no_show']),
      deposit: _bool(data['deposit']),
      checkout: _bool(data['checkout']),
    );
  }

  final bool edit;
  final bool checkIn;
  final bool complete;
  final bool cancel;
  final bool noShow;
  final bool deposit;
  final bool checkout;
}

class Booking {
  const Booking({
    required this.id,
    required this.number,
    required this.unit,
    required this.status,
    required this.statusLabel,
    required this.start,
    required this.end,
    required this.timeLabel,
    required this.name,
    this.phone,
    this.guests,
    this.customerId,
    this.service,
    this.quantity,
    this.estimate,
    this.notes,
    this.deposit,
    this.invoice,
    this.cancelReason,
    this.can = const BookingAbilities(),
  });

  /// Null bila data tidak lengkap (tanpa id / jam).
  static Booking? fromJson(Object? json) {
    final data = _map(json);
    final id = _int(data?['id']);
    final start = parseBookingTime(data?['starts_at']);
    final end = parseBookingTime(data?['ends_at']);
    if (data == null || id == null || start == null || end == null) {
      return null;
    }
    final status = data['status']?.toString() ?? BookingStatus.booked;
    return Booking(
      id: id,
      number: data['number']?.toString() ?? '',
      unit: data['unit']?.toString().trim() ?? '',
      status: status,
      statusLabel: _blank(data['status_label']) ?? BookingStatus.label(status),
      start: start,
      end: end,
      timeLabel: _blank(data['time_label']) ?? '${bookingClock(start)}–${bookingClock(end)}',
      name: data['name']?.toString() ?? '',
      phone: _blank(data['phone']),
      guests: _int(data['guests']),
      customerId: _int(data['customer_id']),
      service: BookingService.fromJson(data['service']),
      quantity: data['quantity'] == null ? null : Money.normalize(data['quantity'], 6),
      estimate: data['estimate'] == null ? null : Money.normalize(data['estimate']),
      notes: _blank(data['notes']),
      deposit: BookingDeposit.fromJson(data['deposit']),
      invoice: BookingInvoice.fromJson(data['invoice']),
      cancelReason: _blank(data['cancel_reason']),
      can: BookingAbilities.fromJson(data['can']),
    );
  }

  final int id;
  final String number;
  final String unit;
  final String status;
  final String statusLabel;
  final DateTime start;
  final DateTime end;

  /// "14.00–16.00", beda hari "Sen 30 Nov 14.00 – Sel 1 Des 12.00".
  final String timeLabel;

  /// Pelanggan, atau nama tamu.
  final String name;
  final String? phone;
  final int? guests;
  final int? customerId;
  final BookingService? service;
  final String? quantity;

  /// Harga layanan × jumlah (harga level pelanggan).
  final String? estimate;
  final String? notes;
  final BookingDeposit? deposit;
  final BookingInvoice? invoice;
  final String? cancelReason;
  final BookingAbilities can;

  /// Dipesan atau sedang dipakai.
  bool get isActive => status == BookingStatus.booked || status == BookingStatus.checkedIn;

  /// Batal atau tidak datang (disembunyikan bawaan).
  bool get isCancelled => status == BookingStatus.cancelled || status == BookingStatus.noShow;

  bool get hasDeposit => deposit != null && Money.isPositive(deposit!.amount);

  /// Beririsan dengan rentang [from]–[to].
  bool overlaps(DateTime from, DateTime to) => start.isBefore(to) && end.isAfter(from);
}

/// Jadwal satu tanggal (`GET /pos/bookings?date=`).
class BookingDay {
  const BookingDay({
    required this.date,
    this.dateLabel,
    required this.today,
    required this.now,
    this.label,
    this.units = const [],
    this.bookings = const [],
    this.access,
  });

  factory BookingDay.fromJson(Map<String, dynamic> json, {DateTime? requested}) {
    final now = parseBookingTime(json['now']) ?? DateTime.now();
    final date = DateTime.tryParse(json['date']?.toString() ?? '') ?? requested ?? now;
    final today = DateTime.tryParse(json['today']?.toString() ?? '') ?? now;
    final bookings = [
      for (final item in json['bookings'] as List? ?? const [])
        if (Booking.fromJson(item) case final booking?) booking,
    ]..sort((a, b) => a.start.compareTo(b.start));
    final units = <String>[];
    for (final unit in json['units'] as List? ?? const []) {
      final name = unit?.toString().trim() ?? '';
      if (name.isNotEmpty && !units.contains(name)) {
        units.add(name);
      }
    }
    // Jaga-jaga: unit booking yang tidak ada di daftar tetap punya baris.
    for (final booking in bookings) {
      if (booking.unit.isNotEmpty && !units.contains(booking.unit)) {
        units.add(booking.unit);
      }
    }
    return BookingDay(
      date: DateTime(date.year, date.month, date.day),
      dateLabel: _blank(json['date_label']),
      today: DateTime(today.year, today.month, today.day),
      now: now,
      label: _blank(json['label']),
      units: units,
      bookings: bookings,
      access: json['access'],
    );
  }

  /// Tanggal jadwal (tengah malam).
  final DateTime date;
  final String? dateLabel;

  /// Hari ini & jam sekarang menurut server (jam usaha).
  final DateTime today;
  final DateTime now;

  /// Sebutan unit (Meja, Kamar, ...).
  final String? label;
  final List<String> units;
  final List<Booking> bookings;

  /// `access` mentah: {can_create, can_update, can_deposit, can_checkout}.
  final Object? access;

  bool get isToday => date == today;
}

/// Ringkasan kecil di atas jadwal.
class BookingSummary {
  const BookingSummary({required this.booked, required this.checkedIn, this.freeNow, this.unitCount = 0, this.cancelled = 0});

  /// [now] hanya untuk hari ini: hitung unit yang kosong sekarang.
  factory BookingSummary.of(BookingDay day, {DateTime? now}) {
    final booked = day.bookings.where((booking) => booking.status == BookingStatus.booked).length;
    final checkedIn = day.bookings.where((booking) => booking.status == BookingStatus.checkedIn).length;
    final cancelled = day.bookings.where((booking) => booking.isCancelled).length;
    if (now == null || !day.isToday) {
      return BookingSummary(booked: booked, checkedIn: checkedIn, unitCount: day.units.length, cancelled: cancelled);
    }
    final free = day.units.where((unit) => !unitStatusAt(day.bookings, unit, now).busy).length;
    return BookingSummary(booked: booked, checkedIn: checkedIn, freeNow: free, unitCount: day.units.length, cancelled: cancelled);
  }

  final int booked;
  final int checkedIn;

  /// Unit kosong sekarang (null bila bukan hari ini).
  final int? freeNow;
  final int unitCount;

  /// Batal + tidak datang (sakelar "Yang batal (n)").
  final int cancelled;
}

/// Baris status unit di Jadwal hari ini: titik oranye bila [busy], hijau
/// bila kosong, dan keterangan singkat.
class UnitStatus {
  const UnitStatus({required this.busy, required this.label});

  final bool busy;

  /// "Dipakai s.d. 16.00", "Lewat jam selesai 16.00", "Ditunggu: Budi",
  /// "Berikutnya 18.00", atau "Kosong".
  final String label;
}

/// Status unit pada jam [now] (sama dengan Kasir web): tamu yang sudah
/// datang (mulai ≤ sekarang) = dipakai, juga bila lewat jam selesai; lalu
/// booking yang belum datang pada jam itu = ditunggu; selain itu kosong
/// dengan jam booking berikutnya bila ada.
UnitStatus unitStatusAt(List<Booking> bookings, String unit, DateTime now) {
  final mine = [for (final booking in bookings) if (booking.unit == unit) booking]..sort((a, b) => a.start.compareTo(b.start));
  for (final booking in mine) {
    if (booking.status == BookingStatus.checkedIn && !booking.start.isAfter(now)) {
      return UnitStatus(busy: true, label: booking.end.isAfter(now) ? 'Dipakai s.d. ${bookingClock(booking.end)}' : 'Lewat jam selesai ${bookingClock(booking.end)}');
    }
  }
  for (final booking in mine) {
    if (booking.status == BookingStatus.booked && !booking.start.isAfter(now) && booking.end.isAfter(now)) {
      return UnitStatus(busy: true, label: 'Ditunggu: ${booking.name}');
    }
  }
  for (final booking in mine) {
    if (booking.isActive && booking.start.isAfter(now)) {
      return UnitStatus(busy: false, label: 'Berikutnya ${bookingClock(booking.start)}');
    }
  }
  return const UnitStatus(busy: false, label: 'Kosong');
}

/// Isian form booking (POST / PUT). Semua kunci dikirim; isian kosong =
/// null supaya mengubah booking juga bisa menghapus layanan / pelanggan.
class BookingInput {
  const BookingInput({
    required this.unit,
    required this.start,
    required this.end,
    this.customerId,
    this.guestName,
    this.guestPhone,
    this.guests,
    this.serviceId,
    this.quantity,
    this.notes,
  });

  final String unit;
  final DateTime start;
  final DateTime end;
  final int? customerId;
  final String? guestName;
  final String? guestPhone;
  final int? guests;
  final int? serviceId;
  final String? quantity;
  final String? notes;

  Map<String, dynamic> toJson() => {
        'unit': unit.trim(),
        'starts_at': formatBookingTime(start),
        'ends_at': formatBookingTime(end),
        'customer_id': customerId,
        'guest_name': customerId == null ? cleanNote(guestName, 120) : null,
        'guest_phone': customerId == null ? cleanNote(guestPhone, 40) : null,
        'guests': guests,
        'product_service_id': serviceId,
        'quantity': serviceId == null || quantity == null ? null : Money.normalize(quantity, 6),
        'notes': cleanNote(notes, 1000),
      };
}

/// Satu barang dari `checkout.cart.items`.
class BookingCartItem {
  const BookingCartItem({this.productId, required this.description, required this.quantity, this.unit, required this.unitPrice, this.taxRate = '0.00'});

  factory BookingCartItem.fromJson(Map<String, dynamic> json) => BookingCartItem(
        productId: _int(json['product_id']),
        description: json['description']?.toString() ?? '',
        quantity: Money.normalize(json['quantity'] ?? '1', 6),
        unit: _blank(json['unit']),
        unitPrice: Money.normalize(json['unit_price']),
        taxRate: Money.normalize(json['tax_rate']),
      );

  final int? productId;
  final String description;
  final String quantity;
  final String? unit;
  final String unitPrice;
  final String taxRate;
}

/// Jawaban `POST /pos/bookings/{id}/checkout`: isi keranjang untuk
/// "Bayar di kasir" + booking terbaru.
class BookingCheckout {
  const BookingCheckout({
    required this.bookingId,
    required this.bookingNumber,
    this.customer,
    this.orderLabel,
    this.note,
    this.items = const [],
    this.depositAvailable = '0.00',
    this.booking,
  });

  factory BookingCheckout.fromJson(Map<String, dynamic> json) {
    final cart = _map(json['cart']) ?? const <String, dynamic>{};
    final customer = _map(cart['customer']);
    final customerId = _int(customer?['id']);
    final booking = Booking.fromJson(json['booking']);
    return BookingCheckout(
      bookingId: _int(cart['booking_id']) ?? booking?.id ?? 0,
      bookingNumber: _blank(cart['booking_number']) ?? booking?.number ?? '',
      customer: customer == null || customerId == null
          ? null
          : Customer(
              id: customerId,
              name: customer['name']?.toString() ?? '',
              phone: _blank(customer['phone']),
              levelId: _int(customer['customer_level_id'] ?? customer['level_id']),
              level: _blank(customer['level']),
            ),
      orderLabel: _blank(cart['order_label']),
      note: _blank(cart['note']),
      items: [
        for (final item in cart['items'] as List? ?? const [])
          if (item is Map) BookingCartItem.fromJson(Map<String, dynamic>.from(item)),
      ],
      depositAvailable: Money.normalize(cart['deposit_available']),
      booking: booking,
    );
  }

  final int bookingId;
  final String bookingNumber;

  /// Pelanggan booking (null = tamu tanpa DP dan kasir tidak boleh menambah pelanggan).
  final Customer? customer;

  /// Unit booking (isi meja / unit di keranjang).
  final String? orderLabel;

  /// Catatan nota, mis. "Booking BK-000012 · Kamar 1 · Sen 30 Nov 14.00–16.00".
  final String? note;
  final List<BookingCartItem> items;
  final String depositAvailable;
  final Booking? booking;

  /// Keranjang sudah punya pelanggan lain: tanya dulu sebelum diganti.
  bool needsCustomerConfirm(Cart cart) {
    final current = cart.customer;
    final wanted = customer;
    return wanted != null && current != null && !current.isWalkIn && current.id != wanted.id;
  }
}

/// Baris keranjang dari barang booking. Harga dari server (harga level
/// pelanggan booking) dipakai; bila sama dengan hitungan katalog HP, baris
/// tetap mengikuti harga otomatis (level pelanggan bisa diganti), bila beda
/// atau barangnya tidak ada di katalog HP harga server dikunci (manual).
CartLine bookingCartLine(String key, BookingCartItem item, {Product? catalog, int? levelId}) {
  final id = item.productId;
  final product = catalog ??
      (id == null
          ? null
          : Product(id: id, name: item.description, unit: item.unit ?? 'unit', price: item.unitPrice, taxRate: item.taxRate, type: 'service', kind: 'service'));
  final unit = item.unit ?? product?.unit ?? 'unit';
  final automatic = catalog != null && Money.compare(catalog.priceFor(unit, item.quantity, levelId: levelId), item.unitPrice) == 0;
  return CartLine(
    key: key,
    product: product,
    description: item.description,
    quantity: item.quantity,
    unit: unit,
    unitPrice: item.unitPrice,
    taxRate: item.taxRate,
    manualPrice: !automatic,
  );
}

/// Catatan nota gabungan: catatan lama tetap, catatan booking ditambahkan
/// di baris baru (tidak dobel).
String? mergeBookingNote(String? current, String? note) {
  final existing = cleanNote(current, 1000);
  final added = cleanNote(note, 1000);
  if (added == null) {
    return existing;
  }
  if (existing == null) {
    return added;
  }
  return existing.contains(added) ? existing : cleanNote('$existing\n$added', 1000);
}

/// "Bayar di kasir": barang booking ditambahkan ke keranjang, meja/unit =
/// unit booking, catatan nota = catatan booking, booking ditautkan. Pelanggan
/// diganti ke pelanggan booking bila [takeCustomer] (atau keranjang belum
/// punya pelanggan); [customer] = data pelanggan itu di HP (level, alamat).
Cart applyBookingCheckout(Cart cart, BookingCheckout checkout, {required bool takeCustomer, required String Function() newKey, Customer? customer, Map<int, Product> catalog = const {}}) {
  final bookingCustomer = checkout.customer == null ? null : (customer ?? checkout.customer);
  final keepCurrent = cart.customer != null && !cart.customer!.isWalkIn && !takeCustomer;
  final finalCustomer = bookingCustomer == null || keepCurrent ? cart.customer : bookingCustomer;
  final lines = [
    ...cart.lines,
    for (final item in checkout.items) bookingCartLine(newKey(), item, catalog: item.productId == null ? null : catalog[item.productId], levelId: bookingCustomer?.levelId),
  ];
  final linked = CartBooking(
    id: checkout.bookingId,
    number: checkout.bookingNumber,
    unit: checkout.orderLabel ?? checkout.booking?.unit,
    depositAvailable: checkout.depositAvailable,
    customerId: checkout.customer?.id,
  );
  final next = cart.copyWith(lines: lines, booking: linked, orderLabel: linked.unit, note: mergeBookingNote(cart.note, checkout.note) ?? '');
  return next.withCustomer(finalCustomer);
}
