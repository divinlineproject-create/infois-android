import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/money.dart';
import '../../data/api_client.dart';
import '../../data/ops_api.dart' show OpsChoice;
import '../../data/reports_api.dart';
import '../../domain/report_models.dart';
import '../../services/file_downloads.dart';
import '../../state/printer_controller.dart';
import '../../state/reports_state.dart';
import '../../state/session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/form_fields.dart' show pickChoice;
import '../widgets/report_widgets.dart';
import 'pay_screen.dart' show draftPrintMessage, printMessage;

/// Cetak mutasi kas ke printer kasir (tutup kasir / tutup hari): ambil
/// Laporan simpel dengan daftar pengeluaran saja, lalu cetak. Kasir tanpa
/// hak laporan tetap boleh untuk transaksi/shift miliknya sendiri.
Future<void> printCashMutationReport(
  BuildContext context,
  WidgetRef ref, {
  required ReportPeriodChoice period,
  required String scope,
  int? userId,
  int? shiftId,
  String? shiftUuid,
}) async {
  if (ref.read(printerProvider).printer == null) {
    showMessage(context, printMessage('noPrinter'), error: true);
    return;
  }
  final api = ref.read(reportsApiProvider);
  if (api == null) {
    showMessage(context, 'Perusahaan belum siap. Coba lagi.', error: true);
    return;
  }
  try {
    final report = await api.simple(period, userId: userId, shiftId: shiftId, shiftUuid: shiftUuid, outflowsOnly: true, limit: 200);
    final printed = await ref.read(printerProvider.notifier).printCashMutation(report, scope: scope);
    if (context.mounted) {
      showMessage(context, printed == PrintResult.printed ? 'Mutasi kas tercetak.' : draftPrintMessage(printed, 'Mutasi kas'), error: printed != PrintResult.printed);
    }
  } catch (error) {
    if (context.mounted) {
      showMessage(context, error is ApiException ? error.message : plainError(error), error: true);
    }
  }
}

/// Laporan simpel: pemasukan, pengeluaran, dan saldo kas & bank untuk
/// periode (mulai Hari ini), bisa disaring per pengguna yang mencatat dan
/// per shift kasir. Sama dengan Laporan Simpel di web.
class SimpleReportScreen extends ConsumerWidget {
  const SimpleReportScreen({super.key});

  Future<void> _pick(BuildContext context, WidgetRef ref, {required String title, required String allLabel, required List<SimpleReportOption> options, required void Function(int? id) onPicked}) async {
    final picked = await pickChoice(context, title: title, choices: [OpsChoice(id: 0, name: allLabel), for (final option in options) OpsChoice(id: option.id, name: option.label)]);
    if (picked != null) {
      onPicked(picked.id == 0 ? null : picked.id);
    }
  }

  String _share(SimpleCashReport data, String tenant, String? who) => shareLines('Laporan simpel $tenant · ${data.period.label}${who == null ? '' : ' · $who'}', [
        ('Pemasukan', rupiah(data.inflow)),
        ('Pengeluaran', rupiah(data.outflow)),
        ('Selisih', rupiah(data.net)),
        if (data.opening != null) ('Saldo awal', rupiah(data.opening)),
        if (data.closing != null) ('Saldo akhir', rupiah(data.closing)),
      ]);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(simpleReportProvider);
    final period = ref.watch(simpleReportPeriodProvider);
    final filter = ref.watch(simpleReportFilterProvider);
    final data = value.valueOrNull;
    final tenant = ref.watch(sessionProvider).valueOrNull?.tenant?.name ?? '';
    final userName = data?.users.where((user) => user.id == filter.userId).firstOrNull?.label;
    final shiftName = data?.shifts.where((shift) => shift.id == filter.shiftId).firstOrNull?.label;
    final who = [if (userName != null) userName, if (shiftName != null) shiftName].join(' · ');
    final query = {...period.toQuery(), if (filter.userId != null) 'user_id': filter.userId, if (filter.shiftId != null) 'shift_id': filter.shiftId};
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Laporan simpel', overflow: TextOverflow.ellipsis),
          Text(period.label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w400, color: mutedText(context))),
        ]),
        actions: [
          if (data != null)
            IconButton(
              key: const Key('pdf-report'),
              tooltip: 'Unduh PDF',
              icon: const Icon(Icons.picture_as_pdf_outlined),
              onPressed: () => downloadAndOffer(context, ref, apiPath: ReportsApi.pdfPath('simple', query), fileName: 'Laporan simpel ${period.label}.pdf'),
            ),
          if (data != null)
            IconButton(key: const Key('share-report'), tooltip: 'Bagikan', icon: const Icon(Icons.share_outlined), onPressed: () => shareTextOrCopy(context, ref, _share(data, tenant, who.isEmpty ? null : who))),
          // Tutup hari: cetak mutasi kas (uang masuk per kelompok, pengeluaran dirinci).
          if (data != null)
            IconButton(
              key: const Key('print-cash-mutation'),
              tooltip: 'Cetak mutasi kas',
              icon: const Icon(Icons.print_outlined),
              onPressed: () => printCashMutationReport(context, ref, period: period, userId: filter.userId, shiftId: filter.shiftId, scope: who.isEmpty ? 'Semua pengguna' : who),
            ),
        ],
      ),
      body: Column(children: [
        Padding(padding: const EdgeInsets.only(top: 8, bottom: 4), child: PeriodChips(provider: simpleReportPeriodProvider)),
        SizedBox(
          height: 44,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16), children: [
            InputChip(
              key: const Key('simple-user'),
              avatar: const Icon(Icons.person_outline, size: 18),
              label: Text(userName ?? 'Semua pengguna'),
              selected: filter.userId != null,
              showCheckmark: false,
              onPressed: data == null
                  ? null
                  : () => _pick(context, ref, title: 'Pengguna', allLabel: 'Semua pengguna', options: data.users, onPicked: (id) => ref.read(simpleReportFilterProvider.notifier).state = (userId: id, shiftId: null)),
              onDeleted: filter.userId == null ? null : () => ref.read(simpleReportFilterProvider.notifier).state = (userId: null, shiftId: null),
            ),
            const SizedBox(width: 8),
            InputChip(
              key: const Key('simple-shift'),
              avatar: const Icon(Icons.point_of_sale_outlined, size: 18),
              label: Text(shiftName ?? 'Semua shift'),
              selected: filter.shiftId != null,
              showCheckmark: false,
              onPressed: data == null
                  ? null
                  : () => data.shifts.isEmpty
                      ? showMessage(context, 'Belum ada shift kasir pada periode ini.')
                      : _pick(context, ref, title: 'Shift kasir', allLabel: 'Semua shift', options: data.shifts, onPicked: (id) => ref.read(simpleReportFilterProvider.notifier).state = (userId: filter.userId, shiftId: id)),
              onDeleted: filter.shiftId == null ? null : () => ref.read(simpleReportFilterProvider.notifier).state = (userId: filter.userId, shiftId: null),
            ),
          ]),
        ),
        Expanded(
          child: data == null
              ? (value.hasError ? ReportProblem(error: value.error!, onRetry: () => ref.invalidate(simpleReportProvider)) : const Center(child: CircularProgressIndicator()))
              : ReloadingContent(
                  reloading: value.isLoading,
                  child: RefreshIndicator(onRefresh: () async => ref.invalidate(simpleReportProvider), child: _SimpleReportBody(data: data, filtered: filter.userId != null || filter.shiftId != null)),
                ),
        ),
      ]),
    );
  }
}

class _SimpleReportBody extends StatelessWidget {
  const _SimpleReportBody({required this.data, required this.filtered});

  final SimpleCashReport data;
  final bool filtered;

  @override
  Widget build(BuildContext context) {
    final green = successText(context);
    final red = dangerText(context);
    return ListView(padding: const EdgeInsets.all(16), children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: _Figure(key: const Key('simple-inflow'), label: 'Pemasukan', value: rupiah(data.inflow), color: green)),
              const SizedBox(width: 12),
              Expanded(child: _Figure(key: const Key('simple-outflow'), label: 'Pengeluaran', value: rupiah(data.outflow), color: red)),
            ]),
            const Divider(height: 24),
            AmountRow('Selisih', rupiah(data.net), bold: true, large: true, color: signedColor(context, data.net)),
            if (data.opening != null) AmountRow('Saldo kas & bank awal', rupiah(data.opening)),
            if (data.closing != null) AmountRow('Saldo kas & bank akhir', rupiah(data.closing), bold: true),
            if (filtered) Padding(padding: const EdgeInsets.only(top: 6), child: Text('Saldo kas & bank tampil bila tanpa filter pengguna/shift.', style: TextStyle(fontSize: 12, color: mutedText(context)))),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      _GroupCard(title: 'Pemasukan', groups: data.income, color: green),
      _GroupCard(title: 'Pengeluaran', groups: data.expense, color: red),
      SectionTitle('Transaksi (${data.transactionCount})'),
      if (data.transactions.isEmpty)
        const Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Center(child: Text('Belum ada uang masuk atau keluar pada periode ini.')))
      else
        Card(
          child: Column(children: [
            for (final (index, entry) in data.transactions.indexed) ...[
              if (index > 0) const Divider(height: 1),
              ListTile(
                key: Key('simple-entry-${entry.id}'),
                title: Text(entry.description.isEmpty ? entry.number : entry.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
                subtitle: Text([dateFromIso(entry.date), if (entry.category != null) entry.category!, if (entry.user != null) entry.user!].join(' · '), style: const TextStyle(fontSize: 12)),
                trailing: Text(
                  Money.isPositive(entry.inflow) ? '+${rupiah(entry.inflow)}' : '-${rupiah(entry.outflow)}',
                  style: TextStyle(fontWeight: FontWeight.w600, color: Money.isPositive(entry.inflow) ? green : red),
                ),
              ),
            ],
          ]),
        ),
      if (data.transactionCount > data.transactions.length)
        Padding(padding: const EdgeInsets.only(top: 8), child: Text('Menampilkan ${data.transactions.length} dari ${data.transactionCount} transaksi. Unduh PDF untuk semua.', style: TextStyle(fontSize: 12, color: mutedText(context)))),
    ]);
  }
}

class _Figure extends StatelessWidget {
  const _Figure({super.key, required this.label, required this.value, required this.color});

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(fontSize: 12, color: mutedText(context))),
        FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: color))),
      ]);
}

class _GroupCard extends StatelessWidget {
  const _GroupCard({required this.title, required this.groups, required this.color});

  final String title;
  final List<SimpleReportGroup> groups;
  final Color color;

  @override
  Widget build(BuildContext context) {
    if (groups.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            for (final group in groups) AmountRow('${group.label} (${group.count})', rupiah(group.amount), color: color),
          ]),
        ),
      ),
    );
  }
}
