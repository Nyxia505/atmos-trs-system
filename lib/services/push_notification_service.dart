import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:ui' show Color;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:atmos_trs_system/services/announcement_notification_sync.dart';
import 'package:atmos_trs_system/services/lgu_event_service.dart';
import 'package:atmos_trs_system/services/notification_badge_notifier.dart';
import 'package:atmos_trs_system/services/notification_firestore_service.dart';
import 'package:atmos_trs_system/models/tourist_spot_firestore.dart';
import 'package:atmos_trs_system/services/tourist_spots_repository.dart';
import 'package:atmos_trs_system/services/user_activity_service.dart' as activity;
import 'package:atmos_trs_system/screens/event_detail_screen.dart';

/// FCM topic all tourist apps subscribe to — must match [functions/index.js].
const String kGovernorAnnouncementsTopic = 'governor_announcements';

/// Admin event posts — must match the trip planner edge function topic.
const String kTourismEventsTopic = 'tourism_events';
const String kAndroidEventsChannelId = 'tourism_events_channel';

/// New Active tourist spots published by LGUs — must match [functions/index.js].
const String kTourismSpotsTopic = 'tourism_spots';
const String kAndroidSpotsChannelId = 'tourism_spots_channel';

const AndroidNotificationChannel _androidSpotsChannel = AndroidNotificationChannel(
  kAndroidSpotsChannelId,
  'Tourist spot updates',
  description: 'Alerts when LGUs publish new tourist spots and VR tours',
  importance: Importance.high,
);

const AndroidNotificationChannel _androidEventsChannel = AndroidNotificationChannel(
  kAndroidEventsChannelId,
  'Tourism events',
  description: 'Alerts when an admin posts a new event',
  importance: Importance.high,
);

/// Status-bar icon must be a white-on-transparent silhouette (Android draws it
/// from alpha only). Regenerate with `dart run tools/gen_notification_icons.dart`.
const String _kNotificationSmallIcon = 'ic_stat_atmos';
const AndroidBitmap<String> _kNotificationLargeIcon =
    DrawableResourceAndroidBitmap('ic_notification_logo');
const Color _kNotificationColor = Color(0xFFF97316);

/// Android channel for admin / Tourism Office announcements — must match [functions/index.js] `android.notification.channelId`.
const String kAndroidAnnouncementChannelId = 'atmos_announcement_heads_up';

const AndroidNotificationChannel _androidChannel = AndroidNotificationChannel(
  'atmos_high_importance',
  'ATMOS announcements',
  description: 'Governor & tourism promos, events, and alerts',
  importance: Importance.high,
);

/// Same priority as OTP: heads-up banner + full text in shade (BigText).
const AndroidNotificationChannel _androidAnnouncementHeadsUpChannel =
    AndroidNotificationChannel(
  kAndroidAnnouncementChannelId,
  'ATMOS Tourism announcements',
  description: 'Tourism Office & governor alerts — same priority as OTP',
  importance: Importance.max,
);

/// Heads-up channel: OTP looks like an email preview in the shade (no Gmail app).
const AndroidNotificationChannel _androidOtpChannel = AndroidNotificationChannel(
  'atmos_otp_email_style',
  'ATMOS-TRS OTP',
  description: 'Verification codes — shown here so you do not need to open Gmail',
  importance: Importance.max,
);

/// Stable id so a new code replaces the previous OTP notification.
const int kAtmosOtpNotificationId = 919001;
const int kAtmosPasswordResetNotificationId = 919002;

/// Heads-up channel for QR check-in confirmations on the device.
const AndroidNotificationChannel _androidCheckInChannel =
    AndroidNotificationChannel(
  'atmos_checkin',
  'ATMOS Check-ins',
  description: 'Check-in confirmations after QR scans',
  importance: Importance.max,
);

/// "QR near you" alerts when the app opens close to a tourist spot.
const AndroidNotificationChannel _androidNearbySpotChannel =
    AndroidNotificationChannel(
  'atmos_nearby_spot',
  'ATMOS Nearby spots',
  description: 'Alerts when a tourist spot QR is near you',
  importance: Importance.high,
);

StreamSubscription<RemoteMessage>? _passwordResetForegroundSubscription;

String _otpBigTextBody(String otp, String? displayName) {
  final name = displayName?.trim();
  final greeting =
      (name != null && name.isNotEmpty) ? 'Hi $name,' : 'Hi,';
  return '$greeting\n\n'
      'Your ATMOS-TRS verification code is:\n\n'
      '$otp\n\n'
      'Enter it in the app. Expires in 5 minutes.\n\n'
      'If you did not request this, ignore this message.\n\n'
      '— ATMOS-TRS Tourism';
}

/// True when an FCM payload is a signup/verify OTP push (stale-token risk).
/// These must not be shown — only [deliverEmailOtpToDevice] on the request phone.
bool _looksLikeSignupEmailOtpPush(RemoteMessage message) {
  final t = message.data['type']?.toString().trim().toLowerCase() ?? '';
  if (t == 'email_otp') return true;
  if (t == 'password_reset_otp') return false;
  final title =
      '${message.notification?.title ?? ''} ${message.data['title'] ?? ''}'
          .toLowerCase();
  final body =
      '${message.notification?.body ?? ''} ${message.data['body'] ?? ''}'
          .toLowerCase();
  final combined = '$title $body';
  if (combined.contains('password reset')) return false;
  final hasCode = RegExp(r'\b\d{6}\b').hasMatch(combined);
  if (!hasCode) return false;
  return combined.contains('verification') ||
      combined.contains('verification code') ||
      (combined.contains('atmos-trs') && combined.contains('code'));
}

final FlutterLocalNotificationsPlugin _localNotifications =
    FlutterLocalNotificationsPlugin();

bool _localNotificationsReady = false;
bool _touristPushRegistered = false;
StreamSubscription<RemoteMessage>? _onMessageSubscription;
StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
    _announcementFallbackSubscription;
StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
    _eventFallbackSubscription;
String? _lastSeenPublishedAnnouncementId;
String? _lastSeenEventId;
const String _kLastSeenAnnouncementIdPref = 'push_last_seen_announcement_id';
const String _kLastSeenEventIdPref = 'push_last_seen_event_id';

/// Avoids duplicate banners when both FCM topic push and Firestore fallback fire.
final List<String> _announcementDedupIds = [];
const int _maxAnnouncementDedupIds = 48;

bool _tryMarkAnnouncementShown(String id) {
  if (id.isEmpty) return true;
  if (_announcementDedupIds.contains(id)) return false;
  _announcementDedupIds.add(id);
  while (_announcementDedupIds.length > _maxAnnouncementDedupIds) {
    _announcementDedupIds.removeAt(0);
  }
  return true;
}

bool _fcmTokenRefreshLinked = false;

Future<void> _persistLastSeenAnnouncementId(String id) async {
  if (id.isEmpty) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kLastSeenAnnouncementIdPref, id);
  } catch (_) {}
}

Future<String?> _readLastSeenAnnouncementId() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final id = prefs.getString(_kLastSeenAnnouncementIdPref);
    if (id == null || id.isEmpty) return null;
    return id;
  } catch (_) {
    return null;
  }
}

/// Initializes notification permission, Android channels, and [FlutterLocalNotificationsPlugin].
/// Safe to call multiple times (subsequent calls are mostly no-ops).
Future<void> _ensureLocalNotificationsCore() async {
  if (kIsWeb || Firebase.apps.isEmpty) return;

  final messaging = FirebaseMessaging.instance;

  if (Platform.isIOS) {
    // System banner OR local plugin — not both (avoids duplicate heads-up).
    await messaging.setForegroundNotificationPresentationOptions(
      alert: false,
      badge: true,
      sound: false,
    );
  }

  await messaging.requestPermission(
    alert: true,
    badge: true,
    sound: true,
    provisional: false,
  );

  if (Platform.isAndroid) {
    final androidPlugin = _localNotifications
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await androidPlugin?.createNotificationChannel(_androidChannel);
    await androidPlugin?.createNotificationChannel(_androidAnnouncementHeadsUpChannel);
    await androidPlugin?.createNotificationChannel(_androidOtpChannel);
    await androidPlugin?.createNotificationChannel(_androidCheckInChannel);
    await androidPlugin?.createNotificationChannel(_androidNearbySpotChannel);
    await androidPlugin?.createNotificationChannel(_androidSpotsChannel);
    await androidPlugin?.createNotificationChannel(_androidEventsChannel);
    await androidPlugin?.requestNotificationsPermission();
  }

  if (!_localNotificationsReady) {
    const androidInit = AndroidInitializationSettings(_kNotificationSmallIcon);
    const iosInit = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );
    const initSettings = InitializationSettings(
      android: androidInit,
      iOS: iosInit,
    );
    await _localNotifications.initialize(
      settings: initSettings,
      onDidReceiveNotificationResponse: (response) {
        final payload = response.payload?.trim() ?? '';
        if (payload.startsWith('ann_')) {
          PendingEventOpen.set(id: payload.substring(4));
        } else if (payload.isNotEmpty) {
          PendingEventOpen.set(id: payload);
        }
      },
    );
    _localNotificationsReady = true;
  }
}

const String _kNotifiedVrLinks = 'notified_vr_tour_links_v1';
const String _kVrTourSeeded = 'notified_vr_tour_seeded_v1';
bool _vrWatchStarted = false;
final Set<String> _vrClaimInflight = <String>{};

Map<String, String> _decodeVrLinkMap(String? raw) {
  if (raw == null || raw.isEmpty) return <String, String>{};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return <String, String>{};
    return decoded.map(
      (key, value) => MapEntry(key.toString(), value?.toString() ?? ''),
    );
  } catch (_) {
    return <String, String>{};
  }
}

/// Records a VR URL as already announced so the live spot listener does not
/// show a second banner for the same link.
Future<bool> claimVrTourLocalNotification(String spotId, String vrLink) async {
  final id = spotId.trim();
  final link = vrLink.trim();
  if (id.isEmpty || link.isEmpty) return false;
  final gate = '$id|$link';
  if (!_vrClaimInflight.add(gate)) return false;
  try {
    final prefs = await SharedPreferences.getInstance();
    final known = _decodeVrLinkMap(prefs.getString(_kNotifiedVrLinks));
    if (known[id] == link) return false;
    known[id] = link;
    await prefs.setString(_kNotifiedVrLinks, jsonEncode(known));
    return true;
  } catch (e) {
    debugPrint('[Push] claim VR notify failed: $e');
    return false;
  } finally {
    _vrClaimInflight.remove(gate);
  }
}

void _startVrTourWatch() {
  if (kIsWeb || _vrWatchStarted) return;
  _vrWatchStarted = true;
  TouristSpotsRepository.ensureRealtimeSync();
  TouristSpotsRepository.revision.addListener(_onVrSpotsRevision);
  _onVrSpotsRevision();
}

void _onVrSpotsRevision() {
  unawaited(_notifyNewlyAddedVrTours(TouristSpotsRepository.peekCachedSpots()));
}

Future<void> _notifyNewlyAddedVrTours(List<TouristSpotFirestore> spots) async {
  if (kIsWeb || spots.isEmpty) return;
  if (!await _touristSpotPushesEnabled()) return;
  if (!_localNotificationsReady) return;
  final prefs = await SharedPreferences.getInstance();
  final known = _decodeVrLinkMap(prefs.getString(_kNotifiedVrLinks));
  if (prefs.getBool(_kVrTourSeeded) != true) {
    for (final spot in spots) {
      final link = spot.vrLink?.trim() ?? '';
      if (link.isEmpty || known.containsKey(spot.id)) continue;
      known[spot.id] = link;
    }
    await prefs.setString(_kNotifiedVrLinks, jsonEncode(known));
    await prefs.setBool(_kVrTourSeeded, true);
    return;
  }

  for (final spot in spots) {
    final link = spot.vrLink?.trim() ?? '';
    if (link.isEmpty) {
      if (known.remove(spot.id) != null) {
        await prefs.setString(_kNotifiedVrLinks, jsonEncode(known));
      }
      continue;
    }
    if (known[spot.id] == link) continue;
    final claimed = await claimVrTourLocalNotification(spot.id, link);
    if (!claimed) continue;
    known[spot.id] = link;
    final place = spot.municipality.trim().isEmpty
        ? 'Misamis Occidental'
        : spot.municipality.trim();
    final name = spot.name.trim().isEmpty ? 'A tourist spot' : spot.name.trim();
    await _showVrTourLocalNotification(
      spotId: spot.id,
      title: 'New VR Tour!',
      body:
          'A 360° VR tour is now available for "$name" in $place. Open ATMOS to look around.',
    );
  }
}

Future<void> _showVrTourLocalNotification({
  required String spotId,
  required String title,
  required String body,
}) async {
  if (kIsWeb || !_localNotificationsReady) return;
  final android = AndroidNotificationDetails(
    kAndroidSpotsChannelId,
    'Tourist spot updates',
    channelDescription: 'Alerts when LGUs publish new tourist spots and VR tours',
    importance: Importance.high,
    priority: Priority.high,
    icon: _kNotificationSmallIcon,
    color: _kNotificationColor,
    tag: 'tourist_vr_$spotId',
  );
  await _localNotifications.show(
    id: 3100000 + (spotId.hashCode.abs() % 99991),
    title: title,
    body: body,
    notificationDetails: NotificationDetails(android: android),
  );
}

const String _kNotifiedNewSpotIds = 'notified_new_spot_ids_v1';
const String _kNewSpotSeeded = 'notified_new_spot_seeded_v1';
bool _newSpotWatchStarted = false;
final Set<String> _newSpotClaimInflight = <String>{};

/// Records a spot as already announced so a later snapshot or FCM copy does
/// not show a second "new destination" banner.
Future<bool> claimNewSpotLocalNotification(String spotId) async {
  final id = spotId.trim();
  if (id.isEmpty) return false;
  if (!_newSpotClaimInflight.add(id)) return false;
  try {
    final prefs = await SharedPreferences.getInstance();
    final known = prefs.getStringList(_kNotifiedNewSpotIds) ?? <String>[];
    if (known.contains(id)) return false;
    known.add(id);
    await prefs.setStringList(_kNotifiedNewSpotIds, known);
    return true;
  } catch (e) {
    debugPrint('[Push] claim new spot notify failed: $e');
    return false;
  } finally {
    _newSpotClaimInflight.remove(id);
  }
}

void _startNewSpotWatch() {
  if (kIsWeb || _newSpotWatchStarted) return;
  _newSpotWatchStarted = true;
  TouristSpotsRepository.ensureRealtimeSync();
  TouristSpotsRepository.revision.addListener(_onNewSpotsRevision);
  _onNewSpotsRevision();
}

void _onNewSpotsRevision() {
  unawaited(
    _notifyNewlyAddedTouristSpots(TouristSpotsRepository.peekCachedSpots()),
  );
}

Future<void> _notifyNewlyAddedTouristSpots(
  List<TouristSpotFirestore> spots,
) async {
  if (kIsWeb || spots.isEmpty) return;
  if (!await _touristSpotPushesEnabled()) return;
  if (!_localNotificationsReady) return;
  final prefs = await SharedPreferences.getInstance();
  final known = (prefs.getStringList(_kNotifiedNewSpotIds) ?? <String>[]).toSet();
  if (prefs.getBool(_kNewSpotSeeded) != true) {
    for (final spot in spots) {
      final id = spot.id.trim();
      if (id.isEmpty) continue;
      known.add(id);
    }
    await prefs.setStringList(_kNotifiedNewSpotIds, known.toList());
    await prefs.setBool(_kNewSpotSeeded, true);
    return;
  }

  for (final spot in spots) {
    final id = spot.id.trim();
    if (id.isEmpty || known.contains(id)) continue;
    final link = spot.vrLink?.trim() ?? '';
    if (link.isNotEmpty) {
      // The VR watcher announces a first publish that already has a tour.
      known.add(id);
      await prefs.setStringList(_kNotifiedNewSpotIds, known.toList());
      continue;
    }
    final claimed = await claimNewSpotLocalNotification(id);
    if (!claimed) {
      known.add(id);
      continue;
    }
    known.add(id);
    final place = spot.municipality.trim().isEmpty
        ? 'Misamis Occidental'
        : spot.municipality.trim();
    final name = spot.name.trim().isEmpty ? 'A tourist spot' : spot.name.trim();
    await _showNewSpotLocalNotification(
      spotId: id,
      title: 'New Tourist Destination!',
      body:
          'A new tourist spot, "$name", has been added in $place. Explore it now!',
    );
  }
}

Future<void> _showNewSpotLocalNotification({
  required String spotId,
  required String title,
  required String body,
}) async {
  if (kIsWeb || !_localNotificationsReady) return;
  final android = AndroidNotificationDetails(
    kAndroidSpotsChannelId,
    'Tourist spot updates',
    channelDescription: 'Alerts when LGUs publish new tourist spots and VR tours',
    importance: Importance.high,
    priority: Priority.high,
    icon: _kNotificationSmallIcon,
    color: _kNotificationColor,
    tag: 'tourist_spot_$spotId',
  );
  await _localNotifications.show(
    id: 3200000 + (spotId.hashCode.abs() % 99991),
    title: title,
    body: body,
    notificationDetails: NotificationDetails(android: android),
  );
}

void _wireFcmTokenRefreshToFirestore() {
  if (kIsWeb || _fcmTokenRefreshLinked) return;
  _fcmTokenRefreshLinked = true;
  FirebaseMessaging.instance.onTokenRefresh.listen((token) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null || uid.isEmpty) return;
    try {
      final patch = <String, dynamic>{
        'fcmToken': token,
        'fcmTokenUpdatedAt': FieldValue.serverTimestamp(),
      };
      await FirebaseFirestore.instance.collection('users').doc(uid).set(
        patch,
        SetOptions(merge: true),
      );
      try {
        await FirebaseFirestore.instance.collection('tourists').doc(uid).set(
          patch,
          SetOptions(merge: true),
        );
      } catch (_) {}
    } catch (e) {
      debugPrint('[Push] token refresh save failed: $e');
    }
  });
}

/// Call from signup / verify-otp so FCM can target this device (optional server pushes).
Future<void> syncFcmTokenToUserDoc(String uid) async {
  if (kIsWeb || uid.isEmpty || Firebase.apps.isEmpty) return;
  try {
    await _ensureLocalNotificationsCore();
    _wireFcmTokenRefreshToFirestore();
    // Subscribe early so topic pushes arrive without waiting for MainShell.
    try {
      await FirebaseMessaging.instance.subscribeToTopic(kGovernorAnnouncementsTopic);
      if (await _touristEventPushesEnabled()) {
        await FirebaseMessaging.instance.subscribeToTopic(kTourismEventsTopic);
      }
      if (await _touristSpotPushesEnabled()) {
        await FirebaseMessaging.instance.subscribeToTopic(kTourismSpotsTopic);
      }
    } catch (e) {
      debugPrint('[Push] early topic subscribe: $e');
    }
    final token = await FirebaseMessaging.instance.getToken();
    if (token == null || token.isEmpty) return;
    final patch = <String, dynamic>{
      'fcmToken': token,
      'fcmTokenUpdatedAt': FieldValue.serverTimestamp(),
    };
    await FirebaseFirestore.instance.collection('users').doc(uid).set(
      patch,
      SetOptions(merge: true),
    );
    // Also store on tourists/{uid} for multicast coverage.
    try {
      await FirebaseFirestore.instance.collection('tourists').doc(uid).set(
        patch,
        SetOptions(merge: true),
      );
    } catch (_) {}
  } catch (e) {
    debugPrint('[Push] sync FCM token failed: $e');
  }
}

/// Ensures local notifications work for OTP before the tourist main shell opens.
Future<void> ensureEmailOtpNotificationSupport() async {
  if (kIsWeb || Firebase.apps.isEmpty) return;
  try {
    await _ensureLocalNotificationsCore();
    _wireFcmTokenRefreshToFirestore();
  } catch (e, st) {
    debugPrint('[Push] ensureEmailOtpNotificationSupport: $e\n$st');
  }
}

/// Shows a device push when a QR check-in is saved successfully.
Future<void> showCheckInLocalNotification(String spotName) async {
  if (kIsWeb || Firebase.apps.isEmpty) return;
  final place = spotName.trim();
  final title = 'Check-in recorded';
  final body = place.isNotEmpty
      ? 'Check-in successful! You checked in at $place.'
      : 'Check-in successful! Your visit has been recorded.';

  try {
    await _ensureLocalNotificationsCore();
    if (!_localNotificationsReady) return;

    final android = AndroidNotificationDetails(
      _androidCheckInChannel.id,
      _androidCheckInChannel.name,
      channelDescription: _androidCheckInChannel.description,
      importance: Importance.max,
      priority: Priority.max,
      visibility: NotificationVisibility.public,
      category: AndroidNotificationCategory.status,
      ticker: title,
      styleInformation: BigTextStyleInformation(
        body,
        contentTitle: title,
      ),
      icon: _kNotificationSmallIcon,
      largeIcon: _kNotificationLargeIcon,
      color: _kNotificationColor,
    );
    const ios = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      presentBanner: true,
      presentList: true,
      interruptionLevel: InterruptionLevel.active,
    );
    final details = NotificationDetails(android: android, iOS: ios);
    final nid = 919020 + (place.hashCode.abs() % 989979);

    await _localNotifications.show(
      id: nid,
      title: title,
      body: body,
      notificationDetails: details,
    );
    await NotificationBadgeNotifier.instance.refresh();
  } catch (e, st) {
    debugPrint('[Push] showCheckInLocalNotification: $e\n$st');
  }
}

/// Shows "{spot} QR near you!" when the app opens within the nearby radius.
Future<void> showNearbySpotLocalNotification({
  required String spotId,
  required String spotName,
}) async {
  if (kIsWeb || Firebase.apps.isEmpty) return;
  final place = spotName.trim().isNotEmpty ? spotName.trim() : 'A tourist spot';
  final title = '$place QR near you!';
  const body =
      'You\'re nearby. Find the official QR code at the spot and scan it to '
      'check in.';

  try {
    await _ensureLocalNotificationsCore();
    if (!_localNotificationsReady) return;

    final android = AndroidNotificationDetails(
      _androidNearbySpotChannel.id,
      _androidNearbySpotChannel.name,
      channelDescription: _androidNearbySpotChannel.description,
      importance: Importance.high,
      priority: Priority.high,
      visibility: NotificationVisibility.public,
      category: AndroidNotificationCategory.recommendation,
      ticker: title,
      styleInformation: BigTextStyleInformation(body, contentTitle: title),
      icon: _kNotificationSmallIcon,
      largeIcon: _kNotificationLargeIcon,
      color: _kNotificationColor,
    );
    const ios = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: false,
      presentSound: true,
      presentBanner: true,
      presentList: true,
      interruptionLevel: InterruptionLevel.active,
    );
    await _localNotifications.show(
      id: 2100000 + (spotId.hashCode.abs() % 99991),
      title: title,
      body: body,
      notificationDetails: NotificationDetails(android: android, iOS: ios),
    );
  } catch (e, st) {
    debugPrint('[Push] showNearbySpotLocalNotification: $e\n$st');
  }
}

/// Shows the 6-digit code in the shade like a Gmail-style OTP preview (Android BigText / iOS banner).
/// Returns true when the local notification was posted on this device.
Future<bool> showEmailOtpLocalNotification(
  String otp, {
  String? displayName,
}) async {
  if (kIsWeb || Firebase.apps.isEmpty) return false;
  final digits = otp.replaceAll(RegExp(r'\D'), '');
  if (digits.length != 6) return false;

  try {
    await ensureEmailOtpNotificationSupport();
    if (!_localNotificationsReady) {
      debugPrint('[Push] OTP local notify skipped — plugin not ready');
      return false;
    }

    final bigText = _otpBigTextBody(digits, displayName);
    final collapsed =
        'Your ATMOS-TRS code is $digits. Expires in 5 minutes.';

    final android = AndroidNotificationDetails(
      _androidOtpChannel.id,
      _androidOtpChannel.name,
      channelDescription: _androidOtpChannel.description,
      importance: Importance.max,
      priority: Priority.max,
      visibility: NotificationVisibility.public,
      category: AndroidNotificationCategory.message,
      ticker: 'ATMOS-TRS verification code',
      playSound: true,
      enableVibration: true,
      autoCancel: true,
      onlyAlertOnce: false,
      styleInformation: BigTextStyleInformation(
        bigText,
        contentTitle: 'ATMOS-TRS verification code',
      ),
      icon: _kNotificationSmallIcon,
      largeIcon: _kNotificationLargeIcon,
      color: _kNotificationColor,
    );
    final ios = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      presentBanner: true,
      presentList: true,
      subtitle: 'Code $digits · Expires in 5 min',
      interruptionLevel: InterruptionLevel.active,
    );
    final details = NotificationDetails(android: android, iOS: ios);

    await _localNotifications.show(
      id: kAtmosOtpNotificationId,
      title: 'ATMOS-TRS',
      body: collapsed,
      notificationDetails: details,
    );
    debugPrint('[Push] OTP local notification shown');
    return true;
  } catch (e, st) {
    debugPrint('[Push] showEmailOtpLocalNotification: $e\n$st');
    return false;
  }
}

/// Listens for password-reset OTP pushes while on the forgot-password screen.
Future<void> ensurePasswordResetNotificationSupport({
  void Function(String otp)? onOtpFromPush,
}) async {
  if (kIsWeb || Firebase.apps.isEmpty) return;
  try {
    await _ensureLocalNotificationsCore();
    // Warm FCM so requestPasswordResetOtp can target this phone even when
    // the tourist is signed out (token passed from the client).
    try {
      await FirebaseMessaging.instance.getToken();
    } catch (_) {}
    await _passwordResetForegroundSubscription?.cancel();
    _passwordResetForegroundSubscription =
        FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      if (message.data['type']?.toString() != 'password_reset_otp') return;
      final otp = message.data['otp']?.toString() ?? '';
      if (otp.replaceAll(RegExp(r'\D'), '').length != 6) return;
      final digits = otp.replaceAll(RegExp(r'\D'), '');
      final name = message.data['displayName']?.toString();
      unawaited(showPasswordResetOtpLocalNotification(digits, displayName: name));
      onOtpFromPush?.call(digits);
    });
  } catch (e, st) {
    debugPrint('[Push] ensurePasswordResetNotificationSupport: $e\n$st');
  }
}

Future<void> disposePasswordResetNotificationSupport() async {
  await _passwordResetForegroundSubscription?.cancel();
  _passwordResetForegroundSubscription = null;
}

/// FCM registration token for this install (no Auth required).
/// Used so password-reset OTP can heads-up on the phone that requested it.
Future<String?> getDeviceFcmTokenForOtpDelivery() async {
  if (kIsWeb || Firebase.apps.isEmpty) return null;
  try {
    await _ensureLocalNotificationsCore();
    final token = await FirebaseMessaging.instance.getToken();
    if (token == null || token.isEmpty) return null;
    return token;
  } catch (e, st) {
    debugPrint('[Push] getDeviceFcmTokenForOtpDelivery: $e\n$st');
    return null;
  }
}

/// Heads-up notification for password reset OTP (same channel as email verification).
/// Returns true when posted on this device.
Future<bool> showPasswordResetOtpLocalNotification(
  String otp, {
  String? displayName,
}) async {
  if (kIsWeb || Firebase.apps.isEmpty) return false;
  final digits = otp.replaceAll(RegExp(r'\D'), '');
  if (digits.length != 6) return false;

  try {
    await _ensureLocalNotificationsCore();
    if (!_localNotificationsReady) return false;

    final name = displayName?.trim();
    final greeting =
        (name != null && name.isNotEmpty) ? 'Hello $name,' : 'Hello,';
    final bigText = '$greeting\n\n'
        'Your ATMOS password reset code is: $digits\n\n'
        'This code will expire in 5 minutes.\n\n'
        'If this wasn\'t you, please ignore this message.\n\n'
        '— ATMOS-TRS';
    final collapsed =
        'Your password reset code is $digits. Expires in 5 minutes.';

    final android = AndroidNotificationDetails(
      _androidOtpChannel.id,
      _androidOtpChannel.name,
      channelDescription: _androidOtpChannel.description,
      importance: Importance.max,
      priority: Priority.max,
      visibility: NotificationVisibility.public,
      category: AndroidNotificationCategory.message,
      ticker: 'ATMOS-TRS password reset',
      playSound: true,
      enableVibration: true,
      autoCancel: true,
      styleInformation: BigTextStyleInformation(
        bigText,
        contentTitle: 'ATMOS-TRS password reset',
      ),
      icon: _kNotificationSmallIcon,
      largeIcon: _kNotificationLargeIcon,
      color: _kNotificationColor,
    );
    const ios = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      presentBanner: true,
      presentList: true,
      subtitle: 'Reset code · Expires in 5 min',
      interruptionLevel: InterruptionLevel.active,
    );
    final details = NotificationDetails(android: android, iOS: ios);

    await _localNotifications.show(
      id: kAtmosPasswordResetNotificationId,
      title: 'ATMOS-TRS',
      body: collapsed,
      notificationDetails: details,
    );
    return true;
  } catch (e, st) {
    debugPrint('[Push] showPasswordResetOtpLocalNotification: $e\n$st');
    return false;
  }
}

/// Saves OTP to Firestore should already be done — this delivers the code on-device.
///
/// **Local heads-up only on this phone** (the install that called signup/resend).
/// Does not FCM-broadcast the code — that would leak to other devices that still
/// hold an old [fcmToken] for the same uid.
Future<bool> deliverEmailOtpToDevice({
  required String uid,
  required String otp,
  String? displayName,
}) async {
  if (kIsWeb) return false;
  // Best-effort token sync for announcements / future non-OTP pushes — never
  // block or replace the local OTP heads-up.
  unawaited(() async {
    try {
      await syncFcmTokenToUserDoc(uid).timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('[Push] FCM sync before OTP notify skipped: $e');
    }
  }());
  return showEmailOtpLocalNotification(otp, displayName: displayName);
}

/// Tourism Office / governor announcement — heads-up + BigText (parity with OTP UX).
Future<void> _showAnnouncementHeadsUpLocal({
  required String announcementId,
  required String title,
  required String body,
}) async {
  if (!_localNotificationsReady || kIsWeb) return;
  if (!_tryMarkAnnouncementShown(announcementId)) return;

  final trimmedTitle = title.trim().isEmpty ? 'ATMOS-TRS' : title.trim();
  final full = body.trim();
  final bigBody =
      full.length > 800 ? '${full.substring(0, 797)}...' : full;
  final collapsed =
      full.length > 140 ? '${full.substring(0, 137)}...' : full;

  final android = AndroidNotificationDetails(
    kAndroidAnnouncementChannelId,
    _androidAnnouncementHeadsUpChannel.name,
    channelDescription: _androidAnnouncementHeadsUpChannel.description,
    importance: Importance.max,
    priority: Priority.max,
    visibility: NotificationVisibility.public,
    category: AndroidNotificationCategory.message,
    ticker: trimmedTitle,
    styleInformation: BigTextStyleInformation(
      bigBody.isEmpty ? trimmedTitle : bigBody,
      contentTitle: trimmedTitle,
    ),
    icon: _kNotificationSmallIcon,
    largeIcon: _kNotificationLargeIcon,
    color: _kNotificationColor,
  );
  const ios = DarwinNotificationDetails(
    presentAlert: true,
    presentBadge: true,
    presentSound: true,
    presentBanner: true,
    presentList: true,
    subtitle: 'Tourism Office announcement',
    interruptionLevel: InterruptionLevel.active,
  );
  final details = NotificationDetails(android: android, iOS: ios);

  final nid = 919010 + (announcementId.hashCode.abs() % 989989);
  await _localNotifications.show(
    id: nid,
    title: trimmedTitle,
    body: collapsed.isEmpty ? 'New announcement' : collapsed,
    notificationDetails: details,
    payload: 'ann_$announcementId',
  );
}

activity.NotificationType _announcementTypeToActivityType(String rawType) {
  final t = rawType.trim().toLowerCase();
  if (t == 'promo' || t == 'event') return activity.NotificationType.event;
  if (t == 'alert' || t == 'weather') return activity.NotificationType.weather;
  return activity.NotificationType.system;
}

Future<void> _mirrorAnnouncementToUserActivity({
  required String announcementId,
  required String title,
  required String body,
  required String type,
}) async {
  if (announcementId.isEmpty) return;
  await activity.UserActivityService.addNotificationFromAnnouncement(
    announcementId: announcementId,
    title: title,
    message: body,
    type: _announcementTypeToActivityType(type),
  );
}

/// Shows a system notification when a push arrives while the app is in the foreground.
Future<void> _showForegroundNotification(RemoteMessage message) async {
  if (!_localNotificationsReady || kIsWeb) return;
  // Never mirror signup OTP pushes into the tray on this install.
  if (_looksLikeSignupEmailOtpPush(message)) {
    debugPrint('[Push] skip foreground tray for signup OTP FCM');
    return;
  }
  final type = message.data['type']?.toString() ?? '';
  final isSpotPush = type == 'new_spot' || type == 'new_vr_tour';
  if (isSpotPush && !await _touristSpotPushesEnabled()) {
    debugPrint('[Push] skip $type (spotUpdates off)');
    return;
  }
  if (type == 'new_vr_tour') {
    final claimed = await claimVrTourLocalNotification(
      message.data['spotId']?.toString() ?? '',
      message.data['vrLink']?.toString() ?? '',
    );
    if (!claimed) return;
  }
  if (type == 'new_spot') {
    final claimed = await claimNewSpotLocalNotification(
      message.data['spotId']?.toString() ?? '',
    );
    if (!claimed) return;
  }
  final notification = message.notification;
  final aid = message.data['announcementId']?.toString() ?? '';
  final eventId = message.data['eventId']?.toString().trim() ?? '';
  if (type == 'new_event') {
    if (!await _touristEventPushesEnabled()) return;
    final notificationId = eventId.isEmpty
        ? 'new_event'
        : touristEventNotificationId(eventId);
    final eventTitle = notification?.title ??
        message.data['title']?.toString() ??
        'New event';
    final eventBody = notification?.body ??
        message.data['notificationBody']?.toString() ??
        message.data['body']?.toString() ??
        'A new event was posted.';
    await _mirrorAnnouncementToUserActivity(
      announcementId: notificationId,
      title: eventTitle,
      body: eventBody,
      type: 'Event',
    );
    await _showAnnouncementHeadsUpLocal(
      announcementId: notificationId,
      title: eventTitle,
      body: eventBody,
    );
    await NotificationBadgeNotifier.instance.refresh();
    return;
  }
  final title = notification?.title ??
      message.data['title']?.toString() ??
      (type == 'new_vr_tour'
          ? 'New VR Tour!'
          : type == 'new_spot'
              ? 'New Tourist Destination!'
              : 'ATMOS-TRS');
  final body = notification?.body ??
      message.data['notificationBody']?.toString() ??
      message.data['body']?.toString() ??
      'New announcement';

  if (aid.isNotEmpty) {
    await _mirrorAnnouncementToUserActivity(
      announcementId: aid,
      title: title,
      body: body,
      type: message.data['type']?.toString() ?? 'General',
    );
    await _showAnnouncementHeadsUpLocal(
      announcementId: aid,
      title: title,
      body: body,
    );
    await NotificationBadgeNotifier.instance.refresh();
    return;
  }

  final android = AndroidNotificationDetails(
    isSpotPush ? kAndroidSpotsChannelId : 'atmos_high_importance',
    isSpotPush ? 'Tourist spot updates' : 'ATMOS announcements',
    channelDescription: isSpotPush
        ? 'Alerts when LGUs publish new tourist spots and VR tours'
        : 'Governor & tourism promos, events, and alerts',
    importance: Importance.high,
    priority: Priority.high,
    icon: _kNotificationSmallIcon,
    largeIcon: isSpotPush ? null : _kNotificationLargeIcon,
    color: _kNotificationColor,
    tag: type == 'new_vr_tour'
        ? 'tourist_vr_${message.data['spotId'] ?? ''}'
        : type == 'new_spot'
            ? 'tourist_spot_${message.data['spotId'] ?? ''}'
            : null,
  );
  final details = NotificationDetails(android: android);

  await _localNotifications.show(
    id: message.hashCode,
    title: title,
    body: body,
    notificationDetails: details,
  );
}

/// Honors `users/{uid}.notificationPrefs.events` when that switch exists.
Future<bool> _touristEventPushesEnabled() async {
  try {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null || uid.isEmpty) return true;
    final snap =
        await FirebaseFirestore.instance.collection('users').doc(uid).get();
    final prefs = snap.data()?['notificationPrefs'];
    if (prefs is Map && prefs['events'] == false) return false;
  } catch (e) {
    debugPrint('[Push] event preference check skipped: $e');
  }
  return true;
}

/// Honors `users/{uid}.notificationPrefs.spotUpdates` (default on).
Future<bool> _touristSpotPushesEnabled() async {
  try {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null || uid.isEmpty) return true;
    final snap =
        await FirebaseFirestore.instance.collection('users').doc(uid).get();
    final prefs = snap.data()?['notificationPrefs'];
    if (prefs is Map && prefs['spotUpdates'] == false) return false;
  } catch (e) {
    debugPrint('[Push] spot preference check skipped: $e');
  }
  return true;
}

/// Registers FCM: permission, local notification plugin, topic subscription, and listeners.
/// Call when the tourist main shell opens (not on web — use in-app notifications only there).
Future<void> registerTouristPushNotifications() async {
  if (kIsWeb) return;
  if (_touristPushRegistered) return;
  try {
    if (Firebase.apps.isEmpty) return;

    await _ensureLocalNotificationsCore();
    _wireFcmTokenRefreshToFirestore();
    TouristSpotsRepository.ensureRealtimeSync();

    final messaging = FirebaseMessaging.instance;
    final eventsOn = await _touristEventPushesEnabled();
    if (eventsOn) {
      await messaging.subscribeToTopic(kGovernorAnnouncementsTopic);
      await messaging.subscribeToTopic(kTourismEventsTopic);
      debugPrint(
        '[Push] subscribed to $kGovernorAnnouncementsTopic and $kTourismEventsTopic',
      );
    } else {
      await messaging.unsubscribeFromTopic(kGovernorAnnouncementsTopic);
      await messaging.unsubscribeFromTopic(kTourismEventsTopic);
      debugPrint('[Push] event notifications are off for this account');
    }
    final spotsOn = await _touristSpotPushesEnabled();
    if (spotsOn) {
      await messaging.subscribeToTopic(kTourismSpotsTopic);
      debugPrint('[Push] subscribed to topic $kTourismSpotsTopic');
      _startVrTourWatch();
      _startNewSpotWatch();
    } else {
      await messaging.unsubscribeFromTopic(kTourismSpotsTopic);
      debugPrint('[Push] spot-update notifications are off for this account');
    }

    await _onMessageSubscription?.cancel();
    _onMessageSubscription = FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      final t = message.data['type']?.toString();
      // Signup / verify OTP must NEVER come via FCM — only local notify on the
      // phone that tapped Submit/Resend. Ignoring stops stale-token leaks to
      // other installs (and suppresses duplicate heads-ups).
      if (t == 'email_otp' || _looksLikeSignupEmailOtpPush(message)) {
        debugPrint(
          '[Push] ignoring signup email_otp FCM (local-only OTP on request device)',
        );
        return;
      }
      if (t == 'password_reset_otp') {
        final otp = message.data['otp']?.toString() ?? '';
        if (otp.replaceAll(RegExp(r'\D'), '').length == 6) {
          final digits = otp.replaceAll(RegExp(r'\D'), '');
          showPasswordResetOtpLocalNotification(
            digits,
            displayName: message.data['displayName']?.toString(),
          );
          return;
        }
      }
      debugPrint('[Push] foreground: ${message.notification?.title}');
      _showForegroundNotification(message);
    });

    _touristPushRegistered = true;
    _startAnnouncementFallbackListener();
    _startEventFallbackListener();
    _wireAnnouncementOpenHandlers();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null && uid.isNotEmpty) {
      await AnnouncementNotificationSync.syncPublishedAnnouncementsToLocal(
        userId: uid,
      );
    }
  } catch (e, st) {
    debugPrint('[Push] register failed: $e\n$st');
  }
}

void _wireAnnouncementOpenHandlers() {
  if (kIsWeb) return;
  FirebaseMessaging.onMessageOpenedApp.listen((message) {
    final aid = _openIdFromPush(message);
    if (aid.isEmpty) return;
    PendingEventOpen.set(
      id: aid,
      eventTitle: message.notification?.title ?? message.data['title']?.toString(),
      eventContent:
          message.notification?.body ?? message.data['body']?.toString(),
      eventType: message.data['type']?.toString(),
    );
  });
  unawaited(() async {
    final initial = await FirebaseMessaging.instance.getInitialMessage();
    if (initial == null) return;
    final aid = _openIdFromPush(initial);
    if (aid.isEmpty) return;
    PendingEventOpen.set(
      id: aid,
      eventTitle:
          initial.notification?.title ?? initial.data['title']?.toString(),
      eventContent:
          initial.notification?.body ?? initial.data['body']?.toString(),
      eventType: initial.data['type']?.toString(),
    );
  }());
}

String _openIdFromPush(RemoteMessage message) {
  final aid = message.data['announcementId']?.toString().trim() ?? '';
  if (aid.isNotEmpty) return aid;
  final eventId = message.data['eventId']?.toString().trim() ?? '';
  if (eventId.isEmpty) return '';
  return touristEventNotificationId(eventId);
}

/// Fallback while app is open (and when Cloud Functions / FCM are unavailable):
/// shows a local heads-up for newly published announcements. Deduped against FCM.
void _startAnnouncementFallbackListener() {
  if (_announcementFallbackSubscription != null) return;
  if (Firebase.apps.isEmpty) return;
  unawaited(() async {
    _lastSeenPublishedAnnouncementId ??= await _readLastSeenAnnouncementId();
    final query = FirebaseFirestore.instance
        .collection('announcements')
        .orderBy('createdAt', descending: true)
        .limit(1);

    var primed = false;
    _announcementFallbackSubscription = query.snapshots().listen((snapshot) async {
      if (snapshot.docs.isEmpty) return;
      final latest = snapshot.docs.first;
      final id = latest.id;
      final data = latest.data();

      // First snapshot only seeds last-seen — do not notify for existing posts.
      if (!primed) {
        primed = true;
        _lastSeenPublishedAnnouncementId = id;
        await _persistLastSeenAnnouncementId(id);
        return;
      }
      if (!LguEventService.shouldNotifyTourists(data)) return;
      if (_lastSeenPublishedAnnouncementId == id) return;
      _lastSeenPublishedAnnouncementId = id;
      await _persistLastSeenAnnouncementId(id);

      final title = (data['title'] as String?)?.trim();
      final content =
          (data['content'] as String?)?.trim() ?? (data['message'] as String?)?.trim() ?? '';
      final safeTitle = (title == null || title.isEmpty) ? 'ATMOS-TRS' : title;
      final safeBody = content.isEmpty ? 'New announcement' : content;

      await _mirrorAnnouncementToUserActivity(
        announcementId: id,
        title: safeTitle,
        body: safeBody,
        type: data['type']?.toString() ?? 'General',
      );
      // Local heads-up when FCM is delayed/unavailable; skipped if FCM already showed.
      if (_localNotificationsReady) {
        await _showAnnouncementHeadsUpLocal(
          announcementId: id,
          title: safeTitle,
          body: safeBody,
        );
      }
      await NotificationBadgeNotifier.instance.refresh();
    }, onError: (e) {
      debugPrint('[Push] announcement fallback listen error: $e');
    });
  }());
}

/// Same heads-up for admin posts saved in `events` (office event form).
void _startEventFallbackListener() {
  if (_eventFallbackSubscription != null) return;
  if (Firebase.apps.isEmpty) return;
  unawaited(() async {
    _lastSeenEventId ??= await _readLastSeenEventId();
    final query = FirebaseFirestore.instance
        .collection('events')
        .orderBy('createdAt', descending: true)
        .limit(1);

    var primed = false;
    _eventFallbackSubscription = query.snapshots().listen((snapshot) async {
      if (snapshot.docs.isEmpty) return;
      final latest = snapshot.docs.first;
      final id = latest.id;
      final data = latest.data();
      if (!primed) {
        primed = true;
        _lastSeenEventId = id;
        await _persistLastSeenEventId(id);
        return;
      }
      if (!LguEventService.shouldNotifyTourists(data)) return;
      if (_lastSeenEventId == id) return;
      _lastSeenEventId = id;
      await _persistLastSeenEventId(id);

      final notificationId = touristEventNotificationId(id);
      final title = (data['title'] as String?)?.trim();
      final content = (data['description'] as String?)?.trim() ??
          (data['content'] as String?)?.trim() ??
          '';
      final safeTitle = (title == null || title.isEmpty) ? 'New event' : title;
      final safeBody = content.isEmpty ? 'A new event was posted.' : content;
      await _mirrorAnnouncementToUserActivity(
        announcementId: notificationId,
        title: safeTitle,
        body: safeBody,
        type: data['eventType']?.toString() ?? data['type']?.toString() ?? 'Event',
      );
      if (_localNotificationsReady) {
        await _showAnnouncementHeadsUpLocal(
          announcementId: notificationId,
          title: safeTitle,
          body: safeBody,
        );
      }
      await NotificationBadgeNotifier.instance.refresh();
    }, onError: (e) {
      debugPrint('[Push] event fallback listen error: $e');
    });
  }());
}

Future<void> _persistLastSeenEventId(String id) async {
  if (id.isEmpty) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kLastSeenEventIdPref, id);
  } catch (_) {}
}

Future<String?> _readLastSeenEventId() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final id = prefs.getString(_kLastSeenEventIdPref);
    if (id == null || id.isEmpty) return null;
    return id;
  } catch (_) {
    return null;
  }
}

/// Unsubscribe on logout (optional).
Future<void> unregisterTouristPushTopic() async {
  if (kIsWeb) return;
  try {
    await _onMessageSubscription?.cancel();
    _onMessageSubscription = null;
    await _announcementFallbackSubscription?.cancel();
    _announcementFallbackSubscription = null;
    await _eventFallbackSubscription?.cancel();
    _eventFallbackSubscription = null;
    _lastSeenPublishedAnnouncementId = null;
    _lastSeenEventId = null;
    _announcementDedupIds.clear();
    await FirebaseMessaging.instance.unsubscribeFromTopic(kGovernorAnnouncementsTopic);
    await FirebaseMessaging.instance.unsubscribeFromTopic(kTourismEventsTopic);
    _touristPushRegistered = false;
  } catch (e) {
    debugPrint('[Push] unsubscribe: $e');
  }
}
