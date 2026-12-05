import '../core/money.dart';
import '../domain/models.dart' show LockedFeature;
import 'api_client.dart';

// Rekonsiliasi Kas & Bank dari HP (aplikasi ≥ 1.0.15):
// `/api/v1/ops/reconciliations/*`. Sama dengan web: isi saldo sebenarnya,
// selisihnya dijurnal ke akun Selisih Rekonsiliasi Kas; salah catat →
// batalkan rekonsiliasi terakhir akun itu.

Map<String, dynamic> _map(Object? value) => value is Map ? Map<String, dynamic>.from(value) : const {};

List<Map<String, dynamic>> _list(Object? value) => [for (final item in value is List ? value : const []) if (item is Map) Map<String, dynamic>.from(item)];

int _int(Object? value) => value is num ? value.toInt() : int.tryParse(value?.toString() ?? '') ?? 0;

String? _text(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

String? _money(Object? value) => value == null ? null : Money.normalize(value);

/// Akun kas/bank dengan saldo di buku hari ini dan rekonsiliasi terakhirnya.
class ReconAccount {
  const ReconAccount({required this.id, required this.name, this.code, this.bookBalance = '0.00', this.lastDate, this.lastActual, this.lastDifference});

  factory ReconAccount.fromJson(Map<String, dynamic> json) {
    final last = _map(json['last']);
    return ReconAccount(
      id: _int(json['id']),
      name: _text(json['name']) ?? '-',
      code: _text(json['code']),
      bookBalance: Money.normalize(json['book_balance']),
      lastDate: _text(last['date']),
      lastActual: _money(last['actual_balance']),
      lastDifference: _money(last['difference']),
    );
  }

  final int id;
  final String name;
  final String? code;
  final String bookBalance;

  /// Tanggal rekonsiliasi terakhir yang masih berlaku (null = belum pernah).
  final String? lastDate;
  final String? lastActual;
  final String? lastDifference;
}

/// `GET ops/reconciliations/options`.
class ReconOptions {
  const ReconOptions({this.accounts = const [], this.defaultAccountId, this.differenceAccount = 'Selisih Rekonsiliasi Kas', this.locked = const {}, this.canCreate = false});

  factory ReconOptions.fromJson(Map<String, dynamic> json) => ReconOptions(
        accounts: [for (final item in _list(json['accounts'])) ReconAccount.fromJson(item)],
        defaultAccountId: json['default_account_id'] == null ? null : _int(json['default_account_id']),
        differenceAccount: _text(json['difference_account']) ?? 'Selisih Rekonsiliasi Kas',
        // PHP mengirim [] bila tidak ada yang dikunci.
        locked: {for (final entry in _map(json['locked']).entries) if (entry.value is Map) entry.key: LockedFeature.fromJson(Map<String, dynamic>.from(entry.value as Map))},
        canCreate: _map(json['can'])['create'] == true,
      );

  final List<ReconAccount> accounts;
  final int? defaultAccountId;

  /// Mis. "7-3000 — Selisih Rekonsiliasi Kas".
  final String differenceAccount;
  final Map<String, LockedFeature> locked;
  final bool canCreate;

  /// Fitur rekonsiliasi dikunci paket langganan.
  LockedFeature? get reconLocked => locked['bank_reconciliation'];
}

/// Satu rekonsiliasi (riwayat).
class Reconciliation {
  const Reconciliation({
    required this.id,
    required this.accountId,
    required this.accountName,
    this.date,
    this.bookBalance,
    this.actualBalance = '0.00',
    this.difference,
    this.status = 'completed',
    this.statusLabel = '',
    this.notes,
    this.journalNumber,
    this.recordedBy,
    this.cancelReason,
    this.canceledBy,
    this.canCancel = false,
    this.cancelBlocker,
  });

  factory Reconciliation.fromJson(Map<String, dynamic> json) {
    final account = _map(json['account']);
    return Reconciliation(
      id: _int(json['id']),
      accountId: _int(account['id']),
      accountName: _text(account['name']) ?? '-',
      date: _text(json['date']),
      bookBalance: _money(json['book_balance']),
      actualBalance: Money.normalize(json['actual_balance']),
      difference: _money(json['difference']),
      status: _text(json['status']) ?? 'completed',
      statusLabel: _text(json['status_label']) ?? '',
      notes: _text(json['notes']),
      journalNumber: _text(json['journal_number']),
      recordedBy: _text(json['recorded_by']),
      cancelReason: _text(json['cancel_reason']),
      canceledBy: _text(json['canceled_by']),
      canCancel: json['can_cancel'] == true,
      cancelBlocker: _text(json['cancel_blocker']),
    );
  }

  final int id;
  final int accountId;
  final String accountName;
  final String? date;

  /// Saldo di buku saat dicatat (null = cara lama).
  final String? bookBalance;
  final String actualBalance;

  /// Sebenarnya − buku: minus = uang kurang, plus = uang lebih.
  final String? difference;
  final String status;
  final String statusLabel;
  final String? notes;
  final String? journalNumber;
  final String? recordedBy;
  final String? cancelReason;
  final String? canceledBy;
  final bool canCancel;
  final String? cancelBlocker;

  bool get canceled => status == 'canceled';
}

/// Panggilan `/api/v1/ops/reconciliations/*`.
class ReconciliationApi {
  const ReconciliationApi(this.client);

  final ApiClient client;

  Future<ReconOptions> options() async => ReconOptions.fromJson(await client.get('ops/reconciliations/options'));

  Future<({List<Reconciliation> items, String? next})> list({int? accountId, String? cursor}) async {
    final response = await client.get('ops/reconciliations', query: {if (accountId != null) 'account_id': accountId, if (cursor != null) 'cursor': cursor});
    return (items: [for (final item in _list(response['data'])) Reconciliation.fromJson(item)], next: _text(response['next_cursor']));
  }

  /// Saldo di buku per tanggal + selisih terhadap [actual] (null = belum diisi).
  Future<({String book, String? difference})> preview({required int accountId, required String date, String? actual}) async {
    final response = await client.get('ops/reconciliations/preview', query: {'account_id': accountId, 'date': date, if (actual != null) 'actual_balance': actual});
    return (book: Money.normalize(response['book_balance']), difference: _money(response['difference']));
  }

  Future<({Reconciliation reconciliation, String message})> record({required int accountId, required String date, required String actual, String? notes}) async {
    final response = await client.post('ops/reconciliations', data: {'account_id': accountId, 'date': date, 'actual_balance': actual, if (notes != null && notes.isNotEmpty) 'notes': notes});
    return (reconciliation: Reconciliation.fromJson(_map(response['reconciliation'])), message: _text(response['message']) ?? 'Rekonsiliasi tercatat.');
  }

  Future<({Reconciliation reconciliation, String message})> cancel(int id, String reason) async {
    final response = await client.post('ops/reconciliations/$id/cancel', data: {'reason': reason});
    return (reconciliation: Reconciliation.fromJson(_map(response['reconciliation'])), message: _text(response['message']) ?? 'Rekonsiliasi dibatalkan.');
  }
}
