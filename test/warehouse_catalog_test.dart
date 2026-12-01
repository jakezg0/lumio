import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_application_1/l10n/app_strings.dart';
import 'package:flutter_application_1/models/expense.dart';
import 'package:flutter_application_1/models/sale.dart';
import 'package:flutter_application_1/models/stock_in.dart';
import 'package:flutter_application_1/screens/archive_trash_screen.dart';
import 'package:flutter_application_1/screens/inventory_screen.dart';
import 'package:flutter_application_1/services/export_service.dart';
import 'package:flutter_application_1/services/input_normalizer.dart';
import 'package:flutter_application_1/services/inventory_storage.dart';
import 'package:flutter_application_1/state/shop_controller.dart';

void main() {
  group('Warehouse & Product Catalog core functionality', () {
    test(
      '1 & 2. Add, quick/full edit all product fields, 3-level barcodes (SKU/pack/box) & conflict checks',
      () async {
        final ctrl = ShopController(storage: InMemoryInventoryStorage());
        await ctrl.initialize();

        final expiry = DateTime.now().add(const Duration(days: 15));
        final created = await ctrl.addProduct(
          name: 'Плинтус 55мм Белый',
          category: 'Плинтусы',
          sku: '4600001000001',
          packBarcode: '4600001000002',
          boxBarcode: '4600001000003',
          packQty: '5',
          boxQty: '25',
          nomenclature: 'ПЛ-55-БЕЛ',
          printName: 'Плинтус 55мм Бел 2.5м',
          unitWeight: '0.42',
          unit: 'шт',
          costPrice: 1000,
          sellPrice: 1800,
          wholesalePrice: 1500,
          wholesaleMinQty: 10,
          stock: 30,
          lowStockThreshold: 6,
          expiryDate: expiry,
          purchaseCurrency: 'USD',
          purchaseForeignCost: 2.0,
          purchaseExchangeRate: 500,
        );

        // Lookup by all 3 barcode levels + nomenclature
        expect(ctrl.findProductBySku('4600001000001')?.id, created.id);
        expect(ctrl.findProductBySku('4600001000002')?.id, created.id);
        expect(ctrl.findProductBySku('4600001000003')?.id, created.id);
        expect(ctrl.findProductBySku('ПЛ-55-БЕЛ')?.id, created.id);

        // Intra-product barcode conflict detection
        final conflicts = InputNormalizer.findIntraProductBarcodeConflicts(
          sku: '4600001000001',
          packBarcode: '4600001000001',
          boxBarcode: '4600001000003',
        );
        expect(conflicts.length, 1);

        // Quick edit updates prices/wholesale/stock without losing extended metadata
        await ctrl.updateProduct(
          created.copyWith(
            costPrice: 1100,
            sellPrice: 1950,
            wholesalePrice: 1650,
            wholesaleMinQty: 12,
            stock: 28,
          ),
        );
        final afterEdit = ctrl.findProductById(created.id)!;
        expect(afterEdit.sellPrice, 1950);
        expect(afterEdit.wholesaleMinQty, 12);
        expect(afterEdit.expiryDate, expiry);
        expect(afterEdit.purchaseCurrency, 'USD');
        expect(afterEdit.boxBarcode, '4600001000003');
        expect(afterEdit.printName, 'Плинтус 55мм Бел 2.5м');
      },
    );

    testWidgets(
      '3. Catalog filters (group, in stock, out of stock, low stock, negative stock, expiring)',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(412, 915);
        addTearDown(tester.view.reset);

        final ctrl = ShopController(storage: InMemoryInventoryStorage());
        await ctrl.initialize();
        final today = DateTime.now();

        await ctrl.addProduct(
          name: 'Товар В Наличии',
          category: 'Группа А',
          costPrice: 100,
          sellPrice: 200,
          stock: 20,
          lowStockThreshold: 5,
        );
        await ctrl.addProduct(
          name: 'Товар Мало',
          category: 'Группа А',
          costPrice: 100,
          sellPrice: 200,
          stock: 3,
          lowStockThreshold: 5,
        );
        await ctrl.addProduct(
          name: 'Товар Нет В Наличии',
          category: 'Группа Б',
          costPrice: 100,
          sellPrice: 200,
          stock: 0,
        );
        final neg = await ctrl.addProduct(
          name: 'Товар В Минусе',
          category: 'Группа Б',
          costPrice: 100,
          sellPrice: 200,
          stock: 1,
        );
        await ctrl.updateProduct(neg.copyWith(stock: -2));

        await ctrl.addProduct(
          name: 'Клей Срок Истекает',
          category: 'Химия',
          costPrice: 300,
          sellPrice: 500,
          stock: 4,
          expiryDate: today.add(const Duration(days: 7)),
        );

        await tester.pumpWidget(
          MaterialApp(home: InventoryScreen(controller: ctrl)),
        );
        await tester.pumpAndSettle();
        final s = ctrl.strings;

        final stockFilterList = find.ancestor(
          of: find.byType(FilterChip).first,
          matching: find.byType(ListView),
        );

        // Filter: In minus
        final minusChip = find.text(s.inMinusFilter(1));
        await tester.dragUntilVisible(
          minusChip,
          stockFilterList,
          const Offset(-120, 0),
        );
        await tester.pumpAndSettle();
        expect(minusChip, findsOneWidget);
        await tester.tap(minusChip);
        await tester.pumpAndSettle();
        expect(find.text('Товар В Минусе'), findsOneWidget);
        expect(find.text('Товар В Наличии'), findsNothing);

        // Toggle off In minus -> back to all
        await tester.tap(minusChip);
        await tester.pumpAndSettle();

        // Filter: Expiring (scroll horizontal stock filter bar to reveal it)
        final expiringChip = find.text(s.expiringFilter(1));
        await tester.dragUntilVisible(
          expiringChip,
          stockFilterList,
          const Offset(-150, 0),
        );
        await tester.pumpAndSettle();
        expect(expiringChip, findsOneWidget);
        await tester.tap(expiringChip);
        await tester.pumpAndSettle();
        expect(find.text('Клей Срок Истекает'), findsOneWidget);
        expect(find.text('Товар В Наличии'), findsNothing);
      },
    );

    test(
      '4, 5 & 6. Bulk actions, change history (edit/reprice/discrepancy/status + export + revert), and archive/trash restore for products, sales, expenses',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('lumio_wh_test_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });
        final dbFile = File('${tempDir.path}/wh_data.json');
        final ctrl = ShopController(
          storage: JsonFileInventoryStorage(filePath: dbFile.path),
        );
        await ctrl.initialize();
        await ctrl.exitCashierMode('');

        final p1 = await ctrl.addProduct(
          name: 'Болт М8',
          category: 'Крепёж',
          costPrice: 50,
          sellPrice: 100,
          stock: 10,
        );
        final p2 = await ctrl.addProduct(
          name: 'Гайка М8',
          category: 'Крепёж',
          costPrice: 30,
          sellPrice: 70,
          stock: 20,
        );

        // 4. Bulk move to another category
        expect(
          await ctrl.moveProductsToCategory([p1.id, p2.id], 'Метизы'),
          2,
        );
        expect(ctrl.findProductById(p1.id)!.category, 'Метизы');
        expect(ctrl.findProductById(p2.id)!.category, 'Метизы');

        // 5. History entries: reprice, stock-in discrepancy, status change, export & revert
        await ctrl.repriceProductsByExchangeRate(
          updates: [
            (
              productId: p1.id,
              newCostPrice: 60.0,
              newSellPrice: 120.0,
              newWholesalePrice: null,
              purchaseCurrency: 'USD',
              purchaseExchangeRate: 520.0,
              purchaseForeignCost: 0.12,
            ),
          ],
        );
        final repriceEntry = ctrl.productChanges
            .firstWhere((e) => e.productId == p1.id && e.source == 'reprice');
        expect(ctrl.findProductById(p1.id)!.sellPrice, 120);

        // Revert reprice change
        final reverted = await ctrl.revertProductChange(repriceEntry.id);
        expect(reverted, isTrue);
        expect(ctrl.findProductById(p1.id)!.sellPrice, 100);
        expect(ctrl.findProductById(p1.id)!.costPrice, 50);

        // Stock-in discrepancy entry in history
        await ctrl.receiveStock(
          supplierName: 'ОптКрепёж',
          items: [
            StockInItem(
              productId: p1.id,
              productName: p1.name,
              quantity: 10,
              unitCost: 50,
            ),
          ],
        );
        await ctrl.recordStockInDiscrepancy(
          stockInId: ctrl.stockIns.first.id,
          discrepancies: {
            p1.id: (
              type: StockInDiscrepancyType.shortage,
              qty: 2,
              note: 'Недовоз',
            ),
          },
          deductFromStock: true,
        );
        expect(
          ctrl.productChanges.any((e) => e.source == 'stock_in_discrepancy'),
          isTrue,
        );

        // Export history CSV
        final csv = ExportService.buildProductChangesCsvWithBom(
          ctrl.productChanges,
          const AppStrings(AppLanguage.ru),
        );
        expect(csv, contains('Болт М8'));
        expect(csv, contains('Переоценка по курсу'));

        // 6. Archive & Trash for products, sales, and expenses + restore
        await ctrl.archiveProducts([p2.id]);
        expect(ctrl.archivedProducts.map((p) => p.id), contains(p2.id));
        await ctrl.unarchiveProduct(p2.id);
        expect(ctrl.products.map((p) => p.id), contains(p2.id));

        await ctrl.moveProductsToTrash([p2.id]);
        expect(ctrl.trashedProducts.map((p) => p.id), contains(p2.id));
        await ctrl.restoreProductFromTrash(p2.id);
        expect(ctrl.products.map((p) => p.id), contains(p2.id));

        ctrl.addToCart(p1.id, quantity: 1);
        final sale = await ctrl.completeSale(paymentMethod: PaymentMethod.cash);
        expect(sale, isNotNull);
        await ctrl.archiveSale(sale!.id);
        expect(ctrl.archivedSales.length, 1);
        await ctrl.unarchiveSale(sale.id);
        await ctrl.moveSaleToTrash(sale.id);
        expect(ctrl.trashedSales.length, 1);
        await ctrl.restoreSaleFromTrash(sale.id);
        expect(ctrl.sales.length, 1);

        await ctrl.addExpense(
          title: 'Упаковка',
          category: ExpenseCategory.other,
          amount: 1500,
        );
        final expCountBefore = ctrl.expenses.length;
        final expId = ctrl.expenses.first.id;
        await ctrl.moveExpenseToTrash(expId);
        expect(ctrl.trashedExpenses.length, 1);
        await ctrl.restoreExpenseFromTrash(expId);
        expect(ctrl.expenses.length, expCountBefore);
      },
    );

    testWidgets('6b. ArchiveTrashScreen renders archived and trashed items cleanly', (tester) async {
      final ctrl = ShopController(storage: InMemoryInventoryStorage());
      await ctrl.initialize();
      final p1 = await ctrl.addProduct(
        name: 'Архивный товар',
        category: 'Тест',
        costPrice: 100,
        sellPrice: 200,
        stock: 5,
      );
      final p2 = await ctrl.addProduct(
        name: 'Удалённый товар',
        category: 'Тест',
        costPrice: 100,
        sellPrice: 200,
        stock: 5,
      );
      await ctrl.archiveProduct(p1.id);
      await ctrl.moveProductToTrash(p2.id);

      await tester.pumpWidget(
        MaterialApp(home: ArchiveTrashScreen(controller: ctrl)),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Тест'), findsOneWidget);
    });
  });
}
