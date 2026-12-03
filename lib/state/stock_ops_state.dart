import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/stock_ops_api.dart';
import 'ops_state.dart';
import 'records_state.dart';
import 'workspace.dart';

/// Klien stok opname & PO untuk perusahaan aktif (null bila belum ada perusahaan).
final stockOpsApiProvider = Provider<StockOpsApi?>((ref) {
  final workspace = ref.watch(workspaceProvider).valueOrNull;
  return workspace == null ? null : StockOpsApi(workspace.api);
});

/// Gudang, jenis penyesuaian, kunci paket, dan hak (`GET ops/stock/options`).
final stockOptionsProvider = FutureProvider.autoDispose<StockOptions>((ref) async {
  final api = ref.watch(stockOpsApiProvider);
  if (api == null) {
    return const StockOptions();
  }
  return api.options();
});

/// Naik setiap ada opname / PO yang dicatat, diposting, dibatalkan, atau
/// dihapus: daftar Stok opname & Pesanan pembelian dimuat ulang.
final stockOpsVersionProvider = StateProvider<int>((ref) => 0);

/// Setelah opname/PO berubah: muat ulang daftarnya, stok di Catatan, dan
/// (PO diterima → tagihan pemasok baru) daftar pembelian.
void refreshAfterStockOps(WidgetRef ref, {bool bills = false}) {
  ref.read(stockOpsVersionProvider.notifier).state++;
  ref.invalidate(stockListProvider);
  ref.invalidate(stockMovementsProvider);
  if (bills) {
    refreshAfterOps(ref);
  }
}
