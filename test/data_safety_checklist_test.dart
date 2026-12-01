import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_application_1/models/cash_drawer_movement.dart';
import 'package:flutter_application_1/models/customer.dart';
import 'package:flutter_application_1/models/expense.dart';
import 'package:flutter_application_1/models/kaspi_config.dart';
import 'package:flutter_application_1/models/product.dart';
import 'package:flutter_application_1/models/sale.dart';
import 'package:flutter_application_1/models/stock_in.dart';
import 'package:flutter_application_1/services/export_service.dart';
import 'package:flutter_application_1/services/google_sheets_service.dart';
import 'package:flutter_application_1/services/inventory_storage.dart';
import 'package:flutter_application_1/services/lakehouse_service.dart';
import 'package:flutter_application_1/state/shop_controller.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('lumio_safety_checklist_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('Point 1: all core models safely parse minimal legacy JSON with nulls/missing keys', () {
    final prod = Product.fromJson({
      'id': 'p1',
      'name': 'Товар',
      'category': 'Кат',
      'costPrice': 100,
      'sellPrice': 200,
      'stock': 5,
      'updatedAt': '2025-01-01T10:00:00.000',
    });
    expect(prod.extraBarcodes, isEmpty);
    expect(prod.expiryDate, isNull);
    expect(prod.kaspiEnabled, isFalse);

    final sale = Sale.fromJson({
      'id': 's1',
      'items': [
        {
          'productId': 'p1',
          'productName': 'Товар',
          'quantity': 1,
          'unitCost': 100,
          'unitPrice': 200,
        },
      ],
      'paymentMethod': 'cash',
      'createdAt': '2025-01-01T10:00:00.000',
    });
    expect(sale.defectItems, isEmpty);
    expect(sale.cashAdjustments, isEmpty);
    expect(sale.externalOrderId, isEmpty);

    final exp = Expense.fromJson({
      'id': 'e1',
      'title': 'Аренда',
      'category': 'rent',
      'amount': 1000,
      'createdAt': '2025-01-01T10:00:00.000',
    });
    expect(exp.linkedSaleId, isEmpty);
    expect(exp.isOwnerWithdrawal, isFalse);

    final cust = Customer.fromJson({
      'id': 'c1',
      'name': 'Клиент',
      'createdAt': '2025-01-01T10:00:00.000',
    });
    expect(cust.segment, CustomerSegment.retail);

    final stockIn = StockInRecord.fromJson({
      'id': 'in1',
      'items': [
        {
          'productId': 'p1',
          'productName': 'Товар',
          'quantity': 2,
          'unitCost': 100,
        },
      ],
      'createdAt': '2025-01-01T10:00:00.000',
    });
    expect(stockIn.isCredit, isFalse);
    expect(stockIn.hasDiscrepancy, isFalse);

    final cashMov = CashDrawerMovement.fromJson({});
    expect(cashMov.amount, 0);
    expect(cashMov.isDeposit, isFalse);

    final reserve = ApprovalReserve.fromJson({});
    expect(reserve.items, isEmpty);

    final kaspi = KaspiConfig.fromJson({});
    expect(kaspi.enabled, isFalse);

    final snap = ExportService.parseBackupJson('{}');
    expect(snap.products, isEmpty);
    expect(snap.sales, isEmpty);
    expect(snap.kaspiConfig.enabled, isFalse);
  });

  test('Point 3: applySyncedProducts never wipes local-only Product fields on Google Sheets sync', () async {
    final ctrl = ShopController(storage: InMemoryInventoryStorage());
    await ctrl.initialize();
    final expiry = DateTime(2027, 8, 15);
    final added = await ctrl.addProduct(
      name: 'Смеситель Премиум',
      category: 'Сантехника',
      sku: '4601112223334',
      imagePath: '/local/photo.jpg',
      costPrice: 5000,
      sellPrice: 9000,
      stock: 10,
      expiryDate: expiry,
      purchaseCurrency: 'USD',
      purchaseForeignCost: 10,
      purchaseExchangeRate: 500,
      kaspiEnabled: true,
      kaspiSku: 'KSP-100',
      kaspiPrice: 9900,
      kaspiBrand: 'Ideal',
      kaspiPreOrderDays: 2,
    );
    await ctrl.attachBarcodeToProduct(added.id, '4609998887776');

    // Simulate incoming row from Google Sheets that only contains sheet columns
    final remoteRow = Product(
      id: added.id,
      name: 'Смеситель Премиум (Обновлён)',
      category: 'Сантехника',
      sku: '4601112223334',
      costPrice: 5200,
      sellPrice: 9500,
      stock: 12,
      updatedAt: DateTime.now(),
    );

    await ctrl.applySyncedProducts(
      updatedProducts: [remoteRow],
      newProducts: const [],
    );

    final merged = ctrl.findProductById(added.id)!;
    expect(merged.name, 'Смеситель Премиум (Обновлён)');
    expect(merged.sellPrice, 9500);
    expect(merged.stock, 12);

    // Every local-only field must remain intact
    expect(merged.imagePath, '/local/photo.jpg');
    expect(merged.extraBarcodes, ['4609998887776']);
    expect(merged.expiryDate, expiry);
    expect(merged.purchaseCurrency, 'USD');
    expect(merged.purchaseForeignCost, 10);
    expect(merged.purchaseExchangeRate, 500);
    expect(merged.kaspiEnabled, isTrue);
    expect(merged.kaspiSku, 'KSP-100');
    expect(merged.kaspiPrice, 9900);
    expect(merged.kaspiBrand, 'Ideal');
    expect(merged.kaspiPreOrderDays, 2);
  });

  test('Points 4 & 5: full snapshot round-trips via ExportService, GoogleSheetsService, and LakehouseService with only SQLite primitives', () async {
    final now = DateTime(2026, 11, 28, 12, 0);
    final expiry = DateTime(2027, 6, 1);

    final snapshot = ShopDataSnapshot(
      shopName: 'Lumio Audit Shop',
      ownerPin: '1357',
      trashRetentionDays: 14,
      allowNegativeStock: false,
      allowCashierDiscounts: false,
      sellers: const ['Алия', 'Марат'],
      activeSeller: 'Алия',
      priceTagQueue: const ['p1'],
      kaspiConfig: const KaspiConfig(
        enabled: true,
        merchantId: 'M-123',
        defaultMarkupPercent: 10,
        commissionPercent: 12,
      ),
      products: [
        Product(
          id: 'p1',
          name: 'Плинтус 80мм',
          category: 'Плинтусы',
          sku: '4601112223334',
          extraBarcodes: const ['4609998887776'],
          costPrice: 1000,
          sellPrice: 2000,
          wholesalePrice: 1600,
          wholesaleMinQty: 10,
          stock: 20,
          expiryDate: expiry,
          purchaseCurrency: 'USD',
          purchaseForeignCost: 2,
          purchaseExchangeRate: 500,
          kaspiEnabled: true,
          kaspiSku: 'KSP-80',
          kaspiPrice: 2300,
          kaspiBrand: 'Ideal',
          kaspiPreOrderDays: 1,
          updatedAt: now,
        ),
      ],
      sales: [
        Sale(
          id: 's1',
          items: const [
            SaleItem(
              productId: 'p1',
              productName: 'Плинтус 80мм',
              quantity: 2,
              unitCost: 1000,
              unitPrice: 2000,
            ),
          ],
          paymentMethod: PaymentMethod.cash,
          sellerName: 'Алия',
          customerName: 'Айдос',
          createdAt: now,
        ),
      ],
      expenses: [
        Expense(
          id: 'e1',
          title: 'Аренда',
          category: ExpenseCategory.rent,
          amount: 15000,
          createdAt: now,
        ),
      ],
      customers: [
        Customer(
          id: 'c1',
          name: 'Айдос',
          phone: '+77015551122',
          segment: CustomerSegment.wholesale,
          createdAt: now,
        ),
      ],
      stockIns: [
        StockInRecord(
          id: 'in1',
          supplierName: 'ТОО Опт',
          isCredit: true,
          paidAmount: 5000,
          items: const [
            StockInItem(
              productId: 'p1',
              productName: 'Плинтус 80мм',
              quantity: 10,
              unitCost: 1000,
              discrepancyType: StockInDiscrepancyType.shortage,
              discrepancyQty: 1,
              discrepancyNote: 'Недовоз',
            ),
          ],
          createdAt: now,
        ),
      ],
      cashDrawerMovements: [
        CashDrawerMovement(
          id: 'cd1',
          isDeposit: false,
          amount: 7000,
          note: 'Инкассация',
          sellerName: 'Алия',
          createdAt: now,
        ),
      ],
      approvalReserves: [
        ApprovalReserve(
          id: 'res1',
          customerName: 'Руслан',
          customerPhone: '+77071112233',
          returnBy: now.add(const Duration(hours: 6)),
          items: const [
            SaleItem(
              productId: 'p1',
              productName: 'Плинтус 80мм',
              quantity: 1,
              unitCost: 1000,
              unitPrice: 2000,
            ),
          ],
          createdAt: now,
        ),
      ],
    );

    void verifySnapshot(ShopDataSnapshot restored, String via) {
      expect(restored.shopName, 'Lumio Audit Shop', reason: via);
      expect(restored.sellers, ['Алия', 'Марат'], reason: via);
      expect(restored.activeSeller, 'Алия', reason: via);
      expect(restored.priceTagQueue, ['p1'], reason: via);
      expect(restored.cashDrawerMovements.length, 1, reason: via);
      expect(restored.approvalReserves.length, 1, reason: via);
      expect(restored.kaspiConfig.enabled, isTrue, reason: via);
      expect(restored.kaspiConfig.merchantId, 'M-123', reason: via);
      expect(restored.trashRetentionDays, 14, reason: via);
      expect(restored.allowNegativeStock, isFalse, reason: via);
      expect(restored.allowCashierDiscounts, isFalse, reason: via);

      final p = restored.products.single;
      expect(p.extraBarcodes, ['4609998887776'], reason: via);
      expect(p.expiryDate, expiry, reason: via);
      expect(p.purchaseCurrency, 'USD', reason: via);
      expect(p.kaspiPrice, 2300, reason: via);
      expect(restored.stockIns.single.hasDiscrepancy, isTrue, reason: via);
    }

    // Point 4a: ExportService JSON round-trip
    final exportedJson = ExportService.buildBackupJson(snapshot);
    verifySnapshot(ExportService.parseBackupJson(exportedJson), 'ExportService');

    // Point 4b: GoogleSheetsService _Backup sections round-trip
    final sections = GoogleSheetsService.buildBackupSectionJsons(snapshot);
    verifySnapshot(
      GoogleSheetsService.parseSnapshotFromSections(sections),
      'GoogleSheetsService',
    );

    // Point 5: LakehouseService must emit ONLY SQLite primitives across all tables
    final lake = LakehouseService(
      customRootDirectory: Directory('${tempDir.path}/lake'),
      useSqlite: false,
    );
    await lake.syncFromSnapshot(snapshot);

    const tablesToCheck = [
      'lake_products',
      'lake_sales',
      'lake_sale_items',
      'lake_expenses',
      'lake_stock_ins',
      'lake_stock_in_items',
      'lake_customers',
      'lake_raw_files',
    ];
    for (final table in tablesToCheck) {
      final res = await lake.executeSql('SELECT * FROM $table');
      expect(res.rows, isNotEmpty, reason: '$table should have rows');
      for (final row in res.rows) {
        for (final entry in row.entries) {
          final v = entry.value;
          expect(
            v == null || v is int || v is double || v is String,
            isTrue,
            reason:
                '$table.${entry.key} must be a SQLite primitive (null/int/double/String), got ${v.runtimeType}',
          );
        }
      }
    }
  });
}
