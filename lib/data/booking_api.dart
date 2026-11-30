import '../core/format.dart';
import '../domain/booking.dart';
import 'api_client.dart';

/// Pesan saat booking dibuka tanpa internet (jadwal & cek bentrok di server).
const bookingOfflineMessage = 'Booking butuh internet. Sambungkan internet lalu coba lagi.';

/// Galat isian dari 422 (`errors.{field}: [pesan]`): pesan pertama per isian.
Map<String, String> bookingFieldErrors(Object error) {
  if (error is! ApiException) {
    return const {};
  }
  final errors = error.data == null ? null : error.data!['errors'];
  if (errors is! Map) {
    return const {};
  }
  return {
    for (final entry in errors.entries)
      if (entry.value is List && (entry.value as List).isNotEmpty)
        entry.key.toString(): (entry.value as List).first.toString()
      else if (entry.value is String)
        entry.key.toString(): entry.value as String,
  };
}

/// Pesan galat booking untuk pengguna: tanpa internet = [bookingOfflineMessage].
String bookingErrorMessage(Object error, {String fallback = 'Terjadi kendala. Coba lagi.'}) {
  if (error is ApiException) {
    return error.offline ? bookingOfflineMessage : error.message;
  }
  return fallback;
}

/// Booking di kasir (`/api/v1/pos/bookings`, online saja).
class BookingApi {
  BookingApi(this.api);

  final ApiClient api;

  /// Jadwal satu tanggal: semua booking yang beririsan dengan tanggal itu.
  Future<BookingDay> day(DateTime date) async => BookingDay.fromJson(await api.get('pos/bookings', query: {'date': isoDate(date)}), requested: date);

  Future<Booking> create(BookingInput input) async => _booking(await api.post('pos/bookings', data: input.toJson()));

  Future<Booking> update(int id, BookingInput input) async => _booking(await api.put('pos/bookings/$id', data: input.toJson()));

  /// Tamu datang (Dipesan → Sedang dipakai).
  Future<Booking> checkIn(int id) async => _booking(await api.post('pos/bookings/$id/check-in'));

  Future<Booking> complete(int id) async => _booking(await api.post('pos/bookings/$id/complete'));

  Future<Booking> noShow(int id) async => _booking(await api.post('pos/bookings/$id/no-show'));

  Future<Booking> cancel(int id, String reason) async => _booking(await api.post('pos/bookings/$id/cancel', data: {'reason': reason.trim()}));

  /// Terima DP: `cash` (masuk laci kasir; [shiftClientUuid] = kasir yang
  /// sedang dibuka di HP ini) atau `transfer` ([accountId] wajib).
  Future<Booking> deposit(int id, {required String amount, required String method, int? accountId, String? shiftClientUuid}) async => _booking(await api.post('pos/bookings/$id/deposit', data: {
        'amount': amount,
        'method': method,
        if (accountId != null) 'account_id': accountId,
        if (shiftClientUuid != null) 'shift_client_uuid': shiftClientUuid,
      }));

  /// Isi keranjang untuk "Bayar di kasir".
  Future<BookingCheckout> checkout(int id) async {
    final data = await api.post('pos/bookings/$id/checkout');
    if (data['cart'] is! Map) {
      throw const ApiException('Jawaban server booking tidak terbaca. Coba lagi.');
    }
    return BookingCheckout.fromJson(data);
  }

  static Booking _booking(Map<String, dynamic> data) {
    final booking = Booking.fromJson(data['booking']);
    if (booking == null) {
      throw const ApiException('Jawaban server booking tidak terbaca. Coba lagi.');
    }
    return booking;
  }
}
