part of 'stock_ops_screens.dart';

// Kirim stok antar perusahaan dalam satu Akun Usaha (aplikasi 1.0.18) —
// API.md › Kirim stok antar perusahaan (`/ops/intercompany/*`). Kirim =
// langsung dikirim (tanpa draf); penerima menekan Terima (jumlah boleh lebih
// sedikit, kekurangannya dicatat server sebagai selisih stok) atau Tolak
// (alasan wajib); pengirim bisa Batalkan sebelum diterima. Semua aksi online.

// ───────────────────────────────────────────── Kirim antar perusahaan

/// Warna status kiriman (labelnya selalu dari server).
Color _transferColor(BuildContext context, String status) => switch (status) {
      'received' => successText(context),
      'in_transit' => warningText(context),
      'rejected' => dangerText(context),
      _ => mutedText(context),
    };

/// Status kiriman sebagai teks berwarna.
class _TransferStatus extends StatelessWidget {
  const _TransferStatus(this.transfer, {super.key});

  final IntercompanyTransfer transfer;

  @override
  Widget build(BuildContext context) => Text(transfer.statusLabel, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: _transferColor(context, transfer.status)));
}

/// "Sari · 9 Des 2026 14:05" (yang kosong dilewati).
String? _byAt(String? name, DateTime? at) {
  final parts = [if (name != null) name, if (at != null) dateTimeLabel(at.toLocal())];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// Catatan › Kirim antar perusahaan: tab Dikirim / Masuk; angka di tab Masuk
/// = kiriman yang menunggu Terima.
class IntercompanySection extends ConsumerStatefulWidget {
  const IntercompanySection({super.key});

  @override
  ConsumerState<IntercompanySection> createState() => _IntercompanySectionState();
}

class _IntercompanySectionState extends ConsumerState<IntercompanySection> {
  /// out = Dikirim, in = Masuk. Awal: Masuk bila ada yang menunggu Terima.
  String? _direction;

  /// Jumlah kiriman masuk dari daftar terakhir (lebih baru dari pilihan).
  int? _incoming;
  String? _locked;

  @override
  Widget build(BuildContext context) {
    ref.listen(intercompanyOptionsProvider, (_, next) {
      if (next.hasValue && !next.isLoading) {
        setState(() => _incoming = next.value!.incomingCount);
      }
    });
    final value = ref.watch(intercompanyOptionsProvider);
    final options = value.valueOrNull;
    if (options == null) {
      final error = value.error;
      if (error != null) {
        return _planLocked(error) ? _PlanLocked(key: const Key('ic-locked'), message: (error as ApiException).message) : ReportProblem(error: error, what: 'Kiriman stok', onRetry: () => ref.invalidate(intercompanyOptionsProvider));
      }
      return const Center(child: CircularProgressIndicator());
    }
    final locked = _locked ?? options.featureLocked?.message;
    if (locked != null) {
      return _PlanLocked(key: const Key('ic-locked'), message: locked);
    }
    final incoming = _incoming ?? options.incomingCount;
    final direction = _direction ??= options.incomingCount > 0 ? 'in' : 'out';
    return Column(children: [
      _SectionHeader(
        text: 'Kirim stok ke perusahaan lain di Akun Usaha yang sama. Stok masuk ke sana setelah penerima menekan Terima.',
        action: options.canStart ? FilledButton.icon(key: const Key('ic-add'), onPressed: () => context.push('/kirim-stok/baru'), icon: const Icon(Icons.add), label: const Text('Kirim stok')) : null,
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
        child: SizedBox(
          width: double.infinity,
          child: SegmentedButton<String>(
            key: const Key('ic-direction'),
            showSelectedIcon: false,
            // HP miring (layar pendek): lebih ringkas supaya daftar lebih lega.
            style: MediaQuery.sizeOf(context).height < 520 ? const ButtonStyle(visualDensity: VisualDensity.compact) : null,
            segments: [
              const ButtonSegment(value: 'out', label: Text('Dikirim', key: Key('ic-direction-out')), icon: Icon(Icons.north_east)),
              ButtonSegment(value: 'in', label: Text(incoming > 0 ? 'Masuk ($incoming)' : 'Masuk', key: const Key('ic-direction-in')), icon: const Icon(Icons.south_west)),
            ],
            selected: {direction},
            onSelectionChanged: (value) => setState(() => _direction = value.first),
          ),
        ),
      ),
      Expanded(
        child: _PagedList<IntercompanyTransfer>(
          key: ValueKey('ic-$direction'),
          load: (api, cursor) async {
            final page = await api.intercompanyTransfers(direction: direction, cursor: cursor);
            if (mounted && cursor == null && page.incomingCount != _incoming) {
              setState(() => _incoming = page.incomingCount);
            }
            return (items: page.items, next: page.next);
          },
          onLocked: (message) => setState(() => _locked = message),
          emptyTitle: direction == 'in' ? 'Belum ada kiriman masuk' : 'Belum ada stok yang dikirim',
          emptyMessage: direction == 'in'
              ? 'Stok yang dikirim perusahaan lain ke perusahaan ini tampil di sini. Periksa barangnya lalu tekan Terima.'
              : 'Stok yang Anda kirim ke perusahaan lain tampil di sini.',
          itemBuilder: (context, transfer) => _TransferTile(transfer, showWarehouse: options.warehouses.length > 1),
        ),
      ),
    ]);
  }
}

class _TransferTile extends StatelessWidget {
  const _TransferTile(this.transfer, {this.showWarehouse = false});

  final IntercompanyTransfer transfer;
  final bool showWarehouse;

  @override
  Widget build(BuildContext context) => ListTile(
        key: Key('ic-row-${transfer.id}'),
        onTap: () => context.push('/kirim-stok/${transfer.id}'),
        title: Text(transfer.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
        subtitle: Text(
          [
            transfer.number,
            if (transfer.date != null) dateFromIso(transfer.date!),
            '${transfer.itemsCount} barang',
            if (showWarehouse && transfer.warehouseName != null) transfer.warehouseName!,
          ].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12),
        ),
        trailing: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(rupiah(transfer.totalValue), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
          const SizedBox(height: 4),
          _TransferStatus(transfer),
        ]),
      );
}

class _SendLine {
  _SendLine(this.product);

  /// Stok gudang asal + perkiraan harga modal per satuan dasar.
  StockProduct product;
  final TextEditingController quantity = TextEditingController();

  String? get entered => parseQuantityInput(quantity.text);

  /// Perkiraan nilai (jumlah × harga modal rata-rata saat ini).
  String get value => Money.mul(entered ?? '0', product.unitCost);

  void dispose() => quantity.dispose();
}

/// Kirim stok ke perusahaan lain: perusahaan tujuan, gudang asal, barang +
/// jumlah (paling banyak stok gudang). Langsung dikirim, tanpa draf.
class IntercompanyFormScreen extends ConsumerStatefulWidget {
  const IntercompanyFormScreen({super.key});

  @override
  ConsumerState<IntercompanyFormScreen> createState() => _IntercompanyFormScreenState();
}

class _IntercompanyFormScreenState extends ConsumerState<IntercompanyFormScreen> {
  final _form = GlobalKey<FormState>();
  int? _companyId;
  int? _warehouseId;
  DateTime _date = DateTime.now();
  final _notes = TextEditingController();
  final List<_SendLine> _lines = [];
  bool _saving = false;
  String? _error;
  String? _lockedMessage;

  @override
  void dispose() {
    _notes.dispose();
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  int? _warehouseOf(IntercompanyOptions options) => _warehouseId ?? options.defaultWarehouseId ?? (options.warehouses.isEmpty ? null : options.warehouses.first.id);

  /// Satu perusahaan tujuan: langsung terpilih.
  IntercompanyCompany? _companyOf(IntercompanyOptions options) {
    final id = _companyId ?? (options.companies.length == 1 ? options.companies.first.id : null);
    return options.companies.where((company) => company.id == id).firstOrNull;
  }

  String get _total => Money.add([for (final line in _lines) line.value]);

  /// Masalah isian jumlah satu baris (null = benar).
  String? _quantityProblem(_SendLine line, String? text) {
    final parsed = parseQuantityInput(text ?? '');
    if ((text ?? '').trim().isEmpty) {
      return 'Isi jumlahnya.';
    }
    if (parsed == null) {
      return 'Isi dengan angka, mis. 2 atau 1,5.';
    }
    if (bccomp(parsed, '0', 6) <= 0) {
      return 'Isi lebih dari 0.';
    }
    if (bccomp(parsed, line.product.stock, 6) > 0) {
      return 'Stok di gudang hanya ${qty(line.product.stock)} ${line.product.unit}.';
    }
    return null;
  }

  Future<void> _addProducts(IntercompanyOptions options) async {
    final warehouseId = _warehouseOf(options);
    final picked = await pickStockProducts(
      context,
      title: 'Barang yang dikirim',
      exclude: {for (final line in _lines) line.product.id},
      load: (api, q) => api.intercompanyProducts(q: q, warehouseId: warehouseId),
      emptyMessage: 'Hanya barang yang ada stoknya di gudang ini yang bisa dikirim.',
    );
    if (picked == null || !mounted) {
      return;
    }
    setState(() {
      for (final product in picked) {
        _lines.add(_SendLine(product));
      }
      _error = null;
    });
  }

  /// Ganti gudang asal: stok baris yang sudah ada ikut gudang baru.
  Future<void> _changeWarehouse(int id) async {
    setState(() => _warehouseId = id);
    if (_lines.isEmpty) {
      return;
    }
    try {
      final products = await ref.read(stockOpsApiProvider)!.intercompanyProducts(warehouseId: id);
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

  Future<void> _save(IntercompanyOptions options) async {
    final company = _companyOf(options);
    if (company == null) {
      setState(() => _error = 'Pilih perusahaan tujuan.');
      return;
    }
    if (_lines.isEmpty) {
      setState(() => _error = 'Tambahkan minimal satu barang.');
      return;
    }
    // Daftar dibangun malas: baris di luar layar dicek juga di sini.
    final invalid = _lines.indexWhere((line) => _quantityProblem(line, line.quantity.text) != null);
    if (!_form.currentState!.validate() || invalid >= 0) {
      setState(() => _error = invalid >= 0 ? '${_lines[invalid].product.name}: ${_quantityProblem(_lines[invalid], _lines[invalid].quantity.text)}' : 'Periksa isian jumlah di setiap barang.');
      return;
    }
    final warehouseId = _warehouseOf(options);
    final warehouse = options.warehouses.where((item) => item.id == warehouseId).firstOrNull;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Kirim stok ke ${company.name}?'),
        content: Text(
          '${_lines.length} barang${options.warehouses.length > 1 && warehouse != null ? ' dari ${warehouse.name}' : ''}, nilai sekitar ${rupiah(_total)}. '
          'Stok langsung keluar dari gudang, lalu masuk ke ${company.name} setelah mereka menekan Terima.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Kembali')),
          FilledButton(key: const Key('ic-confirm'), onPressed: () => Navigator.pop(dialog, true), child: const Text('Kirim')),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final data = {
      'target_tenant_id': company.id,
      if (warehouseId != null) 'warehouse_id': warehouseId,
      'date': isoDate(_date),
      if (_notes.text.trim().isNotEmpty) 'notes': _notes.text.trim(),
      'items': [
        for (final line in _lines) {'product_id': line.product.id, 'quantity': line.entered},
      ],
    };
    try {
      final result = await ref.read(stockOpsApiProvider)!.sendIntercompany(data);
      refreshAfterIntercompany(ref);
      if (mounted) {
        showMessage(context, result.message);
        context.pushReplacement('/kirim-stok/${result.transfer.id}');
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
    final value = ref.watch(intercompanyOptionsProvider);
    final options = value.valueOrNull;
    final Widget body;
    if (options == null) {
      final error = value.error;
      body = error == null
          ? const Center(child: CircularProgressIndicator())
          : (_planLocked(error) ? _PlanLocked(key: const Key('ic-locked'), message: (error as ApiException).message) : ReportProblem(error: error, what: 'Kirim stok', onRetry: () => ref.invalidate(intercompanyOptionsProvider)));
    } else if (_lockedMessage != null || options.featureLocked != null) {
      body = _PlanLocked(key: const Key('ic-locked'), message: _lockedMessage ?? options.featureLocked!.message);
    } else if (!options.canStart) {
      body = options.companies.isEmpty
          ? const EmptyState(key: Key('ic-no-target'), icon: Icons.domain_disabled_outlined, title: 'Belum ada perusahaan tujuan', message: 'Stok hanya bisa dikirim ke perusahaan lain yang masih buka di Akun Usaha yang sama.')
          : const EmptyState(key: Key('ic-no-access'), icon: Icons.lock_outline, title: 'Belum punya akses', message: 'Anda belum punya hak mengirim stok. Minta akses ke pemilik usaha.');
    } else {
      body = _body(context, options);
    }
    return Scaffold(appBar: AppBar(title: const Text('Kirim stok ke perusahaan lain')), body: body);
  }

  Widget _body(BuildContext context, IntercompanyOptions options) {
    final company = _companyOf(options);
    return Form(
      key: _form,
      child: ListView(padding: _pagePadding(context), children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Text(
            'Stok keluar dari gudang begitu dikirim dan dicatat sebesar harga modalnya, tanpa PPN. Perusahaan tujuan memeriksa barangnya lalu menekan Terima.',
            style: TextStyle(fontSize: 13, color: mutedText(context), height: 1.35),
          ),
        ),
        ChoiceField(
          key: const Key('ic-company'),
          label: 'Ke perusahaan',
          icon: Icons.business_outlined,
          choices: [for (final item in options.companies) OpsChoice(id: item.id, name: item.name)],
          value: company?.id,
          onChanged: (choice) => setState(() {
            _companyId = choice?.id;
            _error = null;
          }),
        ),
        if (options.warehouses.length > 1) ...[
          const SizedBox(height: 12),
          ChoiceField(
            key: const Key('ic-warehouse'),
            label: 'Dari gudang',
            icon: Icons.warehouse_outlined,
            choices: [for (final warehouse in options.warehouses) OpsChoice(id: warehouse.id, name: warehouse.name)],
            value: _warehouseOf(options),
            onChanged: (choice) {
              if (choice != null && choice.id != _warehouseOf(options)) {
                _changeWarehouse(choice.id);
              }
            },
          ),
        ],
        const SizedBox(height: 12),
        DateField(key: const Key('ic-date'), label: 'Tanggal kirim', value: _date, onChanged: (value) => setState(() => _date = value)),
        SectionTitle(_lines.isEmpty ? 'Barang' : 'Barang (${_lines.length})'),
        if (_lines.isEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('Belum ada barang. Ketuk "Tambah barang" lalu pilih barang yang dikirim.', style: TextStyle(color: mutedText(context)))),
        for (final (i, line) in _lines.indexed) _lineCard(context, i, line),
        OutlinedButton.icon(key: const Key('ic-add-product'), onPressed: () => _addProducts(options), icon: const Icon(Icons.add), label: const Text('Tambah barang')),
        const SizedBox(height: 16),
        TextFormField(
          key: const Key('ic-notes'),
          controller: _notes,
          maxLines: 2,
          maxLength: 1000,
          decoration: const InputDecoration(labelText: 'Catatan (opsional)', hintText: 'Mis. stok untuk cabang baru'),
        ),
        if (_lines.isNotEmpty) AmountRow('Perkiraan nilai', rupiah(_total), key: const Key('ic-total'), bold: true),
        if (_error != null) _ErrorText(_error!, key: const Key('ic-error')),
        const SizedBox(height: 16),
        _SaveButton(key: const Key('ic-save'), label: 'Kirim stok', saving: _saving, onPressed: () => _save(options)),
      ]),
    );
  }

  Widget _lineCard(BuildContext context, int index, _SendLine line) {
    final entered = line.entered;
    return Card(
      key: Key('ic-line-$index'),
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
                  Text([if (line.product.codeAndKind.isNotEmpty) line.product.codeAndKind, 'Stok di gudang: ${qty(line.product.stock)} ${line.product.unit}'].join(' · '), style: TextStyle(fontSize: 12.5, color: mutedText(context))),
                ]),
              ),
            ),
            IconButton(key: Key('ic-remove-$index'), tooltip: 'Hapus barang', icon: const Icon(Icons.close), onPressed: () => setState(() => _lines.removeAt(index).dispose())),
          ]),
          Padding(
            padding: const EdgeInsets.only(right: 8, top: 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextFormField(
                key: Key('ic-qty-$index'),
                controller: line.quantity,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: 'Jumlah dikirim', suffixText: line.product.unit),
                onChanged: (_) => setState(() {}),
                validator: (value) => _quantityProblem(line, value),
              ),
              if (entered != null && Money.isPositive(line.value))
                Padding(padding: const EdgeInsets.only(top: 6), child: Text('Nilai sekitar ${rupiah(line.value)}', key: Key('ic-value-$index'), style: TextStyle(fontSize: 12.5, color: mutedText(context)))),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Rincian kiriman: Batalkan (pengirim), Terima / Tolak (penerima), Tutup
/// kiriman (pengirim sudah tidak ada).
class IntercompanyDetailScreen extends ConsumerStatefulWidget {
  const IntercompanyDetailScreen({super.key, required this.id});

  final int id;

  @override
  ConsumerState<IntercompanyDetailScreen> createState() => _IntercompanyDetailScreenState();
}

class _IntercompanyDetailScreenState extends ConsumerState<IntercompanyDetailScreen> {
  IntercompanyTransfer? _transfer;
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
      final transfer = await ref.read(stockOpsApiProvider)!.intercompanyTransfer(widget.id);
      if (mounted) {
        setState(() => _transfer = transfer);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error);
      }
    }
  }

  Future<void> _run(Future<({IntercompanyTransfer transfer, String message})> Function(StockOpsApi api) action) async {
    setState(() => _busy = true);
    try {
      final result = await action(ref.read(stockOpsApiProvider)!);
      refreshAfterIntercompany(ref);
      if (mounted) {
        setState(() => _transfer = result.transfer);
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

  Future<void> _receive(IntercompanyTransfer transfer) async {
    final result = await context.push<({IntercompanyTransfer transfer, String message})>('/kirim-stok/${transfer.id}/terima', extra: transfer);
    if (result != null && mounted) {
      refreshAfterIntercompany(ref);
      setState(() => _transfer = result.transfer);
      showMessage(context, result.message);
    }
  }

  Future<void> _reject(IntercompanyTransfer transfer) async {
    final reason = await _askReason(
      context,
      keyPrefix: 'ic-reject',
      title: 'Tolak kiriman ini?',
      message: 'Barangnya kembali ke stok ${transfer.counterpartName}. Tuliskan alasannya supaya pengirim tahu.',
      confirm: 'Tolak',
      hint: 'Mis. barang tidak sesuai pesanan',
    );
    if (reason != null) {
      await _run((api) => api.rejectIntercompany(transfer.id, reason));
    }
  }

  Future<void> _cancel(IntercompanyTransfer transfer) async {
    final reason = await _askReason(
      context,
      keyPrefix: 'ic-cancel',
      title: 'Batalkan kiriman ini?',
      message: 'Barangnya kembali ke stok gudang${transfer.warehouseName == null ? '' : ' ${transfer.warehouseName}'} dan ${transfer.counterpartName} tidak bisa menerimanya lagi.',
      confirm: 'Batalkan kiriman',
      hint: 'Mis. salah jumlah',
      optional: true,
    );
    if (reason != null) {
      await _run((api) => api.cancelIntercompany(transfer.id, reason: reason));
    }
  }

  Future<void> _dismiss(IntercompanyTransfer transfer) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Tutup kiriman ini?'),
        content: const Text('Kiriman ditandai selesai. Stok dan pembukuan perusahaan ini tidak berubah.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Kembali')),
          FilledButton(key: const Key('ic-dismiss-confirm'), onPressed: () => Navigator.pop(dialog, true), child: const Text('Tutup kiriman')),
        ],
      ),
    );
    if (confirmed == true) {
      await _run((api) => api.dismissIntercompany(transfer.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final transfer = _transfer;
    return Scaffold(
      appBar: AppBar(title: Text(transfer?.number ?? 'Kiriman stok', overflow: TextOverflow.ellipsis)),
      body: transfer == null
          ? (_error != null
              ? (_planLocked(_error) ? _PlanLocked(key: const Key('ic-locked'), message: (_error as ApiException).message) : ReportProblem(error: _error!, what: 'Kiriman stok', onRetry: _load))
              : const Center(child: CircularProgressIndicator()))
          : RefreshIndicator(onRefresh: _load, child: _body(context, transfer)),
    );
  }

  Widget _body(BuildContext context, IntercompanyTransfer transfer) {
    final muted = TextStyle(fontSize: 12.5, color: mutedText(context));
    final shortage = transfer.shortageValue;
    return ListView(padding: _pagePadding(context), children: [
      if (_busy) const Padding(padding: EdgeInsets.only(bottom: 8), child: LinearProgressIndicator()),
      _Card(children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text(transfer.title, key: const Key('ic-title'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
          const SizedBox(width: 12),
          Padding(padding: const EdgeInsets.only(top: 4), child: _TransferStatus(transfer, key: const Key('ic-status'))),
        ]),
        const SizedBox(height: 8),
        _Info('Nomor', transfer.number),
        _Info(transfer.isOutgoing ? 'No. di penerima' : 'No. di pengirim', transfer.referenceNumber),
        _Info('Tanggal kirim', transfer.date == null ? null : dateFromIso(transfer.date!)),
        _Info('Tanggal terima', transfer.receivedDate == null ? null : dateFromIso(transfer.receivedDate!)),
        _Info(transfer.isOutgoing ? 'Dari gudang' : 'Masuk ke gudang', transfer.warehouseName),
        _Info('Dikirim oleh', _byAt(transfer.sentBy, transfer.sentAt)),
        _Info('Diterima oleh', _byAt(transfer.receivedBy, transfer.receivedAt)),
        _Info(
          switch (transfer.status) {
            'rejected' => 'Ditolak oleh',
            'canceled' => 'Dibatalkan oleh',
            _ => 'Ditutup oleh',
          },
          _byAt(transfer.closedBy, transfer.closedAt),
        ),
        _Info('Catatan', transfer.notes),
        _Info('Alasan', transfer.reason),
      ]),
      if (transfer.senderMissing != null) _Note(transfer.senderMissing!, key: const Key('ic-sender-missing'), icon: Icons.warning_amber_outlined, color: warningText(context)),
      if (transfer.receiverMissing != null) _Note(transfer.receiverMissing!, key: const Key('ic-receiver-missing'), icon: Icons.warning_amber_outlined, color: warningText(context)),
      if (transfer.inTransit && transfer.isOutgoing && transfer.receiverMissing == null)
        _Note('Menunggu ${transfer.counterpartName} menekan Terima. Selama belum diterima, kiriman ini masih bisa dibatalkan.', key: const Key('ic-waiting'), icon: Icons.hourglass_empty),
      if (transfer.inTransit && transfer.canReceive) const _Note('Periksa barangnya dulu. Tekan Terima bila barang sudah sampai, atau Tolak bila tidak jadi diterima.', key: Key('ic-check')),
      _Card(title: 'Barang (${transfer.items.length})', children: [
        for (final (i, item) in transfer.items.indexed) ...[
          if (i > 0) const Divider(height: 16),
          Row(key: Key('ic-item-$i'), crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(item.name, style: const TextStyle(fontWeight: FontWeight.w500)),
                Text(
                  [
                    'Dikirim ${qty(item.quantity)} ${item.unit}',
                    if (item.receivedQuantity != null) 'diterima ${qty(item.receivedQuantity)}',
                  ].join(' · '),
                  style: muted,
                ),
                if (bccomp(item.shortQuantity, '0', 6) > 0)
                  Text('Kurang ${qty(item.shortQuantity)} ${item.unit}', style: muted.copyWith(fontWeight: FontWeight.w600, color: warningText(context))),
              ]),
            ),
            const SizedBox(width: 12),
            Text(rupiah(item.totalCost ?? '0'), style: const TextStyle(fontWeight: FontWeight.w600)),
          ]),
        ],
        const Divider(height: 20),
        AmountRow('Nilai kiriman', rupiah(transfer.totalValue), key: const Key('ic-total-value'), bold: true),
        if (transfer.receivedValue != null) AmountRow('Nilai diterima', rupiah(transfer.receivedValue), key: const Key('ic-received-value')),
        if (shortage != null && Money.isPositive(shortage)) AmountRow('Kurang (selisih stok)', rupiah(shortage), key: const Key('ic-shortage-value'), color: warningText(context)),
      ]),
      const SizedBox(height: 4),
      if (transfer.canReceive) ...[
        FilledButton.icon(key: const Key('ic-receive'), onPressed: _busy ? null : () => _receive(transfer), icon: const Icon(Icons.move_to_inbox_outlined), label: const Text('Terima')),
        const SizedBox(height: 8),
      ],
      if (transfer.canReject) ...[
        OutlinedButton.icon(key: const Key('ic-reject'), onPressed: _busy ? null : () => _reject(transfer), icon: Icon(Icons.block, color: dangerText(context)), label: Text('Tolak', style: TextStyle(color: dangerText(context)))),
        const SizedBox(height: 8),
      ],
      if (transfer.canCancel) ...[
        OutlinedButton.icon(key: const Key('ic-cancel'), onPressed: _busy ? null : () => _cancel(transfer), icon: Icon(Icons.undo, color: dangerText(context)), label: Text('Batalkan kiriman', style: TextStyle(color: dangerText(context)))),
        const SizedBox(height: 8),
      ],
      if (transfer.canDismiss) OutlinedButton.icon(key: const Key('ic-dismiss'), onPressed: _busy ? null : () => _dismiss(transfer), icon: const Icon(Icons.done_all), label: const Text('Tutup kiriman')),
    ]);
  }
}

/// Barang tujuan satu baris saat Terima: barang yang ada di perusahaan ini
/// ([id]) atau barang baru dari data pengirim.
class _ReceiveTarget {
  const _ReceiveTarget.product(int this.id, String this.name);

  const _ReceiveTarget.newProduct()
      : id = null,
        name = null;

  final int? id;
  final String? name;

  bool get isNew => id == null;

  /// Nilai `product_id` untuk server: id barang, atau "new".
  Object get payload => id ?? 'new';
}

class _ReceiveLine {
  _ReceiveLine(this.item)
      : quantity = TextEditingController(text: _qtyInput(item.quantity)),
        target = item.suggestedProduct == null ? const _ReceiveTarget.newProduct() : _ReceiveTarget.product(item.suggestedProduct!.id, item.suggestedProduct!.name);

  final IntercompanyItem item;
  final TextEditingController quantity;
  _ReceiveTarget target;

  String? get entered => parseQuantityInput(quantity.text);

  /// Kurang dari yang dikirim (0 bila penuh / isian belum benar).
  String get short {
    final value = entered;
    if (value == null) {
      return '0.000000';
    }
    final difference = bcsub(item.quantity, value, 6);
    return bccomp(difference, '0', 6) > 0 ? difference : '0.000000';
  }

  void dispose() => quantity.dispose();
}

/// Terima kiriman masuk: gudang penerima, tanggal terima (tidak sebelum
/// tanggal kirim), dan per barang jumlah yang sampai + barang di perusahaan
/// ini (yang cocok, barang baru, atau pilih sendiri).
class IntercompanyReceiveScreen extends ConsumerStatefulWidget {
  const IntercompanyReceiveScreen({super.key, required this.id, this.transfer});

  final int id;

  /// Dari rincian (tanpa memuat ulang); null = dimuat dari server.
  final IntercompanyTransfer? transfer;

  @override
  ConsumerState<IntercompanyReceiveScreen> createState() => _IntercompanyReceiveScreenState();
}

class _IntercompanyReceiveScreenState extends ConsumerState<IntercompanyReceiveScreen> {
  final _form = GlobalKey<FormState>();
  IntercompanyTransfer? _transfer;
  Object? _loadError;
  final List<_ReceiveLine> _lines = [];
  int? _warehouseId;
  DateTime _date = DateUtils.dateOnly(DateTime.now());
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.transfer != null) {
      _use(widget.transfer!);
    } else {
      _load();
    }
  }

  @override
  void dispose() {
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  DateTime? get _sendDate => _transfer?.date == null ? null : DateTime.tryParse(_transfer!.date!);

  void _use(IntercompanyTransfer transfer) {
    _transfer = transfer;
    for (final line in _lines) {
      line.dispose();
    }
    _lines
      ..clear()
      ..addAll([for (final item in transfer.items) _ReceiveLine(item)]);
    final sent = _sendDate;
    if (sent != null && sent.isAfter(_date)) {
      _date = DateUtils.dateOnly(sent);
    }
  }

  Future<void> _load() async {
    setState(() => _loadError = null);
    try {
      await ref.read(workspaceProvider.future);
      final transfer = await ref.read(stockOpsApiProvider)!.intercompanyTransfer(widget.id);
      if (mounted) {
        setState(() => _use(transfer));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _loadError = error);
      }
    }
  }

  /// Masalah isian jumlah diterima (null = benar).
  String? _quantityProblem(_ReceiveLine line, String? text) {
    final parsed = parseQuantityInput(text ?? '');
    if ((text ?? '').trim().isEmpty) {
      return 'Isi jumlah yang diterima (0 bila tidak ada).';
    }
    if (parsed == null) {
      return 'Isi dengan angka, mis. 2 atau 1,5.';
    }
    if (bccomp(parsed, '0', 6) < 0) {
      return 'Jumlah tidak boleh minus.';
    }
    if (bccomp(parsed, line.item.quantity, 6) > 0) {
      return 'Paling banyak ${qty(line.item.quantity)} ${line.item.unit} (jumlah dikirim).';
    }
    return null;
  }

  Future<void> _pickTarget(_ReceiveLine line) async {
    final suggested = line.item.suggestedProduct;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Masuk sebagai barang apa?', style: Theme.of(sheet).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
            if (suggested != null)
              ListTile(
                key: const Key('ic-target-suggested'),
                leading: const Icon(Icons.inventory_2_outlined),
                title: Text(suggested.name),
                subtitle: const Text('Barang yang cocok di perusahaan ini'),
                onTap: () => Navigator.pop(sheet, 'suggested'),
              ),
            ListTile(
              key: const Key('ic-target-new'),
              leading: const Icon(Icons.add_box_outlined),
              title: Text('Buat barang baru: ${line.item.name}'),
              subtitle: const Text('Nama, satuan, dan harga diambil dari data pengirim.'),
              onTap: () => Navigator.pop(sheet, 'new'),
            ),
            ListTile(
              key: const Key('ic-target-other'),
              leading: const Icon(Icons.search),
              title: const Text('Pilih barang lain'),
              onTap: () => Navigator.pop(sheet, 'other'),
            ),
            const SizedBox(height: 8),
          ]),
        ),
      ),
    );
    if (!mounted || choice == null) {
      return;
    }
    if (choice == 'other') {
      final product = await pickStockProduct(context, title: 'Barang untuk ${line.item.name}', warehouseId: _warehouseId, stockOnly: true, emptyMessage: 'Hanya barang yang stoknya dikelola yang bisa dipilih.');
      if (product != null && mounted) {
        setState(() => line.target = _ReceiveTarget.product(product.id, product.name));
      }
      return;
    }
    setState(() => line.target = choice == 'suggested' && suggested != null ? _ReceiveTarget.product(suggested.id, suggested.name) : const _ReceiveTarget.newProduct());
  }

  Future<void> _save(IntercompanyTransfer transfer, IntercompanyOptions? options) async {
    final invalid = _lines.indexWhere((line) => _quantityProblem(line, line.quantity.text) != null);
    if (!_form.currentState!.validate() || invalid >= 0) {
      setState(() => _error = invalid >= 0 ? '${_lines[invalid].item.name}: ${_quantityProblem(_lines[invalid], _lines[invalid].quantity.text)}' : 'Periksa isian jumlah di setiap barang.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final warehouseId = _warehouseId ?? options?.defaultWarehouseId;
    final data = {
      if (warehouseId != null) 'warehouse_id': warehouseId,
      'date': isoDate(_date),
      'items': [
        for (final line in _lines) {'id': line.item.id, 'received_quantity': line.entered, 'product_id': line.target.payload},
      ],
    };
    try {
      final result = await ref.read(stockOpsApiProvider)!.receiveIntercompany(transfer.id, data);
      if (mounted) {
        context.pop((transfer: result.transfer, message: result.message));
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
  Widget build(BuildContext context) {
    final transfer = _transfer;
    final options = ref.watch(intercompanyOptionsProvider).valueOrNull;
    final Widget body;
    if (transfer == null) {
      body = _loadError != null ? ReportProblem(error: _loadError!, what: 'Kiriman stok', onRetry: _load) : const Center(child: CircularProgressIndicator());
    } else if (!transfer.canReceive) {
      body = EmptyState(
        key: const Key('ic-receive-closed'),
        icon: Icons.inventory_outlined,
        title: 'Kiriman ini tidak bisa diterima',
        message: transfer.statusLabel.isEmpty ? null : 'Status kiriman: ${transfer.statusLabel}.',
      );
    } else {
      body = _body(context, transfer, options);
    }
    return Scaffold(appBar: AppBar(title: const Text('Terima kiriman')), body: body);
  }

  Widget _body(BuildContext context, IntercompanyTransfer transfer, IntercompanyOptions? options) {
    final warehouses = options?.warehouses ?? const <StockWarehouse>[];
    final muted = TextStyle(fontSize: 12.5, color: mutedText(context));
    return Form(
      key: _form,
      child: ListView(padding: _pagePadding(context), children: [
        Text('Dari ${transfer.counterpartName}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        Text([transfer.number, if (transfer.date != null) 'dikirim ${dateFromIso(transfer.date!)}'].join(' · '), style: TextStyle(color: mutedText(context))),
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 16),
          child: Text(
            'Isi jumlah yang benar-benar sampai. Bila lebih sedikit dari yang dikirim, kekurangannya otomatis dicatat sebagai selisih stok.',
            key: const Key('ic-receive-help'),
            style: TextStyle(fontSize: 13, color: mutedText(context), height: 1.35),
          ),
        ),
        if (warehouses.length > 1) ...[
          ChoiceField(
            key: const Key('ic-receive-warehouse'),
            label: 'Masuk ke gudang',
            icon: Icons.warehouse_outlined,
            choices: [for (final warehouse in warehouses) OpsChoice(id: warehouse.id, name: warehouse.name)],
            value: _warehouseId ?? options?.defaultWarehouseId,
            onChanged: (choice) => setState(() => _warehouseId = choice?.id),
          ),
          const SizedBox(height: 12),
        ],
        DateField(key: const Key('ic-receive-date'), label: 'Tanggal terima', value: _date, firstDate: _sendDate, onChanged: (value) => setState(() => _date = value)),
        SectionTitle('Barang (${_lines.length})'),
        for (final (i, line) in _lines.indexed)
          Card(
            key: Key('ic-receive-line-$i'),
            margin: const EdgeInsets.only(bottom: 12),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(line.item.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text([if (line.item.sku != null) line.item.sku!, 'Dikirim ${qty(line.item.quantity)} ${line.item.unit}'].join(' · '), style: muted),
                const SizedBox(height: 10),
                TextFormField(
                  key: Key('ic-receive-qty-$i'),
                  controller: line.quantity,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: 'Diterima', suffixText: line.item.unit),
                  onChanged: (_) => setState(() {}),
                  validator: (value) => _quantityProblem(line, value),
                ),
                if (bccomp(line.short, '0', 6) > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('Kurang ${qty(line.short)} ${line.item.unit}, dicatat sebagai selisih stok', key: Key('ic-receive-short-$i'), style: muted.copyWith(fontWeight: FontWeight.w600, color: warningText(context))),
                  ),
                const SizedBox(height: 10),
                InkWell(
                  key: Key('ic-receive-product-$i'),
                  onTap: () => _pickTarget(line),
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'Masuk sebagai barang', prefixIcon: Icon(Icons.inventory_2_outlined), suffixIcon: Icon(Icons.arrow_drop_down)),
                    child: Text(line.target.isNew ? 'Buat barang baru: ${line.item.name}' : line.target.name!, maxLines: 2, overflow: TextOverflow.ellipsis),
                  ),
                ),
              ]),
            ),
          ),
        if (_error != null) _ErrorText(_error!, key: const Key('ic-receive-error')),
        const SizedBox(height: 16),
        _SaveButton(key: const Key('ic-receive-save'), label: 'Terima kiriman', saving: _saving, onPressed: () => _save(transfer, options)),
      ]),
    );
  }
}
