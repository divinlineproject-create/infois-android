import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../../domain/report_models.dart' show ReportPeriodChoice;
import '../../state/pos_state.dart';
import '../../state/printer_controller.dart';
import '../../state/session.dart';
import '../../state/sync_controller.dart';
import '../../state/workspace.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'pay_screen.dart';
import 'simple_report_screen.dart' show printCashMutationReport;

/// Baris status shift di atas katalog.
class ShiftBar extends ConsumerWidget {
  const ShiftBar({super.key, required this.shift, this.dense = false});

  final Map<String, dynamic>? shift;

  /// Satu baris tipis (layar miring yang pendek).
  final bool dense;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (shift == null && dense) {
      return Material(
        color: Brand.amber.withValues(alpha: 0.1),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 8, 2),
          child: Row(children: [
            const Icon(Icons.lock_clock_outlined, size: 18, color: Brand.amber),
            const SizedBox(width: 8),
            const Expanded(child: Text('Kasir belum dibuka · isi uang awal di laci dulu', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
            FilledButton(key: const Key('open-shift'), style: FilledButton.styleFrom(visualDensity: VisualDensity.compact), onPressed: () => showOpenShiftDialog(context, ref), child: const Text('Buka')),
          ]),
        ),
      );
    }
    if (shift == null) {
      return Material(
        color: Brand.amber.withValues(alpha: 0.1),
        child: ListTile(
          leading: const Icon(Icons.lock_clock_outlined, color: Brand.amber),
          title: const Text('Kasir belum dibuka'),
          subtitle: const Text('Isi uang awal di laci sebelum mulai jualan.'),
          trailing: FilledButton(key: const Key('open-shift'), onPressed: () => showOpenShiftDialog(context, ref), child: const Text('Buka')),
        ),
      );
    }
    final opened = DateTime.tryParse(shift!['opened_at']?.toString() ?? '')?.toLocal();
    return Material(
      color: Brand.green.withValues(alpha: 0.06),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, dense ? 0 : 4, 8, dense ? 0 : 4),
        child: Row(children: [
          const Icon(Icons.lock_open_outlined, size: 18, color: Brand.green),
          const SizedBox(width: 8),
          Expanded(child: Text('Kasir dibuka ${opened == null ? '' : dateTimeLabel(opened)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13))),
          IconButton(key: const Key('shift-recap'), tooltip: 'Rekap kasir', visualDensity: dense ? VisualDensity.compact : null, onPressed: () => context.push('/rekap-kasir'), icon: const Icon(Icons.receipt_long_outlined, size: 20)),
          TextButton(style: dense ? TextButton.styleFrom(visualDensity: VisualDensity.compact) : null, onPressed: () => context.push('/tutup-kasir'), child: const Text('Tutup kasir')),
        ]),
      ),
    );
  }
}

/// Buka kasir dengan uang awal. Kembalikan true bila shift dibuka.
Future<bool> showOpenShiftDialog(BuildContext context, WidgetRef ref) async {
  final controller = TextEditingController();
  final value = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Buka kasir'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Berapa uang di laci sekarang?'),
        const SizedBox(height: 12),
        TextField(
          key: const Key('opening-cash'),
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
          decoration: const InputDecoration(prefixText: 'Rp ', hintText: '0'),
        ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal')),
        FilledButton(key: const Key('opening-save'), onPressed: () => Navigator.pop(context, controller.text), child: const Text('Buka kasir')),
      ],
    ),
  );
  if (value == null) {
    return false;
  }
  final service = await ref.read(posServiceProvider.future);
  if (service == null) {
    return false;
  }
  await service.openShift(parseMoneyInput(value.isEmpty ? '0' : value) ?? '0');
  ref.read(dataVersionProvider.notifier).state++;
  await ref.read(syncProvider.notifier).refreshPending();
  ref.read(syncProvider.notifier).syncNow();
  return true;
}

/// Satu pindah uang otomatis untuk layar tutup kasir:
/// "Uang awal Rp 200.000: Kas → Kas Kasir (TRF/…, tercatat)".
String cashTransferLine(String label, CashTransfer transfer) {
  final route = [transfer.from, transfer.to].whereType<String>().join(' → ');
  final details = [transfer.number, transfer.status?.toLowerCase()].whereType<String>().join(', ');
  return '$label ${rupiah(transfer.amount)}${route.isEmpty ? '' : ': $route'}${details.isEmpty ? '' : ' ($details)'}';
}

/// Tutup kasir: hitung uang fisik, lihat selisih, cetak laporan.
/// Tutup kasir (hitung uang, catatan, cetak laporan), atau [recap]: rekap
/// kasir yang masih dibuka dengan catatan, dicetak tanpa menutup kasir.
class ShiftCloseScreen extends ConsumerStatefulWidget {
  const ShiftCloseScreen({super.key, this.recap = false});

  final bool recap;

  @override
  ConsumerState<ShiftCloseScreen> createState() => _ShiftCloseScreenState();
}

class _ShiftCloseScreenState extends ConsumerState<ShiftCloseScreen> {
  final _counted = TextEditingController();
  final _notes = TextEditingController();
  Map<String, dynamic>? _shift;
  Map<String, dynamic>? _summary;
  Map<String, dynamic>? _report;
  bool _busy = false;
  String? _shiftUuid;

  /// Sinkron selesai setelah laporan tampil: ambil uang awal & setoran
  /// otomatis dari jawaban server (bila belum ada).
  Future<void> _refreshTransfers() async {
    final uuid = _shiftUuid;
    if (_report == null || _report!['cash_transfers'] != null || uuid == null) {
      return;
    }
    final transfers = await ref.read(posActionsProvider).shiftTransfers(uuid);
    if (mounted && transfers != null && _report != null) {
      setState(() => _report = {..._report!, 'cash_transfers': transfers.toJson()});
    }
  }

  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  @override
  void dispose() {
    _counted.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final shift = await ref.read(openShiftProvider.future);
    final service = await ref.read(posServiceProvider.future);
    if (!mounted) {
      return;
    }
    if (shift == null || service == null) {
      showMessage(context, 'Tidak ada kasir yang sedang dibuka.', error: true);
      context.pop();
      return;
    }
    final summary = await service.shiftSummary(shift);
    if (mounted) {
      setState(() {
        _shift = shift;
        _summary = summary;
      });
    }
  }

  /// Rekap kasir yang masih dibuka (tidak menutup kasir), dengan catatan.
  Future<void> _printRecap() async {
    final shift = _shift;
    final summary = _summary;
    if (shift == null || summary == null) {
      return;
    }
    final service = await ref.read(posServiceProvider.future);
    final fresh = service == null ? summary : await service.shiftSummary(shift);
    final printed = await ref.read(printerProvider.notifier).printShiftReport({
      ...fresh,
      'cashier': shift['cashier'] ?? ref.read(sessionProvider).valueOrNull?.user?.name,
      'opened_at': shift['opened_at'],
      'closed_at': null,
      'notes': _notes.text,
    });
    if (mounted) {
      if (fresh != summary) {
        setState(() => _summary = fresh);
      }
      showMessage(context, printed == PrintResult.printed ? 'Rekap tercetak.' : printMessage(printed.name), error: printed != PrintResult.printed);
    }
  }

  /// Mutasi kas shift ini (uang masuk per kelompok, biaya & bayar tagihan
  /// pemasok dirinci) untuk dilaporkan kasir. Butuh internet: shift dan
  /// transaksinya dikirim dulu (sinkron), lalu dihitung server.
  Future<void> _printCashMutation() async {
    final shift = _report ?? _shift;
    final uuid = _shiftUuid ?? _shift?['client_uuid'] as String?;
    if (shift == null || uuid == null) {
      return;
    }
    final opened = DateTime.tryParse(shift['opened_at']?.toString() ?? '')?.toLocal() ?? DateTime.now();
    final today = DateUtils.dateOnly(DateTime.now());
    final from = DateUtils.dateOnly(opened);
    setState(() => _busy = true);
    await ref.read(syncProvider.notifier).syncNow();
    if (!mounted) {
      return;
    }
    await printCashMutationReport(
      context,
      ref,
      period: from == today ? const ReportPeriodChoice('hari_ini') : ReportPeriodChoice('custom', from: from, to: today),
      shiftUuid: uuid,
      scope: 'Shift ${shift['cashier'] ?? ref.read(sessionProvider).valueOrNull?.user?.name ?? ''}, buka ${receiptDateTime(opened)}',
    );
    if (mounted) {
      setState(() => _busy = false);
    }
  }

  Future<void> _close() async {
    final counted = parseMoneyInput(_counted.text);
    if (counted == null) {
      showMessage(context, 'Isi jumlah uang di laci.', error: true);
      return;
    }
    setState(() => _busy = true);
    final shift = await ref.read(openShiftProvider.future);
    final service = await ref.read(posServiceProvider.future);
    if (shift == null || service == null) {
      if (mounted) {
        setState(() => _busy = false);
        showMessage(context, 'Kasir sudah ditutup di layar lain.', error: true);
      }
      return;
    }
    _shiftUuid = shift['client_uuid'] as String?;
    final report = await ref.read(posActionsProvider).closeShift(shift, counted, notes: _notes.text);
    final printed = await ref.read(printerProvider.notifier).printShiftReport(report);
    if (!mounted) {
      return;
    }
    setState(() {
      _report = report;
      _busy = false;
    });
    if (printed != PrintResult.printed) {
      showMessage(context, printMessage(printed.name));
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(dataVersionProvider, (_, __) => _refreshTransfers());
    final summary = _report ?? _summary;
    final transfers = ShiftCashTransfers.fromJson(_report?['cash_transfers']);
    final counted = parseMoneyInput(_counted.text);
    final difference = _report?['difference'] ?? (summary != null && counted != null ? Money.sub(counted, summary['expected_cash']) : null);
    return Scaffold(
      appBar: AppBar(title: Text(widget.recap ? 'Rekap kasir' : (_report == null ? 'Tutup kasir' : 'Kasir ditutup'))),
      body: summary == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(16), children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(children: [
                    AmountRow('Jumlah nota', '${summary['sales_count']}'),
                    AmountRow('Total penjualan', rupiah(summary['sales_total'])),
                    AmountRow('Tunai', rupiah(summary['cash_total'])),
                    AmountRow('Transfer', rupiah(summary['transfer_total'])),
                    if (Money.isPositive(summary['qris_total'])) AmountRow('QRIS', rupiah(summary['qris_total'])),
                    AmountRow('Bon (belum dibayar)', rupiah(summary['unpaid_total'])),
                    const Divider(),
                    AmountRow('Uang awal', rupiah(summary['opening_cash'])),
                    // DP booking tunai yang diterima selama kasir dibuka (masuk laci).
                    if (Money.isPositive(summary['booking_deposit_cash'])) AmountRow('DP booking tunai', rupiah(summary['booking_deposit_cash']), key: const Key('shift-booking-deposit')),
                    AmountRow('Seharusnya di laci', rupiah(summary['expected_cash']), bold: true),
                  ]),
                ),
              ),
              const SizedBox(height: 16),
              if (_report == null && !widget.recap)
                TextField(
                  key: const Key('shift-counted'),
                  controller: _counted,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                  decoration: const InputDecoration(labelText: 'Uang di laci (hitung fisik)', prefixText: 'Rp '),
                  onChanged: (_) => setState(() {}),
                ),
              if (_report == null) ...[
                const SizedBox(height: 12),
                TextField(
                  key: const Key('shift-notes'),
                  controller: _notes,
                  minLines: 2,
                  maxLines: 4,
                  maxLength: 500,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(labelText: 'Catatan (opsional)', counterText: ''),
                ),
              ],
              if (difference != null && !widget.recap) ...[
                const SizedBox(height: 16),
                AmountRow(
                  Money.isZero(difference) ? 'Pas, tidak ada selisih' : (Money.isPositive(difference) ? 'Lebih' : 'Kurang'),
                  rupiah(difference),
                  bold: true,
                  large: true,
                  color: Money.isZero(difference) ? Brand.green : Brand.amber,
                ),
              ],
              if (transfers != null && !transfers.isEmpty) ...[
                const SizedBox(height: 16),
                Card(
                  key: const Key('shift-transfers'),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      if (transfers.float != null) Text(cashTransferLine('Uang awal', transfers.float!), key: const Key('shift-transfer-float')),
                      if (transfers.deposit != null) ...[
                        if (transfers.float != null) const SizedBox(height: 6),
                        Text(cashTransferLine('Setoran', transfers.deposit!), key: const Key('shift-transfer-deposit')),
                      ],
                      if (transfers.note != null) ...[
                        if (transfers.float != null || transfers.deposit != null) const SizedBox(height: 8),
                        Text(transfers.note!, key: const Key('shift-transfer-note'), style: TextStyle(color: warningText(context), fontWeight: FontWeight.w500)),
                      ],
                    ]),
                  ),
                ),
              ],
              const SizedBox(height: 24),
              // Biaya & tagihan pemasok yang dibayar selama shift (server ≥ 1.0.15).
              OutlinedButton.icon(
                key: const Key('shift-cash-mutation'),
                onPressed: _busy ? null : _printCashMutation,
                icon: const Icon(Icons.receipt_long_outlined),
                label: const Text('Cetak mutasi kas (biaya & tagihan)'),
              ),
              const SizedBox(height: 12),
              if (widget.recap)
                FilledButton.icon(key: const Key('shift-recap-print'), onPressed: _printRecap, icon: const Icon(Icons.print_outlined), label: const Text('Cetak rekap'))
              else if (_report == null)
                FilledButton(onPressed: _busy ? null : _close, child: Text(_busy ? 'Menutup kasir…' : 'Tutup kasir & cetak laporan'))
              else ...[
                OutlinedButton.icon(
                  onPressed: () => ref.read(printerProvider.notifier).printShiftReport(_report!),
                  icon: const Icon(Icons.print_outlined),
                  label: const Text('Cetak ulang laporan'),
                ),
                const SizedBox(height: 12),
                FilledButton(onPressed: () => context.pop(), child: const Text('Selesai')),
              ],
            ]),
    );
  }
}
