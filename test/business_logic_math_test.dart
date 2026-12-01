import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_application_1/models/sale.dart';
import 'package:flutter_application_1/models/stock_in.dart';
import 'package:flutter_application_1/services/inventory_storage.dart';
import 'package:flutter_application_1/state/shop_controller.dart';

void main() {
  group('1. Warehouse & Invoices Math (exact stock & cost reconciliation)', () {
    test(
      'stock-in -> sale -> return to stock -> defect write-off -> shortage deduction -> history revert reconcile to the last cent',
      () async {
        final ctrl = ShopController(storage: InMemoryInventoryStorage());
        await ctrl.initialize();
        await ctrl.exitCashierMode('');

        // Initial product: 0 in stock, cost 1000, sell 1600
        final p = await ctrl.addProduct(
          name: 'Плитка 60x60',
          category: 'Плитка',
          costPrice: 1000,
          sellPrice: 1600,
          stock: 0,
        );

        // 1. Stock-in: +20 units at new cost 1150.50
        await ctrl.receiveStock(
          supplierName: 'Керамика Опт',
          recordAsExpense: true,
          items: [
            StockInItem(
              productId: p.id,
              productName: p.name,
              quantity: 20,
              unitCost: 1150.50,
            ),
          ],
        );
        expect(ctrl.findProductById(p.id)!.stock, 20.0);
        expect(ctrl.findProductById(p.id)!.costPrice, closeTo(1150.50, 0.001));
        expect(ctrl.totalExpensesFor(SalesDateFilter.all), closeTo(23010.0, 0.01));

        // 2. Sale: sell 6 units at 1600 -> stock 14, total 9600, cost 6903.00, profit 2697.00
        ctrl.setCartQuantity(p.id, 6);
        final sale = await ctrl.completeSale(paymentMethod: PaymentMethod.cash);
        expect(sale, isNotNull);
        expect(ctrl.findProductById(p.id)!.stock, 14.0);
        expect(sale!.total, closeTo(9600.0, 0.01));
        expect(sale.totalCost, closeTo(6 * 1150.50, 0.01));
        expect(sale.profit, closeTo(9600.0 - 6 * 1150.50, 0.01));

        // 3. Return 2 units to stock -> stock 16, sale remaining 4 units
        await ctrl.processSaleReturnOrExchange(
          saleId: sale.id,
          returnQuantities: {p.id: 2},
          returnToStock: true,
          settlementMethod: PaymentMethod.cash,
          returnReason: 'Лишние 2 шт.',
        );
        expect(ctrl.findProductById(p.id)!.stock, 16.0);
        final afterStockReturn = ctrl.sales.firstWhere((s) => s.id == sale.id);
        expect(afterStockReturn.total, closeTo(6400.0, 0.01));
        expect(afterStockReturn.totalCost, closeTo(4 * 1150.50, 0.01));
        expect(afterStockReturn.returnedMoneyTotal, closeTo(3200.0, 0.01));

        // 4. Return 1 unit as defect write-off -> stock stays 16, expense increases by 1150.50
        final expensesBeforeDefect = ctrl.totalExpensesFor(SalesDateFilter.all);
        await ctrl.processSaleReturnOrExchange(
          saleId: sale.id,
          returnQuantities: {p.id: 1},
          returnToStock: false,
          settlementMethod: PaymentMethod.cash,
          returnReason: 'Скол угла',
        );
        expect(ctrl.findProductById(p.id)!.stock, 16.0);
        final afterDefect = ctrl.sales.firstWhere((s) => s.id == sale.id);
        expect(afterDefect.total, closeTo(4800.0, 0.01));
        expect(afterDefect.totalCost, closeTo(3 * 1150.50, 0.01));
        expect(afterDefect.defectItems.length, 1);
        expect(afterDefect.defectItems.first.unitCost, closeTo(1150.50, 0.01));
        expect(
          ctrl.totalExpensesFor(SalesDateFilter.all) - expensesBeforeDefect,
          closeTo(1150.50, 0.01),
        );

        // 5. Post-factum shortage deduction from stock-in (-2 units) -> stock 14
        await ctrl.recordStockInDiscrepancy(
          stockInId: ctrl.stockIns.first.id,
          discrepancies: {
            p.id: (
              type: StockInDiscrepancyType.shortage,
              qty: 2,
              note: 'Недовоз в коробке',
            ),
          },
          deductFromStock: true,
        );
        expect(ctrl.findProductById(p.id)!.stock, 14.0);
        expect(ctrl.stockIns.first.totalDiscrepancyCost, closeTo(2301.0, 0.01));

        // 6. Manual edit of stock & cost, then revert from change history
        await ctrl.updateProduct(
          ctrl.findProductById(p.id)!.copyWith(
            stock: 11.0,
            costPrice: 1300.0,
          ),
        );
        expect(ctrl.findProductById(p.id)!.stock, 11.0);
        expect(ctrl.findProductById(p.id)!.costPrice, closeTo(1300.0, 0.01));

        final editEntry = ctrl.productChanges
            .firstWhere((e) => e.productId == p.id && e.source == 'edit');
        final reverted = await ctrl.revertProductChange(editEntry.id);
        expect(reverted, isTrue);
        expect(ctrl.findProductById(p.id)!.stock, 14.0);
        expect(ctrl.findProductById(p.id)!.costPrice, closeTo(1150.50, 0.01));
      },
    );
  });

  group('2. Complex POS Calculations (wholesale + % discount + rounding + split payment + change + return)', () {
    test(
      'auto-wholesale from N units + manual % discount + rounding to 500 + Cash/Kaspi split + change calculation + partial return',
      () async {
        final ctrl = ShopController(storage: InMemoryInventoryStorage());
        await ctrl.initialize();

        // Retail 1000, Wholesale 850 from 10 units, Cost 600
        final p = await ctrl.addProduct(
          name: 'Профиль ПВХ',
          category: 'Профили',
          costPrice: 600,
          sellPrice: 1000,
          wholesalePrice: 850,
          wholesaleMinQty: 10,
          stock: 50,
        );

        // Add 10 units -> auto-wholesale triggers (10 * 850 = 8500)
        ctrl.setCartQuantity(p.id, 10);
        expect(ctrl.cartLines.first.isWholesalePriceApplied, isTrue);
        expect(ctrl.cartSubtotal, closeTo(8500.0, 0.01));

        // Apply 7% manual discount -> 8500 * 0.07 = 595 -> 7905
        final percentDiscount = (ctrl.cartSubtotal * 7 / 100).roundToDouble();
        expect(percentDiscount, 595.0);
        final afterPercentTotal = ctrl.cartSubtotal - percentDiscount; // 7905

        // Round total down to nearest 500 -> target 7500 -> final discount = 1000
        final roundedTarget = (afterPercentTotal ~/ 500) * 500.0;
        expect(roundedTarget, 7500.0);
        final finalDiscount = ctrl.cartSubtotal - roundedTarget;
        expect(finalDiscount, 1000.0);

        // Split payment: Cash 3500 + Kaspi QR 4000 = 7500
        const secondaryKaspi = 4000.0;
        final sale = await ctrl.completeSale(
          paymentMethod: PaymentMethod.cash,
          secondaryPaymentMethod: PaymentMethod.kaspiQr,
          secondaryAmount: secondaryKaspi,
          discount: finalDiscount,
        );
        expect(sale, isNotNull);
        expect(sale!.subtotal, closeTo(8500.0, 0.01));
        expect(sale.discount, closeTo(1000.0, 0.01));
        expect(sale.total, closeTo(7500.0, 0.01));
        expect(sale.isSplitPayment, isTrue);
        expect(sale.primaryPaymentAmount, closeTo(3500.0, 0.01));
        expect(sale.secondaryAmount, closeTo(4000.0, 0.01));
        expect(ctrl.findProductById(p.id)!.stock, 40.0);

        // Cash change calculation on Cash portion only: customer hands 5000 bill for 3500 cash part -> change 1500
        const cashReceived = 5000.0;
        final changeDue = cashReceived - sale.primaryPaymentAmount;
        expect(changeDue, closeTo(1500.0, 0.01));

        // Verify payment totals breakdown before return
        final beforeTotals = ctrl.paymentBreakdown(SalesDateFilter.all);
        expect(beforeTotals[PaymentMethod.cash], closeTo(3500.0, 0.01));
        expect(beforeTotals[PaymentMethod.kaspiQr], closeTo(4000.0, 0.01));

        // Partial return of 2 units (20% of subtotal) refunded via Cash:
        // Effective value returned = (2 * 850) * (7500 / 8500) = 1500.00
        // Remaining total = 6000.00, remaining discount = 800.00
        // Cash drawer decreases by 1500 (3500 -> 2000), Kaspi QR stays 4000 (2000 + 4000 = 6000)
        await ctrl.processSaleReturnOrExchange(
          saleId: sale.id,
          returnQuantities: {p.id: 2},
          returnToStock: true,
          settlementMethod: PaymentMethod.cash,
          returnReason: 'Возврат 2 шт.',
        );
        expect(ctrl.findProductById(p.id)!.stock, 42.0);
        final afterReturn = ctrl.sales.firstWhere((s) => s.id == sale.id);
        expect(afterReturn.total, closeTo(6000.0, 0.01));
        expect(afterReturn.discount, closeTo(800.0, 0.01));
        expect(afterReturn.returnedMoneyTotal, closeTo(1500.0, 0.01));

        final afterTotals = ctrl.paymentBreakdown(SalesDateFilter.all);
        expect(afterTotals[PaymentMethod.cash], closeTo(2000.0, 0.01));
        expect(afterTotals[PaymentMethod.kaspiQr], closeTo(4000.0, 0.01));
      },
    );
  });

  group('3. Foreign Currency Stock-In, Weight-Based Delivery Allocation & Reprice', () {
    test(
      'USD stock-in + weight-based delivery split + FX rate jump reprice maintain exact unit cost & margin',
      () async {
        final ctrl = ShopController(storage: InMemoryInventoryStorage());
        await ctrl.initialize();

        // Product A: 10 units * 2.0 kg = 20 kg total (20% of shipment weight)
        // Product B: 10 units * 8.0 kg = 80 kg total (80% of shipment weight)
        final lightProd = await ctrl.addProduct(
          name: 'Фурнитура лёгкая',
          category: 'Фурнитура',
          unitWeight: '2.0',
          costPrice: 1000,
          sellPrice: 2000,
          stock: 0,
        );
        final heavyProd = await ctrl.addProduct(
          name: 'Смеситель тяжёлый',
          category: 'Сантехника',
          unitWeight: '8.0',
          costPrice: 5000,
          sellPrice: 8000,
          stock: 0,
        );

        // Base purchase in USD at rate 480:
        // lightProd: $5 * 480 = 2400 KZT
        // heavyProd: $10 * 480 = 4800 KZT
        // Delivery & customs total = 10 000 KZT split by weight (totalWeight = 100 kg):
        // lightProd addPerUnit = 10000 * (2 / 100) = 200 KZT -> landed cost = 2600 KZT
        // heavyProd addPerUnit = 10000 * (8 / 100) = 800 KZT -> landed cost = 5600 KZT
        const oldRate = 480.0;
        const deliveryTotal = 10000.0;
        const totalWeight = 10 * 2.0 + 10 * 8.0; // 100 kg
        final lightAddPerUnit = deliveryTotal * (2.0 / totalWeight);
        final heavyAddPerUnit = deliveryTotal * (8.0 / totalWeight);
        expect(lightAddPerUnit, closeTo(200.0, 0.001));
        expect(heavyAddPerUnit, closeTo(800.0, 0.001));
        expect(10 * lightAddPerUnit + 10 * heavyAddPerUnit, closeTo(deliveryTotal, 0.01));

        final lightLandedCost = 5.0 * oldRate + lightAddPerUnit; // 2600
        final heavyLandedCost = 10.0 * oldRate + heavyAddPerUnit; // 5600

        await ctrl.receiveStock(
          supplierName: 'Import KZ',
          currencyCode: 'USD',
          exchangeRate: oldRate,
          items: [
            StockInItem(
              productId: lightProd.id,
              productName: lightProd.name,
              quantity: 10,
              unitCost: lightLandedCost,
              newSellPrice: 3900, // 50% markup over 2600
            ),
            StockInItem(
              productId: heavyProd.id,
              productName: heavyProd.name,
              quantity: 10,
              unitCost: heavyLandedCost,
              newSellPrice: 8400, // 50% markup over 5600
            ),
          ],
        );

        final pLight = ctrl.findProductById(lightProd.id)!;
        final pHeavy = ctrl.findProductById(heavyProd.id)!;
        expect(pLight.purchaseCurrency, 'USD');
        expect(pLight.purchaseExchangeRate, 480.0);
        expect(pLight.purchaseForeignCost, closeTo(2600 / 480, 0.002));
        expect(pHeavy.purchaseForeignCost, closeTo(5600 / 480, 0.002));

        // USD jumps 480 -> 528 (+10%)
        const newRate = 528.0;
        final newLightCost = pLight.costAtExchangeRate(newRate)!;
        final newHeavyCost = pHeavy.costAtExchangeRate(newRate)!;
        expect(newLightCost, closeTo(2860.0, 1.0));
        expect(newHeavyCost, closeTo(6160.0, 1.0));

        // Reprice retail prices proportionally (+10%, rounded to 50)
        final newLightSell = ((pLight.sellPrice * (newRate / oldRate)) / 50).round() * 50.0;
        final newHeavySell = ((pHeavy.sellPrice * (newRate / oldRate)) / 50).round() * 50.0;
        expect(newLightSell, 4300.0); // 3900 * 1.1 = 4290 -> 4300
        expect(newHeavySell, 9250.0); // 8400 * 1.1 = 9240 -> 9250

        final updated = await ctrl.repriceProductsByExchangeRate(
          updates: [
            (
              productId: pLight.id,
              newCostPrice: newLightCost,
              newSellPrice: newLightSell,
              newWholesalePrice: null,
              purchaseCurrency: 'USD',
              purchaseExchangeRate: newRate,
              purchaseForeignCost: pLight.purchaseForeignCost,
            ),
            (
              productId: pHeavy.id,
              newCostPrice: newHeavyCost,
              newSellPrice: newHeavySell,
              newWholesalePrice: null,
              purchaseCurrency: 'USD',
              purchaseExchangeRate: newRate,
              purchaseForeignCost: pHeavy.purchaseForeignCost,
            ),
          ],
        );

        expect(updated, 2);
        expect(ctrl.findProductById(pLight.id)!.sellPrice, 4300.0);
        expect(ctrl.findProductById(pHeavy.id)!.sellPrice, 9250.0);
        expect(ctrl.findProductById(pLight.id)!.purchaseExchangeRate, 528.0);
        expect(ctrl.priceTagQueue, containsAll([pLight.id, pHeavy.id]));
      },
    );
  });
}
