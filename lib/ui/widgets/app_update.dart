import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config.dart';
import '../../services/file_downloads.dart' show openExternalLink;
import '../../state/session.dart' show storageProvider;
import '../theme.dart';

// Pemberitahuan versi baru Infois POS (aplikasi ≥ 1.0.18, `GET /ping`):
// spanduk wajib update (di bawah versi minimal), dialog sekali per versi
// terbaru, dan baris "Versi baru … tersedia" di Akun.

/// Buka halaman Infois POS di Play Store (aplikasi Play Store / browser).
Future<bool> openAppStore(BuildContext context, WidgetRef ref, AppUpdate update) => openExternalLink(context, ref, update.storeUrl);

/// Dialog "Versi baru Infois POS tersedia": versi, catatan pembaruan (bila
/// ada), Nanti / Perbarui. Ditutup dengan cara apa pun = versi ini tidak
/// ditawarkan lagi lewat dialog (baris di Akun tetap ada).
Future<void> showAppUpdateDialog(BuildContext context, WidgetRef ref, AppUpdate update) async {
  final latest = update.latest;
  if (latest == null) {
    return;
  }
  final open = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      key: const Key('app-update-dialog'),
      title: const Text('Versi baru Infois POS tersedia'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Versi $latest sudah ada di Play Store. Versi di HP ini ${AppConfig.version}.'),
          if (update.notes.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text('Yang baru', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(update.notes, key: const Key('app-update-notes'), style: TextStyle(fontSize: 13.5, height: 1.4, color: mutedText(dialog))),
          ],
        ]),
      ),
      actions: [
        TextButton(key: const Key('app-update-later'), onPressed: () => Navigator.pop(dialog, false), child: const Text('Nanti')),
        FilledButton(key: const Key('app-update-open'), onPressed: () => Navigator.pop(dialog, true), child: const Text('Perbarui')),
      ],
    ),
  );
  await ref.read(storageProvider).setDismissedUpdateVersion(latest);
  if (open == true && context.mounted) {
    await openAppStore(context, ref, update);
  }
}
