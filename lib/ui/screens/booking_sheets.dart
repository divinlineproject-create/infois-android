import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/format.dart';
import '../../core/money.dart';
import '../../data/booking_api.dart';
import '../../domain/booking.dart';
import '../../domain/models.dart';
import '../../services/file_downloads.dart' show whatsappUri;
import '../../state/booking_state.dart';
import '../../state/pos_state.dart';
import '../../state/workspace.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/form_fields.dart';
import 'catatan_screen.dart' show StatusPill;
import 'customer_picker.dart';
import 'shift_screens.dart' show showOpenShiftDialog;

/// "Sen, 30 Nov 2026".
String bookingDateLabel(DateTime value) => DateFormat('EEE, d MMM yyyy', 'id_ID').format(value);

/// Judul tanggal jadwal: "Hari ini, Senin 30 Nov", "Besok, Selasa 1 Des",
/// tanggal lain "Rabu, 2 Des 2026" ([today] = hari ini menurut server).
String bookingDayTitle(DateTime date, DateTime today) {
  final day = DateTime(date.year, date.month, date.day);
  final base = DateTime(today.year, today.month, today.day);
  final offset = DateTime.utc(day.year, day.month, day.day).difference(DateTime.utc(base.year, base.month, base.day)).inDays;
  final short = DateFormat('EEEE d MMM', 'id_ID').format(day);
  return switch (offset) {
    0 => 'Hari ini, $short',
    1 => 'Besok, $short',
    -1 => 'Kemarin, $short',
    _ => DateFormat('EEEE, d MMM yyyy', 'id_ID').format(day),
  };
}

/// Chip status booking dengan warna statusnya.
class BookingStatusChip extends StatelessWidget {
  const BookingStatusChip(this.booking, {super.key});

  final Booking booking;

  @override
  Widget build(BuildContext context) => StatusPill(booking.statusLabel, color: BookingColors.strong(context, booking.status));
}

/// Chip "DP Rp 100.000".
class BookingDepositChip extends StatelessWidget {
  const BookingDepositChip(this.amount, {super.key});

  final String amount;

  @override
  Widget build(BuildContext context) => StatusPill('DP ${rupiah(amount)}', color: Theme.of(context).colorScheme.primary);
}

/// Pilihan dari lembar Detail booking yang dikerjakan layar Booking.
enum BookingSheetAction { edit, checkout }

/// Detail booking (lembar bawah). Tamu datang / Selesai / Tidak datang /
/// Batalkan / Terima DP dikerjakan di lembar ini (lalu [onChanged]); Ubah
/// dan Bayar di kasir dikembalikan ke layar Booking.
Future<(BookingSheetAction, Booking)?> showBookingDetail(
  BuildContext context, {
  required Booking booking,
  required BookingAccess access,
  required String tableLabel,
  VoidCallback? onChanged,
}) =>
    showModalBottomSheet<(BookingSheetAction, Booking)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheet) => _BookingDetail(booking: booking, access: access, tableLabel: tableLabel, onChanged: onChanged),
    );

class _BookingDetail extends ConsumerStatefulWidget {
  const _BookingDetail({required this.booking, required this.access, required this.tableLabel, this.onChanged});

  final Booking booking;
  final BookingAccess access;
  final String tableLabel;
  final VoidCallback? onChanged;

  @override
  ConsumerState<_BookingDetail> createState() => _BookingDetailState();
}

class _BookingDetailState extends ConsumerState<_BookingDetail> {
  late Booking _booking = widget.booking;
  bool _busy = false;
  String? _error;
  String? _notice;

  Future<void> _run(Future<Booking> Function(BookingApi api) action, String done) async {
    final api = ref.read(bookingApiProvider);
    if (api == null || _busy) {
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      final next = await action(api);
      if (!mounted) {
        return;
      }
      setState(() {
        _booking = next;
        _notice = done;
      });
      widget.onChanged?.call();
    } catch (error) {
      if (mounted) {
        setState(() => _error = bookingErrorMessage(error, fallback: 'Booking belum tersimpan. Coba lagi.'));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<bool> _confirm(String title, String message, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Batal')),
            FilledButton(key: const Key('booking-confirm'), onPressed: () => Navigator.pop(dialog, true), child: Text(action)),
          ],
        ),
      ) ==
      true;

  Future<void> _complete() async {
    if (await _confirm('Tandai selesai?', 'Booking ditandai selesai tanpa nota kasir. Untuk menagih, pakai Bayar di kasir.', 'Tandai selesai')) {
      await _run((api) => api.complete(_booking.id), 'Booking ditandai selesai.');
    }
  }

  Future<void> _noShow() async {
    if (await _confirm('Tamu tidak datang?', '${_booking.name} ditandai tidak datang dan ${_booking.unit} kosong lagi di jam itu.', 'Tandai tidak datang')) {
      await _run((api) => api.noShow(_booking.id), 'Booking ditandai tidak datang.');
    }
  }

  Future<void> _cancel() async {
    final next = await showBookingCancelDialog(context, _booking);
    if (next != null && mounted) {
      setState(() {
        _booking = next;
        _notice = 'Booking dibatalkan.';
        _error = null;
      });
      widget.onChanged?.call();
    }
  }

  Future<void> _deposit() async {
    final result = await showBookingDepositDialog(context, _booking);
    if (result != null && mounted) {
      setState(() {
        _booking = result.$1;
        _notice = 'DP ${rupiah(result.$2)} diterima.';
        _error = null;
      });
      widget.onChanged?.call();
    }
  }

  Future<void> _whatsApp() async {
    final booking = _booking;
    final text = 'Halo ${booking.name}, booking ${booking.unit} Anda ${booking.timeLabel} (${bookingDateLabel(booking.start)}), nomor ${booking.number}.';
    var ok = false;
    try {
      ok = await ref.read(linkLauncherProvider)(whatsappUri(text, phone: booking.phone));
    } on Exception {
      ok = false;
    }
    if (!ok && mounted) {
      setState(() => _error = 'WhatsApp belum bisa dibuka.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final booking = _booking;
    final access = widget.access;
    final scheme = Theme.of(context).colorScheme;
    final canEdit = booking.can.edit && access.canUpdate;
    final canDeposit = booking.can.deposit && access.canDeposit;
    final canCheckout = booking.can.checkout && access.canCheckout;
    final booked = booking.status == BookingStatus.booked;
    final inUse = booking.status == BookingStatus.checkedIn;
    final service = booking.service;
    final deposit = booking.deposit;

    Widget? primary;
    final secondary = <Widget>[];
    final more = <PopupMenuEntry<String>>[];
    if (booked) {
      if (booking.can.checkIn) {
        primary = FilledButton.icon(key: const Key('booking-check-in'), onPressed: _busy ? null : () => _run((api) => api.checkIn(booking.id), 'Tamu sudah datang.'), icon: const Icon(Icons.how_to_reg_outlined), label: const Text('Tamu datang'));
      }
      if (canCheckout) {
        secondary.add(OutlinedButton.icon(key: const Key('booking-checkout'), onPressed: _busy ? null : () => Navigator.pop(context, (BookingSheetAction.checkout, booking)), icon: const Icon(Icons.point_of_sale_outlined), label: const Text('Bayar di kasir')));
      }
      if (booking.can.noShow) {
        more.add(const PopupMenuItem(key: Key('booking-no-show'), value: 'no_show', child: Text('Tidak datang')));
      }
    } else if (inUse && canCheckout) {
      primary = FilledButton.icon(key: const Key('booking-checkout'), onPressed: _busy ? null : () => Navigator.pop(context, (BookingSheetAction.checkout, booking)), icon: const Icon(Icons.point_of_sale_outlined), label: const Text('Bayar di kasir'));
    }
    if (booking.isActive) {
      if (canDeposit) {
        secondary.add(OutlinedButton.icon(key: const Key('booking-deposit'), onPressed: _busy ? null : _deposit, icon: const Icon(Icons.payments_outlined), label: const Text('Terima DP')));
      }
      if (canEdit) {
        secondary.add(OutlinedButton.icon(key: const Key('booking-edit'), onPressed: _busy ? null : () => Navigator.pop(context, (BookingSheetAction.edit, booking)), icon: const Icon(Icons.edit_outlined), label: const Text('Ubah')));
      }
      if (inUse && booking.can.complete) {
        secondary.add(OutlinedButton.icon(key: const Key('booking-complete'), onPressed: _busy ? null : _complete, icon: const Icon(Icons.task_alt), label: const Text('Selesai')));
      }
      if (booking.can.cancel) {
        more.add(const PopupMenuItem(key: Key('booking-cancel'), value: 'cancel', child: Text('Batalkan')));
      }
    }

    final rows = <Widget>[
      _InfoRow(icon: Icons.place_outlined, label: widget.tableLabel, value: booking.unit),
      _InfoRow(
        icon: Icons.person_outline,
        label: booking.customerId == null ? 'Tamu' : 'Pelanggan',
        value: [booking.name, if (booking.phone != null) booking.phone!].join(' · '),
        trailing: booking.phone == null
            ? null
            : IconButton(key: const Key('booking-whatsapp'), tooltip: 'Kirim WhatsApp', onPressed: _whatsApp, icon: Icon(Icons.chat_outlined, color: scheme.primary)),
      ),
      if (booking.guests != null) _InfoRow(icon: Icons.groups_outlined, label: 'Jumlah orang', value: '${booking.guests} orang'),
      if (service != null)
        _InfoRow(
          icon: Icons.room_service_outlined,
          label: 'Layanan',
          value: [
            '${service.name}${booking.quantity == null ? '' : ' × ${qty(booking.quantity)}${service.unit == null ? '' : ' ${service.unit}'}'}',
            if (booking.estimate != null) 'perkiraan ${rupiah(booking.estimate)}',
          ].join(' = '),
        ),
      if (deposit != null && Money.isPositive(deposit.amount))
        _InfoRow(
          key: const Key('booking-deposit-row'),
          icon: Icons.payments_outlined,
          label: 'DP',
          value: [
            rupiah(deposit.amount),
            if (Money.compare(deposit.available, deposit.amount) != 0) 'sisa ${rupiah(deposit.available)}',
            if (deposit.number != null) deposit.number!,
          ].join(' · '),
        ),
      if (booking.notes != null) _InfoRow(icon: Icons.edit_note, label: 'Catatan', value: booking.notes!),
      if (booking.invoice != null) _InfoRow(icon: Icons.receipt_long_outlined, label: 'Nota', value: booking.invoice!.number),
      if (booking.cancelReason != null) _InfoRow(icon: Icons.block, label: 'Alasan batal', value: booking.cancelReason!),
    ];

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
        child: SingleChildScrollView(
          key: const Key('booking-detail'),
          padding: const EdgeInsets.fromLTRB(Space.l, 0, Space.l, Space.l),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Flexible(child: Text(booking.number, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
              const SizedBox(width: Space.s),
              BookingStatusChip(booking),
              const Spacer(),
              if (more.isNotEmpty)
                PopupMenuButton<String>(
                  key: const Key('booking-more'),
                  tooltip: 'Lainnya',
                  enabled: !_busy,
                  onSelected: (value) => value == 'cancel' ? _cancel() : _noShow(),
                  itemBuilder: (_) => more,
                ),
            ]),
            const SizedBox(height: Space.xs),
            Text(booking.timeLabel, key: const Key('booking-time'), style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
            Text(bookingDateLabel(booking.start), style: TextStyle(color: mutedText(context))),
            const SizedBox(height: Space.m),
            DecoratedBox(
              decoration: BoxDecoration(border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(Radii.l)),
              child: Column(children: [
                for (final (index, row) in rows.indexed) ...[
                  if (index > 0) const Divider(indent: 48),
                  row,
                ],
              ]),
            ),
            if (_notice != null) ...[
              const SizedBox(height: Space.m),
              Text(_notice!, key: const Key('booking-notice'), style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w600)),
            ],
            if (_error != null) ...[
              const SizedBox(height: Space.m),
              Text(_error!, key: const Key('booking-error'), style: TextStyle(color: dangerText(context), fontWeight: FontWeight.w500)),
            ],
            if (_busy) ...[const SizedBox(height: Space.m), const LinearProgressIndicator()],
            if (primary != null) ...[
              const SizedBox(height: Space.l),
              SizedBox(height: 52, child: primary),
            ],
            if (secondary.isNotEmpty) ...[
              const SizedBox(height: Space.s),
              Wrap(spacing: Space.s, runSpacing: Space.s, children: secondary),
            ],
          ]),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({super.key, required this.icon, required this.label, required this.value, this.trailing});

  final IconData icon;
  final String label;
  final String value;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(Space.m, Space.s, Space.s, Space.s),
        child: Row(children: [
          Icon(icon, size: 22, color: mutedText(context)),
          const SizedBox(width: Space.m),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: TextStyle(fontSize: 12, color: mutedText(context))),
              Text(value, style: const TextStyle(fontWeight: FontWeight.w500, height: 1.3)),
            ]),
          ),
          if (trailing != null) trailing!,
        ]),
      );
}

/// Batalkan booking: alasan wajib. Kembalikan booking terbaru, atau null.
Future<Booking?> showBookingCancelDialog(BuildContext context, Booking booking) => showDialog<Booking>(context: context, builder: (_) => _CancelDialog(booking: booking));

class _CancelDialog extends ConsumerStatefulWidget {
  const _CancelDialog({required this.booking});

  final Booking booking;

  @override
  ConsumerState<_CancelDialog> createState() => _CancelDialogState();
}

class _CancelDialogState extends ConsumerState<_CancelDialog> {
  final _reason = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final reason = _reason.text.trim();
    final api = ref.read(bookingApiProvider);
    if (reason.isEmpty) {
      setState(() => _error = 'Tulis alasan pembatalan.');
      return;
    }
    if (api == null) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final booking = await api.cancel(widget.booking.id, reason);
      if (mounted) {
        Navigator.pop(context, booking);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = bookingFieldErrors(error)['reason'] ?? bookingErrorMessage(error, fallback: 'Booking belum dibatalkan. Coba lagi.');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Batalkan booking?'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${widget.booking.number} · ${widget.booking.unit} · ${widget.booking.name}'),
          const SizedBox(height: Space.m),
          TextField(
            key: const Key('booking-cancel-reason'),
            controller: _reason,
            autofocus: true,
            maxLength: 255,
            minLines: 1,
            maxLines: 3,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: 'Alasan', hintText: 'mis. tamu minta ganti hari', counterText: '', errorText: _error),
            onChanged: (_) => setState(() => _error = null),
          ),
        ]),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Kembali')),
          FilledButton(
            key: const Key('booking-cancel-submit'),
            style: FilledButton.styleFrom(backgroundColor: dangerText(context)),
            onPressed: _busy || _reason.text.trim().isEmpty ? null : _submit,
            child: Text(_busy ? 'Membatalkan…' : 'Batalkan booking'),
          ),
        ],
      );
}

/// Terima DP (Tunai ke laci kasir, atau Transfer ke rekening). Kembalikan
/// (booking terbaru, nominal), atau null bila dibatalkan.
Future<(Booking, String)?> showBookingDepositDialog(BuildContext context, Booking booking) => showDialog<(Booking, String)>(context: context, builder: (_) => _DepositDialog(booking: booking));

class _DepositDialog extends ConsumerStatefulWidget {
  const _DepositDialog({required this.booking});

  final Booking booking;

  @override
  ConsumerState<_DepositDialog> createState() => _DepositDialogState();
}

class _DepositDialogState extends ConsumerState<_DepositDialog> {
  late final _amount = TextEditingController(text: _suggested());
  String _method = 'cash';
  int? _accountId;
  bool _busy = false;
  String? _error;

  /// Isian awal: perkiraan harga − DP yang sudah ada (bila masih ada sisa).
  String _suggested() {
    final estimate = widget.booking.estimate;
    if (estimate == null) {
      return '';
    }
    final rest = Money.sub(estimate, widget.booking.deposit?.amount ?? '0');
    return Money.isPositive(rest) ? rupiahText(rest) : '';
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _submit(List<CashAccount> accounts) async {
    final amount = Money.normalize(rupiahDigits(_amount.text));
    if (!Money.isPositive(amount)) {
      setState(() => _error = 'Isi nominal DP.');
      return;
    }
    final account = _method == 'transfer' ? accounts.where((item) => item.id == _accountId).firstOrNull ?? accounts.firstOrNull : null;
    if (_method == 'transfer' && account == null) {
      setState(() => _error = 'Pilih rekening tujuan transfer.');
      return;
    }
    // DP tunai masuk laci: kasir dibuka dulu (sama dengan bayar tunai).
    if (_method == 'cash') {
      final master = await ref.read(masterDataProvider.future);
      final shift = await ref.read(openShiftProvider.future);
      if ((master?.menus.shift ?? false) && shift == null) {
        if (!mounted) {
          return;
        }
        final opened = await showOpenShiftDialog(context, ref);
        if (!opened || !mounted) {
          return;
        }
      }
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final booking = await ref.read(bookingActionsProvider).receiveDeposit(widget.booking, amount: amount, method: _method, accountId: account?.id);
      if (mounted) {
        Navigator.pop(context, (booking, amount));
      }
    } catch (error) {
      if (mounted) {
        final fields = bookingFieldErrors(error);
        setState(() {
          _busy = false;
          _error = fields['amount'] ?? fields['account_id'] ?? bookingErrorMessage(error, fallback: 'DP belum tersimpan. Coba lagi.');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final master = ref.watch(masterDataProvider).valueOrNull;
    final accounts = master?.transferAccounts ?? const <CashAccount>[];
    _accountId ??= accounts.where((account) => account.id == master?.defaultTransferId).firstOrNull?.id ?? accounts.firstOrNull?.id;
    return AlertDialog(
      title: const Text('Terima DP'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${widget.booking.number} · ${widget.booking.unit} · ${widget.booking.name}', style: TextStyle(color: mutedText(context))),
          const SizedBox(height: Space.m),
          TextField(
            key: const Key('booking-deposit-amount'),
            controller: _amount,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [RupiahInputFormatter()],
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            decoration: const InputDecoration(labelText: 'Nominal', prefixText: 'Rp '),
            onChanged: (_) => setState(() => _error = null),
          ),
          const SizedBox(height: Space.m),
          const Text('Cara terima', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: Space.xs),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'cash', label: Text('Tunai'), icon: Icon(Icons.payments_outlined)),
              ButtonSegment(value: 'transfer', label: Text('Transfer'), icon: Icon(Icons.account_balance_outlined)),
            ],
            selected: {_method},
            showSelectedIcon: false,
            onSelectionChanged: (value) => setState(() {
              _method = value.first;
              _error = null;
            }),
          ),
          if (_method == 'transfer') ...[
            const SizedBox(height: Space.m),
            DropdownButtonFormField<int>(
              key: const Key('booking-deposit-account'),
              value: _accountId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Rekening tujuan'),
              items: [for (final account in accounts) DropdownMenuItem(value: account.id, child: Text(account.name, overflow: TextOverflow.ellipsis))],
              onChanged: (id) => setState(() => _accountId = id),
            ),
          ] else ...[
            const SizedBox(height: Space.s),
            Text('DP tunai masuk ke laci kasir dan dihitung saat tutup kasir.', key: const Key('booking-deposit-cash-note'), style: TextStyle(fontSize: 13, color: mutedText(context))),
          ],
          if (_error != null) ...[
            const SizedBox(height: Space.m),
            Text(_error!, key: const Key('booking-deposit-error'), style: TextStyle(color: dangerText(context), fontWeight: FontWeight.w500)),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Batal')),
        FilledButton(key: const Key('booking-deposit-submit'), onPressed: _busy ? null : () => _submit(accounts), child: Text(_busy ? 'Menyimpan…' : 'Terima DP')),
      ],
    );
  }
}

/// "Bayar di kasir": minta isi keranjang ke server, tanya bila pelanggan di
/// keranjang berbeda, lalu masukkan ke keranjang. Keranjang yang sudah
/// berisi booking lain ditolak (bayar / simpan dulu). True bila
/// keranjang sudah berisi booking ini (layar Booking kembali ke kasir).
/// Galat server dilempar ke pemanggil.
Future<bool> startBookingCheckout(BuildContext context, WidgetRef ref, Booking booking) async {
  final current = ref.read(cartProvider);
  if (current.booking?.id == booking.id) {
    return true;
  }
  // Satu keranjang satu booking (sama dengan Kasir web).
  if (current.booking != null) {
    showMessage(context, 'Keranjang sudah berisi booking ${current.booking!.number}. Bayar atau simpan dulu pesanan itu.', error: true);
    return false;
  }
  final actions = ref.read(bookingActionsProvider);
  final checkout = await actions.checkout(booking);
  if (!context.mounted) {
    return false;
  }
  var takeCustomer = true;
  final cart = ref.read(cartProvider);
  if (checkout.needsCustomerConfirm(cart)) {
    final current = cart.customer!.name;
    final wanted = checkout.customer!.name;
    final answer = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Ganti pelanggan?'),
        content: Text('Pelanggan di keranjang: $current. Pelanggan booking: $wanted. DP booking hanya dipakai bila pelanggannya $wanted.'),
        actions: [
          TextButton(key: const Key('booking-keep-customer'), onPressed: () => Navigator.pop(dialog, false), child: Text('Tetap $current')),
          FilledButton(key: const Key('booking-take-customer'), onPressed: () => Navigator.pop(dialog, true), child: Text('Ganti ke $wanted')),
        ],
      ),
    );
    if (answer == null) {
      return false;
    }
    takeCustomer = answer;
  }
  await actions.applyCheckout(checkout, takeCustomer: takeCustomer);
  return true;
}

// ───────────────────────────────────────────────────────────────── Form

/// Booking baru / ubah booking. [units] = pilihan unit (Daftar meja +
/// unit yang punya booking); [start] / [unit] = isian awal dari Jadwal.
/// Kembalikan booking yang tersimpan, atau null.
Future<Booking?> showBookingForm(
  BuildContext context, {
  Booking? booking,
  required List<String> units,
  required String tableLabel,
  required DateTime date,
  DateTime? now,
  String? unit,
  DateTime? start,
}) =>
    showModalBottomSheet<Booking>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheet) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
        child: FractionallySizedBox(
          heightFactor: 0.94,
          child: BookingForm(booking: booking, units: units, tableLabel: tableLabel, date: date, now: now, unit: unit, start: start),
        ),
      ),
    );

/// Pilihan lama booking dalam jam (24 = 1 hari); null = "Atur jam selesai".
const bookingDurations = [1, 2, 3, 24];

/// "1 jam", "1 hari".
String bookingDurationLabel(int hours) => hours % 24 == 0 ? '${hours ~/ 24} hari' : '$hours jam';

class BookingForm extends ConsumerStatefulWidget {
  const BookingForm({super.key, this.booking, required this.units, required this.tableLabel, required this.date, this.now, this.unit, this.start});

  final Booking? booking;
  final List<String> units;
  final String tableLabel;
  final DateTime date;
  final DateTime? now;
  final String? unit;
  final DateTime? start;

  @override
  ConsumerState<BookingForm> createState() => _BookingFormState();
}

class _BookingFormState extends ConsumerState<BookingForm> {
  late final TextEditingController _unit;
  late DateTime _start;
  int? _hours;
  late DateTime _end;
  Customer? _customer;
  late final TextEditingController _guestName;
  late final TextEditingController _guestPhone;
  late final TextEditingController _guests;
  BookingService? _service;
  late final TextEditingController _quantity;
  late final TextEditingController _notes;
  Map<String, String> _errors = const {};
  String? _error;
  bool _saving = false;

  bool get _editing => widget.booking != null;

  @override
  void initState() {
    super.initState();
    final booking = widget.booking;
    _unit = TextEditingController(text: booking?.unit ?? widget.unit ?? '');
    _start = booking?.start ?? widget.start ?? _defaultStart();
    final minutes = booking == null ? 60 : booking.end.difference(booking.start).inMinutes;
    _hours = bookingDurations.contains(minutes ~/ 60) && minutes % 60 == 0 ? minutes ~/ 60 : null;
    _end = booking?.end ?? _start.add(const Duration(hours: 1));
    if (booking?.customerId != null) {
      _customer = Customer(id: booking!.customerId, name: booking.name, phone: booking.phone);
    }
    _guestName = TextEditingController(text: booking != null && booking.customerId == null ? booking.name : '');
    _guestPhone = TextEditingController(text: booking != null && booking.customerId == null ? booking.phone ?? '' : '');
    _guests = TextEditingController(text: booking?.guests?.toString() ?? '');
    _service = booking?.service;
    _quantity = TextEditingController(text: booking?.quantity == null ? '' : _quantityText(booking!.quantity!));
    _notes = TextEditingController(text: booking?.notes ?? '');
  }

  /// Hari ini: jam bulat berikutnya; tanggal lain: 10.00.
  DateTime _defaultStart() {
    final date = widget.date;
    final now = widget.now ?? DateTime.now();
    if (date.year == now.year && date.month == now.month && date.day == now.day && now.hour < 23) {
      return DateTime(date.year, date.month, date.day, now.hour + 1);
    }
    return DateTime(date.year, date.month, date.day, 10);
  }

  @override
  void dispose() {
    _unit.dispose();
    _guestName.dispose();
    _guestPhone.dispose();
    _guests.dispose();
    _quantity.dispose();
    _notes.dispose();
    super.dispose();
  }

  DateTime get _finish => _hours == null ? _end : _start.add(Duration(hours: _hours!));

  /// Isian jumlah tanpa titik ribuan ("1,5"), sama dengan ubah baris kasir.
  static String _quantityText(String value) => qty(value).replaceAll('.', '');

  /// Layanan per jam / hari / malam: jumlah = lama booking (tetap bisa diubah).
  void _syncHours() {
    final service = _service;
    final quantity = service == null ? null : bookingServiceQuantity(service.unit, _start, _finish);
    if (quantity != null && Money.isPositive(quantity)) {
      _quantity.text = _quantityText(quantity);
    }
  }

  void _clearError(String key) {
    if (_errors.containsKey(key) || _error != null) {
      _errors = {..._errors}..remove(key);
      _error = null;
    }
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(context: context, initialDate: _start, firstDate: DateTime(_start.year - 1), lastDate: DateTime(_start.year + 2, 12, 31));
    if (picked == null) {
      return;
    }
    setState(() {
      final length = _end.difference(_start);
      _start = DateTime(picked.year, picked.month, picked.day, _start.hour, _start.minute);
      _end = _start.add(length);
      _clearError('starts_at');
      _syncHours();
    });
  }

  Future<TimeOfDay?> _askTime(TimeOfDay initial) => showTimePicker(
        context: context,
        initialTime: initial,
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true), child: child!),
      );

  Future<void> _pickStart() async {
    final picked = await _askTime(TimeOfDay.fromDateTime(_start));
    if (picked == null) {
      return;
    }
    setState(() {
      final length = _end.difference(_start);
      _start = DateTime(_start.year, _start.month, _start.day, picked.hour, picked.minute);
      _end = _start.add(length);
      _clearError('starts_at');
      _syncHours();
    });
  }

  Future<void> _pickEndDate() async {
    final picked = await showDatePicker(context: context, initialDate: _end.isBefore(_start) ? _start : _end, firstDate: DateTime(_start.year, _start.month, _start.day), lastDate: DateTime(_start.year + 2, 12, 31));
    if (picked == null) {
      return;
    }
    setState(() {
      _end = DateTime(picked.year, picked.month, picked.day, _end.hour, _end.minute);
      _clearError('ends_at');
      _syncHours();
    });
  }

  Future<void> _pickEndTime() async {
    final picked = await _askTime(TimeOfDay.fromDateTime(_end));
    if (picked == null) {
      return;
    }
    setState(() {
      var end = DateTime(_end.year, _end.month, _end.day, picked.hour, picked.minute);
      // Jam selesai lebih awal di hari yang sama = lewat tengah malam (besok).
      if (!end.isAfter(_start) && end.year == _start.year && end.month == _start.month && end.day == _start.day) {
        end = end.add(const Duration(days: 1));
      }
      _end = end;
      _clearError('ends_at');
      _syncHours();
    });
  }

  Future<void> _pickCustomer() async {
    final picked = await pickCustomer(context, ref);
    if (picked == null || !mounted) {
      return;
    }
    setState(() {
      _clearError('guest_name');
      if (picked.isWalkIn) {
        _customer = null;
      } else if (picked.id == null) {
        // Pelanggan baru yang belum terkirim: dipakai sebagai nama tamu.
        _customer = null;
        _guestName.text = picked.name;
        _guestPhone.text = picked.phone ?? '';
      } else {
        _customer = picked;
      }
    });
  }

  Future<void> _pickService() async {
    final picked = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => FractionallySizedBox(heightFactor: 0.8, child: _ServicePicker(selected: _service?.id)),
    );
    if (picked == null || !mounted) {
      return;
    }
    setState(() {
      _clearError('product_service_id');
      if (picked is Product) {
        _service = BookingService(id: picked.id, name: picked.name, unit: picked.unit, price: picked.price);
        _quantity.text = '1';
        _syncHours();
      } else {
        _service = null;
        _quantity.text = '';
      }
    });
  }

  Future<void> _save() async {
    final api = ref.read(bookingApiProvider);
    if (api == null || _saving) {
      return;
    }
    final errors = <String, String>{};
    final unit = _unit.text.trim();
    final end = _finish;
    if (unit.isEmpty) {
      errors['unit'] = 'Isi nama ${widget.tableLabel.toLowerCase()}.';
    }
    if (!end.isAfter(_start)) {
      errors['ends_at'] = 'Jam selesai harus setelah jam mulai.';
    }
    if (_customer == null && _guestName.text.trim().isEmpty) {
      errors['guest_name'] = 'Isi nama tamu, atau pilih pelanggan.';
    }
    final guestsText = _guests.text.trim();
    final guests = guestsText.isEmpty ? null : int.tryParse(guestsText);
    if (guestsText.isNotEmpty && (guests == null || guests < 1)) {
      errors['guests'] = 'Isi jumlah orang dengan angka.';
    }
    String? quantity;
    if (_service != null) {
      quantity = parseQuantityInput(_quantity.text);
      if (quantity == null || !Money.isPositive(quantity)) {
        errors['quantity'] = 'Jumlah harus lebih dari nol.';
      }
    }
    if (errors.isNotEmpty) {
      setState(() {
        _errors = errors;
        _error = null;
      });
      return;
    }
    final input = BookingInput(
      unit: unit,
      start: _start,
      end: end,
      customerId: _customer?.id,
      guestName: _guestName.text,
      guestPhone: _guestPhone.text,
      guests: guests,
      serviceId: _service?.id,
      quantity: quantity,
      notes: _notes.text,
    );
    setState(() {
      _saving = true;
      _errors = const {};
      _error = null;
    });
    try {
      final saved = _editing ? await api.update(widget.booking!.id, input) : await api.create(input);
      if (mounted) {
        Navigator.pop(context, saved);
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      final fields = bookingFieldErrors(error);
      const inline = {'unit', 'starts_at', 'ends_at', 'guest_name', 'guest_phone', 'guests', 'product_service_id', 'quantity', 'notes', 'customer_id'};
      final rest = [for (final entry in fields.entries) if (!inline.contains(entry.key)) entry.value];
      setState(() {
        _saving = false;
        _errors = fields;
        _error = fields.isEmpty ? bookingErrorMessage(error, fallback: 'Booking belum tersimpan. Coba lagi.') : (rest.isEmpty ? null : rest.join(' '));
      });
    }
  }

  Widget _picker({required Key key, required String label, required String value, required IconData icon, required VoidCallback onTap, String? errorText, String? helper}) => InkWell(
        key: key,
        borderRadius: BorderRadius.circular(Radii.m),
        onTap: () {
          FocusScope.of(context).unfocus();
          onTap();
        },
        child: InputDecorator(
          decoration: InputDecoration(labelText: label, prefixIcon: Icon(icon), errorText: errorText, helperText: helper, helperMaxLines: 2, errorMaxLines: 3),
          child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      );

  Widget _section(String title) => Padding(
        padding: const EdgeInsets.only(top: Space.l, bottom: Space.s),
        child: Text(title, style: Theme.of(context).textTheme.titleSmall),
      );

  @override
  Widget build(BuildContext context) {
    final label = widget.tableLabel;
    final word = label.toLowerCase();
    final finish = _finish;
    final sameDay = finish.year == _start.year && finish.month == _start.month && finish.day == _start.day;
    final timeError = _errors['starts_at'] ?? _errors['ends_at'];
    final service = _service;
    final quantity = parseQuantityInput(_quantity.text);
    final estimate = service == null || quantity == null ? null : Money.mul(service.price, quantity);
    final scheme = Theme.of(context).colorScheme;

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(Space.l, 0, Space.s, Space.s),
        child: Row(children: [
          Expanded(child: Text(_editing ? 'Ubah booking ${widget.booking!.number}' : 'Booking baru', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700))),
          IconButton(tooltip: 'Tutup', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
        ]),
      ),
      Expanded(
        child: ListView(
          key: const Key('booking-form'),
          padding: const EdgeInsets.fromLTRB(Space.l, 0, Space.l, Space.l),
          children: [
            // Unit: pilih dari daftar, atau ketik nama lain.
            TextField(
              key: const Key('booking-unit'),
              controller: _unit,
              maxLength: 40,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: label,
                hintText: 'mis. $label 1',
                prefixIcon: const Icon(Icons.place_outlined),
                counterText: '',
                errorText: _errors['unit'],
                helperText: widget.units.isEmpty ? 'Ketik nama $word. Daftar $word bisa diisi di web: Pengaturan Kasir.' : null,
                helperMaxLines: 2,
              ),
              onChanged: (_) => setState(() => _clearError('unit')),
            ),
            if (widget.units.isNotEmpty) ...[
              const SizedBox(height: Space.s),
              Wrap(spacing: Space.s, runSpacing: Space.s, children: [
                for (final unit in widget.units)
                  ChoiceChip(
                    key: Key('booking-unit-$unit'),
                    label: Text(unit),
                    selected: _unit.text.trim() == unit,
                    showCheckmark: false,
                    onSelected: (_) => setState(() {
                      _unit.text = unit;
                      _clearError('unit');
                    }),
                  ),
              ]),
            ],
            _section('Waktu'),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(flex: 3, child: _picker(key: const Key('booking-date'), label: 'Tanggal', value: bookingDateLabel(_start), icon: Icons.event_outlined, onTap: _pickDate)),
              const SizedBox(width: Space.s),
              Expanded(flex: 2, child: _picker(key: const Key('booking-start'), label: 'Jam mulai', value: bookingClock(_start), icon: Icons.schedule, onTap: _pickStart)),
            ]),
            const SizedBox(height: Space.m),
            Text('Lama', style: TextStyle(fontSize: 13, color: mutedText(context))),
            const SizedBox(height: Space.xs),
            Wrap(spacing: Space.s, runSpacing: Space.s, children: [
              for (final hours in bookingDurations)
                ChoiceChip(
                  key: Key('booking-hours-$hours'),
                  label: Text(bookingDurationLabel(hours)),
                  selected: _hours == hours,
                  showCheckmark: false,
                  onSelected: (_) => setState(() {
                    _hours = hours;
                    _end = _start.add(Duration(hours: hours));
                    _clearError('ends_at');
                    _syncHours();
                  }),
                ),
              ChoiceChip(
                key: const Key('booking-hours-other'),
                label: const Text('Atur jam selesai'),
                selected: _hours == null,
                showCheckmark: false,
                onSelected: (_) => setState(() {
                  _end = _finish;
                  _hours = null;
                }),
              ),
            ]),
            if (_hours == null) ...[
              const SizedBox(height: Space.m),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(flex: 3, child: _picker(key: const Key('booking-end-date'), label: 'Tanggal selesai', value: bookingDateLabel(_end), icon: Icons.event_outlined, onTap: _pickEndDate)),
                const SizedBox(width: Space.s),
                Expanded(flex: 2, child: _picker(key: const Key('booking-end'), label: 'Jam selesai', value: bookingClock(_end), icon: Icons.schedule, onTap: _pickEndTime)),
              ]),
            ],
            const SizedBox(height: Space.s),
            Text(
              sameDay ? 'Selesai ${bookingClock(finish)}' : 'Selesai ${bookingDateLabel(finish)} ${bookingClock(finish)}',
              key: const Key('booking-finish'),
              style: TextStyle(fontSize: 13, color: mutedText(context)),
            ),
            if (timeError != null) ...[
              const SizedBox(height: Space.s),
              Row(key: const Key('booking-time-error'), crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.error_outline, size: 18, color: dangerText(context)),
                const SizedBox(width: Space.s),
                Expanded(child: Text(timeError, style: TextStyle(color: dangerText(context), fontWeight: FontWeight.w500))),
              ]),
            ],
            _section('Pemesan'),
            _picker(
              key: const Key('booking-customer'),
              label: 'Pelanggan',
              value: _customer?.name ?? 'Cari pelanggan (opsional)',
              icon: Icons.person_search_outlined,
              onTap: _pickCustomer,
              errorText: _errors['customer_id'],
            ),
            if (_customer != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('booking-customer-clear'),
                  onPressed: () => setState(() => _customer = null),
                  icon: const Icon(Icons.close, size: 18),
                  label: const Text('Bukan pelanggan, isi nama tamu'),
                ),
              )
            else ...[
              const SizedBox(height: Space.m),
              TextField(
                key: const Key('booking-guest-name'),
                controller: _guestName,
                maxLength: 120,
                textCapitalization: TextCapitalization.words,
                decoration: InputDecoration(labelText: 'Nama tamu', prefixIcon: const Icon(Icons.badge_outlined), counterText: '', errorText: _errors['guest_name']),
                onChanged: (_) => setState(() => _clearError('guest_name')),
              ),
              const SizedBox(height: Space.m),
              TextField(
                key: const Key('booking-guest-phone'),
                controller: _guestPhone,
                maxLength: 30,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(labelText: 'No. HP (opsional)', prefixIcon: const Icon(Icons.phone_outlined), counterText: '', errorText: _errors['guest_phone']),
              ),
            ],
            const SizedBox(height: Space.m),
            TextField(
              key: const Key('booking-guests'),
              controller: _guests,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(labelText: 'Jumlah orang (opsional)', prefixIcon: const Icon(Icons.groups_outlined), errorText: _errors['guests']),
              onChanged: (_) => setState(() => _clearError('guests')),
            ),
            _section('Layanan'),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                flex: 3,
                child: _picker(
                  key: const Key('booking-service'),
                  label: 'Layanan (opsional)',
                  value: service?.name ?? 'Pilih dari katalog',
                  icon: Icons.room_service_outlined,
                  onTap: _pickService,
                  errorText: _errors['product_service_id'],
                ),
              ),
              if (service != null) ...[
                const SizedBox(width: Space.s),
                Expanded(
                  flex: 2,
                  child: TextField(
                    key: const Key('booking-quantity'),
                    controller: _quantity,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                    decoration: InputDecoration(labelText: 'Jumlah', suffixText: service.unit, errorText: _errors['quantity'], errorMaxLines: 2),
                    onChanged: (_) => setState(() => _clearError('quantity')),
                  ),
                ),
              ],
            ]),
            if (service != null) ...[
              const SizedBox(height: Space.xs),
              Text(
                [
                  '${rupiah(service.price)}${service.unit == null ? '' : ' / ${service.unit}'}',
                  if (estimate != null) 'perkiraan ${rupiah(estimate)}',
                  if (isHourUnit(service.unit) || isDayUnit(service.unit)) 'jumlah mengikuti lama booking',
                ].join(' · '),
                key: const Key('booking-estimate'),
                style: TextStyle(fontSize: 13, color: mutedText(context)),
              ),
            ],
            const SizedBox(height: Space.l),
            TextField(
              key: const Key('booking-notes'),
              controller: _notes,
              minLines: 2,
              maxLines: 4,
              maxLength: 1000,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(labelText: 'Catatan (opsional)', counterText: '', errorText: _errors['notes']),
            ),
            if (_error != null) ...[
              const SizedBox(height: Space.m),
              Text(_error!, key: const Key('booking-form-error'), style: TextStyle(color: dangerText(context), fontWeight: FontWeight.w500)),
            ],
          ],
        ),
      ),
      DecoratedBox(
        decoration: BoxDecoration(color: scheme.surface, border: Border(top: BorderSide(color: scheme.outlineVariant))),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Space.l, Space.m, Space.l, Space.m),
            child: FilledButton(
              key: const Key('booking-save'),
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : Text(_editing ? 'Simpan perubahan' : 'Simpan booking'),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// Pilih layanan dari katalog HP (bukan bahan baku); jasa didahulukan.
/// Mengembalikan [Product], atau `false` untuk "Tanpa layanan".
class _ServicePicker extends ConsumerStatefulWidget {
  const _ServicePicker({this.selected});

  final int? selected;

  @override
  ConsumerState<_ServicePicker> createState() => _ServicePickerState();
}

class _ServicePickerState extends ConsumerState<_ServicePicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final products = ref.watch(productSearchProvider(_query));
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(Space.l, 0, Space.l, Space.s),
        child: TextField(
          key: const Key('booking-service-search'),
          autofocus: false,
          decoration: const InputDecoration(hintText: 'Cari layanan atau barang', prefixIcon: Icon(Icons.search), isDense: true),
          onChanged: (value) => setState(() => _query = value),
        ),
      ),
      if (widget.selected != null)
        ListTile(key: const Key('booking-service-none'), leading: const Icon(Icons.remove_circle_outline), title: const Text('Tanpa layanan'), onTap: () => Navigator.pop(context, false)),
      const Divider(height: 1),
      Expanded(
        child: products.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => Center(child: Text(plainError(error, fallback: 'Katalog belum bisa dibuka. Coba lagi.'))),
          data: (items) {
            int rank(Product product) => product.type == 'service' || product.kind == 'service' ? 0 : 1;
            final list = [for (final product in items) if (!product.isRawMaterial && product.isActive) product]
              ..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : a.name.toLowerCase().compareTo(b.name.toLowerCase()));
            if (list.isEmpty) {
              return const EmptyState(icon: Icons.search_off, title: 'Layanan tidak ditemukan', message: 'Tambahkan jasa di web: Barang & Gudang › Katalog.');
            }
            return ListView.builder(
              itemCount: list.length,
              itemBuilder: (context, index) {
                final product = list[index];
                final selected = product.id == widget.selected;
                return ListTile(
                  key: Key('booking-service-${product.id}'),
                  selected: selected,
                  title: Text(product.name, style: TextStyle(fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
                  subtitle: Text([if (product.kindLabel != null) product.kindLabel!, '${rupiah(product.price)} / ${product.unit}'].join(' · ')),
                  trailing: selected ? Icon(Icons.check, color: Theme.of(context).colorScheme.primary) : null,
                  onTap: () => Navigator.pop(context, product),
                );
              },
            );
          },
        ),
      ),
    ]);
  }
}
