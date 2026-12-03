import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/debts_api.dart';
import 'records_state.dart';
import 'workspace.dart';

/// Klien Hutang & Piutang untuk perusahaan aktif (null bila belum ada perusahaan).
final debtsApiProvider = Provider<DebtsApi?>((ref) {
  final workspace = ref.watch(workspaceProvider).valueOrNull;
  return workspace == null ? null : DebtsApi(workspace.api);
});

/// Pilihan form + hak per arah (`receivable` / `payable`).
final debtOptionsProvider = FutureProvider.autoDispose.family<DebtOptions, String>((ref, direction) async {
  final api = ref.watch(debtsApiProvider);
  if (api == null) {
    return DebtOptions(direction: direction);
  }
  return api.options(direction);
});

/// Daftar gabungan berkursor (kunci: [RecordSection.debts] + `direction`,
/// `status`, `q`); `extra['summary']` = ringkasan sisa belum lunas.
final debtsListProvider = AsyncNotifierProvider.autoDispose.family<RecordListController<DebtRow>, RecordListState<DebtRow>, RecordQuery>(
  () => RecordListController<DebtRow>((api, query, cursor) => DebtsApi(api.client).list(query.params, cursor: cursor)),
);

/// Setelah pinjaman/penjualan/karyawan berubah: muat ulang daftar & pilihan.
void refreshDebts(WidgetRef ref) {
  ref.invalidate(debtsListProvider);
  ref.invalidate(debtOptionsProvider);
}
