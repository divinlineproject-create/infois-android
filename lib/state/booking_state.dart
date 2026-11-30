import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/api_client.dart';
import '../data/booking_api.dart';
import '../data/outbox_store.dart';
import '../domain/booking.dart';
import '../domain/models.dart';
import '../services/pos_service.dart';
import 'pos_state.dart';
import 'sync_controller.dart';
import 'workspace.dart';

/// Klien booking kasir untuk perusahaan aktif (null bila belum ada perusahaan).
final bookingApiProvider = Provider<BookingApi?>((ref) {
  final workspace = ref.watch(workspaceProvider).valueOrNull;
  return workspace == null ? null : BookingApi(workspace.api);
});

/// Pekerjaan booking yang menyentuh data HP: DP tunai ke laci kasir dan
/// "Bayar di kasir" (barang booking masuk keranjang).
class BookingActions {
  BookingActions(this.ref);

  final Ref ref;

  BookingApi _api() {
    final api = ref.read(bookingApiProvider);
    if (api == null) {
      throw const ApiException('Data kasir belum siap. Tunggu sinkron selesai.');
    }
    return api;
  }

  /// Terima DP. Kasir yang sedang dibuka di HP ini dikirim sebagai
  /// `shift_client_uuid` (dikirim dulu ke server bila belum); DP tunai juga
  /// dicatat di shift HP supaya ikut "Seharusnya di laci" saat tutup kasir.
  Future<Booking> receiveDeposit(Booking booking, {required String amount, required String method, int? accountId}) async {
    final api = _api();
    final shift = await ref.read(openShiftProvider.future);
    final shiftUuid = shift?['client_uuid'] as String?;
    if (await _shiftPending(shiftUuid)) {
      await _pushQuickly();
    }
    final result = await api.deposit(booking.id, amount: amount, method: method, accountId: method == 'transfer' ? accountId : null, shiftClientUuid: shiftUuid);
    if (method == 'cash' && shiftUuid != null) {
      final service = await ref.read(posServiceProvider.future);
      await service?.addBookingDeposit(shiftUuid, bookingId: booking.id, number: booking.number, amount: amount);
      ref.read(dataVersionProvider.notifier).state++;
    }
    return result;
  }

  /// Buka kasir yang belum sampai di server masih di antrean HP.
  Future<bool> _shiftPending(String? shiftUuid) async {
    final workspace = readyWorkspace(ref);
    if (workspace == null || shiftUuid == null) {
      return false;
    }
    final item = await OutboxStore(workspace.local).find(shiftUuid);
    return item != null && item.status == OutboxStatus.pending;
  }

  Future<void> _pushQuickly() async {
    final sync = ref.read(syncProvider.notifier);
    await sync.refreshPending();
    try {
      await sync.syncNow().timeout(const Duration(seconds: 8));
    } on TimeoutException {
      // Server lambat: DP tetap dicatat; shift menyusul di sinkron berikutnya.
    }
  }

  /// Minta isi keranjang untuk booking ini (online).
  Future<BookingCheckout> checkout(Booking booking) => _api().checkout(booking.id);

  /// Masukkan hasil [checkout] ke keranjang (lihat [applyBookingCheckout]).
  /// Data barang & pelanggan diambil dari katalog HP bila ada.
  Future<void> applyCheckout(BookingCheckout checkout, {required bool takeCustomer}) async {
    final workspace = readyWorkspace(ref);
    var catalog = const <int, Product>{};
    Customer? customer;
    if (workspace != null) {
      try {
        catalog = await workspace.local.productsByIds([
          for (final item in checkout.items)
            if (item.productId != null) item.productId!,
        ]);
        final wanted = checkout.customer;
        final stored = wanted == null ? null : await workspace.local.customerFor(wanted);
        // Level dari server (paling baru), alamat & nama level dari HP.
        customer = stored == null || wanted == null
            ? null
            : Customer(id: wanted.id, name: wanted.name, phone: wanted.phone ?? stored.phone, email: stored.email, address: stored.address, levelId: wanted.levelId, level: wanted.levelId == stored.levelId ? stored.level : wanted.level);
      } on Exception {
        // Data HP belum bisa dibaca: pakai data dari server apa adanya.
      }
    }
    final cart = ref.read(cartProvider);
    ref.read(cartProvider.notifier).load(applyBookingCheckout(cart, checkout, takeCustomer: takeCustomer, newKey: PosService.newUuid, customer: customer, catalog: catalog));
  }
}

final bookingActionsProvider = Provider<BookingActions>(BookingActions.new);
