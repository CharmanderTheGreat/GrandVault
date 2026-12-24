import 'dart:io';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import '../models/vault_entry.dart';

/// Phone notifications for passwords that are 30+ days old.
///
/// 1. Passwords already 30+ days old: one summary notification right when
///    the vault is opened (at most once per day).
/// 2. Passwords not yet due: a notification is scheduled for the exact
///    moment each one turns 30 days old, so it fires even if the app is
///    closed (Android only; survives reboot via the boot receiver).
///
/// Uses the same plugin instance that ClipboardCooldownService.init()
/// already initialised in main(), so no extra init is needed.
class PasswordAgeNotifier {
  static const _maxAgeDays = 30;
  static const _summaryId = 7100;
  static const _scheduledIdBase = 20000;
  static const _scheduledIdRange = 10000;
  static const _lastSummaryKey = 'pw_age_last_summary_date';

  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _tzReady = false;

  static const _androidDetails = AndroidNotificationDetails(
    'password_age',
    'Password age reminders',
    channelDescription: 'Reminds you to change passwords older than 30 days',
    importance: Importance.high,
    priority: Priority.high,
    visibility: NotificationVisibility.private,
  );

  static const _details = NotificationDetails(android: _androidDetails);

  /// Call after the entries are loaded/decrypted (e.g. in the vault list).
  static Future<void> sync(List<VaultEntry> entries) async {
    if (!(Platform.isAndroid || Platform.isWindows)) return;
    try {
      final now = DateTime.now();
      final due = <VaultEntry>[];
      final upcoming = <VaultEntry>[];

      for (final e in entries) {
        if (e.id == null) continue;
        final dueAt = e.lastPasswordChange.add(const Duration(days: _maxAgeDays));
        if (!dueAt.isAfter(now)) {
          due.add(e);
        } else {
          upcoming.add(e);
        }
      }

      await _showSummaryIfNeeded(due);
      if (Platform.isAndroid) await _scheduleUpcoming(upcoming);
    } catch (_) {
      // Notifications are best-effort; never break the vault because of them.
    }
  }

  static Future<void> _showSummaryIfNeeded(List<VaultEntry> due) async {
    if (due.isEmpty) {
      await _plugin.cancel(id: _summaryId);
      return;
    }

    final prefs = await SharedPreferences.getInstance();
    final today = DateTime.now().toIso8601String().substring(0, 10);
    if (prefs.getString(_lastSummaryKey) == today) return;

    final body = due.length == 1
        ? '${due.first.label} password is 30+ days old. Time to change it.'
        : '${due.length} passwords are 30+ days old. Time to change them.';

    await _plugin.show(
      id: _summaryId,
      title: 'Change your passwords',
      body: body,
      notificationDetails: _details,
    );
    await prefs.setString(_lastSummaryKey, today);
  }

  static Future<void> _scheduleUpcoming(List<VaultEntry> upcoming) async {
    if (!_tzReady) {
      tzdata.initializeTimeZones();
      _tzReady = true;
    }

    // Clear our previously scheduled reminders, then re-create them so
    // changed/deleted passwords don't leave stale notifications behind.
    final pending = await _plugin.pendingNotificationRequests();
    for (final p in pending) {
      if (p.id >= _scheduledIdBase && p.id < _scheduledIdBase + _scheduledIdRange) {
        await _plugin.cancel(id: p.id);
      }
    }

    for (final e in upcoming) {
      final dueAt = e.lastPasswordChange.add(const Duration(days: _maxAgeDays));
      final id = _scheduledIdBase + (e.id!.hashCode.abs() % _scheduledIdRange);
      await _plugin.zonedSchedule(
        id: id,
        title: 'Change your password',
        body: '${e.label} password is now 30 days old. Time to change it.',
        scheduledDate: tz.TZDateTime.from(dueAt, tz.UTC),
        notificationDetails: _details,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
    }
  }
}
