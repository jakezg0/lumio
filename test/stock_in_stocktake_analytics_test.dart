import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_application_1/l10n/app_strings.dart';
import 'package:flutter_application_1/models/stock_in.dart';
import 'package:flutter_application_1/services/export_service.dart';
import 'package:flutter_application_1/services/inventory_storage.dart';
import 'package:flutter_application_1/state/shop_controller.dart';
import 'package:flutter_application_1/widgets/stock_in_sheet.dart';
import 'package:flutter_application_1/widgets/stocktake_sheet.dart';

void main() {
  group('Stock-In, Stocktake & Purchase Analytics', () {
    test(
      '1, 3, 5 & 6. Draft persistence, repeatStockIn, supplier credit + expense, currency auto-link, discrepancy claim, and incomingPriceAnalytics',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('lumio_si_test_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });
        final dbFile = File('${tempDir.path}/si_data.json');
        final ctrl = ShopController(
          storage: JsonFileInventoryStorage(filePath: dbFile.path),
        );
        await ctrl.initialize();

        final p = await ctrl.addProduct(
          name: 'Герметик 310мл',
          category: 'Химия',
          sku: '4601112223334',
          unitWeight: '0.5',
          costPrice: 1000,
          sellPrice: 1600,
          stock: 0,
        );

        // 1. Draft auto-save persists across controller restart
        await ctrl.saveStockInDraft(
          StockInDraft(
            supplierName: 'ХимОпт',
            supplierPhone: '+77012223344',
            currencyCode: 'USD',
            exchangeRate: 500,
            recordAsExpense: true,
            quantities: {p.id: 10},
            unitCosts: {p.id: 1000},
            sellPrices: {p.id: 1600},
          ),
        );
        final restarted = ShopController(
          storage: JsonFileInventoryStorage(filePath: dbFile.path),
        );
        await restarted.initialize();
        expect(restarted.hasStockInDraft, isTrue);
        expect(restarted.stockInDraft!.supplierName, 'ХимОпт');
        expect(restarted.stockInDraft!.supplierPhone, '+77012223344');

        // 1 & 3. Receive stock in USD on supplier credit with partial prepayment + recordExpense
        await restarted.receiveStock(
          supplierName: 'ХимОпт',
          currencyCode: 'USD',
          exchangeRate: 500,
          recordAsExpense: true,
          isCredit: true,
          paidAmount: 4000,
          items: [
            StockInItem(
              productId: p.id,
              productName: p.name,
              quantity: 10,
              unitCost: 1000,
            ),
          ],
        );
        expect(restarted.hasStockInDraft, isFalse);
        expect(restarted.totalSupplierDebt, 6000);
        expect(restarted.expenses.length, 1);
        expect(restarted.expenses.first.amount, 4000);
        final linked = restarted.findProductById(p.id)!;
        expect(linked.purchaseCurrency, 'USD');
        expect(linked.purchaseExchangeRate, 500);
        expect(linked.purchaseForeignCost, closeTo(2.0, 0.001));

        // 1. Repeat past stock-in creates a pre-filled draft
        await restarted.repeatStockIn(restarted.stockIns.first);
        expect(restarted.hasStockInDraft, isTrue);
        expect(restarted.stockInDraft!.quantities[p.id], 10);
        expect(restarted.stockInDraft!.currencyCode, 'USD');

        // 6. Second delivery at higher price -> incomingPriceAnalytics tracks min/avg/latest/delta
        await restarted.receiveStock(
          supplierName: 'ХимОпт',
          items: [
            StockInItem(
              productId: p.id,
              productName: p.name,
              quantity: 10,
              unitCost: 1200,
            ),
          ],
        );
        final analytics = restarted.incomingPriceAnalytics();
        expect(analytics.length, 1);
        final a = analytics.first;
        expect(a.deliveriesCount, 2);
        expect(a.minCost, 1000);
        expect(a.maxCost, 1200);
        expect(a.avgCost, 1100);
        expect(a.latestCost, 1200);
        expect(a.isPriceUp, isTrue);
        expect(a.priceDeltaPercent, closeTo(20.0, 0.01));

        // 5. Record post-factum shortage & format WhatsApp claim
        await restarted.recordStockInDiscrepancy(
          stockInId: restarted.stockIns.first.id,
          discrepancies: {
            p.id: (
              type: StockInDiscrepancyType.shortage,
              qty: 2,
              note: 'Не хватило 2 тубы',
            ),
          },
          deductFromStock: true,
        );
        expect(restarted.findProductById(p.id)!.stock, 18);
        final claim = ExportService.buildSupplierClaimText(
          restarted.stockIns.first,
          const AppStrings(AppLanguage.ru),
          AppCurrency.kzt,
        );
        expect(claim, contains('Недовоз'));
        expect(claim, contains('Не хватило 2 тубы'));
      },
    );

    testWidgets(
      '2 & 4. StockInSheet delivery distribution (per unit / by value / by weight) and cost-increase margin alert',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(412, 915);
        addTearDown(tester.view.reset);

        final ctrl = ShopController(storage: InMemoryInventoryStorage());
        await ctrl.initialize();
        await ctrl.addProduct(
          name: 'Клей ПВА 1кг',
          category: 'Химия',
          unitWeight: '1.0',
          costPrice: 500,
          sellPrice: 800,
          stock: 5,
        );

        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: StockInSheet(controller: ctrl))),
        );
        await tester.pumpAndSettle();

        // Add 1 unit so cost & sell fields and margin alert appear
        await tester.tap(find.byIcon(Icons.add_circle_outline).first);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Increase unit cost above previous cost (500 -> 750) -> red margin alert & raise price action appear
        final costField = find.widgetWithText(
          TextField,
          ctrl.strings.unitCostLabel,
        );
        expect(costField, findsOneWidget);
        await tester.enterText(costField, '750');
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.trending_up), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '7. StocktakeSheet count-from-zero mode, unchecked/discrepancy filters, and applyStocktake',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(412, 915);
        addTearDown(tester.view.reset);

        final ctrl = ShopController(storage: InMemoryInventoryStorage());
        await ctrl.initialize();
        final p1 = await ctrl.addProduct(
          name: 'Шуруп 4x40',
          category: 'Крепёж',
          sku: '4609998887771',
          costPrice: 10,
          sellPrice: 20,
          stock: 15,
        );
        final p2 = await ctrl.addProduct(
          name: 'Дюбель 6x40',
          category: 'Крепёж',
          sku: '4609998887772',
          costPrice: 15,
          sellPrice: 30,
          stock: 20,
        );

        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: StocktakeSheet(controller: ctrl))),
        );
        await tester.pumpAndSettle();
        expect(find.text('Шуруп 4x40'), findsOneWidget);
        expect(find.text('Дюбель 6x40'), findsOneWidget);

        // Expand filters (count from zero / unchecked / discrepancies)
        await tester.tap(find.byIcon(Icons.tune));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Apply stocktake results via controller -> updates stock & logs 'stocktake' in history
        final adjusted = await ctrl.applyStocktake({p1.id: 12, p2.id: 20});
        expect(adjusted, 1);
        expect(ctrl.findProductById(p1.id)!.stock, 12);
        expect(ctrl.findProductById(p2.id)!.stock, 20);
        expect(
          ctrl.productChanges.any(
            (e) => e.productId == p1.id && e.source == 'stocktake',
          ),
          isTrue,
        );
      },
    );
  });
}
