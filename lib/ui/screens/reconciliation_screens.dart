import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/money.dart';
import '../../data/api_client.dart';
import '../../data/ops_api.dart' show OpsChoice;
import '../../data/reconciliation_api.dart';
import '../../state/ops_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/form_fields.dart';
import '../widgets/report_widgets.dart';
import 'catatan_screen.dart' show StatusPill;
import 'ops_screens.dart' show LockedNotice;

// Rekonsiliasi Kas & Bank (aplikasi ≥ 1.0.15), sama dengan web: hitung uang
// di laci / lihat saldo rekening, isi saldo sebenarnya; selisihnya masuk
// laba rugi lewat akun Selisih Rekonsiliasi Kas.

String _errorText(Object error) => error is ApiException ? error.message : plainError(error);

/// "Cocok" / "Kurang Rp …" / "Lebih Rp …" untuk selisih (sebenarnya − buku).
String reconDifferenceLabel(String? difference) {
  if (difference == null) {
    return '-';
  }
  return switch (Money.compare(difference, '0')) {
    0 => 'Cocok',
    < 0 => 'Kurang ${rupiah(Money.sub('0', difference))}',
    _ => 'Lebih ${rupiah(difference)}',
  };
}

Color _differenceColor(BuildContext context, String? difference) => difference == null || Money.isZero(difference)
    ? mutedText(context)
    : (Money.compare(difference, '0') < 0 ? dangerText(context) : successText(context));

/// Daftar akun kas/bank (saldo di buku + rekonsiliasi terakhir) dan riwayat.
class ReconciliationScreen extends ConsumerStatefulWidget {
  const ReconciliationScreen({super.key});

  @override
  ConsumerState<ReconciliationScreen> createState() => _ReconciliationScreenState();
}

class _ReconciliationScreenState extends ConsumerState<ReconciliationScreen> {
  final List<Reconciliation> _items = [];
  String? _next;
  bool _loading = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    Future.microtask(() => _load(reset: true));
  }

  Future<void> _load({bool reset = false}) async {
    final api = ref.read(reconciliationApiProvider);
    if (api == null || _loading) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await api.list(cursor: reset ? null : _next);
      if (!mounted) {
        return;
      }
      setState(() {
        if (reset) {
          _items.clear();
        }
        _items.addAll(page.items);
        _next = page.next;
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _refresh() async {
    ref.invalidate(reconOptionsProvider);
    await _load(reset: true);
  }

  Future<void> _record([int? accountId]) async {
    final saved = await context.push<bool>(accountId == null ? '/ops/rekonsiliasi/baru' : '/ops/rekonsiliasi/baru?akun=$accountId');
    if (saved == true && mounted) {
      await _refresh();
    }
  }

  Future<void> _open(Reconciliation item) async {
    final changed = await showModalBottomSheet<bool>(context: context, showDragHandle: true, isScrollControlled: true, builder: (_) => _ReconciliationSheet(item: item));
    if (changed == true && mounted) {
      await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final options = ref.watch(reconOptionsProvider);
    final data = options.valueOrNull;
    final locked = data?.reconLocked;
    return Scaffold(
      appBar: AppBar(title: const Text('Rekonsiliasi Kas & Bank')),
      floatingActionButton: data != null && data.canCreate && locked == null
          ? FloatingActionButton.extended(key: const Key('recon-new'), onPressed: () => _record(), icon: const Icon(Icons.add), label: const Text('Catat rekonsiliasi'))
          : null,
      body: options.hasError && data == null
          ? ReportProblem(error: options.error!, what: 'Rekonsiliasi', onRetry: _refresh)
          : data == null
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _refresh,
                  child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 96), children: [
                    if (locked != null) LockedNotice(locked.message),
                    Text(
                      'Samakan saldo di aplikasi dengan uang yang benar-benar ada (hitung laci/brankas, atau lihat saldo rekening). Selisihnya dicatat ke ${data.differenceAccount}.',
                      style: TextStyle(color: mutedText(context), fontSize: 13.5, height: 1.35),
                    ),
                    const SizedBox(height: 12),
                    for (final account in data.accounts)
                      Card(
                        key: Key('recon-account-${account.id}'),
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          title: Text(account.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text(
                            account.lastDate == null ? 'Belum pernah direkonsiliasi' : 'Terakhir ${dateFromIso(account.lastDate!)} · ${reconDifferenceLabel(account.lastDifference)}',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                          trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                            Text(rupiah(account.bookBalance), style: const TextStyle(fontWeight: FontWeight.w600)),
                            Text('saldo di buku', style: TextStyle(fontSize: 11, color: mutedText(context))),
                          ]),
                          onTap: data.canCreate && locked == null ? () => _record(account.id) : null,
                        ),
                      ),
                    const SizedBox(height: 8),
                    const SectionTitle('Riwayat'),
                    if (_error != null)
                      ReportProblem(error: _error!, what: 'Riwayat rekonsiliasi', onRetry: () => _load(reset: true))
                    else if (_items.isEmpty && !_loading)
                      const Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Center(child: Text('Belum ada rekonsiliasi.')))
                    else
                      Card(
                        child: Column(children: [
                          for (final (index, item) in _items.indexed) ...[
                            if (index > 0) const Divider(height: 1),
                            ListTile(
                              key: Key('recon-row-${item.id}'),
                              onTap: () => _open(item),
                              title: Text('${item.accountName} · ${item.date == null ? '-' : dateFromIso(item.date!)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
                              subtitle: Text(
                                [
                                  'Sebenarnya ${rupiah(item.actualBalance)}',
                                  if (item.recordedBy != null) item.recordedBy!,
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                              trailing: item.canceled
                                  ? StatusPill('Dibatalkan', color: mutedText(context))
                                  : Text(reconDifferenceLabel(item.difference), style: TextStyle(fontWeight: FontWeight.w600, color: _differenceColor(context, item.difference))),
                            ),
                          ],
                        ]),
                      ),
                    if (_loading) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
                    if (_next != null && !_loading)
                      Padding(padding: const EdgeInsets.only(top: 8), child: OutlinedButton(key: const Key('recon-more'), onPressed: _load, child: const Text('Muat lagi'))),
                  ]),
                ),
    );
  }
}

/// Rincian satu rekonsiliasi + Batalkan (hanya yang terakhir di akunnya).
class _ReconciliationSheet extends ConsumerStatefulWidget {
  const _ReconciliationSheet({required this.item});

  final Reconciliation item;

  @override
  ConsumerState<_ReconciliationSheet> createState() => _ReconciliationSheetState();
}

class _ReconciliationSheetState extends ConsumerState<_ReconciliationSheet> {
  final _reason = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _cancel() async {
    final reason = _reason.text.trim();
    if (reason.isEmpty) {
      setState(() => _error = 'Tuliskan alasan membatalkan rekonsiliasi ini.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await ref.read(reconciliationApiProvider)!.cancel(widget.item.id, reason);
      refreshAfterOps(ref);
      if (mounted) {
        showMessage(context, result.message);
        Navigator.pop(context, true);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = _errorText(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${item.accountName} · ${item.date == null ? '-' : dateFromIso(item.date!)}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          if (item.bookBalance != null) AmountRow('Saldo di buku', rupiah(item.bookBalance)),
          AmountRow('Saldo sebenarnya', rupiah(item.actualBalance)),
          AmountRow('Selisih', reconDifferenceLabel(item.difference), bold: true, color: _differenceColor(context, item.difference)),
          if (item.journalNumber != null) AmountRow('Jurnal', item.journalNumber!),
          if (item.recordedBy != null) AmountRow('Dicatat oleh', item.recordedBy!),
          if (item.notes != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(item.notes!)),
          if (item.canceled)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text('Dibatalkan${item.canceledBy == null ? '' : ' oleh ${item.canceledBy}'}: ${item.cancelReason ?? '-'}', style: TextStyle(color: mutedText(context))),
            )
          else if (item.canCancel) ...[
            const SizedBox(height: 16),
            TextField(key: const Key('recon-cancel-reason'), controller: _reason, maxLength: 150, decoration: const InputDecoration(labelText: 'Alasan membatalkan', hintText: 'Mis. salah hitung, salah tanggal')),
            Text('Jurnal selisihnya dibalik di tanggal yang sama, saldo kembali seperti sebelum dicatat.', style: TextStyle(fontSize: 12.5, color: mutedText(context))),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: dangerText(context)))),
            const SizedBox(height: 12),
            OutlinedButton(
              key: const Key('recon-cancel'),
              style: OutlinedButton.styleFrom(foregroundColor: dangerText(context)),
              onPressed: _busy ? null : _cancel,
              child: Text(_busy ? 'Membatalkan…' : 'Batalkan rekonsiliasi'),
            ),
          ] else if (item.cancelBlocker != null)
            Padding(padding: const EdgeInsets.only(top: 12), child: Text(item.cancelBlocker!, style: TextStyle(fontSize: 13, color: mutedText(context)))),
        ]),
      ),
    );
  }
}

/// Catat rekonsiliasi: akun, tanggal, saldo sebenarnya; saldo di buku dan
/// selisihnya tampil langsung dari server.
class ReconciliationFormScreen extends ConsumerStatefulWidget {
  const ReconciliationFormScreen({super.key, this.accountId});

  final int? accountId;

  @override
  ConsumerState<ReconciliationFormScreen> createState() => _ReconciliationFormScreenState();
}

class _ReconciliationFormScreenState extends ConsumerState<ReconciliationFormScreen> {
  final _actual = TextEditingController();
  final _notes = TextEditingController();
  int? _accountId;
  DateTime _date = DateUtils.dateOnly(DateTime.now());
  ({String book, String? difference})? _preview;
  Timer? _debounce;
  int _previewRequest = 0;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _accountId = widget.accountId;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _actual.dispose();
    _notes.dispose();
    super.dispose();
  }

  String? get _actualValue => _actual.text.trim().isEmpty ? null : Money.normalize(rupiahDigits(_actual.text));

  void _schedulePreview() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), _loadPreview);
  }

  Future<void> _loadPreview() async {
    final accountId = _accountId;
    final api = ref.read(reconciliationApiProvider);
    if (accountId == null || api == null) {
      return;
    }
    final request = ++_previewRequest;
    try {
      final preview = await api.preview(accountId: accountId, date: isoDate(_date), actual: _actualValue);
      if (mounted && request == _previewRequest) {
        setState(() => _preview = preview);
      }
    } catch (_) {
      if (mounted && request == _previewRequest) {
        setState(() => _preview = null);
      }
    }
  }

  Future<void> _save(ReconOptions options) async {
    final accountId = _accountId;
    final actual = _actualValue;
    if (accountId == null) {
      setState(() => _error = 'Pilih akun kas/bank.');
      return;
    }
    if (actual == null) {
      setState(() => _error = 'Isi saldo sebenarnya (uang yang benar-benar ada).');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await ref.read(reconciliationApiProvider)!.record(accountId: accountId, date: isoDate(_date), actual: actual, notes: _notes.text.trim());
      refreshAfterOps(ref);
      ref.invalidate(reconOptionsProvider);
      if (mounted) {
        showMessage(context, result.message);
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

  String _previewText(ReconOptions options) {
    final preview = _preview;
    if (preview == null) {
      return _accountId == null ? 'Pilih akun untuk melihat saldo di buku.' : 'Menghitung saldo di buku…';
    }
    final book = 'Saldo di buku: ${rupiah(preview.book)}.';
    final difference = preview.difference;
    if (difference == null) {
      return '$book Isi saldo sebenarnya untuk melihat selisihnya.';
    }
    return switch (Money.compare(difference, '0')) {
      0 => '$book Cocok, tidak ada selisih yang dicatat.',
      < 0 => '$book Uang kurang ${rupiah(Money.sub('0', difference))}: dicatat sebagai beban di ${options.differenceAccount} (laba berkurang).',
      _ => '$book Uang lebih ${rupiah(difference)}: dicatat di ${options.differenceAccount} (laba bertambah).',
    };
  }

  @override
  Widget build(BuildContext context) {
    final options = ref.watch(reconOptionsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Catat rekonsiliasi')),
      body: options.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => ReportProblem(error: error, what: 'Rekonsiliasi', onRetry: () => ref.invalidate(reconOptionsProvider)),
        data: (options) {
          if (_accountId == null && options.defaultAccountId != null) {
            _accountId = options.defaultAccountId;
            _schedulePreview();
          } else if (_preview == null && _debounce == null) {
            _schedulePreview();
          }
          final account = options.accounts.where((item) => item.id == _accountId).firstOrNull;
          final firstDate = account?.lastDate == null ? DateTime(2020) : DateTime.tryParse(account!.lastDate!) ?? DateTime(2020);
          final difference = _preview?.difference;
          return ListView(padding: const EdgeInsets.all(16), children: [
            if (options.reconLocked != null) LockedNotice(options.reconLocked!.message),
            ChoiceField(
              key: const Key('recon-account'),
              label: 'Akun kas/bank',
              icon: Icons.account_balance_wallet_outlined,
              choices: [for (final item in options.accounts) OpsChoice(id: item.id, name: item.name, group: item.code)],
              value: _accountId,
              onChanged: (choice) {
                setState(() {
                  _accountId = choice?.id;
                  _preview = null;
                  final last = options.accounts.where((item) => item.id == choice?.id).firstOrNull?.lastDate;
                  final earliest = last == null ? null : DateTime.tryParse(last);
                  if (earliest != null && _date.isBefore(earliest)) {
                    _date = earliest;
                  }
                });
                _schedulePreview();
              },
            ),
            const SizedBox(height: 12),
            InkWell(
              key: const Key('recon-date'),
              onTap: () async {
                final picked = await showDatePicker(context: context, initialDate: _date.isBefore(firstDate) ? firstDate : _date, firstDate: firstDate, lastDate: DateTime.now());
                if (picked != null) {
                  setState(() {
                    _date = picked;
                    _preview = null;
                  });
                  _schedulePreview();
                }
              },
              child: InputDecorator(
                decoration: InputDecoration(
                  labelText: 'Tanggal',
                  prefixIcon: const Icon(Icons.event_outlined),
                  helperText: account?.lastDate == null ? null : 'Tidak boleh sebelum rekonsiliasi terakhir (${dateFromIso(account!.lastDate!)}).',
                ),
                child: Text(dateLabel(_date)),
              ),
            ),
            const SizedBox(height: 12),
            RupiahField(
              key: const Key('recon-actual'),
              controller: _actual,
              label: 'Saldo sebenarnya',
              helper: 'Kas: uang yang dihitung di laci/brankas. Bank: saldo rekening koran atau m-banking pada tanggal itu.',
              onChanged: (_) => _schedulePreview(),
            ),
            const SizedBox(height: 12),
            Container(
              key: const Key('recon-preview'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: (difference == null || Money.isZero(difference) ? mutedText(context) : _differenceColor(context, difference)).withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(_previewText(options), style: const TextStyle(fontSize: 13.5, height: 1.35)),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('recon-notes'),
              controller: _notes,
              maxLines: 2,
              maxLength: 500,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Keterangan (opsional)', hintText: 'Mis. uang hilang, salah kembalian, kembalian tidak diambil'),
            ),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, key: const Key('recon-error'), style: TextStyle(color: dangerText(context), fontWeight: FontWeight.w500))),
            const SizedBox(height: 16),
            FilledButton(
              key: const Key('recon-save'),
              onPressed: _saving || !options.canCreate || options.reconLocked != null ? null : () => _save(options),
              child: _saving ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white)) : const Text('Simpan'),
            ),
          ]);
        },
      ),
    );
  }
}
