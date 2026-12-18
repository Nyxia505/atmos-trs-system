import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../services/notification_prefs.dart';
import 'day_timeline_schedule.dart';

/// Local / in-app trip reminders for visit start, visit ending, overstay,
/// and day-end (5:00 PM target) overtime.
///
/// Dedupes by `day|spot|event` so the same alert is not fired twice. On web,
/// [onInAppAlert] delivers the message (local notifications are unavailable).
class TripScheduleNotifier {
  TripScheduleNotifier._();
  static final TripScheduleNotifier instance = TripScheduleNotifier._();

  static const _channelId = 'trip_schedule_channel';
  static const _channelName = 'Trip schedule reminders';

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  final Set<String> _fired = {};
  Timer? _ticker;
  bool _channelReady = false;

  /// Called for in-app banners / dialogs (especially web).
  void Function(TripScheduleAlert alert)? onInAppAlert;

  /// Overstay / day-end overtime confirmation (Continue / End).
  void Function(TripScheduleAlert alert)? onOverstayConfirm;

  Future<void> ensureReady() async {
    if (kIsWeb || _channelReady) return;
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await android?.createNotificationChannel(
      const AndroidNotificationChannel(
        _channelId,
        _channelName,
        description: 'Visit start, departure, overstay, and overtime alerts',
        importance: Importance.high,
      ),
    );
    _channelReady = true;
  }

  void startWatching({
    required int dayIndex,
    required List<DayTimelineBlock> timeline,
    required DateTime dayDate,
    int? dayEndMinutes,
    int remainingDestinations = 0,
    bool suppressDayEndOvertime = false,
    bool enableVisitAlerts = true,
  }) {
    stopWatching();
    _ticker = Timer.periodic(const Duration(seconds: 15), (_) {
      unawaited(
        _tick(
          dayIndex: dayIndex,
          timeline: timeline,
          dayDate: dayDate,
          dayEndMinutes: dayEndMinutes,
          remainingDestinations: remainingDestinations,
          suppressDayEndOvertime: suppressDayEndOvertime,
          enableVisitAlerts: enableVisitAlerts,
        ),
      );
    });
    unawaited(
      _tick(
        dayIndex: dayIndex,
        timeline: timeline,
        dayDate: dayDate,
        dayEndMinutes: dayEndMinutes,
        remainingDestinations: remainingDestinations,
        suppressDayEndOvertime: suppressDayEndOvertime,
        enableVisitAlerts: enableVisitAlerts,
      ),
    );
  }

  void stopWatching() {
    _ticker?.cancel();
    _ticker = null;
  }

  void clearFiredForDay(int dayIndex) {
    _fired.removeWhere((k) => k.startsWith('$dayIndex|'));
  }

  /// Clears only the day-end overtime prompt so it can fire again.
  void clearDayEndOvertimeFired(int dayIndex) {
    _fired.remove('$dayIndex|dayEnd|overtime');
  }

  /// Marks the day-end overtime alert as shown (avoids duplicate dialogs).
  void markDayEndOvertimeFired(int dayIndex) {
    _fired.add('$dayIndex|dayEnd|overtime');
  }

  void resetAll() {
    stopWatching();
    _fired.clear();
  }

  Future<void> _tick({
    required int dayIndex,
    required List<DayTimelineBlock> timeline,
    required DateTime dayDate,
    int? dayEndMinutes,
    int remainingDestinations = 0,
    bool suppressDayEndOvertime = false,
    bool enableVisitAlerts = true,
  }) async {
    final prefs = await NotificationPrefs.load();
    final now = DateTime.now();
    final minutesNow = now.hour * 60 + now.minute;
    final onTripCalendarDay = now.year == dayDate.year &&
        now.month == dayDate.month &&
        now.day == dayDate.day;

    // Day-end target (usually 5:00 PM): warn only when the *plan* runs past
    // the target, or when it is trip-day and the clock is past with unfinished
    // stops that still push the schedule past the target. A day that finishes
    // at e.g. 4:28 PM must not warn just because the wall clock is after 5:00.
    if (!suppressDayEndOvertime && dayEndMinutes != null) {
      final estimatedEnd =
          timeline.isEmpty ? minutesNow : timeline.last.endMinutes;
      final schedulePast = estimatedEnd > dayEndMinutes;
      final liveRemaining = timeline
          .where(
            (b) =>
                b.kind == DayTimelineKind.visit &&
                b.spot != null &&
                b.endMinutes > minutesNow,
          )
          .length;
      final visitsPastTarget = timeline
          .where(
            (b) =>
                b.kind == DayTimelineKind.visit &&
                b.spot != null &&
                (b.endMinutes > dayEndMinutes ||
                    b.startMinutes >= dayEndMinutes),
          )
          .length;
      final remaining = schedulePast
          ? (remainingDestinations > 0
              ? remainingDestinations
              : (visitsPastTarget > 0 ? visitsPastTarget : liveRemaining))
          : liveRemaining;
      final clockPast = onTripCalendarDay && minutesNow > dayEndMinutes;
      final shouldWarn = remaining > 0 &&
          (schedulePast || (clockPast && estimatedEnd > dayEndMinutes));
      if (shouldWarn) {
        final plannedLabel = _fmtClock(dayEndMinutes);
        await _emit(
          key: '$dayIndex|dayEnd|overtime',
          alert: TripScheduleAlert(
            kind: TripScheduleAlertKind.dayEndOvertime,
            dayIndex: dayIndex,
            spotName: '',
            title: 'Scheduled trip time exceeded',
            body:
                'Your scheduled trip time has exceeded $plannedLabel. '
                'You still have $remaining remaining destination'
                '${remaining == 1 ? '' : 's'} in your itinerary. '
                'Would you like to continue your trip?',
            requiresConfirmation: true,
          ),
          // Always deliver the in-app Continue/End dialog.
          forceInApp: true,
          allowOsNotification: prefs.tripReminders && onTripCalendarDay,
        );
      }
    }

    // Visit start / depart / overstay still follow the reminders toggle and
    // only fire on the trip's calendar day.
    if (!prefs.tripReminders || !enableVisitAlerts || !onTripCalendarDay) {
      return;
    }

    for (final block in timeline) {
      if (block.kind != DayTimelineKind.visit || block.spot == null) continue;
      final spot = block.spot!;
      final name = spot.displayName;

      if ((minutesNow - block.startMinutes).abs() <= 2) {
        await _emit(
          key: '$dayIndex|${spot.name}|arrive',
          alert: TripScheduleAlert(
            kind: TripScheduleAlertKind.visitStart,
            dayIndex: dayIndex,
            spotName: name,
            title: 'Time to visit',
            body: 'Head to $name now (scheduled arrival).',
          ),
        );
      }

      final warnAt = block.endMinutes - 5;
      if (minutesNow >= warnAt && minutesNow < block.endMinutes) {
        await _emit(
          key: '$dayIndex|${spot.name}|departSoon',
          alert: TripScheduleAlert(
            kind: TripScheduleAlertKind.departSoon,
            dayIndex: dayIndex,
            spotName: name,
            title: 'Visiting time ending soon',
            body: 'Leave $name in about ${block.endMinutes - minutesNow} min.',
          ),
        );
      }

      if (minutesNow > block.endMinutes &&
          minutesNow <= block.endMinutes + 90) {
        await _emit(
          key: '$dayIndex|${spot.name}|overstay',
          alert: TripScheduleAlert(
            kind: TripScheduleAlertKind.overstay,
            dayIndex: dayIndex,
            spotName: name,
            title: 'Scheduled Time Exceeded',
            body:
                'You have exceeded your scheduled time at $name. Would you like to continue your trip?',
            requiresConfirmation: true,
          ),
        );
      }
    }
  }

  Future<void> _emit({
    required String key,
    required TripScheduleAlert alert,
    bool forceInApp = false,
    bool allowOsNotification = true,
  }) async {
    if (!_fired.add(key)) return;

    final inAppConfirm =
        alert.requiresConfirmation && onOverstayConfirm != null;
    if (alert.requiresConfirmation) {
      onOverstayConfirm?.call(alert);
    } else {
      onInAppAlert?.call(alert);
    }

    // Confirmation dialogs are shown in-app only — do not also push an OS
    // notification (that looked like a double "time exceeded" alert).
    if (inAppConfirm) return;
    if (kIsWeb || !allowOsNotification) return;
    if (forceInApp && alert.requiresConfirmation) return;
    await ensureReady();
    final id = key.hashCode & 0x7fffffff;
    await _plugin.show(
      id: id,
      title: alert.title,
      body: alert.body,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription:
              'Visit start, departure, overstay, and overtime alerts',
          importance: Importance.high,
          priority: Priority.high,
          icon: '@mipmap/ic_launcher',
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
        ),
      ),
    );
  }

  static String _fmtClock(int minutes) {
    final h24 = (minutes ~/ 60) % 24;
    final m = minutes % 60;
    final period = h24 >= 12 ? 'PM' : 'AM';
    final h12 = h24 == 0 ? 12 : (h24 > 12 ? h24 - 12 : h24);
    return '$h12:${m.toString().padLeft(2, '0')} $period';
  }
}

enum TripScheduleAlertKind {
  visitStart,
  departSoon,
  overstay,
  dayEndOvertime,
}

class TripScheduleAlert {
  final TripScheduleAlertKind kind;
  final int dayIndex;
  final String spotName;
  final String title;
  final String body;
  final bool requiresConfirmation;

  const TripScheduleAlert({
    required this.kind,
    required this.dayIndex,
    required this.spotName,
    required this.title,
    required this.body,
    this.requiresConfirmation = false,
  });
}
