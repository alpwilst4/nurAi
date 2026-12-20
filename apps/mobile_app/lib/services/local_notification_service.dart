import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:learning_domain/learning_domain.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

/// 100% on-device local notification scheduler (zero server dependency).
/// Schedules a 14-day rolling window of up to 3 daily slots (≤ 42 notifications,
/// safely under iOS's 64 pending notification limit) and skips remaining slots
/// for today once the daily 5-question RLL lesson is completed.
final class LocalNotificationService implements LocalNotificationSchedulerPort {
  LocalNotificationService({
    FlutterLocalNotificationsPlugin? plugin,
  }) : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  static const String openLearningTabPayload = 'open_learning_tab';
  static const String _channelId = 'nurai_rll_daily_reminders';
  static const String _channelName = 'Günlük Külliyat Hatırlatmaları';
  static const String _channelDescription =
      'Günlük 5 soruluk Risale-i Nur ders ve seri (streak) hatırlatmaları';
  static const int _baseNotificationId = 1000;
  static const int _maxManagedSlots = 140;

  final FlutterLocalNotificationsPlugin _plugin;
  bool _initialized = false;
  bool _available = true;
  bool _launchedFromLearningNotification = false;

  bool get launchedFromLearningNotification =>
      _launchedFromLearningNotification;

  void consumeLaunchFlag() {
    _launchedFromLearningNotification = false;
  }

  Future<void> initialize({
    required void Function() onOpenLearningTab,
  }) async {
    if (_initialized) return;
    _initialized = true;
    try {
      tz_data.initializeTimeZones();
      final tzName = await _resolveLocalTimezoneName();
      tz.setLocalLocation(tz.getLocation(tzName));

      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      const darwinInit = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );
      const initSettings = InitializationSettings(
        android: androidInit,
        iOS: darwinInit,
        macOS: darwinInit,
      );

      await _plugin.initialize(
        initSettings,
        onDidReceiveNotificationResponse: (response) {
          if (response.payload == openLearningTabPayload) {
            onOpenLearningTab();
          }
        },
      );

      final launchDetails = await _plugin.getNotificationAppLaunchDetails();
      if ((launchDetails?.didNotificationLaunchApp ?? false) &&
          launchDetails?.notificationResponse?.payload ==
              openLearningTabPayload) {
        _launchedFromLearningNotification = true;
      }
    } on MissingPluginException {
      _available = false;
    } on PlatformException {
      _available = false;
    } catch (e) {
      debugPrint('LocalNotificationService init skipped: $e');
      _available = false;
    }
  }

  Future<String> _resolveLocalTimezoneName() async {
    try {
      final raw = await FlutterTimezone.getLocalTimezone()
          .timeout(const Duration(seconds: 3));
      if (raw.trim().isNotEmpty) {
        return raw.trim();
      }
    } catch (_) {
      // Fallback safely to Europe/Istanbul or UTC if device timezone query fails.
    }
    try {
      tz.getLocation('Europe/Istanbul');
      return 'Europe/Istanbul';
    } catch (_) {
      return 'UTC';
    }
  }

  @override
  Future<bool> requestPermission() async {
    if (!_available) return false;
    try {
      if (Platform.isAndroid) {
        final androidImpl = _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        final granted = await androidImpl?.requestNotificationsPermission();
        return granted ?? false;
      }
      if (Platform.isIOS) {
        final iosImpl = _plugin.resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin>();
        final granted = await iosImpl?.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        return granted ?? false;
      }
      if (Platform.isMacOS) {
        final macImpl = _plugin.resolvePlatformSpecificImplementation<
            MacOSFlutterLocalNotificationsPlugin>();
        final granted = await macImpl?.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        return granted ?? false;
      }
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
    return false;
  }

  @override
  Future<void> syncRollingSchedule({
    required NotificationScheduleSettings settings,
    required StreakSnapshot streak,
    required DateTime nowLocal,
    int horizonDays = 14,
  }) async {
    if (!_available) return;
    try {
      await _cancelManagedNotifications();
      if (!settings.masterEnabled) return;

      const androidDetails = AndroidNotificationDetails(
        _channelId,
        _channelName,
        channelDescription: _channelDescription,
        importance: Importance.high,
        priority: Priority.high,
      );
      const darwinDetails = DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      );
      const details = NotificationDetails(
        android: androidDetails,
        iOS: darwinDetails,
        macOS: darwinDetails,
      );

      final clampedDays = horizonDays.clamp(1, 14);
      final location = tz.local;
      final nowTz = tz.TZDateTime.from(nowLocal.toUtc(), location);

      for (var dayOffset = 0; dayOffset < clampedDays; dayOffset++) {
        // Smart cancellation: if today's daily 5-question session is already done,
        // skip all remaining slots for today and resume tomorrow morning.
        if (dayOffset == 0 && streak.completedToday) {
          continue;
        }

        final targetDate = DateTime(
          nowLocal.year,
          nowLocal.month,
          nowLocal.day + dayOffset,
        );

        for (var slotIdx = 0;
            slotIdx < settings.slots.length && slotIdx < 10;
            slotIdx++) {
          final slot = settings.slots[slotIdx];
          if (!slot.enabled) continue;

          final scheduled = tz.TZDateTime(
            location,
            targetDate.year,
            targetDate.month,
            targetDate.day,
            slot.hour.clamp(0, 23),
            slot.minute.clamp(0, 59),
          );

          if (!scheduled.isAfter(nowTz)) continue;

          final notifId = _baseNotificationId + (dayOffset * 10) + slotIdx;
          final body = _resolveBody(slot, streak);

          await _plugin.zonedSchedule(
            notifId,
            slot.titleTr,
            body,
            scheduled,
            details,
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
            payload: openLearningTabPayload,
          );
        }
      }
    } on MissingPluginException {
      _available = false;
    } catch (e) {
      debugPrint('LocalNotificationService schedule error: $e');
    }
  }

  @override
  Future<void> cancelAll() async {
    if (!_available) return;
    try {
      await _cancelManagedNotifications();
    } on MissingPluginException {
      _available = false;
    } catch (_) {
      // Ignore cleanup failures on unsupported targets.
    }
  }

  Future<void> _cancelManagedNotifications() async {
    final pending = await _plugin.pendingNotificationRequests();
    for (final req in pending) {
      if (req.id >= _baseNotificationId &&
          req.id < _baseNotificationId + _maxManagedSlots) {
        await _plugin.cancel(req.id);
      }
    }
  }

  static String _resolveBody(NotificationSlot slot, StreakSnapshot streak) {
    if (slot.slotId == 'evening' && streak.currentStreak > 0) {
      return '🔥 ${streak.currentStreak} günlük serin devam ediyor — bugünkü 5 soruluk Külliyat dersini tamamlamayı unutma!';
    }
    return slot.bodyTemplateTr;
  }
}
