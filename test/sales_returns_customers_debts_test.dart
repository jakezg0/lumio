import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_application_1/models/sale.dart';
import 'package:flutter_application_1/models/stock_in.dart';
import 'package:flutter_application_1/screens/sales_screen.dart';
import 'package:flutter_application_1/services/inventory_storage.dart';
import 'package:flutter_application_1/state/shop_controller.dart';
import 'package:flutter_application_1/widgets/analytics_sheet.dart';
import 'package:flutter_application_1/widgets/customers_sheet.dart';

void main() {
  group('Sales, Returns, Customers & Debts core functionality', () {
    test(
      '1, 2, 3, 5 & 6. Sales period/debt/return filters, return to stock & defect write-off/exchange, payment method switch, customer & supplier debts, top sellers & dead stock',
      () async {
        final ctrl = ShopController(storage: InMemoryInventoryStorage());
        await ctrl.initialize();

        final pHit = await ctrl.addProduct(
          name: 'Смеситель Хит',
          category: 'Сантехника',
          costPrice: 3000,
          sellPrice: 5000,
          stock: 20,
        );
        final pAlt = await ctrl.addProduct(
          name: 'Смеситель Премиум',
          category: 'Сантехника',
          costPrice: 4000,
          sellPrice: 6500,
          stock: 10,
        );
        final pDead = await ctrl.addProduct(
          name: 'Редкий Клапан',
          category: 'Сантехника',
          costPrice: 2000,
          sellPrice: 3500,
          stock: 15,
        );

        // 1. Sale 1: Cash
        ctrl.addToCart(pHit.id, quantity: 2);
        final sale1 = await ctrl.completeSale(
          paymentMethod: PaymentMethod.cash,
          customerName: 'Айдос',
          customerPhone: '+77011234567',
        );
        expect(sale1, isNotNull);

        // 3. Switch payment method on already completed sale (Cash -> Kaspi QR)
        await ctrl.updateSalePaymentMethod(
          sale1!.id,
          paymentMethod: PaymentMethod.kaspiQr,
        );
        expect(
          ctrl.sales.firstWhere((s) => s.id == sale1.id).paymentMethod,
          PaymentMethod.kaspiQr,
        );

        // 2a. Return 1 unit to stock with refund method
        await ctrl.processSaleReturnOrExchange(
          saleId: sale1.id,
          returnQuantities: {pHit.id: 1},
          returnToStock: true,
          settlementMethod: PaymentMethod.cash,
          returnReason: 'Не подошёл размер',
        );
        expect(ctrl.findProductById(pHit.id)!.stock, 19);
        final afterReturn = ctrl.sales.firstWhere((s) => s.id == sale1.id);
        expect(afterReturn.hasReturn, isTrue);

        // 2b. Exchange 1 unit as defect write-off (does NOT return to stock, records defectItems)
        await ctrl.processSaleReturnOrExchange(
          saleId: sale1.id,
          returnQuantities: {pHit.id: 1},
          exchangeItems: [(product: pAlt, quantity: 1, customUnitPrice: null)],
          returnToStock: false,
          settlementMethod: PaymentMethod.kaspiQr,
          returnReason: 'Заводской брак',
        );
        expect(ctrl.findProductById(pHit.id)!.stock, 19);
        expect(ctrl.findProductById(pAlt.id)!.stock, 9);
        final afterDefect = ctrl.sales.firstWhere((s) => s.id == sale1.id);
        expect(afterDefect.defectItems.length, 1);
        expect(afterDefect.defectItems.first.productId, pHit.id);

        // 5a. Customer debt (postPay): overdue flag, partial & full payment history
        ctrl.addToCart(pHit.id, quantity: 2);
        final debtSale = await ctrl.completeSale(
          paymentMethod: PaymentMethod.postPay,
          customerName: 'Марат',
          customerPhone: '+77025556677',
          paidAmount: 2000,
          dueDate: DateTime.now().subtract(const Duration(days: 3)),
        );
        expect(debtSale, isNotNull);
        expect(ctrl.debtors.length, 1);
        expect(ctrl.debtors.first.hasOverdue, isTrue);
        expect(ctrl.debtors.first.totalDebt, 8000);

        await ctrl.recordSalePayment(debtSale!.id, 3000);
        expect(ctrl.debtors.first.totalDebt, 5000);
        final updatedDebtSale =
            ctrl.sales.firstWhere((s) => s.id == debtSale.id);
        expect(updatedDebtSale.paymentHistory.isNotEmpty, isTrue);

        await ctrl.markAllCustomerDebtsPaid('Марат');
        expect(ctrl.debtors, isEmpty);

        // 5b. Supplier debt: credit stock-in, partial payment, full settlement
        await ctrl.receiveStock(
          supplierName: 'СантехОпт',
          isCredit: true,
          paidAmount: 5000,
          items: [
            StockInItem(
              productId: pHit.id,
              productName: pHit.name,
              quantity: 5,
              unitCost: 3000,
            ),
          ],
        );
        expect(ctrl.totalSupplierDebt, 10000);
        await ctrl.recordSupplierPayment(ctrl.stockIns.first.id, 4000);
        expect(ctrl.totalSupplierDebt, 6000);
        await ctrl.markStockInPaid(ctrl.stockIns.first.id);
        expect(ctrl.totalSupplierDebt, 0);

        // 6. Sales analytics: top selling products & slow-moving / dead stock
        final top = ctrl.topSellingProducts(SalesDateFilter.all);
        expect(top.isNotEmpty, isTrue);
        expect(top.first.productId, pHit.id);

        final slow = ctrl.slowMovingProducts(SalesDateFilter.all);
        expect(slow.map((p) => p.id), contains(pDead.id));
        expect(slow.map((p) => p.id), isNot(contains(pHit.id)));
      },
    );

    testWidgets(
      '1, 4 & 6 UI. SalesScreen, CustomersSheet, and AnalyticsSheet render filters, payment totals, debtors, and analytics cleanly',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(412, 915);
        addTearDown(tester.view.reset);

        final ctrl = ShopController(storage: InMemoryInventoryStorage());
        await ctrl.initialize();
        final p = await ctrl.addProduct(
          name: 'Кран шаровый',
          category: 'Сантехника',
          costPrice: 500,
          sellPrice: 1000,
          stock: 10,
        );
        ctrl.addToCart(p.id, quantity: 2);
        await ctrl.completeSale(
          paymentMethod: PaymentMethod.postPay,
          customerName: 'Айдос',
          customerPhone: '+77011234567',
          paidAmount: 500,
        );

        for (final widget in [
          SalesScreen(controller: ctrl),
          Scaffold(body: CustomersSheet(controller: ctrl)),
          Scaffold(
            body: AnalyticsSheet(
              controller: ctrl,
              filter: SalesDateFilter.all,
            ),
          ),
        ]) {
          await tester.pumpWidget(MaterialApp(key: UniqueKey(), home: widget));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
      },
    );
  });
}
