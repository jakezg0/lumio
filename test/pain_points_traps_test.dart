import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_application_1/l10n/app_strings.dart';
import 'package:flutter_application_1/models/sale.dart';
import 'package:flutter_application_1/services/export_service.dart';
import 'package:flutter_application_1/services/inventory_storage.dart';
import 'package:flutter_application_1/services/kaspi_service.dart';
import 'package:flutter_application_1/services/thermal_printer_service.dart';
import 'package:flutter_application_1/state/shop_controller.dart';

void main() {
  group('Pain-Point Trap Scenarios', () {
    test(
      '1. 3-level barcodes (box 10 + piece 1), auto-wholesale drop below threshold, and negative-stock guard',
      () async {
        final ctrl = ShopController(storage: InMemoryInventoryStorage());
        await ctrl.initialize();
        await ctrl.exitCashierMode('');
        await ctrl.setAllowNegativeStock(false);

        final p = await ctrl.addProduct(
          name: 'Плинтус 55мм',
          category: 'Плинтусы',
          sku: '4600000000001',
          boxBarcode: '4600000000010',
          boxQty: '10',
          costPrice: 500,
          sellPrice: 1000,
          wholesalePrice: 800,
          wholesaleMinQty: 10,
          stock: 11,
        );

        // Scan box barcode (10) then piece barcode (+1) -> total 11 -> auto-wholesale applies
        final byBox = ctrl.findProductBySku('4600000000010');
        expect(byBox?.id, p.id);
        final boxStep = int.parse(byBox!.boxQty);
        expect(ctrl.addToCart(p.id, quantity: boxStep.toDouble()), isTrue);
        expect(ctrl.addToCart(p.id, quantity: 1), isTrue);
        expect(ctrl.cartQuantityFor(p.id), 11);
        expect(ctrl.cartLines.first.unitPrice, 800);
        expect(ctrl.cartLines.first.isWholesalePriceApplied, isTrue);

        // Attempt to add 1 more (12 > stock 11) -> blocked because allowNegativeStock = false
        expect(ctrl.addToCart(p.id, quantity: 1), isFalse);
        expect(ctrl.cartQuantityFor(p.id), 11);

        // Reduce quantity below wholesale threshold (11 -> 9) -> price reverts to retail 1000
        ctrl.setCartQuantity(p.id, 9);
        expect(ctrl.cartLines.first.unitPrice, 1000);
        expect(ctrl.cartLines.first.isWholesalePriceApplied, isFalse);

        // Complete sale -> stock becomes 2 (never negative)
        final sale = await ctrl.completeSale(paymentMethod: PaymentMethod.cash);
        expect(sale, isNotNull);
        expect(sale!.total, 9000);
        expect(ctrl.findProductById(p.id)!.stock, 2);
      },
    );

    test(
      '3. Kaspi + Cloudflare Worker invalid/offline URL fails cleanly with KaspiSyncException without hanging',
      () async {
        final service = KaspiService();
        expect(
          () => service.checkWorkerHealth(workerBaseUrl: ''),
          throwsA(isA<KaspiSyncException>()),
        );
        expect(
          () => service.fetchOrdersFromWorker(workerBaseUrl: 'not-a-valid-url'),
          throwsA(isA<KaspiSyncException>()),
        );
      },
    );

    test(
      '4. Cashier mode blocks revertProductChange and moveSaleToTrash without owner PIN, allows with valid PIN',
      () async {
        final ctrl = ShopController(storage: InMemoryInventoryStorage());
        await ctrl.initialize();
        await ctrl.exitCashierMode('');
        await ctrl.setOwnerPin('4321');
        await ctrl.setAllowCashierDiscounts(false);

        final p = await ctrl.addProduct(
          name: 'Смеситель',
          category: 'Сантехника',
          costPrice: 2000,
          sellPrice: 3500,
          stock: 10,
        );
        await ctrl.updateProduct(p.copyWith(sellPrice: 4000));
        final editEntry = ctrl.productChanges
            .firstWhere((e) => e.productId == p.id && e.source == 'edit');

        ctrl.addToCart(p.id, quantity: 1);
        final sale = await ctrl.completeSale(paymentMethod: PaymentMethod.cash);
        expect(sale, isNotNull);

        // Switch to cashier mode
        await ctrl.enterCashierMode();
        expect(ctrl.cashierMode, isTrue);
        expect(ctrl.canGiveDiscounts, isFalse);

        // Attempt bypass: revertProductChange without PIN -> blocked
        expect(await ctrl.revertProductChange(editEntry.id), isFalse);
        expect(ctrl.findProductById(p.id)!.sellPrice, 4000);

        // Attempt with wrong PIN -> blocked
        expect(
          await ctrl.revertProductChange(editEntry.id, ownerPinAttempt: '0000'),
          isFalse,
        );
        expect(ctrl.findProductById(p.id)!.sellPrice, 4000);

        // Attempt delete sale without PIN -> blocked
        expect(await ctrl.moveSaleToTrash(sale!.id), isFalse);
        expect(ctrl.sales.length, 1);

        // With valid owner PIN -> allowed
        expect(
          await ctrl.revertProductChange(editEntry.id, ownerPinAttempt: '4321'),
          isTrue,
        );
        expect(ctrl.findProductById(p.id)!.sellPrice, 3500);
      },
    );

    test(
      '5. Thermal ESC/POS (58mm & 80mm) wraps long Kazakh/Russian names cleanly in CP866 without mojibake, and PDF builds',
      () async {
        const longKzRuName =
            'Құрылыс желімі өте берік 500мл — Қысқы жөндеуге арналған әмбебап герметик Ёжик';
        final sale = Sale(
          id: 'sal_9001_1',
          items: const [
            SaleItem(
              productId: 'p1',
              productName: longKzRuName,
              quantity: 2,
              unitCost: 1200,
              unitPrice: 2100,
            ),
          ],
          paymentMethod: PaymentMethod.cash,
          discount: 300,
          customerName: 'Қайрат Әбілқайырұлы',
          createdAt: DateTime(2026, 12, 1, 14, 30),
        );

        // Verify CP866 encoding converts Kazakh/Russian letters without '?' replacement
        final encoded = ThermalPrinterService.encodeCp866(longKzRuName);
        expect(encoded.contains(0x3F), isFalse); // no '?' fallback

        // 58mm ESC/POS (32 chars) and 80mm ESC/POS (48 chars)
        for (final is80mm in [false, true]) {
          final bytes = ThermalPrinterService.buildReceiptEscPos(
            sale: sale,
            strings: const AppStrings(AppLanguage.kk),
            currency: AppCurrency.kzt,
            is80mm: is80mm,
            shopName: 'Тастақ Құрылыс',
            shopAddress: 'Алматы қ., Төле би көшесі, 280 үй, 4-қатар',
            shopPhone: '+77011234567',
            receiptFooter: 'Сатып алғаныңыз үшін рақмет! Қайтару 14 күн.',
          );
          expect(bytes.isNotEmpty, isTrue);
          // Check ESC t 17 (CP866) header is present
          expect(bytes[0], 0x1B);
          expect(bytes[1], 0x40);
          expect(bytes[2], 0x1B);
          expect(bytes[3], 0x74);
          expect(bytes[4], 0x11);
        }

        // PDF generation with Kazakh/Russian text and discount
        final pdfBytes = await ExportService.buildSaleReceiptPdfBytes(
          sale,
          const AppStrings(AppLanguage.ru),
          AppCurrency.kzt,
          shopName: 'Тастақ Құрылыс',
          receiptFooter: 'Спасибо за покупку!',
        );
        expect(ascii.decode(pdfBytes.take(5).toList()), '%PDF-');
      },
    );
  });
}
