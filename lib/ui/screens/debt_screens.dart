import 'package:flutter/material.dart';

// KERANGKA — diisi lengkap (lihat API.md › Hutang & Piutang).

/// Catatan › Hutang & Piutang: daftar piutang/hutang + ringkasan sisa.
class DebtsSection extends StatelessWidget {
  const DebtsSection({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Catat pinjaman: [direction] `receivable` (piutang: kasbon karyawan,
/// pinjaman ke orang lain) atau `payable` (hutang: pinjaman bank/orang).
class LoanFormScreen extends StatelessWidget {
  const LoanFormScreen({super.key, required this.direction});

  final String direction;

  @override
  Widget build(BuildContext context) => const Scaffold();
}

/// Rincian pinjaman: riwayat, sisa, bayar cicilan, hapus.
class LoanDetailScreen extends StatelessWidget {
  const LoanDetailScreen({super.key, required this.id});

  final int id;

  @override
  Widget build(BuildContext context) => const Scaffold();
}

/// Penjualan bayar nanti (piutang pelanggan tanpa kasir).
class SaleLaterFormScreen extends StatelessWidget {
  const SaleLaterFormScreen({super.key});

  @override
  Widget build(BuildContext context) => const Scaffold();
}
