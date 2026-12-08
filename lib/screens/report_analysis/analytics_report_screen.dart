import 'dart:convert';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:mprs_android/controller/booking_controller.dart';
import 'package:mprs_android/controller/saved_quotations_controller.dart';
import 'package:mprs_android/core/auth_data_helper.dart';
import 'package:mprs_android/core/constants/api_constants.dart';
import 'package:mprs_android/core/constants/app_colors.dart';
import 'package:mprs_android/screens/home_screen/home_overview.dart';
import 'package:mprs_android/screens/report_analysis/admin_user_count_section.dart';
import 'package:mprs_android/model/port_model.dart';
import 'package:mprs_android/service/http_client_helper.dart';
import 'package:mprs_android/service/port_service.dart';
import 'package:mprs_android/service/internal_home_stats_service.dart';
import 'package:mprs_android/service/sales_account_directory.dart';
import 'package:mprs_android/widget/common_appbar.dart';
class AnalyticsReportScreen extends StatefulWidget {
  const AnalyticsReportScreen({super.key});

  @override
  State<AnalyticsReportScreen> createState() => _AnalyticsReportScreenState();
}

class _AnalyticsReportScreenState extends State<AnalyticsReportScreen> {
  // ---------- Routes ----------
  List<Map<String, dynamic>> routeData = [];
  bool isRouteLoading = false;
  String _selectedOrigin = '';
  String _selectedDestination = '';
  List<PortModel> _allPorts = [];

  int _userCountNonce = 0;
  final _countNumberFormat = NumberFormat('#,###');

  bool get _isInternalSalesUser =>
      AuthDataHelper.getUserType().toLowerCase().trim() == 'internal';

  InternalHomeStats _internalStats = InternalHomeStats.empty;
  bool _internalLoading = false;
  String _taggedAccountLabel = '';
  List<Map<String, dynamic>> _internalRouteData = [];

  @override
  void initState() {
    super.initState();
    _loadPorts();
    if (_isInternalSalesUser) {
      _loadInternalAnalytics();
    } else {
      _fetchRouteReports();
    }
  }

  Future<void> _loadInternalAnalytics() async {
    setState(() => _internalLoading = true);
    try {
      final stats =
          await InternalHomeStatsService.load(refreshBookings: true);
      final tagged =
          await SalesAccountDirectory.labeledTaggedAccountForInternalProfile();
      final routes =
          await InternalHomeStatsService.loadTopSearchRoutesForInternal(
            portfolioQuotes: stats.portfolioQuotes,
          );
      if (!mounted) return;
      setState(() {
        _internalStats = stats;
        _taggedAccountLabel = tagged;
        _internalRouteData = routes;
      });
    } finally {
      if (mounted) setState(() => _internalLoading = false);
    }
  }

  String _formatCount(int value, {required bool loading}) =>
      loading ? '—' : _countNumberFormat.format(value);

  Future<void> _loadPorts() async {
    final result = await PortService.getAllPorts();
    if (result?.data != null && mounted) {
      setState(() => _allPorts = result!.data!);
    }
  }

  @override
  void dispose() {
    super.dispose();
  }

  // ─────────────────────────────────────────
  // ROUTE REPORT API
  // ─────────────────────────────────────────
  Future<void> _fetchRouteReports({String? origin, String? destination}) async {
    setState(() => isRouteLoading = true);
    try {
      final params = <String>[];
      if (origin != null && origin.trim().isNotEmpty) {
        params.add('origin=${Uri.encodeComponent(origin.trim())}');
      }
      if (destination != null && destination.trim().isNotEmpty) {
        params.add('destination=${Uri.encodeComponent(destination.trim())}');
      }
      final url =
          params.isEmpty
              ? ApiConstants.searchReports
              : '${ApiConstants.searchReports}?${params.join('&')}';

      final response = await HttpClientHelper.getWithBearer(
        url,
        AuthDataHelper.getToken(),
      );

      debugPrint('Route report status: ${response.statusCode}');
      debugPrint('Route report data: ${response.data}');

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.data);

        // Support: array at root, or wrapped under any of these keys
        List raw = [];
        if (decoded is List) {
          raw = decoded;
        } else if (decoded is Map) {
          raw =
              decoded['records'] ??
              decoded['data'] ??
              decoded['routes'] ??
              decoded['result'] ??
              decoded['results'] ??
              [];
        }

        debugPrint('Route report raw count: ${raw.length}');

        // Group by "Origin → Destination" and count occurrences
        final Map<String, int> grouped = {};
        for (final item in raw) {
          final originName =
              (item['Origin_Port__r']?['Name'] ?? '').toString().trim();
          final destName =
              (item['Destination_Port__r']?['Name'] ?? '').toString().trim();
          if (originName.isEmpty && destName.isEmpty) continue;
          final label =
              (originName.isNotEmpty && destName.isNotEmpty)
                  ? '$originName → $destName'
                  : (originName.isNotEmpty ? originName : destName);
          grouped[label] = (grouped[label] ?? 0) + 1;
        }

        setState(() {
          routeData =
              grouped.entries
                  .map((e) => {'label': e.key, 'count': e.value})
                  .toList();
          routeData.sort(
            (a, b) => (b['count'] as int).compareTo(a['count'] as int),
          );
        });
      }
    } catch (e) {
      debugPrint('Route report error: $e');
    } finally {
      setState(() => isRouteLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: CommonAppBar(title: "Analytics & Report"),
      body: RefreshIndicator(
        color: AppColors.main,
        onRefresh:
            _isInternalSalesUser
                ? _loadInternalAnalytics
                : () async {
                  setState(() => _userCountNonce++);
                  await _fetchRouteReports(
                    origin: _selectedOrigin,
                    destination: _selectedDestination,
                  );
                },
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child:
                _isInternalSalesUser
                    ? _buildInternalAnalyticsBody()
                    : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AdminUserCountSection(refreshNonce: _userCountNonce),
              const SizedBox(height: 10),
              _topReachRout(),
              const SizedBox(height: 10),
              _buildActivityChart(),
              const SizedBox(height: 20),
            ],
          ),
          ),
        ),
      ),
    );
  }

  Widget _buildInternalAnalyticsBody() {
    if (_internalLoading && _internalStats == InternalHomeStats.empty) {
      return const Padding(
        padding: EdgeInsets.only(top: 120),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    final tiers = _internalStats.customerTiers;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: userStatCard(
                title: 'All user',
                value: _formatCount(
                  _internalStats.accountCount,
                  loading: _internalLoading,
                ),
                icon: Icons.group,
                iconBgColor: const Color(0xFFDDE6FF),
                iconColor: const Color(0xFF6479FF),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: userStatCard(
                title: 'VIP user',
                value: _formatCount(tiers.vip, loading: _internalLoading),
                icon: Icons.groups_3,
                iconBgColor: const Color(0xFFFFE4E4),
                iconColor: const Color(0xFFFF4A4A),
              ),
            ),
          ],
        ),
        if (_taggedAccountLabel.isNotEmpty &&
            _taggedAccountLabel != 'None') ...[
          const SizedBox(height: 8),
          Text(
            'Tagged account: $_taggedAccountLabel',
            style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
          ),
        ],
        const SizedBox(height: 6),
        Text(
          'Assigned accounts (OwnerId portfolio): Normal ${tiers.normal}, '
          'VIP ${tiers.vip}, VVIP ${tiers.vvip}',
          style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
        ),
        const SizedBox(height: 10),
        _buildInternalQuotesBookingsPie(),
        const SizedBox(height: 10),
        _topReachRout(internalMode: true),
        const SizedBox(height: 20),
      ],
    );
  }

  static const _pieDraftLight = Color(0xFFBBDEFB);
  static const _pieAcceptedLight = Color(0xFFC8E6C9);
  static const _pieBookedLight = Color(0xFFFFE0B2);

  Widget _buildInternalQuotesBookingsPie() {
    final draft = _internalStats.openQuoteCount.toDouble();
    final accepted = _internalStats.acceptedQuoteCount.toDouble();
    final booked = _internalStats.orderCount.toDouble();
    final total = draft + accepted + booked;
    final loading = _internalLoading;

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
          const Text(
            'Portfolio activity',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
          Text(
            'Draft & accepted quotes and booked orders (your accounts)',
            style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
          ),
          const SizedBox(height: 20),
          loading
              ? const SizedBox(
                height: 200,
                child: Center(child: CircularProgressIndicator()),
              )
              : SizedBox(
                height: 200,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    PieChart(
                      PieChartData(
                        centerSpaceRadius: 50,
                        sectionsSpace: 2,
                        sections:
                            total <= 0
                                ? [
                                  PieChartSectionData(
                                    color: AppColors.lightGrey,
                                    value: 1,
                                    title: '',
                                    radius: 50,
                                  ),
                                ]
                                : [
                                  PieChartSectionData(
                                    color: _pieDraftLight,
                                    value: draft == 0 ? 0.0001 : draft,
                                    title: '',
                                    radius: 50,
                                  ),
                                  PieChartSectionData(
                                    color: _pieAcceptedLight,
                                    value: accepted == 0 ? 0.0001 : accepted,
                                    title: '',
                                    radius: 50,
                                  ),
                                  PieChartSectionData(
                                    color: _pieBookedLight,
                                    value: booked == 0 ? 0.0001 : booked,
                                    title: '',
                                    radius: 50,
                                  ),
                                ],
                      ),
                    ),
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _formatCount(total.toInt(), loading: loading),
                          style: const TextStyle(
                            fontSize: 23,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          const SizedBox(height: 20),
          Center(
            child: Wrap(
              spacing: 20,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                _reachLegend(
                  'Draft quotes',
                  _formatCount(_internalStats.openQuoteCount, loading: loading),
                  _pieDraftLight,
                ),
                _reachLegend(
                  'Accepted quotes',
                  _formatCount(
                    _internalStats.acceptedQuoteCount,
                    loading: loading,
                  ),
                  _pieAcceptedLight,
                ),
                _reachLegend(
                  'Booked',
                  _formatCount(_internalStats.orderCount, loading: loading),
                  _pieBookedLight,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActivityChart() {
    if (!Get.isRegistered<BookingController>(tag: 'all_bookings')) {
      Get.put(BookingController(), tag: 'all_bookings');
    }
    if (!Get.isRegistered<SavedQuotationsController>()) {
      Get.put(SavedQuotationsController());
    }
    return GetBuilder<BookingController>(
      tag: 'all_bookings',
      builder: (bookings) {
        return GetBuilder<SavedQuotationsController>(
          builder: (quotes) {
            final stats = HomeTodayStats.from(
              bookings: bookings,
              quotes: quotes,
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Your activity',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                AccountActivityChart(stats: stats),
              ],
            );
          },
        );
      },
    );
  }

  Widget _topReachRout({bool internalMode = false}) {
    final rows = internalMode ? _internalRouteData : routeData;
    final routeLoading = internalMode ? _internalLoading : isRouteLoading;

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
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                internalMode ? 'Top Search Routes' : 'Top Reached Routes',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
              // SizedBox(
              //   width: 120,
              //   child: InlineDropdownOverlay(
              //     items: ["This week", "2025", "2024", "2023"],
              //     selectedItem: "This week",
              //     onChanged: (value) {},
              //   ),
              // ),
            ],
          ),
          if (!internalMode) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _portPickerField(
                    hint: 'Origin',
                    value: _selectedOrigin,
                    onTap: () => _openPortPicker(isOrigin: true),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _portPickerField(
                    hint: 'Destination',
                    value: _selectedDestination,
                    onTap: () => _openPortPicker(isOrigin: false),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.main,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed:
                      () => _fetchRouteReports(
                        origin: _selectedOrigin,
                        destination: _selectedDestination,
                      ),
                  child: const Text(
                    'Search',
                    style: TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ),
              ],
            ),
          ],
          SizedBox(height: internalMode ? 12 : 16),
          routeLoading
              ? const SizedBox(
                height: 100,
                child: Center(child: CircularProgressIndicator()),
              )
              : rows.isEmpty
              ? Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 30),
                  child: Text(
                    internalMode
                        ? 'No top search rates for your accounts yet'
                        : 'No route data available',
                    style: const TextStyle(color: Colors.grey),
                  ),
                ),
              )
              : Column(
                children:
                    (internalMode ? rows : rows.take(7))
                        .map((route) {
                          final count = route['count'] as int;
                          final label = route['label'] as String;
                          if (internalMode) {
                            return _internalSearchRouteRow(label, count);
                          }
                          return _routeBar(label, count);
                        })
                        .toList(),
              ),
        ],
      ),
    );
  }

  Widget _internalSearchRouteRow(String label, int count) {
    final arrow = ' → ';
    final idx = label.indexOf(arrow);
    final origin =
        idx >= 0 ? label.substring(0, idx).trim() : label.trim();
    final destination =
        idx >= 0 ? label.substring(idx + arrow.length).trim() : '';

    final routeTextStyle = TextStyle(
      fontSize: 13,
      color: Colors.grey.shade800,
      fontWeight: FontWeight.w500,
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child:
                destination.isEmpty
                    ? Text(
                      origin,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: routeTextStyle,
                    )
                    : Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 4,
                      runSpacing: 2,
                      children: [
                        Text(origin, style: routeTextStyle),
                        Icon(
                          Icons.arrow_forward,
                          size: 14,
                          color: Colors.grey.shade500,
                        ),
                        Text(destination, style: routeTextStyle),
                      ],
                    ),
          ),
          const SizedBox(width: 8),
          Text(
            count.toString(),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Colors.grey.shade700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _routeBar(String label, int count) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: Color(0xFF344054),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Container(
            width: 28,
            height: 3,
            decoration: BoxDecoration(
              color: const Color(0xFFBFDBFE),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            count.toString(),
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Color(0xFF344054),
            ),
          ),
        ],
      ),
    );
  }

  Widget userStatCard({
    required String title,
    required String value,
    required IconData icon,
    required Color iconBgColor,
    required Color iconColor,
  }) {
    return Container(
      width: 180,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE4E7EC)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                title,
                style: const TextStyle(fontSize: 14, color: Colors.black87),
              ),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: iconBgColor,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 22, color: iconColor),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            value,
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }

  Widget _reachLegend(String title, String value, Color color) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: const TextStyle(color: Colors.black54, fontSize: 20),
        ),
        const SizedBox(width: 6),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(radius: 6, backgroundColor: color),
            const SizedBox(width: 6),
            Text(
              title,
              style: const TextStyle(color: Colors.black54, fontSize: 12),
            ),
          ],
        ),
      ],
    );
  }

  Widget _legend(String title, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CircleAvatar(radius: 6, backgroundColor: color),
        const SizedBox(width: 6),
        Text(
          title,
          style: const TextStyle(color: Colors.black54, fontSize: 12),
        ),
      ],
    );
  }

  // ─────────────────────────────────────────
  // PORT PICKER HELPERS
  // ─────────────────────────────────────────
  Widget _portPickerField({
    required String hint,
    required String value,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFE4E7EC)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                value.isEmpty ? hint : value,
                style: TextStyle(
                  fontSize: 13,
                  color: value.isEmpty ? Colors.grey : Colors.black87,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 18,
              color: Colors.grey,
            ),
          ],
        ),
      ),
    );
  }

  void _openPortPicker({required bool isOrigin}) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder:
          (_) => _PortPickerSheet(
            ports: _allPorts,
            onSelected: (portName) {
              setState(() {
                if (isOrigin) {
                  _selectedOrigin = portName;
                } else {
                  _selectedDestination = portName;
                }
              });
            },
          ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Port picker bottom sheet with local search
// ─────────────────────────────────────────────────────────────────────────────
class _PortPickerSheet extends StatefulWidget {
  final List<PortModel> ports;
  final ValueChanged<String> onSelected;

  const _PortPickerSheet({required this.ports, required this.onSelected});

  @override
  State<_PortPickerSheet> createState() => _PortPickerSheetState();
}

class _PortPickerSheetState extends State<_PortPickerSheet> {
  final _searchCtrl = TextEditingController();
  List<PortModel> _filtered = [];

  @override
  void initState() {
    super.initState();
    _filtered = widget.ports;
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearch(String query) {
    final q = query.toLowerCase().trim();
    setState(() {
      _filtered =
          q.isEmpty
              ? widget.ports
              : widget.ports
                  .where((p) => (p.name ?? '').toLowerCase().contains(q))
                  .toList();
    });
  }

  @override
  Widget build(BuildContext context) {
    final screenHeight = MediaQuery.of(context).size.height;
    return Container(
      height: screenHeight * 0.85,
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        children: [
          // Drag handle
          Container(
            margin: const EdgeInsets.only(top: 10, bottom: 6),
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.grey.shade300,
              borderRadius: BorderRadius.circular(4),
            ),
          ),

          // Header
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              children: [
                const Text(
                  'Select Port',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),

          // Search field
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _searchCtrl,
              onChanged: _onSearch,
              decoration: InputDecoration(
                hintText: 'Search port...',
                hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 13),
                prefixIcon: Icon(
                  Icons.search,
                  color: Colors.grey.shade400,
                  size: 20,
                ),
                suffixIcon:
                    _searchCtrl.text.isNotEmpty
                        ? IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            _onSearch('');
                          },
                        )
                        : null,
                filled: true,
                fillColor: Colors.grey.shade50,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: Colors.grey.shade200),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: Colors.grey.shade200),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(
                    color: AppColors.main,
                    width: 1.5,
                  ),
                ),
              ),
            ),
          ),

          const SizedBox(height: 8),
          const Divider(height: 1),

          // List
          Expanded(
            child:
                _filtered.isEmpty
                    ? Center(
                      child: Text(
                        'No ports found',
                        style: TextStyle(color: Colors.grey.shade500),
                      ),
                    )
                    : ListView.separated(
                      padding: const EdgeInsets.only(bottom: 24),
                      itemCount: _filtered.length,
                      separatorBuilder:
                          (_, __) => const Divider(
                            height: 1,
                            indent: 16,
                            endIndent: 16,
                          ),
                      itemBuilder: (_, i) {
                        final port = _filtered[i];
                        final name = port.name ?? '';
                        return ListTile(
                          title: Text(
                            name,
                            style: const TextStyle(fontSize: 13),
                          ),
                          subtitle:
                              port.country != null
                                  ? Text(
                                    port.country!,
                                    style: const TextStyle(fontSize: 11),
                                  )
                                  : null,
                          trailing: const Icon(
                            Icons.chevron_right,
                            color: Colors.grey,
                            size: 18,
                          ),
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 2,
                          ),
                          onTap: () {
                            widget.onSelected(name);
                            Navigator.pop(context);
                          },
                        );
                      },
                    ),
          ),
        ],
      ),
    );
  }
}
