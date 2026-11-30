import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_application_1/l10n/app_strings.dart';
import 'package:flutter_application_1/main.dart';
import 'package:flutter_application_1/models/expense.dart';
import 'package:flutter_application_1/models/sale.dart';
import 'package:flutter_application_1/models/stock_in.dart';
import 'package:flutter_application_1/screens/expenses_screen.dart';
import 'package:flutter_application_1/screens/inventory_screen.dart';
import 'package:flutter_application_1/screens/pos_screen.dart';
import 'package:flutter_application_1/screens/sales_screen.dart';
import 'package:flutter_application_1/services/inventory_storage.dart';
import 'package:flutter_application_1/state/shop_controller.dart';
import 'package:flutter_application_1/widgets/approval_reserves_sheet.dart';
import 'package:flutter_application_1/widgets/attach_barcode_sheet.dart';
import 'package:flutter_application_1/widgets/backup_export_sheet.dart';
import 'package:flutter_application_1/widgets/currency_calculator_dialog.dart';
import 'package:flutter_application_1/widgets/currency_reprice_sheet.dart';
import 'package:flutter_application_1/widgets/customers_sheet.dart';
import 'package:flutter_application_1/widgets/invoices_history_sheet.dart';
import 'package:flutter_application_1/widgets/kaspi_sync_sheet.dart';
import 'package:flutter_application_1/widgets/pin_confirm_dialog.dart';
import 'package:flutter_application_1/widgets/price_list_sheet.dart';
import 'package:flutter_application_1/widgets/product_form_sheet.dart';
import 'package:flutter_application_1/widgets/purchase_order_sheet.dart';
import 'package:flutter_application_1/widgets/shift_closing_sheet.dart';
import 'package:flutter_application_1/widgets/stock_in_sheet.dart';
import 'package:flutter_application_1/widgets/stocktake_sheet.dart';
import 'package:flutter_application_1/widgets/suppliers_sheet.dart';

Future<ShopController> _buildSeededController() async {
  final controller = ShopController(storage: InMemoryInventoryStorage());
  await controller.initialize();
  final p1 = await controller.addProduct(
    name: 'Плинтус МДФ 80мм Белый',
    category: 'Плинтусы',
    sku: '4601234567890',
    costPrice: 1200,
    sellPrice: 2200,
    wholesalePrice: 1800,
    wholesaleMinQty: 5,
    stock: 2,
    lowStockThreshold: 5,
    purchaseCurrency: 'USD',
    purchaseForeignCost: 2.4,
    purchaseExchangeRate: 500,
  );
  final p2 = await controller.addProduct(
    name: 'Клей монтажный 300мл',
    category: 'Клеи',
    sku: '4609876543210',
    costPrice: 800,
    sellPrice: 1500,
    stock: 0,
    lowStockThreshold: 4,
  );
  await controller.addCustomer(
    name: 'Айдос',
    phone: '+77011234567',
    note: 'Постоянный клиент',
  );
  await controller.receiveStock(
    supplierName: 'ТОО СтройОпт',
    isCredit: true,
    paidAmount: 2000,
    items: [
      StockInItem(
        productId: p1.id,
        productName: p1.name,
        quantity: 10,
        unitCost: 1200,
      ),
      StockInItem(
        productId: p2.id,
        productName: p2.name,
        quantity: 3,
        unitCost: 800,
      ),
    ],
  );
  controller.addToCart(p1.id);
  await controller.completeSale(
    paymentMethod: PaymentMethod.postPay,
    customerName: 'Айдос',
    customerPhone: '+77011234567',
    paidAmount: 500,
  );
  // Leave one item in cart and one approval reserve for worst-case POS height.
  controller.addToCart(p1.id);
  await controller.reserveCartForApproval(
    customerName: 'Дана',
    customerPhone: '+77029998877',
    returnBy: DateTime.now().add(const Duration(hours: 3)),
  );
  controller.addToCart(p1.id);
  await controller.addExpense(
    title: 'Аренда склада',
    category: ExpenseCategory.rent,
    amount: 50000,
  );
  await controller.addSeller('Алия');
  await controller.addSeller('Марат');
  return controller;
}

void _configureSmallPhoneWithKeyboard(
  WidgetTester tester, {
  Size size = const Size(360, 720),
  double keyboardHeight = 340,
}) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboardHeight);
  addTearDown(tester.view.reset);
}

Future<void> _pumpInModalSheet(
  WidgetTester tester,
  Widget sheet,
) async {
  await tester.pumpWidget(
    MaterialApp(
      key: UniqueKey(),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () {
                showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  useSafeArea: true,
                  builder: (_) => sheet,
                );
              },
              child: const Text('OPEN'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('OPEN'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('ShopInventoryApp main tabs do not overflow with open keyboard', (tester) async {
    _configureSmallPhoneWithKeyboard(tester);
    final controller = await _buildSeededController();

    await tester.pumpWidget(ShopInventoryApp(controller: controller));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Switch through all 4 tabs while keyboard is open.
    for (final icon in [
      Icons.point_of_sale_outlined,
      Icons.receipt_long_outlined,
      Icons.account_balance_wallet_outlined,
      Icons.inventory_2_outlined,
    ]) {
      final finder = find.byIcon(icon);
      if (finder.evaluate().isNotEmpty) {
        await tester.tap(finder.first);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('PosScreen standalone does not overflow with open keyboard and full cart', (tester) async {
    _configureSmallPhoneWithKeyboard(tester);
    final controller = await _buildSeededController();

    await tester.pumpWidget(
      MaterialApp(home: PosScreen(controller: controller)),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Also open seller picker sheet with open keyboard.
    await tester.tap(find.byType(ActionChip).first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('InventoryScreen, SalesScreen, ExpensesScreen do not overflow with open keyboard', (tester) async {
    _configureSmallPhoneWithKeyboard(tester);
    final controller = await _buildSeededController();

    for (final screen in [
      InventoryScreen(controller: controller),
      SalesScreen(controller: controller),
      ExpensesScreen(controller: controller),
    ]) {
      await tester.pumpWidget(MaterialApp(key: UniqueKey(), home: screen));
      await tester.pumpAndSettle();
      final err = tester.takeException();
      expect(
        err,
        isNull,
        reason: 'Overflow in ${screen.runtimeType}: ${err is FlutterError ? err.toStringDeep() : err}',
      );
    }
  });

  testWidgets('StockInSheet does not overflow with keyboard open and details expanded', (tester) async {
    _configureSmallPhoneWithKeyboard(tester);
    final controller = await _buildSeededController();

    await _pumpInModalSheet(tester, StockInSheet(controller: controller));
    expect(tester.takeException(), isNull);

    // Expand supplier/currency details section while keyboard is open.
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Add quantity to a product so payment toggle & share buttons appear.
    final addIcons = find.byIcon(Icons.add_circle_outline);
    if (addIcons.evaluate().isNotEmpty) {
      await tester.ensureVisible(addIcons.first);
      await tester.tap(addIcons.first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('StocktakeSheet does not overflow with keyboard open and filters expanded', (tester) async {
    _configureSmallPhoneWithKeyboard(tester);
    final controller = await _buildSeededController();

    await _pumpInModalSheet(tester, StocktakeSheet(controller: controller));
    expect(tester.takeException(), isNull);

    // Expand filters while keyboard is open.
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('CustomersSheet does not overflow with keyboard open', (tester) async {
    _configureSmallPhoneWithKeyboard(tester);
    final controller = await _buildSeededController();

    await _pumpInModalSheet(tester, CustomersSheet(controller: controller));
    expect(tester.takeException(), isNull);
  });

  testWidgets('InvoicesHistorySheet does not overflow with keyboard open', (tester) async {
    _configureSmallPhoneWithKeyboard(tester);
    final controller = await _buildSeededController();

    await _pumpInModalSheet(
      tester,
      InvoicesHistorySheet(controller: controller),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AttachBarcodeSheet does not overflow with keyboard open', (tester) async {
    _configureSmallPhoneWithKeyboard(tester);
    final controller = await _buildSeededController();

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () {
                showAttachBarcodeSheet(
                  context,
                  controller: controller,
                  barcode: '4600001112223',
                );
              },
              child: const Text('OPEN'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('OPEN'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('PurchaseOrderSheet does not overflow with keyboard open', (tester) async {
    _configureSmallPhoneWithKeyboard(tester);
    final controller = await _buildSeededController();

    await _pumpInModalSheet(
      tester,
      PurchaseOrderSheet(controller: controller),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('SuppliersSheet does not overflow with keyboard open', (tester) async {
    _configureSmallPhoneWithKeyboard(tester);
    final controller = await _buildSeededController();

    await _pumpInModalSheet(tester, SuppliersSheet(controller: controller));
    expect(tester.takeException(), isNull);
  });

  testWidgets('PriceListSheet, ShiftClosingSheet, ProductFormSheet, KaspiSyncSheet, CurrencyRepriceSheet, GoogleSheetsSheet do not overflow with keyboard open', (tester) async {
    _configureSmallPhoneWithKeyboard(tester);
    final controller = await _buildSeededController();

    final sheets = <Widget>[
      PriceListSheet(controller: controller),
      ShiftClosingSheet(controller: controller),
      ProductFormSheet(controller: controller),
      KaspiSyncSheet(controller: controller),
      CurrencyRepriceSheet(controller: controller),
      GoogleSheetsSheet(controller: controller),
    ];

    for (final sheet in sheets) {
      await _pumpInModalSheet(tester, sheet);
      final err = tester.takeException();
      expect(
        err,
        isNull,
        reason: 'Overflow in ${sheet.runtimeType}: ${err is FlutterError ? err.toStringDeep() : err}',
      );
    }
  });

  testWidgets('Dialogs do not overflow with open keyboard', (tester) async {
    _configureSmallPhoneWithKeyboard(tester);
    final controller = await _buildSeededController();
    await controller.setOwnerPin('1234');

    // CurrencyCalculatorDialog
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => showCurrencyCalculatorDialog(
                context,
                strings: const AppStrings(AppLanguage.ru),
                targetCurrency: AppCurrency.kzt,
                productName: 'Тестовый товар',
              ),
              child: const Text('CALC'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('CALC'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // ReserveForApprovalDialog
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => showReserveForApprovalDialog(context, controller),
              child: const Text('RESERVE'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('RESERVE'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // PinProtectedDeleteDialog
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => showPinProtectedDeleteDialog(
                context,
                controller: controller,
                title: 'Удалить?',
                body: 'Это действие нельзя отменить.',
                confirmLabel: 'Удалить',
              ),
              child: const Text('PIN'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('PIN'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
