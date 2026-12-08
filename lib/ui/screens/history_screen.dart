import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/money.dart';
import '../../data/api_client.dart';
import '../../domain/record_models.dart';
import '../../services/printing/receipt_builder.dart';
import '../../state/printer_controller.dart';
import '../../state/records_state.dart';
import '../../state/stock_ops_state.dart';
import '../../state/sync_controller.dart';
import '../../state/workspace.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/sale_cancel_dialog.dart';
import 'pay_screen.dart';

(String, Color) saleSyncLabel(String? status) => switch (status) {
      'terkirim' => ('Terkirim', Brand.green),
      'perlu_ditinjau' => ('Perlu ditinjau', Brand.amber),
      'ditolak' => ('Ditolak server', Brand.danger),
      _ => ('Menunggu kirim', Colors.blueGrey),
    };

/// Label nota di Riwayat nota: Dibatalkan (Batalkan transaksi) atau status sinkronnya.
(String, Color) localSaleLabel(Map<String, dynamic> sale) =>
    sale['invoice_status'] == 'void' ? ('Dibatalkan', Brand.danger) : saleSyncLabel(sale['sync_status'] as String?);

/// Riwayat nota di HP ini: status sinkron, cetak ulang struk, dan Batalkan
/// transaksi (barang kembali ke stok, uang kembali).
class HistoryScreen extends ConsumerWidget {
  const HistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sales = ref.watch(recentSalesProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Riwayat nota')),
      body: sales.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(child: Text(plainError(error, fallback: 'Riwayat nota belum bisa dibuka. Coba lagi.'))),
        data: (items) => items.isEmpty
            ? const EmptyState(icon: Icons.receipt_long_outlined, title: 'Belum ada penjualan di HP ini')
            : ListView.separated(
                itemCount: items.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final sale = items[index];
                  final (label, color) = localSaleLabel(sale);
                  final time = ReceiptBuilder.screenTime(sale);
                  final queue = ReceiptBuilder.queueNumberOf(sale);
                  final customer = sale['customer_name']?.toString();
                  final cashier = sale['cashier']?.toString().trim();
                  return ListTile(
                    key: Key('history-${sale['client_uuid']}'),
                    title: Text(sale['number']?.toString() ?? 'Menunggu nomor', style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text([
                      if (queue != null) 'Antrian $queue',
                      if (time != null) time,
                      if (customer != null && customer.isNotEmpty && customer != 'Pelanggan Umum') customer,
                      if (cashier != null && cashier.isNotEmpty) cashier,
                    ].join(' · ')),
                    trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                      Text(rupiah(sale['total']), style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(label, style: TextStyle(fontSize: 12, color: color)),
                    ]),
                    onTap: () => showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      showDragHandle: true,
                      builder: (context) => _SaleDetail(sale: sale),
                    ),
                  );
                },
              ),
      ),
    );
  }
}

class _SaleDetail extends ConsumerStatefulWidget {
  const _SaleDetail({required this.sale});

  final Map<String, dynamic> sale;

  @override
  ConsumerState<_SaleDetail> createState() => _SaleDetailState();
}

class _SaleDetailState extends ConsumerState<_SaleDetail> {
  bool _busy = false;

  Map<String, dynamic> get sale => widget.sale;

  /// Batalkan transaksi: rincian & hak dicek di server (online), satu
  /// konfirmasi, alasan boleh kosong. Nota yang belum terkirim dikirim dulu.
  Future<void> _cancel() async {
    if (sale['sync_status'] != 'terkirim') {
      showMessage(context, 'Nota ini belum terkirim ke server. Pastikan internet tersambung; setelah statusnya Terkirim, nota bisa dibatalkan.', error: true);
      unawaited(ref.read(syncProvider.notifier).syncNow());
      return;
    }
    final actions = ref.read(recordActionsProvider);
    setState(() => _busy = true);
    SaleDetail detail;
    try {
      detail = await actions.localSaleDetail(sale);
    } on ApiException catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        showMessage(context, error.message, error: true);
      }
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    if (detail.summary.status == 'void') {
      showMessage(context, 'Transaksi ${detail.summary.number} sudah dibatalkan.');
      return;
    }
    final problem = detail.canDelete
        ? detail.deleteBlocker
        : (detail.deleteProblem ?? 'Anda belum punya hak membatalkan transaksi. Minta hak "Batalkan invoice" ke pemilik usaha.');
    if (problem != null) {
      await showSaleCancelProblem(context, problem);
      return;
    }
    final reason = await confirmSaleCancel(context, number: detail.summary.number, consequence: saleCancelConsequence(detail));
    if (reason == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final result = await actions.deleteSale(detail.summary.id, reason, clientUuid: sale['client_uuid']?.toString());
      if (!mounted) {
        return;
      }
      showMessage(context, result.message);
      // Stok kotak barang kasir & Katalog ikut kembali.
      refreshAfterStockOps(ref);
      Navigator.of(context).pop();
    } on ApiException catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        showMessage(context, error.message, error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final (label, color) = localSaleLabel(sale);
    final unpaid = Money.sub(sale['total'], sale['paid']);
    final voided = ReceiptBuilder.isVoid(sale);
    final time = ReceiptBuilder.screenTime(sale);
    final cashier = sale['cashier']?.toString().trim();
    final voidedAt = ReceiptBuilder.voidedAt(sale);
    final voidReason = ReceiptBuilder.voidReason(sale);
    final cancellable = !voided && (sale['sync_status'] == 'terkirim' || sale['sync_status'] == 'menunggu' || sale['sync_status'] == null);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(sale['number']?.toString() ?? 'Menunggu nomor', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
          if (ReceiptBuilder.queueNumberOf(sale) case final queue?) Text('Antrian $queue', key: const Key('history-queue'), style: const TextStyle(fontWeight: FontWeight.w700)),
          if (ReceiptBuilder.orderHeadline(sale) case final order?) Text(order),
          Text(label, key: const Key('history-status'), style: TextStyle(color: color, fontWeight: FontWeight.w600)),
          if (time != null) Text(time, key: const Key('history-time'), style: const TextStyle(fontSize: 13)),
          if (cashier != null && cashier.isNotEmpty) Text('Kasir: $cashier', key: const Key('history-cashier'), style: const TextStyle(fontSize: 13)),
          if (voided && (voidedAt != null || voidReason != null))
            Text(
              ['Dibatalkan${voidedAt == null ? '' : ' ${dateTimeLabel(voidedAt)}'}', if (voidReason != null) voidReason].join(' · '),
              key: const Key('history-void'),
              style: TextStyle(fontSize: 13, color: dangerText(context)),
            ),
          if (sale['sync_message'] != null) Text(sale['sync_message'].toString(), style: const TextStyle(fontSize: 13)),
          const Divider(height: 24),
          for (final item in (sale['items'] as List? ?? const []))
            AmountRow('${item['description']} · ${qty(item['quantity'])} ${item['unit'] ?? ''}', rupiah(item['line_total'])),
          const Divider(height: 24),
          AmountRow('Total', rupiah(sale['total']), bold: true),
          if (Money.isPositive(sale['booking_deposit'])) AmountRow('DP booking', rupiah(sale['booking_deposit'])),
          for (final payment in (sale['payments'] as List? ?? const []))
            AmountRow(ReceiptBuilder.methodLabels[payment['method']] ?? 'Transfer', rupiah(payment['amount'])),
          if (Money.isPositive(unpaid)) AmountRow('Belum dibayar', rupiah(unpaid), color: Brand.amber),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () async {
              final result = await ref.read(printerProvider.notifier).printSale(sale, reprint: true);
              if (context.mounted) {
                showMessage(context, printMessage(result.name), error: result != PrintResult.printed);
              }
            },
            icon: const Icon(Icons.print_outlined),
            label: const Text('Cetak ulang struk'),
          ),
          if (cancellable) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('history-cancel-sale'),
              style: OutlinedButton.styleFrom(foregroundColor: Brand.danger),
              onPressed: _busy ? null : _cancel,
              icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.cancel_outlined),
              label: const Text('Batalkan transaksi'),
            ),
          ],
        ]),
      ),
    );
  }
}
