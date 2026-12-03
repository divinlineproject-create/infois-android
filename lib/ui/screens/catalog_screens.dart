import 'package:flutter/material.dart';

// KERANGKA — diisi lengkap (lihat API.md › Katalog).

/// Catatan › Katalog: barang, bahan baku, jasa (cari, filter jenis/kategori).
class CatalogSection extends StatelessWidget {
  const CatalogSection({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Tambah ([type] = product | raw_material | service) atau ubah ([id]) barang.
class ProductFormScreen extends StatelessWidget {
  const ProductFormScreen({super.key, this.type, this.id});

  final String? type;
  final int? id;

  @override
  Widget build(BuildContext context) => const Scaffold();
}

/// Kelola kategori barang.
class CategoriesScreen extends StatelessWidget {
  const CategoriesScreen({super.key});

  @override
  Widget build(BuildContext context) => const Scaffold();
}
