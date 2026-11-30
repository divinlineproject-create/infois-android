import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../data/api_client.dart';
import '../../data/booking_api.dart';
import '../../domain/booking.dart';
import '../../domain/models.dart' show LockedFeature;
import '../../state/booking_state.dart';
import '../../state/workspace.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'booking_sheets.dart';

/// Tombol Booking di bilah alat kasir: tampil bila `booking.enabled`,
/// bergembok bila dikunci paket (diketuk menampilkan pesannya), tidak tampil
/// bila server tidak mengirim akses booking atau pengguna tidak berhak.
class BookingButton extends ConsumerWidget {
  const BookingButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final master = ref.watch(masterDataProvider).valueOrNull;
    final access = master?.booking;
    final label = master?.tenant.posTableLabel ?? 'Meja';
    if (access == null) {
      return const SizedBox.shrink();
    }
    if (access.locked) {
      final muted = mutedText(context);
      return IconButton(
        key: const Key('booking-locked'),
        tooltip: 'Booking $label tidak tersedia pada paket ini',
        onPressed: () => showLockedFeature(context, LockedFeature(label: 'Booking $label', message: access.lockedMessage!)),
        icon: Badge(
          backgroundColor: Colors.transparent,
          offset: const Offset(6, -6),
          label: Icon(Icons.lock, size: 12, color: muted),
          child: Icon(Icons.calendar_month_outlined, color: muted),
        ),
      );
    }
    if (!access.enabled) {
      return const SizedBox.shrink();
    }
    return IconButton(
      key: const Key('booking-button'),
      tooltip: 'Booking $label',
      onPressed: () => context.push('/booking'),
      icon: const Icon(Icons.calendar_month_outlined),
    );
  }
}

DateTime _dateOnly(DateTime value) => DateTime(value.year, value.month, value.day);

bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

/// Layar Booking {Sebutan}: strip tanggal, ringkasan, Jadwal (timeline unit ×
/// jam) atau Daftar (kartu). Selalu online: jadwal dari server.
class BookingScreen extends ConsumerStatefulWidget {
  const BookingScreen({super.key, this.initialDate});

  final DateTime? initialDate;

  @override
  ConsumerState<BookingScreen> createState() => _BookingScreenState();
}

class _BookingScreenState extends ConsumerState<BookingScreen> {
  late DateTime _date = _dateOnly(widget.initialDate ?? DateTime.now());
  BookingDay? _day;
  Object? _error;
  bool _loading = false;
  int _request = 0;

  /// null = bawaan (tablet Jadwal, HP Daftar).
  bool? _schedule;
  bool _showCancelled = false;

  /// Jam server − jam HP (garis "sekarang" memakai jam usaha).
  Duration _clockOffset = Duration.zero;
  Timer? _ticker;
  int? _busyId;

  DateTime get _now => DateTime.now().add(_clockOffset);

  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && (_day?.isToday ?? false)) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    final api = ref.read(bookingApiProvider);
    final request = ++_request;
    final date = _date;
    setState(() {
      _loading = true;
      if (!quiet) {
        _error = null;
      }
    });
    try {
      if (api == null) {
        throw const ApiException('Data kasir belum siap. Tunggu sinkron selesai.');
      }
      final day = await api.day(date);
      if (!mounted || request != _request) {
        return;
      }
      setState(() {
        _day = day;
        _error = null;
        _clockOffset = day.now.difference(DateTime.now());
      });
    } catch (error) {
      if (mounted && request == _request) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted && request == _request) {
        setState(() => _loading = false);
      }
    }
  }

  void _select(DateTime date) {
    final next = _dateOnly(date);
    if (next == _date && _day != null) {
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _date = next;
      _day = null;
    });
    _load();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime(_date.year - 2), lastDate: DateTime(_date.year + 2, 12, 31));
    if (picked != null) {
      _select(picked);
    }
  }

  BookingAccess get _access {
    final stored = ref.read(masterDataProvider).valueOrNull?.booking ?? const BookingAccess(enabled: true);
    return stored.withPermissions(_day?.access);
  }

  String get _label => _day?.label ?? ref.read(masterDataProvider).valueOrNull?.tenant.posTableLabel ?? 'Meja';

  Future<void> _create({String? unit, DateTime? start}) async {
    final saved = await showBookingForm(context, units: _day?.units ?? const [], tableLabel: _label, date: _date, now: _now, unit: unit, start: start);
    if (saved != null && mounted) {
      showMessage(context, 'Booking ${saved.number} tersimpan.');
      _afterSave(saved);
    }
  }

  void _afterSave(Booking saved) {
    if (_sameDay(saved.start, _date) || saved.overlaps(_date, _date.add(const Duration(days: 1)))) {
      _load(quiet: true);
    } else {
      _select(saved.start);
    }
  }

  Future<void> _edit(Booking booking) async {
    final saved = await showBookingForm(context, booking: booking, units: _day?.units ?? const [], tableLabel: _label, date: _date, now: _now);
    if (saved != null && mounted) {
      showMessage(context, 'Perubahan ${saved.number} tersimpan.');
      _afterSave(saved);
    }
  }

  Future<void> _open(Booking booking) async {
    final result = await showBookingDetail(context, booking: booking, access: _access, tableLabel: _label, onChanged: () => _load(quiet: true));
    if (result == null || !mounted) {
      return;
    }
    switch (result.$1) {
      case BookingSheetAction.edit:
        await _edit(result.$2);
      case BookingSheetAction.checkout:
        await _checkout(result.$2);
    }
  }

  /// Bayar di kasir: barang booking masuk keranjang, lalu kembali ke kasir.
  Future<void> _checkout(Booking booking) async {
    setState(() => _busyId = booking.id);
    try {
      final ok = await startBookingCheckout(context, ref, booking);
      // Kembali ke kasir. Tanpa snackbar: menutupi bilah keranjang (HP) yang
      // sudah menampilkan "Booking BK-… · unit".
      if (ok && mounted) {
        context.pop();
      }
    } catch (error) {
      if (mounted) {
        showMessage(context, bookingErrorMessage(error, fallback: 'Booking belum bisa dibayar. Coba lagi.'), error: true);
      }
    } finally {
      if (mounted) {
        setState(() => _busyId = null);
      }
    }
  }

  Future<void> _checkIn(Booking booking) async {
    final api = ref.read(bookingApiProvider);
    if (api == null) {
      return;
    }
    HapticFeedback.selectionClick();
    setState(() => _busyId = booking.id);
    try {
      await api.checkIn(booking.id);
      if (mounted) {
        showMessage(context, '${booking.name} sudah datang · ${booking.unit}.');
        await _load(quiet: true);
      }
    } catch (error) {
      if (mounted) {
        showMessage(context, bookingErrorMessage(error, fallback: 'Belum tersimpan. Coba lagi.'), error: true);
      }
    } finally {
      if (mounted) {
        setState(() => _busyId = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(masterDataProvider);
    final access = _access;
    final label = _label;
    final day = _day;
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final schedule = _schedule ?? wide;
    final now = _now;
    final today = day?.today ?? _dateOnly(now);
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Booking $label', key: const Key('booking-title'), overflow: TextOverflow.ellipsis),
          Text(bookingDayTitle(_date, today), key: const Key('booking-subtitle'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w400, color: mutedText(context))),
        ]),
        actions: [
          IconButton(
            key: const Key('booking-refresh'),
            tooltip: 'Muat ulang',
            onPressed: _loading ? null : () => _load(quiet: true),
            icon: _loading ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh),
          ),
          if (access.canCreate)
            Padding(
              padding: const EdgeInsets.only(right: Space.m),
              child: FilledButton.icon(
                key: const Key('booking-new'),
                onPressed: () => _create(),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 40), padding: const EdgeInsets.symmetric(horizontal: Space.m), visualDensity: VisualDensity.compact),
                icon: const Icon(Icons.add, size: 20),
                label: const Text('Booking'),
              ),
            ),
        ],
      ),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _DateStrip(selected: _date, today: today, onSelected: _select, onPick: _pickDate),
        const Divider(),
        if (day != null || _loading) _toolbar(day, schedule: schedule, now: now),
        if (_error != null && day != null) _RefreshProblem(message: bookingErrorMessage(_error!), onRetry: () => _load(quiet: true)),
        Expanded(child: _content(day, access, label, schedule: schedule, now: now)),
      ]),
    );
  }

  Widget _toolbar(BookingDay? day, {required bool schedule, required DateTime now}) {
    final summary = day == null ? null : BookingSummary.of(day, now: now);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.l, Space.s, Space.s, Space.xs),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (summary != null) _SummaryRow(summary: summary),
        const SizedBox(height: Space.s),
        Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: Space.m, runSpacing: Space.xs, children: [
          SegmentedButton<bool>(
            key: const Key('booking-view'),
            segments: const [
              ButtonSegment(value: true, label: Text('Jadwal'), icon: Icon(Icons.view_timeline_outlined)),
              ButtonSegment(value: false, label: Text('Daftar'), icon: Icon(Icons.view_agenda_outlined)),
            ],
            selected: {schedule},
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            onSelectionChanged: (value) => setState(() => _schedule = value.first),
          ),
          // Batal + tidak datang disembunyikan bawaan; sakelar hanya bila ada.
          if ((summary?.cancelled ?? 0) > 0)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Text('Yang batal (${summary!.cancelled})', key: const Key('booking-cancelled-label'), style: TextStyle(fontSize: 13.5, color: mutedText(context))),
              Switch(key: const Key('booking-show-cancelled'), value: _showCancelled, onChanged: (value) => setState(() => _showCancelled = value)),
            ]),
        ]),
      ]),
    );
  }

  Widget _content(BookingDay? day, BookingAccess access, String label, {required bool schedule, required DateTime now}) {
    if (day == null) {
      final error = _error;
      if (error == null) {
        return const Center(child: CircularProgressIndicator());
      }
      final offline = error is ApiException && error.offline;
      return EmptyState(
        key: const Key('booking-offline'),
        icon: offline ? Icons.cloud_off_outlined : Icons.error_outline,
        title: offline ? 'Booking butuh internet' : 'Jadwal belum bisa dibuka',
        message: offline ? 'Jadwal booking tersimpan di server. Sambungkan internet lalu coba lagi.' : bookingErrorMessage(error),
        action: OutlinedButton.icon(key: const Key('booking-retry'), onPressed: _load, icon: const Icon(Icons.refresh), label: const Text('Coba lagi')),
      );
    }
    final bookings = _showCancelled ? day.bookings : [for (final booking in day.bookings) if (!booking.isCancelled) booking];
    final hiddenCancelled = day.bookings.length - bookings.length;
    final word = label.toLowerCase();
    Widget empty() => EmptyState(
          key: const Key('booking-empty'),
          icon: Icons.event_available_outlined,
          title: 'Belum ada booking di tanggal ini',
          message: hiddenCancelled > 0
              ? 'Ada $hiddenCancelled booking batal. Nyalakan "Yang batal" untuk melihatnya.'
              : (day.units.isEmpty ? 'Daftar $word masih kosong. Isi di web: Pengaturan Kasir, atau ketik nama $word langsung di form booking.' : null),
          action: access.canCreate ? FilledButton.icon(key: const Key('booking-empty-new'), onPressed: () => _create(), icon: const Icon(Icons.add), label: const Text('Booking baru')) : null,
        );
    if (schedule) {
      if (day.units.isEmpty && bookings.isEmpty) {
        return empty();
      }
      return BookingTimeline(
        key: ValueKey('timeline-${day.date}'),
        units: day.units,
        bookings: bookings,
        date: day.date,
        now: day.isToday ? now : null,
        tableLabel: label,
        onOpen: _open,
        onCreate: access.canCreate ? (unit, start) => _create(unit: unit, start: start) : null,
      );
    }
    if (bookings.isEmpty) {
      return empty();
    }
    // Tarik ke bawah untuk memuat ulang.
    return RefreshIndicator(
      onRefresh: () => _load(quiet: true),
      child: ListView.separated(
        key: const Key('booking-list'),
        padding: const EdgeInsets.fromLTRB(Space.l, Space.s, Space.l, Space.xl),
        itemCount: bookings.length,
        separatorBuilder: (_, __) => const SizedBox(height: Space.s),
        itemBuilder: (context, index) {
          final booking = bookings[index];
          return BookingCard(
            booking: booking,
            date: day.date,
            busy: _busyId == booking.id,
            onTap: () => _open(booking),
            onCheckIn: booking.status == BookingStatus.booked && booking.can.checkIn ? () => _checkIn(booking) : null,
            onCheckout: booking.status == BookingStatus.checkedIn && booking.can.checkout && access.canCheckout ? () => _checkout(booking) : null,
          );
        },
      ),
    );
  }
}

/// Muat ulang gagal, data lama tetap tampil.
class _RefreshProblem extends StatelessWidget {
  const _RefreshProblem({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Material(
        key: const Key('booking-refresh-problem'),
        color: warningText(context).withValues(alpha: 0.1),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Space.l, Space.xs, Space.s, Space.xs),
          child: Row(children: [
            Icon(Icons.cloud_off_outlined, size: 18, color: warningText(context)),
            const SizedBox(width: Space.s),
            Expanded(child: Text(message, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13))),
            TextButton(onPressed: onRetry, child: const Text('Coba lagi')),
          ]),
        ),
      );
}

/// Strip tanggal: minggu (Sen–Min) berisi tanggal terpilih, panah pindah
/// minggu, "Hari ini", dan pemilih tanggal.
class _DateStrip extends StatelessWidget {
  const _DateStrip({required this.selected, required this.today, required this.onSelected, required this.onPick});

  final DateTime selected;
  final DateTime today;
  final ValueChanged<DateTime> onSelected;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final start = selected.subtract(Duration(days: selected.weekday - 1));
    final days = [for (var i = 0; i < 7; i++) DateTime(start.year, start.month, start.day + i)];
    final end = days.last;
    // Tahun hanya bila bukan tahun ini (strip tetap muat di HP).
    final endFormat = DateFormat(end.year == today.year ? 'd MMM' : 'd MMM yyyy', 'id_ID');
    final range = start.month == end.month ? '${start.day}–${endFormat.format(end)}' : '${DateFormat('d MMM', 'id_ID').format(start)} – ${endFormat.format(end)}';
    final showToday = !_sameDay(selected, today);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.s, Space.xs, Space.s, Space.s),
      child: Column(children: [
        Row(children: [
          IconButton(key: const Key('booking-prev-week'), tooltip: 'Minggu sebelumnya', onPressed: () => onSelected(selected.subtract(const Duration(days: 7))), icon: const Icon(Icons.chevron_left)),
          Expanded(child: Text(range, textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleSmall)),
          IconButton(key: const Key('booking-next-week'), tooltip: 'Minggu berikutnya', onPressed: () => onSelected(selected.add(const Duration(days: 7))), icon: const Icon(Icons.chevron_right)),
          if (showToday) TextButton(key: const Key('booking-today'), onPressed: () => onSelected(today), child: const Text('Hari ini')),
          IconButton(key: const Key('booking-pick-date'), tooltip: 'Pilih tanggal', onPressed: onPick, icon: const Icon(Icons.edit_calendar_outlined)),
        ]),
        Row(children: [
          for (final day in days)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: _DayCell(day: day, selected: _sameDay(day, selected), today: _sameDay(day, today), onTap: () => onSelected(day)),
              ),
            ),
        ]),
      ]),
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({required this.day, required this.selected, required this.today, required this.onTap});

  final DateTime day;
  final bool selected;
  final bool today;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = selected ? scheme.onPrimary : (today ? scheme.primary : scheme.onSurface);
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? scheme.primary : Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.m)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('booking-day-${DateFormat('yyyy-MM-dd').format(day)}'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.s),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(DateFormat('EEE', 'id_ID').format(day), style: TextStyle(fontSize: 12, fontWeight: today ? FontWeight.w700 : FontWeight.w500, color: selected ? foreground : (today ? scheme.primary : mutedText(context)))),
              ),
              const SizedBox(height: 2),
              Text('${day.day}', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: foreground)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Ringkasan kecil: Dipesan n · Sedang dipakai n · Kosong sekarang n/N.
class _SummaryRow extends StatelessWidget {
  const _SummaryRow({required this.summary});

  final BookingSummary summary;

  @override
  Widget build(BuildContext context) {
    Widget item(Color color, String label, String value, Key key) => Row(key: key, mainAxisSize: MainAxisSize.min, children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(fontSize: 13.5, color: mutedText(context))),
          const SizedBox(width: 4),
          Text(value, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
        ]);
    return Wrap(spacing: Space.l, runSpacing: Space.xs, children: [
      item(BookingColors.strong(context, BookingStatus.booked), 'Dipesan', '${summary.booked}', const Key('booking-summary-booked')),
      item(BookingColors.strong(context, BookingStatus.checkedIn), 'Sedang dipakai', '${summary.checkedIn}', const Key('booking-summary-in-use')),
      if (summary.freeNow != null && summary.unitCount > 0) item(BookingColors.free(context), 'Kosong sekarang', '${summary.freeNow}/${summary.unitCount}', const Key('booking-summary-free')),
    ]);
  }
}

/// Kartu booking di Daftar: jam besar di kiri, unit + nama, status, DP,
/// tombol cepat (Tamu datang / Bayar di kasir).
class BookingCard extends StatelessWidget {
  const BookingCard({super.key, required this.booking, required this.date, required this.onTap, this.onCheckIn, this.onCheckout, this.busy = false});

  final Booking booking;

  /// Tanggal jadwal: booking yang mulai/selesai di hari lain menyebut tanggalnya.
  final DateTime date;
  final VoidCallback onTap;
  final VoidCallback? onCheckIn;
  final VoidCallback? onCheckout;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = BookingColors.strong(context, booking.status);
    final otherDay = !_sameDay(booking.start, date) || !_sameDay(booking.end, date);
    final faded = booking.isCancelled;
    final details = [
      if (booking.guests != null) '${booking.guests} orang',
      if (booking.service != null) booking.service!.name,
      if (otherDay) booking.timeLabel,
    ].join(' · ');
    final action = onCheckIn != null
        ? FilledButton.tonalIcon(key: Key('booking-card-check-in-${booking.id}'), onPressed: busy ? null : onCheckIn, icon: const Icon(Icons.how_to_reg_outlined, size: 20), label: const Text('Tamu datang'))
        : onCheckout != null
            ? FilledButton.tonalIcon(key: Key('booking-card-checkout-${booking.id}'), onPressed: busy ? null : onCheckout, icon: const Icon(Icons.point_of_sale_outlined, size: 20), label: const Text('Bayar di kasir'))
            : null;
    return Card(
      key: Key('booking-card-${booking.id}'),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(width: 4, color: accent),
            SizedBox(
              width: 76,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.m),
                child: Column(children: [
                  Text(bookingClock(booking.start), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: faded ? mutedText(context) : null, decoration: faded ? TextDecoration.lineThrough : null)),
                  Text(bookingClock(booking.end), style: TextStyle(fontSize: 13, color: mutedText(context))),
                ]),
              ),
            ),
            VerticalDivider(width: 1, color: scheme.outlineVariant),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(Space.m, Space.m, Space.m, Space.m),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(booking.unit, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                  Text(booking.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
                  if (details.isNotEmpty) Text(details, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: mutedText(context))),
                  const SizedBox(height: Space.s),
                  Wrap(spacing: Space.s, runSpacing: Space.xs, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    BookingStatusChip(booking),
                    if (booking.hasDeposit) BookingDepositChip(booking.deposit!.amount),
                  ]),
                  if (action != null) ...[
                    const SizedBox(height: Space.s),
                    Align(alignment: Alignment.centerLeft, child: action),
                  ],
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Jadwal: kolom unit lengket di kiri, jam mendatar (1 jam = [hourWidth]),
/// blok booking berwarna per status, garis merah "sekarang" (hari ini), dan
/// ketuk area kosong untuk Booking baru dengan unit & jam terisi.
class BookingTimeline extends StatefulWidget {
  const BookingTimeline({
    super.key,
    required this.units,
    required this.bookings,
    required this.date,
    required this.tableLabel,
    required this.onOpen,
    this.now,
    this.onCreate,
  });

  final List<String> units;
  final List<Booking> bookings;

  /// Tanggal jadwal (tengah malam).
  final DateTime date;
  final String tableLabel;

  /// Jam sekarang (hanya hari ini).
  final DateTime? now;
  final ValueChanged<Booking> onOpen;
  final void Function(String unit, DateTime start)? onCreate;

  static const double hourWidth = 64;
  static const double laneHeight = 52;
  static const double headerHeight = 32;

  /// Jam tampil: bawaan 08.00–22.00, melebar mengikuti booking hari itu (dan jam sekarang).
  static (int, int) hourRange(DateTime date, List<Booking> bookings, {DateTime? now}) {
    var first = 8;
    var last = 22;
    final dayEnd = date.add(const Duration(days: 1));
    for (final booking in bookings) {
      final start = booking.start.isBefore(date) ? date : booking.start;
      final end = booking.end.isAfter(dayEnd) ? dayEnd : booking.end;
      first = math.min(first, start.difference(date).inHours);
      last = math.max(last, (end.difference(date).inMinutes / 60).ceil());
    }
    if (now != null) {
      first = math.min(first, now.difference(date).inHours);
      last = math.max(last, now.difference(date).inHours + 1);
    }
    return (first.clamp(0, 23), last.clamp(first + 1, 24));
  }

  /// Baris (lane) per booking supaya yang bertumpuk tidak saling menutupi.
  static (Map<int, int>, int) lanes(List<Booking> bookings) {
    final sorted = [...bookings]..sort((a, b) => a.start.compareTo(b.start));
    final ends = <DateTime>[];
    final lane = <int, int>{};
    for (final booking in sorted) {
      var index = ends.indexWhere((end) => !end.isAfter(booking.start));
      if (index < 0) {
        ends.add(booking.end);
        index = ends.length - 1;
      } else {
        ends[index] = booking.end;
      }
      lane[booking.id] = index;
    }
    return (lane, math.max(1, ends.length));
  }

  @override
  State<BookingTimeline> createState() => _BookingTimelineState();
}

class _BookingTimelineState extends State<BookingTimeline> {
  final _body = ScrollController();
  final _header = ScrollController();

  @override
  void initState() {
    super.initState();
    _body.addListener(() {
      if (_header.hasClients && _header.offset != _body.offset) {
        _header.jumpTo(_body.offset.clamp(0.0, _header.position.maxScrollExtent));
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToStart());
  }

  @override
  void dispose() {
    _body.dispose();
    _header.dispose();
    super.dispose();
  }

  /// Hari ini: jam sekarang terlihat; lainnya: booking pertama.
  void _scrollToStart() {
    if (!mounted || !_body.hasClients) {
      return;
    }
    final (first, _) = BookingTimeline.hourRange(widget.date, widget.bookings, now: widget.now);
    final focus = widget.now ?? widget.bookings.where((booking) => !booking.isCancelled).map((booking) => booking.start).fold<DateTime?>(null, (a, b) => a == null || b.isBefore(a) ? b : a);
    if (focus == null) {
      return;
    }
    final x = _x(focus, first) - BookingTimeline.hourWidth * 1.5;
    _body.jumpTo(x.clamp(0.0, _body.position.maxScrollExtent));
  }

  double _x(DateTime time, int firstHour) {
    final minutes = time.difference(widget.date).inMinutes - firstHour * 60;
    return minutes / 60 * BookingTimeline.hourWidth;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (first, last) = BookingTimeline.hourRange(widget.date, widget.bookings, now: widget.now);
    final width = (last - first) * BookingTimeline.hourWidth;
    final unitWidth = MediaQuery.sizeOf(context).width >= 600 ? 148.0 : 112.0;
    final now = widget.now;
    final nowX = now == null ? null : _x(now, first);
    final dayStart = widget.date.add(Duration(hours: first));
    final dayEnd = widget.date.add(Duration(hours: last));
    final rows = [
      for (final unit in widget.units)
        () {
          final items = [for (final booking in widget.bookings) if (booking.unit == unit && booking.overlaps(dayStart, dayEnd)) booking];
          final (lane, count) = BookingTimeline.lanes(items);
          return (unit, items, lane, count * BookingTimeline.laneHeight + 8);
        }(),
    ];

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      // Kepala jam (ikut gulir mendatar jadwal).
      SizedBox(
        height: BookingTimeline.headerHeight,
        child: Row(children: [
          SizedBox(
            width: unitWidth,
            child: Padding(
              padding: const EdgeInsets.only(left: Space.l),
              child: Align(alignment: Alignment.centerLeft, child: Text(widget.tableLabel, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: mutedText(context)))),
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              controller: _header,
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              child: SizedBox(
                width: width,
                height: BookingTimeline.headerHeight,
                child: Stack(clipBehavior: Clip.none, children: [
                  for (var hour = first; hour < last; hour++)
                    Positioned(
                      left: (hour - first) * BookingTimeline.hourWidth + 4,
                      top: 8,
                      child: Text('${hour.toString().padLeft(2, '0')}.00', style: TextStyle(fontSize: 12, color: mutedText(context))),
                    ),
                  if (nowX != null)
                    Positioned(
                      left: nowX - 4,
                      bottom: 0,
                      child: Container(key: const Key('booking-now-dot'), width: 8, height: 8, decoration: BoxDecoration(color: BookingColors.now(context), shape: BoxShape.circle)),
                    ),
                ]),
              ),
            ),
          ),
        ]),
      ),
      Divider(height: 1, color: scheme.outlineVariant),
      Expanded(
        child: SingleChildScrollView(
          key: const Key('booking-timeline'),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // Kolom unit lengket (tidak ikut gulir mendatar).
            DecoratedBox(
              decoration: BoxDecoration(color: scheme.surface, border: Border(right: BorderSide(color: scheme.outlineVariant))),
              child: SizedBox(
                width: unitWidth,
                child: Column(children: [
                  for (final (unit, items, _, height) in rows)
                    Container(
                      key: Key('booking-unit-row-$unit'),
                      height: height,
                      padding: const EdgeInsets.symmetric(horizontal: Space.m),
                      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: scheme.outlineVariant))),
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(unit, maxLines: now == null ? 2 : 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5, height: 1.2)),
                        // Hari ini: titik + keterangan status unit sekarang.
                        if (now != null) ...[
                          const SizedBox(height: 2),
                          _UnitStatusLine(status: unitStatusAt(items, unit, now), key: Key('booking-unit-status-$unit')),
                        ],
                      ]),
                    ),
                ]),
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                controller: _body,
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: width,
                  child: Column(children: [
                    for (final (unit, items, lane, height) in rows)
                      _TimelineRow(
                        unit: unit,
                        bookings: items,
                        lanes: lane,
                        height: height,
                        width: width,
                        firstHour: first,
                        lastHour: last,
                        date: widget.date,
                        nowX: nowX,
                        onOpen: widget.onOpen,
                        onCreate: widget.onCreate,
                      ),
                  ]),
                ),
              ),
            ),
          ]),
        ),
      ),
    ]);
  }
}

/// Status unit hari ini: titik oranye (dipakai / ditunggu) atau hijau
/// (kosong) + keterangan, mis. "Dipakai s.d. 16.00", "Berikutnya 18.00".
class _UnitStatusLine extends StatelessWidget {
  const _UnitStatusLine({super.key, required this.status});

  final UnitStatus status;

  @override
  Widget build(BuildContext context) {
    final color = status.busy ? warningText(context) : BookingColors.free(context);
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
      ),
      const SizedBox(width: 6),
      Expanded(child: Text(status.label, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, height: 1.2, color: status.busy ? color : mutedText(context)))),
    ]);
  }
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow({
    required this.unit,
    required this.bookings,
    required this.lanes,
    required this.height,
    required this.width,
    required this.firstHour,
    required this.lastHour,
    required this.date,
    required this.nowX,
    required this.onOpen,
    required this.onCreate,
  });

  final String unit;
  final List<Booking> bookings;
  final Map<int, int> lanes;
  final double height;
  final double width;
  final int firstHour;
  final int lastHour;
  final DateTime date;
  final double? nowX;
  final ValueChanged<Booking> onOpen;
  final void Function(String unit, DateTime start)? onCreate;

  double _x(DateTime time) => ((time.difference(date).inMinutes - firstHour * 60) / 60 * BookingTimeline.hourWidth).clamp(0.0, width);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final create = onCreate;
    return GestureDetector(
      key: Key('booking-row-$unit'),
      behavior: HitTestBehavior.opaque,
      // Ketuk area kosong: Booking baru di unit ini, jam dibulatkan ke 30 menit.
      onTapUp: create == null
          ? null
          : (details) {
              final minutes = firstHour * 60 + details.localPosition.dx / BookingTimeline.hourWidth * 60;
              final rounded = (minutes ~/ 30) * 30;
              HapticFeedback.selectionClick();
              create(unit, date.add(Duration(minutes: rounded)));
            },
      child: Container(
        height: height,
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: scheme.outlineVariant))),
        child: Stack(clipBehavior: Clip.hardEdge, children: [
          Positioned.fill(child: CustomPaint(painter: _GridPainter(hours: lastHour - firstHour, line: scheme.outlineVariant))),
          for (final booking in bookings)
            Positioned(
              left: _x(booking.start) + 1,
              width: math.max(_x(booking.end) - _x(booking.start) - 2, 6),
              top: 4 + (lanes[booking.id] ?? 0) * BookingTimeline.laneHeight,
              height: BookingTimeline.laneHeight - 4,
              child: _TimelineBlock(booking: booking, onTap: () => onOpen(booking)),
            ),
          if (nowX != null && nowX! >= 0 && nowX! <= width)
            Positioned(left: nowX! - 1, top: 0, bottom: 0, child: IgnorePointer(child: Container(width: 2, color: BookingColors.now(context)))),
        ]),
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  const _GridPainter({required this.hours, required this.line});

  final int hours;
  final Color line;

  @override
  void paint(Canvas canvas, Size size) {
    final hourPaint = Paint()
      ..color = line
      ..strokeWidth = 1;
    final halfPaint = Paint()
      ..color = line.withValues(alpha: 0.45)
      ..strokeWidth = 1;
    for (var i = 0; i <= hours; i++) {
      final x = i * BookingTimeline.hourWidth;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), hourPaint);
      if (i < hours) {
        final half = x + BookingTimeline.hourWidth / 2;
        canvas.drawLine(Offset(half, 0), Offset(half, size.height), halfPaint);
      }
    }
  }

  @override
  bool shouldRepaint(_GridPainter oldDelegate) => oldDelegate.hours != hours || oldDelegate.line != line;
}

class _TimelineBlock extends StatelessWidget {
  const _TimelineBlock({required this.booking, required this.onTap});

  final Booking booking;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = BookingColors.strong(context, booking.status);
    final faded = booking.isCancelled;
    return Semantics(
      button: true,
      label: '${booking.unit}, ${booking.name}, ${booking.timeLabel}, ${booking.statusLabel}',
      child: Material(
        color: BookingColors.fill(context, booking.status),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.s)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('booking-block-${booking.id}'),
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(border: Border(left: BorderSide(color: accent, width: 3))),
            padding: const EdgeInsets.fromLTRB(6, 4, 4, 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
              Row(children: [
                Flexible(
                  child: Text(
                    booking.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: faded ? mutedText(context) : Theme.of(context).colorScheme.onSurface, decoration: faded ? TextDecoration.lineThrough : null),
                  ),
                ),
                if (booking.hasDeposit) ...[
                  const SizedBox(width: 4),
                  Text('DP', key: Key('booking-block-dp-${booking.id}'), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: accent)),
                ],
              ]),
              Text('${bookingClock(booking.start)}–${bookingClock(booking.end)}', maxLines: 1, overflow: TextOverflow.clip, softWrap: false, style: TextStyle(fontSize: 11.5, color: accent)),
            ]),
          ),
        ),
      ),
    );
  }
}
