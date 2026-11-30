import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_application_1/models/kaspi_config.dart';
import 'package:flutter_application_1/models/product.dart';
import 'package:flutter_application_1/models/sale.dart';
import 'package:flutter_application_1/services/export_service.dart';
import 'package:flutter_application_1/services/google_sheets_service.dart';
import 'package:flutter_application_1/services/inventory_storage.dart';
import 'package:flutter_application_1/services/kaspi_service.dart';
import 'package:flutter_application_1/state/shop_controller.dart';

void main() {
  test('KaspiService.buildPriceListXml formats offers, reserve, markup, preOrder, and escapes XML', () {
    final now = DateTime(2026, 11, 26, 20, 30, 0);
    const config = KaspiConfig(
      enabled: true,
      merchantId: '30123456',
      companyName: 'Lumio & Co',
      storeId: 'PP1',
      defaultMarkupPercent: 10,
      stockReserve: 2,
    );

    final products = [
      Product(
        id: 'p1',
        name: 'Плинтус "Белый" & Профиль',
        category: 'Плинтусы',
        sku: '4601234567890',
        costPrice: 500,
        sellPrice: 1000,
        stock: 10.8,
        kaspiEnabled: true,
        kaspiBrand: 'Deconika',
        updatedAt: now,
      ),
      Product(
        id: 'p2',
        name: 'Угол наружный',
        category: 'Фурнитура',
        sku: '111',
        kaspiSku: 'UGOL-01',
        costPrice: 100,
        sellPrice: 200,
        kaspiPrice: 350,
        stock: 1, // 1 - reserve(2) <= 0, falls back to preOrder
        kaspiEnabled: true,
        kaspiPreOrderDays: 5,
        updatedAt: now,
      ),
      Product(
        id: 'p3',
        name: 'Нет в наличии',
        category: 'Фурнитура',
        sku: 'OUT-01',
        costPrice: 100,
        sellPrice: 200,
        stock: 0,
        kaspiEnabled: true,
        updatedAt: now,
      ),
      Product(
        id: 'p4',
        name: 'Невалидный SKU',
        category: 'Фурнитура',
        sku: 'КИРИЛЛИЦА-123',
        costPrice: 100,
        sellPrice: 200,
        stock: 5,
        kaspiEnabled: true,
        updatedAt: now,
      ),
      Product(
        id: 'p5',
        name: 'Выключенный товар',
        category: 'Фурнитура',
        sku: 'OFF-01',
        costPrice: 100,
        sellPrice: 200,
        stock: 5,
        kaspiEnabled: false,
        updatedAt: now,
      ),
    ];

    final res = KaspiService.buildPriceListXml(
      products: products,
      config: config,
      fallbackShopName: 'Lumio',
      now: now,
    );

    expect(res.includedCount, 3);
    expect(res.skippedInvalidSkuCount, 1);
    expect(res.xml, contains('<company>Lumio &amp; Co</company>'));
    expect(res.xml, contains('<merchantid>30123456</merchantid>'));
    // p1: floor(10.8) - 2 = 8, 1000 * 1.10 = 1100
    expect(res.xml, contains('<offer sku="4601234567890">'));
    expect(
      res.xml,
      contains('<model>Плинтус &quot;Белый&quot; &amp; Профиль</model>'),
    );
    expect(res.xml, contains('<brand>Deconika</brand>'));
    expect(
      res.xml,
      contains('<availability available="yes" storeId="PP1" stockCount="8"/>'),
    );
    expect(res.xml, contains('<price>1100</price>'));
    // p2: custom kaspiSku + kaspiPrice + preOrder
    expect(res.xml, contains('<offer sku="UGOL-01">'));
    expect(
      res.xml,
      contains('<availability available="yes" storeId="PP1" preOrder="5"/>'),
    );
    expect(res.xml, contains('<price>350</price>'));
    // p3: unavailable
    expect(res.xml, contains('<offer sku="OUT-01">'));
    expect(
      res.xml,
      contains('<availability available="no" storeId="PP1" stockCount="0"/>'),
    );
    // p4 & p5 excluded
    expect(res.xml, isNot(contains('КИРИЛЛИЦА-123')));
    expect(res.xml, isNot(contains('OFF-01')));
  });

  test('KaspiService.parseOrdersPayload parses JSON:API v2 response and entries', () {
    final payload = <String, dynamic>{
      'data': [
        {
          'type': 'orders',
          'id': '987654321',
          'attributes': {
            'code': '412345678',
            'state': 'NEW',
            'status': 'APPROVED_BY_BANK',
            'totalPrice': 2200,
            'creationDate': 1764170000000,
            'preOrder': false,
            'deliveryMode': 'DELIVERY_LOCAL',
            'customer': {
              'firstName': 'Алия',
              'lastName': 'Серикова',
              'cellPhone': '77015551234',
            },
          },
          'relationships': {
            'entries': {
              'data': [
                {'type': 'orderentries', 'id': 'ent_1'},
              ],
            },
          },
        },
      ],
      'included': [
        {
          'type': 'orderentries',
          'id': 'ent_1',
          'attributes': {
            'quantity': 2,
            'basePrice': 1100,
            'totalPrice': 2200,
            'offer': {
              'code': '4601234567890',
              'name': 'Плинтус Белый',
            },
          },
        },
      ],
    };

    final orders = KaspiService.parseOrdersPayload(payload);
    expect(orders.length, 1);
    final o = orders.first;
    expect(o.id, '987654321');
    expect(o.code, '412345678');
    expect(o.status, 'APPROVED_BY_BANK');
    expect(o.customerName, 'Алия Серикова');
    expect(o.customerPhone, '77015551234');
    expect(o.items.length, 1);
    expect(o.items.first.sku, '4601234567890');
    expect(o.items.first.quantity, 2);
    expect(o.items.first.unitPrice, 1100);
  });

  test('ShopController.applyKaspiOrders deducts stock, stays idempotent, and restores stock on cancellation', () async {
    final storage = InMemoryInventoryStorage();
    final controller = ShopController(storage: storage);
    await controller.initialize();

    final prod = await controller.addProduct(
      name: 'Плинтус 55мм',
      category: 'Плинтусы',
      sku: '4601234567890',
      costPrice: 600,
      sellPrice: 1000,
      stock: 10,
      kaspiEnabled: true,
      kaspiPrice: 1100,
    );

    final order1 = KaspiOrder(
      id: 'ord_100',
      code: '500100',
      state: 'NEW',
      status: 'APPROVED_BY_BANK',
      totalPrice: 3300,
      customerName: 'Айдос',
      customerPhone: '+7 701 111 22 33',
      creationDate: DateTime(2026, 11, 26, 15, 0),
      items: const [
        KaspiOrderItem(
          entryId: 'e1',
          sku: '4601234567890',
          name: 'Плинтус 55мм',
          quantity: 3,
          unitPrice: 1100,
          totalPrice: 3300,
        ),
      ],
    );

    final firstRes = await controller.applyKaspiOrders([order1]);
    expect(firstRes.importedCount, 1);
    expect(firstRes.unmatchedSkus, isEmpty);
    expect(controller.findProductById(prod.id)?.stock, 7);
    expect(controller.kaspiSales.length, 1);
    expect(controller.kaspiSales.first.paymentMethod, PaymentMethod.kaspiShop);
    expect(controller.kaspiSales.first.externalOrderCode, '500100');

    // Re-importing the exact same order must NOT double-deduct stock.
    final dupRes = await controller.applyKaspiOrders([order1]);
    expect(dupRes.importedCount, 0);
    expect(dupRes.skippedExistingCount, 1);
    expect(controller.findProductById(prod.id)?.stock, 7);
    expect(controller.kaspiSales.length, 1);

    // Order cancelled in Kaspi -> stock restored & sale trashed.
    final cancelled = KaspiOrder(
      id: 'ord_100',
      code: '500100',
      state: 'ARCHIVE',
      status: 'CANCELLED',
      totalPrice: 3300,
      customerName: 'Айдос',
      customerPhone: '+7 701 111 22 33',
      creationDate: DateTime(2026, 11, 26, 15, 0),
      items: order1.items,
    );

    final cancelRes = await controller.applyKaspiOrders([cancelled]);
    expect(cancelRes.cancelledRestoredCount, 1);
    expect(controller.findProductById(prod.id)?.stock, 10);
    expect(controller.kaspiSales, isEmpty);
    expect(controller.trashedSales.length, 1);
    expect(controller.trashedSales.first.externalOrderStatus, 'CANCELLED');

    // Re-syncing cancelled order must NOT restore stock a second time.
    final cancelAgain = await controller.applyKaspiOrders([cancelled]);
    expect(cancelAgain.cancelledRestoredCount, 0);
    expect(controller.findProductById(prod.id)?.stock, 10);
  });

  test('KaspiConfig and Kaspi product/sale fields round-trip through backups and restarts', () async {
    final storage = InMemoryInventoryStorage();
    final controller = ShopController(storage: storage);
    await controller.initialize();

    await controller.updateKaspiConfig(
      const KaspiConfig(
        enabled: true,
        merchantId: '30999',
        companyName: 'Lumio Store',
        storeId: 'PP2',
        apiToken: 'tok_secret',
        xmlFeedPushUrl: 'https://shop.workers.dev/update-kaspi',
        xmlFeedSecret: 'sec_123',
        defaultMarkupPercent: 12.5,
        stockReserve: 1,
        autoPushXml: true,
        autoPullOrders: true,
      ),
    );
    final p = await controller.addProduct(
      name: 'Item K',
      category: 'Cat',
      sku: 'SKU-1',
      costPrice: 100,
      sellPrice: 200,
      stock: 5,
      kaspiEnabled: true,
      kaspiSku: 'KSKU-1',
      kaspiPrice: 250,
      kaspiBrand: 'BrandX',
      kaspiPreOrderDays: 3,
    );

    final snapshot = controller.createBackupSnapshot();
    final jsonBackup = ExportService.parseBackupJson(
      ExportService.buildBackupJson(snapshot),
    );
    expect(jsonBackup.kaspiConfig.merchantId, '30999');
    expect(jsonBackup.kaspiConfig.storeId, 'PP2');
    expect(jsonBackup.kaspiConfig.defaultMarkupPercent, 12.5);
    expect(jsonBackup.kaspiConfig.stockReserve, 1);
    expect(jsonBackup.products.first.kaspiSku, 'KSKU-1');
    expect(jsonBackup.products.first.kaspiPrice, 250);
    expect(jsonBackup.products.first.kaspiPreOrderDays, 3);

    final cloudSections = GoogleSheetsService.buildBackupSectionJsons(snapshot);
    final cloudRestored =
        GoogleSheetsService.parseSnapshotFromSections(cloudSections);
    expect(cloudRestored.kaspiConfig.merchantId, '30999');
    expect(cloudRestored.kaspiConfig.autoPushXml, isTrue);

    final reloaded = ShopController(storage: storage);
    await reloaded.initialize();
    expect(reloaded.kaspiConfig.merchantId, '30999');
    expect(reloaded.findProductById(p.id)?.kaspiBrand, 'BrandX');
  });

  test('24/7 Worker Proxy config normalization, catalog payload, health and order parsing', () {
    const cfg = KaspiConfig(
      enabled: true,
      useWorkerProxy: true,
      workerBaseUrl: 'https://lumio-kaspi.demo.workers.dev/update-kaspi/',
      merchantId: '30555',
      storeId: 'PP1',
      defaultMarkupPercent: 10,
      stockReserve: 1,
    );

    expect(cfg.normalizedWorkerBaseUrl, 'https://lumio-kaspi.demo.workers.dev');
    expect(
      cfg.effectivePublicXmlUrl,
      'https://lumio-kaspi.demo.workers.dev/kaspi.xml',
    );
    expect(cfg.isWorkerProxyActive, isTrue);
    expect(cfg.isOrdersConfigured, isTrue);
    expect(cfg.isXmlFeedConfigured, isTrue);

    final prepared = KaspiService.buildWorkerCatalogPayload(
      products: [
        Product(
          id: 'p1',
          name: 'Плинтус',
          category: 'Плинтусы',
          sku: '4601112223334',
          costPrice: 500,
          sellPrice: 1000,
          stock: 6,
          kaspiEnabled: true,
          kaspiBrand: 'Deconika',
          updatedAt: DateTime(2026, 11, 26),
        ),
      ],
      config: cfg,
      fallbackShopName: 'Lumio',
      importedOrderIds: const ['kaspi_101'],
    );

    expect(prepared.payload['merchantId'], '30555');
    expect(prepared.payload['stockReserve'], 1);
    expect(prepared.payload['importedOrderIds'], ['kaspi_101']);
    final offers = prepared.payload['offers'] as List<dynamic>;
    expect(offers.length, 1);
    expect((offers.first as Map<String, dynamic>)['price'], 1100);

    final workerOrders = KaspiService.parseWorkerOrdersPayload({
      'ok': true,
      'orders': [
        {
          'id': '777',
          'code': '900777',
          'state': 'NEW',
          'status': 'APPROVED_BY_BANK',
          'totalPrice': 2200,
          'customerName': 'Марат',
          'customerPhone': '77010001122',
          'creationDateMs': 1764170000000,
          'items': [
            {
              'entryId': 'e1',
              'sku': '4601112223334',
              'name': 'Плинтус',
              'quantity': 2,
              'unitPrice': 1100,
              'totalPrice': 2200,
            },
          ],
        },
      ],
    });
    expect(workerOrders.length, 1);
    expect(workerOrders.first.code, '900777');
    expect(workerOrders.first.items.first.sku, '4601112223334');

    final health = KaspiWorkerHealth.fromJson({
      'ok': true,
      'mode': '24x7-cron',
      'hasFeed': true,
      'offersCount': 42,
      'cachedOrdersCount': 5,
      'pendingDeductionsCount': 1,
      'hasKaspiToken': true,
      'hasTelegram': true,
      'xmlUpdatedAt': '2026-11-26T20:00:00Z',
      'lastCronAt': '2026-11-26T20:05:00Z',
      'lastCronError': '',
    });
    expect(health.ok, isTrue);
    expect(health.offersCount, 42);
    expect(health.pendingDeductionsCount, 1);
    expect(health.hasTelegram, isTrue);
  });

  test('Kaspi commission % is recorded as expense and reversed on cancel, trash, or method change', () async {
    final storage = InMemoryInventoryStorage();
    final controller = ShopController(storage: storage);
    await controller.initialize();
    await controller.exitCashierMode('');

    await controller.updateKaspiConfig(
      const KaspiConfig(
        enabled: true,
        commissionPercent: 12,
      ),
    );
    final p = await controller.addProduct(
      name: 'Товар Kaspi',
      category: 'Cat',
      sku: 'K-100',
      costPrice: 5000,
      sellPrice: 10000,
      stock: 10,
      kaspiEnabled: true,
    );

    // 1. Imported Kaspi order -> creates 12% commission expense (1200)
    final order = KaspiOrder(
      id: 'ord_comm_1',
      code: '700100',
      state: 'NEW',
      status: 'APPROVED_BY_BANK',
      totalPrice: 10000,
      customerName: 'Дина',
      customerPhone: '',
      creationDate: DateTime.now(),
      items: const [
        KaspiOrderItem(
          entryId: 'e1',
          sku: 'K-100',
          name: 'Товар Kaspi',
          quantity: 1,
          unitPrice: 10000,
          totalPrice: 10000,
        ),
      ],
    );
    await controller.applyKaspiOrders([order]);
    expect(controller.expenses.length, 1);
    expect(controller.expenses.first.amount, 1200);
    expect(controller.expenses.first.linkedSaleId, controller.kaspiSales.first.id);
    expect(controller.totalExpensesFor(SalesDateFilter.today), 1200);

    // 2. Cancelled Kaspi order -> commission expense is trashed (excluded from expenses)
    await controller.applyKaspiOrders([
      KaspiOrder(
        id: 'ord_comm_1',
        code: '700100',
        state: 'ARCHIVE',
        status: 'CANCELLED',
        totalPrice: 10000,
        customerName: 'Дина',
        customerPhone: '',
        creationDate: order.creationDate,
        items: order.items,
      ),
    ]);
    expect(controller.expenses, isEmpty);
    expect(controller.trashedExpenses.length, 1);

    // 3. Manual POS sale with PaymentMethod.kaspiShop -> records commission expense
    controller.addToCart(p.id, quantity: 2);
    final manualSale = await controller.completeSale(
      paymentMethod: PaymentMethod.kaspiShop,
      customerName: 'Серик',
    );
    expect(manualSale, isNotNull);
    expect(controller.expenses.length, 1);
    expect(controller.expenses.first.amount, 2400); // 12% of 20000

    // 4. Trash & restore manual sale -> commission expense follows
    await controller.moveSaleToTrash(manualSale!.id);
    expect(controller.expenses, isEmpty);
    await controller.restoreSaleFromTrash(manualSale.id);
    expect(controller.expenses.length, 1);
    expect(controller.expenses.first.amount, 2400);

    // 5. Switch payment method away from kaspiShop -> removes commission expense
    await controller.updateSalePaymentMethod(
      manualSale.id,
      paymentMethod: PaymentMethod.cash,
    );
    expect(controller.expenses, isEmpty);
  });
}
