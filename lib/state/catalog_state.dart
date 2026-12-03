import 'dart:async';

import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/catalog_api.dart';
import 'records_state.dart';
import 'sync_controller.dart';
import 'workspace.dart';

/// Klien Katalog untuk perusahaan aktif (null bila belum ada perusahaan).
final catalogApiProvider = Provider<CatalogApi?>((ref) {
  final workspace = ref.watch(workspaceProvider).valueOrNull;
  return workspace == null ? null : CatalogApi(workspace.api);
});

/// Pilihan form + hak + fitur dikunci paket (jenis, kategori, satuan,
/// level pelanggan, barang untuk komposisi/add-on, foto AI).
final catalogOptionsProvider = FutureProvider.autoDispose<CatalogOptions>((ref) async {
  final api = ref.watch(catalogApiProvider);
  if (api == null) {
    return const CatalogOptions();
  }
  return api.options();
});

/// Daftar kategori dengan jumlah barangnya.
final catalogCategoriesProvider = FutureProvider.autoDispose<List<CatalogCategory>>((ref) async {
  final api = ref.watch(catalogApiProvider);
  if (api == null) {
    return const [];
  }
  return api.categories();
});

/// Daftar katalog berkursor per filter (`type`, `category_id`, `q`), sama
/// dengan daftar Catatan lain (tarik untuk muat ulang, gulir untuk lanjut).
final catalogListProvider = AsyncNotifierProvider.autoDispose.family<RecordListController<CatalogItem>, RecordListState<CatalogItem>, RecordQuery>(
  () => RecordListController<CatalogItem>((api, query, cursor) => CatalogApi(api.client).products(params: query.params, cursor: cursor)),
);

/// Naik setiap ada perubahan katalog (barang/kategori/foto): daftar Katalog
/// dimuat ulang walau layarnya sedang tertutup layar lain.
final catalogVersionProvider = StateProvider<int>((ref) => 0);

/// Setelah barang/kategori/foto berubah: muat ulang pilihan & daftar, lalu
/// sinkron supaya kasir HP ini langsung memakai data barang terbaru.
void refreshAfterCatalog(WidgetRef ref) {
  ref.invalidate(catalogOptionsProvider);
  ref.invalidate(catalogCategoriesProvider);
  ref.read(catalogVersionProvider.notifier).state++;
  // Sinkron dimulai setelah frame berikutnya: sesi yang diperbarui sinkron
  // membuat router membaca ulang lokasinya, dan lokasi yang belum dilaporkan
  // (sesaat setelah kembali / ganti layar) bisa membuka form ini lagi.
  final sync = ref.read(syncProvider.notifier);
  WidgetsBinding.instance
    ..addPostFrameCallback((_) => Timer.run(() => unawaited(sync.syncNow())))
    ..ensureVisualUpdate();
}
