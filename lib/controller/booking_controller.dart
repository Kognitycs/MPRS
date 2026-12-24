import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../core/auth_data_helper.dart';
import '../core/constants/api_constants.dart';
import '../core/constants/api_provider.dart';
import '../core/constants/base_client.dart';
import '../core/constants/db_helper.dart';
import '../model/booking_detail_model.dart';
import 'package:mprs_android/service/notification/shipment_status_notification_service.dart';
import 'package:mprs_android/service/reserved_quote_store.dart';
import '../model/get_booking_list_model_new.dart';
import '../model/get_shipment_model.dart' as shipment;
import '../model/get_quote_detail_model.dart';
import '../model/order_document_model.dart';
import '../model/saved_quotations_model.dart';
import 'package:mprs_android/service/sales_account_directory.dart';
import 'saved_quotations_controller.dart';

class BookingController extends GetxController {
  static const String homeBookingsTag = 'all_bookings';

  static String controllerTagFor({required bool bookMode}) {
    if (AuthDataHelper.isInternalUser()) return homeBookingsTag;
    if (bookMode) return 'book_tab';
    return 'shipments_tab';
  }

  static BookingController resolveFor({required bool bookMode}) {
    final tag = controllerTagFor(bookMode: bookMode);
    if (Get.isRegistered<BookingController>(tag: tag)) {
      return Get.find<BookingController>(tag: tag);
    }
    return Get.put(BookingController(), tag: tag);
  }

  static String bookingListStatus(Records record) {
    for (final raw in [record.trackingStatusC, record.customStatusC]) {
      final normalized = SavedQuotationsModel.normalizeQuoteListStatus(
        raw?.toString(),
      );
      if (normalized.isNotEmpty) return normalized;
    }
    return '';
  }

  /// App booking rows only. Salesforce list queries already apply
  /// Opportunity.Opp_From_RMS_App__c = true. This covers /user/bookings.
  static bool bookingFromRmsApp(Map<String, dynamic> json) {
    final opportunity = json['Opportunity'] ?? json['opportunity'];
    final candidates = <dynamic>[
      if (opportunity is Map) ...[
        opportunity['Opp_From_RMS_App__c'],
        opportunity['OPP_FROM_RMS_APP__c'],
        opportunity['opp_from_rms_app'],
      ],
      json['Opp_From_RMS_App__c'],
      json['OPP_FROM_RMS_APP__c'],
      json['opp_from_rms_app'],
    ];
    for (final value in candidates) {
      if (value == true) return true;
      final text = value?.toString().trim().toLowerCase();
      if (text == 'true' || text == '1' || text == 'yes') return true;
    }
    return false;
  }

  static bool isBookedOrderRow(Records record) {
    if (Records.isInProgressCustomStatus(record.customStatusC)) return false;

    final status = bookingListStatus(record);
    if (SavedQuotationsModel.isDraftStatus(status)) return false;
    if (SavedQuotationsModel.isPendingStatus(status)) return false;

    final tracking =
        (record.trackingStatusC ?? '').toString().trim().toLowerCase();
    if (tracking == 'reserved' || tracking.contains('draft')) return false;

    if (Records.customStatusText(record.customStatusC).isNotEmpty) {
      return true;
    }

    final id = record.id?.toString().trim() ?? '';
    final quoteId = record.quoteId?.toString().trim() ?? '';
    final orderNo =
        (record.orderNumber ?? record.orderReferenceNumber ?? '')
            .toString()
            .trim();

    if (SavedQuotationsModel.isAcceptedStatus(status) &&
        orderNo.isEmpty &&
        !id.startsWith('801')) {
      return false;
    }

    if (orderNo.isNotEmpty) return true;
    if (id.startsWith('801')) return true;
    if (id.startsWith('0Q0')) return false;
    if (quoteId.isNotEmpty && quoteId == id) return false;

    final booked = record.bookedDateC?.toString().trim() ?? '';
    return booked.isNotEmpty;
  }

  static List<Records> bookedOrderRows(Iterable<Records> source) {
    final seen = <String>{};
    final rows = <Records>[];
    for (final record in source) {
      if (!isBookedOrderRow(record)) continue;
      final id = record.id?.toString().trim() ?? '';
      final key =
          id.isNotEmpty
              ? id
              : '${record.orderNumber ?? ''}|${record.quoteId ?? ''}';
      if (!seen.add(key)) continue;
      rows.add(record);
    }
    return rows;
  }

  void _retainBookedOrdersOnly() {
    allBookings = Records.sortNewestFirst(bookedOrderRows(allBookings));
    filteredBookings = List<Records>.from(allBookings);
  }

  /// Booked / confirmed shipments tab.
  RxBool isBookedLoading = false.obs;

  /// In Progress tab and Saved Quotations (quotations) tab.
  RxBool isInProgressLoading = false.obs;

  /// Booking detail screen fetch only.
  RxBool isLoading = false.obs;

  String errorMessage = '';
  String selectedFilter = 'All';
  String lastSearchQuery = '';

  /// True when the booked-shipments request failed (home can fall back to sample stats).
  bool confirmedLoadFailed = false;

  /// True when the in-progress shipments request failed.
  bool inProgressLoadFailed = false;

  List<Records> allBookings = [];
  List<Records> filteredBookings = [];

  /// Orders whose CreatedDate is today. Empty until [loadTodayBookings] finishes.
  List<Records> todayBookings = [];
  bool todayBookingsReady = false;

  static final Map<String, SavedQuotationsModel> _cargoQuoteCache = {};

  static void clearCargoQuoteCache() => _cargoQuoteCache.clear();

  Future<void> _fillBookedCargoFromQuotes(List<Records> bookings) async {
    if (bookings.isEmpty) return;
    try {
      if (!Get.isRegistered<SavedQuotationsController>()) {
        Get.put(SavedQuotationsController());
      }
      final quotes = Get.find<SavedQuotationsController>();
      if (quotes.quotesList.isEmpty) {
        await quotes.fetchSavedQuotes();
      }
      final byId = <String, SavedQuotationsModel>{
        for (final quote in quotes.quotesList)
          if ((quote.id ?? '').trim().isNotEmpty) quote.id!.trim(): quote,
      };
      for (final booking in bookings) {
        _applyQuoteCargo(
          booking,
          _matchQuote(booking, byId, quotes.quotesList),
        );
      }

      final pending = <Records>[];
      for (final booking in bookings) {
        final quoteId = booking.quoteId?.toString().trim() ?? '';
        final needsCargo =
            _blank(booking.containerSizeC) ||
            _blank(booking.commodityC) ||
            _blank(booking.routingC);
        if (quoteId.isEmpty || !needsCargo) continue;
        pending.add(booking);
      }

      await Future.wait(
        pending.map((booking) async {
          final quoteId = booking.quoteId?.toString().trim() ?? '';
          try {
            final cached = _cargoQuoteCache[quoteId];
            if (cached != null) {
              _applyQuoteCargo(booking, cached);
              return;
            }
            final response = await BaseClient().handleRequest(
              ApiRequest(
                url: ApiConstants.getQuoteContainerFieldsById(quoteId),
                method: DioMethod.get,
              ),
            );
            final parsed = _quoteFromGetData(response);
            if (parsed != null) {
              _cargoQuoteCache[quoteId] = parsed;
              _applyQuoteCargo(booking, parsed);
            }
          } catch (e) {
            debugPrint('Quote cargo lookup skipped for $quoteId: $e');
          }
        }),
      );
    } catch (e) {
      debugPrint('Quote cargo enrich skipped: $e');
    }
  }

  SavedQuotationsModel? _matchQuote(
    Records booking,
    Map<String, SavedQuotationsModel> byId,
    List<SavedQuotationsModel> quotes,
  ) {
    final id = booking.quoteId?.toString().trim() ?? '';
    if (id.isNotEmpty && byId.containsKey(id)) return byId[id];
    final opp = booking.opportunityName?.toString().trim().toLowerCase() ?? '';
    if (opp.isEmpty) return null;
    final hits =
        quotes
            .where(
              (quote) =>
                  (quote.opportunityName ?? '').trim().toLowerCase() == opp,
            )
            .toList();
    if (hits.length == 1) return hits.first;
    return null;
  }

  void _applyQuoteCargo(Records booking, SavedQuotationsModel? quote) {
    if (quote == null) return;
    booking.leadTypeC = _keepOr(booking.leadTypeC, quote.loadType);
    booking.containerTypeC = _keepOr(
      booking.containerTypeC,
      quote.containerType,
    );
    booking.containerSizeC = _keepOr(
      booking.containerSizeC,
      quote.containerSize,
    );
    booking.modeOfShipmentC = _keepOr(
      booking.modeOfShipmentC,
      quote.modeOfShipment,
    );
    booking.commodityC = _keepOr(booking.commodityC, quote.commodity);
    booking.grossWeightC = _keepOr(
      booking.grossWeightC,
      quote.grossWeight?.toString(),
    );
    if ((booking.quoteId?.toString().trim() ?? '').isEmpty &&
        (quote.id ?? '').trim().isNotEmpty) {
      booking.quoteId = quote.id;
    }
  }

  SavedQuotationsModel? _quoteFromGetData(dynamic response) {
    if (response is! Map) return null;
    final map = Map<String, dynamic>.from(response);
    for (final key in ['records', 'data', 'items', 'body']) {
      final value = map[key];
      if (value is List && value.isNotEmpty && value.first is Map) {
        return SavedQuotationsModel.fromJson(
          Map<String, dynamic>.from(value.first as Map),
        );
      }
      if (value is Map) {
        final nested = _quoteFromGetData(value);
        if (nested != null) return nested;
      }
    }
    if (map['Id'] != null || map['Container_Size__c'] != null) {
      return SavedQuotationsModel.fromJson(map);
    }
    return null;
  }

  bool _blank(dynamic value) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty || text == 'null';
  }

  dynamic _keepOr(dynamic current, String? next) {
    final text = current?.toString().trim() ?? '';
    if (text.isNotEmpty && text != 'null') return current;
    final incoming = next?.trim() ?? '';
    if (incoming.isEmpty) return current;
    return incoming;
  }

  Future<void> getConfirmedBookings({
    bool accountScoped = false,
    bool forceRefresh = false,
  }) async {
    if (forceRefresh) {
      ApiProvider().clearListCaches();
      clearCargoQuoteCache();
    }
    isBookedLoading.value = true;
    confirmedLoadFailed = false;
    // Clear immediately so a previous user's bookings are never briefly shown.
    allBookings.clear();
    filteredBookings.clear();
    update();

    try {
      if (AuthDataHelper.isAdminUser() && !accountScoped) {
        final list = Records.sortNewestFirst(
          await ApiProvider().fetchAdminRmsBookedOrders(),
        );
        await _fillBookedCargoFromQuotes(list);
        filteredBookings
          ..clear()
          ..addAll(list);
        allBookings
          ..clear()
          ..addAll(list);
        await _appendReservedQuotes();
        _retainBookedOrdersOnly();
        confirmedLoadFailed = false;
        _mergeTodayWithLoaded();
        update();
        return;
      }

      if (AuthDataHelper.isInternalUser()) {
        await _loadConfirmedBookingsForInternalPortfolio();
        return;
      }

      // Prefer DbHelper; fall back to the separately stored AuthDataHelper key.
      final fromDb = DbHelper().getUserModel()?.accountId?.trim() ?? '';
      final accountId =
          fromDb.isNotEmpty ? fromDb : AuthDataHelper.getAccountId().trim();
      if (accountId.isEmpty) {
        confirmedLoadFailed = true;
        return;
      }

      await _loadConfirmedBookingsForAccount(accountId);
    } catch (e) {
      debugPrint('ERROR : $e');
      try {
        await _appendReservedQuotes();
      } catch (appendError) {
        debugPrint('ERROR appending reserved quotes: $appendError');
      }
      confirmedLoadFailed = allBookings.isEmpty;
    } finally {
      isBookedLoading.value = false;
      update();
    }
  }

  Future<void> _loadConfirmedBookingsForInternalPortfolio() async {
    final portfolioIds = await SalesAccountDirectory.portfolioAccountIdSet();
    if (portfolioIds.isEmpty) {
      debugPrint('⚠️ Internal bookings: OwnerId portfolio is empty');
      confirmedLoadFailed = true;
      return;
    }

    filteredBookings.clear();
    allBookings.clear();
    final seenOrderIds = <String>{};

    final orders = await ApiProvider().fetchPortfolioOrders(portfolioIds);
    for (final booking in orders) {
      if (!isBookedOrderRow(booking)) continue;
      final orderId = booking.id?.toString().trim() ?? '';
      if (orderId.isNotEmpty && !seenOrderIds.add(orderId)) continue;
      filteredBookings.add(booking);
      allBookings.add(booking);
    }

    if (allBookings.isEmpty) {
      await _appendReservedQuotes();
      confirmedLoadFailed = true;
      update();
      return;
    }

    await _fillBookedCargoFromQuotes(allBookings);
    await _appendReservedQuotes();
    _retainBookedOrdersOnly();
    await ShipmentStatusNotificationService.processBookingRecords(allBookings);
    confirmedLoadFailed = false;
    _mergeTodayWithLoaded();
    debugPrint(
      '✅ Internal booked orders (portfolio=${portfolioIds.length}): '
      '${allBookings.length}',
    );
    update();
  }

  Future<void> _loadConfirmedBookingsForAccount(String accountId) async {
    final apiRequest = ApiRequest(
      url: ApiConstants.userBookingsList(accountId),
      method: DioMethod.get,
    );

    final response = await BaseClient().handleRequest(apiRequest);

    debugPrint('BOOKING RESPONSE : $response');

    filteredBookings.clear();
    allBookings.clear();
    final seenOrderIds = <String>{};

    void addBooking(Records booking) {
      if (!isBookedOrderRow(booking)) return;
      final orderId = booking.id?.toString().trim() ?? '';
      if (orderId.isNotEmpty && !seenOrderIds.add(orderId)) return;
      filteredBookings.add(booking);
      allBookings.add(booking);
    }

    final salesforceOrders = await ApiProvider().fetchPortfolioOrders({
      accountId,
    });
    final salesforceById = <String, Records>{
      for (final order in salesforceOrders)
        if ((order.id?.toString().trim() ?? '').isNotEmpty)
          order.id.toString().trim(): order,
    };

    if (response is Map && response['bookings'] is List) {
      for (final item in response['bookings'] as List) {
        if (item is! Map) continue;
        final row = Map<String, dynamic>.from(item);
        if (!bookingFromRmsApp(row)) continue;
        final booking = Records.fromJson(row);
        final salesforce =
            salesforceById[booking.id?.toString().trim() ?? ''];
        if (salesforce != null) {
          booking.customStatusC ??= salesforce.customStatusC;
          if (Records.customStatusText(booking.quoteId).isEmpty) {
            booking.quoteId = salesforce.quoteId;
          }
          if (Records.customStatusText(booking.trackingStatusC).isEmpty) {
            booking.trackingStatusC = salesforce.trackingStatusC;
          }
        }
        addBooking(booking);
      }
    }

    for (final booking in salesforceOrders) {
      addBooking(booking);
    }

    await _fillBookedCargoFromQuotes(allBookings);
    await _appendReservedQuotes();
    _retainBookedOrdersOnly();

    if (allBookings.isNotEmpty) {
      await ShipmentStatusNotificationService.processBookingRecords(
        allBookings,
      );
    }
    confirmedLoadFailed = false;
    _mergeTodayWithLoaded();
    update();
  }

  /// Loads orders created today. External and internal users are limited to
  /// their account. Admin sees every account.
  Future<void> loadTodayBookings() async {
    try {
      final isAdmin = AuthDataHelper.isAdminUser();
      final isInternal = AuthDataHelper.isInternalUser();
      final fromDb = DbHelper().getUserModel()?.accountId?.trim() ?? '';
      final accountId =
          fromDb.isNotEmpty ? fromDb : AuthDataHelper.getAccountId().trim();
      final portfolioIds =
          isInternal
              ? await SalesAccountDirectory.portfolioAccountIdSet()
              : null;
      final response = await BaseClient().handleRequest(
        ApiRequest(
          url: ApiConstants.ordersCreatedToday(
            accountId: isAdmin ? null : accountId,
          ),
          method: DioMethod.get,
        ),
      );
      final rows = _salesforceRecords(response);
      if (rows == null) {
        todayBookingsReady = false;
        return;
      }
      final parsed = <Records>[];
      for (final item in rows) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final onRow = map['AccountId']?.toString().trim() ?? '';
        if (isInternal && portfolioIds != null) {
          if (onRow.isNotEmpty &&
              !SalesAccountDirectory.rowAccountInPortfolio(
                onRow,
                portfolioIds,
              )) {
            continue;
          }
        } else if (!isAdmin &&
            accountId.isNotEmpty &&
            onRow.isNotEmpty &&
            onRow != accountId) {
          continue;
        }
        final record = Records.fromJson(map);
        final id = record.id?.toString().trim() ?? '';
        if (!id.startsWith('801')) continue;
        if (!isBookedOrderRow(record)) continue;
        parsed.add(record);
      }
      todayBookings = Records.sortNewestFirst(parsed);
      _mergeTodayWithLoaded();
      todayBookingsReady = true;
    } catch (e) {
      todayBookingsReady = false;
      debugPrint('Today bookings failed: $e');
    } finally {
      update();
    }
  }

  void _mergeTodayWithLoaded() {
    if (todayBookings.isEmpty || allBookings.isEmpty) return;
    final byId = <String, Records>{
      for (final booking in allBookings)
        if ((booking.id?.toString().trim() ?? '').isNotEmpty)
          booking.id.toString().trim(): booking,
    };
    todayBookings = [
      for (final order in todayBookings)
        if (isBookedOrderRow(
          _preferLoadedOrder(order, byId[order.id?.toString().trim() ?? '']),
        ))
          _preferLoadedOrder(order, byId[order.id?.toString().trim() ?? '']),
    ];
  }

  Records _preferLoadedOrder(Records today, Records? loaded) {
    if (loaded == null) return today;
    final created = loaded.createdDate?.toString().trim() ?? '';
    if (created.isEmpty || created == 'null') {
      loaded.createdDate = today.createdDate;
    }
    return loaded;
  }

  List<dynamic>? _salesforceRecords(dynamic response) {
    if (response is String) {
      try {
        return _salesforceRecords(jsonDecode(response));
      } catch (_) {
        return null;
      }
    }
    if (response is List) return response;
    if (response is! Map) return null;
    final status = response['status'];
    if (status is num && status >= 400) return null;
    if (response['success'] == false && response['records'] == null) {
      return null;
    }
    for (final key in ['records', 'data', 'body', 'result']) {
      final value = response[key];
      if (value is List) return value;
      if (value is String) {
        final decoded = _salesforceRecords(value);
        if (decoded != null) return decoded;
      }
      if (value is Map) {
        final nested = _salesforceRecords(value);
        if (nested != null) return nested;
      }
    }
    if (response['totalSize'] != null) return const [];
    return null;
  }

  Future<void> _appendReservedQuotes() async {
    final accountId =
        AuthDataHelper.getAccountId().trim().isNotEmpty
            ? AuthDataHelper.getAccountId().trim()
            : (DbHelper().getUserModel()?.accountId?.trim() ?? '');
    if (accountId.isEmpty) return;

    final bookedIds = <String>{
      for (final booking in allBookings)
        if (isBookedOrderRow(booking) &&
            (booking.quoteId?.toString().trim() ?? '').isNotEmpty)
          booking.quoteId.toString().trim(),
    };
    await ReservedQuoteStore.removeAll(bookedIds);
    final extra = await ApiProvider().reservedQuotesNotYetBooked(
      accountId: accountId,
      reservedIds: ReservedQuoteStore.ids(),
      bookedQuoteIds: bookedIds,
    );
    if (extra.isEmpty) return;
    allBookings.addAll(extra);
    filteredBookings.addAll(extra);
  }

  void setFilter(String status) {
    selectedFilter = status;
    applyFilters(lastSearchQuery);
  }

  void applyFilters(String query) {
    lastSearchQuery = query.toLowerCase();

    filteredBookings = Records.sortNewestFirst(
      allBookings.where((booking) {
        if (!isBookedOrderRow(booking)) return false;
        // Searching by Order Number or Port
        final orderNo = (booking.orderNumber ?? "").toString().toLowerCase();
        final pol = (booking.portOfLoadingC ?? "").toString().toLowerCase();
        final pod = (booking.portOfDestinationC ?? "").toString().toLowerCase();

        final matchesSearch =
            orderNo.contains(lastSearchQuery) ||
            pol.contains(lastSearchQuery) ||
            pod.contains(lastSearchQuery);
        final currentStatus =
            (booking.customStatusC ?? booking.trackingStatusC ?? "")
                .toString()
                .toLowerCase();
        final matchesStatus =
            selectedFilter == 'All' ||
            currentStatus == selectedFilter.toLowerCase();

        return matchesSearch && matchesStatus;
      }).toList(),
    );

    update();
  }

  Map<String, dynamic>? bookingDetailData;
  List<OrderDocumentModel> orderDocuments = [];
  List<Records> inProgressBookings = [];
  final Map<String, SavedQuotationsModel> inProgressAdminQuoteById = {};
  final Map<String, shipment.Records> inProgressShipmentRecordById = {};

  Future<void> getInProgressBookings({
    bool accountScoped = false,
    bool forceRefresh = false,
  }) async {
    if (forceRefresh) {
      ApiProvider().clearListCaches();
      clearCargoQuoteCache();
    }
    isInProgressLoading.value = true;
    inProgressLoadFailed = false;
    // Clear immediately so a previous user's bookings are never briefly shown.
    filteredBookings.clear();
    inProgressBookings.clear();
    inProgressAdminQuoteById.clear();
    inProgressShipmentRecordById.clear();
    update();

    try {
      final accountId =
          AuthDataHelper.getAccountId().trim().isNotEmpty
              ? AuthDataHelper.getAccountId().trim()
              : (DbHelper().getUserModel()?.accountId?.trim() ?? '');
      debugPrint('📡 getInProgressBookings for account: $accountId');

      final data = await ApiProvider().fetchInProgressShipmentData(
        accountScoped: accountScoped,
      );
      final newest = Records.sortNewestFirst(data.records);
      filteredBookings
        ..clear()
        ..addAll(newest);
      inProgressBookings
        ..clear()
        ..addAll(newest);
      inProgressAdminQuoteById
        ..clear()
        ..addAll(data.adminQuoteById);
      inProgressShipmentRecordById
        ..clear()
        ..addAll(data.shipmentRecordById);
      inProgressLoadFailed = false;
      update();
    } catch (e) {
      inProgressLoadFailed = true;
      debugPrint('IN PROGRESS SHIPMENTS ERROR => $e');
    } finally {
      isInProgressLoading.value = false;
      update();
    }
  }

  List<BookingItem> bookingDetailItems = [];
  List<GetQuoteDetailModel> bookingQuoteLineItems = [];

  Future<void> _applyChargeCurrencies(List<GetQuoteDetailModel> lines) async {
    final ids = [
      for (final line in lines)
        if ((line.pricebookEntryId ?? '').trim().isNotEmpty)
          line.pricebookEntryId!.trim(),
    ];
    if (ids.isEmpty) return;
    final currencies = await ApiProvider().fetchPricebookEntryCurrencies(ids);
    for (final line in lines) {
      final id = line.pricebookEntryId?.trim() ?? '';
      final currency = currencies[id];
      if (currency == null || currency.isEmpty) continue;
      line.chargeCurrencyOverride = currency;
    }
  }

  Future<void> fetchBookingDetails({
    required String quoteId,
    required String orderId,
  }) async {
    try {
      isLoading.value = true;
      bookingQuoteLineItems = [];
      update();

      final accountId = DbHelper().getUserModel()?.accountId ?? "";

      /// =========================
      /// DETAIL API
      /// =========================

      ApiRequest detailRequest = ApiRequest(
        url: ApiConstants.detailedBooking(accountId, quoteId),

        method: DioMethod.get,
      );

      final detailResponse = await BaseClient().handleRequest(detailRequest);

      debugPrint("DETAIL RESPONSE : $detailResponse");

      if (detailResponse != null && detailResponse['status'] == 200) {
        final bookings = detailResponse['bookings'] as List<dynamic>;
        bookingDetailData = bookings.firstWhere(
          (b) => b['Id'] == orderId,
          orElse: () => bookings.isNotEmpty ? bookings[0] : null,
        );

        if (bookingDetailData is Map) {
          await ShipmentStatusNotificationService.processOrderMap(
            Map<String, dynamic>.from(bookingDetailData as Map),
          );
        }
      }

      final documentsResponse = await ApiProvider().fetchOrderDocuments(
        orderId: orderId,
      );

      if (documentsResponse.success == true ||
          documentsResponse.code == 200 ||
          (documentsResponse.body?.isNotEmpty ?? false)) {
        orderDocuments = documentsResponse.body ?? [];
      } else {
        orderDocuments = [];
        ApiProvider.debugLogOrderDocuments(
          orderId: orderId,
          documents: const [],
          source: 'fetchBookingDetails (failed or empty)',
          stats: OrderDocumentsFetchStats(
            orderId: orderId,
            backendFileCount: 0,
            uiFileCount: 0,
            skippedDuplicates: 0,
            skippedQuotePdf: 0,
            skippedNoDisplayData: 0,
            skippedInvalidItem: 0,
            notShownInUi: const [],
          ),
        );
      }

      final trimmedQuoteId = quoteId.trim();
      if (trimmedQuoteId.isNotEmpty) {
        try {
          final lineResponse = await ApiProvider().getQuoteDetails(
            quoteId: trimmedQuoteId,
          );
          final lineBody = lineResponse.body;
          final lineOk =
              lineResponse.success == true ||
              lineResponse.code == 200 ||
              (lineBody?.lineItems.isNotEmpty ?? false);
          if (lineOk && lineBody != null) {
            bookingQuoteLineItems = lineBody.lineItems;
            await _applyChargeCurrencies(bookingQuoteLineItems);
          }
        } catch (e) {
          debugPrint('⚠️ Booking quote lines failed: $e');
        }
      }
    } catch (e) {
      debugPrint("DETAIL ERROR : $e");
    }

    isLoading.value = false;
    update();
  }
}
