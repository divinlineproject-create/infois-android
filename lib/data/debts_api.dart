import 'package:uuid/uuid.dart';

import '../core/money.dart';
import '../domain/record_models.dart';
import 'api_client.dart';
import 'ops_api.dart';

/// Jenis piutang/hutang (akun pinjaman) di form pinjaman.
class LoanAccountChoice {
  const LoanAccountChoice({required this.id, required this.name, this.code, this.employee = false});

  factory LoanAccountChoice.fromJson(Map<String, dynamic> json) =>
      LoanAccountChoice(id: (json['id'] as num).toInt(), name: json['name']?.toString() ?? '-', code: json['code']?.toString(), employee: json['employee'] == true);

  final int id;
  final String name;
  final String? code;

  /// Piutang karyawan (kasbon): namanya dipilih dari daftar karyawan.
  final bool employee;
}

/// Pilihan form + hak Hutang & Piutang per arah (`GET /ops/debts/options`).
class DebtOptions {
  const DebtOptions({
    this.direction = 'receivable',
    this.loanAccounts = const [],
    this.employees = const [],
    this.cashAccounts = const [],
    this.incomeAccounts = const [],
    this.defaultIncomeAccountId,
    this.customers = const [],
    this.taxName = 'PPN',
    this.taxRate = '0.00',
    this.can = const {},
  });

  factory DebtOptions.fromJson(Map<String, dynamic> json) {
    List<OpsChoice> list(String key) => [for (final item in json[key] as List? ?? const []) if (item is Map) OpsChoice.fromJson(Map<String, dynamic>.from(item))];
    final tax = json['tax'] is Map ? Map<String, dynamic>.from(json['tax'] as Map) : const <String, dynamic>{};
    return DebtOptions(
      direction: json['direction']?.toString() ?? 'receivable',
      loanAccounts: [for (final item in json['loan_accounts'] as List? ?? const []) if (item is Map) LoanAccountChoice.fromJson(Map<String, dynamic>.from(item))],
      employees: [for (final item in json['employees'] as List? ?? const []) if (item != null && item.toString().trim().isNotEmpty) item.toString()],
      cashAccounts: list('cash_accounts'),
      incomeAccounts: list('income_accounts'),
      defaultIncomeAccountId: (json['default_income_account_id'] as num?)?.toInt(),
      customers: list('customers'),
      taxName: tax['name']?.toString() ?? 'PPN',
      taxRate: Money.normalize(tax['rate']),
      can: {for (final entry in (json['can'] as Map? ?? const {}).entries) entry.key.toString(): entry.value == true},
    );
  }

  final String direction;
  final List<LoanAccountChoice> loanAccounts;

  /// Nama karyawan aktif (hanya arah piutang).
  final List<String> employees;
  final List<OpsChoice> cashAccounts;

  /// Jenis pemasukan untuk penjualan bayar nanti (dengan `group`).
  final List<OpsChoice> incomeAccounts;
  final int? defaultIncomeAccountId;
  final List<OpsChoice> customers;
  final String taxName;
  final String taxRate;

  /// `view_documents`, `view_loans`, `record_loan`, `pay_loan`,
  /// `record_document`, `pay_document`, `add_employee`, `add_customer`.
  final Map<String, bool> can;

  bool get receivable => direction == 'receivable';

  bool allows(String ability) => can[ability] ?? false;

  /// Boleh mencatat pinjaman dan ada jenis pinjamannya.
  bool get canRecordLoan => allows('record_loan') && loanAccounts.isNotEmpty;
}

/// Satu baris daftar gabungan: nota/tagihan belum lunas atau pinjaman.
class DebtRow {
  const DebtRow({
    required this.source,
    required this.id,
    this.number,
    this.kindLabel = '',
    this.date,
    this.dueDate,
    this.partyName,
    this.description,
    this.total = '0.00',
    this.balance = '0.00',
    this.status = '',
    this.statusLabel = '',
    this.lastPaidOn,
  });

  factory DebtRow.fromJson(Map<String, dynamic> json) => DebtRow(
        source: json['source']?.toString() ?? 'document',
        id: (json['id'] as num?)?.toInt() ?? 0,
        number: json['number']?.toString(),
        kindLabel: json['kind_label']?.toString() ?? '',
        date: json['date']?.toString(),
        dueDate: json['due_date']?.toString(),
        partyName: json['party_name']?.toString(),
        description: json['description']?.toString(),
        total: Money.normalize(json['total']),
        balance: Money.normalize(json['balance']),
        status: json['status']?.toString() ?? '',
        statusLabel: json['status_label']?.toString() ?? '',
        lastPaidOn: json['last_paid_on']?.toString(),
      );

  /// `document` (invoice/tagihan) atau `loan` (pinjaman).
  final String source;

  /// Id invoice / tagihan / pinjaman (sesuai [source]).
  final int id;
  final String? number;
  final String kindLabel;
  final String? date;
  final String? dueDate;
  final String? partyName;
  final String? description;
  final String total;
  final String balance;

  /// `unpaid`, `partial`, `overdue`, `paid`, `draft`, `void`.
  final String status;
  final String statusLabel;
  final String? lastPaidOn;

  bool get isLoan => source == 'loan';
  bool get open => const {'unpaid', 'partial', 'overdue'}.contains(status);
}

/// Ringkasan di kepala daftar (ikut filter cari/jenis, tanpa filter status).
class DebtSummary {
  const DebtSummary({this.openBalance = '0.00', this.overdueBalance = '0.00', this.openCount = 0});

  factory DebtSummary.fromJson(Object? json) {
    final map = json is Map ? json : const {};
    return DebtSummary(openBalance: Money.normalize(map['open_balance']), overdueBalance: Money.normalize(map['overdue_balance']), openCount: (map['open_count'] as num?)?.toInt() ?? 0);
  }

  final String openBalance;
  final String overdueBalance;
  final int openCount;
}

/// Satu baris riwayat pinjaman: uang keluar/masuk awal, pembayaran, atau
/// pengurangan lewat jurnal (mis. potong gaji).
class LoanHistoryEntry {
  const LoanHistoryEntry({required this.type, required this.label, this.cashId, this.number, this.date, this.status, this.principal = '0.00', this.interest = '0.00'});

  factory LoanHistoryEntry.fromJson(Map<String, dynamic> json) => LoanHistoryEntry(
        type: json['type']?.toString() ?? 'payment',
        label: json['label']?.toString() ?? '',
        cashId: (json['cash_id'] as num?)?.toInt(),
        number: json['number']?.toString(),
        date: json['date']?.toString(),
        status: json['status']?.toString(),
        principal: Money.normalize(json['principal']),
        interest: Money.normalize(json['interest']),
      );

  /// `disbursement`, `payment`, atau `journal`.
  final String type;
  final String label;
  final int? cashId;
  final String? number;
  final String? date;
  final String? status;
  final String principal;
  final String interest;
}

/// Rincian pinjaman (`GET /ops/debts/loans/{id}`).
class LoanDetail {
  const LoanDetail({
    required this.id,
    required this.direction,
    this.number,
    this.partyName = '',
    this.partyKind,
    this.accountName,
    this.kindLabel = '',
    this.date,
    this.dueDate,
    this.amount = '0.00',
    this.paid = '0.00',
    this.balance = '0.00',
    this.isOpening = false,
    this.notes,
    this.cashAccountId,
    this.cashAccountName,
    this.disbursementStatus,
    this.createdBy,
    this.history = const [],
    this.canPay = false,
    this.canDelete = false,
    this.deleteBlocker,
  });

  factory LoanDetail.fromJson(Map<String, dynamic> json) {
    final can = json['can'] is Map ? Map<String, dynamic>.from(json['can'] as Map) : const <String, dynamic>{};
    final account = json['account'] is Map ? json['account'] as Map : null;
    final cash = json['cash_account'] is Map ? json['cash_account'] as Map : null;
    final blocker = can['delete_blocker']?.toString();
    return LoanDetail(
      id: (json['id'] as num).toInt(),
      direction: json['direction']?.toString() ?? 'receivable',
      number: json['number']?.toString(),
      partyName: json['party_name']?.toString() ?? '',
      partyKind: json['party_kind']?.toString(),
      accountName: account?['name']?.toString(),
      kindLabel: json['kind_label']?.toString() ?? '',
      date: json['date']?.toString(),
      dueDate: json['due_date']?.toString(),
      amount: Money.normalize(json['amount']),
      paid: Money.normalize(json['paid']),
      balance: Money.normalize(json['balance']),
      isOpening: json['is_opening'] == true,
      notes: json['notes']?.toString(),
      cashAccountId: (cash?['id'] as num?)?.toInt(),
      cashAccountName: cash?['name']?.toString(),
      disbursementStatus: json['disbursement_status']?.toString(),
      createdBy: json['created_by']?.toString(),
      history: [for (final item in json['history'] as List? ?? const []) if (item is Map) LoanHistoryEntry.fromJson(Map<String, dynamic>.from(item))],
      canPay: can['pay'] == true,
      canDelete: can['delete'] == true,
      deleteBlocker: blocker == null || blocker.isEmpty ? null : blocker,
    );
  }

  final int id;

  /// `receivable` (piutang) atau `payable` (hutang).
  final String direction;
  final String? number;
  final String partyName;

  /// `employee` (kasbon karyawan) atau `other`.
  final String? partyKind;
  final String? accountName;
  final String kindLabel;
  final String? date;
  final String? dueDate;
  final String amount;
  final String paid;
  final String balance;

  /// Saldo yang sudah ada (tanpa uang keluar/masuk dan tanpa jurnal baru).
  final bool isOpening;
  final String? notes;

  /// Kas/bank tempat uang pinjaman keluar/masuk (null untuk saldo yang sudah ada).
  final int? cashAccountId;
  final String? cashAccountName;
  final String? disbursementStatus;
  final String? createdBy;
  final List<LoanHistoryEntry> history;
  final bool canPay;
  final bool canDelete;

  /// Alasan pinjaman tidak bisa dihapus (sudah ada pembayaran, dsb.).
  final String? deleteBlocker;

  bool get receivable => direction == 'receivable';
}

/// Hasil "Penjualan bayar nanti" (`POST /ops/debts/sales`).
class SaleLaterResult {
  const SaleLaterResult({required this.id, this.number, this.status, this.total = '0.00', this.dueDate, this.message});

  final int id;
  final String? number;

  /// `issued` (terbit) atau `draft` (belum berhak menerbitkan invoice).
  final String? status;
  final String total;
  final String? dueDate;
  final String? message;
}

/// Panggilan Hutang & Piutang ke `/api/v1/ops/debts*` dan `/ops/employees`
/// (aplikasi ≥ 1.0.13). Galat aturan pembukuan → 422 `ditolak_pembukuan`.
class DebtsApi {
  const DebtsApi(this.client);

  final ApiClient client;

  static const _uuid = Uuid();

  /// UUID untuk pelanggan baru (idempoten bila simpan diulang).
  static String newClientUuid() => _uuid.v4();

  Future<DebtOptions> options(String direction) async => DebtOptions.fromJson(await client.get('ops/debts/options', query: {'direction': direction}));

  /// Filter: `direction` (wajib), `status` open/paid/all, `source` document/loan, `q`.
  Future<RecordPage<DebtRow>> list(Map<String, String> params, {String? cursor}) async {
    final response = await client.get('ops/debts', query: {...params, if (cursor != null) 'cursor': cursor});
    return RecordPage(
      items: [for (final item in response['data'] as List? ?? const []) if (item is Map) DebtRow.fromJson(Map<String, dynamic>.from(item))],
      nextCursor: response['next_cursor']?.toString(),
      extra: {if (response['summary'] is Map) 'summary': Map<String, dynamic>.from(response['summary'] as Map)},
    );
  }

  Future<LoanDetail> loan(int id) async => LoanDetail.fromJson(Map<String, dynamic>.from((await client.get('ops/debts/loans/$id'))['loan'] as Map));

  Future<({LoanDetail loan, String message})> recordLoan(Map<String, dynamic> data) async {
    final response = await client.post('ops/debts/loans', data: data);
    final loan = LoanDetail.fromJson(Map<String, dynamic>.from(response['loan'] as Map));
    return (loan: loan, message: response['message']?.toString() ?? 'Pinjaman ${loan.number ?? ''} tercatat');
  }

  Future<({LoanDetail loan, String message})> payLoan(int id, Map<String, dynamic> data) async {
    final response = await client.post('ops/debts/loans/$id/payments', data: data);
    return (loan: LoanDetail.fromJson(Map<String, dynamic>.from(response['loan'] as Map)), message: response['message']?.toString() ?? 'Pembayaran tercatat');
  }

  Future<String> deleteLoan(int id) async => (await client.delete('ops/debts/loans/$id'))['message']?.toString() ?? 'Pinjaman dihapus';

  Future<SaleLaterResult> recordSale(Map<String, dynamic> data) async {
    final response = await client.post('ops/debts/sales', data: data);
    final sale = response['sale'] is Map ? Map<String, dynamic>.from(response['sale'] as Map) : const <String, dynamic>{};
    return SaleLaterResult(
      id: (sale['id'] as num?)?.toInt() ?? 0,
      number: sale['number']?.toString(),
      status: sale['status']?.toString(),
      total: Money.normalize(sale['total']),
      dueDate: sale['due_date']?.toString(),
      message: response['message']?.toString(),
    );
  }

  /// Tambah karyawan dari form kasbon; nama yang sudah ada dipakai lagi
  /// (`created` false).
  Future<({String name, bool created})> addEmployee({required String name, String? position, String? phone}) async {
    final response = await client.post('ops/employees', data: {
      'name': name,
      if (position != null && position.isNotEmpty) 'position': position,
      if (phone != null && phone.isNotEmpty) 'phone': phone,
    });
    final employee = response['employee'] is Map ? response['employee'] as Map : const {};
    return (name: employee['name']?.toString() ?? name, created: response['created'] == true);
  }

  /// Pelanggan baru untuk penjualan bayar nanti: item `customer` di
  /// `POST /sync/push` (idempoten per [clientUuid]) → id pelanggan server.
  Future<int> addCustomer({required String name, required String clientUuid, String? phone}) async {
    final response = await client.post('sync/push', data: {
      'items': [
        {
          'type': 'customer',
          'client_uuid': clientUuid,
          'data': {'client_uuid': clientUuid, 'name': name, if (phone != null && phone.isNotEmpty) 'phone': phone},
        },
      ],
    });
    final results = response['results'] as List? ?? const [];
    final result = results.whereType<Map>().where((item) => item['client_uuid']?.toString() == clientUuid).firstOrNull ?? (results.whereType<Map>().firstOrNull ?? const {});
    final id = (result['customer_id'] as num?)?.toInt();
    if (id == null) {
      throw ApiException(result['message']?.toString() ?? 'Pelanggan baru belum bisa disimpan. Coba lagi.', code: 'ditolak');
    }
    return id;
  }
}
