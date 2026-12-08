import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/stock_ops_api.dart';
import 'catalog_state.dart';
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
  // Stok di Katalog dan di kotak barang kasir HP ini ikut diperbarui (muat
  // ulang + sinkron). Dulu kasir tetap menulis "Habis" sesudah opname sampai
  // sinkron berikutnya (15 menit atau aplikasi dibuka lagi).
  refreshAfterCatalog(ref);
  if (bills) {
    refreshAfterOps(ref);
  }
}

/// Kirim stok antar perusahaan: gudang, perusahaan tujuan, hak, dan jumlah
/// kiriman masuk yang menunggu Terima (`GET ops/intercompany/options`).
final intercompanyOptionsProvider = FutureProvider.autoDispose<IntercompanyOptions>((ref) async {
  final api = ref.watch(stockOpsApiProvider);
  if (api == null) {
    return const IntercompanyOptions();
  }
  return api.intercompanyOptions();
});

/// Setelah kiriman dikirim, diterima, ditolak, dibatalkan, atau ditutup:
/// daftar & jumlah kiriman masuk dimuat ulang, stok di Catatan dan kasir HP
/// ikut diperbarui (sinkron).
void refreshAfterIntercompany(WidgetRef ref) {
  ref.invalidate(intercompanyOptionsProvider);
  refreshAfterStockOps(ref);
}
