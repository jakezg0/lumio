import 'dart:convert';
import 'dart:io';

import '../models/kaspi_config.dart';
import '../models/product.dart';

class KaspiSyncException implements Exception {
  const KaspiSyncException(this.message);
  final String message;

  @override
  String toString() => message;
}

class KaspiOrderItem {
  const KaspiOrderItem({
    required this.entryId,
    required this.sku,
    required this.name,
    required this.quantity,
    required this.unitPrice,
    required this.totalPrice,
  });

  final String entryId;
  final String sku;
  final String name;
  final double quantity;
  final double unitPrice;
  final double totalPrice;
}

class KaspiOrder {
  const KaspiOrder({
    required this.id,
    required this.code,
    required this.state,
    required this.status,
    required this.totalPrice,
    required this.customerName,
    required this.customerPhone,
    required this.creationDate,
    this.preOrder = false,
    this.deliveryMode = '',
    this.items = const [],
  });

  final String id;
  final String code;
  final String state;
  final String status;
  final double totalPrice;
  final String customerName;
  final String customerPhone;
  final DateTime creationDate;
  final bool preOrder;
  final String deliveryMode;
  final List<KaspiOrderItem> items;

  String get externalOrderId => 'kaspi_$id';

  bool get isCancelledOrReturned =>
      status == 'CANCELLED' ||
      status == 'CANCELLING' ||
      status == 'RETURNED' ||
      status == 'KASPI_DELIVERY_RETURN_REQUESTED' ||
      status == 'RETURN_ACCEPTED_BY_MERCHANT';

  bool get isWaitingAccept => status == 'APPROVED_BY_BANK';

  KaspiOrder copyWith({List<KaspiOrderItem>? items}) {
    return KaspiOrder(
      id: id,
      code: code,
      state: state,
      status: status,
      totalPrice: totalPrice,
      customerName: customerName,
      customerPhone: customerPhone,
      creationDate: creationDate,
      preOrder: preOrder,
      deliveryMode: deliveryMode,
      items: items ?? this.items,
    );
  }
}

class KaspiXmlBuildResult {
  const KaspiXmlBuildResult({
    required this.xml,
    required this.includedCount,
    required this.skippedNoSkuCount,
    required this.skippedInvalidSkuCount,
    required this.skippedZeroPriceCount,
    this.warnings = const [],
  });

  final String xml;
  final int includedCount;
  final int skippedNoSkuCount;
  final int skippedInvalidSkuCount;
  final int skippedZeroPriceCount;
  final List<String> warnings;
}

class KaspiOrderSyncResult {
  const KaspiOrderSyncResult({
    required this.importedCount,
    required this.updatedStatusCount,
    required this.cancelledRestoredCount,
    required this.skippedExistingCount,
    this.unmatchedSkus = const [],
  });

  final int importedCount;
  final int updatedStatusCount;
  final int cancelledRestoredCount;
  final int skippedExistingCount;
  final List<String> unmatchedSkus;
}

class KaspiWorkerHealth {
  const KaspiWorkerHealth({
    required this.ok,
    required this.mode,
    required this.hasFeed,
    required this.offersCount,
    required this.cachedOrdersCount,
    required this.pendingDeductionsCount,
    required this.hasKaspiToken,
    required this.hasTelegram,
    required this.xmlUpdatedAt,
    required this.lastCronAt,
    required this.lastCronError,
  });

  final bool ok;
  final String mode;
  final bool hasFeed;
  final int offersCount;
  final int cachedOrdersCount;
  final int pendingDeductionsCount;
  final bool hasKaspiToken;
  final bool hasTelegram;
  final String xmlUpdatedAt;
  final String lastCronAt;
  final String lastCronError;

  factory KaspiWorkerHealth.fromJson(Map<String, dynamic> json) {
    return KaspiWorkerHealth(
      ok: json['ok'] == true,
      mode: (json['mode'] as String?) ?? '24x7-cron',
      hasFeed: json['hasFeed'] == true,
      offersCount: (json['offersCount'] as num?)?.toInt() ?? 0,
      cachedOrdersCount: (json['cachedOrdersCount'] as num?)?.toInt() ?? 0,
      pendingDeductionsCount:
          (json['pendingDeductionsCount'] as num?)?.toInt() ?? 0,
      hasKaspiToken: json['hasKaspiToken'] == true,
      hasTelegram: json['hasTelegram'] == true,
      xmlUpdatedAt: (json['xmlUpdatedAt'] as String?) ?? '',
      lastCronAt: (json['lastCronAt'] as String?) ?? '',
      lastCronError: (json['lastCronError'] as String?) ?? '',
    );
  }
}

class KaspiService {
  const KaspiService();

  static const String apiBaseUrl = 'https://kaspi.kz/shop/api/v2';
  static HttpClient? _sharedClient;

  static HttpClient _httpClient() {
    return _sharedClient ??= (HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..idleTimeout = const Duration(seconds: 30)
      ..maxConnectionsPerHost = 6);
  }

  static final RegExp _validSkuPattern = RegExp(r'^[A-Za-z0-9._-]{1,20}$');

  /// Kaspi requires SKU up to 20 chars containing Latin letters, digits, `-`, `_`, `.`.
  static bool isValidKaspiSku(String raw) {
    final s = raw.trim();
    return s.isNotEmpty && _validSkuPattern.hasMatch(s);
  }

  static String xmlEscape(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  static String _formatXmlDate(DateTime dt) {
    final l = dt.toLocal();
    final y = l.year.toString().padLeft(4, '0');
    final m = l.month.toString().padLeft(2, '0');
    final d = l.day.toString().padLeft(2, '0');
    final hh = l.hour.toString().padLeft(2, '0');
    final mm = l.minute.toString().padLeft(2, '0');
    final ss = l.second.toString().padLeft(2, '0');
    return '$y-$m-${d}T$hh:$mm:$ss';
  }

  /// Generates a Kaspi Merchant XML price list (`kaspi_catalog`).
  static KaspiXmlBuildResult buildPriceListXml({
    required List<Product> products,
    required KaspiConfig config,
    required String fallbackShopName,
    bool includeAllWithSku = false,
    DateTime? now,
  }) {
    final ts = _formatXmlDate(now ?? DateTime.now());
    final company = config.companyName.trim().isNotEmpty
        ? config.companyName.trim()
        : (fallbackShopName.trim().isNotEmpty ? fallbackShopName.trim() : 'Lumio');
    final merchantId = config.merchantId.trim();
    final storeId = config.effectiveStoreId;
    final reserve = config.stockReserve < 0 ? 0 : config.stockReserve;

    final buf = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="utf-8"?>')
      ..writeln(
        '<kaspi_catalog date="$ts" '
        'xmlns="kaspiShopping" '
        'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" '
        'xsi:schemaLocation="kaspiShopping http://kaspi.kz/kaspishopping.xsd">',
      )
      ..writeln('  <company>${xmlEscape(company)}</company>')
      ..writeln('  <merchantid>${xmlEscape(merchantId)}</merchantid>')
      ..writeln('  <offers>');

    var included = 0;
    var skippedNoSku = 0;
    var skippedInvalidSku = 0;
    var skippedZeroPrice = 0;
    final warnings = <String>[];
    final seenSkus = <String>{};

    for (final p in products) {
      if (!p.isActive) continue;
      if (!includeAllWithSku && !p.kaspiEnabled) continue;

      final sku = p.effectiveKaspiSku;
      if (sku.isEmpty) {
        skippedNoSku += 1;
        warnings.add('${p.name}: нет SKU');
        continue;
      }
      if (!isValidKaspiSku(sku)) {
        skippedInvalidSku += 1;
        warnings.add('${p.name}: некорректный SKU «$sku» (нужно до 20 лат./цифр)');
        continue;
      }
      final skuKey = sku.toLowerCase();
      if (!seenSkus.add(skuKey)) {
        warnings.add('${p.name}: дубликат SKU «$sku» пропущен');
        continue;
      }

      final price = p
          .effectiveKaspiPrice(defaultMarkupPercent: config.defaultMarkupPercent)
          .round();
      if (price <= 0) {
        skippedZeroPrice += 1;
        warnings.add('${p.name}: нулевая цена');
        continue;
      }

      final rawStock = p.stock.floor();
      final availableQty = rawStock - reserve;
      final isAvailable = availableQty >= 1;
      final preOrder = p.kaspiPreOrderDays.clamp(0, 30);

      final String availabilityTag;
      if (isAvailable) {
        availabilityTag =
            '<availability available="yes" storeId="${xmlEscape(storeId)}" stockCount="$availableQty"/>';
      } else if (preOrder > 0) {
        availabilityTag =
            '<availability available="yes" storeId="${xmlEscape(storeId)}" preOrder="$preOrder"/>';
      } else {
        availabilityTag =
            '<availability available="no" storeId="${xmlEscape(storeId)}" stockCount="0"/>';
      }

      final modelName =
          p.printName.trim().isNotEmpty ? p.printName.trim() : p.name.trim();
      final brand = p.kaspiBrand.trim();

      buf
        ..writeln('    <offer sku="${xmlEscape(sku)}">')
        ..writeln('      <model>${xmlEscape(modelName)}</model>');
      if (brand.isNotEmpty) {
        buf.writeln('      <brand>${xmlEscape(brand)}</brand>');
      }
      buf
        ..writeln('      <availabilities>')
        ..writeln('        $availabilityTag')
        ..writeln('      </availabilities>')
        ..writeln('      <price>$price</price>')
        ..writeln('    </offer>');

      included += 1;
    }

    buf
      ..writeln('  </offers>')
      ..writeln('</kaspi_catalog>');

    return KaspiXmlBuildResult(
      xml: buf.toString(),
      includedCount: included,
      skippedNoSkuCount: skippedNoSku,
      skippedInvalidSkuCount: skippedInvalidSku,
      skippedZeroPriceCount: skippedZeroPrice,
      warnings: warnings,
    );
  }

  /// Pushes generated XML to a Cloudflare Worker or custom HTTPS endpoint.
  Future<void> pushXmlFeed({
    required String pushUrl,
    required String xmlContent,
    String secret = '',
  }) async {
    final cleanUrl = pushUrl.trim();
    if (cleanUrl.isEmpty) {
      throw const KaspiSyncException('URL для публикации XML не указан');
    }
    final uri = Uri.tryParse(cleanUrl);
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
      throw const KaspiSyncException('Некорректный URL для XML-фида');
    }

    final client = _httpClient();
    final bytes = utf8.encode(xmlContent);
    final request = await client.postUrl(uri);
    request.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/xml; charset=utf-8',
    );
    if (secret.trim().isNotEmpty) {
      request.headers.set('X-Feed-Secret', secret.trim());
    }
    request.contentLength = bytes.length;
    request.add(bytes);
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw KaspiSyncException(
        'Ошибка публикации XML (HTTP ${response.statusCode}): $body',
      );
    }
  }

  /// Builds structured JSON catalog payload for the 24/7 Cloudflare Worker `/sync-catalog`.
  static ({Map<String, dynamic> payload, KaspiXmlBuildResult preview})
      buildWorkerCatalogPayload({
    required List<Product> products,
    required KaspiConfig config,
    required String fallbackShopName,
    required List<String> importedOrderIds,
    bool includeAllWithSku = false,
  }) {
    final preview = buildPriceListXml(
      products: products,
      config: config,
      fallbackShopName: fallbackShopName,
      includeAllWithSku: includeAllWithSku,
    );

    final company = config.companyName.trim().isNotEmpty
        ? config.companyName.trim()
        : (fallbackShopName.trim().isNotEmpty ? fallbackShopName.trim() : 'Lumio');
    final offers = <Map<String, dynamic>>[];
    final seenSkus = <String>{};

    for (final p in products) {
      if (!p.isActive) continue;
      if (!includeAllWithSku && !p.kaspiEnabled) continue;
      final sku = p.effectiveKaspiSku;
      if (!isValidKaspiSku(sku)) continue;
      if (!seenSkus.add(sku.toLowerCase())) continue;
      final price = p
          .effectiveKaspiPrice(defaultMarkupPercent: config.defaultMarkupPercent)
          .round();
      if (price <= 0) continue;

      final modelName =
          p.printName.trim().isNotEmpty ? p.printName.trim() : p.name.trim();
      offers.add({
        'sku': sku,
        'model': modelName,
        if (p.kaspiBrand.trim().isNotEmpty) 'brand': p.kaspiBrand.trim(),
        'price': price,
        'stock': p.stock.floor(),
        if (p.kaspiPreOrderDays > 0)
          'preOrderDays': p.kaspiPreOrderDays.clamp(0, 30),
      });
    }

    return (
      payload: {
        'merchantId': config.merchantId.trim(),
        'companyName': company,
        'storeId': config.effectiveStoreId,
        'stockReserve': config.stockReserve < 0 ? 0 : config.stockReserve,
        'offers': offers,
        'importedOrderIds': importedOrderIds,
      },
      preview: preview,
    );
  }

  Future<Map<String, dynamic>> _workerRequest({
    required String method,
    required String workerBaseUrl,
    required String path,
    String secret = '',
    Map<String, dynamic>? jsonBody,
  }) async {
    var base = workerBaseUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.isEmpty) {
      throw const KaspiSyncException('URL Cloudflare Worker не указан');
    }
    final uri = Uri.tryParse('$base$path');
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
      throw const KaspiSyncException('Некорректный URL Cloudflare Worker');
    }

    final client = _httpClient();
    final HttpClientRequest request;
    if (method == 'POST') {
      request = await client.postUrl(uri);
    } else {
      request = await client.getUrl(uri);
    }
    if (secret.trim().isNotEmpty) {
      request.headers.set('X-Feed-Secret', secret.trim());
    }
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (jsonBody != null) {
      final bytes = utf8.encode(jsonEncode(jsonBody));
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/json; charset=utf-8',
      );
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode == 403) {
      throw const KaspiSyncException(
        'Worker отклонил X-Feed-Secret (403). Проверьте секретный ключ.',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw KaspiSyncException('Worker HTTP ${response.statusCode}: $body');
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const KaspiSyncException('Некорректный JSON-ответ от Worker');
    }
    if (decoded['ok'] == false) {
      throw KaspiSyncException(
        (decoded['error'] as String?) ?? 'Ошибка Cloudflare Worker',
      );
    }
    return decoded;
  }

  Future<KaspiWorkerHealth> checkWorkerHealth({
    required String workerBaseUrl,
    String secret = '',
  }) async {
    final decoded = await _workerRequest(
      method: 'GET',
      workerBaseUrl: workerBaseUrl,
      path: '/health',
      secret: secret,
    );
    return KaspiWorkerHealth.fromJson(decoded);
  }

  Future<({int offersCount, int pendingOrdersCount, String updatedAt})>
      pushCatalogToWorker({
    required String workerBaseUrl,
    required Map<String, dynamic> payload,
    String secret = '',
  }) async {
    final decoded = await _workerRequest(
      method: 'POST',
      workerBaseUrl: workerBaseUrl,
      path: '/sync-catalog',
      secret: secret,
      jsonBody: payload,
    );
    return (
      offersCount: (decoded['offersCount'] as num?)?.toInt() ?? 0,
      pendingOrdersCount: (decoded['pendingOrdersCount'] as num?)?.toInt() ?? 0,
      updatedAt: (decoded['updatedAt'] as String?) ?? '',
    );
  }

  static List<KaspiOrder> parseWorkerOrdersPayload(
    Map<String, dynamic> decoded,
  ) {
    final rawList = decoded['orders'] as List<dynamic>? ?? const [];
    final orders = <KaspiOrder>[];
    for (final raw in rawList.whereType<Map<String, dynamic>>()) {
      final id = '${raw['id'] ?? ''}'.trim();
      if (id.isEmpty) continue;
      final creationMs = (raw['creationDateMs'] as num?)?.toInt();
      final rawItems = raw['items'] as List<dynamic>? ?? const [];
      final items = <KaspiOrderItem>[];
      for (final it in rawItems.whereType<Map<String, dynamic>>()) {
        items.add(
          KaspiOrderItem(
            entryId: '${it['entryId'] ?? ''}'.trim(),
            sku: '${it['sku'] ?? ''}'.trim(),
            name: '${it['name'] ?? ''}'.trim(),
            quantity: (it['quantity'] as num?)?.toDouble() ?? 1.0,
            unitPrice: (it['unitPrice'] as num?)?.toDouble() ?? 0.0,
            totalPrice: (it['totalPrice'] as num?)?.toDouble() ?? 0.0,
          ),
        );
      }
      orders.add(
        KaspiOrder(
          id: id,
          code: '${raw['code'] ?? id}'.trim(),
          state: '${raw['state'] ?? ''}'.trim(),
          status: '${raw['status'] ?? ''}'.trim(),
          totalPrice: (raw['totalPrice'] as num?)?.toDouble() ?? 0.0,
          customerName: '${raw['customerName'] ?? ''}'.trim(),
          customerPhone: '${raw['customerPhone'] ?? ''}'.trim(),
          creationDate: creationMs != null
              ? DateTime.fromMillisecondsSinceEpoch(creationMs)
              : DateTime.now(),
          preOrder: raw['preOrder'] == true,
          deliveryMode: '${raw['deliveryMode'] ?? ''}'.trim(),
          items: items,
        ),
      );
    }
    orders.sort((a, b) => b.creationDate.compareTo(a.creationDate));
    return orders;
  }

  Future<List<KaspiOrder>> fetchOrdersFromWorker({
    required String workerBaseUrl,
    String secret = '',
    bool refresh = false,
    int daysBack = 7,
  }) async {
    final path =
        '/orders?days=${daysBack.clamp(1, 14)}${refresh ? '&refresh=1' : ''}';
    final decoded = await _workerRequest(
      method: 'GET',
      workerBaseUrl: workerBaseUrl,
      path: path,
      secret: secret,
    );
    return parseWorkerOrdersPayload(decoded);
  }

  Future<void> acceptOrderViaWorker({
    required String workerBaseUrl,
    required String orderId,
    required String orderCode,
    String secret = '',
  }) async {
    await _workerRequest(
      method: 'POST',
      workerBaseUrl: workerBaseUrl,
      path: '/orders/accept',
      secret: secret,
      jsonBody: {
        'orderId': orderId,
        'orderCode': orderCode,
      },
    );
  }

  Future<void> cancelOrderViaWorker({
    required String workerBaseUrl,
    required String orderId,
    required String orderCode,
    String secret = '',
    String reason = 'MERCHANT_OUT_OF_STOCK',
  }) async {
    await _workerRequest(
      method: 'POST',
      workerBaseUrl: workerBaseUrl,
      path: '/orders/cancel',
      secret: secret,
      jsonBody: {
        'orderId': orderId,
        'orderCode': orderCode,
        'reason': reason,
      },
    );
  }

  Future<Map<String, dynamic>> _apiGet(
    String pathAndQuery,
    String apiToken,
  ) async {
    final token = apiToken.trim();
    if (token.isEmpty) {
      throw const KaspiSyncException('API-токен Kaspi не указан');
    }
    final uri = Uri.parse(
      pathAndQuery.startsWith('http') ? pathAndQuery : '$apiBaseUrl$pathAndQuery',
    );
    final client = _httpClient();
    final request = await client.getUrl(uri);
    request.headers.set('X-Auth-Token', token);
    request.headers.set(HttpHeaders.acceptHeader, 'application/vnd.api+json');
    request.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/vnd.api+json',
    );
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const KaspiSyncException(
        'Kaspi отклонил X-Auth-Token (401/403). Проверьте токен в Кабинете продавца.',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw KaspiSyncException('Kaspi API HTTP ${response.statusCode}: $body');
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const KaspiSyncException('Некорректный JSON-ответ от Kaspi API');
    }
    return decoded;
  }

  Future<Map<String, dynamic>> _apiPost(
    String path,
    String apiToken,
    Map<String, dynamic> payload,
  ) async {
    final token = apiToken.trim();
    if (token.isEmpty) {
      throw const KaspiSyncException('API-токен Kaspi не указан');
    }
    final uri = Uri.parse('$apiBaseUrl$path');
    final client = _httpClient();
    final bytes = utf8.encode(jsonEncode(payload));
    final request = await client.postUrl(uri);
    request.headers.set('X-Auth-Token', token);
    request.headers.set(HttpHeaders.acceptHeader, 'application/vnd.api+json');
    request.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/vnd.api+json',
    );
    request.contentLength = bytes.length;
    request.add(bytes);
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const KaspiSyncException(
        'Kaspi отклонил X-Auth-Token (401/403). Проверьте токен в Кабинете продавца.',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw KaspiSyncException('Kaspi API HTTP ${response.statusCode}: $body');
    }
    if (body.trim().isEmpty) return const {};
    final decoded = jsonDecode(body);
    return decoded is Map<String, dynamic> ? decoded : const {};
  }

  /// Parses Kaspi JSON:API `/shop/api/v2/orders` payload into [KaspiOrder] list.
  static List<KaspiOrder> parseOrdersPayload(Map<String, dynamic> decoded) {
    final dataList = decoded['data'] as List<dynamic>? ?? const [];
    final includedList = decoded['included'] as List<dynamic>? ?? const [];

    final includedEntries = <String, Map<String, dynamic>>{};
    final includedProducts = <String, Map<String, dynamic>>{};
    for (final raw in includedList.whereType<Map<String, dynamic>>()) {
      final type = '${raw['type'] ?? ''}';
      final id = '${raw['id'] ?? ''}';
      if (id.isEmpty) continue;
      if (type == 'orderentries') {
        includedEntries[id] = raw;
      } else if (type == 'masterproducts' || type == 'merchantproducts') {
        includedProducts[id] = raw;
      }
    }

    final orders = <KaspiOrder>[];
    for (final raw in dataList.whereType<Map<String, dynamic>>()) {
      final id = '${raw['id'] ?? ''}'.trim();
      if (id.isEmpty) continue;
      final attrs = raw['attributes'] as Map<String, dynamic>? ?? const {};
      final code = '${attrs['code'] ?? id}'.trim();
      final state = '${attrs['state'] ?? ''}'.trim();
      final status = '${attrs['status'] ?? ''}'.trim();
      final totalPrice = (attrs['totalPrice'] as num?)?.toDouble() ?? 0.0;
      final creationMs = (attrs['creationDate'] as num?)?.toInt();
      final creationDate = creationMs != null
          ? DateTime.fromMillisecondsSinceEpoch(creationMs)
          : DateTime.now();
      final preOrder = attrs['preOrder'] == true;
      final deliveryMode = '${attrs['deliveryMode'] ?? ''}'.trim();

      final customer = attrs['customer'] as Map<String, dynamic>? ?? const {};
      final firstName = '${customer['firstName'] ?? ''}'.trim();
      final lastName = '${customer['lastName'] ?? ''}'.trim();
      final customerName = [firstName, lastName]
          .where((s) => s.isNotEmpty)
          .join(' ')
          .trim();
      final customerPhone = '${customer['cellPhone'] ?? ''}'.trim();

      final items = <KaspiOrderItem>[];
      final rels = raw['relationships'] as Map<String, dynamic>? ?? const {};
      final entriesRel = rels['entries'] as Map<String, dynamic>? ?? const {};
      final entryRefs = entriesRel['data'] as List<dynamic>? ?? const [];
      for (final ref in entryRefs.whereType<Map<String, dynamic>>()) {
        final entryId = '${ref['id'] ?? ''}'.trim();
        final entryObj = includedEntries[entryId];
        if (entryObj != null) {
          items.add(
            parseOrderEntryObject(entryObj, includedProducts: includedProducts),
          );
        }
      }

      orders.add(
        KaspiOrder(
          id: id,
          code: code,
          state: state,
          status: status,
          totalPrice: totalPrice,
          customerName: customerName,
          customerPhone: customerPhone,
          creationDate: creationDate,
          preOrder: preOrder,
          deliveryMode: deliveryMode,
          items: items,
        ),
      );
    }
    return orders;
  }

  static KaspiOrderItem parseOrderEntryObject(
    Map<String, dynamic> entryObj, {
    Map<String, Map<String, dynamic>> includedProducts = const {},
    String? overrideSku,
    String? overrideName,
  }) {
    final entryId = '${entryObj['id'] ?? ''}'.trim();
    final attrs = entryObj['attributes'] as Map<String, dynamic>? ?? const {};
    final qty = (attrs['quantity'] as num?)?.toDouble() ?? 1.0;
    final basePrice = (attrs['basePrice'] as num?)?.toDouble() ?? 0.0;
    final totalPrice =
        (attrs['totalPrice'] as num?)?.toDouble() ?? (basePrice * qty);
    final unitPrice = basePrice > 0
        ? basePrice
        : (qty > 0 ? totalPrice / qty : totalPrice);

    final offer = attrs['offer'] as Map<String, dynamic>? ?? const {};
    var sku = (overrideSku ?? '').trim();
    if (sku.isEmpty) {
      sku = '${offer['code'] ?? attrs['sku'] ?? ''}'.trim();
    }
    var name = (overrideName ?? '').trim();
    if (name.isEmpty) {
      name = '${offer['name'] ?? attrs['name'] ?? ''}'.trim();
    }

    if (sku.isEmpty || name.isEmpty) {
      final rels = entryObj['relationships'] as Map<String, dynamic>? ?? const {};
      final prodRel = rels['product'] as Map<String, dynamic>? ?? const {};
      final prodData = prodRel['data'] as Map<String, dynamic>? ?? const {};
      final prodId = '${prodData['id'] ?? ''}'.trim();
      final prodObj = includedProducts[prodId];
      if (prodObj != null) {
        final pAttrs =
            prodObj['attributes'] as Map<String, dynamic>? ?? const {};
        if (sku.isEmpty) sku = '${pAttrs['code'] ?? ''}'.trim();
        if (name.isEmpty) name = '${pAttrs['name'] ?? ''}'.trim();
      }
    }

    if (name.isEmpty) {
      name = sku.isNotEmpty ? 'Kaspi SKU $sku' : 'Kaspi Item';
    }

    return KaspiOrderItem(
      entryId: entryId,
      sku: sku,
      name: name,
      quantity: qty > 0 ? qty : 1.0,
      unitPrice: unitPrice,
      totalPrice: totalPrice,
    );
  }

  /// Fetches recent orders from Kaspi Merchant API v2 and resolves their line items.
  Future<List<KaspiOrder>> fetchOrders({
    required String apiToken,
    int daysBack = 7,
    List<String> states = const [
      'NEW',
      'SIGN_REQUIRED',
      'PICKUP',
      'DELIVERY',
      'KASPI_DELIVERY',
      'ARCHIVE',
    ],
  }) async {
    final now = DateTime.now();
    final sinceMs = now
        .subtract(Duration(days: daysBack.clamp(1, 14)))
        .millisecondsSinceEpoch;
    final untilMs = now.millisecondsSinceEpoch;

    final byId = <String, KaspiOrder>{};
    for (final state in states) {
      final query =
          '/orders?page[number]=0&page[size]=50'
          '&filter[orders][state]=$state'
          '&filter[orders][creationDate][\$ge]=$sinceMs'
          '&filter[orders][creationDate][\$le]=$untilMs'
          '&include[orders]=entries';
      final decoded = await _apiGet(query, apiToken);
      for (final order in parseOrdersPayload(decoded)) {
        byId[order.id] = order;
      }
    }

    final resolved = <KaspiOrder>[];
    for (final order in byId.values) {
      if (order.items.isNotEmpty &&
          order.items.every((i) => i.sku.isNotEmpty)) {
        resolved.add(order);
        continue;
      }
      try {
        final entries = await fetchOrderEntries(
          apiToken: apiToken,
          orderId: order.id,
        );
        resolved.add(order.copyWith(items: entries));
      } catch (_) {
        resolved.add(order);
      }
    }

    resolved.sort((a, b) => b.creationDate.compareTo(a.creationDate));
    return resolved;
  }

  Future<List<KaspiOrderItem>> fetchOrderEntries({
    required String apiToken,
    required String orderId,
  }) async {
    final decoded = await _apiGet('/orders/$orderId/entries', apiToken);
    final rawEntries = decoded['data'] as List<dynamic>? ?? const [];
    final items = <KaspiOrderItem>[];
    for (final raw in rawEntries.whereType<Map<String, dynamic>>()) {
      var item = parseOrderEntryObject(raw);
      if (item.sku.isEmpty && item.entryId.isNotEmpty) {
        try {
          final prodRes = await _apiGet(
            '/orderentries/${item.entryId}/product',
            apiToken,
          );
          final prodData = prodRes['data'] as Map<String, dynamic>? ?? const {};
          final pAttrs =
              prodData['attributes'] as Map<String, dynamic>? ?? const {};
          final prodCode = '${pAttrs['code'] ?? ''}'.trim();
          final prodName = '${pAttrs['name'] ?? ''}'.trim();
          item = parseOrderEntryObject(
            raw,
            overrideSku: prodCode,
            overrideName: prodName,
          );
        } catch (_) {
          // Keep entry even if product lookup fails.
        }
      }
      items.add(item);
    }
    return items;
  }

  /// Accepts an approved order (`APPROVED_BY_BANK` -> `ACCEPTED_BY_MERCHANT`).
  Future<void> acceptOrder({
    required String apiToken,
    required String orderId,
    required String orderCode,
  }) async {
    await _apiPost(
      '/orders',
      apiToken,
      {
        'data': {
          'type': 'orders',
          'id': orderId,
          'attributes': {
            'code': orderCode,
            'status': 'ACCEPTED_BY_MERCHANT',
          },
        },
      },
    );
  }

  /// Cancels an order in Kaspi Merchant API v2.
  Future<void> cancelOrder({
    required String apiToken,
    required String orderId,
    required String orderCode,
    String reason = 'MERCHANT_OUT_OF_STOCK',
  }) async {
    await _apiPost(
      '/orders',
      apiToken,
      {
        'data': {
          'type': 'orders',
          'id': orderId,
          'attributes': {
            'code': orderCode,
            'status': 'CANCELLED',
            'cancellationReason': reason,
          },
        },
      },
    );
  }

  static const String cloudflareWorkerTemplate = r'''
// Полный код 24/7 Cloudflare Worker (с Cron каждые 5 мин, защитой от оверселлинга
// и прокси Kaspi Merchant API v2) находится в файле:
// cloudflare_worker/worker.js + cloudflare_worker/wrangler.toml
//
// Краткая инструкция развёртывания (бесплатно):
// 1. cd cloudflare_worker && npx wrangler login
// 2. npx wrangler kv namespace create KASPI_KV (вставьте id в wrangler.toml)
// 3. npx wrangler secret put KASPI_API_TOKEN
// 4. npx wrangler secret put FEED_SECRET
// 5. npx wrangler deploy
// 6. В Кабинете Kaspi укажите URL прайс-листа: https://<worker>.workers.dev/kaspi.xml
''';
}
