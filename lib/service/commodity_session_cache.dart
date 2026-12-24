/// Session cache for commodity picker pages and the full catalog.
/// Cleared on logout. Does not change search matching or page order.
class CommoditySessionCache {
  static final Map<String, CommodityCachedPage> pages = {};
  static final Map<String, Future<CommodityCachedPage?>> inFlight = {};
  static List<Map<String, dynamic>>? catalog;
  static Future<void>? catalogFuture;

  static String pageKey(int page, String name) => '$page|${name.trim()}';

  static void clear() {
    pages.clear();
    inFlight.clear();
    catalog = null;
    catalogFuture = null;
  }
}

class CommodityCachedPage {
  final List<Map<String, dynamic>> items;
  final int totalPages;

  const CommodityCachedPage(this.items, this.totalPages);
}
