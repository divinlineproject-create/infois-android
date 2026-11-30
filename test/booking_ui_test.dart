import 'dart:convert';

import 'package:dio/dio.dart' show RequestOptions;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:infois/app.dart';
import 'package:infois/data/app_storage.dart';
import 'package:infois/data/local_db.dart';
import 'package:infois/domain/cart.dart';
import 'package:infois/domain/models.dart';
import 'package:infois/services/sync_engine.dart';
import 'package:infois/state/pos_state.dart';
import 'package:infois/state/printer_controller.dart';
import 'package:infois/state/session.dart';
import 'package:infois/state/sync_controller.dart';
import 'package:infois/state/workspace.dart';
import 'package:infois/ui/screens/booking_screen.dart';
import 'package:infois/ui/screens/booking_sheets.dart' show bookingDayTitle;
import 'package:infois/ui/screens/kasir_screen.dart';
import 'package:infois/ui/screens/pos_order_panel.dart' show PosOrderPanel;
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

/// Booking di kasir (layar): tombol kalender di bilah kasir sesuai akses,
/// layar Booking {Sebutan} (online saja), Bayar di kasir sampai layar Bayar
/// dengan DP, form dengan pesan bentrok, dan DP tunai ke laci kasir.
void main() {
  setUpAll(() async {
    await initializeDateFormatting('id_ID');
    await preloadEscPosProfile();
  });

  const sewa = Product(id: 3, name: 'Sewa lapangan', unit: 'jam', price: '100000.00', type: 'service', kind: 'service');
  const openAccess = {'enabled': true, 'locked_message': null, 'can_create': true, 'can_update': true, 'can_deposit': true, 'can_checkout': true};

  Map<String, dynamic> bookingJson(String date, {String status = 'booked', Map<String, dynamic>? deposit}) => {
        'id': 12,
        'number': 'BK-000012',
        'unit': 'Kamar 1',
        'status': status,
        'status_label': status == 'booked' ? 'Dipesan' : 'Sedang dipakai',
        'starts_at': '${date}T14:00',
        'ends_at': '${date}T16:00',
        'time_label': '14.00–16.00',
        'name': 'Budi',
        'phone': '0812',
        'guests': 4,
        'customer_id': 5,
        'service': {'id': 3, 'name': 'Sewa lapangan', 'unit': 'jam', 'price': '100000.00'},
        'quantity': '2',
        'estimate': '200000.00',
        'notes': null,
        'deposit': deposit,
        'invoice': null,
        'cancel_reason': null,
        'can': {'edit': true, 'check_in': true, 'complete': true, 'cancel': true, 'no_show': true, 'deposit': true, 'checkout': true},
      };

  Map<String, dynamic> dayJson(String date, {List<Map<String, dynamic>>? bookings}) => {
        'date': date,
        'date_label': 'Senin, 30 Nov 2026',
        'today': date,
        'now': '${date}T15:00',
        'label': 'Kamar',
        'units': ['Kamar 1', 'Kamar 2'],
        'bookings': bookings ?? [bookingJson(date, deposit: {'number': 'UM-000003', 'amount': '100000.00', 'available': '100000.00'})],
        'access': {'can_create': true, 'can_update': true, 'can_deposit': true, 'can_checkout': true},
      };

  late List<RequestOptions> requests;

  Future<(LocalDb, ProviderContainer)> pumpApp(
    WidgetTester tester, {
    Map<String, dynamic>? booking = openAccess,
    Map<String, dynamic> menus = const {'pos': true, 'printer': true, 'add_customer': true},
    Map<String, dynamic>? shift,
    required Map<String, dynamic>? Function(RequestOptions options, Map<String, dynamic>? body) handler,
  }) async {
    requests = [];
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'session': jsonEncode({
        'user': {'id': 1, 'name': 'Sari', 'email': 'sari@tes.id'},
        'tenants': [TenantSummary(id: 1, name: 'Hotel Tes', roleLabel: 'Kasir', menus: Menus.fromJson(menus)).toJson()],
      }),
      'tenant_id': 1,
    });
    FlutterSecureStorage.setMockInitialValues({'auth_token': 'token-tes', 'device_uid': 'hp-tes'});
    final storage = await AppStorage.load();
    final local = (await tester.runAsync(() async {
      final db = await memoryDb();
      await seedMaster(db, menus: menus);
      await db.upsertProducts([sewa]);
      await db.setJson(MetaKeys.tenant, {'id': 1, 'name': 'Hotel Tes', 'prices_include_tax': false, 'sales_tax_name': 'PPN', 'sales_tax_rate': '11.00', 'pos_table_label': 'Kamar', 'pos_tables': ['Kamar 1', 'Kamar 2']});
      await db.setJson(MetaKeys.booking, booking);
      if (shift != null) {
        await db.saveShift(shift);
      }
      return db;
    }))!;
    final server = FakeServer((options, body) {
      requests.add(options);
      return handler(options, body);
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        storageProvider.overrideWithValue(storage),
        localDbOpenerProvider.overrideWithValue((_) async => local),
        apiFactoryProvider.overrideWithValue((_, __, ___, ____) => fakeApi(server)),
        connectivityStreamProvider.overrideWithValue(const Stream.empty()),
        printerTransportProvider.overrideWithValue(FakePrinter()),
      ],
      child: const InfoisApp(),
    ));
    await flush(tester);
    return (local, ProviderScope.containerOf(tester.element(find.byType(KasirScreen))));
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await flush(tester);
  }

  Future<void> done(WidgetTester tester, LocalDb local) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(local.close);
  }

  Iterable<RequestOptions> calls(String path, [String method = 'POST']) => requests.where((options) => options.path == path && options.method == method);

  test('judul tanggal: Hari ini / Besok / tanggal lain', () {
    final today = DateTime(2026, 11, 30);
    expect(bookingDayTitle(today, today), 'Hari ini, Senin 30 Nov');
    expect(bookingDayTitle(DateTime(2026, 12, 1), today), 'Besok, Selasa 1 Des');
    expect(bookingDayTitle(DateTime(2026, 12, 2), today), 'Rabu, 2 Des 2026');
  });

  testWidgets('tombol Booking: server lama = tidak ada; tidak berhak = tidak ada; dikunci paket = gembok + pesan', (tester) async {
    var (local, _) = await pumpApp(tester, booking: null, handler: (_, __) => null);
    expect(find.byKey(const Key('booking-button')), findsNothing);
    expect(find.byKey(const Key('booking-locked')), findsNothing);
    await done(tester, local);

    (local, _) = await pumpApp(tester, booking: {'enabled': false, 'locked_message': null}, handler: (_, __) => null);
    expect(find.byKey(const Key('booking-button')), findsNothing);
    expect(find.byKey(const Key('booking-locked')), findsNothing);
    await done(tester, local);

    (local, _) = await pumpApp(tester, booking: {'enabled': false, 'locked_message': 'Booking tidak tersedia pada paket ini. Tersedia di paket Growth.'}, handler: (_, __) => null);
    await tap(tester, find.byKey(const Key('booking-locked')));
    expect(find.byKey(const Key('locked-feature-dialog')), findsOneWidget);
    expect(find.text('Booking Kamar'), findsOneWidget);
    expect(find.textContaining('Tersedia di paket Growth.'), findsOneWidget);
    expect(calls('pos/bookings', 'GET'), isEmpty, reason: 'Dikunci: layar Booking tidak dibuka.');
    await done(tester, local);
  });

  testWidgets('tanpa internet: pesan jelas + Coba lagi; tersambung: Daftar (HP) dengan kartu booking', (tester) async {
    var online = false;
    final (local, _) = await pumpApp(tester, handler: (options, _) {
      if (options.path == 'pos/bookings' && online) {
        return dayJson(options.queryParameters['date'] as String);
      }
      return null;
    });
    await tap(tester, find.byKey(const Key('booking-button')));
    expect(find.byType(BookingScreen), findsOneWidget);
    expect(find.byKey(const Key('booking-title')), findsOneWidget);
    expect(find.text('Booking Kamar'), findsOneWidget);
    expect(find.text('Booking butuh internet'), findsOneWidget);

    online = true;
    await tap(tester, find.byKey(const Key('booking-retry')));
    expect(find.byKey(const Key('booking-card-12')), findsOneWidget, reason: 'HP: tampilan Daftar bawaan.');
    expect(find.text('Budi'), findsOneWidget);
    expect(find.text('DP Rp 100.000'), findsOneWidget);
    expect(find.text('Tamu datang'), findsOneWidget);
    expect(find.byKey(const Key('booking-show-cancelled')), findsNothing, reason: 'Tanpa booking batal: sakelar tidak tampil.');
    expect(find.textContaining('Hari ini, '), findsOneWidget);

    // Jadwal: unit lengket + status unit hari ini + blok booking.
    await tap(tester, find.text('Jadwal'));
    expect(find.byKey(const Key('booking-block-12')), findsOneWidget);
    expect(find.byKey(const Key('booking-block-dp-12')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('booking-unit-status-Kamar 1')), matching: find.text('Ditunggu: Budi')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('booking-unit-status-Kamar 2')), matching: find.text('Kosong')), findsOneWidget);
    await done(tester, local);
  });

  testWidgets('Bayar di kasir: barang booking + pelanggan + unit masuk keranjang, Bayar memakai sisa setelah DP, booking_id dikirim', (tester) async {
    final (local, container) = await pumpApp(tester, handler: (options, body) {
      final date = options.queryParameters['date'] as String?;
      if (options.path == 'pos/bookings' && date != null) {
        return dayJson(date);
      }
      if (options.path == 'pos/bookings/12/checkout') {
        return {
          'cart': {
            'booking_id': 12,
            'booking_number': 'BK-000012',
            'customer': {'id': 5, 'name': 'Budi', 'phone': '0812', 'customer_level_id': null},
            'order_label': 'Kamar 1',
            'note': 'Booking BK-000012 · Kamar 1 · Sen 30 Nov 14.00–16.00',
            'items': [
              {'product_id': 3, 'description': 'Sewa lapangan', 'quantity': '2', 'unit': 'jam', 'unit_price': '100000.00', 'tax_rate': '0'},
            ],
            'deposit_available': '100000.00',
          },
          'booking': bookingJson('2026-11-30', status: 'checked_in'),
        };
      }
      return null;
    });
    await tap(tester, find.byKey(const Key('booking-button')));
    await tap(tester, find.byKey(const Key('booking-card-12')));
    expect(find.byKey(const Key('booking-detail')), findsOneWidget);
    expect(find.text('Tamu datang'), findsWidgets);
    await tap(tester, find.descendant(of: find.byKey(const Key('booking-detail')), matching: find.byKey(const Key('booking-checkout'))));

    // Kembali ke kasir dengan booking di keranjang.
    expect(find.byType(BookingScreen), findsNothing);
    expect(calls('pos/bookings/12/checkout'), hasLength(1));
    final cart = container.read(cartProvider);
    expect((cart.booking?.number, cart.customer?.id, cart.orderLabel, cart.lines.single.product?.id, cart.lines.single.quantity), ('BK-000012', 5, 'Kamar 1', 3, '2.000000'));
    expect(cart.note, contains('Booking BK-000012'));

    await tap(tester, find.byKey(const Key('open-cart')));
    expect(find.text('Booking BK-000012 · Kamar 1'), findsOneWidget);
    expect(find.byKey(const Key('cart-booking-deposit')), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const Key('order-due')), 200, scrollable: find.descendant(of: find.byType(PosOrderPanel), matching: find.byType(Scrollable)).first);
    expect(find.descendant(of: find.byKey(const Key('order-due')), matching: find.text('Rp 100.000')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('order-booking-deposit')), matching: find.text('-Rp 100.000')), findsOneWidget);
    expect(find.text('Bayar Rp 100.000'), findsOneWidget);

    await tap(tester, find.byKey(const Key('go-pay')));
    expect(find.text('DP booking − Rp 100.000'), findsOneWidget);
    expect(find.text('Sisa bayar'), findsOneWidget);
    expect((tester.widget(find.byKey(const Key('pay-due'))) as Text).data, 'Rp 100.000');
    expect(find.text('Uang pas'), findsOneWidget, reason: 'Nominal cepat dari sisa bayar.');
    await tap(tester, find.byKey(const Key('pay-submit')));
    expect(find.text('Penjualan tersimpan'), findsOneWidget);

    final sale = await tester.runAsync(() async {
      final rows = await local.db.query('outbox', where: "type = 'sale'");
      return Map<String, dynamic>.from(jsonDecode(rows.single['data'] as String) as Map);
    });
    expect((sale!['booking_id'], sale['total'], (sale['payments'] as List).single['amount']), (12, '200000.00', '100000.00'));
    expect(container.read(cartProvider).booking, isNull, reason: 'Setelah bayar: booking lepas dari keranjang.');
    await done(tester, local);
  });

  testWidgets('DP menutup total: satu tombol "Simpan (lunas dengan DP)", penjualan tanpa pembayaran', (tester) async {
    final (local, container) = await pumpApp(tester, handler: (_, __) => null);
    container.read(cartProvider.notifier).load(Cart(
          lines: [CartLine.fromProduct('s', sewa)],
          customer: const Customer(id: 5, name: 'Budi'),
          booking: const CartBooking(id: 12, number: 'BK-000012', unit: 'Kamar 1', depositAvailable: '150000.00', customerId: 5),
        ));
    await tester.pump();
    GoRouter.of(tester.element(find.byType(KasirScreen))).push('/bayar');
    await flush(tester);
    expect(find.byKey(const Key('pay-settled')), findsOneWidget);
    expect(find.text('Simpan (lunas dengan DP)'), findsOneWidget);
    expect(find.text('Tunai'), findsNothing, reason: 'Tanpa pilihan cara bayar.');
    expect(find.byKey(const Key('key-1')), findsNothing, reason: 'Tanpa keypad.');
    expect((tester.widget(find.byKey(const Key('pay-due'))) as Text).data, 'Rp 0');
    await tap(tester, find.byKey(const Key('pay-submit')));
    expect(find.text('Penjualan tersimpan'), findsOneWidget);
    final sale = await tester.runAsync(() async {
      final rows = await local.db.query('outbox', where: "type = 'sale'");
      return Map<String, dynamic>.from(jsonDecode(rows.single['data'] as String) as Map);
    });
    expect((sale!['booking_id'], sale['total']), (12, '100000.00'));
    expect(sale['payments'], isEmpty, reason: 'Lunas dengan DP: tanpa pembayaran.');
    await done(tester, local);
  });

  testWidgets('tablet: Jadwal bawaan; ketuk area kosong = Booking baru dengan unit terisi', (tester) async {
    final (local, _) = await pumpApp(tester, handler: (options, _) {
      final date = options.queryParameters['date'] as String?;
      return options.path == 'pos/bookings' && date != null ? dayJson(date) : null;
    });
    tester.view.physicalSize = const Size(2560, 1600);
    tester.view.devicePixelRatio = 2;
    await flush(tester);
    await tap(tester, find.byKey(const Key('booking-button')));
    expect(find.byKey(const Key('booking-timeline')), findsOneWidget, reason: 'Tablet: Jadwal bawaan.');
    expect(find.byKey(const Key('booking-list')), findsNothing);
    expect(find.byKey(const Key('booking-block-12')), findsOneWidget);
    expect(find.byKey(const Key('booking-summary-free')), findsOneWidget);

    await tester.tap(find.byKey(const Key('booking-row-Kamar 2')));
    await flush(tester);
    expect(find.byKey(const Key('booking-form')), findsOneWidget);
    expect((tester.widget(find.byKey(const Key('booking-unit'))) as TextField).controller!.text, 'Kamar 2');
    await done(tester, local);
  });

  testWidgets('Bayar di kasir ditolak bila keranjang sudah berisi booking lain', (tester) async {
    final (local, container) = await pumpApp(tester, handler: (options, _) {
      final date = options.queryParameters['date'] as String?;
      return options.path == 'pos/bookings' && date != null ? dayJson(date, bookings: [bookingJson(date, status: 'checked_in')]) : null;
    });
    container.read(cartProvider.notifier).load(const Cart(booking: CartBooking(id: 7, number: 'BK-000007', unit: 'Kamar 2')));
    await tester.pump();
    await tap(tester, find.byKey(const Key('booking-button')));
    await tap(tester, find.byKey(const Key('booking-card-checkout-12')));
    expect(find.text('Keranjang sudah berisi booking BK-000007. Bayar atau simpan dulu pesanan itu.'), findsOneWidget);
    expect(calls('pos/bookings/12/checkout'), isEmpty);
    expect(find.byType(BookingScreen), findsOneWidget);
    await done(tester, local);
  });

  testWidgets('form booking: bentrok jadwal dari server tampil di bawah jam', (tester) async {
    final (local, _) = await pumpApp(tester, handler: (options, body) {
      final date = options.queryParameters['date'] as String?;
      if (options.path == 'pos/bookings' && options.method == 'GET' && date != null) {
        return dayJson(date, bookings: const []);
      }
      if (options.path == 'pos/bookings' && options.method == 'POST') {
        return {
          '_status': 422,
          'message': 'Kamar 1 sudah dibooking 14.00–16.00 atas nama Budi.',
          'errors': {
            'starts_at': ['Kamar 1 sudah dibooking 14.00–16.00 atas nama Budi.'],
          },
        };
      }
      return null;
    });
    await tap(tester, find.byKey(const Key('booking-button')));
    expect(find.text('Belum ada booking di tanggal ini'), findsOneWidget);
    await tap(tester, find.byKey(const Key('booking-new')));
    expect(find.byKey(const Key('booking-form')), findsOneWidget);
    expect(find.text('1 hari'), findsOneWidget);
    expect(find.text('Atur jam selesai'), findsOneWidget);

    // Wajib: unit & nama tamu (dicek di HP dulu).
    await tap(tester, find.byKey(const Key('booking-save')));
    expect(find.text('Isi nama kamar.'), findsOneWidget);
    expect(find.text('Isi nama tamu, atau pilih pelanggan.'), findsOneWidget);
    expect(calls('pos/bookings'), isEmpty);

    await tap(tester, find.byKey(const Key('booking-unit-Kamar 1')));
    await tester.enterText(find.byKey(const Key('booking-guest-name')), 'Rina');
    await tap(tester, find.byKey(const Key('booking-hours-2')));
    // Layanan per jam: jumlah otomatis = lama booking.
    await tap(tester, find.byKey(const Key('booking-service')));
    await tap(tester, find.byKey(const Key('booking-service-3')));
    expect((tester.widget(find.byKey(const Key('booking-quantity'))) as TextField).controller!.text, '2');
    await tap(tester, find.byKey(const Key('booking-save')));

    final sent = calls('pos/bookings').single.data as Map;
    expect((sent['unit'], sent['guest_name'], sent['customer_id'], sent['product_service_id'], sent['quantity']), ('Kamar 1', 'Rina', null, 3, '2.000000'));
    expect(find.byKey(const Key('booking-time-error')), findsOneWidget);
    expect(find.text('Kamar 1 sudah dibooking 14.00–16.00 atas nama Budi.'), findsOneWidget);
    expect(find.byKey(const Key('booking-form')), findsOneWidget, reason: 'Form tetap terbuka.');
    await done(tester, local);
  });

  testWidgets('Terima DP tunai: shift_client_uuid dikirim, DP ikut uang laci di HP', (tester) async {
    final shift = {'client_uuid': 's-1', 'opened_at': DateTime.now().toUtc().toIso8601String(), 'closed_at': null, 'opening_cash': '100000.00', 'closing_cash': null, 'cashier': 'Sari', 'server_id': 4};
    final (local, container) = await pumpApp(
      tester,
      menus: const {'pos': true, 'shift': true, 'printer': true},
      shift: shift,
      handler: (options, body) {
        final date = options.queryParameters['date'] as String?;
        if (options.path == 'pos/bookings' && date != null) {
          return dayJson(date, bookings: [bookingJson(date)]);
        }
        if (options.path == 'pos/bookings/12/deposit') {
          return {'booking': bookingJson('2026-11-30', deposit: {'number': 'UM-000004', 'amount': body!['amount'], 'available': body['amount']})};
        }
        return null;
      },
    );
    await tap(tester, find.byKey(const Key('booking-button')));
    await tap(tester, find.byKey(const Key('booking-card-12')));
    await tap(tester, find.byKey(const Key('booking-deposit')));
    expect(find.text('DP tunai masuk ke laci kasir dan dihitung saat tutup kasir.'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('booking-deposit-amount')), '50000');
    await tap(tester, find.byKey(const Key('booking-deposit-submit')));

    expect(calls('pos/bookings/12/deposit').single.data, {'amount': '50000.00', 'method': 'cash', 'shift_client_uuid': 's-1'});
    expect(find.text('DP Rp 50.000 diterima.'), findsOneWidget);
    final summary = await tester.runAsync(() async => (await container.read(posServiceProvider.future))!.shiftSummary((await local.shift('s-1'))!));
    expect((summary!['booking_deposit_cash'], summary['expected_cash']), ('50000.00', '150000.00'));
    await done(tester, local);
  });
}

/// Pump beberapa frame dan beri waktu nyata untuk request & database.
Future<void> flush(WidgetTester tester, {int rounds = 4}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    for (var j = 0; j < 6; j++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }
}
