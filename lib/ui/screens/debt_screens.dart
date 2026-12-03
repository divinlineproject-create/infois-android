import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/money.dart';
import '../../data/api_client.dart';
import '../../data/debts_api.dart';
import '../../data/ops_api.dart';
import '../../state/debts_state.dart';
import '../../state/ops_state.dart';
import '../../state/records_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/form_fields.dart';
import '../widgets/report_widgets.dart';
import 'catatan_screen.dart' show FilterChoice, RecordFilterBar, RecordListView, StatusPill;
import 'ops_screens.dart' show LockedNotice, confirmOpsDelete;

/// Pesan galat untuk pengguna (ApiException sudah berbahasa Indonesia).
String _errorText(Object error) => error is ApiException ? error.message : plainError(error);

/// Warna status piutang/hutang (sama dengan web: lunas hijau, jatuh tempo merah).
Color _statusColor(BuildContext context, String status) => switch (status) {
      'paid' => successText(context),
      'overdue' => dangerText(context),
      'draft' || 'void' => mutedText(context),
      _ => warningText(context),
    };

/// Isi form tidak melebar di tablet / HP miring.
EdgeInsets _formPadding(BuildContext context, {double maxWidth = 640}) {
  final width = MediaQuery.sizeOf(context).width;
  final side = width > maxWidth + 32 ? (width - maxWidth) / 2 : 16.0;
  return EdgeInsets.fromLTRB(side, 16, side, 32);
}

DateTime _day(DateTime value) => DateTime(value.year, value.month, value.day);

// ─────────────────────────────────────────────────────── Daftar (Catatan)

/// Catatan › Hutang & Piutang: daftar piutang/hutang + ringkasan sisa.
class DebtsSection extends ConsumerStatefulWidget {
  const DebtsSection({super.key});

  @override
  ConsumerState<DebtsSection> createState() => _DebtsSectionState();
}

class _DebtsSectionState extends ConsumerState<DebtsSection> {
  static const choices = [
    FilterChoice('Belum lunas', {'status': 'open'}),
    FilterChoice('Lunas', {'status': 'paid'}),
    FilterChoice('Semua', {'status': 'all'}),
  ];
  String _direction = 'receivable';
  String _search = '';
  int _choice = 0;

  bool get _receivable => _direction == 'receivable';

  RecordQuery get _query => RecordQuery(RecordSection.debts, {'direction': _direction, 'q': _search, ...choices[_choice].params});

  Future<void> _open(String path) async {
    final changed = await context.push<bool>(path);
    if (changed == true && mounted) {
      refreshDebts(ref);
    }
  }

  /// Pinjaman → rincian pinjaman; nota → rincian penjualan (Terima
  /// pembayaran); tagihan → rincian pembelian (Bayar tagihan).
  void _openRow(DebtRow row) {
    if (row.isLoan) {
      _open('/hutang-piutang/pinjaman/${row.id}');
    } else {
      _open(_receivable ? '/catatan/penjualan/${row.id}' : '/catatan/pembelian/${row.id}');
    }
  }

  @override
  Widget build(BuildContext context) {
    // Pembayaran nota/tagihan dicatat di layar lain: daftar ikut dimuat ulang.
    ref.listen(opsListVersionProvider, (_, __) => ref.invalidate(debtsListProvider));
    final options = ref.watch(debtOptionsProvider(_direction)).valueOrNull;
    final paidFilter = choices[_choice].params['status'] == 'paid';
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
        child: SizedBox(
          width: double.infinity,
          child: SegmentedButton<String>(
            key: const Key('debts-direction'),
            showSelectedIcon: false,
            // HP miring (layar pendek): lebih ringkas supaya daftar lebih lega.
            style: MediaQuery.sizeOf(context).height < 520 ? const ButtonStyle(visualDensity: VisualDensity.compact) : null,
            segments: const [
              ButtonSegment(value: 'receivable', label: Text('Piutang', key: Key('debts-direction-receivable')), icon: Icon(Icons.call_made)),
              ButtonSegment(value: 'payable', label: Text('Hutang', key: Key('debts-direction-payable')), icon: Icon(Icons.call_received)),
            ],
            selected: {_direction},
            onSelectionChanged: (value) => setState(() => _direction = value.first),
          ),
        ),
      ),
      RecordFilterBar(
        sectionKey: 'debts',
        hint: 'Cari nama atau nomor',
        choices: choices,
        withDates: false,
        onChanged: (q, choice, _, __) => setState(() {
          _search = q;
          _choice = choice;
        }),
      ),
      Expanded(
        child: RecordListView<DebtRow>(
          provider: debtsListProvider,
          query: _query,
          emptyTitle: paidFilter ? 'Belum ada yang lunas' : (_receivable ? 'Tidak ada piutang' : 'Tidak ada hutang'),
          emptyMessage: _receivable
              ? 'Kasbon karyawan, uang yang dipinjamkan, dan penjualan yang belum dibayar tampil di sini.'
              : 'Pinjaman yang diterima dan tagihan pemasok yang belum dibayar tampil di sini.',
          header: (context, state) => _header(context, DebtSummary.fromJson(state.extra['summary']), options),
          itemBuilder: (context, row) => _DebtTile(row, onTap: () => _openRow(row)),
          // Ruang untuk tombol "Catat" di pojok bawah.
          footer: (context, state) => const SizedBox(height: 72),
        ),
      ),
    ]);
  }

  Widget _header(BuildContext context, DebtSummary summary, DebtOptions? options) {
    final overdue = Money.isPositive(summary.overdueBalance);
    final actions = <Widget>[
      if (options != null && options.canRecordLoan)
        FilledButton.tonalIcon(
          key: const Key('debts-add-loan'),
          onPressed: () => _open('/hutang-piutang/pinjaman/baru/$_direction'),
          icon: Icon(_receivable ? Icons.call_made : Icons.call_received),
          label: Text(_receivable ? 'Kasbon / pinjamkan uang' : 'Terima pinjaman'),
        ),
      if (options != null && options.allows('record_document'))
        OutlinedButton.icon(
          key: const Key('debts-add-document'),
          onPressed: () => _open(_receivable ? '/hutang-piutang/penjualan/baru' : '/ops/tagihan/baru'),
          icon: Icon(_receivable ? Icons.request_quote_outlined : Icons.inventory_outlined),
          label: Text(_receivable ? 'Penjualan bayar nanti' : 'Pembelian bayar nanti'),
        ),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: StatTile(
              label: _receivable ? 'Piutang belum lunas' : 'Hutang belum lunas',
              value: rupiah(summary.openBalance),
              valueKey: const Key('debts-open-balance'),
              caption: summary.openCount == 0 ? 'Semua sudah lunas' : '${summary.openCount} catatan',
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: StatTile(
              label: 'Lewat jatuh tempo',
              value: rupiah(summary.overdueBalance),
              valueKey: const Key('debts-overdue-balance'),
              color: overdue ? dangerText(context) : null,
              caption: overdue ? (_receivable ? 'Perlu ditagih' : 'Perlu dibayar') : 'Tidak ada yang terlambat',
            ),
          ),
        ]),
        if (actions.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Wrap(spacing: 8, runSpacing: 8, children: actions)),
      ]),
    );
  }
}

/// Baris piutang/hutang: pihak, jenis, nomor, tanggal/jatuh tempo, sisa, status.
class _DebtTile extends StatelessWidget {
  const _DebtTile(this.row, {required this.onTap});

  final DebtRow row;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final due = row.dueDate == null ? null : DateTime.tryParse(row.dueDate!);
    final details = [
      if (row.kindLabel.isNotEmpty) row.kindLabel,
      if ((row.number ?? '').isNotEmpty) row.number!,
      if (row.date != null) dateFromIso(row.date!),
    ].join(' · ');
    final partial = row.open && Money.compare(row.balance, row.total) != 0;
    final second = [
      if (due != null && row.open) 'Jatuh tempo ${dateLabel(due)}',
      if (partial) 'total ${compactRupiah(row.total)}',
    ].join(' · ');
    return ListTile(
      key: Key('debt-${row.source}-${row.id}'),
      onTap: onTap,
      title: Text((row.partyName ?? '').isEmpty ? '-' : row.partyName!, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(details, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
        if (second.isNotEmpty) Text(second, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: row.status == 'overdue' ? dangerText(context) : mutedText(context))),
      ]),
      // Nominal + status di kanan: nama tetap lega di HP sempit.
      trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
        Text(rupiah(row.open ? row.balance : row.total), style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: row.open ? null : mutedText(context))),
        const SizedBox(height: 4),
        StatusPill(row.statusLabel.isEmpty ? row.status : row.statusLabel, color: _statusColor(context, row.status)),
      ]),
    );
  }
}

// ─────────────────────────────────────────────────────── Bagian form

class _FormError extends StatelessWidget {
  const _FormError(this.message, {required this.id});

  final String? message;
  final String id;

  @override
  Widget build(BuildContext context) => message == null
      ? const SizedBox.shrink()
      : Padding(padding: const EdgeInsets.only(top: 12), child: Text(message!, key: Key(id), style: TextStyle(color: dangerText(context), fontWeight: FontWeight.w500)));
}

class _SaveButton extends StatelessWidget {
  const _SaveButton({super.key, required this.label, required this.saving, required this.onPressed});

  final String label;
  final bool saving;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
        onPressed: saving ? null : onPressed,
        child: saving ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white)) : Text(label),
      );
}

/// Tanggal opsional (jatuh tempo): kosong = tidak diatur, × untuk menghapus.
class _OptionalDateField extends StatelessWidget {
  const _OptionalDateField({super.key, required this.label, required this.value, required this.firstDate, required this.onChanged});

  final String label;
  final DateTime? value;
  final DateTime firstDate;
  final ValueChanged<DateTime?> onChanged;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () async {
          final first = _day(firstDate);
          final last = DateTime(DateTime.now().year + 30, 12, 31);
          final initial = value == null || value!.isBefore(first) ? first : value!;
          final picked = await showDatePicker(context: context, initialDate: initial, firstDate: first, lastDate: last);
          if (picked != null) {
            onChanged(picked);
          }
        },
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            prefixIcon: const Icon(Icons.event_outlined),
            suffixIcon: value == null ? null : IconButton(tooltip: 'Hapus tanggal', icon: const Icon(Icons.close), onPressed: () => onChanged(null)),
          ),
          isEmpty: value == null,
          child: Text(value == null ? '' : dateLabel(value!)),
        ),
      );
}

class _NoAccess extends StatelessWidget {
  const _NoAccess({required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) => EmptyState(icon: Icons.lock_outline, title: title, message: message);
}

// ─────────────────────────────────────────────────────── Catat pinjaman

/// Catat pinjaman: [direction] `receivable` (piutang: kasbon karyawan,
/// pinjaman ke orang lain) atau `payable` (hutang: pinjaman bank/orang).
class LoanFormScreen extends ConsumerStatefulWidget {
  const LoanFormScreen({super.key, required this.direction});

  final String direction;

  @override
  ConsumerState<LoanFormScreen> createState() => _LoanFormScreenState();
}

class _LoanFormScreenState extends ConsumerState<LoanFormScreen> {
  int? _accountId;
  int? _cashId;
  final _party = TextEditingController();
  final _amount = TextEditingController();
  final _reference = TextEditingController();
  final _notes = TextEditingController();
  DateTime _date = DateTime.now();
  DateTime? _dueDate;
  bool _opening = false;
  bool _saving = false;
  bool _addingEmployee = false;
  String? _error;

  /// Karyawan yang baru ditambah dari form ini (sebelum pilihan dimuat ulang).
  final List<String> _addedEmployees = [];

  bool get _receivable => widget.direction == 'receivable';

  @override
  void dispose() {
    _party.dispose();
    _amount.dispose();
    _reference.dispose();
    _notes.dispose();
    super.dispose();
  }

  List<String> _employees(DebtOptions options) {
    final seen = <String>{};
    return [
      for (final name in [...options.employees, ..._addedEmployees])
        if (seen.add(name.toLowerCase())) name,
    ];
  }

  Future<void> _pickEmployee(List<String> employees) async {
    final picked = await pickChoice(context, title: 'Karyawan', choices: [for (final (i, name) in employees.indexed) OpsChoice(id: i + 1, name: name)], allowNew: true);
    if (picked != null && mounted) {
      setState(() {
        _party.text = picked.name;
        _error = null;
      });
    }
  }

  /// Tambah karyawan baru (nama, jabatan, No. HP) lalu langsung dipilih.
  Future<void> _addEmployee() async {
    final name = TextEditingController(text: _party.text.trim());
    final position = TextEditingController();
    final phone = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Karyawan baru'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(key: const Key('debts-employee-name'), controller: name, autofocus: true, textCapitalization: TextCapitalization.words, maxLength: 120, decoration: const InputDecoration(labelText: 'Nama karyawan', counterText: '')),
            const SizedBox(height: 12),
            TextField(key: const Key('debts-employee-position'), controller: position, textCapitalization: TextCapitalization.sentences, maxLength: 100, decoration: const InputDecoration(labelText: 'Jabatan (opsional)', hintText: 'Mis. Kasir', counterText: '')),
            const SizedBox(height: 12),
            TextField(key: const Key('debts-employee-phone'), controller: phone, keyboardType: TextInputType.phone, maxLength: 30, decoration: const InputDecoration(labelText: 'No. HP (opsional)', counterText: '')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Batal')),
          FilledButton(key: const Key('debts-employee-save'), onPressed: () => Navigator.pop(dialog, true), child: const Text('Tambah')),
        ],
      ),
    );
    if (ok != true || !mounted) {
      return;
    }
    if (name.text.trim().isEmpty) {
      showMessage(context, 'Isi nama karyawannya.', error: true);
      return;
    }
    setState(() => _addingEmployee = true);
    try {
      final result = await ref.read(debtsApiProvider)!.addEmployee(name: name.text.trim(), position: position.text.trim(), phone: phone.text.trim());
      if (!mounted) {
        return;
      }
      setState(() {
        _addedEmployees.add(result.name);
        _party.text = result.name;
        _error = null;
      });
      showMessage(context, result.created ? 'Karyawan ${result.name} ditambahkan.' : '${result.name} sudah ada di daftar karyawan.');
    } catch (error) {
      if (mounted) {
        showMessage(context, _errorText(error), error: true);
      }
    } finally {
      if (mounted) {
        setState(() => _addingEmployee = false);
      }
    }
  }

  Future<void> _save(LoanAccountChoice? account, int? cashId) async {
    FocusScope.of(context).unfocus();
    final name = _party.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    final amount = rupiahDigits(_amount.text);
    String? problem;
    if (account == null) {
      problem = _receivable ? 'Pilih jenis piutangnya.' : 'Pilih jenis hutangnya.';
    } else if (name.isEmpty) {
      problem = account.employee ? 'Pilih atau ketik nama karyawan.' : (_receivable ? 'Isi nama peminjam.' : 'Isi nama pemberi pinjaman.');
    } else if (name.length > 150) {
      problem = 'Nama terlalu panjang (paling banyak 150 huruf).';
    } else if (!Money.isPositive(amount)) {
      problem = 'Isi jumlah pinjaman.';
    } else if (!_opening && cashId == null) {
      problem = _receivable ? 'Pilih uangnya diambil dari kas/bank mana.' : 'Pilih uangnya masuk ke kas/bank mana.';
    } else if (_dueDate != null && _day(_dueDate!).isBefore(_day(_date))) {
      problem = 'Tanggal jatuh tempo tidak boleh sebelum tanggal pinjaman.';
    }
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final data = <String, dynamic>{
      'direction': widget.direction,
      'loan_account_id': account!.id,
      'party_name': name,
      'date': isoDate(_date),
      if (_dueDate != null) 'due_date': isoDate(_dueDate!),
      'amount': amount,
      if (!_opening) 'account_id': cashId,
      'is_opening': _opening,
      if (!_opening && _reference.text.trim().isNotEmpty) 'reference': _reference.text.trim(),
      if (_notes.text.trim().isNotEmpty) 'notes': _notes.text.trim(),
    };
    try {
      final result = await ref.read(debtsApiProvider)!.recordLoan(data);
      refreshDebts(ref);
      refreshAfterOps(ref);
      if (mounted) {
        showMessage(context, '${result.message}.');
        context.pop(true);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = _errorText(error));
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(debtOptionsProvider(widget.direction));
    return Scaffold(
      appBar: AppBar(title: Text(_receivable ? 'Kasbon / pinjamkan uang' : 'Terima pinjaman')),
      body: value.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => ReportProblem(error: error, what: 'Form pinjaman', onRetry: () => ref.invalidate(debtOptionsProvider(widget.direction))),
        data: (options) {
          if (!options.allows('record_loan')) {
            return const _NoAccess(title: 'Belum bisa mencatat pinjaman', message: 'Anda belum punya hak mencatat pinjaman. Minta pemilik usaha memberi akses.');
          }
          if (options.loanAccounts.isEmpty) {
            return const _NoAccess(title: 'Belum ada jenis pinjaman', message: 'Atur jenis piutang/hutang lewat website Infois (menu Piutang atau Hutang › Atur akun).');
          }
          return _body(context, options);
        },
      ),
    );
  }

  Widget _body(BuildContext context, DebtOptions options) {
    final accountId = _accountId ?? (options.loanAccounts.length == 1 ? options.loanAccounts.single.id : null);
    final account = options.loanAccounts.where((item) => item.id == accountId).firstOrNull;
    final cashId = _cashId ?? (options.cashAccounts.length == 1 ? options.cashAccounts.single.id : null);
    final label = TextStyle(fontSize: 13, color: mutedText(context));
    return ListView(key: const Key('debts-loan-form'), padding: _formPadding(context), children: [
      Text(
        _receivable
            ? 'Uangnya keluar dari kas/bank dan dicatat sebagai piutang. Saat dikembalikan (boleh dicicil), buka pinjamannya lalu Terima pembayaran.'
            : 'Uangnya masuk ke kas/bank dan dicatat sebagai hutang. Saat mencicil, buka pinjamannya lalu Bayar cicilan.',
        style: TextStyle(color: mutedText(context), height: 1.4),
      ),
      const SizedBox(height: 16),
      Text(_receivable ? 'Jenis piutang' : 'Jenis hutang', style: label),
      const SizedBox(height: 6),
      if (options.loanAccounts.length <= 6)
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final item in options.loanAccounts)
            ChoiceChip(
              key: Key('debts-loan-account-${item.id}'),
              label: Text(item.name),
              avatar: item.employee ? const Icon(Icons.badge_outlined, size: 18) : null,
              selected: item.id == accountId,
              onSelected: (_) => setState(() {
                _accountId = item.id;
                _error = null;
              }),
            ),
        ])
      else
        ChoiceField(
          key: const Key('debts-loan-account'),
          label: _receivable ? 'Jenis piutang' : 'Jenis hutang',
          icon: Icons.category_outlined,
          choices: [for (final item in options.loanAccounts) OpsChoice(id: item.id, name: item.name)],
          value: accountId,
          onChanged: (choice) => setState(() => _accountId = choice?.id),
        ),
      const SizedBox(height: 16),
      if (account?.employee ?? false) ..._employeeField(context, options) else
        TextFormField(
          key: const Key('debts-loan-party'),
          controller: _party,
          textCapitalization: TextCapitalization.words,
          maxLength: 150,
          decoration: InputDecoration(
            labelText: _receivable ? 'Nama peminjam' : 'Nama pemberi pinjaman',
            hintText: _receivable ? 'Mis. Pak Budi (tetangga)' : 'Mis. Bank BRI (KUR) atau Pak Budi',
            prefixIcon: const Icon(Icons.person_outline),
            counterText: '',
          ),
        ),
      const SizedBox(height: 12),
      DateField(label: 'Tanggal', value: _date, firstDate: DateTime(2000), onChanged: (value) => setState(() => _date = value)),
      const SizedBox(height: 12),
      RupiahField(key: const Key('debts-loan-amount'), controller: _amount, label: 'Jumlah pinjaman'),
      const SizedBox(height: 4),
      SwitchListTile(
        key: const Key('debts-loan-opening'),
        contentPadding: EdgeInsets.zero,
        title: Text(_receivable ? 'Ini piutang yang sudah ada (uangnya sudah keluar sebelumnya)' : 'Ini hutang yang sudah ada (uangnya sudah diterima sebelumnya)'),
        subtitle: Text(
          _receivable
              ? 'Untuk mencatat piutang lama per orang. Tidak ada uang keluar dari kas sekarang; pengembaliannya nanti tetap dicatat di sini.'
              : 'Untuk mencatat hutang lama per pemberi pinjaman. Tidak ada uang masuk ke kas sekarang; cicilannya nanti tetap dicatat di sini.',
          style: const TextStyle(fontSize: 12),
        ),
        value: _opening,
        onChanged: (value) => setState(() => _opening = value),
      ),
      if (!_opening) ...[
        const SizedBox(height: 4),
        ChoiceField(
          key: const Key('debts-loan-cash'),
          label: _receivable ? 'Uangnya diambil dari' : 'Uangnya masuk ke',
          icon: Icons.account_balance_wallet_outlined,
          choices: options.cashAccounts,
          value: cashId,
          onChanged: (choice) => setState(() => _cashId = choice?.id),
        ),
      ],
      const SizedBox(height: 12),
      _OptionalDateField(
        key: const Key('debts-loan-due'),
        label: _receivable ? 'Dikembalikan paling lambat (opsional)' : 'Lunas paling lambat (opsional)',
        value: _dueDate,
        firstDate: _date,
        onChanged: (value) => setState(() => _dueDate = value),
      ),
      if (!_opening) ...[
        const SizedBox(height: 12),
        TextFormField(controller: _reference, maxLength: 100, decoration: const InputDecoration(labelText: 'No. bukti / perjanjian (opsional)', counterText: '')),
      ],
      const SizedBox(height: 12),
      TextFormField(key: const Key('debts-loan-notes'), controller: _notes, maxLines: 2, maxLength: 1000, decoration: const InputDecoration(labelText: 'Catatan (opsional)', counterText: '')),
      _FormError(_error, id: 'debts-loan-error'),
      const SizedBox(height: 16),
      _SaveButton(key: const Key('debts-loan-save'), label: _receivable ? 'Simpan piutang' : 'Simpan hutang', saving: _saving, onPressed: () => _save(account, cashId)),
    ]);
  }

  /// Nama karyawan: ketik langsung, pilih dari daftar, atau tambah karyawan baru.
  List<Widget> _employeeField(BuildContext context, DebtOptions options) {
    final employees = _employees(options);
    final canAdd = options.allows('add_employee');
    final typed = _party.text.trim().toLowerCase();
    final suggestions = typed.isEmpty || employees.any((name) => name.toLowerCase() == typed) ? const <String>[] : [for (final name in employees) if (name.toLowerCase().contains(typed)) name];
    return [
      TextFormField(
        key: const Key('debts-loan-party'),
        controller: _party,
        textCapitalization: TextCapitalization.words,
        maxLength: 150,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: 'Nama karyawan',
          hintText: 'Ketik nama atau pilih dari daftar',
          prefixIcon: const Icon(Icons.badge_outlined),
          counterText: '',
          suffixIcon: employees.isEmpty ? null : IconButton(key: const Key('debts-employee-pick'), tooltip: 'Pilih dari daftar karyawan', icon: const Icon(Icons.list_alt), onPressed: () => _pickEmployee(employees)),
        ),
      ),
      if (suggestions.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(spacing: 6, runSpacing: 6, children: [
            for (final name in suggestions.take(4))
              ActionChip(
                key: Key('debts-employee-suggest-$name'),
                label: Text(name),
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() {
                  _party.text = name;
                  _party.selection = TextSelection.collapsed(offset: name.length);
                }),
              ),
          ]),
        ),
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text('Pilih karyawan, ketik namanya langsung (otomatis masuk daftar karyawan), atau tambah karyawan baru. Kasbon bisa dipotong dari gaji.', style: TextStyle(fontSize: 12, color: mutedText(context), height: 1.35)),
      ),
      if (canAdd)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('debts-employee-add'),
            onPressed: _addingEmployee ? null : _addEmployee,
            icon: _addingEmployee ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.person_add_alt_1_outlined),
            label: const Text('Tambah karyawan baru'),
          ),
        ),
    ];
  }
}

// ─────────────────────────────────────────────────────── Rincian pinjaman

/// Rincian pinjaman: riwayat, sisa, bayar cicilan, hapus.
class LoanDetailScreen extends ConsumerStatefulWidget {
  const LoanDetailScreen({super.key, required this.id});

  final int id;

  @override
  ConsumerState<LoanDetailScreen> createState() => _LoanDetailScreenState();
}

class _LoanDetailScreenState extends ConsumerState<LoanDetailScreen> {
  LoanDetail? _loan;
  Object? _problem;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = ref.read(debtsApiProvider);
    if (api == null) {
      return;
    }
    try {
      final loan = await api.loan(widget.id);
      if (mounted) {
        setState(() {
          _loan = loan;
          _problem = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _problem = error);
      }
    }
  }

  Future<void> _pay(LoanDetail loan) async {
    final result = await showModalBottomSheet<({LoanDetail loan, String message})>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _LoanPaymentSheet(loan: loan),
    );
    if (result == null || !mounted) {
      return;
    }
    setState(() => _loan = result.loan);
    refreshDebts(ref);
    refreshAfterOps(ref);
    showMessage(context, Money.isPositive(result.loan.balance) ? '${result.message}. Sisa ${rupiah(result.loan.balance)}.' : '${result.message}. Sudah lunas.');
  }

  Future<void> _delete(LoanDetail loan) async {
    if (!await confirmOpsDelete(context, 'pinjaman ${loan.number ?? ''}'.trim())) {
      return;
    }
    try {
      final message = await ref.read(debtsApiProvider)!.deleteLoan(loan.id);
      refreshDebts(ref);
      refreshAfterOps(ref);
      if (mounted) {
        showMessage(context, '$message.');
        context.pop(true);
      }
    } catch (error) {
      if (mounted) {
        showMessage(context, _errorText(error), error: true);
        _load();
      }
    }
  }

  Future<void> _openCash(int id) async {
    await context.push<bool>('/ops/kas/$id');
    if (mounted) {
      _load();
      refreshDebts(ref);
    }
  }

  @override
  Widget build(BuildContext context) {
    final loan = _loan;
    return Scaffold(
      appBar: AppBar(title: Text(loan?.number ?? 'Pinjaman')),
      body: loan == null
          ? (_problem != null ? ReportProblem(error: _problem!, what: 'Pinjaman', onRetry: _load) : const Center(child: CircularProgressIndicator()))
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(key: const Key('debts-loan-detail'), physics: const AlwaysScrollableScrollPhysics(), padding: _formPadding(context, maxWidth: 720), children: _content(context, loan)),
            ),
    );
  }

  List<Widget> _content(BuildContext context, LoanDetail loan) {
    final receivable = loan.receivable;
    final open = Money.isPositive(loan.balance);
    final due = loan.dueDate == null ? null : DateTime.tryParse(loan.dueDate!);
    final overdue = open && due != null && _day(due).isBefore(_day(DateTime.now()));
    final (status, color) = switch ((open, overdue)) {
      (false, _) => ('Lunas', successText(context)),
      (true, true) => ('Lewat jatuh tempo', dangerText(context)),
      _ => (Money.isPositive(loan.paid) ? 'Sebagian' : 'Belum lunas', warningText(context)),
    };
    final notPosted = !loan.isOpening && loan.disbursementStatus != null && loan.disbursementStatus != 'posted';
    final muted = TextStyle(color: mutedText(context));
    Widget info(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 150, child: Text(label, style: muted)),
            Expanded(child: Text(value)),
          ]),
        );
    return [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Text(loan.partyName.isEmpty ? '-' : loan.partyName, key: const Key('debts-loan-name'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
              const SizedBox(width: 8),
              StatusPill(status, color: color),
            ]),
            const SizedBox(height: 4),
            Text([loan.kindLabel, if (loan.number != null) loan.number!].where((part) => part.isNotEmpty).join(' · '), style: muted),
            const Divider(height: 24),
            AmountRow('Jumlah pinjaman', rupiah(loan.amount)),
            AmountRow(receivable ? 'Sudah dikembalikan' : 'Sudah dibayar', rupiah(loan.paid)),
            AmountRow('Sisa', rupiah(loan.balance), key: const Key('debts-loan-balance'), bold: true, large: true, color: open ? warningText(context) : successText(context)),
            const Divider(height: 24),
            if (loan.date != null) info('Tanggal', dateFromIso(loan.date!)),
            if (due != null) info(receivable ? 'Dikembalikan paling lambat' : 'Lunas paling lambat', '${dateLabel(due)}${overdue ? ' (sudah lewat)' : ''}'),
            info(receivable ? 'Uangnya diambil dari' : 'Uangnya masuk ke', loan.isOpening ? 'Saldo yang sudah ada (tanpa uang keluar/masuk sekarang)' : (loan.cashAccountName ?? '-')),
            if ((loan.notes ?? '').isNotEmpty) info('Catatan', loan.notes!),
            if ((loan.createdBy ?? '').isNotEmpty) info('Dicatat oleh', loan.createdBy!),
          ]),
        ),
      ),
      if (notPosted && open && !loan.canPay)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.info_outline, size: 20, color: mutedText(context)),
            const SizedBox(width: 8),
            Expanded(child: Text('Uang ${receivable ? 'keluar' : 'masuk'} pinjaman ini belum dibukukan (masih draf atau menunggu persetujuan). Pembayaran bisa dicatat setelah dibukukan.', style: muted)),
          ]),
        ),
      const SizedBox(height: 16),
      if (loan.canPay)
        FilledButton.icon(
          key: const Key('debts-loan-pay'),
          onPressed: () => _pay(loan),
          icon: const Icon(Icons.payments_outlined),
          label: Text(receivable ? 'Terima pembayaran' : 'Bayar cicilan'),
        ),
      const SectionTitle('Riwayat'),
      Card(
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          if (loan.history.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('Belum ada riwayat.')),
          for (final (i, entry) in loan.history.indexed) ...[
            if (i > 0) const Divider(height: 1),
            _HistoryTile(entry, receivable: receivable, onTap: entry.cashId == null ? null : () => _openCash(entry.cashId!), index: i),
          ],
        ]),
      ),
      const SizedBox(height: 16),
      if (loan.canDelete && loan.deleteBlocker != null) KeyedSubtree(key: const Key('debts-loan-delete-blocked'), child: LockedNotice(loan.deleteBlocker!)),
      if (loan.canDelete && loan.deleteBlocker == null)
        OutlinedButton.icon(
          key: const Key('debts-loan-delete'),
          style: OutlinedButton.styleFrom(foregroundColor: dangerText(context)),
          onPressed: () => _delete(loan),
          icon: const Icon(Icons.delete_outline),
          label: const Text('Hapus pinjaman'),
        ),
    ];
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile(this.entry, {required this.receivable, required this.onTap, required this.index});

  final LoanHistoryEntry entry;
  final bool receivable;
  final VoidCallback? onTap;
  final int index;

  @override
  Widget build(BuildContext context) {
    // Piutang: uang keluar saat dipinjamkan, masuk saat dikembalikan; hutang sebaliknya.
    final incoming = entry.type == 'disbursement' ? !receivable : receivable;
    final color = entry.type == 'journal' ? mutedText(context) : (incoming ? successText(context) : dangerText(context));
    final state = switch (entry.status) {
      'void' => ' · dibatalkan',
      'posted' || null => '',
      _ => ' · belum dibukukan',
    };
    return ListTile(
      key: Key('debts-history-$index'),
      onTap: onTap,
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: color.withValues(alpha: 0.12),
        child: Icon(entry.type == 'journal' ? Icons.receipt_long_outlined : (incoming ? Icons.south_west : Icons.north_east), size: 18, color: color),
      ),
      title: Text(entry.label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
      subtitle: Text('${[if (entry.number != null) entry.number!, if (entry.date != null) dateFromIso(entry.date!)].join(' · ')}$state', style: const TextStyle(fontSize: 12)),
      trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
        Text(rupiah(entry.principal), style: TextStyle(fontWeight: FontWeight.w600, decoration: entry.status == 'void' ? TextDecoration.lineThrough : null)),
        if (Money.isPositive(entry.interest)) Text('+ bunga ${rupiah(entry.interest)}', style: TextStyle(fontSize: 11, color: mutedText(context))),
      ]),
    );
  }
}

/// Catat pembayaran pinjaman (boleh sebagian); jumlah awal = sisa.
class _LoanPaymentSheet extends ConsumerStatefulWidget {
  const _LoanPaymentSheet({required this.loan});

  final LoanDetail loan;

  @override
  ConsumerState<_LoanPaymentSheet> createState() => _LoanPaymentSheetState();
}

class _LoanPaymentSheetState extends ConsumerState<_LoanPaymentSheet> {
  late final _amount = TextEditingController(text: rupiahText(widget.loan.balance));
  final _interest = TextEditingController();
  final _reference = TextEditingController();
  DateTime _date = DateTime.now();
  int? _accountId;
  bool _withInterest = false;
  bool _saving = false;
  String? _error;

  bool get _receivable => widget.loan.receivable;

  @override
  void dispose() {
    _amount.dispose();
    _interest.dispose();
    _reference.dispose();
    super.dispose();
  }

  int? _cashId(DebtOptions options) {
    if (_accountId != null) {
      return _accountId;
    }
    final ids = [for (final account in options.cashAccounts) account.id];
    final own = widget.loan.cashAccountId;
    if (own != null && ids.contains(own)) {
      return own;
    }
    return ids.length == 1 ? ids.single : null;
  }

  Future<void> _save(int? cashId) async {
    FocusScope.of(context).unfocus();
    final amount = rupiahDigits(_amount.text);
    final interest = _withInterest ? rupiahDigits(_interest.text) : '0';
    String? problem;
    if (cashId == null) {
      problem = _receivable ? 'Pilih uangnya diterima di kas/bank mana.' : 'Pilih dibayar dari kas/bank mana.';
    } else if (!Money.isPositive(amount) && !Money.isPositive(interest)) {
      problem = 'Isi jumlah pembayarannya.';
    } else if (Money.compare(amount, widget.loan.balance) > 0) {
      problem = 'Lebih dari sisa pinjaman (${rupiah(widget.loan.balance)}). Isi paling banyak sebesar sisanya.';
    }
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await ref.read(debtsApiProvider)!.payLoan(widget.loan.id, {
        'date': isoDate(_date),
        'account_id': cashId,
        'amount': amount,
        if (Money.isPositive(interest)) 'interest': interest,
        if (_reference.text.trim().isNotEmpty) 'reference': _reference.text.trim(),
      });
      if (mounted) {
        Navigator.pop(context, result);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = _errorText(error));
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final options = ref.watch(debtOptionsProvider(widget.loan.direction)).valueOrNull ?? DebtOptions(direction: widget.loan.direction);
    final cashId = _cashId(options);
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(_receivable ? 'Terima pembayaran' : 'Bayar cicilan', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
          Text('${widget.loan.partyName} · sisa ${rupiah(widget.loan.balance)}. Boleh sebagian (dicicil).', style: TextStyle(color: mutedText(context))),
          const SizedBox(height: 16),
          RupiahField(key: const Key('debts-pay-amount'), controller: _amount, label: _receivable ? 'Jumlah yang dikembalikan' : 'Jumlah cicilan'),
          const SizedBox(height: 12),
          ChoiceField(
            key: const Key('debts-pay-account'),
            label: _receivable ? 'Diterima di' : 'Dibayar dari',
            icon: Icons.account_balance_wallet_outlined,
            choices: options.cashAccounts,
            value: cashId,
            onChanged: (choice) => setState(() => _accountId = choice?.id),
          ),
          const SizedBox(height: 12),
          DateField(label: 'Tanggal bayar', value: _date, firstDate: DateTime(2000), onChanged: (value) => setState(() => _date = value)),
          const SizedBox(height: 8),
          if (_withInterest)
            RupiahField(
              key: const Key('debts-pay-interest'),
              controller: _interest,
              label: 'Bunga / biaya tambahan',
              helper: _receivable ? 'Dicatat sebagai pendapatan bunga, tidak mengurangi sisa pinjaman.' : 'Dicatat sebagai biaya bunga, tidak mengurangi sisa pinjaman.',
            )
          else
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(key: const Key('debts-pay-add-interest'), onPressed: () => setState(() => _withInterest = true), icon: const Icon(Icons.add), label: const Text('Ada bunga / biaya tambahan')),
            ),
          const SizedBox(height: 8),
          TextField(controller: _reference, maxLength: 100, decoration: const InputDecoration(labelText: 'No. bukti (opsional)', counterText: '')),
          _FormError(_error, id: 'debts-pay-error'),
          const SizedBox(height: 16),
          _SaveButton(key: const Key('debts-pay-save'), label: 'Simpan pembayaran', saving: _saving, onPressed: () => _save(cashId)),
        ]),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────── Penjualan bayar nanti

class _SaleLine {
  _SaleLine()
      : description = TextEditingController(),
        amount = TextEditingController();

  int? accountId;
  final TextEditingController description;
  final TextEditingController amount;

  void dispose() {
    description.dispose();
    amount.dispose();
  }
}

/// Penjualan bayar nanti (piutang pelanggan tanpa kasir): terbit sebagai
/// invoice belum lunas, dibayar nanti lewat "Terima pembayaran".
class SaleLaterFormScreen extends ConsumerStatefulWidget {
  const SaleLaterFormScreen({super.key});

  @override
  ConsumerState<SaleLaterFormScreen> createState() => _SaleLaterFormScreenState();
}

class _SaleLaterFormScreenState extends ConsumerState<SaleLaterFormScreen> {
  final _form = GlobalKey<FormState>();
  OpsChoice? _customer;

  /// UUID pelanggan baru (tetap sama bila simpan diulang).
  String? _newCustomerUuid;
  DateTime _date = DateTime.now();

  /// Jatuh tempo: 7/14/30 hari setelah tanggal, atau tanggal pilihan (-1).
  int _dueDays = 14;
  DateTime? _dueDate;
  final List<_SaleLine> _lines = [_SaleLine()];
  final _notes = TextEditingController();
  bool _hasTax = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _notes.dispose();
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  DateTime get _due => _dueDays >= 0 ? DateTime(_date.year, _date.month, _date.day + _dueDays) : (_dueDate ?? _day(_date));

  int? _accountOf(_SaleLine line, DebtOptions options) {
    if (line.accountId != null) {
      return line.accountId;
    }
    final fallback = options.defaultIncomeAccountId;
    return fallback != null && options.incomeAccounts.any((account) => account.id == fallback) ? fallback : null;
  }

  String get _subtotal => Money.add([for (final line in _lines) rupiahDigits(line.amount.text)]);

  String _tax(DebtOptions options) => _hasTax ? Money.add([for (final line in _lines) Money.percent(rupiahDigits(line.amount.text), options.taxRate)]) : '0.00';

  Future<void> _save(DebtOptions options) async {
    FocusScope.of(context).unfocus();
    final valid = _form.currentState!.validate();
    String? problem;
    if (_customer == null) {
      problem = 'Pilih pelanggan yang belum membayar.';
    } else if (_lines.any((line) => _accountOf(line, options) == null)) {
      problem = 'Pilih jenis pemasukan di setiap baris.';
    } else if (!valid) {
      problem = 'Isi jumlah di setiap baris.';
    } else if (_due.isBefore(_day(_date))) {
      problem = 'Jatuh tempo tidak boleh sebelum tanggal penjualan.';
    }
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final api = ref.read(debtsApiProvider)!;
    try {
      var customer = _customer!;
      if (customer.id == 0) {
        final id = await api.addCustomer(name: customer.name, clientUuid: _newCustomerUuid ??= DebtsApi.newClientUuid());
        customer = OpsChoice(id: id, name: customer.name);
        if (mounted) {
          setState(() => _customer = customer);
        }
      }
      final result = await api.recordSale({
        'customer_id': customer.id,
        'date': isoDate(_date),
        'due_date': isoDate(_due),
        'lines': [
          for (final line in _lines)
            {
              'account_id': _accountOf(line, options),
              if (line.description.text.trim().isNotEmpty) 'description': line.description.text.trim(),
              'amount': rupiahDigits(line.amount.text),
            },
        ],
        'has_tax': _hasTax && Money.isPositive(options.taxRate),
        if (_notes.text.trim().isNotEmpty) 'notes': _notes.text.trim(),
      });
      refreshDebts(ref);
      refreshAfterOps(ref);
      if (mounted) {
        showMessage(context, result.message ?? 'Penjualan ${result.number ?? ''} tercatat.');
        context.pop(true);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = _errorText(error));
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(debtOptionsProvider('receivable'));
    return Scaffold(
      appBar: AppBar(title: const Text('Penjualan bayar nanti')),
      body: value.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => ReportProblem(error: error, what: 'Form penjualan', onRetry: () => ref.invalidate(debtOptionsProvider('receivable'))),
        data: (options) => options.allows('record_document')
            ? _body(context, options)
            : const _NoAccess(title: 'Belum bisa mencatat penjualan', message: 'Anda belum punya hak mencatat penjualan (invoice). Minta pemilik usaha memberi akses.'),
      ),
    );
  }

  Widget _body(BuildContext context, DebtOptions options) {
    final customers = [...options.customers, if (_customer != null && !options.customers.any((item) => item.id == _customer!.id)) _customer!];
    final taxed = Money.isPositive(options.taxRate);
    final tax = _tax(options);
    return Form(
      key: _form,
      child: ListView(key: const Key('debts-sale-form'), padding: _formPadding(context), children: [
        Text('Dicatat sebagai invoice yang belum dibayar. Saat pelanggan membayar (boleh sebagian), buka penjualannya lalu Terima pembayaran.', style: TextStyle(color: mutedText(context), height: 1.4)),
        const SizedBox(height: 16),
        ChoiceField(
          key: const Key('debts-sale-customer'),
          label: 'Pelanggan',
          icon: Icons.person_outline,
          choices: customers,
          value: _customer?.id,
          allowNew: options.allows('add_customer'),
          onChanged: (choice) => setState(() {
            _customer = choice;
            _error = null;
            if (choice?.id == 0) {
              _newCustomerUuid = DebtsApi.newClientUuid();
            }
          }),
        ),
        if (_customer?.id == 0) Padding(padding: const EdgeInsets.only(top: 4), child: Text('Pelanggan baru, ikut disimpan bersama penjualan ini.', style: TextStyle(fontSize: 12, color: mutedText(context)))),
        const SizedBox(height: 12),
        DateField(label: 'Tanggal penjualan', value: _date, onChanged: (value) => setState(() => _date = value)),
        const SizedBox(height: 12),
        Text('Dibayar paling lambat', style: TextStyle(fontSize: 13, color: mutedText(context))),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          for (final days in const [7, 14, 30])
            ChoiceChip(key: Key('debts-sale-due-$days'), label: Text('$days hari'), selected: _dueDays == days, onSelected: (_) => setState(() => _dueDays = days)),
          ActionChip(
            key: const Key('debts-sale-due-pick'),
            avatar: const Icon(Icons.event_outlined, size: 18),
            label: Text(dateLabel(_due)),
            onPressed: () async {
              final first = _day(_date);
              final picked = await showDatePicker(context: context, initialDate: _due.isBefore(first) ? first : _due, firstDate: first, lastDate: DateTime(DateTime.now().year + 5, 12, 31));
              if (picked != null && mounted) {
                setState(() {
                  _dueDays = -1;
                  _dueDate = picked;
                });
              }
            },
          ),
        ]),
        const SizedBox(height: 16),
        for (final (i, line) in _lines.indexed) _lineCard(context, options, i, line),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(key: const Key('debts-sale-add-line'), onPressed: () => setState(() => _lines.add(_SaleLine())), icon: const Icon(Icons.add), label: const Text('Tambah baris')),
        ),
        if (taxed)
          SwitchListTile(
            key: const Key('debts-sale-tax'),
            contentPadding: EdgeInsets.zero,
            title: Text('Kena ${options.taxName} (${percentLabel(options.taxRate)}%)'),
            value: _hasTax,
            onChanged: (value) => setState(() => _hasTax = value),
          ),
        const SizedBox(height: 8),
        TextFormField(controller: _notes, maxLines: 2, maxLength: 1000, decoration: const InputDecoration(labelText: 'Catatan (opsional)', counterText: '')),
        const SizedBox(height: 16),
        if (_hasTax && taxed) ...[
          AmountRow('Subtotal', rupiah(_subtotal)),
          AmountRow(options.taxName, rupiah(tax)),
        ],
        AmountRow('Total', rupiah(Money.add([_subtotal, tax])), key: const Key('debts-sale-total'), bold: true, large: true),
        _FormError(_error, id: 'debts-sale-error'),
        const SizedBox(height: 16),
        _SaveButton(key: const Key('debts-sale-save'), label: 'Simpan penjualan', saving: _saving, onPressed: () => _save(options)),
      ]),
    );
  }

  Widget _lineCard(BuildContext context, DebtOptions options, int index, _SaleLine line) => Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(children: [
            Row(children: [
              Expanded(
                child: ChoiceField(
                  key: Key('debts-sale-income-$index'),
                  label: 'Jenis pemasukan',
                  icon: Icons.category_outlined,
                  choices: options.incomeAccounts,
                  value: _accountOf(line, options),
                  onChanged: (choice) => setState(() => line.accountId = choice?.id),
                ),
              ),
              if (_lines.length > 1)
                IconButton(
                  key: Key('debts-sale-remove-$index'),
                  tooltip: 'Hapus baris',
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => _lines.removeAt(index).dispose()),
                ),
            ]),
            const SizedBox(height: 10),
            TextFormField(key: Key('debts-sale-desc-$index'), controller: line.description, maxLength: 255, decoration: const InputDecoration(labelText: 'Keterangan (opsional)', hintText: 'Mis. Katering arisan', counterText: '')),
            const SizedBox(height: 10),
            RupiahField(
              key: Key('debts-sale-amount-$index'),
              controller: line.amount,
              label: 'Jumlah',
              onChanged: (_) => setState(() {}),
              validator: (value) => Money.isPositive(rupiahDigits(value ?? '')) ? null : 'Isi jumlahnya.',
            ),
          ]),
        ),
      );
}
