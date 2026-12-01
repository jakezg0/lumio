import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_application_1/models/product.dart';
import 'package:flutter_application_1/services/input_normalizer.dart';
import 'package:flutter_application_1/services/inventory_storage.dart';
import 'package:flutter_application_1/state/shop_controller.dart';
import 'package:flutter_application_1/widgets/approval_reserves_sheet.dart';
import 'package:flutter_application_1/widgets/customers_sheet.dart';
import 'package:flutter_application_1/widgets/product_form_sheet.dart';

void main() {
  group('Input fuzz & edge-case validation', () {
    test('InputNormalizer handles whitespace, long text, emojis, special chars, phones, and Cyrillic ё', () {
      // Leading/trailing/internal spaces
      expect(
        InputNormalizer.normalizeDisplayName('   Клей   ПВА\t\nМомент   '),
        'Клей ПВА Момент',
      );

      // Too long text with emojis does not crash or split surrogate pairs
      final longWithEmojis = '🔥' * 250;
      final capped = InputNormalizer.normalizeDisplayName(longWithEmojis);
      expect(capped.runes.length, 200);
      expect(InputNormalizer.firstInitial('  🔥 Мастер  '), '🔥');
      expect(InputNormalizer.firstInitial('   '), '?');

      // Special characters preserved cleanly in display name
      expect(
        InputNormalizer.normalizeDisplayName('  Плинтус "55×20"; <Белый> & №1  '),
        'Плинтус "55×20"; <Белый> & №1',
      );

      // Phone garbage rejection vs valid formats
      expect(InputNormalizer.isValidPhone(''), isFalse);
      expect(InputNormalizer.isValidPhone('', allowEmpty: true), isTrue);
      expect(InputNormalizer.isValidPhone('   ', allowEmpty: true), isTrue);
      expect(InputNormalizer.isValidPhone('abc@mail.ru'), isFalse);
      expect(InputNormalizer.isValidPhone('🔥🔥🔥'), isFalse);
      expect(InputNormalizer.isValidPhone('12345'), isFalse);
      expect(InputNormalizer.isValidPhone('+7 (701) abc-45-67'), isFalse);
      expect(InputNormalizer.isValidPhone('87011234567890123456'), isFalse);
      expect(InputNormalizer.isValidPhone('+7 (701) 123-45-67'), isTrue);
      expect(InputNormalizer.isValidPhone('8 701 123 45 67'), isTrue);

      // Cyrillic and letter "ё" equivalence in duplicate key and product search
      expect(
        InputNormalizer.normalizeNameKey('  Щётка   малярная  '),
        InputNormalizer.normalizeNameKey('щетка малярная'),
      );
      final brush = Product(
        id: 'p_yo',
        name: 'Щётка малярная жёсткая 🔥',
        category: 'Инструмент',
        costPrice: 300,
        sellPrice: 600,
        stock: 5,
        updatedAt: DateTime.now(),
      );
      expect(InputNormalizer.matchesProductSearch(brush, 'щетка'), isTrue);
      expect(InputNormalizer.matchesProductSearch(brush, 'ЩЁТКА'), isTrue);
      expect(InputNormalizer.matchesProductSearch(brush, 'жесткая'), isTrue);
      expect(InputNormalizer.matchesProductSearch(brush, '🔥'), isTrue);
    });

    testWidgets('ProductFormSheet rejects empty required fields and accepts trimmed Cyrillic/ё/emojis', (tester) async {
      final ctrl = ShopController(storage: InMemoryInventoryStorage());
      await ctrl.initialize();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProductFormSheet(controller: ctrl),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Leave required fields empty / whitespace and try to save
      await tester.enterText(find.byType(TextFormField).first, '   ');
      await tester.tap(find.byType(FilledButton).last);
      await tester.pumpAndSettle();
      expect(ctrl.products, isEmpty);
      expect(find.text(ctrl.strings.productNameError), findsOneWidget);

      // Fill valid values with leading/trailing spaces, emojis, special chars, and Cyrillic "ё"
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), '  Щётка "Мастер" 🛠  ');
      await tester.enterText(fields.at(1), ' 400 ');
      await tester.enterText(fields.at(2), ' 750 ');
      await tester.enterText(fields.at(3), ' 12 ');
      await tester.tap(find.byType(FilledButton).last);
      await tester.pumpAndSettle();

      expect(ctrl.products.length, 1);
      expect(ctrl.products.first.name, 'Щётка "Мастер" 🛠');
    });

    testWidgets('CustomersSheet rejects garbage phone numbers and renders leading emoji safely', (tester) async {
      final ctrl = ShopController(storage: InMemoryInventoryStorage());
      await ctrl.initialize();
      await ctrl.addCustomer(name: '🔥 Мастер Ёжик', phone: '+77011234567');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomersSheet(controller: ctrl),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('🔥'), findsOneWidget);

      // Open add customer dialog
      await tester.tap(find.text(ctrl.strings.addCustomerBtn));
      await tester.pumpAndSettle();

      // Leave name empty & put garbage in phone
      final dialogFields = find.byType(TextFormField);
      await tester.enterText(dialogFields.at(0), '   ');
      await tester.enterText(dialogFields.at(1), 'not-a-phone!@#');
      await tester.tap(find.byType(FilledButton).last);
      await tester.pumpAndSettle();

      expect(find.text(ctrl.strings.enterCustomerName), findsOneWidget);
      expect(find.text(ctrl.strings.invalidPhoneError), findsOneWidget);
      expect(ctrl.customers.length, 1);
    });

    testWidgets('ReserveForApprovalDialog rejects empty name and garbage phone', (tester) async {
      final ctrl = ShopController(storage: InMemoryInventoryStorage());
      await ctrl.initialize();
      final p = await ctrl.addProduct(
        name: 'Клей',
        category: 'Химия',
        costPrice: 500,
        sellPrice: 900,
        stock: 5,
      );
      ctrl.addToCart(p.id);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => showReserveForApprovalDialog(context, ctrl),
                child: const Text('OPEN'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OPEN'));
      await tester.pumpAndSettle();

      // Enter spaces in name and garbage in phone
      final tf = find.byType(TextField);
      await tester.enterText(tf.at(0), '   ');
      await tester.enterText(tf.at(1), '🔥🔥🔥');
      await tester.tap(find.text(ctrl.strings.confirm));
      await tester.pumpAndSettle();

      expect(find.text(ctrl.strings.reserveCustomerNameRequired), findsNWidgets(2));
      expect(find.text(ctrl.strings.invalidPhoneError), findsOneWidget);
      expect(ctrl.approvalReserves, isEmpty);
      expect(ctrl.findProductById(p.id)!.stock, 5);
    });
  });
}
