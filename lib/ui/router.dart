import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/config.dart';
import '../data/stock_ops_api.dart' show IntercompanyTransfer;
import '../state/session.dart';
import '../domain/record_models.dart';
import '../state/records_state.dart';
import 'focus.dart';
import 'screens/ai_chat_screen.dart';
import 'screens/booking_screen.dart';
import 'screens/catalog_screens.dart';
import 'screens/catatan_screen.dart';
import 'screens/debt_screens.dart';
import 'screens/help_screens.dart';
import 'screens/history_screen.dart';
import 'screens/home_shell.dart';
import 'screens/lock_screen.dart';
import 'screens/login_screen.dart';
import 'screens/ops_screens.dart';
import 'screens/pay_screen.dart';
import 'screens/reconciliation_screens.dart';
import 'screens/record_detail_screens.dart';
import 'screens/report_screens.dart';
import 'screens/settings_screens.dart';
import 'screens/shift_screens.dart';
import 'screens/simple_report_screen.dart';
import 'screens/stock_ops_screens.dart';
import 'screens/tenant_picker_screen.dart';
import 'theme.dart';
import 'widgets/auth_layout.dart';

/// Memberi tahu router saat sesi berubah (login, pilih perusahaan, keluar).
class _SessionListenable extends ChangeNotifier {
  _SessionListenable(Ref ref) {
    ref.listen(sessionProvider, (_, __) => notifyListeners());
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  final listenable = _SessionListenable(ref);
  ref.onDispose(listenable.dispose);

  return GoRouter(
    initialLocation: '/',
    // Halaman/lembar/dialog baru melepas fokus isian di bawahnya: keyboard
    // tidak muncul sendiri saat kembali (lihat KeyboardDismissObserver).
    observers: [KeyboardDismissObserver()],
    refreshListenable: listenable,
    redirect: (context, state) {
      final session = ref.read(sessionProvider);
      final location = state.matchedLocation;
      if (session.isLoading && !session.hasValue) {
        return location == '/mulai' ? null : '/mulai';
      }
      final value = session.valueOrNull;
      if (value == null || !value.loggedIn) {
        return location == '/masuk' ? null : '/masuk';
      }
      if (value.tenant == null) {
        return location == '/perusahaan' ? null : '/perusahaan';
      }
      // Tablet kasir bersama terkunci: pilih nama + PIN dulu.
      if (value.locked) {
        return location == '/kunci' ? null : '/kunci';
      }
      if (location == '/masuk' || location == '/perusahaan' || location == '/mulai' || location == '/kunci') {
        return '/';
      }
      return null;
    },
    routes: [
      // Layar pembuka: hijau Infois + tanda Infois POS di kotak putih (sama
      // dengan layar pembuka Android sebelum Flutter tampil), nama, tagline.
      GoRoute(
        path: '/mulai',
        builder: (context, __) => AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle.light,
          child: Scaffold(
            key: const Key('splash'),
            backgroundColor: Brand.green,
            body: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const PosBrandTile(size: 120),
                  const SizedBox(height: 24),
                  Text(AppConfig.name, style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w700, letterSpacing: -0.3)),
                  const SizedBox(height: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 300),
                    child: PosTaglineText(
                      posTagline,
                      key: const Key('splash-tagline'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.95), fontSize: 17, height: 1.4, fontWeight: FontWeight.w600),
                    ),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
      GoRoute(path: '/masuk', builder: (_, __) => const LoginScreen()),
      GoRoute(path: '/perusahaan', builder: (_, __) => const TenantPickerScreen()),
      GoRoute(path: '/kunci', builder: (_, __) => const LockScreen()),
      GoRoute(path: '/', builder: (_, __) => const HomeShell()),
      GoRoute(path: '/bayar', builder: (_, __) => const PayScreen()),
      GoRoute(
        path: '/selesai',
        builder: (_, state) {
          final extra = Map<String, dynamic>.from(state.extra as Map? ?? const {});
          return SaleDoneScreen(sale: Map<String, dynamic>.from(extra['sale'] as Map? ?? const {}), printResult: extra['print'] as String?, kitchenResult: extra['kitchen'] as String?);
        },
      ),
      GoRoute(path: '/riwayat', builder: (_, __) => const HistoryScreen()),
      // Booking {Sebutan} (online saja), dari tombol kalender di kasir.
      GoRoute(path: '/booking', builder: (_, __) => const BookingScreen()),
      GoRoute(
        path: '/ai/percakapan',
        builder: (_, state) => AiChatScreen(conversationId: int.tryParse(state.uri.queryParameters['id'] ?? ''), initialText: state.extra is String ? state.extra as String : null),
      ),
      // Pusat Bantuan (isi platform, cukup login).
      GoRoute(path: '/bantuan', builder: (_, __) => const HelpHomeScreen()),
      GoRoute(path: '/bantuan/kategori/:slug', builder: (_, state) => HelpCategoryScreen(slug: state.pathParameters['slug'] ?? '')),
      GoRoute(path: '/bantuan/artikel/:slug', builder: (_, state) => HelpArticleScreen(slug: state.pathParameters['slug'] ?? '')),
      GoRoute(path: '/printer', builder: (_, __) => const PrinterSettingsScreen()),
      GoRoute(path: '/sync', builder: (_, __) => const SyncStatusScreen()),
      GoRoute(path: '/tutup-kasir', builder: (_, __) => const ShiftCloseScreen()),
      GoRoute(path: '/rekap-kasir', builder: (_, __) => const ShiftCloseScreen(recap: true)),
      // Laporan (periode dipilih di tab Laporan, ikut ke semua rincian).
      GoRoute(path: '/laporan/ringkasan', builder: (_, __) => const SalesSummaryScreen()),
      GoRoute(path: '/laporan/peringkat/:kind', builder: (_, state) => RankedReportScreen(kind: state.pathParameters['kind'] ?? 'by-product')),
      GoRoute(path: '/laporan/per-jam', builder: (_, __) => const HourlyReportScreen()),
      GoRoute(path: '/laporan/umur/:kind', builder: (_, state) => AgingReportScreen(kind: state.pathParameters['kind'] ?? 'receivables')),
      GoRoute(path: '/laporan/laba-rugi', builder: (_, __) => const ProfitLossScreen()),
      GoRoute(path: '/laporan/arus-kas', builder: (_, __) => const CashFlowScreen()),
      GoRoute(path: '/laporan/shift', builder: (_, __) => const ShiftsScreen()),
      GoRoute(path: '/laporan/simpel', builder: (_, __) => const SimpleReportScreen()),
      GoRoute(path: '/laporan/shift/:id', builder: (_, state) => ShiftDetailScreen(id: int.tryParse(state.pathParameters['id'] ?? '') ?? 0)),
      // Catatan: rincian dokumen dan bagian sebagai layar sendiri.
      GoRoute(
        path: '/catatan/bagian/:section',
        builder: (_, state) => RecordSectionScreen(
          section: RecordSection.values.firstWhere((section) => section.name == state.pathParameters['section'], orElse: () => RecordSection.sales),
          initialParams: state.uri.queryParameters,
        ),
      ),
      GoRoute(path: '/catatan/penjualan/:id', builder: (_, state) => SaleDetailScreen(id: int.tryParse(state.pathParameters['id'] ?? '') ?? 0)),
      GoRoute(path: '/catatan/pembayaran/:kind/:id', builder: (_, state) => PaymentDetailScreen(kind: state.pathParameters['kind'] ?? 'in', id: int.tryParse(state.pathParameters['id'] ?? '') ?? 0)),
      GoRoute(path: '/catatan/pembelian/:id', builder: (_, state) => PurchaseDetailScreen(id: int.tryParse(state.pathParameters['id'] ?? '') ?? 0)),
      GoRoute(path: '/catatan/pelanggan/:id', builder: (_, state) => CustomerDetailScreen(id: int.tryParse(state.pathParameters['id'] ?? '') ?? 0)),
      GoRoute(path: '/catatan/pemasok/:id', builder: (_, state) => SupplierDetailScreen(id: int.tryParse(state.pathParameters['id'] ?? '') ?? 0)),
      GoRoute(path: '/catatan/stok/:id', builder: (_, state) => StockItemScreen(productId: int.tryParse(state.pathParameters['id'] ?? '') ?? 0, item: state.extra is StockLevel ? state.extra as StockLevel : null)),
      // Operasional harian: biaya, tagihan pemasok, Kas & Bank.
      GoRoute(path: '/ops/biaya', builder: (_, __) => const OpsListScreen(kind: 'biaya')),
      GoRoute(path: '/ops/biaya/baru', builder: (_, __) => const ExpenseFormScreen()),
      GoRoute(path: '/ops/biaya/:source/:id', builder: (_, state) => ExpenseFormScreen(source: state.pathParameters['source'], id: int.tryParse(state.pathParameters['id'] ?? ''))),
      GoRoute(path: '/ops/tagihan/baru', builder: (_, __) => const BillFormScreen()),
      GoRoute(path: '/ops/tagihan/:id', builder: (_, state) => BillFormScreen(id: int.tryParse(state.pathParameters['id'] ?? ''))),
      GoRoute(path: '/ops/kas', builder: (_, __) => const OpsListScreen(kind: 'kas')),
      // Rekonsiliasi Kas & Bank (1.0.15).
      GoRoute(path: '/ops/rekonsiliasi', builder: (_, __) => const ReconciliationScreen()),
      GoRoute(path: '/ops/rekonsiliasi/baru', builder: (_, state) => ReconciliationFormScreen(accountId: int.tryParse(state.uri.queryParameters['akun'] ?? ''))),
      GoRoute(path: '/ops/kas/baru/:type', builder: (_, state) => CashFormScreen(type: state.pathParameters['type'] ?? 'out')),
      GoRoute(path: '/ops/kas/:id', builder: (_, state) => CashDetailScreen(id: int.tryParse(state.pathParameters['id'] ?? '') ?? 0)),
      GoRoute(path: '/ops/kas/:id/ubah', builder: (_, state) => CashFormScreen(type: state.uri.queryParameters['type'] ?? 'out', id: int.tryParse(state.pathParameters['id'] ?? ''))),
      // Hutang & Piutang, Katalog, Stok opname, Pesanan pembelian (1.0.13).
      GoRoute(path: '/hutang-piutang/pinjaman/baru/:direction', builder: (_, state) => LoanFormScreen(direction: state.pathParameters['direction'] == 'payable' ? 'payable' : 'receivable')),
      GoRoute(path: '/hutang-piutang/pinjaman/:id', builder: (_, state) => LoanDetailScreen(id: int.tryParse(state.pathParameters['id'] ?? '') ?? 0)),
      GoRoute(path: '/hutang-piutang/penjualan/baru', builder: (_, __) => const SaleLaterFormScreen()),
      GoRoute(path: '/katalog/baru/:type', builder: (_, state) => ProductFormScreen(type: state.pathParameters['type'])),
      GoRoute(path: '/katalog/barang/:id', builder: (_, state) => ProductFormScreen(id: int.tryParse(state.pathParameters['id'] ?? ''))),
      GoRoute(path: '/katalog/kategori', builder: (_, __) => const CategoriesScreen()),
      GoRoute(path: '/stok-opname/baru/:reason', builder: (_, state) => OpnameFormScreen(reason: state.pathParameters['reason'] ?? 'hitung')),
      GoRoute(path: '/stok-opname/:id', builder: (_, state) => OpnameDetailScreen(id: int.tryParse(state.pathParameters['id'] ?? '') ?? 0)),
      GoRoute(path: '/po/baru', builder: (_, __) => const PurchaseOrderFormScreen()),
      GoRoute(path: '/po/:id', builder: (_, state) => PurchaseOrderDetailScreen(id: int.tryParse(state.pathParameters['id'] ?? '') ?? 0)),
      // Kirim stok antar perusahaan dalam satu Akun Usaha (1.0.18).
      GoRoute(path: '/kirim-stok/baru', builder: (_, __) => const IntercompanyFormScreen()),
      GoRoute(path: '/kirim-stok/:id', builder: (_, state) => IntercompanyDetailScreen(id: int.tryParse(state.pathParameters['id'] ?? '') ?? 0)),
      GoRoute(
        path: '/kirim-stok/:id/terima',
        builder: (_, state) => IntercompanyReceiveScreen(id: int.tryParse(state.pathParameters['id'] ?? '') ?? 0, transfer: state.extra is IntercompanyTransfer ? state.extra as IntercompanyTransfer : null),
      ),
      GoRoute(
        path: '/catatan/lampiran',
        builder: (_, state) => AttachmentScreen(attachment: state.extra is RecordAttachment ? state.extra as RecordAttachment : const RecordAttachment(index: 0, name: 'Lampiran')),
      ),
    ],
  );
});
