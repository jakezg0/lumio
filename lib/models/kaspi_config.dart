class KaspiConfig {
  const KaspiConfig({
    this.enabled = false,
    this.useWorkerProxy = false,
    this.workerBaseUrl = '',
    this.merchantId = '',
    this.companyName = '',
    this.storeId = 'PP1',
    this.apiToken = '',
    this.xmlFeedPushUrl = '',
    this.xmlFeedPublicUrl = '',
    this.xmlFeedSecret = '',
    this.defaultMarkupPercent = 0,
    this.commissionPercent = 0,
    this.stockReserve = 0,
    this.autoPushXml = false,
    this.autoPullOrders = false,
    this.lastOrdersSyncAt = '',
    this.lastXmlPushAt = '',
  });

  final bool enabled;
  final bool useWorkerProxy;
  final String workerBaseUrl;
  final String merchantId;
  final String companyName;
  final String storeId;
  final String apiToken;
  final String xmlFeedPushUrl;
  final String xmlFeedPublicUrl;
  final String xmlFeedSecret;
  final double defaultMarkupPercent;
  final double commissionPercent;
  final int stockReserve;
  final bool autoPushXml;
  final bool autoPullOrders;
  final String lastOrdersSyncAt;
  final String lastXmlPushAt;

  String get normalizedWorkerBaseUrl {
    var clean = workerBaseUrl.trim();
    while (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    for (final suffix in const ['/update-kaspi', '/sync-catalog', '/kaspi.xml']) {
      if (clean.endsWith(suffix)) {
        clean = clean.substring(0, clean.length - suffix.length);
      }
    }
    return clean;
  }

  bool get isWorkerProxyActive =>
      useWorkerProxy && normalizedWorkerBaseUrl.isNotEmpty;

  String get effectivePublicXmlUrl {
    if (normalizedWorkerBaseUrl.isNotEmpty) {
      return '$normalizedWorkerBaseUrl/kaspi.xml';
    }
    return xmlFeedPublicUrl.trim();
  }

  bool get isOrdersConfigured => isWorkerProxyActive || apiToken.trim().isNotEmpty;
  bool get isXmlFeedConfigured =>
      isWorkerProxyActive || xmlFeedPushUrl.trim().isNotEmpty;
  bool get isConfigured =>
      merchantId.trim().isNotEmpty || isOrdersConfigured || isXmlFeedConfigured;

  String get effectiveStoreId =>
      storeId.trim().isEmpty ? 'PP1' : storeId.trim();

  double calculateCommission(double saleTotal) {
    if (commissionPercent <= 0 || saleTotal <= 0) return 0.0;
    return ((saleTotal * commissionPercent / 100.0) * 100).roundToDouble() /
        100;
  }

  KaspiConfig copyWith({
    bool? enabled,
    bool? useWorkerProxy,
    String? workerBaseUrl,
    String? merchantId,
    String? companyName,
    String? storeId,
    String? apiToken,
    String? xmlFeedPushUrl,
    String? xmlFeedPublicUrl,
    String? xmlFeedSecret,
    double? defaultMarkupPercent,
    double? commissionPercent,
    int? stockReserve,
    bool? autoPushXml,
    bool? autoPullOrders,
    String? lastOrdersSyncAt,
    String? lastXmlPushAt,
  }) {
    return KaspiConfig(
      enabled: enabled ?? this.enabled,
      useWorkerProxy: useWorkerProxy ?? this.useWorkerProxy,
      workerBaseUrl: workerBaseUrl ?? this.workerBaseUrl,
      merchantId: merchantId ?? this.merchantId,
      companyName: companyName ?? this.companyName,
      storeId: storeId ?? this.storeId,
      apiToken: apiToken ?? this.apiToken,
      xmlFeedPushUrl: xmlFeedPushUrl ?? this.xmlFeedPushUrl,
      xmlFeedPublicUrl: xmlFeedPublicUrl ?? this.xmlFeedPublicUrl,
      xmlFeedSecret: xmlFeedSecret ?? this.xmlFeedSecret,
      defaultMarkupPercent: defaultMarkupPercent ?? this.defaultMarkupPercent,
      commissionPercent: commissionPercent ?? this.commissionPercent,
      stockReserve: stockReserve ?? this.stockReserve,
      autoPushXml: autoPushXml ?? this.autoPushXml,
      autoPullOrders: autoPullOrders ?? this.autoPullOrders,
      lastOrdersSyncAt: lastOrdersSyncAt ?? this.lastOrdersSyncAt,
      lastXmlPushAt: lastXmlPushAt ?? this.lastXmlPushAt,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'enabled': enabled,
      if (useWorkerProxy) 'useWorkerProxy': true,
      if (workerBaseUrl.isNotEmpty) 'workerBaseUrl': workerBaseUrl,
      if (merchantId.isNotEmpty) 'merchantId': merchantId,
      if (companyName.isNotEmpty) 'companyName': companyName,
      if (storeId.isNotEmpty) 'storeId': storeId,
      if (apiToken.isNotEmpty) 'apiToken': apiToken,
      if (xmlFeedPushUrl.isNotEmpty) 'xmlFeedPushUrl': xmlFeedPushUrl,
      if (xmlFeedPublicUrl.isNotEmpty) 'xmlFeedPublicUrl': xmlFeedPublicUrl,
      if (xmlFeedSecret.isNotEmpty) 'xmlFeedSecret': xmlFeedSecret,
      if (defaultMarkupPercent != 0)
        'defaultMarkupPercent': defaultMarkupPercent,
      if (commissionPercent > 0) 'commissionPercent': commissionPercent,
      if (stockReserve > 0) 'stockReserve': stockReserve,
      if (autoPushXml) 'autoPushXml': true,
      if (autoPullOrders) 'autoPullOrders': true,
      if (lastOrdersSyncAt.isNotEmpty) 'lastOrdersSyncAt': lastOrdersSyncAt,
      if (lastXmlPushAt.isNotEmpty) 'lastXmlPushAt': lastXmlPushAt,
    };
  }

  factory KaspiConfig.fromJson(Map<String, dynamic> json) {
    return KaspiConfig(
      enabled: json['enabled'] == true,
      useWorkerProxy: json['useWorkerProxy'] == true,
      workerBaseUrl: (json['workerBaseUrl'] as String?) ?? '',
      merchantId: (json['merchantId'] as String?) ?? '',
      companyName: (json['companyName'] as String?) ?? '',
      storeId: (json['storeId'] as String?)?.trim().isNotEmpty == true
          ? (json['storeId'] as String).trim()
          : 'PP1',
      apiToken: (json['apiToken'] as String?) ?? '',
      xmlFeedPushUrl: (json['xmlFeedPushUrl'] as String?) ?? '',
      xmlFeedPublicUrl: (json['xmlFeedPublicUrl'] as String?) ?? '',
      xmlFeedSecret: (json['xmlFeedSecret'] as String?) ?? '',
      defaultMarkupPercent:
          ((json['defaultMarkupPercent'] as num?)?.toDouble() ?? 0.0)
              .clamp(-90.0, 500.0),
      commissionPercent:
          ((json['commissionPercent'] as num?)?.toDouble() ?? 0.0)
              .clamp(0.0, 50.0),
      stockReserve: ((json['stockReserve'] as num?)?.toInt() ?? 0).clamp(0, 9999),
      autoPushXml: json['autoPushXml'] == true,
      autoPullOrders: json['autoPullOrders'] == true,
      lastOrdersSyncAt: (json['lastOrdersSyncAt'] as String?) ?? '',
      lastXmlPushAt: (json['lastXmlPushAt'] as String?) ?? '',
    );
  }
}
