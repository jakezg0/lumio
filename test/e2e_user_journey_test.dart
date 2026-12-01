import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_application_1/main.dart';
import 'package:flutter_application_1/services/inventory_storage.dart';
import 'package:flutter_application_1/state/shop_controller.dart';

void main() {
  testWidgets(
    'Full end-to-end user journey: shop profile & PIN setup, cashier lock/unlock, add product, search in POS, add to cart, checkout, sales history, and full app restart persistence',
    (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(412, 915);
      addTearDown(tester.view.reset);

      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('lumio_e2e_journey_'),
      );
      addTearDown(() async {
        await tester.runAsync(() async {
          if (tempDir != null && await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });
      });

      final dbFile = File('${tempDir!.path}/shop_data.json');
      final controller1 = ShopController(
        storage: JsonFileInventoryStorage(filePath: dbFile.path),
      );
      await tester.runAsync(() => controller1.initialize());
      await tester.runAsync(() => controller1.exitCashierMode(''));

      await tester.pumpWidget(ShopInventoryApp(controller: controller1));
      await tester.pumpAndSettle();

      final strings = controller1.strings;

      // 1. Setup shop profile & owner PIN ("registration"), then test cashier lock & unlock ("login")
      await tester.tap(find.byIcon(Icons.settings_outlined));
      await tester.pumpAndSettle();

      await tester.tap(find.text(strings.shopProfileBtn));
      await tester.pumpAndSettle();
      final profileFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(profileFields.at(0), 'Тастак СтройМаркет');
      await tester.enterText(profileFields.at(2), '+77015554433');
      await tester.tap(find.text(strings.saveChanges));
      await tester.pumpAndSettle();
      expect(controller1.shopName, 'Тастак СтройМаркет');

      await tester.tap(find.text(strings.setOwnerPinBtn));
      await tester.pumpAndSettle();
      final pinFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(pinFields.at(0), '1234');
      await tester.enterText(pinFields.at(1), '1234');
      await tester.tap(find.text(strings.saveChanges));
      await tester.pumpAndSettle();
      expect(controller1.hasOwnerPin, isTrue);

      // Switch to cashier mode -> redirects to POS with lock icon
      await tester.tap(find.text(strings.switchToCashier));
      await tester.pumpAndSettle();
      expect(controller1.cashierMode, isTrue);
      expect(find.byIcon(Icons.lock_outline), findsOneWidget);

      // Unlock owner mode using PIN ("login")
      await tester.tap(find.byIcon(Icons.lock_outline));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.unlockOwnerMode));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '1234',
      );
      await tester.tap(find.text(strings.confirm));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pumpAndSettle();
      expect(controller1.cashierMode, isFalse);

      // Ensure settings bottom sheet is closed before interacting with tabs
      final settingsClose = find.byIcon(Icons.close);
      if (settingsClose.evaluate().isNotEmpty) {
        await tester.tap(settingsClose.first);
        await tester.pumpAndSettle();
      }

      // 2. Navigate to Goods tab and add a new product via ProductFormSheet
      await tester.tap(find.text(strings.navGoods));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();

      final formFields = find.byType(TextFormField);
      await tester.enterText(formFields.at(0), 'Клей Монтажный Супер');
      await tester.enterText(formFields.at(1), '800');
      await tester.enterText(formFields.at(2), '1500');
      await tester.enterText(formFields.at(3), '10');
      await tester.tap(find.widgetWithText(FilledButton, strings.addProductBtn));
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        if (find.widgetWithText(FilledButton, strings.addProductBtn).evaluate().isEmpty) {
          break;
        }
      }

      expect(controller1.products.length, 1);
      expect(find.text('Клей Монтажный Супер'), findsOneWidget);

      // 3. Navigate to Sell (POS) tab, search product, add 2 units to cart
      await tester.tap(find.text(strings.navSell));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, 'Монтажный');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Клей Монтажный Супер').first);
      await tester.pumpAndSettle();
      expect(controller1.cartItemCount, 1);

      await tester.tap(find.byIcon(Icons.add_circle_outline).first);
      await tester.pumpAndSettle();
      expect(controller1.cartItemCount, 2);
      expect(controller1.cartSubtotal, 3000);

      // Let any bottom SnackBar ("Product added") finish dismissing before tapping Checkout
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      // 4. Open Checkout sheet and complete the sale -> opens ReceiptSheet
      await tester.tap(find.text(strings.checkout));
      await tester.pumpAndSettle();

      await tester.tap(find.text(strings.completeSale));
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        if (find.text(strings.shareWhatsAppBtn).evaluate().isNotEmpty) {
          break;
        }
      }

      expect(controller1.sales.length, 1);
      expect(controller1.sales.first.total, 3000);
      expect(controller1.products.first.stock, 8);
      expect(find.text(strings.shareWhatsAppBtn), findsOneWidget);

      // Close ReceiptSheet cleanly (pop modal route if still open)
      if (find.text(strings.shareWhatsAppBtn).evaluate().isNotEmpty) {
        Navigator.of(tester.element(find.text(strings.shareWhatsAppBtn))).pop();
        await tester.pumpAndSettle();
      }

      // 5. Verify sale appears on Sales tab
      await tester.tap(find.text(strings.navSales));
      await tester.pumpAndSettle();
      expect(find.textContaining(strings.itemsShort(1)), findsOneWidget);

      // Wait for background compute() + atomic JSON write of the completed sale to finish
      final expectedSaleId = controller1.sales.first.id;
      await tester.runAsync(() async {
        for (var i = 0; i < 40; i++) {
          if (await dbFile.exists()) {
            final raw = await dbFile.readAsString();
            if (raw.contains('Тастак СтройМаркет') &&
                raw.contains('Клей Монтажный Супер') &&
                raw.contains(expectedSaleId)) {
              break;
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });

      // 6. Simulate full app restart with a fresh ShopController reading the same file
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      controller1.dispose();

      final controller2 = ShopController(
        storage: JsonFileInventoryStorage(filePath: dbFile.path),
      );
      await tester.runAsync(() => controller2.initialize());

      await tester.pumpWidget(ShopInventoryApp(controller: controller2));
      await tester.pumpAndSettle();

      expect(controller2.shopName, 'Тастак СтройМаркет');
      expect(controller2.hasOwnerPin, isTrue);
      expect(controller2.products.length, 1);
      expect(controller2.products.first.name, 'Клей Монтажный Супер');
      expect(controller2.products.first.stock, 8);
      expect(controller2.sales.length, 1);
      expect(controller2.sales.first.total, 3000);
      expect(find.text('Клей Монтажный Супер'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      controller2.dispose();
    },
  );
}
