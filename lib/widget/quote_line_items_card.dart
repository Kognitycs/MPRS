import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:mprs_android/core/constants/app_text_styles.dart';
import 'package:mprs_android/model/get_quote_detail_model.dart';

String quoteLineItemMoneySymbol(String currency) {
  switch (currency.trim().toUpperCase()) {
    case 'USD':
      return '\$';
    case 'INR':
      return '₹';
    case 'EUR':
      return '€';
    case 'GBP':
      return '£';
    case 'AED':
      return 'AED ';
    default:
      final code = currency.trim().toUpperCase();
      return code.isEmpty ? '' : '$code ';
  }
}

String formatQuoteLineItemMoney(num value, {String? currency}) {
  final code = (currency ?? '').trim().toUpperCase();
  return '${quoteLineItemMoneySymbol(code)}${NumberFormat('#,##0.00').format(value)}';
}

double quoteLineItemSellAmount(GetQuoteDetailModel item) =>
    item.lineAmountByFinalSell;

double quoteLineItemSellingUnitPrice(GetQuoteDetailModel item) =>
    item.sellingUnitPrice;

/// Line-item list UI shared by quote detail and shipment charges breakdown.
class QuoteLineItemsCard extends StatelessWidget {
  final String title;
  final List<GetQuoteDetailModel> items;
  final String emptyMessage;
  final bool showOuterShell;
  final EdgeInsetsGeometry? padding;
  final VoidCallback? onItemTap;

  const QuoteLineItemsCard({
    super.key,
    this.title = 'Quote Line Items',
    required this.items,
    this.emptyMessage = 'No line items found for this quote.',
    this.showOuterShell = true,
    this.padding,
    this.onItemTap,
  });

  @override
  Widget build(BuildContext context) {
    final list = _buildList(context);
    if (!showOuterShell) {
      return Padding(
        padding: padding ?? EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title.isNotEmpty) ...[
              Text(
                title,
                style: AppTextStyles.montserratBold.copyWith(
                  fontSize: 16,
                  color: Colors.black87,
                ),
              ),
              const SizedBox(height: 12),
            ],
            list,
          ],
        ),
      );
    }
    return Container(
      padding: padding ?? const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE4E7EC)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: AppTextStyles.montserratBold.copyWith(
              fontSize: 16,
              color: Colors.black87,
            ),
          ),
          const SizedBox(height: 12),
          list,
        ],
      ),
    );
  }

  Widget _buildList(BuildContext context) {
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(
          emptyMessage,
          style: AppTextStyles.montserratMedium.copyWith(
            fontSize: 14,
            color: Colors.grey.shade600,
          ),
        ),
      );
    }

    return Column(
      children: List.generate(items.length, (index) {
        final item = items[index];
        final qty = item.quantity?.toInt() ?? 0;
        final amount = quoteLineItemSellAmount(item);
        return Column(
          children: [
            if (index > 0)
              Divider(height: 1, color: Colors.grey.shade200),
            InkWell(
              onTap:
                  onItemTap ??
                  () => showQuoteLineItemDetailSheet(context, item),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            (item.product ?? item.description ?? 'Charge')
                                .toUpperCase(),
                            style: AppTextStyles.montserratBold.copyWith(
                              fontSize: 13,
                              color: Colors.black87,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            item.chargeType ?? '—',
                            style: AppTextStyles.montserratMedium.copyWith(
                              fontSize: 12,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          'Qty $qty',
                          style: AppTextStyles.montserratMedium.copyWith(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              formatQuoteLineItemMoney(
                                amount,
                                currency: item.displayCurrency,
                              ),
                              style: AppTextStyles.montserratBold.copyWith(
                                fontSize: 14,
                                color: Colors.black87,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              Icons.chevron_right,
                              color: Colors.grey.shade500,
                              size: 22,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      }),
    );
  }
}

void showQuoteLineItemDetailSheet(
  BuildContext context,
  GetQuoteDetailModel item,
) {
  showModalBottomSheet(
    context: context,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (ctx) {
      Widget infoRow(String label, String value) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 2,
                child: Text(
                  label,
                  style: AppTextStyles.montserratMedium.copyWith(
                    fontSize: 14,
                    color: Colors.grey.shade700,
                  ),
                ),
              ),
              Expanded(
                flex: 3,
                child: Text(
                  value,
                  textAlign: TextAlign.right,
                  style: AppTextStyles.montserratSemiBold.copyWith(
                    fontSize: 14,
                    color: Colors.black87,
                  ),
                ),
              ),
            ],
          ),
        );
      }

      return Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              item.product ?? 'Line item',
              style: AppTextStyles.montserratBold.copyWith(fontSize: 16),
            ),
            const SizedBox(height: 12),
            infoRow('Charge type', item.chargeType ?? '—'),
            infoRow('Quantity', '${item.quantity?.toInt() ?? 0}'),
            infoRow(
              'Amount',
              formatQuoteLineItemMoney(
                quoteLineItemSellAmount(item),
                currency: item.displayCurrency,
              ),
            ),
            infoRow(
              'Selling price',
              formatQuoteLineItemMoney(
                quoteLineItemSellingUnitPrice(item),
                currency: item.displayCurrency,
              ),
            ),
            if (item.displayCurrency.isNotEmpty)
              infoRow('Currency', item.displayCurrency),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
}