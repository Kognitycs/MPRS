import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:mprs_android/controller/booking_controller.dart';
import 'package:mprs_android/core/constants/api_provider.dart';
import 'package:mprs_android/core/constants/app_colors.dart';
import 'package:mprs_android/core/utils/snackbar_util.dart';
import 'package:mprs_android/model/get_booking_list_model_new.dart';
import 'package:mprs_android/model/get_quote_detail_model.dart';
import 'package:mprs_android/model/order_document_model.dart';
import 'package:mprs_android/core/utils/url_launcher_helper.dart';
import 'package:mprs_android/service/notification/shipment_status_notification_service.dart';
import 'package:mprs_android/widget/quote_line_items_card.dart';

class BookingDetailScreen extends StatefulWidget {
  const BookingDetailScreen({super.key});

  @override
  State<BookingDetailScreen> createState() => _BookingDetailScreenState();
}

class _BookingDetailScreenState extends State<BookingDetailScreen> {
  List<OrderDocumentModel> _documents = [];
  bool _documentsLoading = true;
  bool _uploadingDocument = false;
  String _documentsError = '';

  // Self-fetched detail when opened from a notification (no detailData in args).
  Map<String, dynamic>? _fetchedDetail;
  bool _isFetchingDetail = false;

  List<GetQuoteDetailModel> _chargeLineItems = [];

  @override
  void initState() {
    super.initState();
    _primeChargeLinesFromArguments();
    _loadDocuments();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final fromNotification = _arguments?['fromNotification'] == true;
      if (fromNotification && _detailData == null) {
        _fetchDetailFromNotification();
      } else {
        _syncStatusNotifications();
        _loadChargeLinesIfNeeded();
      }
    });
  }

  void _primeChargeLinesFromArguments() {
    final raw = _arguments?['quoteLineItems'];
    if (raw is! List || raw.isEmpty) return;
    if (raw.first is! GetQuoteDetailModel) return;
    _chargeLineItems = List<GetQuoteDetailModel>.from(raw);
  }

  String _quoteIdFromDetail(Map<String, dynamic>? data) {
    return _text(data, ['QuoteId', 'Quote__c', 'quoteId']);
  }

  Future<void> _loadChargeLinesIfNeeded() async {
    if (_chargeLineItems.isNotEmpty) return;
    final quoteId = _quoteIdFromDetail(_detailData);
    if (quoteId.isEmpty) return;

    try {
      final response = await ApiProvider().getQuoteDetails(quoteId: quoteId);
      final body = response.body;
      final ok =
          response.success == true ||
          response.code == 200 ||
          (body?.lineItems.isNotEmpty ?? false);
      if (!ok || body == null || body.lineItems.isEmpty) return;

      final lines = body.lineItems;
      final ids = [
        for (final line in lines)
          if ((line.pricebookEntryId ?? '').trim().isNotEmpty)
            line.pricebookEntryId!.trim(),
      ];
      if (ids.isNotEmpty) {
        final currencies = await ApiProvider().fetchPricebookEntryCurrencies(
          ids,
        );
        for (final line in lines) {
          final id = line.pricebookEntryId?.trim() ?? '';
          final currency = currencies[id];
          if (currency == null || currency.isEmpty) continue;
          line.chargeCurrencyOverride = currency;
        }
      }

      if (!mounted) return;
      setState(() => _chargeLineItems = lines);
    } catch (e) {
      debugPrint('⚠️ BookingDetail charge lines: $e');
    }
  }

  Future<void> _syncStatusNotifications() async {
    final data = _detailData;
    if (data == null || data.isEmpty) return;
    await ShipmentStatusNotificationService.processOrderMap(data);
  }

  /// Fetch full booking detail when this screen is opened from a notification.
  Future<void> _fetchDetailFromNotification() async {
    final orderId = _orderId;
    if (orderId.isEmpty) return;

    if (!mounted) return;
    setState(() => _isFetchingDetail = true);

    try {
      final ctrl =
          Get.isRegistered<BookingController>()
              ? Get.find<BookingController>()
              : Get.put(BookingController());

      // Ensure we have a booking list to search for the quoteId.
      if (ctrl.allBookings.isEmpty) {
        await ctrl.getConfirmedBookings();
      }
      if (ctrl.inProgressBookings.isEmpty) {
        await ctrl.getInProgressBookings();
      }

      String quoteId = '';
      for (final b in [...ctrl.allBookings, ...ctrl.inProgressBookings]) {
        if (b.id?.toString() == orderId) {
          quoteId = b.quoteId?.toString() ?? '';
          break;
        }
      }

      if (quoteId.isNotEmpty) {
        await ctrl.fetchBookingDetails(quoteId: quoteId, orderId: orderId);
        if (ctrl.bookingDetailData is Map) {
          _fetchedDetail = Map<String, dynamic>.from(
            ctrl.bookingDetailData as Map,
          );
        }
      } else {
        debugPrint('⚠️ BookingDetail: quoteId not found for orderId=$orderId');
      }
    } catch (e) {
      debugPrint('⚠️ BookingDetail self-fetch: $e');
    }

    if (!mounted) return;
    setState(() => _isFetchingDetail = false);
    await _syncStatusNotifications();

    final fromArgs = _arguments?['quoteLineItems'];
    if (fromArgs is List &&
        fromArgs.isNotEmpty &&
        fromArgs.first is GetQuoteDetailModel) {
      setState(
        () => _chargeLineItems = List<GetQuoteDetailModel>.from(fromArgs),
      );
    } else if (Get.isRegistered<BookingController>()) {
      final items = Get.find<BookingController>().bookingQuoteLineItems;
      if (items.isNotEmpty) {
        setState(() => _chargeLineItems = List.from(items));
      }
    }
    await _loadChargeLinesIfNeeded();
  }

  Map? get _arguments {
    final args = Get.arguments;
    return args is Map ? args : null;
  }

  Map<String, dynamic>? get _detailData {
    // Self-fetched data takes priority when available.
    if (_fetchedDetail != null) return _fetchedDetail;

    final args = _arguments;
    if (args == null) return null;

    if (args['detailData'] is Map) {
      return Map<String, dynamic>.from(args['detailData'] as Map);
    }

    if (args['booking'] != null) {
      final booking = args['booking'];
      if (booking is Map) {
        return Map<String, dynamic>.from(booking);
      }
      try {
        return Map<String, dynamic>.from(booking.toJson() as Map);
      } catch (_) {}
    }

    return null;
  }

  /// Order id varies per booking — resolve from explicit arg or detail payload.
  String get _orderId {
    final args = _arguments;
    final explicit = args?['orderId']?.toString() ?? args?['id']?.toString();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    return _detailData?['Id']?.toString() ?? '';
  }

  static const String _defaultUploadFileType = 'BL Draft (sent by Customer)';

  Future<void> _loadDocuments() async {
    if (_orderId.isEmpty) {
      setState(() {
        _documentsLoading = false;
        _documentsError = 'Order id not available';
      });
      return;
    }

    setState(() {
      _documentsLoading = true;
      _documentsError = '';
    });

    final response = await ApiProvider().fetchOrderDocuments(orderId: _orderId);

    if (!mounted) return;

    final allDocs = response.body ?? [];
    final hasDocuments = allDocs.isNotEmpty;

    ApiProvider.debugLogOrderDocuments(
      orderId: _orderId,
      documents: allDocs,
      source: 'BookingDetailScreen',
    );

    setState(() {
      _documents = allDocs;
      _documentsLoading = false;
      _documentsError =
          hasDocuments
              ? ''
              : (response.message ?? 'No documents available for this order.');
    });
  }

  Future<void> _onUploadDocument() async {
    if (_orderId.isEmpty) {
      showSnackBar(context, 'Order id not available');
      return;
    }
    if (_uploadingDocument) return;

    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf', 'doc', 'docx', 'png', 'jpg', 'jpeg'],
      allowMultiple: false,
    );

    if (picked == null || picked.files.isEmpty) return;
    if (!mounted) return;

    final file = picked.files.first;
    final path = file.path;
    if (path == null || path.isEmpty) {
      if (!mounted) return;
      showSnackBar(context, 'Could not read the selected file');
      return;
    }

    setState(() => _uploadingDocument = true);

    final response = await ApiProvider().uploadOrderDocument(
      orderId: _orderId,
      filePath: path,
      fileName: file.name,
      fileType: _defaultUploadFileType,
    );

    if (!mounted) return;

    setState(() => _uploadingDocument = false);

    if (response.success == true) {
      showSnackBar(
        context,
        response.message ?? 'Document uploaded',
        backgroundColor: Colors.green.shade700,
      );
      await _loadDocuments();
      return;
    }

    showSnackBar(
      context,
      response.message ?? 'Failed to upload document',
      backgroundColor: Colors.red.shade700,
    );
  }

  @override
  Widget build(BuildContext context) {
    final detailData = _detailData;

    return Stack(
      children: [
        _buildScaffold(context, detailData),
        if (_isFetchingDetail)
          const Positioned.fill(
            child: ColoredBox(
              color: Color(0x66000000),
              child: Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),
            ),
          ),
      ],
    );
  }

  String _text(Map<String, dynamic>? data, List<String> keys) {
    final direct = _readText(data, keys);
    if (direct.isNotEmpty) return direct;
    if (data == null) return '';
    for (final nestKey in [
      'Quote__r',
      'Quote',
      'Opportunity__r',
      'Opportunity',
      'quote',
    ]) {
      final nest = data[nestKey];
      if (nest is! Map) continue;
      final found = _readText(Map<String, dynamic>.from(nest), keys);
      if (found.isNotEmpty) return found;
    }
    return '';
  }

  String _readText(Map<String, dynamic>? data, List<String> keys) {
    if (data == null) return '';
    for (final key in keys) {
      final raw = data[key];
      if (raw is Map) {
        final name = raw['Name'] ?? raw['name'];
        final nested = name?.toString().trim() ?? '';
        if (nested.isNotEmpty && nested != 'null') return nested;
        continue;
      }
      final text = raw?.toString().trim() ?? '';
      if (text.isNotEmpty && text != 'null') return text;
    }
    return '';
  }

  String _orNa(String value) => value.trim().isEmpty ? 'NA' : value.trim();

  String _weightLabel(String raw) {
    if (raw.isEmpty) return '';
    final lower = raw.toLowerCase();
    if (lower.contains('kg') || lower.contains('lb')) return raw;
    final amount = num.tryParse(raw.replaceAll(',', ''));
    if (amount == null) return raw;
    final formatted =
        amount == amount.roundToDouble()
            ? amount.round().toString()
            : amount.toString();
    return '$formatted KG';
  }

  String _dateText(Map<String, dynamic>? data, List<String> keys) {
    final raw = _text(data, keys);
    if (raw.isEmpty) return '';
    return Records.formatListDate(raw) ?? raw;
  }

  bool _isOceanFreightLine(GetQuoteDetailModel item) {
    final name = (item.product ?? item.description ?? '').toUpperCase();
    return name.contains('OCEAN FREIGHT');
  }

  String _chargeCurrency(
    List<GetQuoteDetailModel> lines,
    Map<String, dynamic>? data,
  ) {
    for (final item in lines) {
      if (!_isOceanFreightLine(item)) continue;
      final currency = item.displayCurrency.trim();
      if (currency.isNotEmpty) return currency;
    }
    for (final item in lines) {
      final currency = item.displayCurrency.trim();
      if (currency.isNotEmpty) return currency;
    }
    final fromOrder = _text(data, ['CurrencyIsoCode', 'MPRS_Currency__c']);
    if (fromOrder.isNotEmpty) return fromOrder;
    return 'USD';
  }

  ({String amount, bool showOtherCharges}) _chargesSummary(
    Map<String, dynamic>? data,
  ) {
    final lines = _chargeLineItems;
    final oceanLines = lines.where(_isOceanFreightLine).toList();

    if (oceanLines.isNotEmpty) {
      final oceanTotal = oceanLines.fold<double>(
        0,
        (sum, item) => sum + item.lineAmountByFinalSell,
      );
      final currency = _chargeCurrency(oceanLines, data);
      return (
        amount: formatQuoteLineItemMoney(oceanTotal, currency: currency),
        showOtherCharges: true,
      );
    }

    final sellRaw = _text(data, ['Sell_Amount__c']);
    if (sellRaw.isNotEmpty) {
      final sell = double.tryParse(sellRaw.replaceAll(',', ''));
      if (sell != null) {
        final currency = _text(data, ['CurrencyIsoCode', 'MPRS_Currency__c']);
        final hasOtherLines =
            lines.isNotEmpty && lines.any((line) => !_isOceanFreightLine(line));
        return (
          amount: formatQuoteLineItemMoney(
            sell,
            currency: currency.isEmpty ? 'USD' : currency,
          ),
          showOtherCharges: hasOtherLines || lines.isEmpty,
        );
      }
    }

    return (amount: '', showOtherCharges: false);
  }

  Widget _buildScaffold(
    BuildContext context,
    Map<String, dynamic>? detailData,
  ) {
    final origin = _text(detailData, ['Port_of_Loading__c', 'Origin_Port__c']);
    final destination = _text(detailData, [
      'Port_of_Destination__c',
      'Destination_Port__c',
    ]);
    final orderNo = _text(detailData, ['OrderNumber']);
    final reference = _text(detailData, ['OrderReferenceNumber']);
    final bl = _text(detailData, [
      'BL_Number__c',
      'Bill_of_Lading__c',
      'Bill_of_Lading_Number__c',
      'BOL_Number__c',
      'HBL__c',
      'MBL__c',
      'blNumber',
      'billOfLading',
    ]);
    final bookedDate = _dateText(detailData, ['Booked_Date__c']);
    final containerNo = _text(detailData, ['Container_Number__c']);
    final size = _text(detailData, [
      'Container_Size__c',
      'containerSize',
      'ContainerSize__c',
    ]);
    var type = _text(detailData, [
      'Container_Type__c',
      'containerType',
      'ContainerType__c',
      'Containre_Type__c',
    ]);
    final vessel = _text(detailData, [
      'Vessel_Name__c',
      'Vessel__r',
      'vesselName',
      'MLO_Name__r',
    ]);
    final voyage = _text(detailData, ['Voyage_Number__c']);
    final onBoard = _dateText(detailData, ['On_Board_Date__c']);
    var mode = _text(detailData, [
      'Mode_of_Shipment__c',
      'Mode_Of_Shipment__c',
      'modeOfShipment',
      'Shipment_Mode__c',
      'Mode__c',
      'shipmentMode',
    ]);
    var loadType = _text(detailData, [
      'Lead_Type__c',
      'Load_Type__c',
      'LoadType__c',
      'loadType',
      'Shipment_Type__c',
    ]);
    var commodity = _text(detailData, [
      'Commodities__c',
      'Commodity__c',
      'commodity',
      'Commodity_Description__c',
      'Commodity_Name__c',
      'additionalInfo',
      'Additional_Info__c',
      'Additional_Information__c',
      'Cargo_Description__c',
      'Goods_Description__c',
      'Description',
    ]);

    if (type.isEmpty) {
      type = _text(detailData, ['Load_Type__c', 'Lead_Type__c']);
    }
    if (loadType.isEmpty && type.toUpperCase().contains('FCL')) {
      loadType = 'FCL';
    }
    if (loadType.isEmpty && mode.isNotEmpty) {
      final lower = mode.toLowerCase();
      if (lower.contains('ocean') || lower.contains('sea')) loadType = 'FCL';
      if (lower.contains('air')) loadType = 'AIR';
    }
    if (mode.isEmpty && loadType.isNotEmpty) {
      final lower = loadType.toLowerCase();
      if (lower.contains('fcl') || lower.contains('lcl')) mode = 'Ocean';
      if (lower.contains('air')) mode = 'Air';
    }
    if (loadType.isEmpty && size.trim().isNotEmpty) {
      loadType = 'FCL';
    }
    if (mode.isEmpty && size.trim().isNotEmpty) {
      mode = 'Ocean';
    }
    final weight = _weightLabel(
      _text(detailData, [
        'Gross_Weight_KGS__c',
        'Gross_Weight__c',
        'Net_Weight_KGS__c',
        'Net_Weight__c',
        'weightPerContainer',
        'grossWeight',
      ]),
    );
    final account = _text(detailData, ['Account_Name', 'AccountName']);

    final meta = <_DetailFact>[
      _DetailFact('Vessel', _orNa(vessel)),
      _DetailFact('Load Type', _orNa(loadType)),
      _DetailFact('Mode', _orNa(mode)),
    ];

    final hasSize = size.trim().isNotEmpty;
    final info = <_DetailInfo>[
      if (reference.isNotEmpty && reference != orderNo)
        _DetailInfo(Icons.tag_outlined, 'Reference', reference),
      if (hasSize && containerNo.isNotEmpty)
        _DetailInfo(Icons.inventory_2_outlined, 'Container', containerNo),
      if (hasSize)
        _DetailInfo(Icons.straighten_outlined, 'Container Size', size)
      else if (containerNo.isNotEmpty)
        _DetailInfo(Icons.inventory_2_outlined, 'Container Size', containerNo),
      _DetailInfo(
        Icons.category_outlined,
        'Container Type',
        _orNa(type),
      ),
      _DetailInfo(Icons.scale_outlined, 'Weight', _orNa(weight)),
      _DetailInfo(
        Icons.category_outlined,
        'Commodity',
        _orNa(commodity),
        fullWidth: true,
      ),
    ];

    final steps =
        <_Milestone>[
          _Milestone(
            'Booked',
            _dateText(detailData, ['Booked_Date__c']),
            Icons.check_rounded,
            account,
          ),
          _Milestone(
            'Container Picked Up',
            _dateText(detailData, ['Picked_Up_Date__c']),
            Icons.inventory_2_outlined,
            '',
          ),
          _Milestone(
            'Gate In',
            _dateText(detailData, ['Gated_In_Date__c']),
            Icons.login_rounded,
            origin,
          ),
          _Milestone(
            'On Board',
            onBoard,
            Icons.directions_boat_outlined,
            [vessel, voyage].where((part) => part.isNotEmpty).join(' • '),
          ),
          _Milestone(
            'Vessel Sailed',
            _dateText(detailData, ['Vessel_Sailed_Date__c']),
            Icons.sailing_outlined,
            vessel,
          ),
          _Milestone(
            'Discharged at Transshipment',
            _dateText(detailData, ['Transshipment_Discharge_Date__c']),
            Icons.swap_horiz_rounded,
            '',
          ),
          _Milestone(
            'Loaded at Transshipment',
            _dateText(detailData, ['Transshipment_Loaded_Date__c']),
            Icons.swap_horiz_rounded,
            '',
          ),
          _Milestone(
            'Discharged at Destination',
            _dateText(detailData, ['Discharged_Date__c']),
            Icons.anchor_outlined,
            destination,
          ),
          _Milestone(
            'Cargo Cleared',
            _dateText(detailData, ['Cleared_Date__c']),
            Icons.verified_outlined,
            '',
          ),
          _Milestone(
            'Empty Container Returned',
            _dateText(detailData, ['Returned_Date__c']),
            Icons.assignment_return_outlined,
            '',
          ),
        ].where((step) => step.date.isNotEmpty).toList();

    final charges = _chargesSummary(detailData);
    final route = [
      if (origin.isNotEmpty) origin,
      if (destination.isNotEmpty) destination,
    ].join('  →  ');

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: const IconThemeData(color: Color(0xFF111827)),
        title: const Text(
          'Shipment Details',
          style: TextStyle(
            color: Color(0xFF111827),
            fontWeight: FontWeight.w700,
            fontSize: 17,
          ),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _buildAppBarUploadButton(),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _headerCard(
              route: route,
              orderNo: orderNo.isNotEmpty ? orderNo : reference,
              bl: bl,
              containerType: type,
              bookedDate: bookedDate,
              ocean: !mode.toLowerCase().contains('air'),
            ),
            const SizedBox(height: 12),
            _metaCard(meta),
            if (info.isNotEmpty) ...[
              const SizedBox(height: 18),
              const Text(
                'Shipment Information',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF111827),
                ),
              ),
              const SizedBox(height: 10),
              _infoCard(info),
            ],
            if (steps.isNotEmpty) ...[
              const SizedBox(height: 18),
              const Text(
                'Route & Transit Timeline',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF111827),
                ),
              ),
              const SizedBox(height: 10),
              _timelineCard(steps),
            ],
            if (charges.amount.isNotEmpty || _chargeLineItems.isNotEmpty) ...[
              const SizedBox(height: 18),
              const Text(
                'Charges Summary',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF111827),
                ),
              ),
              const SizedBox(height: 10),
              _chargesSummaryCard(
                amount: charges.amount,
                showOtherCharges: charges.showOtherCharges,
                lineItems: _chargeLineItems,
              ),
            ],
            const SizedBox(height: 18),
            _buildBookingDocumentSection(context),
          ],
        ),
      ),
    );
  }

  Widget _headerCard({
    required String route,
    required String orderNo,
    required String bl,
    required String containerType,
    required String bookedDate,
    required bool ocean,
  }) {
    final line = TextStyle(
      color: Colors.white.withValues(alpha: 0.92),
      fontSize: 13,
      fontWeight: FontWeight.w600,
      height: 1.35,
    );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF0039B5), Color(0xFF2F6BFF)],
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 58,
            height: 58,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(
              ocean ? Icons.directions_boat_filled : Icons.flight_rounded,
              color: Colors.white,
              size: 34,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  route.isEmpty ? 'Shipment' : route,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    height: 1.25,
                  ),
                ),
                if (orderNo.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text('Order: $orderNo', style: line),
                ],
                if (bl.isNotEmpty) Text('BL: $bl', style: line),
                if (containerType.isNotEmpty)
                  Text('Container type: $containerType', style: line),
                if (bookedDate.isNotEmpty)
                  Text('Booked date: $bookedDate', style: line),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metaCard(List<_DetailFact> facts) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE4E7EC)),
      ),
      child: Row(
        children: [
          for (var i = 0; i < facts.length; i++)
            Expanded(
              child: Column(
                children: [
                  Text(
                    facts[i].label,
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFF98A2B3),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    facts[i].value,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF111827),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _timelineCard(List<_Milestone> steps) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE4E7EC)),
      ),
      child: Column(
        children: [
          for (var i = 0; i < steps.length; i++)
            _timelineRow(
              steps[i],
              isLast: i == steps.length - 1,
              current: i == steps.length - 1,
            ),
        ],
      ),
    );
  }

  Widget _timelineRow(
    _Milestone step, {
    required bool isLast,
    required bool current,
  }) {
    final color = current ? AppColors.main : const Color(0xFF15803D);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 28,
            child: Column(
              children: [
                const SizedBox(height: 12),
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(step.icon, size: 15, color: color),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(width: 2, color: const Color(0xFFE4E7EC)),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          step.title,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 14,
                            color: Color(0xFF111827),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          step.date,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF667085),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (step.detail.isNotEmpty)
                    Flexible(
                      child: Text(
                        step.detail,
                        textAlign: TextAlign.end,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF475467),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _infoCard(List<_DetailInfo> items) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE4E7EC)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          const columns = 3;
          final width = constraints.maxWidth / columns;
          return Wrap(
            children: [
              for (final item in items)
                SizedBox(
                  width: item.fullWidth ? constraints.maxWidth : width,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(6, 0, 6, 16),
                    child: item.fullWidth
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    item.icon,
                                    size: 20,
                                    color: const Color(0xFF667085),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    item.label,
                                    textAlign: TextAlign.start,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: Color(0xFF98A2B3),
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                item.value,
                                textAlign: TextAlign.start,
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                  height: 1.35,
                                  color: Color(0xFF111827),
                                ),
                              ),
                            ],
                          )
                        : Column(
                            children: [
                              Icon(
                                item.icon,
                                size: 20,
                                color: const Color(0xFF667085),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                item.label,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Color(0xFF98A2B3),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                item.value,
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF111827),
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _chargesSummaryCard({
    required String amount,
    required bool showOtherCharges,
    required List<GetQuoteDetailModel> lineItems,
  }) {
    final showAmount = amount.trim().isNotEmpty;
    final showBreakdown = lineItems.isNotEmpty;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE4E7EC)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showAmount)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.payments_outlined,
                  color: AppColors.main,
                  size: 22,
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Amount',
                    style: TextStyle(
                      fontSize: 13,
                      color: Color(0xFF667085),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      amount,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF111827),
                      ),
                    ),
                    if (showOtherCharges) ...[
                      const SizedBox(height: 6),
                      const Text(
                        '+ other applicable charges',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF667085),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          if (showAmount && showBreakdown) ...[
            const SizedBox(height: 16),
            Divider(height: 1, color: Colors.grey.shade200),
            const SizedBox(height: 12),
          ],
          if (showBreakdown)
            QuoteLineItemsCard(
              items: lineItems,
              showOuterShell: false,
            ),
        ],
      ),
    );
  }

  Widget _buildBookingDocumentSection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Documents',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: Color(0xFF111827),
          ),
        ),
        const SizedBox(height: 10),
        if (_documentsLoading)
          const Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: CircularProgressIndicator(color: AppColors.main),
            ),
          )
        else if (_documents.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE4E7EC)),
            ),
            child: Text(
              _documentsError.isEmpty
                  ? 'No documents available for this order.'
                  : _documentsError,
              style: const TextStyle(fontSize: 14, color: Color(0xFF667085)),
            ),
          )
        else
          LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 560 ? 4 : 2;
              const gap = 10.0;
              final width =
                  (constraints.maxWidth - gap * (columns - 1)) / columns;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final document in _documents)
                    SizedBox(width: width, child: _buildDocumentCard(document)),
                ],
              );
            },
          ),
      ],
    );
  }

  Widget _buildAppBarUploadButton() {
    return Center(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: _uploadingDocument ? null : _onUploadDocument,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              border: Border.all(color: AppColors.main),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_uploadingDocument)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.main,
                    ),
                  )
                else
                  const Icon(
                    Icons.cloud_upload_outlined,
                    size: 18,
                    color: AppColors.main,
                  ),
                const SizedBox(width: 5),
                Text(
                  _uploadingDocument ? 'Uploading' : 'Upload Document',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.main,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDocumentCard(OrderDocumentModel document) {
    final icon = _documentIcon(document);
    final color = _documentIconColor(document);
    final subtitle =
        document.displayFileName == '—'
            ? (document.fileType?.trim().isNotEmpty == true
                ? document.fileType!.trim()
                : '')
            : document.displayFileName;
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap:
            document.hasDownloadUrl ? () => _downloadDocument(document) : null,
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFE4E7EC)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 12, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(icon, color: color, size: 18),
                    ),
                    const Spacer(),
                    Icon(
                      Icons.file_download_outlined,
                      size: 18,
                      color:
                          document.hasDownloadUrl
                              ? AppColors.main
                              : const Color(0xFFD0D5DD),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  document.displayTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF111827),
                    height: 1.2,
                  ),
                ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF98A2B3),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool _isBillOfLading(String type) {
    return type.contains('lading') ||
        type.contains('b/l') ||
        type.contains('bill of') ||
        RegExp(r'(^|[^a-z])bl([^a-z]|$)').hasMatch(type);
  }

  IconData _documentIcon(OrderDocumentModel document) {
    final type =
        '${document.fileType ?? ''} ${document.fileName ?? ''}'.toLowerCase();
    if (type.contains('invoice')) return Icons.receipt_long_outlined;
    if (type.contains('pack')) return Icons.inventory_outlined;
    if (_isBillOfLading(type)) return Icons.article_outlined;
    if (type.contains('book')) return Icons.description_outlined;
    if (type.contains('pdf')) return Icons.picture_as_pdf_outlined;
    return Icons.description_outlined;
  }

  Color _documentIconColor(OrderDocumentModel document) {
    final type =
        '${document.fileType ?? ''} ${document.fileName ?? ''}'.toLowerCase();
    if (type.contains('invoice')) return const Color(0xFF15803D);
    if (type.contains('pack')) return const Color(0xFF7C3AED);
    if (_isBillOfLading(type)) return const Color(0xFF0891B2);
    return AppColors.main;
  }

  Future<void> _downloadDocument(OrderDocumentModel document) async {
    final url = document.downloadUrl;
    final title = document.displayTitle;

    if (url == null || !url.startsWith('http')) {
      Get.snackbar(
        'Download',
        'Unable to download $title',
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.red.shade100,
        colorText: Colors.black87,
      );
      return;
    }

    if (!mounted) return;
    final opened = await openDocumentUrl(context, url, title: title);
    if (opened) return;

    if (!mounted) return;
    Get.snackbar(
      'Download',
      'Could not open $title',
      snackPosition: SnackPosition.BOTTOM,
      backgroundColor: Colors.red.shade100,
      colorText: Colors.black87,
    );
  }
}

class _DetailFact {
  final String label;
  final String value;
  const _DetailFact(this.label, this.value);
}

class _DetailInfo {
  final IconData icon;
  final String label;
  final String value;
  final bool fullWidth;
  const _DetailInfo(
    this.icon,
    this.label,
    this.value, {
    this.fullWidth = false,
  });
}

class _Milestone {
  final String title;
  final String date;
  final IconData icon;
  final String detail;
  const _Milestone(this.title, this.date, this.icon, this.detail);
}
