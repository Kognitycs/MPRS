import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:mprs_android/core/constants/app_colors.dart';
import 'package:mprs_android/model/admin_user_count_model.dart';
import 'package:mprs_android/service/admin_booking_counts_service.dart';
import 'package:mprs_android/service/admin_user_count_service.dart';
import 'package:mprs_android/widget/inline_dropdown_overlay.dart';

/// All, Admin, External, VIP, and VVIP counts plus the user pie.
class AdminUserCountSection extends StatefulWidget {
  final int refreshNonce;

  const AdminUserCountSection({super.key, this.refreshNonce = 0});

  @override
  State<AdminUserCountSection> createState() => _AdminUserCountSectionState();
}

class _AdminUserCountSectionState extends State<AdminUserCountSection> {
  static const _filters = ['All time', 'This week', 'This month', 'This year'];
  static const _admin = Color(0xFFBFDBFE);
  static const _internal = Color(0xFFE9D5FF);
  static const _external = Color(0xFFBAE6FD);
  static const _vip = Color(0xFFFECACA);
  static const _vvip = Color(0xFFFED7AA);
  static const _adminIcon = Color(0xFF3B82F6);
  static const _internalIcon = Color(0xFF7C3AED);
  static const _externalIcon = Color(0xFF0284C7);
  static const _vipIcon = Color(0xFFEF4444);
  static const _vvipIcon = Color(0xFFEA580C);

  final _format = NumberFormat('#,###');
  AdminUserCountResult _summary = AdminUserCountResult.empty;
  AdminUserCountResult _chart = AdminUserCountResult.empty;
  bool _summaryLoading = true;
  bool _chartLoading = true;
  int _summaryGen = 0;
  int _chartGen = 0;
  String _filter = 'All time';

  @override
  void initState() {
    super.initState();
    _load(summary: true, chart: true);
  }

  @override
  void didUpdateWidget(covariant AdminUserCountSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshNonce != widget.refreshNonce) {
      _load(summary: true, chart: true);
    }
  }

  /// Cards stay on all-time totals. [chart] follows the Users filter.
  Future<void> _load({required bool summary, required bool chart}) async {
    if (!summary && !chart) return;
    setState(() {
      if (summary) _summaryLoading = true;
      if (chart) _chartLoading = true;
    });

    final period = ReachAnalyticsPeriod.fromLabel(_filter);
    final summaryGen = summary ? ++_summaryGen : _summaryGen;
    final chartGen = chart ? ++_chartGen : _chartGen;
    if (summary && chart && period == ReachAnalyticsPeriod.allTime) {
      final counts = await AdminUserCountService.load(refreshRoster: true);
      if (!mounted) return;
      setState(() {
        if (summaryGen == _summaryGen) {
          _summary = counts;
          _summaryLoading = false;
        }
        if (chartGen == _chartGen) {
          _chart = counts;
          _chartLoading = false;
        }
      });
      return;
    }

    if (summary) {
      final counts = await AdminUserCountService.load();
      if (!mounted || summaryGen != _summaryGen) return;
      setState(() {
        _summary = counts;
        _summaryLoading = false;
      });
    }
    if (chart) {
      final counts = await AdminUserCountService.load(
        period: period,
        refreshRoster: summary,
      );
      if (!mounted || chartGen != _chartGen) return;
      setState(() {
        _chart = counts;
        _chartLoading = false;
      });
    }
  }

  String _text(int value, {required bool loading}) =>
      loading ? '—' : _format.format(value);

  @override
  Widget build(BuildContext context) {
    final slices = <_UserSlice>[
      _UserSlice('Admin', _chart.adminUsers, _admin),
      _UserSlice('Internal', _chart.internalUsers, _internal),
      _UserSlice('External', _chart.externalUsers, _external),
      _UserSlice('VIP', _chart.vipUsers, _vip),
      _UserSlice('VVIP', _chart.vvipUsers, _vvip),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: _card('All user', _summary.allUsers, Icons.group, const Color(0xFFDDE6FF), _adminIcon)),
            const SizedBox(width: 12),
            Expanded(child: _card('Admin', _summary.adminUsers, Icons.admin_panel_settings_outlined, const Color(0xFFE8F0FE), _adminIcon)),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: _card('External', _summary.externalUsers, Icons.person_outline, const Color(0xFFE8F1FB), _externalIcon)),
            const SizedBox(width: 12),
            Expanded(child: _card('VIP', _summary.vipUsers, Icons.groups_3, const Color(0xFFFFE4E4), _vipIcon)),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: _card('VVIP', _summary.vvipUsers, Icons.workspace_premium_outlined, const Color(0xFFFFF1E8), _vvipIcon)),
            const SizedBox(width: 12),
            Expanded(child: _card('Internal', _summary.internalUsers, Icons.badge_outlined, const Color(0xFFF3E8FF), _internalIcon)),
          ],
        ),
        const SizedBox(height: 10),
        _pie(slices),
      ],
    );
  }

  Widget _card(String title, int value, IconData icon, Color background, Color color) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE4E7EC)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(fontSize: 13, color: Colors.black87),
                ),
              ),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: background, shape: BoxShape.circle),
                child: Icon(icon, size: 18, color: color),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _text(value, loading: _summaryLoading),
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  Widget _pie(List<_UserSlice> slices) {
    final drawn = slices.where((slice) => slice.count > 0).toList();
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE4E7EC)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Users',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
              ),
              SizedBox(
                width: 130,
                child: InlineDropdownOverlay(
                  key: ValueKey(_filter),
                  items: _filters,
                  selectedItem: _filter,
                  onChanged: (value) {
                    if (_filter == value) return;
                    setState(() => _filter = value);
                    _load(summary: false, chart: true);
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _chartLoading
              ? const SizedBox(
                  height: 180,
                  child: Center(child: CircularProgressIndicator()),
                )
              : SizedBox(
                  height: 180,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      PieChart(
                        PieChartData(
                          centerSpaceRadius: 48,
                          sectionsSpace: 2,
                          sections: drawn.isEmpty
                              ? [
                                  PieChartSectionData(
                                    color: const Color(0xFFE8EEF6),
                                    value: 1,
                                    title: '',
                                    radius: 42,
                                  ),
                                ]
                              : drawn
                                  .map(
                                    (slice) => PieChartSectionData(
                                      color: slice.color,
                                      value: slice.count.toDouble(),
                                      title: '',
                                      radius: 46,
                                    ),
                                  )
                                  .toList(),
                        ),
                      ),
                      Text(
                        _text(_chart.allUsers, loading: _chartLoading),
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 16,
            runSpacing: 8,
            children: [
              for (final slice in slices)
                _legend(slice.label, slice.count, slice.color),
            ],
          ),
        ],
      ),
    );
  }

  Widget _legend(String title, int count, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CircleAvatar(radius: 5, backgroundColor: color),
        const SizedBox(width: 6),
        Text(
          '$title ${_text(count, loading: _chartLoading)}',
          style: const TextStyle(color: Colors.black54, fontSize: 12),
        ),
      ],
    );
  }
}

class _UserSlice {
  final String label;
  final int count;
  final Color color;

  const _UserSlice(this.label, this.count, this.color);
}
