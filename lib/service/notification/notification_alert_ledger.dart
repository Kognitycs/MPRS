import 'package:mprs_android/core/auth_data_helper.dart';
import 'package:mprs_android/core/utils/shared_preferences.dart';

/// Remembers which notifications already raised a banner.
///
/// Unread badge state stays separate: an item can be alerted once and still
/// count as unread until the inbox is opened. After reinstall or the first
/// sync, existing inbox rows are recorded here and are not replayed.
class NotificationAlertLedger {
  NotificationAlertLedger._();

  static String _userSuffix() {
    final id = AuthDataHelper.getId().trim();
    if (id.isNotEmpty) return id;
    final mobile = AuthDataHelper.getMobile().trim();
    if (mobile.isNotEmpty) return 'm_$mobile';
    return 'anon';
  }

  static String _alertedKey() => 'notification_alerted_ids_v1_${_userSuffix()}';

  static String _baselineKey() =>
      'notification_alert_baseline_v1_${_userSuffix()}';

  static String _catchUpKey() =>
      'notification_alert_catchup_v1_${_userSuffix()}';

  /// False until the first inbox sync has recorded existing notifications.
  static bool get catchUpDone => PreferenceUtils.getBool(_catchUpKey());

  static Future<void> markCatchUpDone() async {
    await PreferenceUtils.setBool(_catchUpKey(), true);
  }

  static Set<String> loadAlerted() =>
      PreferenceUtils.getStringList(_alertedKey()).toSet();

  static bool isAlerted(String key) {
    final id = key.trim();
    if (id.isEmpty) return true;
    return loadAlerted().contains(id);
  }

  static Future<void> markAlerted(Iterable<String> keys) async {
    final next = loadAlerted();
    var changed = false;
    for (final key in keys) {
      final id = key.trim();
      if (id.isEmpty) continue;
      if (next.add(id)) changed = true;
    }
    if (!changed) return;
    await PreferenceUtils.setStringList(_alertedKey(), next.toList());
  }

  /// First moment this install may raise a banner. Older items stay inbox-only.
  static Future<DateTime> ensureBaseline() async {
    final existing = DateTime.tryParse(
      PreferenceUtils.getString(_baselineKey()),
    );
    if (existing != null) return existing;
    final now = DateTime.now();
    await PreferenceUtils.setString(_baselineKey(), now.toIso8601String());
    return now;
  }

  static DateTime? baselineOrNull() {
    return DateTime.tryParse(PreferenceUtils.getString(_baselineKey()));
  }

  /// True only for a notification that has not already bannered and is not
  /// older than the install baseline.
  static bool shouldBanner({
    required String key,
    required DateTime eventTime,
  }) {
    if (isAlerted(key)) return false;
    final baseline = baselineOrNull();
    if (baseline == null) return false;
    // A live push can be stamped a little before the local baseline.
    final earliest = baseline.subtract(const Duration(minutes: 2));
    return !eventTime.isBefore(earliest);
  }

  static int stableTrayId(String key) {
    var hash = 0;
    for (final unit in key.codeUnits) {
      hash = 0x1fffffff & (hash * 31 + unit);
    }
    return hash == 0 ? 1 : hash;
  }
}
