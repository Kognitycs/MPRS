import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:mprs_android/core/auth_data_helper.dart';
import 'package:mprs_android/core/constants/api_constants.dart';
import 'package:mprs_android/model/admin_user_count_model.dart';
import 'package:mprs_android/model/all_users_response.dart';
import 'package:mprs_android/service/admin_booking_counts_service.dart';
import 'package:mprs_android/service/http_client_helper.dart';

/// Same user totals for admin home and Reports & Analytics.
class AdminUserCountService {
  static List<_AddedUser>? _roster;
  static Future<List<_AddedUser>>? _rosterLoad;

  static Future<AdminUserCountResult> load({
    ReachAnalyticsPeriod period = ReachAnalyticsPeriod.allTime,
    bool refreshRoster = false,
  }) async {
    if (period != ReachAnalyticsPeriod.allTime) {
      return _addedInPeriod(period, refresh: refreshRoster);
    }
    if (refreshRoster) {
      _roster = null;
      _rosterLoad = null;
    }
    final results = await Future.wait([
      _count(),
      _count(userType: 'Admin'),
      _count(userType: 'Internal'),
      _count(userType: 'External'),
      _count(userType: 'VIP'),
      _count(userType: 'VVIP'),
    ]);

    final apiAll = results[0];
    final admin = results[1];
    final internal = results[2];
    final external = results[3];
    final vip = results[4];
    final vvip = results[5];
    final roleSum = admin + internal + external + vip + vvip;
    final allUsers = roleSum > apiAll ? roleSum : apiAll;

    debugPrint(
      '👤 User counts (${period.label}): all=$allUsers '
      '(api=$apiAll) admin=$admin internal=$internal '
      'external=$external vip=$vip vvip=$vvip',
    );

    return AdminUserCountResult(
      allUsers: allUsers,
      adminUsers: admin,
      internalUsers: internal,
      externalUsers: external,
      vipUsers: vip,
      vvipUsers: vvip,
    );
  }

  /// Users whose account was created inside [period]. The cards stay on the
  /// all-time totals; only the pie uses this.
  static Future<AdminUserCountResult> _addedInPeriod(
    ReachAnalyticsPeriod period, {
    required bool refresh,
  }) async {
    final from = period.fromDate;
    final to = period.toDate;
    if (from == null || to == null) return load();

    final start = DateTime(from.year, from.month, from.day);
    final end = DateTime(to.year, to.month, to.day, 23, 59, 59, 999);
    final roster = await _loadRoster(refresh: refresh);
    var admin = 0;
    var internal = 0;
    var external = 0;
    var vip = 0;
    var vvip = 0;
    var added = 0;
    for (final user in roster) {
      final created = user.createdAt;
      if (created == null || created.isBefore(start) || created.isAfter(end)) {
        continue;
      }
      added++;
      switch (user.role) {
        case 'admin':
          admin++;
          break;
        case 'internal':
          internal++;
          break;
        case 'external':
          external++;
          break;
        case 'vip':
          vip++;
          break;
        case 'vvip':
          vvip++;
          break;
      }
    }

    debugPrint(
      '👤 Users added (${period.label}): all=$added admin=$admin '
      'internal=$internal external=$external vip=$vip vvip=$vvip',
    );
    return AdminUserCountResult(
      allUsers: added,
      adminUsers: admin,
      internalUsers: internal,
      externalUsers: external,
      vipUsers: vip,
      vvipUsers: vvip,
    );
  }

  static Future<List<_AddedUser>> _loadRoster({required bool refresh}) {
    if (refresh) {
      _roster = null;
      _rosterLoad = null;
    }
    final cached = _roster;
    if (cached != null) return Future.value(cached);
    final existing = _rosterLoad;
    if (existing != null) return existing;
    final run = _fetchRoster();
    _rosterLoad = run;
    return run.then((users) {
      _roster = users;
      return users;
    }).whenComplete(() {
      if (identical(_rosterLoad, run)) _rosterLoad = null;
    });
  }

  static Future<List<_AddedUser>> _fetchRoster() async {
    final token = AuthDataHelper.getToken().trim();
    if (token.isEmpty) return const [];
    final users = <_AddedUser>[];
    final seen = <String>{};
    var page = 1;
    var totalPages = 1;
    while (page <= totalPages && page <= 40) {
      final url = '${ApiConstants.allUsers}?page=$page&limit=100';
      try {
        final response = await HttpClientHelper.getWithBearer(url, token);
        if (response.statusCode < 200 || response.statusCode >= 300) break;
        final decoded = jsonDecode(response.data);
        if (decoded is! Map) break;
        final parsed = AllUsersResponse.fromJson(
          Map<String, dynamic>.from(decoded),
        );
        totalPages = parsed.totalPages <= 0 ? 1 : parsed.totalPages;
        for (final user in parsed.data) {
          if (user.isActive == false) continue;
          final id = (user.userId?.trim().isNotEmpty == true)
              ? user.userId!.trim()
              : (user.id?.trim() ?? '');
          if (id.isNotEmpty && !seen.add(id)) continue;
          users.add(
            _AddedUser(
              role: _role(user.userType),
              createdAt: DateTime.tryParse(user.createdAt?.trim() ?? ''),
            ),
          );
        }
        if (parsed.data.isEmpty) break;
        page++;
      } catch (e) {
        debugPrint('❌ users added roster page $page failed: $e');
        break;
      }
    }
    return users;
  }

  static String _role(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'admin':
      case 'superadmin':
      case 'administrator':
        return 'admin';
      case 'internal':
        return 'internal';
      case 'external':
        return 'external';
      case 'vip':
        return 'vip';
      case 'vvip':
        return 'vvip';
      default:
        return '';
    }
  }

  static Future<int> _count({
    String? userType,
    DateTime? fromDate,
    DateTime? toDate,
  }) async {
    final url = ApiConstants.adminUserCount(
      userType: userType,
      fromDate: fromDate,
      toDate: toDate,
    );
    try {
      final response = await HttpClientHelper.getWithBearer(
        url,
        AuthDataHelper.getToken(),
      );
      if (response.statusCode != 200) return 0;
      final parsed = AdminUserCountResponse.fromJson(
        jsonDecode(response.data),
        userType: userType ?? 'ALL',
      );
      return parsed.count;
    } catch (e) {
      debugPrint('❌ user/count ${userType ?? 'ALL'} failed: $e');
      return 0;
    }
  }
}

class _AddedUser {
  final String role;
  final DateTime? createdAt;

  const _AddedUser({required this.role, required this.createdAt});
}
