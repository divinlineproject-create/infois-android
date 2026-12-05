import 'package:flutter/material.dart';

import '../../core/format.dart';
import '../../core/money.dart';
import '../../domain/record_models.dart';
import '../theme.dart';

/// Kalimat konfirmasi "Batalkan transaksi": dari server bila ada, atau
/// disusun di HP untuk server lama.
String saleCancelConsequence(SaleDetail sale) {
  if (sale.deleteConsequence case final text? when text.trim().isNotEmpty) {
    return text;
  }
  final paid = sale.summary.amountPaid;
  return [
    'Barang kembali ke stok dan omset berkurang.',
    if (Money.isPositive(paid)) 'Uang ${rupiah(paid)} dikembalikan ke pelanggan (keluar dari kas/bank hari ini).',
    'Nomor ${sale.summary.number} tetap tercatat sebagai Dibatalkan.',
  ].join(' ');
}

/// Konfirmasi "Batalkan transaksi": akibatnya + alasan yang boleh kosong.
/// Kembalikan alasan ('' bila kosong) atau null bila tidak jadi.
Future<String?> confirmSaleCancel(BuildContext context, {required String number, required String consequence}) async {
  // Tidak di-dispose di sini: animasi menutup dialog masih memakai controller.
  final controller = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Batalkan transaksi $number?'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(consequence, key: const Key('cancel-sale-consequence')),
          const SizedBox(height: 12),
          // Tidak autofocus: kasir cukup menekan Batalkan transaksi tanpa membuka keyboard.
          TextField(
            key: const Key('delete-sale-reason'),
            controller: controller,
            maxLength: 200,
            decoration: const InputDecoration(labelText: 'Alasan (boleh dikosongkan)', hintText: 'Mis. pembeli batal'),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Tidak')),
        FilledButton(
          key: const Key('delete-sale-confirm'),
          style: FilledButton.styleFrom(backgroundColor: Brand.danger),
          onPressed: () => Navigator.pop(context, controller.text.trim()),
          child: const Text('Batalkan transaksi'),
        ),
      ],
    ),
  );
}

/// Penjelasan kenapa transaksi belum bisa dibatalkan (hak kurang, sudah ada
/// retur, sudah tutup buku).
Future<void> showSaleCancelProblem(BuildContext context, String problem) => showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Transaksi belum bisa dibatalkan'),
        content: Text(problem, key: const Key('cancel-sale-problem')),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Mengerti'))],
      ),
    );
