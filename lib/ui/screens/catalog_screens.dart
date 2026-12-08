import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/bcmath.dart';
import '../../core/format.dart';
import '../../core/money.dart';
import '../../data/api_client.dart';
import '../../data/catalog_api.dart';
import '../../data/ops_api.dart' show OpsChoice;
import '../../domain/models.dart' show LockedFeature;
import '../../services/ai_media.dart';
import '../../state/catalog_state.dart';
import '../../state/records_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/form_fields.dart';
import '../widgets/product_image.dart';
import '../widgets/report_widgets.dart' show ReportProblem;
import 'catatan_screen.dart' show RecordListView, StatusPill;
import 'ops_screens.dart' show LockedNotice;

// Katalog di HP (aplikasi ≥ 1.0.13, API.md › Katalog): barang, bahan baku,
// jasa, kategori, foto (unggah/AI), satuan lain, harga bertingkat,
// komposisi/resep, dan add-on/topping. Aturannya sama dengan form Katalog
// di web; server tetap memeriksa ulang. Kasir HP menerima perubahannya
// lewat sinkron biasa (dipicu setelah simpan).

/// Satuan bawaan barang baru per jenis.
String _defaultUnit(String type) => type == 'service' ? 'kali' : 'pcs';

/// "1.500000" → "1,5" untuk isian (tanpa titik ribuan supaya terbaca ulang benar).
String _qtyInput(String? value) {
  if (value == null) {
    return '';
  }
  final normalized = Money.normalize(value, 6);
  final trimmed = normalized.contains('.') ? normalized.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '') : normalized;
  return trimmed.replaceAll('.', ',');
}

/// Nominal untuk isian Rupiah; nol tampil "0" (bukan kosong) bila [keepZero].
String _moneyInput(String? value, {bool keepZero = false}) {
  if (value == null) {
    return '';
  }
  return Money.isZero(value) ? (keepZero ? '0' : '') : rupiahText(value);
}

String? _blankToNull(String text) => text.trim().isEmpty ? null : text.trim();

/// Isian qty berisi angka > 0 ("0,2", "200").
bool _positiveQty(String? text) {
  final value = parseQuantityInput(text ?? '');
  return value != null && bccomp(value, '0', 6) > 0;
}

/// "Fitur tidak tersedia pada paket ini." + sisa pesan server (paket yang membukanya).
String _lockedText(LockedFeature feature) {
  final rest = feature.message.split(RegExp(r'(?<=[.!?])\s+')).where((sentence) => !sentence.toLowerCase().contains('tidak tersedia pada paket ini')).join(' ').trim();
  return rest.isEmpty ? 'Fitur tidak tersedia pada paket ini.' : 'Fitur tidak tersedia pada paket ini. $rest';
}

/// Pilih jenis barang baru: Barang · Bahan baku · Jasa.
Future<String?> _pickNewType(BuildContext context) => showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Tambah ke katalog', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
            for (final (type, icon, label, hint) in const [
              ('product', Icons.inventory_2_outlined, 'Barang', 'Dijual di kasir, stoknya bisa dihitung.'),
              ('raw_material', Icons.layers_outlined, 'Bahan baku', 'Dipakai di resep atau produksi. Stoknya selalu dihitung.'),
              ('service', Icons.handyman_outlined, 'Jasa', 'Tanpa stok, mis. ongkos kirim, servis, atau pemasangan.'),
            ])
              ListTile(key: Key('catalog-new-$type'), leading: Icon(icon), title: Text(label), subtitle: Text(hint), onTap: () => Navigator.pop(sheet, type)),
            const SizedBox(height: 8),
          ]),
        ),
      ),
    );

// ───────────────────────────────────────────────────────────────── Daftar

/// Catatan › Katalog: barang, bahan baku, jasa (cari, filter jenis/kategori).
class CatalogSection extends ConsumerStatefulWidget {
  const CatalogSection({super.key});

  @override
  ConsumerState<CatalogSection> createState() => _CatalogSectionState();
}

class _CatalogSectionState extends ConsumerState<CatalogSection> {
  static const _types = <(String?, String)>[(null, 'Semua jenis'), ('product', 'Barang'), ('raw_material', 'Bahan baku'), ('service', 'Jasa')];
  final _search = TextEditingController();
  Timer? _debounce;
  String _q = '';
  String? _type;
  int? _categoryId;
  String? _categoryName;

  /// Pilih banyak barang (tekan lama satu baris): Pindah kategori sekaligus.
  final Set<int> _selected = {};
  bool _selecting = false;
  bool _busy = false;

  /// Batas satu kali pindah kategori (sama dengan server).
  static const _maxSelected = 1000;

  RecordQuery get _query => RecordQuery(RecordSection.catalog, {'q': _q, 'type': _type, 'category_id': _categoryId?.toString()});

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _setQuery(String value) {
    _debounce?.cancel();
    if (mounted && value.trim() != _q) {
      setState(() => _q = value.trim());
    }
  }

  Future<void> _refresh() async {
    try {
      await ref.read(catalogListProvider(_query).notifier).refresh();
    } catch (_) {
      // Galat tampil di daftar (Coba lagi).
    }
  }

  Future<void> _pickCategory(CatalogOptions options) async {
    final picked = await pickChoice(context, title: 'Kategori', choices: [
      const OpsChoice(id: 0, name: 'Semua kategori'),
      for (final category in options.categories) OpsChoice(id: category.id, name: category.name),
    ]);
    if (picked == null || !mounted) {
      return;
    }
    setState(() {
      _categoryId = picked.id == 0 ? null : picked.id;
      _categoryName = picked.id == 0 ? null : picked.name;
    });
  }

  void _startSelecting(CatalogItem item) => setState(() {
        _selecting = true;
        _selected.add(item.id);
      });

  void _toggle(CatalogItem item) => setState(() {
        if (!_selected.remove(item.id)) {
          _selected.add(item.id);
        }
        _selecting = _selected.isNotEmpty;
      });

  void _stopSelecting() => setState(() {
        _selecting = false;
        _selected.clear();
      });

  /// Pilih semua barang di filter sekarang: halaman yang belum dimuat ikut
  /// dimuat (maks. [_maxSelected]). Semua sudah terpilih = lepas semua.
  Future<void> _selectAll() async {
    final provider = catalogListProvider(_query);
    final loaded = ref.read(provider).valueOrNull;
    if (loaded == null) {
      return;
    }
    if (!loaded.hasMore && loaded.items.isNotEmpty && loaded.items.every((item) => _selected.contains(item.id))) {
      setState(() => _selected.removeAll([for (final item in loaded.items) item.id]));
      if (_selected.isEmpty) {
        _stopSelecting();
      }
      return;
    }
    setState(() => _busy = true);
    var list = loaded;
    try {
      while (list.hasMore && list.items.length < _maxSelected && list.loadMoreError == null) {
        await ref.read(provider.notifier).loadMore();
        final next = ref.read(provider).valueOrNull;
        if (next == null || next.items.length <= list.items.length) {
          break;
        }
        list = next;
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _selected.addAll([for (final item in list.items.take(_maxSelected)) item.id]);
          _selecting = _selected.isNotEmpty;
        });
      }
    }
    if (mounted && list.hasMore) {
      showMessage(context, 'Baru ${_selected.length} barang yang terpilih. Gulir ke bawah lalu tekan Pilih semua lagi untuk sisanya.');
    }
  }

  /// Pindah kategori barang terpilih: Tanpa kategori, kategori yang ada,
  /// atau kategori baru (bila boleh mengelola kategori).
  Future<void> _moveSelected(CatalogOptions options) async {
    final ids = [..._selected];
    if (ids.isEmpty) {
      return;
    }
    if (ids.length > _maxSelected) {
      showMessage(context, 'Paling banyak $_maxSelected barang sekali pindah.', error: true);
      return;
    }
    final picked = await pickChoice(
      context,
      title: 'Kategori',
      allowNew: options.allows('manage_categories'),
      choices: [
        const OpsChoice(id: -1, name: 'Tanpa kategori'),
        for (final category in options.categories) OpsChoice(id: category.id, name: category.name),
      ],
    );
    final api = ref.read(catalogApiProvider);
    if (picked == null || api == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      var categoryId = picked.id < 0 ? null : picked.id;
      if (picked.id == 0) {
        categoryId = (await api.saveCategory(picked.name)).category.id;
      }
      final result = await api.moveToCategory(ids, categoryId);
      refreshAfterCatalog(ref);
      if (mounted) {
        _stopSelecting();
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

  /// Bilah pilihan: jumlah terpilih, Pilih semua, Duplikat (satu barang),
  /// Pindah kategori.
  Widget _selectionBar(BuildContext context, CatalogOptions? options) {
    final count = _selected.length;
    final single = count == 1 ? ref.read(catalogListProvider(_query)).valueOrNull?.items.where((item) => item.id == _selected.first).firstOrNull : null;
    return Material(
      key: const Key('catalog-selection'),
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 12, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            IconButton(key: const Key('catalog-selection-close'), tooltip: 'Batal pilih', onPressed: _busy ? null : _stopSelecting, icon: const Icon(Icons.close)),
            Expanded(child: Text('$count barang dipilih', key: const Key('catalog-selection-count'), style: const TextStyle(fontWeight: FontWeight.w600))),
            TextButton(key: const Key('catalog-select-all'), onPressed: _busy ? null : _selectAll, child: const Text('Pilih semua')),
          ]),
          Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 4, children: [
            if (single != null && (options?.allows('create') ?? false))
              OutlinedButton.icon(
                key: const Key('catalog-selection-duplicate'),
                onPressed: _busy
                    ? null
                    : () async {
                        await duplicateCatalogProduct(context, ref, id: single.id, name: single.name);
                        if (mounted) {
                          _stopSelecting();
                        }
                      },
                icon: const Icon(Icons.copy_outlined),
                label: const Text('Duplikat'),
              ),
            FilledButton.icon(
              key: const Key('catalog-move-category'),
              onPressed: _busy || options == null ? null : () => _moveSelected(options),
              icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.drive_file_move_outline),
              label: const Text('Pindah kategori'),
            ),
          ]),
        ]),
      ),
    );
  }

  Future<void> _add() async {
    final type = await _pickNewType(context);
    if (type != null && mounted) {
      // Daftar dimuat ulang lewat catalogVersionProvider setelah disimpan.
      unawaited(context.push('/katalog/baru/$type'));
    }
  }

  Widget _filters(BuildContext context, CatalogOptions? options) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            key: const Key('catalog-search'),
            controller: _search,
            textInputAction: TextInputAction.search,
            onChanged: (value) {
              setState(() {});
              _debounce?.cancel();
              _debounce = Timer(const Duration(milliseconds: 400), () => _setQuery(value));
            },
            onSubmitted: _setQuery,
            decoration: InputDecoration(
              hintText: 'Cari nama, SKU, atau barcode',
              isDense: true,
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Hapus pencarian',
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        _search.clear();
                        _setQuery('');
                      },
                    ),
            ),
          ),
          SizedBox(
            height: 46,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(top: 6),
              // Kategori dulu: terlihat tanpa menggeser chip di HP tegak.
              child: Row(children: [
                InputChip(
                  key: const Key('catalog-category-filter'),
                  avatar: const Icon(Icons.sell_outlined, size: 18),
                  label: Text(_categoryName ?? 'Semua kategori'),
                  selected: _categoryId != null,
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  onPressed: options == null ? null : () => _pickCategory(options),
                  onDeleted: _categoryId == null
                      ? null
                      : () => setState(() {
                            _categoryId = null;
                            _categoryName = null;
                          }),
                  deleteIcon: const Icon(Icons.close, size: 16),
                ),
                const SizedBox(width: 6),
                for (final (value, label) in _types) ...[
                  ChoiceChip(
                    key: Key('catalog-type-${value ?? 'all'}'),
                    label: Text(label),
                    selected: _type == value,
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _type = value),
                  ),
                  const SizedBox(width: 6),
                ],
              ]),
            ),
          ),
        ]),
      );

  /// Tombol di atas daftar (ikut tergulir, tidak memakan layar).
  Widget _actions(BuildContext context, CatalogOptions? options) {
    final canCreate = options?.allows('create') ?? false;
    final canCategories = options?.allows('manage_categories') ?? false;
    if (!canCreate && !canCategories) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      // Wrap: huruf besar / layar sempit turun ke baris berikutnya, tidak meluap.
      child: Wrap(alignment: WrapAlignment.spaceBetween, spacing: 8, runSpacing: 8, children: [
        if (canCategories) OutlinedButton.icon(key: const Key('catalog-categories'), onPressed: () => context.push('/katalog/kategori'), icon: const Icon(Icons.sell_outlined), label: const Text('Kategori')),
        if (canCreate) FilledButton.icon(key: const Key('catalog-add'), onPressed: _add, icon: const Icon(Icons.add), label: const Text('Tambah')),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(catalogVersionProvider, (_, __) => _refresh());
    final options = ref.watch(catalogOptionsProvider).valueOrNull;
    final filtered = _q.isNotEmpty || _type != null || _categoryId != null;
    // Pilih banyak hanya untuk yang boleh mengubah barang.
    final canSelect = options?.allows('update') ?? false;
    final selecting = _selecting && canSelect;
    return Column(children: [
      _filters(context, options),
      if (selecting) _selectionBar(context, options),
      Expanded(
        child: RecordListView<CatalogItem>(
          provider: catalogListProvider,
          query: _query,
          emptyTitle: filtered ? 'Tidak ada yang cocok' : 'Katalog masih kosong',
          emptyMessage: filtered ? 'Coba kata lain atau ganti filternya.' : 'Tambahkan barang, bahan baku, atau jasa supaya bisa dipakai di kasir dan transaksi.',
          header: (context, _) => selecting ? const SizedBox.shrink() : _actions(context, options),
          itemBuilder: (context, item) => _CatalogTile(
            item: item,
            selecting: selecting,
            selected: _selected.contains(item.id),
            onToggle: () => _toggle(item),
            onLongPress: !canSelect || _busy ? null : () => selecting ? _toggle(item) : _startSelecting(item),
          ),
        ),
      ),
    ]);
  }
}

/// Duplikat barang dari daftar atau form: nama baru (bawaan "{nama}
/// (salinan)"), lalu form ubah salinannya dibuka ([replace] = ganti form
/// yang sedang terbuka). Stok tidak ikut, SKU dibuat baru, barcode kosong.
Future<void> duplicateCatalogProduct(BuildContext context, WidgetRef ref, {required int id, required String name, bool replace = false}) async {
  final api = ref.read(catalogApiProvider);
  if (api == null) {
    return;
  }
  final result = await showDialog<({CatalogDetail product, String message})>(
    context: context,
    builder: (_) => _DuplicateDialog(name: name, save: (newName) => api.duplicateProduct(id, name: newName)),
  );
  if (result == null || !context.mounted) {
    return;
  }
  refreshAfterCatalog(ref);
  showMessage(context, result.message);
  final path = '/katalog/barang/${result.product.item.id}';
  if (replace) {
    context.pushReplacement(path);
  } else {
    unawaited(context.push(path));
  }
}

/// Nama salinan; galat server tampil di bawah isian tanpa menutup dialog.
class _DuplicateDialog extends StatefulWidget {
  const _DuplicateDialog({required this.name, required this.save});

  final String name;
  final Future<({CatalogDetail product, String message})> Function(String name) save;

  @override
  State<_DuplicateDialog> createState() => _DuplicateDialogState();
}

class _DuplicateDialogState extends State<_DuplicateDialog> {
  late final _name = TextEditingController(text: '${widget.name} (salinan)');
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _name.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty) {
      setState(() => _error = 'Isi nama barang.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await widget.save(name);
      if (mounted) {
        Navigator.pop(context, result);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = plainError(error);
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Duplikat barang'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            key: const Key('catalog-duplicate-name'),
            controller: _name,
            autofocus: true,
            maxLength: 150,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _saving ? null : _submit(),
            decoration: InputDecoration(labelText: 'Nama barang baru', counterText: '', errorText: _error, errorMaxLines: 3),
          ),
          const SizedBox(height: 8),
          Text('Harga, satuan, resep, dan add-on ikut disalin dari data yang tersimpan. Stok mulai dari 0, kode dibuat baru, dan barcode dikosongkan.', style: TextStyle(fontSize: 12.5, color: mutedText(context))),
        ]),
        actions: [
          TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Batal')),
          FilledButton(
            key: const Key('catalog-duplicate-save'),
            onPressed: _saving ? null : _submit,
            child: _saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Text('Duplikat'),
          ),
        ],
      );
}

/// Satu baris katalog: foto, nama, jenis · kategori · SKU, stok, harga.
/// Saat memilih banyak ([selecting]) foto diganti kotak centang dan ketuk
/// = pilih / lepas.
class _CatalogTile extends StatelessWidget {
  const _CatalogTile({required this.item, this.selecting = false, this.selected = false, this.onToggle, this.onLongPress});

  final CatalogItem item;
  final bool selecting;
  final bool selected;
  final VoidCallback? onToggle;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final muted = mutedText(context);
    final details = [item.kindLabel ?? CatalogType.labelOf(item.type), if (item.categoryName != null) item.categoryName!, if (item.sku != null) item.sku!].join(' · ');
    final notes = [
      if (item.stock != null) 'Stok ${qty(item.stock)} ${item.unit}',
      if (item.isBundle) 'paket' else if (item.hasComposition) 'pakai resep',
      if (item.addonsCount > 0) '${item.addonsCount} add-on',
      if (!item.showInPos && !item.rawMaterial) 'tidak tampil di kasir',
    ].join(' · ');
    final empty = item.stock != null && Money.compare(item.stock, '0') <= 0;
    final sells = !item.rawMaterial || item.showInPos;
    return ListTile(
      key: Key('catalog-row-${item.id}'),
      selected: selecting && selected,
      onTap: selecting ? onToggle : () => context.push('/katalog/barang/${item.id}'),
      onLongPress: onLongPress,
      leading: selecting
          ? SizedBox(width: 48, height: 48, child: Center(child: Checkbox(key: Key('catalog-check-${item.id}'), value: selected, onChanged: (_) => onToggle?.call())))
          : ClipRRect(borderRadius: BorderRadius.circular(Radii.s), child: SizedBox(width: 48, height: 48, child: ProductImage(product: item.product, initialsSize: 15))),
      title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: item.isActive ? null : muted)),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(details, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
        if (notes.isNotEmpty) Text(notes, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: empty ? warningText(context) : muted)),
      ]),
      trailing: sells || !item.isActive
          ? Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
              if (sells) Text(rupiah(item.price), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
              if (item.isActive) Text('/ ${item.unit}', style: TextStyle(fontSize: 11, color: muted)) else ...[const SizedBox(height: 2), StatusPill('Nonaktif', color: muted)],
            ])
          : null,
    );
  }
}

// ──────────────────────────────────────────────────────────────── Form barang

/// Satuan lain: 1 [name] = [factor] satuan dasar, harga jual opsional.
class _UnitLine {
  _UnitLine({String name = '', String factor = '', String price = '', this.purchasePrice})
      : name = TextEditingController(text: name),
        factor = TextEditingController(text: factor),
        price = TextEditingController(text: price);

  final TextEditingController name;
  final TextEditingController factor;
  final TextEditingController price;

  /// Harga beli satuan ini (diatur di web), dikirim kembali apa adanya.
  final String? purchasePrice;

  void dispose() {
    name.dispose();
    factor.dispose();
    price.dispose();
  }
}

/// Harga bertingkat: mulai [minQuantity], harga per satuan, level pelanggan opsional.
class _TierLine {
  _TierLine({String minQuantity = '', String price = '', this.levelId, this.unit})
      : minQuantity = TextEditingController(text: minQuantity),
        price = TextEditingController(text: price);

  final TextEditingController minQuantity;
  final TextEditingController price;
  int? levelId;

  /// Satuan lain tingkat ini (diatur di web); null = satuan dasar.
  final String? unit;

  void dispose() {
    minQuantity.dispose();
    price.dispose();
  }
}

/// Baris komposisi atau add-on: takaran dalam satuan pilihan.
class _MeasureLine {
  _MeasureLine({required this.productId, required this.name, required this.unit, String quantity = '', String price = '', this.stockFormula = true})
      : quantity = TextEditingController(text: quantity),
        price = TextEditingController(text: price);

  final int productId;
  final String name;
  String unit;
  final TextEditingController quantity;

  /// Bahan resep: "Formula stok" — ikut menentukan stok menu. Tidak dicentang
  /// (mis. box kardus) = tetap berkurang saat terjual, tidak membuat menu habis.
  bool stockFormula;

  /// Harga tambahan add-on (kosong = 0, gratis).
  final TextEditingController price;

  void dispose() {
    quantity.dispose();
    price.dispose();
  }
}

/// Tambah ([type] = product | raw_material | service) atau ubah ([id]) barang.
class ProductFormScreen extends ConsumerStatefulWidget {
  const ProductFormScreen({super.key, this.type, this.id});

  final String? type;
  final int? id;

  @override
  ConsumerState<ProductFormScreen> createState() => _ProductFormScreenState();
}

class _ProductFormScreenState extends ConsumerState<ProductFormScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _sku = TextEditingController();
  final _barcode = TextEditingController();
  late final _unit = TextEditingController(text: _defaultUnit(_type));
  final _price = TextEditingController();
  final _cost = TextEditingController();
  final _taxRate = TextEditingController();
  final _minimumStock = TextEditingController();
  final _description = TextEditingController();
  late String _type = const ['product', 'raw_material', 'service'].contains(widget.type) ? widget.type! : 'product';
  int? _categoryId;
  String? _newCategory;
  bool _usesCompanyTax = true;
  late bool _trackInventory = _type != 'service';
  late bool _showInPos = _type != 'raw_material';
  bool _isActive = true;

  /// Paket / bundling: isi (komposisi) dicetak di list dapur, tanpa stok sendiri.
  bool _isBundle = false;
  bool _trackTouched = false;
  bool _posTouched = false;
  final List<_UnitLine> _units = [];
  final List<_TierLine> _tiers = [];
  final List<_MeasureLine> _components = [];
  final List<_MeasureLine> _addons = [];
  CatalogDetail? _detail;

  /// Baris terbaru (foto berubah tanpa memuat ulang form).
  CatalogItem? _item;
  late bool _loading = widget.id != null;
  Object? _loadError;
  bool _saving = false;
  bool _photoBusy = false;
  String? _photoStatus;
  String? _error;
  String? _deleteBlocker;
  Map<String, String> _fieldErrors = const {};

  bool get _editing => widget.id != null;
  bool get _goods => _type != 'service';
  bool get _raw => _type == 'raw_material';

  /// Paket hanya untuk Barang (bukan bahan baku / jasa).
  bool get _bundle => _type == 'product' && _isBundle;
  bool get _tracks => _raw || (_goods && _trackInventory && !_bundle);

  /// Punya harga jual: selain bahan baku, atau bahan baku yang dijual eceran di kasir.
  bool get _sells => !_raw || _showInPos;
  bool get _readOnly => _editing && _detail != null && !_detail!.canUpdate;

  @override
  void initState() {
    super.initState();
    if (_editing) {
      _load();
    }
  }

  @override
  void dispose() {
    for (final controller in [_name, _sku, _barcode, _unit, _price, _cost, _taxRate, _minimumStock, _description]) {
      controller.dispose();
    }
    for (final line in _units) {
      line.dispose();
    }
    for (final line in _tiers) {
      line.dispose();
    }
    for (final line in [..._components, ..._addons]) {
      line.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final detail = await ref.read(catalogApiProvider)!.product(widget.id!);
      if (mounted) {
        setState(() => _apply(detail));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _loadError = error);
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  /// Isi form dari data server.
  void _apply(CatalogDetail detail) {
    final item = detail.item;
    _detail = detail;
    _item = item;
    _type = item.type;
    _name.text = item.name;
    _sku.text = item.sku ?? '';
    _barcode.text = detail.barcode ?? '';
    _unit.text = item.unit;
    _price.text = _moneyInput(item.price, keepZero: !item.rawMaterial || item.showInPos);
    _cost.text = _moneyInput(detail.costPrice, keepZero: true);
    _usesCompanyTax = detail.usesCompanyTax;
    _taxRate.text = percentLabel(detail.taxRate);
    _trackInventory = detail.trackInventory;
    _minimumStock.text = _qtyInput(detail.minimumStock);
    _description.text = detail.description ?? '';
    _showInPos = item.showInPos;
    _isActive = item.isActive;
    _isBundle = item.isBundle;
    _categoryId = detail.categoryId;
    _newCategory = null;
    _trackTouched = true;
    _posTouched = true;
    _deleteBlocker = detail.deleteBlocker;
    for (final line in _units) {
      line.dispose();
    }
    for (final line in _tiers) {
      line.dispose();
    }
    for (final line in [..._components, ..._addons]) {
      line.dispose();
    }
    _units
      ..clear()
      ..addAll([for (final unit in detail.units) _UnitLine(name: unit.name, factor: _qtyInput(unit.factor), price: _moneyInput(unit.price, keepZero: true), purchasePrice: unit.purchasePrice)]);
    _tiers
      ..clear()
      ..addAll([for (final tier in detail.tiers) _TierLine(minQuantity: _qtyInput(tier.minQuantity), price: _moneyInput(tier.price, keepZero: true), levelId: tier.customerLevelId, unit: tier.unit)]);
    _components
      ..clear()
      ..addAll([for (final row in detail.components) _MeasureLine(productId: row.id, name: row.name, unit: row.unit, quantity: _qtyInput(row.quantity), stockFormula: row.stockFormula)]);
    _addons
      ..clear()
      ..addAll([for (final row in detail.addons) _MeasureLine(productId: row.id, name: row.name, unit: row.unit, quantity: _qtyInput(row.quantity), price: _moneyInput(row.price))]);
  }

  void _setType(String type, CatalogOptions options) => setState(() {
        final previousDefault = _defaultUnit(_type);
        _type = type;
        if (!_posTouched) {
          _showInPos = options.type(type).showInPos;
        }
        if (!_trackTouched) {
          _trackInventory = type != 'service' && !(type == 'product' && _components.isNotEmpty);
        }
        if (_unit.text.trim().isEmpty || _unit.text.trim() == previousDefault) {
          _unit.text = _defaultUnit(type);
        }
      });

  Future<void> _pickUnit(CatalogOptions options) async {
    final picked = await pickChoice(context, title: 'Satuan', allowNew: true, choices: [for (final (i, unit) in options.units.indexed) OpsChoice(id: i + 1, name: unit)]);
    if (picked != null && mounted) {
      setState(() => _unit.text = picked.name);
    }
  }

  /// Pilih bahan (komposisi: barang/bahan baku), isi paket (barang dulu),
  /// atau add-on (semua jenis).
  Future<void> _addMeasure(CatalogOptions options, {required bool addon}) async {
    final taken = {for (final line in addon ? _addons : _components) line.productId};
    final productsFirst = addon || _bundle;
    int order(String type) => switch (type) {
          'raw_material' => productsFirst ? 1 : 0,
          'product' => productsFirst ? 0 : 1,
          _ => 2,
        };
    final candidates = [
      for (final item in options.pickable)
        if (item.id != widget.id && !taken.contains(item.id) && (addon || item.goods)) item,
    ]..sort((a, b) {
        final byType = order(a.type).compareTo(order(b.type));
        return byType != 0 ? byType : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    if (candidates.isEmpty) {
      showMessage(
        context,
        addon
            ? 'Belum ada barang lain di katalog untuk dijadikan add-on/topping.'
            : _bundle
                ? 'Belum ada barang lain di katalog untuk dijadikan isi paket.'
                : 'Belum ada bahan di katalog. Tambahkan bahan baku dulu.',
      );
      return;
    }
    final picked = await pickChoice(
      context,
      title: addon ? 'Add-on/topping' : (_bundle ? 'Isi paket' : 'Bahan'),
      choices: [for (final item in candidates) OpsChoice(id: item.id, name: '${item.name} (${item.unit})', group: CatalogType.labelOf(item.type))],
    );
    final item = picked == null ? null : options.pickableById(picked.id);
    if (item == null || !mounted) {
      return;
    }
    setState(() {
      (addon ? _addons : _components).add(_MeasureLine(productId: item.id, name: item.name, unit: item.unit, quantity: addon ? '1' : ''));
      // Seperti web: barang baru dengan resep stoknya dihitung dari bahan.
      if (!addon && !_editing && !_trackTouched && _type == 'product' && _components.length == 1) {
        _trackInventory = false;
      }
    });
  }

  /// Satuan takaran yang bisa dipilih untuk baris ini (satuan sekarang selalu ada).
  List<String> _unitChoices(_MeasureLine line, CatalogOptions options) {
    final names = <String>[];
    for (final unit in options.pickableById(line.productId)?.units ?? const <CatalogUnitOption>[]) {
      if (!names.any((name) => name.toLowerCase() == unit.name.toLowerCase())) {
        names.add(unit.name);
      }
    }
    final current = names.where((name) => name.toLowerCase() == line.unit.toLowerCase()).firstOrNull;
    if (current == null) {
      names.insert(0, line.unit);
    } else {
      line.unit = current;
    }
    return names;
  }

  Map<String, dynamic> _payload(CatalogOptions options) {
    bool open(String feature) => !options.locked.containsKey(feature);
    return {
      'type': _type,
      'name': _name.text.trim(),
      if (_newCategory != null) 'category_name': _newCategory else 'category_id': _categoryId,
      'sku': _blankToNull(_sku.text),
      'barcode': _blankToNull(_barcode.text),
      'unit': _unit.text.trim(),
      if (_sells) 'price': rupiahDigits(_price.text),
      'cost_price': _cost.text.trim().isEmpty ? null : rupiahDigits(_cost.text),
      if (_sells) 'uses_company_tax': _usesCompanyTax,
      if (_sells && !_usesCompanyTax) 'tax_rate': Money.normalize(_taxRate.text.trim().replaceAll(',', '.')),
      'is_active': _isActive,
      'show_in_pos': _showInPos,
      if (_goods && !_raw && open('stock')) 'track_inventory': _trackInventory && !_bundle,
      'minimum_stock': _tracks && _minimumStock.text.trim().isNotEmpty ? parseQuantityInput(_minimumStock.text) : null,
      'description': _blankToNull(_description.text),
      if (_goods)
        'units': [
          for (final line in _units)
            {
              'name': line.name.text.trim(),
              'factor': parseQuantityInput(line.factor.text),
              'price': line.price.text.trim().isEmpty ? null : rupiahDigits(line.price.text),
              if (line.purchasePrice != null) 'purchase_price': line.purchasePrice,
            },
        ],
      if (_sells && open('price_tiers'))
        'price_tiers': [
          for (final line in _tiers) {if (line.unit != null) 'unit': line.unit, 'customer_level_id': line.levelId, 'min_quantity': parseQuantityInput(line.minQuantity.text), 'price': rupiahDigits(line.price.text)},
        ],
      if (_goods && open('recipes')) 'components': [for (final line in _components) {'component_id': line.productId, 'quantity': parseQuantityInput(line.quantity.text), 'unit': line.unit, 'stock_formula': line.stockFormula}],
      // Paket / bundling (server Desember 2026; server lama mengabaikannya).
      if (_type == 'product' && open('recipes')) 'is_bundle': _isBundle,
      if (_sells && open('addons')) 'addons': [for (final line in _addons) {'addon_id': line.productId, 'quantity': parseQuantityInput(line.quantity.text), 'unit': line.unit, 'price': rupiahDigits(line.price.text)}],
    };
  }

  /// Galat validasi server per isian (`name`, `units.0.factor`, ...).
  static Map<String, String> _errorsOf(ApiException error) {
    final errors = error.data?['errors'];
    if (errors is! Map) {
      return const {};
    }
    return {
      for (final entry in errors.entries)
        entry.key.toString(): entry.value is List && (entry.value as List).isNotEmpty ? (entry.value as List).first.toString() : entry.value.toString(),
    };
  }

  Future<void> _save(CatalogOptions options) async {
    setState(() {
      _fieldErrors = const {};
      _error = null;
    });
    if (!_form.currentState!.validate()) {
      setState(() => _error = 'Periksa isian yang ditandai merah.');
      return;
    }
    if (_bundle && !options.locked.containsKey('recipes') && _components.isEmpty) {
      setState(() => _error = 'Isi paket belum diisi. Tambahkan minimal satu barang.');
      return;
    }
    setState(() => _saving = true);
    try {
      final result = await ref.read(catalogApiProvider)!.saveProduct(_payload(options), id: widget.id);
      refreshAfterCatalog(ref);
      if (!mounted) {
        return;
      }
      if (!_editing) {
        // Foto hanya bisa ditambahkan setelah barangnya ada: lanjut ke form ubah.
        showMessage(context, '${result.message}. Sekarang Anda bisa menambah foto.');
        context.pushReplacement('/katalog/barang/${result.product.item.id}');
        return;
      }
      showMessage(context, result.message);
      context.pop(true);
    } on ApiException catch (error) {
      if (mounted) {
        setState(() {
          _fieldErrors = _errorsOf(error);
          _error = error.message;
        });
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

  Future<void> _delete() async {
    final name = _item?.name ?? _name.text;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Hapus $name?'),
        content: const Text('Barang ini dihapus dari katalog dan tidak tampil lagi di kasir. Tidak bisa dikembalikan.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Batal')),
          FilledButton(key: const Key('catalog-delete-confirm'), style: FilledButton.styleFrom(backgroundColor: dangerText(dialog)), onPressed: () => Navigator.pop(dialog, true), child: const Text('Hapus')),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    try {
      final message = await ref.read(catalogApiProvider)!.deleteProduct(widget.id!);
      refreshAfterCatalog(ref);
      if (mounted) {
        showMessage(context, message);
        context.pop(true);
      }
    } on ApiException catch (error) {
      if (mounted) {
        if (error.code == 'sudah_dipakai') {
          setState(() => _deleteBlocker = error.message);
        }
        showMessage(context, error.message, error: true);
      }
    } catch (error) {
      if (mounted) {
        showMessage(context, plainError(error), error: true);
      }
    }
  }

  // Foto ------------------------------------------------------------------

  Future<void> _photoAction(String status, Future<({CatalogItem product, String message})> Function(CatalogApi api) action) async {
    setState(() {
      _photoBusy = true;
      _photoStatus = status;
    });
    try {
      final result = await action(ref.read(catalogApiProvider)!);
      refreshAfterCatalog(ref);
      if (mounted) {
        setState(() => _item = result.product);
        showMessage(context, result.message);
      }
    } on ApiException catch (error) {
      if (!mounted) {
        return;
      }
      if (error.code == 'fitur_terkunci') {
        await showLockedFeature(context, LockedFeature(label: 'Foto barang dengan AI', message: error.message));
      } else {
        showMessage(context, error.message, error: true);
      }
    } catch (error) {
      if (mounted) {
        showMessage(context, plainError(error, fallback: 'Foto belum bisa disimpan. Coba lagi.'), error: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _photoBusy = false;
          _photoStatus = null;
        });
      }
    }
  }

  Future<void> _pickPhoto({required bool camera}) async {
    final picked = await ref.read(aiMediaPickerProvider).pickImage(camera: camera).catchError((Object error) {
      if (mounted) {
        showMessage(context, camera ? 'Kamera belum bisa dibuka. Periksa izin kamera untuk Infois.' : 'Galeri belum bisa dibuka. Periksa izin foto untuk Infois.', error: true);
      }
      return null;
    });
    if (picked == null || !mounted) {
      return;
    }
    if (picked.size > 2 * 1024 * 1024) {
      showMessage(context, 'Ukuran foto maksimal 2 MB. Pilih foto lain.', error: true);
      return;
    }
    await _photoAction('Mengunggah foto…', (api) => api.uploadPhoto(widget.id!, picked.path, name: picked.name));
  }

  Future<void> _removePhoto() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Hapus foto?'),
        content: const Text('Kartu barang di kasir kembali memakai inisial nama.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Batal')),
          FilledButton(key: const Key('catalog-photo-remove-confirm'), onPressed: () => Navigator.pop(dialog, true), child: const Text('Hapus foto')),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _photoAction('Menghapus foto…', (api) => api.deletePhoto(widget.id!));
    }
  }

  Future<void> _generatePhoto(CatalogOptions options) async {
    final choice = await showModalBottomSheet<({String? style, String notes, bool useCurrent})>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AiPhotoSheet(photo: options.aiPhoto, hasPhoto: _item?.hasPhoto ?? false),
    );
    if (choice == null || !mounted) {
      return;
    }
    await _photoAction('Sedang membuat foto. Biasanya kurang dari satu menit…', (api) => api.generatePhoto(widget.id!, style: choice.style, notes: choice.notes, useCurrentPhoto: choice.useCurrent));
  }

  // Tampilan --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final optionsValue = ref.watch(catalogOptionsProvider);
    final label = CatalogType.labelOf(_type).toLowerCase();
    final canDuplicate = _editing && _item != null && !_loading && (optionsValue.valueOrNull?.allows('create') ?? false);
    return Scaffold(
      appBar: AppBar(
        title: Text(_editing ? 'Ubah $label' : 'Tambah $label'),
        actions: [
          if (canDuplicate)
            PopupMenuButton<String>(
              key: const Key('catalog-more'),
              tooltip: 'Lainnya',
              onSelected: (value) {
                if (value == 'duplicate') {
                  duplicateCatalogProduct(context, ref, id: widget.id!, name: _item!.name, replace: true);
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'duplicate', key: Key('catalog-duplicate'), child: ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.copy_outlined), title: Text('Duplikat'))),
              ],
            ),
        ],
      ),
      body: _loadError != null
          ? ReportProblem(error: _loadError!, what: 'Katalog', onRetry: _load)
          : _loading
              ? const Center(child: CircularProgressIndicator())
              : optionsValue.when(
                  loading: () => const Center(child: CircularProgressIndicator()),
                  error: (error, _) => ReportProblem(error: error, what: 'Katalog', onRetry: () => ref.invalidate(catalogOptionsProvider)),
                  data: (options) => _body(context, options),
                ),
    );
  }

  Widget _body(BuildContext context, CatalogOptions options) {
    final muted = mutedText(context);
    final detail = _detail;
    final typeLocked = detail?.typeLocked ?? false;
    final unit = _unit.text.trim().isEmpty ? 'satuan' : _unit.text.trim();
    final categories = [
      if (_categoryId != null || _newCategory != null) const OpsChoice(id: -1, name: 'Tanpa kategori'),
      for (final category in options.categories) OpsChoice(id: category.id, name: category.name),
      if (_newCategory != null) OpsChoice(id: 0, name: _newCategory!),
    ];
    final stockLock = options.locked['stock'];
    final fields = <Widget>[
      Text('Jenis', style: TextStyle(fontSize: 13, color: muted)),
      const SizedBox(height: 6),
      SegmentedButton<String>(
        key: const Key('catalog-type'),
        segments: [for (final type in options.types) ButtonSegment(value: type.value, label: Text(type.label, key: Key('catalog-type-${type.value}')))],
        selected: {_type},
        showSelectedIcon: false,
        onSelectionChanged: typeLocked ? null : (value) => _setType(value.first, options),
      ),
      if (typeLocked || _raw)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            typeLocked ? 'Jenis tidak bisa diganti karena barang ini sudah punya mutasi stok.' : 'Bahan baku: stoknya selalu dihitung dan bawaannya tidak tampil di kasir.',
            style: TextStyle(fontSize: 12, color: muted),
          ),
        ),
      const SizedBox(height: 16),
      TextFormField(
        key: const Key('catalog-name'),
        controller: _name,
        textCapitalization: TextCapitalization.sentences,
        maxLength: 150,
        decoration: InputDecoration(labelText: 'Nama', counterText: '', errorText: _fieldErrors['name']),
        validator: (value) => (value ?? '').trim().isEmpty ? 'Isi nama ${CatalogType.labelOf(_type).toLowerCase()}.' : null,
      ),
      const SizedBox(height: 12),
      ChoiceField(
        key: const Key('catalog-category'),
        label: 'Kategori (opsional)',
        icon: Icons.sell_outlined,
        choices: categories,
        value: _newCategory != null ? 0 : _categoryId,
        allowNew: true,
        errorText: _fieldErrors['category_name'] ?? _fieldErrors['category_id'],
        onChanged: (choice) => setState(() {
          if (choice == null || choice.id < 0) {
            _categoryId = null;
            _newCategory = null;
          } else if (choice.id == 0) {
            _categoryId = null;
            _newCategory = choice.name;
          } else {
            _categoryId = choice.id;
            _newCategory = null;
          }
        }),
      ),
      if (_newCategory != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text('Kategori baru "$_newCategory" dibuat saat disimpan.', style: TextStyle(fontSize: 12, color: muted))),
      const SizedBox(height: 12),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (_sells) ...[
          Expanded(
            flex: 3,
            child: _moneyField(
              _price,
              _raw ? 'Harga jual eceran' : 'Harga jual',
              key: const Key('catalog-price'),
              error: _fieldErrors['price'],
              validator: (value) => !_raw && (value ?? '').trim().isEmpty ? 'Isi harga jual (boleh 0).' : null,
            ),
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          flex: 2,
          child: TextFormField(
            key: const Key('catalog-unit'),
            controller: _unit,
            maxLength: 30,
            decoration: InputDecoration(
              labelText: 'Satuan',
              counterText: '',
              errorText: _fieldErrors['unit'],
              suffixIcon: IconButton(key: const Key('catalog-unit-pick'), tooltip: 'Pilih satuan', icon: const Icon(Icons.arrow_drop_down), onPressed: () => _pickUnit(options)),
            ),
            validator: (value) => (value ?? '').trim().isEmpty ? 'Isi satuan, mis. pcs.' : null,
            onChanged: (_) => setState(() {}),
          ),
        ),
      ]),
      const SizedBox(height: 12),
      _moneyField(_cost, 'Harga modal / beli (opsional)', key: const Key('catalog-cost'), error: _fieldErrors['cost_price'], helper: 'Per $unit. Dipakai untuk HPP bila belum ada pembelian.'),
      const SizedBox(height: 4),
      if (_goods)
        if (stockLock != null)
          _lockedTile('stock', 'Kelola stok', stockLock)
        else
          SwitchListTile(
            key: const Key('catalog-track'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Kelola stok'),
            subtitle: Text(
              _raw
                  ? 'Bahan baku selalu dihitung stoknya: bertambah dari pembelian, berkurang saat dipakai resep.'
                  : _bundle
                      ? 'Paket tidak punya stok sendiri: stoknya dihitung dari isi paket.'
                      : typeLocked
                          ? 'Tidak bisa diubah karena sudah ada mutasi stok.'
                          : _components.isNotEmpty
                              ? 'Barang dengan resep tidak perlu stok sendiri: matikan supaya stoknya dihitung dari bahan.'
                              : 'Stok bertambah dari pembelian dan berkurang saat terjual.',
            ),
            value: _tracks,
            onChanged: _raw || _bundle || typeLocked ? null : (value) => setState(() {
                  _trackInventory = value;
                  _trackTouched = true;
                }),
          ),
      if (_goods && _tracks && stockLock == null)
        TextFormField(
          key: const Key('catalog-min-stock'),
          controller: _minimumStock,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: 'Stok minimum (opsional)', suffixText: unit, helperText: 'Ditandai "menipis" bila stok kurang dari atau sama dengan angka ini.', helperMaxLines: 2, errorText: _fieldErrors['minimum_stock']),
          validator: (value) => (value ?? '').trim().isEmpty || parseQuantityInput(value!) != null ? null : 'Isi angka.',
        ),
      if (_item?.stock != null || detail?.recipeStock != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            [
              if (_item?.stock != null) 'Stok sekarang ${qty(_item!.stock)} ${_item!.unit}. Ubah stok lewat pembelian atau stok opname.',
              if (detail?.recipeStock != null) '${_bundle ? 'Bisa disiapkan dari isi paket yang ada' : 'Bisa dibuat dari bahan yang ada'}: ${qty(detail!.recipeStock)} ${_item?.unit ?? unit}.',
            ].join('\n'),
            style: TextStyle(fontSize: 12.5, color: muted),
          ),
        ),
      SwitchListTile(
        key: const Key('catalog-show-pos'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Tampil di kasir'),
        subtitle: Text(_raw ? 'Nyalakan bila bahan ini juga dijual eceran.' : 'Matikan untuk barang yang tidak dijual di kasir.'),
        value: _showInPos,
        onChanged: (value) => setState(() {
          _showInPos = value;
          _posTouched = true;
        }),
      ),
      if (_sells) ...[
        SwitchListTile(
          key: const Key('catalog-company-tax'),
          contentPadding: EdgeInsets.zero,
          title: Text('Ikuti pajak perusahaan (${options.taxName} ${percentLabel(options.taxRate)}%)'),
          subtitle: const Text('Matikan untuk tarif khusus, mis. barang bebas pajak 0%.'),
          value: _usesCompanyTax,
          onChanged: (value) => setState(() {
            _usesCompanyTax = value;
            if (!value && _taxRate.text.trim().isEmpty) {
              _taxRate.text = '0';
            }
          }),
        ),
        if (!_usesCompanyTax)
          TextFormField(
            key: const Key('catalog-tax-rate'),
            controller: _taxRate,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Tarif pajak khusus', suffixText: '%', errorText: _fieldErrors['tax_rate']),
            validator: (value) {
              final rate = parseQuantityInput(value ?? '');
              return rate == null || Money.compare(rate, '0') < 0 || Money.compare(rate, '100') > 0 ? 'Isi tarif 0 sampai 100.' : null;
            },
          ),
      ],
      SwitchListTile(
        key: const Key('catalog-active'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Aktif'),
        subtitle: const Text('Barang nonaktif tidak tampil di kasir dan pilihan transaksi, datanya tetap ada.'),
        value: _isActive,
        onChanged: (value) => setState(() => _isActive = value),
      ),
      const SizedBox(height: 4),
      TextFormField(
        key: const Key('catalog-sku'),
        controller: _sku,
        maxLength: 50,
        decoration: InputDecoration(labelText: 'Kode/SKU (opsional)', counterText: '', helperText: _editing ? null : 'Kosongkan untuk dibuat otomatis.', errorText: _fieldErrors['sku']),
      ),
      const SizedBox(height: 12),
      TextFormField(
        key: const Key('catalog-barcode'),
        controller: _barcode,
        maxLength: 64,
        decoration: InputDecoration(labelText: 'Barcode (opsional)', counterText: '', prefixIcon: const Icon(Icons.qr_code_2), errorText: _fieldErrors['barcode']),
      ),
      const SizedBox(height: 12),
      TextFormField(
        key: const Key('catalog-description'),
        controller: _description,
        maxLines: 2,
        maxLength: 2000,
        decoration: InputDecoration(labelText: 'Keterangan (opsional)', counterText: '', errorText: _fieldErrors['description']),
      ),
      const SizedBox(height: 16),
      if (_goods)
        _section(
          id: 'units',
          title: 'Satuan lain',
          hint: 'Contoh grosir: 1 dus = 24 $unit. Stok tetap dihitung dalam $unit.',
          count: _units.length,
          children: [
            for (final (i, line) in _units.indexed) _unitRow(i, line, unit),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(key: const Key('catalog-add-unit'), onPressed: () => setState(() => _units.add(_UnitLine())), icon: const Icon(Icons.add), label: const Text('Tambah satuan')),
            ),
          ],
        ),
      if (_sells)
        _section(
          id: 'price_tiers',
          title: 'Harga bertingkat',
          hint: 'Harga grosir: beli mulai jumlah tertentu dapat harga lebih murah. Pilih level pelanggan untuk harga Member/Reseller.',
          count: _tiers.length,
          locked: options.locked['price_tiers'],
          children: [
            for (final (i, line) in _tiers.indexed) _tierRow(i, line, options, unit),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(key: const Key('catalog-add-tier'), onPressed: () => setState(() => _tiers.add(_TierLine())), icon: const Icon(Icons.add), label: const Text('Tambah tingkat harga')),
            ),
          ],
        ),
      if (_goods)
        _section(
          id: 'recipes',
          title: _bundle ? 'Isi paket' : 'Komposisi / resep',
          hint: _bundle
              ? 'Barang di dalam paket, per 1 $unit. Isinya dicetak di list dapur di bawah nama paket; stoknya berkurang saat paket terjual.'
              : _tracks
                  ? 'Barang hasil produksi: bahan di bawah ini dipakai saat mencatat produksi.'
                  : 'Setiap kali barang ini terjual, stok bahan di bawah ini berkurang otomatis (per 1 $unit). Stok menu dihitung dari bahan yang dicentang Formula stok (mis. ayam dan nasi); bahan lain (mis. box kardus) tetap berkurang, tetapi tidak membuat menu habis.',
          count: _components.length,
          expanded: _isBundle,
          locked: options.locked['recipes'],
          children: [
            if (_type == 'product')
              SwitchListTile(
                key: const Key('catalog-bundle'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Paket / bundling'),
                subtitle: const Text('Isi paket dicetak di list dapur di bawah nama paket; struk tetap satu baris dengan harga paket.'),
                value: _isBundle,
                onChanged: (value) => setState(() {
                  _isBundle = value;
                  // Paket tidak punya stok sendiri (server mematikan Kelola stok).
                  if (value) {
                    _trackInventory = false;
                    _trackTouched = true;
                  }
                }),
              ),
            for (final (i, line) in _components.indexed) _measureRow(i, line, options, unit, addon: false),
            if (_bundle && _components.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text('Isi paket belum diisi. Tambahkan minimal satu barang.', key: const Key('catalog-bundle-empty'), style: TextStyle(fontSize: 12.5, color: warningText(context))),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const Key('catalog-add-component'),
                onPressed: () => _addMeasure(options, addon: false),
                icon: const Icon(Icons.add),
                label: Text(_bundle ? 'Tambah isi paket' : 'Tambah bahan'),
              ),
            ),
          ],
        ),
      if (_sells)
        _section(
          id: 'addons',
          title: 'Add-on/Topping',
          hint: 'Pilihan tambahan yang dipilih kasir saat menjual. Stoknya ikut berkurang. Isi harga tambahan bila dibayar; 0 = gratis.',
          count: _addons.length,
          locked: options.locked['addons'],
          children: [
            for (final (i, line) in _addons.indexed) _measureRow(i, line, options, unit, addon: true),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(key: const Key('catalog-add-addon'), onPressed: () => _addMeasure(options, addon: true), icon: const Icon(Icons.add), label: const Text('Tambah add-on/topping')),
            ),
          ],
        ),
    ];

    final canDelete = _editing && (detail?.canDelete ?? false);
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, 12, 16, 32 + MediaQuery.viewInsetsOf(context).bottom),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Form(
              key: _form,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (_editing && _item != null) _photoBlock(context, options) else _newPhotoHint(context),
                if (_readOnly) const KeyedSubtree(key: Key('catalog-read-only'), child: LockedNotice('Anda hanya bisa melihat barang ini. Minta hak ubah barang ke pemilik usaha.')),
                AbsorbPointer(absorbing: _readOnly, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: fields)),
                if (_error != null) Padding(padding: const EdgeInsets.only(top: 4, bottom: 8), child: Text(_error!, key: const Key('catalog-error'), style: TextStyle(color: dangerText(context), fontWeight: FontWeight.w500))),
                const SizedBox(height: 8),
                FilledButton(
                  key: const Key('catalog-save'),
                  onPressed: _saving || _readOnly ? null : () => _save(options),
                  child: _saving
                      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white))
                      : Text(_editing ? 'Simpan perubahan' : 'Simpan ${CatalogType.labelOf(_type).toLowerCase()}'),
                ),
                if (canDelete) ...[
                  const SizedBox(height: 16),
                  if (_deleteBlocker != null)
                    KeyedSubtree(key: const Key('catalog-delete-blocker'), child: LockedNotice(_deleteBlocker!))
                  else
                    OutlinedButton.icon(
                      key: const Key('catalog-delete'),
                      style: OutlinedButton.styleFrom(foregroundColor: dangerText(context)),
                      onPressed: _saving ? null : _delete,
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('Hapus dari katalog'),
                    ),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _moneyField(TextEditingController controller, String label, {Key? key, String? helper, String? error, String prefix = 'Rp ', FormFieldValidator<String>? validator}) => TextFormField(
        key: key,
        controller: controller,
        keyboardType: TextInputType.number,
        inputFormatters: [RupiahInputFormatter()],
        decoration: InputDecoration(labelText: label, prefixText: prefix, helperText: helper, helperMaxLines: 2, errorText: error),
        validator: validator,
        onChanged: (_) => setState(() {}),
      );

  Widget _lockedTile(String id, String title, LockedFeature feature) => Card(
        key: Key('catalog-locked-$id'),
        margin: const EdgeInsets.only(bottom: 12),
        child: ListTile(
          leading: Icon(Icons.lock_outline, color: warningText(context)),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(_lockedText(feature)),
          onTap: () => showLockedFeature(context, feature),
        ),
      );

  /// Bagian yang bisa dibuka-tutup; terkunci paket → tampil bergembok.
  Widget _section({required String id, required String title, required String hint, required int count, required List<Widget> children, LockedFeature? locked, bool expanded = false}) {
    if (locked != null) {
      return _lockedTile(id, title, locked);
    }
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: Key('catalog-section-$id'),
        initiallyExpanded: count > 0 || expanded,
        shape: const Border(),
        collapsedShape: const Border(),
        title: Text(count > 0 ? '$title ($count)' : title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(hint, style: TextStyle(fontSize: 12, color: mutedText(context))),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  /// Baris sudah dikeluarkan dari daftar: gambar ulang, lalu lepas
  /// isiannya setelah frame (isian lama tidak memakai controller yang sudah dilepas).
  void _removeLater(VoidCallback dispose) {
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) => dispose());
  }

  Widget _removeButton(String tooltip, VoidCallback onPressed) => IconButton(tooltip: tooltip, icon: const Icon(Icons.close), onPressed: onPressed);

  Widget _lineError(String? message) => message == null ? const SizedBox.shrink() : Padding(padding: const EdgeInsets.only(top: 4), child: Text(message, style: TextStyle(fontSize: 12, color: dangerText(context))));

  Widget _unitRow(int i, _UnitLine line, String unit) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              flex: 3,
              child: TextFormField(
                key: Key('catalog-unit-name-$i'),
                controller: line.name,
                maxLength: 30,
                decoration: InputDecoration(labelText: 'Nama satuan', hintText: 'dus', counterText: '', errorText: _fieldErrors['units.$i.name']),
                validator: (value) => (value ?? '').trim().isEmpty ? 'Isi nama satuan.' : null,
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: TextFormField(
                key: Key('catalog-unit-factor-$i'),
                controller: line.factor,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: 'Isi ($unit)', errorText: _fieldErrors['units.$i.factor']),
                validator: (value) => _positiveQty(value) ? null : 'Isi angka > 0.',
              ),
            ),
            _removeButton('Hapus satuan', () => _removeLater(_units.removeAt(i).dispose)),
          ]),
          const SizedBox(height: 8),
          _moneyField(
            line.price,
            'Harga jual per ${line.name.text.trim().isEmpty ? 'satuan ini' : line.name.text.trim()} (opsional)',
            key: Key('catalog-unit-price-$i'),
            helper: 'Kosongkan: harga jual × isi.',
            error: _fieldErrors['units.$i.price'],
          ),
        ]),
      );

  Widget _tierRow(int i, _TierLine line, CatalogOptions options, String unit) {
    final levels = options.customerLevels;
    // 0 = semua pelanggan (DropdownButton menampilkan kosong untuk nilai null).
    final level = levels.any((choice) => choice.id == line.levelId) ? line.levelId! : 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            flex: 2,
            child: TextFormField(
              key: Key('catalog-tier-min-$i'),
              controller: line.minQuantity,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: 'Mulai jumlah', suffixText: line.unit ?? unit, errorText: _fieldErrors['price_tiers.$i.min_quantity']),
              validator: (value) => _positiveQty(value) ? null : 'Isi angka > 0.',
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: _moneyField(
              line.price,
              'Harga per ${line.unit ?? unit}',
              key: Key('catalog-tier-price-$i'),
              error: _fieldErrors['price_tiers.$i.price'],
              validator: (value) => (value ?? '').trim().isEmpty ? 'Isi harga.' : null,
            ),
          ),
          _removeButton('Hapus tingkat harga', () => _removeLater(_tiers.removeAt(i).dispose)),
        ]),
        if (levels.isNotEmpty) ...[
          const SizedBox(height: 8),
          DropdownButtonFormField<int>(
            key: Key('catalog-tier-level-$i'),
            value: level,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Level pelanggan'),
            items: [
              const DropdownMenuItem(value: 0, child: Text('Semua pelanggan')),
              for (final choice in levels) DropdownMenuItem(value: choice.id, child: Text(choice.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (value) => setState(() => line.levelId = value == null || value == 0 ? null : value),
          ),
        ],
      ]),
    );
  }

  Widget _measureRow(int i, _MeasureLine line, CatalogOptions options, String unit, {required bool addon}) {
    final group = addon ? 'addons' : 'components';
    final kind = addon ? 'addon' : 'component';
    final units = _unitChoices(line, options);
    final extra = rupiahDigits(line.price.text);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(line.name, key: Key('catalog-$kind-name-$i'), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
          if (addon)
            Text(
              Money.isPositive(extra) ? '+${rupiah(extra)}' : 'gratis',
              key: Key('catalog-addon-extra-$i'),
              style: TextStyle(fontWeight: FontWeight.w600, color: Money.isPositive(extra) ? null : mutedText(context)),
            ),
          _removeButton(addon ? 'Hapus add-on' : 'Hapus bahan', () => _removeLater((addon ? _addons : _components).removeAt(i).dispose)),
        ]),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: TextFormField(
              key: Key('catalog-$kind-qty-$i'),
              controller: line.quantity,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: 'Jumlah per 1 $unit', errorText: _fieldErrors['$group.$i.quantity']),
              validator: (value) => _positiveQty(value) ? null : 'Isi jumlahnya.',
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: DropdownButtonFormField<String>(
              key: Key('catalog-$kind-unit-$i'),
              value: line.unit,
              isExpanded: true,
              decoration: InputDecoration(labelText: 'Satuan', errorText: _fieldErrors['$group.$i.unit']),
              items: [for (final name in units) DropdownMenuItem(value: name, child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis))],
              onChanged: (value) => setState(() => line.unit = value ?? line.unit),
            ),
          ),
        ]),
        if (addon) ...[
          const SizedBox(height: 8),
          _moneyField(line.price, 'Harga tambahan', key: Key('catalog-addon-price-$i'), prefix: '+Rp ', helper: 'Kosongkan atau 0 bila gratis.', error: _fieldErrors['addons.$i.price']),
        ],
        // Formula stok hanya berarti untuk menu yang stoknya dihitung dari resep.
        if (!addon && !_tracks)
          InkWell(
            key: Key('catalog-component-formula-$i'),
            onTap: _readOnly ? null : () => setState(() => line.stockFormula = !line.stockFormula),
            child: Row(children: [
              Checkbox(value: line.stockFormula, onChanged: _readOnly ? null : (value) => setState(() => line.stockFormula = value ?? true)),
              Expanded(
                child: Text(
                  line.stockFormula ? 'Formula stok: menentukan stok menu' : 'Formula stok: tidak dicentang, tetap berkurang tapi tidak membuat menu habis',
                  style: TextStyle(fontSize: 13, color: line.stockFormula ? null : mutedText(context)),
                ),
              ),
            ]),
          ),
        _lineError(_fieldErrors['$group.$i.${addon ? 'addon_id' : 'component_id'}']),
      ]),
    );
  }

  Widget _newPhotoHint(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(children: [
          Icon(Icons.photo_camera_outlined, size: 20, color: mutedText(context)),
          const SizedBox(width: 8),
          Expanded(child: Text('Foto bisa ditambahkan setelah disimpan.', style: TextStyle(fontSize: 13, color: mutedText(context)))),
        ]),
      );

  Widget _photoBlock(BuildContext context, CatalogOptions options) {
    final item = _item!;
    final muted = mutedText(context);
    final editable = !_readOnly;
    final aiLocked = options.locked['ai_product_photos'];
    final aiAllowed = options.aiPhoto.available && (_detail?.canAiPhoto ?? false);
    return Card(
      key: const Key('catalog-photo'),
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(Radii.m),
              child: SizedBox(width: 96, height: 96, child: ProductImage(product: item.product, initialsSize: 28)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(item.hasPhoto ? 'Foto barang' : 'Belum ada foto', style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text('Tampil di kasir. JPG, PNG, atau WebP, maks. 2 MB.', style: TextStyle(fontSize: 12, color: muted)),
                const SizedBox(height: 6),
                if (_photoBusy) ...[
                  const LinearProgressIndicator(key: Key('catalog-photo-busy')),
                  const SizedBox(height: 6),
                  Text(_photoStatus ?? '', style: TextStyle(fontSize: 12.5, color: muted)),
                ] else if (editable)
                  Wrap(spacing: 4, runSpacing: 0, children: [
                    TextButton.icon(key: const Key('catalog-photo-camera'), onPressed: () => _pickPhoto(camera: true), icon: const Icon(Icons.photo_camera_outlined), label: const Text('Ambil foto')),
                    TextButton.icon(key: const Key('catalog-photo-gallery'), onPressed: () => _pickPhoto(camera: false), icon: const Icon(Icons.photo_library_outlined), label: const Text('Pilih dari galeri')),
                    if (item.hasPhoto)
                      TextButton.icon(
                        key: const Key('catalog-photo-remove'),
                        style: TextButton.styleFrom(foregroundColor: dangerText(context)),
                        onPressed: _removePhoto,
                        icon: const Icon(Icons.delete_outline),
                        label: const Text('Hapus foto'),
                      ),
                  ]),
              ]),
            ),
          ]),
          if (editable && options.aiPhoto.available && aiLocked != null) ...[
            const SizedBox(height: 8),
            _lockedTile('ai_product_photos', 'Buat foto dengan AI', aiLocked),
          ] else if (editable && aiAllowed && !_photoBusy) ...[
            const SizedBox(height: 8),
            OutlinedButton(
              key: const Key('catalog-photo-ai'),
              onPressed: () => _generatePhoto(options),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.image_outlined, size: 20),
                const SizedBox(width: 8),
                const Flexible(child: Text('Buat foto dengan AI', overflow: TextOverflow.ellipsis)),
                const SizedBox(width: 10),
                CoinAmount(options.aiPhoto.coinAmount, size: 16),
              ]),
            ),
          ],
        ]),
      ),
    );
  }
}

/// Pilihan foto AI: gaya, catatan, pakai foto sekarang sebagai contoh,
/// dan biaya koin (dipotong hanya bila berhasil).
class _AiPhotoSheet extends StatefulWidget {
  const _AiPhotoSheet({required this.photo, required this.hasPhoto});

  final CatalogAiPhoto photo;
  final bool hasPhoto;

  @override
  State<_AiPhotoSheet> createState() => _AiPhotoSheetState();
}

class _AiPhotoSheetState extends State<_AiPhotoSheet> {
  late String? _style = widget.photo.styles.isEmpty ? null : widget.photo.styles.first.$1;
  final _notes = TextEditingController();
  bool _useCurrent = false;

  @override
  void dispose() {
    _notes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final muted = mutedText(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Buat foto dengan AI', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text('Foto dibuat dari nama barang. Foto yang sekarang akan diganti.', style: TextStyle(color: muted)),
            const SizedBox(height: 8),
            for (final (value, label) in widget.photo.styles)
              RadioListTile<String>(
                key: Key('catalog-ai-style-$value'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: value,
                groupValue: _style,
                title: Text(label),
                onChanged: (selected) => setState(() => _style = selected),
              ),
            const SizedBox(height: 4),
            TextField(
              key: const Key('catalog-ai-notes'),
              controller: _notes,
              maxLength: 300,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Catatan (opsional)', hintText: 'mis. warna kemasan, isi, atau sudut foto'),
            ),
            if (widget.hasPhoto)
              SwitchListTile(
                key: const Key('catalog-ai-use-current'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Pakai foto sekarang sebagai contoh'),
                value: _useCurrent,
                onChanged: (value) => setState(() => _useCurrent = value),
              ),
            const SizedBox(height: 4),
            Row(children: [
              const Text('Biaya'),
              const SizedBox(width: 8),
              CoinAmount(widget.photo.coinAmount, size: 16, style: const TextStyle(fontWeight: FontWeight.w600)),
            ]),
            const SizedBox(height: 2),
            Text('Koin dipotong hanya bila foto berhasil dibuat.', style: TextStyle(fontSize: 12, color: muted)),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Batal'))),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  key: const Key('catalog-photo-ai-go'),
                  onPressed: () => Navigator.pop(context, (style: _style, notes: _notes.text.trim(), useCurrent: _useCurrent)),
                  child: const Text('Buat foto'),
                ),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────── Kategori

/// Kelola kategori barang.
class CategoriesScreen extends ConsumerStatefulWidget {
  const CategoriesScreen({super.key});

  @override
  ConsumerState<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends ConsumerState<CategoriesScreen> {
  Future<void> _edit([CatalogCategory? category]) async {
    final api = ref.read(catalogApiProvider);
    if (api == null) {
      return;
    }
    final saved = await showDialog<String>(
      context: context,
      builder: (_) => _CategoryDialog(category: category, save: (name) => api.saveCategory(name, id: category?.id)),
    );
    if (saved != null && mounted) {
      refreshAfterCatalog(ref);
      showMessage(context, saved);
    }
  }

  Future<void> _delete(CatalogCategory category) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Hapus kategori ${category.name}?'),
        content: Text(category.productsCount > 0 ? '${category.productsCount} barang di kategori ini tidak ikut terhapus, hanya menjadi tanpa kategori.' : 'Kategori ini belum dipakai barang apa pun.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Batal')),
          FilledButton(key: const Key('category-delete-confirm'), style: FilledButton.styleFrom(backgroundColor: dangerText(dialog)), onPressed: () => Navigator.pop(dialog, true), child: const Text('Hapus')),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    try {
      final message = await ref.read(catalogApiProvider)!.deleteCategory(category.id);
      refreshAfterCatalog(ref);
      if (mounted) {
        showMessage(context, message);
      }
    } catch (error) {
      if (mounted) {
        showMessage(context, plainError(error), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final categories = ref.watch(catalogCategoriesProvider);
    final canManage = ref.watch(catalogOptionsProvider).valueOrNull?.allows('manage_categories') ?? false;
    return Scaffold(
      appBar: AppBar(title: const Text('Kategori barang')),
      floatingActionButton: canManage ? FloatingActionButton.extended(key: const Key('category-add'), onPressed: _edit, icon: const Icon(Icons.add), label: const Text('Tambah kategori')) : null,
      body: categories.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => ReportProblem(error: error, what: 'Kategori', onRetry: () => ref.invalidate(catalogCategoriesProvider)),
        data: (items) => RefreshIndicator(
          onRefresh: () => ref.refresh(catalogCategoriesProvider.future),
          child: items.isEmpty
              ? ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
                  const SizedBox(height: 40),
                  EmptyState(
                    icon: Icons.sell_outlined,
                    title: 'Belum ada kategori',
                    message: 'Kategori mengelompokkan barang di kasir dan laporan, mis. Minuman, Makanan, Perlengkapan.',
                    action: canManage ? FilledButton.icon(onPressed: _edit, icon: const Icon(Icons.add), label: const Text('Tambah kategori')) : null,
                  ),
                ])
              : ListView.separated(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.only(top: 8, bottom: 96),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final category = items[index];
                    return ListTile(
                      key: Key('category-${category.id}'),
                      leading: const Icon(Icons.sell_outlined),
                      title: Text(category.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(category.productsCount == 0 ? 'Belum ada barang' : '${category.productsCount} barang'),
                      onTap: canManage ? () => _edit(category) : null,
                      trailing: canManage
                          ? Row(mainAxisSize: MainAxisSize.min, children: [
                              IconButton(key: Key('category-edit-${category.id}'), tooltip: 'Ganti nama', icon: const Icon(Icons.edit_outlined), onPressed: () => _edit(category)),
                              IconButton(key: Key('category-delete-${category.id}'), tooltip: 'Hapus', icon: Icon(Icons.delete_outline, color: dangerText(context)), onPressed: () => _delete(category)),
                            ])
                          : null,
                    );
                  },
                ),
        ),
      ),
    );
  }
}

/// Tambah / ganti nama kategori. Galat server (mis. nama sudah ada) tampil
/// di bawah isian tanpa menutup dialog. Mengembalikan pesan berhasil.
class _CategoryDialog extends StatefulWidget {
  const _CategoryDialog({this.category, required this.save});

  final CatalogCategory? category;
  final Future<({CatalogCategory category, String message})> Function(String name) save;

  @override
  State<_CategoryDialog> createState() => _CategoryDialogState();
}

class _CategoryDialogState extends State<_CategoryDialog> {
  late final _name = TextEditingController(text: widget.category?.name ?? '');
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _name.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty) {
      setState(() => _error = 'Isi nama kategori.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await widget.save(name);
      if (mounted) {
        Navigator.pop(context, result.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = plainError(error);
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.category == null ? 'Tambah kategori' : 'Ganti nama kategori'),
        content: TextField(
          key: const Key('category-name'),
          controller: _name,
          autofocus: true,
          maxLength: 80,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _saving ? null : _submit(),
          decoration: InputDecoration(labelText: 'Nama kategori', hintText: 'mis. Minuman', errorText: _error, errorMaxLines: 3),
        ),
        actions: [
          TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Batal')),
          FilledButton(
            key: const Key('category-save'),
            onPressed: _saving ? null : _submit,
            child: _saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Text('Simpan'),
          ),
        ],
      );
}
