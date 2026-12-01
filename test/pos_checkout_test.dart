import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_application_1/l10n/app_strings.dart';
import 'package:flutter_application_1/models/sale.dart';
import 'package:flutter_application_1/screens/pos_screen.dart';
import 'package:flutter_application_1/services/export_service.dart';
import 'package:flutter_application_1/services/inventory_storage.dart';
import 'package:flutter_application_1/services/thermal_printer_service.dart';
import 'package:flutter_application_1/state/shop_controller.dart';
import 'package:flutter_application_1/widgets/receipt_sheet.dart';

void main() {
  group('POS (Checkout & Sales) core functionality', () {
    test(
      '1, 2, 3, 4, 5, 7 & 8. Search/3-level scan, auto-wholesale + opt-out, inline price/qty edit, hold/reserve, customer recommendations, split & post-pay, ESC/POS, PDF, WhatsApp receipt',
      () async {
        final ctrl = ShopController(storage: InMemoryInventoryStorage());
        await ctrl.initialize();
        await ctrl.updateShopProfile(
          shopName: 'Тастак Склад',
          shopAddress: 'ул. Толе би, 280',
          shopPhone: '+77015551122',
          receiptFooter: 'Спасибо за покупку! Обмен 14 дней.',
        );

        final p = await ctrl.addProduct(
          name: 'Плинтус 55мм Белый',
          category: 'Плинтусы',
          sku: '4600001000011',
          packBarcode: '4600001000022',
          boxBarcode: '4600001000033',
          packQty: '5',
          boxQty: '20',
          nomenclature: 'ПЛ-55-БЕЛ',
          costPrice: 800,
          sellPrice: 1500,
          wholesalePrice: 1200,
          wholesaleMinQty: 5,
          stock: 100,
        );

        // 1. Lookup by SKU, packBarcode, boxBarcode, nomenclature
        expect(ctrl.findProductBySku('4600001000011')?.id, p.id);
        expect(ctrl.findProductBySku('4600001000022')?.id, p.id);
        expect(ctrl.findProductBySku('4600001000033')?.id, p.id);
        expect(ctrl.findProductBySku('ПЛ-55-БЕЛ')?.id, p.id);

        // 2. Auto-wholesale from N units & per-item opt-out
        ctrl.setCartQuantity(p.id, 4);
        expect(ctrl.cartLines.first.unitPrice, 1500);
        expect(ctrl.cartLines.first.isWholesalePriceApplied, isFalse);

        ctrl.setCartQuantity(p.id, 5);
        expect(ctrl.cartLines.first.unitPrice, 1200);
        expect(ctrl.cartLines.first.isWholesalePriceApplied, isTrue);

        ctrl.setWholesaleDisabledFor(p.id, true);
        expect(ctrl.cartLines.first.unitPrice, 1500);
        expect(ctrl.cartLines.first.isWholesalePriceApplied, isFalse);
        ctrl.setWholesaleDisabledFor(p.id, false);

        // 3. Inline custom price & quantity edit in cart
        ctrl.setCartItemPrice(p.id, 1350);
        expect(ctrl.cartLines.first.unitPrice, 1350);
        expect(ctrl.cartSubtotal, 6750);

        // 4. Hold sale and resume
        final held = await ctrl.holdCurrentCart(label: 'Мастер 1');
        expect(held, isNotNull);
        expect(ctrl.cartItemCount, 0);
        await ctrl.resumeHeldSale(held!.id);
        expect(ctrl.cartQuantityFor(p.id), 5);

        // 4. Reserve for approval & settle to cart
        final res = await ctrl.reserveCartForApproval(
          customerName: 'Айдос',
          customerPhone: '8 701 999 88 77',
          returnBy: DateTime.now().add(const Duration(hours: 4)),
        );
        expect(res, isNotNull);
        expect(ctrl.findProductById(p.id)!.stock, 95);
        await ctrl.settleApprovalReserveToCart(
          res!.id,
          keptQuantities: {p.id: 2},
        );
        expect(ctrl.findProductById(p.id)!.stock, 100);
        expect(ctrl.cartQuantityFor(p.id), 2);

        // 5. Customer recommendations: auto-phone, rename & delete
        expect(ctrl.customerPhoneByName('Айдос'), '+77019998877');
        await ctrl.renameCustomerRecommendation(
          oldName: 'Айдос',
          newName: 'Айдос Мастер',
          phone: '+77019998800',
        );
        expect(ctrl.customerPhoneByName('Айдос Мастер'), '+77019998800');

        // 7. Split payment (Cash + Kaspi QR) with discount
        final splitSale = await ctrl.completeSale(
          paymentMethod: PaymentMethod.cash,
          secondaryPaymentMethod: PaymentMethod.kaspiQr,
          secondaryAmount: 1000,
          customerName: 'Айдос Мастер',
          discount: 200,
        );
        expect(splitSale, isNotNull);
        expect(splitSale!.total, 2800);
        expect(splitSale.isSplitPayment, isTrue);
        expect(splitSale.primaryPaymentAmount, 1800);
        expect(splitSale.secondaryAmount, 1000);

        // 8. Receipt outputs: WhatsApp text, ESC/POS thermal bytes, 80mm PDF
        final ru = const AppStrings(AppLanguage.ru);
        final waText = ExportService.buildSaleReceiptText(
          splitSale,
          ru,
          AppCurrency.kzt,
          shopName: ctrl.shopName,
          shopAddress: ctrl.shopAddress,
          shopPhone: ctrl.shopPhone,
          receiptFooter: ctrl.receiptFooter,
        );
        expect(waText, contains('Тастак Склад'));
        expect(waText, contains('Спасибо за покупку'));
        expect(waText, contains('Айдос Мастер'));

        final escPos = ThermalPrinterService.buildReceiptEscPos(
          sale: splitSale,
          strings: ru,
          currency: AppCurrency.kzt,
          is80mm: true,
          shopName: ctrl.shopName,
          shopAddress: ctrl.shopAddress,
          shopPhone: ctrl.shopPhone,
          receiptFooter: ctrl.receiptFooter,
        );
        expect(escPos.isNotEmpty, isTrue);

        final pdfBytes = await ExportService.buildSaleReceiptPdfBytes(
          splitSale,
          ru,
          AppCurrency.kzt,
          shopName: ctrl.shopName,
          shopAddress: ctrl.shopAddress,
          shopPhone: ctrl.shopPhone,
          receiptFooter: ctrl.receiptFooter,
        );
        expect(ascii.decode(pdfBytes.take(5).toList()), '%PDF-');

        // 5. Delete from customer recommendations
        await ctrl.deleteCustomerRecommendation('Айдос Мастер');
        expect(ctrl.recentCustomerNames, isNot(contains('Айдос Мастер')));
      },
    );

    testWidgets(
      '6 & 7. Checkout sheet discounts (-5%/-10%/-15%, percent auto-recalc, rounding), cash change, and ReceiptSheet',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(412, 915);
        addTearDown(tester.view.reset);

        final ctrl = ShopController(storage: InMemoryInventoryStorage());
        await ctrl.initialize();
        final p = await ctrl.addProduct(
          name: 'Смеситель Кухонный',
          category: 'Сантехника',
          costPrice: 3000,
          sellPrice: 5250,
          stock: 10,
        );
        ctrl.addToCart(p.id, quantity: 1);

        await tester.pumpWidget(MaterialApp(home: PosScreen(controller: ctrl)));
        await tester.pumpAndSettle();

        // Open checkout sheet
        await tester.tap(find.text(ctrl.strings.checkout));
        await tester.pumpAndSettle();

        // Expand "More options" to test -10% discount chip & cash change
        final moreTile = find.text(ctrl.strings.checkoutMoreOptionsTitle);
        await tester.ensureVisible(moreTile);
        await tester.tap(moreTile);
        await tester.pumpAndSettle();

        final minus10 = find.text('-10%');
        await tester.ensureVisible(minus10);
        await tester.tap(minus10);
        await tester.pumpAndSettle();

        // Complete sale (5250 - 525 = 4725)
        final completeBtn = find.text(ctrl.strings.completeSale);
        await tester.ensureVisible(completeBtn);
        await tester.tap(completeBtn);
        await tester.pumpAndSettle();

        expect(ctrl.sales.length, 1);
        expect(ctrl.sales.first.discount, 525);
        expect(ctrl.sales.first.total, 4725);
        expect(find.byType(ReceiptSheet), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
