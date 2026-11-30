import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:infois/data/booking_api.dart';
import 'package:infois/data/api_client.dart';
import 'package:infois/data/local_db.dart';
import 'package:infois/data/outbox_store.dart';
import 'package:infois/domain/booking.dart';
import 'package:infois/domain/cart.dart';
import 'package:infois/domain/master_data.dart';
import 'package:infois/domain/models.dart';
import 'package:infois/services/pos_service.dart';
import 'package:infois/services/printing/receipt_builder.dart';
import 'package:infois/services/sync_engine.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'support/fakes.dart';

/// Booking di kasir (`/pos/bookings`): akses dari sync/pull, data jadwal,
/// "Bayar di kasir" (barang booking ke keranjang, DP mengurangi yang dibayar,
/// `booking_id` di penjualan), dan DP tunai di laci kasir.
void main() {
  setUpAll(() async {
    await initializeDateFormatting('id_ID');
    await preloadEscPosProfile();
  });

  const sewa = Product(id: 3, name: 'Sewa lapangan', unit: 'jam', price: '100000.00', type: 'service', kind: 'service');
  const budi = Customer(id: 5, name: 'Budi', phone: '0812');

  Map<String, dynamic> bookingJson({
    int id = 12,
    String status = 'booked',
    String unit = 'Kamar 1',
    String start = '2026-11-30T14:00',
    String end = '2026-11-30T16:00',
    Map<String, dynamic>? deposit,
    Map<String, dynamic>? can,
  }) =>
      {
        'id': id,
        'number': 'BK-${id.toString().padLeft(6, '0')}',
        'unit': unit,
        'status': status,
        'status_label': BookingStatus.label(status),
        'starts_at': start,
        'ends_at': end,
        'time_label': '14.00–16.00',
        'name': 'Budi',
        'phone': '0812',
        'guests': 4,
        'customer_id': 5,
        'service': {'id': 3, 'name': 'Sewa lapangan', 'unit': 'jam', 'price': '100000.00'},
        'quantity': '2',
        'estimate': '200000.00',
        'notes': 'Bawa raket',
        'deposit': deposit,
        'invoice': null,
        'cancel_reason': null,
        'can': can ?? {'edit': true, 'check_in': true, 'complete': true, 'cancel': true, 'no_show': true, 'deposit': true, 'checkout': true},
      };

  Map<String, dynamic> checkoutJson({Map<String, dynamic>? customer = const {'id': 5, 'name': 'Budi', 'phone': '0812', 'customer_level_id': null}, String deposit = '100000.00', List<Map<String, dynamic>>? items}) => {
        'cart': {
          'booking_id': 12,
          'booking_number': 'BK-000012',
          'customer': customer,
          'order_label': 'Kamar 1',
          'note': 'Booking BK-000012 · Kamar 1 · Sen 30 Nov 14.00–16.00',
          'items': items ??
              [
                {'product_id': 3, 'description': 'Sewa lapangan', 'quantity': '2', 'unit': 'jam', 'unit_price': '100000.00', 'tax_rate': '0'},
              ],
          'deposit_available': deposit,
        },
        'booking': bookingJson(status: 'checked_in', deposit: {'number': 'UM-000003', 'amount': deposit, 'available': deposit}),
      };

  group('akses booking (sync/pull)', () {
    test('kunci booking: tidak ada = null (tombol tidak tampil), enabled, dikunci paket, izin dari jadwal', () {
      expect(BookingAccess.fromJson(null), isNull);
      expect(BookingAccess.fromJson([]), isNull, reason: 'Bentuk lain diabaikan.');

      final open = BookingAccess.fromJson({'enabled': true, 'locked_message': null, 'can_create': true, 'can_update': true, 'can_deposit': false, 'can_checkout': true})!;
      expect((open.enabled, open.locked, open.usable, open.canCreate, open.canDeposit, open.canCheckout), (true, false, true, true, false, true));

      final locked = BookingAccess.fromJson({'enabled': false, 'locked_message': 'Booking tidak tersedia pada paket ini. Tersedia di paket Growth.'})!;
      expect((locked.locked, locked.usable, locked.lockedMessage), (true, false, 'Booking tidak tersedia pada paket ini. Tersedia di paket Growth.'));

      final none = BookingAccess.fromJson({'enabled': false, 'locked_message': ''})!;
      expect((none.locked, none.enabled), (false, false), reason: 'Tidak berhak: tombol tidak tampil.');

      final fresh = open.withPermissions({'can_create': false, 'can_deposit': true});
      expect((fresh.canCreate, fresh.canDeposit, fresh.canUpdate, fresh.enabled), (false, true, true, true));
      expect(open.withPermissions(null).canCreate, isTrue);
      expect(locked.lockOnly.locked, isTrue);
      expect(open.lockOnly.enabled, isFalse, reason: 'Pengguna lain di tablet bersama: hak belum diketahui.');
      expect(BookingAccess.fromJson(open.toJson())!.canCheckout, isTrue);
    });

    test('tarik data menyimpan akses booking; server lama tanpa kunci menghapusnya', () async {
      final local = await memoryDb();
      addTearDown(local.close);
      Map<String, dynamic>? booking = {'enabled': true, 'locked_message': null, 'can_create': true, 'can_update': true, 'can_deposit': true, 'can_checkout': true};
      final server = FakeServer((options, _) => switch (options.path) {
            'sync/pull' => {
                'cursor': 'c1',
                'tenant': {'id': 1, 'name': 'Warung A', 'pos_table_label': 'Kamar'},
                'receipt': {'company': {'name': 'Warung A'}},
                'device': {'id': 3, 'code': 'K1'},
                'menus': {'pos': true},
                'user': {'id': 1, 'name': 'Sari'},
                'products': {'items': [], 'ids': []},
                'customers': {'items': [], 'ids': []},
                'accounts': {'items': [], 'ids': []},
                'warehouses': {'items': [], 'ids': []},
                'number_blocks': [],
                'open_shift': null,
                if (booking != null) 'booking': booking,
              },
            _ => {},
          });
      final engine = SyncEngine(api: fakeApi(server), local: local, outbox: OutboxStore(local));
      await engine.pull(forceFull: true);
      expect(BookingAccess.fromJson(await local.getJson(MetaKeys.booking))?.usable, isTrue);
      expect(TenantSettings.fromJson((await local.getJson(MetaKeys.tenant))!).posTableLabel, 'Kamar');

      booking = null;
      await engine.pull(forceFull: true);
      expect(await local.getJson(MetaKeys.booking), isNull);
    });
  });

  group('data booking', () {
    test('BookingData dari server: jam lokal, layanan, DP, izin; status batal & aktif', () {
      final booking = Booking.fromJson(bookingJson(deposit: {'number': 'UM-000003', 'amount': '100000.00', 'available': '40000.00'}))!;
      expect((booking.id, booking.number, booking.unit, booking.status, booking.statusLabel), (12, 'BK-000012', 'Kamar 1', 'booked', 'Dipesan'));
      expect((booking.start, booking.end), (DateTime(2026, 11, 30, 14), DateTime(2026, 11, 30, 16)));
      expect((booking.service?.name, booking.service?.unit, booking.quantity, booking.estimate), ('Sewa lapangan', 'jam', '2.000000', '200000.00'));
      expect((booking.deposit?.amount, booking.deposit?.available, booking.hasDeposit), ('100000.00', '40000.00', true));
      expect((booking.can.checkIn, booking.can.checkout, booking.isActive, booking.isCancelled), (true, true, true, false));
      expect(booking.overlaps(DateTime(2026, 11, 30, 15), DateTime(2026, 11, 30, 17)), isTrue);
      expect(booking.overlaps(DateTime(2026, 11, 30, 16), DateTime(2026, 11, 30, 17)), isFalse);

      final bare = Booking.fromJson({...bookingJson(status: 'no_show'), 'service': null, 'quantity': null, 'estimate': null, 'customer_id': null, 'phone': null, 'can': null, 'status_label': null})!;
      expect((bare.service, bare.quantity, bare.customerId, bare.phone, bare.hasDeposit), (null, null, null, null, false));
      expect((bare.statusLabel, bare.isCancelled, bare.isActive, bare.can.edit), ('Tidak datang', true, false, false));
      expect(Booking.fromJson({'id': 1}), isNull, reason: 'Tanpa jam: tidak dipakai.');
      expect(parseBookingTime('2026-12-01 09:30'), DateTime(2026, 12, 1, 9, 30));
      expect(formatBookingTime(DateTime(2026, 12, 1, 9, 5)), '2026-12-01 09:05');
      expect(bookingClock(DateTime(2026, 12, 1, 9, 5)), '09.05');
    });

    test('jadwal: urut jam mulai, unit dari daftar + unit booking lain, akses, hari ini', () {
      final day = BookingDay.fromJson({
        'date': '2026-11-30',
        'date_label': 'Senin, 30 Nov 2026',
        'today': '2026-11-30',
        'now': '2026-11-30T15:10',
        'label': 'Kamar',
        'units': ['Kamar 1', 'Kamar 2', 'Kamar 1', ''],
        'bookings': [
          bookingJson(id: 2, unit: 'Aula', start: '2026-11-30T18:00', end: '2026-11-30T20:00'),
          bookingJson(id: 1, status: 'checked_in', start: '2026-11-30T14:00', end: '2026-11-30T16:00'),
          bookingJson(id: 3, status: 'cancelled', unit: 'Kamar 2', start: '2026-11-30T15:00', end: '2026-11-30T16:00'),
        ],
        'access': {'can_create': true, 'can_update': true, 'can_deposit': true, 'can_checkout': false},
      });
      expect(day.units, ['Kamar 1', 'Kamar 2', 'Aula']);
      expect([for (final booking in day.bookings) booking.id], [1, 3, 2]);
      expect((day.isToday, day.now, day.label, day.dateLabel), (true, DateTime(2026, 11, 30, 15, 10), 'Kamar', 'Senin, 30 Nov 2026'));
      expect(const BookingAccess(enabled: true, canCheckout: true).withPermissions(day.access).canCheckout, isFalse);

      // Kamar 1 dipakai, Kamar 2 kosong (booking batal tidak dihitung), Aula kosong sampai booking nanti malam.
      String status(String unit, DateTime at) {
        final value = unitStatusAt(day.bookings, unit, at);
        return '${value.busy ? 'sibuk' : 'kosong'}: ${value.label}';
      }

      expect(status('Kamar 1', day.now), 'sibuk: Dipakai s.d. 16.00');
      expect(status('Kamar 1', DateTime(2026, 11, 30, 16, 20)), 'sibuk: Lewat jam selesai 16.00', reason: 'Tamu belum pulang: tetap dipakai.');
      expect(status('Kamar 2', day.now), 'kosong: Kosong');
      expect(status('Aula', day.now), 'kosong: Berikutnya 18.00');
      expect(status('Aula', DateTime(2026, 11, 30, 18, 30)), 'sibuk: Ditunggu: Budi');
      expect(status('Aula', DateTime(2026, 11, 30, 20)), 'kosong: Kosong');
      final summary = BookingSummary.of(day, now: day.now);
      expect((summary.booked, summary.checkedIn, summary.freeNow, summary.unitCount, summary.cancelled), (1, 1, 2, 3, 1));
      expect(BookingSummary.of(day).freeNow, isNull, reason: 'Kosong sekarang hanya untuk hari ini.');
    });

    test('lama booking → jumlah layanan: jam (boleh pecahan), hari/malam (dibulatkan ke atas, min. 1), satuan lain diisi kasir', () {
      final start = DateTime(2026, 11, 30, 14);
      expect(bookingHoursQuantity(start, DateTime(2026, 11, 30, 16)), '2.000000');
      expect(bookingHoursQuantity(start, DateTime(2026, 11, 30, 15, 30)), '1.500000');
      expect(bookingHoursQuantity(DateTime(2026, 11, 30, 22), DateTime(2026, 12, 1, 1)), '3.000000', reason: 'Lewat tengah malam.');
      expect(bookingHoursQuantity(start, start), '0.000000');
      expect(bookingHoursQuantity(start, DateTime(2026, 11, 30, 13)), '0.000000');
      expect((isHourUnit('jam'), isHourUnit(' Jam '), isHourUnit('pcs'), isHourUnit(null)), (true, true, false, false));
      expect((isDayUnit('malam'), isDayUnit('Hari'), isDayUnit('jam')), (true, true, false));

      expect(bookingServiceQuantity('jam', start, DateTime(2026, 11, 30, 15, 30)), '1.500000');
      // Kamar: 14.00 → besok 12.00 (22 jam) = 1 malam; 2 hari 1 jam = 3 hari; 3 jam = tetap 1.
      expect(bookingServiceQuantity('malam', start, DateTime(2026, 12, 1, 12)), '1.000000');
      expect(bookingServiceQuantity('hari', start, DateTime(2026, 12, 2, 15)), '3.000000');
      expect(bookingServiceQuantity('hari', start, DateTime(2026, 11, 30, 17)), '1.000000');
      expect(bookingServiceQuantity('pcs', start, DateTime(2026, 11, 30, 16)), isNull);
      expect(bookingServiceQuantity('jam', start, start), isNull);
    });

    test('isian form: semua kunci dikirim, tamu hanya tanpa pelanggan, jumlah hanya dengan layanan', () {
      final guest = BookingInput(unit: ' Kamar 1 ', start: DateTime(2026, 11, 30, 22), end: DateTime(2026, 12, 1, 10), guestName: ' Rina ', guestPhone: '0813', guests: 2, notes: '  ').toJson();
      expect(guest, {
        'unit': 'Kamar 1',
        'starts_at': '2026-11-30 22:00',
        'ends_at': '2026-12-01 10:00',
        'customer_id': null,
        'guest_name': 'Rina',
        'guest_phone': '0813',
        'guests': 2,
        'product_service_id': null,
        'quantity': null,
        'notes': null,
      });
      final customer = BookingInput(unit: 'Lapangan A', start: DateTime(2026, 11, 30, 14), end: DateTime(2026, 11, 30, 16), customerId: 5, guestName: 'abaikan', serviceId: 3, quantity: '2').toJson();
      expect((customer['customer_id'], customer['guest_name'], customer['product_service_id'], customer['quantity']), (5, null, 3, '2.000000'));
    });

    test('galat isian 422: pesan pertama per isian; tanpa internet = pesan booking butuh internet', () {
      const clash = ApiException('Kamar 1 sudah dibooking 14.00–16.00 atas nama Budi.', status: 422, data: {
        'message': 'Kamar 1 sudah dibooking 14.00–16.00 atas nama Budi.',
        'errors': {
          'starts_at': ['Kamar 1 sudah dibooking 14.00–16.00 atas nama Budi.'],
          'guest_name': ['Isi nama tamu.', 'lain'],
        },
      });
      expect(bookingFieldErrors(clash), {'starts_at': 'Kamar 1 sudah dibooking 14.00–16.00 atas nama Budi.', 'guest_name': 'Isi nama tamu.'});
      expect(bookingFieldErrors(const ApiException('x')), isEmpty);
      expect(bookingErrorMessage(const ApiException('Tidak ada koneksi internet.', offline: true)), bookingOfflineMessage);
      expect(bookingErrorMessage(const ApiException('Booking sudah selesai.', code: 'booking_gagal')), 'Booking sudah selesai.');
    });
  });

  group('Bayar di kasir', () {
    test('checkout: barang booking masuk keranjang, pelanggan, unit, catatan, booking tertaut', () {
      final checkout = BookingCheckout.fromJson(checkoutJson());
      expect((checkout.bookingId, checkout.bookingNumber, checkout.customer?.id, checkout.orderLabel, checkout.depositAvailable), (12, 'BK-000012', 5, 'Kamar 1', '100000.00'));
      expect(checkout.booking?.status, 'checked_in');

      var key = 0;
      final existing = Cart(lines: [CartLine.fromProduct('a', kopi)], note: 'Tanpa gula');
      final cart = applyBookingCheckout(existing, checkout, takeCustomer: true, newKey: () => 'b${key++}', catalog: {3: sewa});
      expect(cart.lines, hasLength(2), reason: 'Barang lama tetap, barang booking ditambahkan.');
      final line = cart.lines.last;
      expect((line.product?.id, line.description, line.quantity, line.unit, line.unitPrice, line.manualPrice), (3, 'Sewa lapangan', '2.000000', 'jam', '100000.00', false));
      expect((cart.customer?.id, cart.orderLabel, cart.note), (5, 'Kamar 1', 'Tanpa gula\nBooking BK-000012 · Kamar 1 · Sen 30 Nov 14.00–16.00'));
      expect((cart.booking?.id, cart.booking?.number, cart.booking?.unit, cart.booking?.customerId, cart.booking?.label), (12, 'BK-000012', 'Kamar 1', 5, 'Booking BK-000012 · Kamar 1'));

      // Layanan tidak ada di katalog HP: barang dibuat dari data server, harga dikunci.
      final missing = applyBookingCheckout(const Cart(), checkout, takeCustomer: true, newKey: () => 'c');
      expect((missing.lines.single.product?.id, missing.lines.single.manualPrice, missing.lines.single.unitPrice), (3, true, '100000.00'));
      final items = PosService.saleItems(missing, pricesIncludeTax: false);
      expect((items.single['product_id'], items.single['quantity'], items.single['line_total']), (3, '2.000000', '200000.00'));

      // Catatan yang sama tidak dobel.
      expect(mergeBookingNote(cart.note, checkout.note), cart.note);
      expect(mergeBookingNote(null, null), isNull);
    });

    test('pelanggan lain di keranjang: tanya dulu; tetap pelanggan lama = DP tidak dipakai, booking tetap tertaut', () {
      final checkout = BookingCheckout.fromJson(checkoutJson());
      const ani = Customer(id: 7, name: 'Bu Ani');
      final withAni = Cart(lines: [CartLine.fromProduct('a', kopi)], customer: ani);
      expect(checkout.needsCustomerConfirm(withAni), isTrue);
      expect(checkout.needsCustomerConfirm(const Cart(customer: budi)), isFalse);
      expect(checkout.needsCustomerConfirm(const Cart()), isFalse);
      expect(checkout.needsCustomerConfirm(const Cart(customer: Customer(name: 'Pelanggan Umum', isWalkIn: true))), isFalse);

      final kept = applyBookingCheckout(withAni, checkout, takeCustomer: false, newKey: () => 'k', catalog: {3: sewa});
      expect((kept.customer?.id, kept.booking?.id), (7, 12));
      expect(kept.bookingDeposit(kept.totals(pricesIncludeTax: false).total), '0.00');

      // Tamu tanpa data pelanggan: pelanggan keranjang tidak diubah.
      final guest = applyBookingCheckout(const Cart(), BookingCheckout.fromJson(checkoutJson(customer: null, deposit: '0.00', items: const [])), takeCustomer: true, newKey: () => 'g');
      expect((guest.customer, guest.lines.length, guest.booking?.customerId, guest.isEmpty), (null, 0, null, true));
    });

    test('DP & sisa bayar: hanya untuk pelanggan booking, paling banyak sebesar total', () {
      const linked = CartBooking(id: 12, number: 'BK-000012', unit: 'Kamar 1', depositAvailable: '100000.00', customerId: 5);
      final cart = Cart(lines: [CartLine.fromProduct('s', sewa, quantity: '2')], customer: budi, booking: linked);
      final total = cart.totals(pricesIncludeTax: false).total;
      expect((total, cart.bookingDeposit(total), cart.amountDue(total)), ('200000.00', '100000.00', '100000.00'));

      // DP lebih besar dari total: total lunas, sisa 0.
      final small = cart.copyWith(lines: [CartLine.fromProduct('k', kopi)]);
      expect((small.bookingDeposit('18000.00'), small.amountDue('18000.00')), ('18000.00', '0.00'));

      // Pelanggan diganti / dihapus: DP tidak dipakai, booking tetap tertaut.
      final other = cart.withCustomer(const Customer(id: 7, name: 'Bu Ani'));
      expect((other.bookingDeposit(total), other.amountDue(total), other.booking?.id), ('0.00', '200000.00', 12));
      expect(cart.withCustomer(null).bookingDeposit(total), '0.00');
      // Tanpa booking / tamu tanpa pelanggan / tanpa DP: total penuh.
      expect(cart.copyWith(clearBooking: true).amountDue(total), total);
      expect(cart.copyWith(booking: const CartBooking(id: 1, number: 'BK-1', depositAvailable: '50000.00')).bookingDeposit(total), '0.00');
      expect(cart.copyWith(booking: const CartBooking(id: 1, number: 'BK-1', customerId: 5)).bookingDeposit(total), '0.00');
    });

    test('pesanan tersimpan: booking ikut disimpan & dibuka lagi; data lama tanpa booking tetap terbaca', () async {
      final local = await memoryDb();
      addTearDown(local.close);
      await seedMaster(local);
      const linked = CartBooking(id: 12, number: 'BK-000012', unit: 'Kamar 1', depositAvailable: '100000.00', customerId: 5);
      final cart = Cart(lines: [CartLine.fromProduct('s', sewa, quantity: '2')], customer: budi, booking: linked);
      final round = Cart.fromJson(jsonDecode(jsonEncode(cart.toJson())) as Map<String, dynamic>);
      expect((round.booking?.id, round.booking?.number, round.booking?.unit, round.booking?.depositAvailable, round.booking?.customerId), (12, 'BK-000012', 'Kamar 1', '100000.00', 5));
      expect(const Cart().toJson().containsKey('booking'), isFalse, reason: 'Keranjang tanpa booking: bentuk JSON lama.');
      expect(Cart.fromJson({'lines': []}).booking, isNull);
      expect(Cart.fromJson({'booking': {'number': 'x'}}).booking, isNull, reason: 'Tanpa id: dibuang.');

      final store = HeldOrderStore(local);
      final id = await store.save(cart, name: 'Kamar 1', total: '200000.00');
      final held = await store.find(id);
      expect(held!.cart.booking?.id, 12);
      // Dibuka lagi (pelanggan & katalog terbaru): booking tetap.
      expect(held.cart.reopened(customer: budi).booking?.number, 'BK-000012');
    });

    test('penjualan: booking_id ikut dikirim, pembayaran = total − DP, sisa 0 = payments kosong; tanpa booking tidak berubah', () async {
      final local = await memoryDb();
      addTearDown(local.close);
      await seedMaster(local);
      await local.upsertProducts([sewa]);
      final pos = PosService(local: local, user: const SessionUser(id: 1, name: 'Sari', email: 'sari@tes.id'), master: await _master(local));
      const linked = CartBooking(id: 12, number: 'BK-000012', unit: 'Kamar 1', depositAvailable: '100000.00', customerId: 5);
      final cart = Cart(lines: [CartLine.fromProduct('s', sewa, quantity: '2')], customer: budi, booking: linked, orderLabel: 'Kamar 1');

      // Tunai: DP 100.000, sisa 100.000, diterima 150.000.
      final cashSale = await pos.checkout(clientUuid: 'b-1', cart: cart, payment: const PaymentInput(mode: PayMode.cash, cashReceived: '150000'));
      expect((cashSale['total'], cashSale['paid'], cashSale['change'], cashSale['booking_deposit'], cashSale['booking_id']), ('200000.00', '200000.00', '50000.00', '100000.00', 12));
      var push = (await _outbox(local)).last;
      expect(push['booking_id'], 12);
      expect(push['total'], '200000.00');
      final payment = Map<String, dynamic>.from((push['payments'] as List).single as Map)..remove('client_uuid');
      expect(payment, {'method': 'cash', 'amount': '100000.00', 'account_id': 11, 'tendered': '150000.00'});

      // Transfer sisa.
      await pos.checkout(clientUuid: 'b-2', cart: cart, payment: const PaymentInput(mode: PayMode.transfer, transferAccountId: 12));
      push = (await _outbox(local)).last;
      expect(((push['payments'] as List).single as Map)['amount'], '100000.00');

      // DP menutup semua: tanpa pembayaran.
      final settled = cart.copyWith(booking: const CartBooking(id: 12, number: 'BK-000012', depositAvailable: '250000.00', customerId: 5));
      final paidByDeposit = await pos.checkout(clientUuid: 'b-3', cart: settled, payment: const PaymentInput(mode: PayMode.cash));
      push = (await _outbox(local)).last;
      expect(push['payments'], isEmpty);
      expect((push['booking_id'], paidByDeposit['booking_deposit'], paidByDeposit['paid'], paidByDeposit['change']), (12, '200000.00', '200000.00', '0.00'));

      // Pelanggan diganti: DP tidak dipakai, booking tetap tertaut.
      final other = cart.withCustomer(const Customer(id: 7, name: 'Bu Ani'));
      final full = await pos.checkout(clientUuid: 'b-4', cart: other, payment: const PaymentInput(mode: PayMode.cash));
      push = (await _outbox(local)).last;
      expect((push['booking_id'], ((push['payments'] as List).single as Map)['amount'], full.containsKey('booking_deposit')), (12, '200000.00', false));

      // Penjualan tanpa booking: tanpa kunci booking.
      final plain = await pos.checkout(clientUuid: 'p-1', cart: Cart(lines: [CartLine.fromProduct('a', kopi)]), payment: const PaymentInput(mode: PayMode.cash));
      push = (await _outbox(local)).last;
      expect(push.containsKey('booking_id'), isFalse);
      expect(plain.keys.where((key) => key.startsWith('booking')), isEmpty);

      // Struk: baris DP booking, LUNAS; teks WhatsApp juga.
      final builder = await ReceiptBuilder.create();
      const config = ReceiptConfig(companyName: 'Warung Tes');
      final printed = latin1.decode(builder.sale(cashSale, config, width: 58), allowInvalid: true);
      expect(printed, allOf(contains('DP booking'), contains('Bayar - Tunai'), contains('LUNAS')));
      expect(printed, isNot(contains('BELUM LUNAS')));
      expect(latin1.decode(builder.sale(paidByDeposit, config, width: 58), allowInvalid: true), allOf(contains('DP booking'), isNot(contains('Sisa tagihan'))));
      expect(ReceiptBuilder.plainText(cashSale, config), allOf(contains('DP booking: Rp 100.000'), contains('LUNAS')));
      expect(latin1.decode(builder.sale(plain, config, width: 58), allowInvalid: true), isNot(contains('DP booking')));
      // Tagihan sebelum dibayar: DP mengurangi sisa tagihan.
      final bill = latin1.decode(builder.bill(pos.draft(cart), config, width: 58), allowInvalid: true);
      expect(bill, allOf(contains('DP booking'), contains('Sisa tagihan')));
    });

    test('DP tunai masuk laci: dihitung di "Seharusnya di laci" & laporan tutup kasir; nota lunas DP bukan bon', () async {
      final local = await memoryDb();
      addTearDown(local.close);
      await seedMaster(local);
      await local.upsertProducts([sewa]);
      final pos = PosService(local: local, user: const SessionUser(id: 1, name: 'Sari', email: 'sari@tes.id'), master: await _master(local));
      final shift = await pos.openShift('100000');
      final uuid = shift['client_uuid'] as String;

      expect(await pos.addBookingDeposit(uuid, bookingId: 12, number: 'BK-000012', amount: '50000'), isTrue);
      expect(await pos.addBookingDeposit(uuid, bookingId: 12, amount: '0'), isFalse, reason: 'Nominal nol diabaikan.');
      final stored = (await local.shift(uuid))!;
      expect((stored['booking_deposits'] as List).single, containsPair('amount', '50000.00'));

      // Bayar di kasir dengan DP 50.000 (sisa 150.000 tunai).
      const linked = CartBooking(id: 12, number: 'BK-000012', depositAvailable: '50000.00', customerId: 5);
      await pos.checkout(
        clientUuid: 'b-1',
        cart: Cart(lines: [CartLine.fromProduct('s', sewa, quantity: '2')], customer: budi, booking: linked),
        payment: const PaymentInput(mode: PayMode.cash),
        shiftClientUuid: uuid,
      );
      final summary = await pos.shiftSummary((await local.shift(uuid))!);
      expect(
        (summary['sales_total'], summary['cash_total'], summary['booking_deposit_cash'], summary['unpaid_total'], summary['expected_cash']),
        ('200000.00', '150000.00', '50000.00', '0.00', '300000.00'),
      );

      final report = await pos.closeShift((await local.shift(uuid))!, '300000');
      expect((report['difference'], report['booking_deposit_cash']), ('0.00', '50000.00'));
      expect(await pos.addBookingDeposit(uuid, bookingId: 12, amount: '10000'), isFalse, reason: 'Kasir sudah ditutup.');
      final builder = await ReceiptBuilder.create();
      final printed = latin1.decode(builder.shiftReport(report, const ReceiptConfig(companyName: 'Warung Tes'), width: 58), allowInvalid: true);
      expect(printed, allOf(contains('DP booking'), contains('Rp 50.000'), contains('300.000')));

      // Tanpa DP: tidak ada baris DP dan uang laci seperti biasa.
      final plainShift = await pos.openShift('0');
      final plain = await pos.shiftSummary(plainShift);
      expect((plain['booking_deposit_cash'], plain['expected_cash']), ('0.00', '0.00'));
      expect(latin1.decode(builder.shiftReport({...plain, 'closed_at': null}, const ReceiptConfig(companyName: 'Warung Tes'), width: 58), allowInvalid: true), isNot(contains('DP booking')));
    });
  });
}

Future<List<Map<String, dynamic>>> _outbox(LocalDb local) async {
  final rows = await local.db.query('outbox', where: "type = 'sale'", orderBy: 'seq ASC');
  return [for (final row in rows) Map<String, dynamic>.from(jsonDecode(row['data'] as String) as Map)];
}

Future<MasterData> _master(LocalDb local) async {
  final accounts = (await local.getJson(MetaKeys.accounts))!;
  return MasterData(
    tenant: TenantSettings.fromJson((await local.getJson(MetaKeys.tenant))!),
    receipt: ReceiptConfig.fromJson((await local.getJson(MetaKeys.receipt))!),
    accounts: [for (final account in accounts['items'] as List) CashAccount.fromJson(Map<String, dynamic>.from(account as Map))],
    menus: const Menus(pos: true),
    defaultCashId: 11,
    defaultTransferId: 12,
    productCount: 2,
  );
}
