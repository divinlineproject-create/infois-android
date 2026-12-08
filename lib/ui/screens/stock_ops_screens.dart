import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/bcmath.dart';
import '../../core/format.dart';
import '../../core/money.dart';
import '../../core/store_policy.dart';
import '../../data/api_client.dart';
import '../../data/ops_api.dart';
import '../../data/stock_ops_api.dart';
import '../../state/ops_state.dart';
import '../../state/session.dart';
import '../../state/stock_ops_state.dart';
import '../../state/workspace.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/form_fields.dart';
import '../widgets/report_widgets.dart';
import 'catatan_screen.dart' show FilterChoice, RecordFilterBar, StatusPill;
import 'ops_screens.dart' show confirmOpsDelete;

part 'intercompany_screens.dart';

// Stok opname & penyesuaian stok (hitung fisik, barang rusak/hilang,
// pemakaian bahan) dan Pesanan pembelian (PO) dari HP — API.md › Stok
// opname, Pesanan pembelian (`/ops/stock/*`, `/ops/purchase-orders/*`).
// Kirim stok antar perusahaan (1.0.18): intercompany_screens.dart (bagian
// dari file ini supaya kartu, dialog alasan, dan daftar berkursornya sama).

// ─────────────────────────────────────────────────────────────── Bersama

/// Server menolak karena fitur tidak termasuk paket perusahaan.
bool _planLocked(Object? error) => error is ApiException && error.code == 'fitur_terkunci';

/// Jarak tepi form: di tablet / layar miring isi tetap selebar form HP.
EdgeInsets _pagePadding(BuildContext context, {double bottom = 32}) {
  final width = MediaQuery.sizeOf(context).width;
  final side = width > 760 ? (width - 720) / 2 : 16.0;
  return EdgeInsets.fromLTRB(side, 16, side, bottom);
}

/// Qty untuk diisi ulang di kotak isian: "1,5", "1000" (tanpa titik ribuan,
/// supaya tidak terbaca sebagai desimal).
String _qtyInput(String value) {
  final normalized = Money.normalize(value, 6);
  final trimmed = normalized.contains('.') ? normalized.replaceFirst(RegExp(r'\.?0+$'), '') : normalized;
  return trimmed.replaceAll('.', ',');
}

/// Qty bertanda untuk selisih: "+2", "-0,5".
String _signedQty(String value) => bccomp(value, '0', 6) > 0 ? '+${qty(value)}' : qty(value);

String _opnameStatusLabel(Opname opname) => opname.statusLabel.isNotEmpty
    ? opname.statusLabel
    : switch (opname.status) {
        'posted' => 'Diposting',
        'void' => 'Dibatalkan',
        _ => 'Draf',
      };

Color _opnameColor(BuildContext context, String status) => switch (status) {
      'posted' => successText(context),
      'void' => dangerText(context),
      _ => mutedText(context),
    };

Color _orderColor(BuildContext context, String status) => switch (status) {
      'billed' => successText(context),
      'draft' || 'closed' => mutedText(context),
      _ => warningText(context),
    };

String _billStatusLabel(String? status) => switch (status) {
      'draft' => 'Draf',
      'open' => 'Belum dibayar',
      'partially_paid' => 'Dibayar sebagian',
      'paid' => 'Lunas',
      'void' => 'Batal',
      _ => status ?? '-',
    };

/// Fitur dikunci paket langganan: penjelasan, bukan galat.
class _PlanLocked extends StatelessWidget {
  const _PlanLocked({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => EmptyState(icon: Icons.lock_outline, title: 'Fitur tidak tersedia pada paket ini', message: storeSafeServerMessage(null, message));
}

/// Pesan galat di bawah form.
class _ErrorText extends StatelessWidget {
  const _ErrorText(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(top: 12), child: Text(text, style: TextStyle(color: dangerText(context), fontWeight: FontWeight.w500)));
}

/// Kartu berjudul untuk rincian.
class _Card extends StatelessWidget {
  const _Card({this.title, required this.children});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (title != null) ...[Text(title!, style: const TextStyle(fontWeight: FontWeight.w600)), const SizedBox(height: 6)],
              ...children,
            ]),
          ),
        ),
      );
}

/// Baris label–nilai kecil di kartu rincian.
class _Info extends StatelessWidget {
  const _Info(this.label, this.value);

  final String label;
  final String? value;

  @override
  Widget build(BuildContext context) => value == null || value!.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 120, child: Text(label, style: TextStyle(fontSize: 13, color: mutedText(context)))),
            Expanded(child: Text(value!, style: const TextStyle(fontSize: 13))),
          ]),
        );
}

/// Kotak keterangan (draf menunggu posting, menunggu persetujuan, ...).
class _Note extends StatelessWidget {
  const _Note(this.text, {super.key, this.icon = Icons.info_outline, this.color});

  final String text;
  final IconData icon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tone = color ?? mutedText(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: tone.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(Radii.m), border: Border.all(color: tone.withValues(alpha: 0.35))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 20, color: tone),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: const TextStyle(fontSize: 13.5, height: 1.35))),
      ]),
    );
  }
}

/// Tombol simpan dengan pemuat.
class _SaveButton extends StatelessWidget {
  const _SaveButton({super.key, required this.label, required this.saving, required this.onPressed});

  final String label;
  final bool saving;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
        onPressed: saving ? null : onPressed,
        child: saving ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white)) : Text(label),
      );
}

/// Tanya alasan (batalkan opname, tutup PO). Null bila dibatalkan.
/// [optional]: alasan boleh kosong (dikembalikan "").
Future<String?> _askReason(BuildContext context, {required String keyPrefix, required String title, required String message, required String confirm, String hint = '', bool optional = false}) => showDialog<String>(
      context: context,
      builder: (_) => _ReasonDialog(keyPrefix: keyPrefix, title: title, message: message, confirm: confirm, hint: hint, optional: optional),
    );

class _ReasonDialog extends StatefulWidget {
  const _ReasonDialog({required this.keyPrefix, required this.title, required this.message, required this.confirm, required this.hint, this.optional = false});

  final String keyPrefix;
  final String title;
  final String message;
  final String confirm;
  final String hint;
  final bool optional;

  @override
  State<_ReasonDialog> createState() => _ReasonDialogState();
}

class _ReasonDialogState extends State<_ReasonDialog> {
  // Milik dialog: dibuang setelah animasi tutupnya selesai.
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.message),
          const SizedBox(height: 12),
          TextField(
            key: Key('${widget.keyPrefix}-reason'),
            controller: _reason,
            autofocus: true,
            maxLength: 200,
            decoration: InputDecoration(labelText: widget.optional ? 'Alasan (opsional)' : 'Alasan', hintText: widget.hint),
            onChanged: (_) => setState(() {}),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Kembali')),
          FilledButton(
            key: Key('${widget.keyPrefix}-confirm'),
            style: FilledButton.styleFrom(backgroundColor: dangerText(context)),
            onPressed: _reason.text.trim().isEmpty && !widget.optional ? null : () => Navigator.pop(context, _reason.text.trim()),
            child: Text(widget.confirm),
          ),
        ],
      );
}

/// Daftar berkursor untuk bagian Catatan: tarik untuk memuat ulang, gulir
/// ke bawah untuk halaman berikutnya, dimuat ulang saat opname/PO berubah.
class _PagedList<T> extends ConsumerStatefulWidget {
  const _PagedList({super.key, required this.load, required this.itemBuilder, required this.emptyTitle, this.emptyMessage, this.onLocked});

  final Future<StockPage<T>> Function(StockOpsApi api, String? cursor) load;
  final Widget Function(BuildContext context, T item) itemBuilder;
  final String emptyTitle;
  final String? emptyMessage;

  /// Server menjawab `fitur_terkunci` (paket tidak termasuk fitur ini).
  final ValueChanged<String>? onLocked;

  @override
  ConsumerState<_PagedList<T>> createState() => _PagedListState<T>();
}

class _PagedListState<T> extends ConsumerState<_PagedList<T>> {
  final _scroll = ScrollController();
  final List<T> _items = [];
  String? _next;
  bool _loading = true;
  bool _loadingMore = false;
  Object? _error;
  String? _moreError;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients && _scroll.position.pixels > _scroll.position.maxScrollExtent - 240) {
        _loadMore();
      }
    });
    _reload();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final api = ref.read(stockOpsApiProvider);
    if (api == null) {
      return;
    }
    final generation = ++_generation;
    setState(() {
      _loading = _items.isEmpty;
      _loadingMore = false;
      _error = null;
    });
    try {
      final page = await widget.load(api, null);
      if (!mounted || generation != _generation) {
        return;
      }
      setState(() {
        _items
          ..clear()
          ..addAll(page.items);
        _next = page.next;
        _moreError = null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) {
        return;
      }
      if (_planLocked(error)) {
        widget.onLocked?.call((error as ApiException).message);
      }
      if (_items.isNotEmpty && !_planLocked(error)) {
        setState(() => _loading = false);
        showMessage(context, plainError(error), error: true);
        return;
      }
      setState(() {
        _items.clear();
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _loadMore({bool retry = false}) async {
    final api = ref.read(stockOpsApiProvider);
    if (api == null || _next == null || _loading || _loadingMore || (_moreError != null && !retry)) {
      return;
    }
    final generation = _generation;
    setState(() {
      _loadingMore = true;
      _moreError = null;
    });
    try {
      final page = await widget.load(api, _next);
      if (!mounted || generation != _generation) {
        return;
      }
      setState(() {
        _items.addAll(page.items);
        _next = page.next;
        _loadingMore = false;
      });
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _loadingMore = false;
          _moreError = plainError(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(stockOpsVersionProvider, (_, __) => _reload());
    ref.listen(stockOpsApiProvider, (previous, next) {
      if (previous == null && next != null) {
        _reload();
      }
    });
    if (_error != null && _items.isEmpty) {
      return _planLocked(_error) ? _PlanLocked(message: (_error as ApiException).message) : ReportProblem(error: _error!, what: 'Catatan', onRetry: _reload);
    }
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    return RefreshIndicator(
      onRefresh: _reload,
      child: SegmentedListView(
        controller: _scroll,
        // Ruang di bawah untuk tombol "Catat" Catatan.
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
        header: [
          if (_items.isEmpty) Padding(padding: const EdgeInsets.only(top: 32), child: EmptyState(icon: Icons.inbox_outlined, title: widget.emptyTitle, message: widget.emptyMessage)),
        ],
        itemCount: _items.length,
        itemBuilder: (context, index) => widget.itemBuilder(context, _items[index]),
        footer: [
          LoadMoreFooter(loading: _loadingMore, error: _moreError, onRetry: () => _loadMore(retry: true)),
          if (_next != null && !_loadingMore && _moreError == null) Center(child: TextButton(key: const Key('stock-load-more'), onPressed: _loadMore, child: const Text('Muat lagi'))),
        ],
      ),
    );
  }
}

/// Kepala bagian Catatan: penjelasan singkat + tombol tambah.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.text, this.action});

  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Row(children: [
          Expanded(child: Text(text, style: TextStyle(fontSize: 13, color: mutedText(context), height: 1.35))),
          if (action != null) ...[const SizedBox(width: 12), action!],
        ]),
      );
}

/// Ambil daftar barang untuk lembar pilih barang (cari [q] di server).
typedef StockProductLoader = Future<List<StockProduct>> Function(StockOpsApi api, String? q);

/// Pilih barang (bisa beberapa sekaligus) dari daftar stok server
/// (`ops/stock/products`): stok opname, PO, dan tagihan pemasok; stok gudang
/// + satuan; cari nama/SKU. [stockOnly] = hanya barang yang dikelola stoknya.
/// [load] mengganti sumber daftarnya (mis. barang berstok untuk Kirim stok).
Future<List<StockProduct>?> pickStockProducts(
  BuildContext context, {
  required String title,
  int? warehouseId,
  Set<int> exclude = const {},
  bool stockOnly = false,
  bool showCost = false,
  StockProductLoader? load,
  String? emptyMessage,
}) =>
    showModalBottomSheet<List<StockProduct>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ProductPickerSheet(title: title, warehouseId: warehouseId, exclude: exclude, stockOnly: stockOnly, showCost: showCost, load: load, emptyMessage: emptyMessage),
    );

/// Pilih satu barang (ketuk langsung memilih). Null bila ditutup.
Future<StockProduct?> pickStockProduct(BuildContext context, {required String title, int? warehouseId, bool stockOnly = false, String? emptyMessage}) async {
  final picked = await showModalBottomSheet<List<StockProduct>>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _ProductPickerSheet(title: title, warehouseId: warehouseId, stockOnly: stockOnly, single: true, emptyMessage: emptyMessage),
  );
  return picked == null || picked.isEmpty ? null : picked.first;
}

class _ProductPickerSheet extends ConsumerStatefulWidget {
  const _ProductPickerSheet({required this.title, this.warehouseId, this.exclude = const {}, this.stockOnly = false, this.showCost = false, this.load, this.single = false, this.emptyMessage});

  final String title;
  final int? warehouseId;
  final Set<int> exclude;

  /// Hanya barang yang stoknya dilacak (PO: barang tanpa stok tidak bisa diterima).
  final bool stockOnly;
  final bool showCost;

  /// Sumber daftar selain `ops/stock/products`.
  final StockProductLoader? load;

  /// Satu barang saja: ketuk langsung memilih, tanpa tombol Tambahkan.
  final bool single;
  final String? emptyMessage;

  @override
  ConsumerState<_ProductPickerSheet> createState() => _ProductPickerSheetState();
}

class _ProductPickerSheetState extends ConsumerState<_ProductPickerSheet> {
  /// Server membatasi 500 barang per jawaban; lebih dari itu dicari di server.
  static const int serverLimit = 500;

  List<StockProduct>? _products;
  Object? _error;
  bool _serverSearch = false;
  String _query = '';
  Timer? _debounce;
  final Map<int, StockProduct> _picked = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _load([String? query]) async {
    setState(() => _error = null);
    try {
      final api = ref.read(stockOpsApiProvider);
      if (api == null) {
        throw const ApiException('Perusahaan belum siap. Coba lagi.');
      }
      final products = widget.load != null ? await widget.load!(api, query) : await api.products(q: query, warehouseId: widget.warehouseId);
      if (!mounted) {
        return;
      }
      setState(() {
        _products = products;
        if (query == null) {
          _serverSearch = products.length >= serverLimit;
        }
      });
    } on ApiException catch (error) {
      // Tanpa hak lihat stok opname (mis. hanya boleh input tagihan): pakai
      // barang stok yang tersimpan di HP.
      if (error.status == 403 && !_planLocked(error) && widget.stockOnly && widget.load == null) {
        final local = await _localProducts();
        if (mounted && local != null) {
          setState(() => _products = local);
          return;
        }
      }
      if (mounted) {
        setState(() => _error = error);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error);
      }
    }
  }

  Future<List<StockProduct>?> _localProducts() async {
    final workspace = await ref.read(workspaceProvider.future);
    if (workspace == null) {
      return null;
    }
    return [
      for (final product in await workspace.local.products(query: ''))
        if (product.trackInventory && product.isActive)
          StockProduct(
            id: product.id,
            name: product.name,
            sku: product.sku,
            kindLabel: product.kindLabel,
            unit: product.unit,
            stock: product.stockQuantity ?? '0.000000',
            units: [StockUnit(name: product.unit), for (final unit in product.units) if (unit.name.toLowerCase() != product.unit.toLowerCase()) StockUnit(name: unit.name, factor: unit.factor)],
          ),
    ];
  }

  void _search(String value) {
    setState(() => _query = value);
    if (_serverSearch) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 350), () => _load(value.trim().isEmpty ? null : value.trim()));
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = _query.trim().toLowerCase();
    final shown = [
      for (final product in _products ?? const <StockProduct>[])
        if ((!widget.stockOnly || product.tracksStock) && (_serverSearch || query.isEmpty || '${product.name} ${product.sku ?? ''}'.toLowerCase().contains(query))) product,
    ];
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.85,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text(widget.title, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700))),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: TextField(key: const Key('pick-product-search'), decoration: const InputDecoration(hintText: 'Cari nama atau SKU barang', prefixIcon: Icon(Icons.search), isDense: true), onChanged: _search),
        ),
        Expanded(
          child: _error != null
              ? ReportProblem(error: _error!, what: 'Daftar barang', onRetry: () => _load(_serverSearch && query.isNotEmpty ? query : null))
              : _products == null
                  ? const Center(child: CircularProgressIndicator())
                  : shown.isEmpty
                      ? EmptyState(
                          icon: Icons.search_off_outlined,
                          title: 'Barang tidak ditemukan',
                          message: widget.emptyMessage ?? (widget.stockOnly ? 'Hanya barang yang stoknya dilacak yang bisa dipesan.' : 'Hanya barang & bahan baku (bukan jasa atau menu resep) yang bisa dihitung.'),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.only(bottom: 8),
                          itemCount: shown.length,
                          itemBuilder: (context, index) {
                            final product = shown[index];
                            final added = widget.exclude.contains(product.id);
                            final picked = _picked.containsKey(product.id);
                            final details = [
                              if (product.codeAndKind.isNotEmpty) product.codeAndKind,
                              'Stok ${qty(product.stock)} ${product.unit}',
                              if (widget.showCost && Money.isPositive(product.unitCost)) 'modal ${rupiah(product.unitCost)}/${product.unit}',
                            ].join(' · ');
                            if (widget.single) {
                              return ListTile(
                                key: Key('pick-product-${product.id}'),
                                title: Text(product.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                                subtitle: Text(details, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                                trailing: const Icon(Icons.chevron_right),
                                onTap: () => Navigator.pop(context, [product]),
                              );
                            }
                            return ListTile(
                              key: Key('pick-product-${product.id}'),
                              enabled: !added,
                              title: Text(product.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                              subtitle: Text(details, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                              trailing: added ? Text('Sudah ada', style: TextStyle(fontSize: 12, color: mutedText(context))) : Checkbox(value: picked, onChanged: (_) => setState(() => picked ? _picked.remove(product.id) : _picked[product.id] = product)),
                              onTap: () => setState(() => picked ? _picked.remove(product.id) : _picked[product.id] = product),
                            );
                          },
                        ),
        ),
        if (!widget.single)
          SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 12 + MediaQuery.viewInsetsOf(context).bottom),
              child: FilledButton(
                key: const Key('pick-product-done'),
                onPressed: _picked.isEmpty ? null : () => Navigator.pop(context, _picked.values.toList()),
                child: Text(_picked.isEmpty ? 'Pilih barang' : 'Tambahkan ${_picked.length} barang'),
              ),
            ),
          ),
      ]),
    );
  }
}

/// Pilihan satuan hitung/beli (hanya bila barang punya lebih dari satu).
class StockUnitChips extends StatelessWidget {
  const StockUnitChips({super.key, required this.keyPrefix, required this.product, required this.selected, required this.onSelected});

  final String keyPrefix;
  final StockProduct product;
  final StockUnit selected;
  final ValueChanged<StockUnit> onSelected;

  @override
  Widget build(BuildContext context) => product.units.length < 2
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('Satuan:', style: TextStyle(fontSize: 13, color: mutedText(context))),
            for (final unit in product.units)
              ChoiceChip(
                key: Key('$keyPrefix-${unit.name}'),
                label: Text(unit.isBase ? unit.name : '${unit.name} (${qty(unit.factor)} ${product.unit})'),
                selected: unit.name == selected.name,
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => onSelected(unit),
              ),
          ]),
        );
}

// ──────────────────────────────────────────────────────────── Stok opname

/// Penjelasan tiap jenis untuk pemilik usaha.
String _reasonHelp(String reason) => switch (reason) {
      'rusak' => 'Isi jumlah barang yang rusak, kedaluwarsa, atau hilang. Stok berkurang sebanyak itu dan dicatat sebagai kerugian.',
      'pemakaian' => 'Isi jumlah bahan yang dipakai di luar penjualan (dapur, produksi, contoh). Stok berkurang dan dicatat sebagai biaya bahan.',
      _ => 'Isi jumlah fisik hasil hitung di rak/gudang. Selisih dengan stok di sistem disesuaikan otomatis.',
    };

String _reasonShort(String reason) => switch (reason) {
      'rusak' => 'Rusak / hilang',
      'pemakaian' => 'Pemakaian bahan',
      _ => 'Hitung stok',
    };

IconData _reasonIcon(String reason) => switch (reason) {
      'rusak' => Icons.broken_image_outlined,
      'pemakaian' => Icons.kitchen_outlined,
      _ => Icons.fact_check_outlined,
    };

/// Pilih jenis catatan stok lalu buka formnya.
Future<void> _startOpname(BuildContext context) async {
  final reason = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Catat stok', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
          for (final reason in opnameReasons)
            ListTile(
              key: Key('opname-new-$reason'),
              leading: Icon(_reasonIcon(reason)),
              title: Text(opnameReasonLabel(reason)),
              subtitle: Text(_reasonHelp(reason), style: const TextStyle(fontSize: 12.5)),
              onTap: () => Navigator.pop(sheet, reason),
            ),
          const SizedBox(height: 8),
        ]),
      ),
    ),
  );
  if (reason != null && context.mounted) {
    await context.push('/stok-opname/baru/$reason');
  }
}

/// Catatan › Stok opname: daftar hitung stok / rusak / pemakaian bahan.
class StockOpnamesSection extends ConsumerWidget {
  const StockOpnamesSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(stockOptionsProvider);
    final options = value.valueOrNull;
    if (options == null) {
      return value.hasError ? ReportProblem(error: value.error!, what: 'Catatan', onRetry: () => ref.invalidate(stockOptionsProvider)) : const Center(child: CircularProgressIndicator());
    }
    final locked = options.stockLocked;
    if (locked != null) {
      return _PlanLocked(key: const Key('opname-locked'), message: locked.message);
    }
    final multiWarehouse = options.warehouses.length > 1;
    return Column(children: [
      _SectionHeader(
        text: 'Hitung stok, catat barang rusak/hilang, atau pemakaian bahan.',
        action: options.canCreate ? FilledButton.icon(key: const Key('opname-add'), onPressed: () => _startOpname(context), icon: const Icon(Icons.add), label: const Text('Catat stok')) : null,
      ),
      Expanded(
        child: _PagedList<Opname>(
          load: (api, cursor) => api.opnames(cursor: cursor),
          emptyTitle: 'Belum ada stok opname',
          emptyMessage: 'Hasil hitung stok, barang rusak, dan pemakaian bahan tampil di sini.',
          itemBuilder: (context, opname) => _OpnameTile(opname, showWarehouse: multiWarehouse),
        ),
      ),
    ]);
  }
}

class _OpnameTile extends StatelessWidget {
  const _OpnameTile(this.opname, {this.showWarehouse = false});

  final Opname opname;
  final bool showWarehouse;

  @override
  Widget build(BuildContext context) => ListTile(
        key: Key('opname-row-${opname.id}'),
        onTap: () => context.push('/stok-opname/${opname.id}'),
        title: Text(opnameReasonLabel(opname.reason), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
        subtitle: Text(
          [opname.number, if (opname.date != null) dateFromIso(opname.date!), '${opname.itemsCount} barang', if (showWarehouse && opname.warehouse != null) opname.warehouse!].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12),
        ),
        trailing: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(rupiah(opname.totalAdjustment), style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: signedColor(context, opname.totalAdjustment))),
          const SizedBox(height: 4),
          StatusPill(_opnameStatusLabel(opname), color: _opnameColor(context, opname.status)),
        ]),
      );
}

class _OpnameLine {
  _OpnameLine(this.product) : unit = product.units.isEmpty ? StockUnit(name: product.unit) : product.units.first;

  StockProduct product;
  StockUnit unit;
  final TextEditingController quantity = TextEditingController();
  final TextEditingController cost = TextEditingController();

  /// Harga modal diubah sendiri (tidak diisi ulang saat ganti satuan).
  bool costTouched = false;

  /// Isian qty sebagai string desimal; null bila kosong/bukan angka.
  String? get entered => parseQuantityInput(quantity.text);

  /// Stok sistem dalam satuan yang dipilih.
  String get system => bcdiv(product.stock, unit.factor, 6);

  /// Harga modal awal per satuan yang dipilih (HPP × isi satuan).
  void prefillCost() {
    if (!costTouched) {
      cost.text = Money.isPositive(product.unitCost) ? rupiahText(Money.mul(product.unitCost, unit.factor)) : '';
    }
  }

  void dispose() {
    quantity.dispose();
    cost.dispose();
  }
}

/// Catat stok opname/penyesuaian: [reason] hitung | rusak | pemakaian.
class OpnameFormScreen extends ConsumerStatefulWidget {
  const OpnameFormScreen({super.key, this.reason = 'hitung'});

  final String reason;

  @override
  ConsumerState<OpnameFormScreen> createState() => _OpnameFormScreenState();
}

class _OpnameFormScreenState extends ConsumerState<OpnameFormScreen> {
  final _form = GlobalKey<FormState>();
  late String _reason = opnameReasons.contains(widget.reason) ? widget.reason : 'hitung';
  int? _warehouseId;
  DateTime _date = DateTime.now();
  final _notes = TextEditingController();
  final List<_OpnameLine> _lines = [];
  bool _saving = false;
  String? _error;
  String? _lockedMessage;

  bool get _counting => _reason == 'hitung';

  /// Masalah isian qty satu baris (null = benar).
  String? _quantityProblem(String? text) {
    final parsed = parseQuantityInput(text ?? '');
    if ((text ?? '').trim().isEmpty) {
      return 'Isi jumlahnya.';
    }
    if (parsed == null) {
      return 'Isi dengan angka, mis. 2 atau 1,5.';
    }
    if (_counting ? bccomp(parsed, '0', 6) < 0 : bccomp(parsed, '0', 6) <= 0) {
      return _counting ? 'Jumlah fisik tidak boleh minus.' : 'Isi lebih dari 0.';
    }
    return null;
  }

  @override
  void dispose() {
    _notes.dispose();
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  int? _warehouseOf(StockOptions options) => _warehouseId ?? options.defaultWarehouseId ?? (options.warehouses.isEmpty ? null : options.warehouses.first.id);

  void _setReason(String reason) {
    if (reason == _reason) {
      return;
    }
    setState(() {
      // Hitung (jumlah fisik) ↔ rusak/pemakaian (jumlah berkurang): arti angka
      // berbeda, isian dikosongkan supaya tidak salah catat.
      if ((reason == 'hitung') != _counting) {
        for (final line in _lines) {
          line.quantity.clear();
        }
      }
      _reason = reason;
      _error = null;
    });
  }

  Future<void> _addProducts(StockOptions options) async {
    final picked = await pickStockProducts(
      context,
      title: _counting ? 'Barang yang dihitung' : (_reason == 'rusak' ? 'Barang rusak / hilang' : 'Bahan yang dipakai'),
      warehouseId: options.warehouses.length > 1 ? _warehouseOf(options) : null,
      exclude: {for (final line in _lines) line.product.id},
    );
    if (picked == null || !mounted) {
      return;
    }
    setState(() {
      for (final product in picked) {
        _lines.add(_OpnameLine(product)..prefillCost());
      }
      _error = null;
    });
  }

  /// Ganti gudang: stok sistem baris yang sudah ada ikut gudang baru.
  Future<void> _changeWarehouse(int id) async {
    setState(() => _warehouseId = id);
    if (_lines.isEmpty) {
      return;
    }
    try {
      final products = await ref.read(stockOpsApiProvider)!.products(warehouseId: id);
      if (!mounted) {
        return;
      }
      final stock = {for (final product in products) product.id: product.stock};
      setState(() {
        for (final line in _lines) {
          line.product = line.product.withStock(stock[line.product.id] ?? '0.000000');
        }
      });
    } catch (error) {
      if (mounted) {
        showMessage(context, plainError(error), error: true);
      }
    }
  }

  Future<void> _save(StockOptions options) async {
    if (_lines.isEmpty) {
      setState(() => _error = 'Tambahkan minimal satu barang.');
      return;
    }
    // Daftar dibangun malas: baris di luar layar dicek juga di sini.
    final invalid = _lines.indexWhere((line) => _quantityProblem(line.quantity.text) != null);
    if (!_form.currentState!.validate() || invalid >= 0) {
      setState(() => _error = invalid >= 0 ? '${_lines[invalid].product.name}: ${_quantityProblem(_lines[invalid].quantity.text)}' : 'Periksa isian jumlah di setiap barang.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final data = {
      'reason': _reason,
      'date': isoDate(_date),
      if (options.warehouses.length > 1 && _warehouseOf(options) != null) 'warehouse_id': _warehouseOf(options),
      if (_notes.text.trim().isNotEmpty) 'notes': _notes.text.trim(),
      'items': [
        for (final line in _lines)
          {
            'product_id': line.product.id,
            if (_counting) 'counted': line.entered else 'change': bcsub('0', line.entered!, 6),
            'unit': line.unit.name,
            if (_counting && bccomp(line.entered!, line.system, 6) > 0 && Money.isPositive(rupiahDigits(line.cost.text))) 'unit_cost': rupiahDigits(line.cost.text),
          },
      ],
    };
    try {
      final result = await ref.read(stockOpsApiProvider)!.createOpname(data);
      refreshAfterStockOps(ref);
      if (mounted) {
        showMessage(context, result.message);
        context.pushReplacement('/stok-opname/${result.opname.id}');
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          if (_planLocked(error)) {
            _lockedMessage = (error as ApiException).message;
          } else {
            _error = plainError(error);
          }
        });
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(stockOptionsProvider);
    final options = value.valueOrNull;
    return Scaffold(
      appBar: AppBar(title: Text(opnameReasonLabel(_reason))),
      body: options == null
          ? (value.hasError ? ReportProblem(error: value.error!, what: 'Stok opname', onRetry: () => ref.invalidate(stockOptionsProvider)) : const Center(child: CircularProgressIndicator()))
          : _lockedMessage != null || options.stockLocked != null
              ? _PlanLocked(key: const Key('opname-locked'), message: _lockedMessage ?? options.stockLocked!.message)
              : !options.canCreate
                  ? const EmptyState(icon: Icons.lock_outline, title: 'Belum punya akses', message: 'Anda belum punya hak mencatat stok opname. Minta akses ke pemilik usaha.')
                  : _body(context, options),
    );
  }

  Widget _body(BuildContext context, StockOptions options) => Form(
        key: _form,
        child: ListView(padding: _pagePadding(context), children: [
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final reason in opnameReasons)
              ChoiceChip(
                key: Key('opname-kind-$reason'),
                avatar: Icon(_reasonIcon(reason), size: 18),
                label: Text(_reasonShort(reason)),
                selected: _reason == reason,
                showCheckmark: false,
                onSelected: (_) => _setReason(reason),
              ),
          ]),
          Padding(padding: const EdgeInsets.only(top: 8, bottom: 16), child: Text(_reasonHelp(_reason), style: TextStyle(fontSize: 13, color: mutedText(context), height: 1.35))),
          if (options.warehouses.length > 1) ...[
            ChoiceField(
              key: const Key('opname-warehouse'),
              label: 'Gudang',
              icon: Icons.warehouse_outlined,
              choices: [for (final warehouse in options.warehouses) OpsChoice(id: warehouse.id, name: warehouse.name)],
              value: _warehouseOf(options),
              onChanged: (choice) {
                if (choice != null && choice.id != _warehouseOf(options)) {
                  _changeWarehouse(choice.id);
                }
              },
            ),
            const SizedBox(height: 12),
          ],
          DateField(label: 'Tanggal', value: _date, onChanged: (value) => setState(() => _date = value)),
          SectionTitle(_lines.isEmpty ? 'Barang' : 'Barang (${_lines.length})'),
          if (_lines.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(_counting ? 'Belum ada barang. Ketuk "Tambah barang" lalu pilih barang yang dihitung.' : 'Belum ada barang. Ketuk "Tambah barang" lalu pilih barangnya.', style: TextStyle(color: mutedText(context))),
            ),
          for (final (i, line) in _lines.indexed) _lineCard(context, i, line),
          OutlinedButton.icon(key: const Key('opname-add-product'), onPressed: () => _addProducts(options), icon: const Icon(Icons.add), label: const Text('Tambah barang')),
          const SizedBox(height: 16),
          TextFormField(
            key: const Key('opname-notes'),
            controller: _notes,
            maxLines: 2,
            maxLength: 500,
            decoration: InputDecoration(labelText: 'Catatan (opsional)', hintText: switch (_reason) { 'rusak' => 'Mis. kemasan bocor, kedaluwarsa', 'pemakaian' => 'Mis. untuk menu baru, contoh rasa', _ => 'Mis. hitung akhir bulan' }),
          ),
          if (!options.canPost) const _Note('Disimpan sebagai draf. Pengguna dengan hak posting stok opname perlu mempostingnya sebelum stok berubah.', key: Key('opname-draft-note')),
          if (_error != null) _ErrorText(_error!, key: const Key('opname-error')),
          const SizedBox(height: 16),
          _SaveButton(
            key: const Key('opname-save'),
            saving: _saving,
            label: !options.canPost ? 'Simpan sebagai draf' : (_counting ? 'Simpan & sesuaikan stok' : 'Simpan & kurangi stok'),
            onPressed: () => _save(options),
          ),
        ]),
      );

  Widget _lineCard(BuildContext context, int index, _OpnameLine line) {
    final entered = line.entered;
    final system = line.system;
    final unit = line.unit.name;
    Widget? result;
    var increase = false;
    if (entered != null) {
      if (_counting) {
        final difference = bcsub(entered, system, 6);
        final cmp = bccomp(difference, '0', 6);
        increase = cmp > 0;
        result = Text(
          cmp == 0 ? 'Sesuai, tidak ada selisih' : 'Selisih ${_signedQty(difference)} $unit',
          key: Key('opname-result-$index'),
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: cmp == 0 ? mutedText(context) : (increase ? successText(context) : dangerText(context))),
        );
      } else {
        final after = bcsub(system, entered, 6);
        final short = bccomp(after, '0', 6) < 0;
        result = Text(
          short ? 'Melebihi stok sistem (${qty(system)} $unit)' : 'Stok jadi ${qty(after)} $unit',
          key: Key('opname-result-$index'),
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: short ? dangerText(context) : mutedText(context)),
        );
      }
    }
    return Card(
      key: Key('opname-line-$index'),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(line.product.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text([if (line.product.codeAndKind.isNotEmpty) line.product.codeAndKind, 'Stok di sistem: ${qty(system)} $unit'].join(' · '), style: TextStyle(fontSize: 12.5, color: mutedText(context))),
                ]),
              ),
            ),
            IconButton(key: Key('opname-remove-$index'), tooltip: 'Hapus barang', icon: const Icon(Icons.close), onPressed: () => setState(() => _lines.removeAt(index).dispose())),
          ]),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              StockUnitChips(
                keyPrefix: 'opname-unit-$index',
                product: line.product,
                selected: line.unit,
                onSelected: (unit) => setState(() {
                  line.unit = unit;
                  line.prefillCost();
                }),
              ),
              const SizedBox(height: 10),
              TextFormField(
                key: Key('opname-qty-$index'),
                controller: line.quantity,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: switch (_reason) { 'rusak' => 'Jumlah rusak / hilang', 'pemakaian' => 'Jumlah dipakai', _ => 'Jumlah fisik' }, suffixText: unit),
                onChanged: (_) => setState(() {}),
                validator: _quantityProblem,
              ),
              if (result != null) Padding(padding: const EdgeInsets.only(top: 6), child: result),
              if (_counting && increase) ...[
                const SizedBox(height: 10),
                RupiahField(key: Key('opname-cost-$index'), controller: line.cost, label: 'Harga modal per $unit', helper: 'Untuk nilai stok yang bertambah', onChanged: (_) => line.costTouched = true),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}

class OpnameDetailScreen extends ConsumerStatefulWidget {
  const OpnameDetailScreen({super.key, required this.id});

  final int id;

  @override
  ConsumerState<OpnameDetailScreen> createState() => _OpnameDetailScreenState();
}

class _OpnameDetailScreenState extends ConsumerState<OpnameDetailScreen> {
  Opname? _opname;
  Object? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      await ref.read(workspaceProvider.future);
      final opname = await ref.read(stockOpsApiProvider)!.opname(widget.id);
      if (mounted) {
        setState(() => _opname = opname);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error);
      }
    }
  }

  Future<void> _run(Future<({Opname opname, String message})> Function(StockOpsApi api) action) async {
    setState(() => _busy = true);
    try {
      final result = await action(ref.read(stockOpsApiProvider)!);
      refreshAfterStockOps(ref);
      if (mounted) {
        setState(() => _opname = result.opname);
        showMessage(context, result.message);
      }
    } catch (error) {
      if (mounted) {
        showMessage(context, plainError(error), error: true);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _void() async {
    final reason = await _askReason(context, keyPrefix: 'opname-void', title: 'Batalkan stok opname?', message: 'Stok kembali seperti sebelum catatan ini.', confirm: 'Batalkan', hint: 'Mis. salah hitung');
    if (reason != null) {
      await _run((api) => api.voidOpname(widget.id, reason));
    }
  }

  Future<void> _delete() async {
    if (!await confirmOpsDelete(context, 'draf stok opname')) {
      return;
    }
    setState(() => _busy = true);
    try {
      final message = await ref.read(stockOpsApiProvider)!.deleteOpname(widget.id);
      refreshAfterStockOps(ref);
      if (mounted) {
        showMessage(context, message);
        context.pop(true);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        showMessage(context, plainError(error), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final opname = _opname;
    return Scaffold(
      appBar: AppBar(title: Text(opname == null ? 'Stok opname' : opnameReasonLabel(opname.reason), overflow: TextOverflow.ellipsis)),
      body: opname == null
          ? (_error != null ? ReportProblem(error: _error!, what: 'Stok opname', onRetry: _load) : const Center(child: CircularProgressIndicator()))
          : RefreshIndicator(onRefresh: _load, child: _body(context, opname)),
    );
  }

  Widget _body(BuildContext context, Opname opname) {
    final notes = opnameUserNotes(opname.notes);
    final counting = opname.reason == 'hitung';
    return ListView(padding: _pagePadding(context), children: [
      if (_busy) const Padding(padding: EdgeInsets.only(bottom: 8), child: LinearProgressIndicator()),
      _Card(children: [
        Row(children: [
          Expanded(child: Text(opname.number, key: const Key('opname-number'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
          StatusPill(_opnameStatusLabel(opname), color: _opnameColor(context, opname.status)),
        ]),
        const SizedBox(height: 8),
        _Info('Jenis', opnameReasonLabel(opname.reason)),
        _Info('Tanggal', opname.date == null ? null : dateFromIso(opname.date!)),
        _Info('Gudang', opname.warehouse),
        _Info('Dicatat oleh', opname.createdBy),
        _Info('Catatan', notes),
      ]),
      if (opname.isDraft) const _Note('Draf: stok belum berubah. Stok di sistem dihitung ulang saat diposting.'),
      _Card(title: 'Barang (${opname.items.length})', children: [
        for (final (i, line) in opname.items.indexed) ...[
          if (i > 0) const Divider(height: 16),
          Row(key: Key('opname-item-$i'), crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(line.name, style: const TextStyle(fontWeight: FontWeight.w500)),
                Text(
                  counting ? 'Sistem ${qty(line.systemQuantity)} · fisik ${qty(line.countedQuantity)} ${line.baseUnit}' : 'Stok sebelum ${qty(line.systemQuantity)} · sesudah ${qty(line.countedQuantity)} ${line.baseUnit}',
                  style: TextStyle(fontSize: 12.5, color: mutedText(context)),
                ),
                if (line.unit.toLowerCase() != line.baseUnit.toLowerCase()) Text('Dihitung dalam ${line.unit}', style: TextStyle(fontSize: 12, color: mutedText(context))),
                if (line.notes != null) Text(line.notes!, style: TextStyle(fontSize: 12, color: mutedText(context))),
              ]),
            ),
            const SizedBox(width: 12),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text('${_signedQty(line.difference)} ${line.baseUnit}', style: TextStyle(fontWeight: FontWeight.w600, color: signedColor(context, line.difference))),
              if (!Money.isZero(line.adjustmentValue)) Text(rupiah(line.adjustmentValue), style: TextStyle(fontSize: 12, color: mutedText(context))),
            ]),
          ]),
        ],
        const Divider(height: 20),
        AmountRow(opname.reason == 'rusak' ? 'Nilai kerugian' : 'Nilai penyesuaian', rupiah(opname.totalAdjustment), bold: true),
      ]),
      const SizedBox(height: 4),
      if (opname.canPost) ...[
        FilledButton.icon(key: const Key('opname-post'), onPressed: _busy ? null : () => _run((api) => api.postOpname(widget.id)), icon: const Icon(Icons.check), label: const Text('Posting sekarang')),
        const SizedBox(height: 8),
      ],
      if (opname.canVoid) ...[
        OutlinedButton.icon(key: const Key('opname-void'), onPressed: _busy ? null : _void, icon: Icon(Icons.undo, color: dangerText(context)), label: Text('Batalkan', style: TextStyle(color: dangerText(context)))),
        const SizedBox(height: 8),
      ],
      if (opname.canDelete)
        OutlinedButton.icon(key: const Key('opname-delete'), onPressed: _busy ? null : _delete, icon: Icon(Icons.delete_outline, color: dangerText(context)), label: Text('Hapus draf', style: TextStyle(color: dangerText(context)))),
    ]);
  }
}

// ──────────────────────────────────────────────────── Pesanan pembelian

/// Catatan › Pesanan pembelian (PO).
class PurchaseOrdersSection extends ConsumerStatefulWidget {
  const PurchaseOrdersSection({super.key});

  @override
  ConsumerState<PurchaseOrdersSection> createState() => _PurchaseOrdersSectionState();
}

class _PurchaseOrdersSectionState extends ConsumerState<PurchaseOrdersSection> {
  static const choices = [
    FilterChoice('Berjalan', {'status': 'open'}),
    FilterChoice('Draf', {'status': 'draft'}),
    FilterChoice('Selesai', {'status': 'done'}),
    FilterChoice('Semua', {'status': 'all'}),
  ];
  String _status = 'open';
  String _query = '';
  String? _locked;

  (String, String) get _empty => switch (_status) {
        'draft' => ('Belum ada draf PO', 'PO yang belum dikirim ke pemasok tampil di sini.'),
        'done' => ('Belum ada PO selesai', 'PO yang barangnya sudah diterima semua atau ditutup tampil di sini.'),
        'all' => ('Belum ada pesanan pembelian', 'Buat PO untuk memesan barang ke pemasok.'),
        _ => ('Belum ada PO berjalan', 'PO yang sudah dikirim dan menunggu barang datang tampil di sini.'),
      };

  @override
  Widget build(BuildContext context) {
    if (_locked != null) {
      return _PlanLocked(key: const Key('po-locked'), message: _locked!);
    }
    final canCreate = ref.watch(sessionProvider).valueOrNull?.tenant?.can('Create:Bill', fallback: true) ?? false;
    final (emptyTitle, emptyMessage) = _empty;
    return Column(children: [
      _SectionHeader(
        text: 'Pesan barang ke pemasok, lalu catat barang yang datang.',
        action: canCreate
            ? FilledButton.icon(
                key: const Key('po-add'),
                onPressed: () => context.push('/po/baru'),
                icon: const Icon(Icons.add),
                label: const Text('Buat PO'),
              )
            : null,
      ),
      RecordFilterBar(
        sectionKey: 'po',
        hint: 'Cari nomor PO atau pemasok',
        choices: choices,
        withDates: false,
        onChanged: (q, choice, _, __) => setState(() {
          _query = q;
          _status = choices[choice].params['status'] ?? 'open';
        }),
      ),
      Expanded(
        child: _PagedList<PurchaseOrder>(
          key: ValueKey('po-$_status-$_query'),
          load: (api, cursor) => api.purchaseOrders(status: _status, q: _query, cursor: cursor),
          onLocked: (message) => setState(() => _locked = message),
          emptyTitle: emptyTitle,
          emptyMessage: emptyMessage,
          itemBuilder: (context, order) => _PurchaseOrderTile(order),
        ),
      ),
    ]);
  }
}

class _PurchaseOrderTile extends StatelessWidget {
  const _PurchaseOrderTile(this.order);

  final PurchaseOrder order;

  @override
  Widget build(BuildContext context) => ListTile(
        key: Key('po-row-${order.id}'),
        onTap: () => context.push('/po/${order.id}'),
        title: Text(order.supplier ?? order.number, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
        subtitle: Text(
          [
            order.number,
            if (order.date != null) dateFromIso(order.date!),
            if (order.expectedDate != null && (order.status == 'ordered' || order.status == 'partially_billed' || order.status == 'draft')) 'tiba ${dateFromIso(order.expectedDate!)}',
            if (order.status == 'partially_billed') 'diterima ${order.receivedPercent}%',
          ].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12),
        ),
        trailing: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(rupiah(order.total), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
          const SizedBox(height: 4),
          StatusPill(order.statusLabel.isEmpty ? order.status : order.statusLabel, color: _orderColor(context, order.status)),
        ]),
      );
}

class _OrderLine {
  _OrderLine(this.product) : unit = product.units.isEmpty ? StockUnit(name: product.unit) : product.units.first;

  StockProduct product;
  StockUnit unit;
  final TextEditingController quantity = TextEditingController(text: '1');
  final TextEditingController price = TextEditingController();

  /// Harga diubah sendiri (tidak diisi ulang saat ganti satuan).
  bool priceTouched = false;

  String get quantityValue => parseQuantityInput(quantity.text) ?? '0.000000';

  static bool validQuantity(String? text) {
    final parsed = parseQuantityInput(text ?? '');
    return parsed != null && bccomp(parsed, '0', 6) > 0;
  }
  String get net => Money.mul(quantityValue, rupiahDigits(price.text));

  /// Harga beli awal: HPP/harga modal × isi satuan.
  void prefillPrice() {
    if (!priceTouched) {
      price.text = Money.isPositive(product.unitCost) ? rupiahText(Money.mul(product.unitCost, unit.factor)) : '';
    }
  }

  void dispose() {
    quantity.dispose();
    price.dispose();
  }
}

/// Tanggal opsional (perkiraan barang tiba), bisa dikosongkan.
class _OptionalDateField extends StatelessWidget {
  const _OptionalDateField({super.key, required this.label, required this.value, required this.firstDate, required this.onChanged});

  final String label;
  final DateTime? value;
  final DateTime firstDate;
  final ValueChanged<DateTime?> onChanged;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () async {
          final first = DateUtils.dateOnly(firstDate);
          final initial = value != null && !value!.isBefore(first) ? value! : first;
          final picked = await showDatePicker(context: context, initialDate: initial, firstDate: first, lastDate: first.add(const Duration(days: 365)));
          if (picked != null) {
            onChanged(picked);
          }
        },
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            prefixIcon: const Icon(Icons.local_shipping_outlined),
            suffixIcon: value == null ? const Icon(Icons.event_outlined) : IconButton(tooltip: 'Kosongkan', icon: const Icon(Icons.close), onPressed: () => onChanged(null)),
          ),
          isEmpty: value == null,
          child: Text(value == null ? '' : dateLabel(value!)),
        ),
      );
}

class PurchaseOrderFormScreen extends ConsumerStatefulWidget {
  const PurchaseOrderFormScreen({super.key});

  @override
  ConsumerState<PurchaseOrderFormScreen> createState() => _PurchaseOrderFormScreenState();
}

class _PurchaseOrderFormScreenState extends ConsumerState<PurchaseOrderFormScreen> {
  final _form = GlobalKey<FormState>();
  OpsChoice? _supplier;
  DateTime _date = DateTime.now();
  DateTime? _expected;
  int? _warehouseId;
  final _notes = TextEditingController();
  final _taxRate = TextEditingController();
  bool _hasTax = false;
  final List<_OrderLine> _lines = [];
  bool _saving = false;
  String? _error;
  String? _lockedMessage;

  @override
  void dispose() {
    _notes.dispose();
    _taxRate.dispose();
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  String get _rate => _hasTax ? Money.normalize(_taxRate.text.replaceAll(',', '.')) : '0.00';
  String get _subtotal => Money.add([for (final line in _lines) line.net]);
  String get _tax => Money.add([for (final line in _lines) Money.percent(line.net, _rate)]);
  String get _total => Money.add([_subtotal, _tax]);

  /// Gudang hanya dipilih bila perusahaan punya lebih dari satu (dari pilihan
  /// stok opname; tanpa hak itu: gudang utama).
  List<StockWarehouse> get _warehouses => ref.read(stockOptionsProvider).valueOrNull?.warehouses ?? const [];

  Future<void> _addProducts() async {
    final warehouses = _warehouses;
    final picked = await pickStockProducts(
      context,
      title: 'Barang yang dipesan',
      warehouseId: warehouses.length > 1 ? _warehouseId : null,
      exclude: {for (final line in _lines) line.product.id},
      stockOnly: true,
      showCost: true,
    );
    if (picked == null || !mounted) {
      return;
    }
    setState(() {
      for (final product in picked) {
        _lines.add(_OrderLine(product)..prefillPrice());
      }
      _error = null;
    });
  }

  Future<void> _save() async {
    if (_supplier == null) {
      setState(() => _error = 'Pilih pemasok atau ketik nama pemasok baru.');
      return;
    }
    if (_lines.isEmpty) {
      setState(() => _error = 'Tambahkan minimal satu barang.');
      return;
    }
    final invalid = _lines.indexWhere((line) => !_OrderLine.validQuantity(line.quantity.text));
    if (!_form.currentState!.validate() || invalid >= 0) {
      setState(() => _error = invalid >= 0 ? '${_lines[invalid].product.name}: isi qty lebih dari 0.' : 'Periksa isian qty dan harga di setiap barang.');
      return;
    }
    if (!Money.isPositive(_total)) {
      setState(() => _error = 'Total PO harus lebih dari nol. Isi harga belinya.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final warehouses = _warehouses;
    final data = {
      if (_supplier!.id > 0) 'supplier_id': _supplier!.id else 'supplier_name': _supplier!.name,
      'date': isoDate(_date),
      if (_expected != null) 'expected_date': isoDate(_expected!),
      if (warehouses.length > 1 && _warehouseId != null) 'warehouse_id': _warehouseId,
      if (_notes.text.trim().isNotEmpty) 'notes': _notes.text.trim(),
      'lines': [
        for (final line in _lines)
          {
            'product_id': line.product.id,
            'quantity': line.quantityValue,
            'unit': line.unit.name,
            'unit_price': rupiahDigits(line.price.text),
            if (_hasTax) 'tax_rate': _rate,
          },
      ],
    };
    try {
      final result = await ref.read(stockOpsApiProvider)!.createPurchaseOrder(data);
      refreshAfterStockOps(ref);
      if (_supplier!.id == 0) {
        ref.invalidate(opsOptionsProvider);
      }
      if (mounted) {
        showMessage(context, result.message);
        context.pushReplacement('/po/${result.order.id}');
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          if (_planLocked(error)) {
            _lockedMessage = (error as ApiException).message;
          } else {
            _error = plainError(error);
          }
        });
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Pemasok dari pilihan Operasional; gagal dimuat → tetap bisa ketik nama pemasok baru.
    final options = ref.watch(opsOptionsProvider).valueOrNull ?? const OpsOptions();
    final stockOptions = ref.watch(stockOptionsProvider).valueOrNull;
    final warehouses = stockOptions?.warehouses ?? const <StockWarehouse>[];
    return Scaffold(
      appBar: AppBar(title: const Text('Pesanan pembelian (PO)')),
      body: _lockedMessage != null
          ? _PlanLocked(key: const Key('po-locked'), message: _lockedMessage!)
          : Form(
              key: _form,
              child: ListView(padding: _pagePadding(context), children: [
                ChoiceField(
                  key: const Key('po-supplier'),
                  label: 'Pemasok',
                  icon: Icons.local_shipping_outlined,
                  choices: [...options.suppliers, if (_supplier != null && !options.suppliers.any((item) => item.id == _supplier!.id)) _supplier!],
                  value: _supplier?.id,
                  allowNew: true,
                  onChanged: (choice) => setState(() {
                    _supplier = choice;
                    _error = null;
                  }),
                ),
                const SizedBox(height: 12),
                DateField(
                  label: 'Tanggal PO',
                  value: _date,
                  onChanged: (value) => setState(() {
                    _date = value;
                    if (_expected != null && _expected!.isBefore(DateUtils.dateOnly(value))) {
                      _expected = null;
                    }
                  }),
                ),
                const SizedBox(height: 12),
                _OptionalDateField(key: const Key('po-expected'), label: 'Perkiraan barang tiba (opsional)', value: _expected, firstDate: _date, onChanged: (value) => setState(() => _expected = value)),
                if (warehouses.length > 1) ...[
                  const SizedBox(height: 12),
                  ChoiceField(
                    key: const Key('po-warehouse'),
                    label: 'Dikirim ke gudang',
                    icon: Icons.warehouse_outlined,
                    choices: [for (final warehouse in warehouses) OpsChoice(id: warehouse.id, name: warehouse.name)],
                    value: _warehouseId ?? stockOptions?.defaultWarehouseId,
                    onChanged: (choice) => setState(() => _warehouseId = choice?.id),
                  ),
                ],
                SectionTitle(_lines.isEmpty ? 'Barang' : 'Barang (${_lines.length})'),
                if (_lines.isEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('Belum ada barang. Ketuk "Tambah barang" lalu pilih barang yang dipesan.', style: TextStyle(color: mutedText(context)))),
                for (final (i, line) in _lines.indexed) _lineCard(context, i, line),
                OutlinedButton.icon(key: const Key('po-add-product'), onPressed: _addProducts, icon: const Icon(Icons.add), label: const Text('Tambah barang')),
                const SizedBox(height: 8),
                SwitchListTile(
                  key: const Key('po-tax'),
                  contentPadding: EdgeInsets.zero,
                  title: Text('Ada ${options.taxName} Masukan'),
                  value: _hasTax,
                  onChanged: (value) => setState(() {
                    _hasTax = value;
                    if (value && _taxRate.text.isEmpty) {
                      _taxRate.text = percentLabel(options.taxRate);
                    }
                  }),
                ),
                if (_hasTax)
                  TextFormField(
                    key: const Key('po-tax-rate'),
                    controller: _taxRate,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(labelText: 'Tarif ${options.taxName} (%)'),
                    onChanged: (_) => setState(() {}),
                  ),
                const SizedBox(height: 12),
                TextFormField(key: const Key('po-notes'), controller: _notes, maxLines: 2, maxLength: 1000, decoration: const InputDecoration(labelText: 'Catatan untuk pemasok (opsional)')),
                const SizedBox(height: 8),
                if (_hasTax) ...[AmountRow('Subtotal', rupiah(_subtotal)), AmountRow(options.taxName, rupiah(_tax))],
                AmountRow('Total', rupiah(_total), key: const Key('po-total'), bold: true, large: true),
                if (_error != null) _ErrorText(_error!, key: const Key('po-error')),
                const SizedBox(height: 16),
                _SaveButton(key: const Key('po-save'), label: 'Simpan pesanan', saving: _saving, onPressed: _save),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('PO langsung dikirim ke pemasok bila Anda berhak. Bila perlu persetujuan, PO disimpan sebagai draf dulu.', style: TextStyle(fontSize: 12, color: mutedText(context))),
                ),
              ]),
            ),
    );
  }

  Widget _lineCard(BuildContext context, int index, _OrderLine line) => Card(
        key: Key('po-line-$index'),
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(line.product.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                    Text([if (line.product.codeAndKind.isNotEmpty) line.product.codeAndKind, 'Stok sekarang ${qty(line.product.stock)} ${line.product.unit}'].join(' · '), style: TextStyle(fontSize: 12.5, color: mutedText(context))),
                  ]),
                ),
              ),
              IconButton(key: Key('po-remove-$index'), tooltip: 'Hapus barang', icon: const Icon(Icons.close), onPressed: () => setState(() => _lines.removeAt(index).dispose())),
            ]),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                StockUnitChips(
                  keyPrefix: 'po-unit-$index',
                  product: line.product,
                  selected: line.unit,
                  onSelected: (unit) => setState(() {
                    line.unit = unit;
                    line.prefillPrice();
                  }),
                ),
                const SizedBox(height: 10),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(
                    width: 120,
                    child: TextFormField(
                      key: Key('po-qty-$index'),
                      controller: line.quantity,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(labelText: 'Qty', suffixText: line.unit.name),
                      onChanged: (_) => setState(() {}),
                      validator: (value) => _OrderLine.validQuantity(value) ? null : 'Isi qty.',
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: RupiahField(
                      key: Key('po-price-$index'),
                      controller: line.price,
                      label: 'Harga beli per ${line.unit.name}',
                      onChanged: (_) => setState(() => line.priceTouched = true),
                    ),
                  ),
                ]),
                Align(alignment: Alignment.centerRight, child: Padding(padding: const EdgeInsets.only(top: 6), child: Text(rupiah(line.net), style: const TextStyle(fontWeight: FontWeight.w600)))),
              ]),
            ),
          ]),
        ),
      );
}

/// Rincian PO: kirim, terima barang (sebagian), tutup, hapus draf.
class PurchaseOrderDetailScreen extends ConsumerStatefulWidget {
  const PurchaseOrderDetailScreen({super.key, required this.id});

  final int id;

  @override
  ConsumerState<PurchaseOrderDetailScreen> createState() => _PurchaseOrderDetailScreenState();
}

class _PurchaseOrderDetailScreenState extends ConsumerState<PurchaseOrderDetailScreen> {
  PurchaseOrder? _order;
  Object? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      await ref.read(workspaceProvider.future);
      final order = await ref.read(stockOpsApiProvider)!.purchaseOrder(widget.id);
      if (mounted) {
        setState(() => _order = order);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error);
      }
    }
  }

  Future<void> _run(Future<({PurchaseOrder order, String message})> Function(StockOpsApi api) action) async {
    setState(() => _busy = true);
    try {
      final result = await action(ref.read(stockOpsApiProvider)!);
      refreshAfterStockOps(ref);
      if (mounted) {
        setState(() => _order = result.order);
        showMessage(context, result.message);
      }
    } catch (error) {
      if (mounted) {
        showMessage(context, plainError(error), error: true);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _receive(PurchaseOrder order) async {
    final result = await showModalBottomSheet<({PurchaseOrder order, String message})>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ReceiveSheet(order: order),
    );
    if (result != null && mounted) {
      refreshAfterStockOps(ref, bills: true);
      setState(() => _order = result.order);
      showMessage(context, result.message);
    }
  }

  Future<void> _close() async {
    final reason = await _askReason(context, keyPrefix: 'po-close', title: 'Tutup PO?', message: 'Sisa barang yang belum datang dianggap tidak jadi dikirim. Barang yang sudah diterima tetap tercatat.', confirm: 'Tutup PO', hint: 'Mis. pemasok kehabisan stok');
    if (reason != null) {
      await _run((api) => api.closePurchaseOrder(widget.id, reason));
    }
  }

  Future<void> _delete() async {
    if (!await confirmOpsDelete(context, 'draf PO')) {
      return;
    }
    setState(() => _busy = true);
    try {
      final message = await ref.read(stockOpsApiProvider)!.deletePurchaseOrder(widget.id);
      refreshAfterStockOps(ref);
      if (mounted) {
        showMessage(context, message);
        context.pop(true);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        showMessage(context, plainError(error), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final order = _order;
    return Scaffold(
      appBar: AppBar(title: Text(order?.number ?? 'Pesanan pembelian', overflow: TextOverflow.ellipsis)),
      body: order == null
          ? (_error != null
              ? (_planLocked(_error) ? _PlanLocked(key: const Key('po-locked'), message: (_error as ApiException).message) : ReportProblem(error: _error!, what: 'Pesanan pembelian', onRetry: _load))
              : const Center(child: CircularProgressIndicator()))
          : RefreshIndicator(onRefresh: _load, child: _body(context, order)),
    );
  }

  Widget _body(BuildContext context, PurchaseOrder order) => ListView(padding: _pagePadding(context), children: [
        if (_busy) const Padding(padding: EdgeInsets.only(bottom: 8), child: LinearProgressIndicator()),
        _Card(children: [
          Row(children: [
            Expanded(child: Text(order.supplier ?? '-', key: const Key('po-supplier-name'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
            StatusPill(order.statusLabel.isEmpty ? order.status : order.statusLabel, color: _orderColor(context, order.status)),
          ]),
          const SizedBox(height: 8),
          _Info('Nomor', order.number),
          _Info('Tanggal PO', order.date == null ? null : dateFromIso(order.date!)),
          _Info('Perkiraan tiba', order.expectedDate == null ? null : dateFromIso(order.expectedDate!)),
          _Info('Gudang', order.warehouse),
          _Info('Catatan', order.notes),
          if (order.status == 'closed') _Info('Ditutup', order.closeReason ?? '-'),
        ]),
        if (order.pendingApproval) _Note('Menunggu persetujuan atasan sebelum dikirim ke pemasok.', icon: Icons.hourglass_empty, color: warningText(context)),
        if (order.status == 'draft' && !order.pendingApproval) const _Note('Draf: belum dikirim ke pemasok.'),
        _Card(title: 'Barang', children: [
          for (final (i, line) in order.items.indexed) ...[
            if (i > 0) const Divider(height: 16),
            _OrderLineRow(key: Key('po-item-$i'), line: line, showReceived: order.status != 'draft'),
          ],
          const Divider(height: 20),
          if (Money.isPositive(order.taxTotal)) ...[AmountRow('Subtotal', rupiah(order.subtotal)), AmountRow('Pajak', rupiah(order.taxTotal))],
          AmountRow('Total', rupiah(order.total), bold: true, large: true),
          if (order.status == 'partially_billed') Text('Sudah diterima ${order.receivedPercent}%', style: TextStyle(fontSize: 12.5, color: mutedText(context))),
        ]),
        if (order.bills.isNotEmpty)
          _Card(title: 'Tagihan dari barang yang diterima', children: [
            for (final bill in order.bills)
              ListTile(
                key: Key('po-bill-${bill.id}'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                onTap: () async {
                  await context.push('/ops/tagihan/${bill.id}');
                  if (mounted) {
                    _load();
                  }
                },
                title: Text(bill.number ?? 'Draf', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                subtitle: Text('${bill.date == null ? '' : '${dateFromIso(bill.date!)} · '}${_billStatusLabel(bill.status)}', style: const TextStyle(fontSize: 12)),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [Text(rupiah(bill.total), style: const TextStyle(fontWeight: FontWeight.w600)), const Icon(Icons.chevron_right)]),
              ),
          ]),
        const SizedBox(height: 4),
        if (order.canReceive) ...[
          FilledButton.icon(key: const Key('po-receive'), onPressed: _busy ? null : () => _receive(order), icon: const Icon(Icons.move_to_inbox_outlined), label: const Text('Terima barang')),
          const SizedBox(height: 8),
        ],
        if (order.canOrder) ...[
          FilledButton.icon(key: const Key('po-order'), onPressed: _busy ? null : () => _run((api) => api.sendPurchaseOrder(widget.id)), icon: const Icon(Icons.send_outlined), label: const Text('Kirim ke pemasok')),
          const SizedBox(height: 8),
        ],
        if (order.canClose) ...[
          OutlinedButton.icon(key: const Key('po-close'), onPressed: _busy ? null : _close, icon: const Icon(Icons.block), label: const Text('Tutup PO')),
          const SizedBox(height: 8),
        ],
        if (order.canDelete)
          OutlinedButton.icon(key: const Key('po-delete'), onPressed: _busy ? null : _delete, icon: Icon(Icons.delete_outline, color: dangerText(context)), label: Text('Hapus draf', style: TextStyle(color: dangerText(context)))),
      ]);
}

/// Baris barang PO: dipesan / diterima / sisa.
class _OrderLineRow extends StatelessWidget {
  const _OrderLineRow({super.key, required this.line, required this.showReceived});

  final PurchaseOrderLine line;
  final bool showReceived;

  @override
  Widget build(BuildContext context) {
    final unit = line.unit ?? '';
    final muted = TextStyle(fontSize: 12.5, color: mutedText(context));
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(line.description, style: const TextStyle(fontWeight: FontWeight.w500)),
          Text('${showReceived ? 'Dipesan ' : ''}${qty(line.quantity)} $unit × ${rupiah(line.unitPrice)}${Money.isPositive(line.taxRate) ? ' · pajak ${percentLabel(line.taxRate)}%' : ''}', style: muted),
          if (showReceived)
            Text(
              'Diterima ${qty(line.receivedQuantity)} · sisa ${qty(line.remainingQuantity)} $unit',
              style: muted.copyWith(fontWeight: FontWeight.w600, color: Money.isZero(line.remainingQuantity) ? successText(context) : warningText(context)),
            ),
        ]),
      ),
      const SizedBox(width: 12),
      Text(rupiah(line.lineTotal), style: const TextStyle(fontWeight: FontWeight.w600)),
    ]);
  }
}

/// Terima barang PO: qty per baris (awal = sisa), no. surat jalan. Server
/// membuat tagihan pemasok dan menambah stok (bila berhak memposting).
class _ReceiveSheet extends ConsumerStatefulWidget {
  const _ReceiveSheet({required this.order});

  final PurchaseOrder order;

  @override
  ConsumerState<_ReceiveSheet> createState() => _ReceiveSheetState();
}

class _ReceiveSheetState extends ConsumerState<_ReceiveSheet> {
  late final List<PurchaseOrderLine> _lines = [for (final line in widget.order.items) if (bccomp(line.remainingQuantity, '0', 6) > 0) line];
  late final List<TextEditingController> _quantities = [for (final line in _lines) TextEditingController(text: _qtyInput(line.remainingQuantity))];
  final _reference = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final controller in _quantities) {
      controller.dispose();
    }
    _reference.dispose();
    super.dispose();
  }

  void _fill(bool remaining) => setState(() {
        for (final (i, line) in _lines.indexed) {
          _quantities[i].text = remaining ? _qtyInput(line.remainingQuantity) : '';
        }
      });

  Future<void> _save() async {
    final lines = <Map<String, dynamic>>[];
    for (final (i, line) in _lines.indexed) {
      final text = _quantities[i].text.trim();
      if (text.isEmpty) {
        continue;
      }
      final value = parseQuantityInput(text);
      if (value == null || bccomp(value, '0', 6) < 0) {
        setState(() => _error = 'Jumlah ${line.description} harus angka, mis. 2 atau 1,5.');
        return;
      }
      if (bccomp(value, line.remainingQuantity, 6) > 0) {
        setState(() => _error = 'Jumlah ${line.description} melebihi sisa pesanan (${qty(line.remainingQuantity)} ${line.unit ?? ''}).');
        return;
      }
      if (bccomp(value, '0', 6) > 0) {
        lines.add({'id': line.id, 'quantity': value});
      }
    }
    if (lines.isEmpty) {
      setState(() => _error = 'Isi jumlah barang yang diterima.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await ref.read(stockOpsApiProvider)!.receivePurchaseOrder(widget.order.id, {
        'lines': lines,
        if (_reference.text.trim().isNotEmpty) 'supplier_reference': _reference.text.trim(),
      });
      if (mounted) {
        Navigator.pop(context, (order: result.order, message: result.message));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = plainError(error));
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.9),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Terima barang', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text('Isi jumlah yang datang. Tagihan pemasok dibuat otomatis dan stok bertambah.', style: TextStyle(color: mutedText(context))),
            Wrap(alignment: WrapAlignment.end, children: [
              TextButton(key: const Key('po-receive-all'), onPressed: () => _fill(true), child: const Text('Isi semua sisa')),
              TextButton(key: const Key('po-receive-clear'), onPressed: () => _fill(false), child: const Text('Kosongkan')),
            ]),
            for (final (i, line) in _lines.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(line.description, style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text('Sisa ${qty(line.remainingQuantity)} ${line.unit ?? ''} dari ${qty(line.quantity)}', style: TextStyle(fontSize: 12.5, color: mutedText(context))),
                    ]),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 120,
                    child: TextField(
                      key: Key('po-receive-qty-$i'),
                      controller: _quantities[i],
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(labelText: 'Diterima', suffixText: line.unit, isDense: true),
                    ),
                  ),
                ]),
              ),
            const SizedBox(height: 4),
            TextField(key: const Key('po-receive-ref'), controller: _reference, maxLength: 100, decoration: const InputDecoration(labelText: 'No. surat jalan / nota pemasok (opsional)')),
            Text('Tanggal tagihan: hari ini (${dateLabel(DateTime.now())}), jatuh tempo 30 hari.', style: TextStyle(fontSize: 12, color: mutedText(context))),
            if (_error != null) _ErrorText(_error!, key: const Key('po-receive-error')),
            const SizedBox(height: 16),
            _SaveButton(key: const Key('po-receive-save'), label: 'Simpan penerimaan', saving: _saving, onPressed: _save),
          ]),
        ),
      );
}
