import 'package:flutter/material.dart';

// KERANGKA — diisi lengkap (lihat API.md › Stok opname, Pesanan pembelian).

/// Catatan › Stok opname: daftar hitung stok / rusak / pemakaian bahan.
class StockOpnamesSection extends StatelessWidget {
  const StockOpnamesSection({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Catat stok opname/penyesuaian: [reason] hitung | rusak | pemakaian.
class OpnameFormScreen extends StatelessWidget {
  const OpnameFormScreen({super.key, this.reason = 'hitung'});

  final String reason;

  @override
  Widget build(BuildContext context) => const Scaffold();
}

class OpnameDetailScreen extends StatelessWidget {
  const OpnameDetailScreen({super.key, required this.id});

  final int id;

  @override
  Widget build(BuildContext context) => const Scaffold();
}

/// Catatan › Pesanan pembelian (PO).
class PurchaseOrdersSection extends StatelessWidget {
  const PurchaseOrdersSection({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class PurchaseOrderFormScreen extends StatelessWidget {
  const PurchaseOrderFormScreen({super.key});

  @override
  Widget build(BuildContext context) => const Scaffold();
}

/// Rincian PO: kirim, terima barang (sebagian), tutup, hapus draf.
class PurchaseOrderDetailScreen extends StatelessWidget {
  const PurchaseOrderDetailScreen({super.key, required this.id});

  final int id;

  @override
  Widget build(BuildContext context) => const Scaffold();
}
