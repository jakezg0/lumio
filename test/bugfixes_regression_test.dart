import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_application_1/l10n/app_strings.dart';
import 'package:flutter_application_1/models/cash_drawer_movement.dart';
import 'package:flutter_application_1/models/product.dart';
import 'package:flutter_application_1/models/sale.dart';
import 'package:flutter_application_1/models/stock_in.dart';
import 'package:flutter_application_1/screens/pos_screen.dart';
import 'package:flutter_application_1/services/catalog_health_service.dart';
import 'package:flutter_application_1/services/export_service.dart';
import 'package:flutter_application_1/services/google_sheets_service.dart';
import 'package:flutter_application_1/services/inventory_storage.dart';
import 'package:flutter_application_1/services/thermal_printer_service.dart';
import 'package:flutter_application_1/state/shop_controller.dart';
import 'package:flutter_application_1/widgets/currency_reprice_sheet.dart';
import 'package:flutter_application_1/widgets/shift_closing_sheet.dart';

void main() {
  test('ThermalPrinterService prints formatted customerLabel instead of closure', () {
    final sale = Sale(
      id: 'sal_1000_1',
      items: const [
        SaleItem(
          productId: 'p1',
          productName: 'Coffee',
          quantity: 1,
          unitCost: 500,
          unitPrice: 1000,
        ),
      ],
      paymentMethod: PaymentMethod.cash,
      customerName: 'Aidos',
      createdAt: DateTime(2026, 11, 26, 12, 0),
    );
    final bytes = ThermalPrinterService.buildReceiptEscPos(
      sale: sale,
      strings: const AppStrings(AppLanguage.en),
      currency: AppCurrency.kzt,
      is80mm: false,
      shopName: 'Lumio',
    );
    final asciiText = String.fromCharCodes(bytes);
    expect(asciiText, contains('Customer: Aidos'));
    expect(asciiText, isNot(contains('Closure')));
  });

  test('ExportService and GoogleSheetsService preserve sellers, cashDrawer, priceTagQueue, and reserves', () {
    final now = DateTime(2026, 11, 26, 10, 0);
    final snapshot = ShopDataSnapshot(
      products: [
        Product(
          id: 'p1',
          name: 'Item; With Semicolon',
          category: 'Cat',
          sku: '4601234567890',
          costPrice: 100,
          sellPrice: 200,
          stock: -2,
          updatedAt: now,
        ),
      ],
      sales: const [],
      sellers: const ['Aliya', 'Marat'],
      activeSeller: 'Aliya',
      priceTagQueue: const ['p1'],
      cashDrawerMovements: [
        CashDrawerMovement(
          id: 'cd1',
          isDeposit: true,
          amount: 5000,
          note: 'Change',
          sellerName: 'Aliya',
          createdAt: now,
        ),
      ],
      approvalReserves: [
        ApprovalReserve(
          id: 'res1',
          customerName: 'Dana',
          returnBy: now.add(const Duration(days: 2)),
          items: const [
            SaleItem(
              productId: 'p1',
              productName: 'Item; With Semicolon',
              quantity: 1,
              unitCost: 100,
              unitPrice: 200,
            ),
          ],
          createdAt: now,
        ),
      ],
      trashRetentionDays: 14,
      allowNegativeStock: false,
      allowCashierDiscounts: false,
    );

    final jsonStr = ExportService.buildBackupJson(snapshot);
    final parsedJson = ExportService.parseBackupJson(jsonStr);
    expect(parsedJson.sellers, ['Aliya', 'Marat']);
    expect(parsedJson.activeSeller, 'Aliya');
    expect(parsedJson.priceTagQueue, ['p1']);
    expect(parsedJson.cashDrawerMovements.length, 1);
    expect(parsedJson.approvalReserves.length, 1);
    expect(parsedJson.trashRetentionDays, 14);
    expect(parsedJson.allowNegativeStock, isFalse);
    expect(parsedJson.allowCashierDiscounts, isFalse);

    final sections = GoogleSheetsService.buildBackupSectionJsons(snapshot);
    final parsedCloud = GoogleSheetsService.parseSnapshotFromSections(sections);
    expect(parsedCloud.sellers, ['Aliya', 'Marat']);
    expect(parsedCloud.activeSeller, 'Aliya');
    expect(parsedCloud.priceTagQueue, ['p1']);
    expect(parsedCloud.cashDrawerMovements.length, 1);
    expect(parsedCloud.trashRetentionDays, 14);

    final csv = ExportService.buildProductsReadableCsvWithBom(snapshot.products);
    expect(csv, contains('"Item; With Semicolon"'));
  });

  test('deleteProductChanges preserves sellers and cashDrawerMovements', () async {
    final storage = InMemoryInventoryStorage();
    final controller = ShopController(storage: storage);
    await controller.initialize();
    await controller.addSeller('Aliya');
    await controller.addCashDrawerMovement(isDeposit: true, amount: 3000);
    await controller.addProduct(
      name: 'Test Good',
      category: 'General',
      costPrice: 100,
      sellPrice: 200,
      stock: 5,
    );
    await controller.clearProductChanges();

    final reloaded = ShopController(storage: storage);
    await reloaded.initialize();
    expect(reloaded.sellers, ['Aliya']);
    expect(reloaded.activeSeller, 'Aliya');
    expect(reloaded.cashDrawerMovements.length, 1);
  });

  test('applySyncedProducts preserves local-only fields and negative stock from sheet', () async {
    final controller = ShopController(storage: InMemoryInventoryStorage());
    await controller.initialize();
    final expiry = DateTime(2027, 5, 1);
    final product = await controller.addProduct(
      name: 'Plinth',
      category: 'Trim',
      sku: '111111',
      imagePath: '/local/img.jpg',
      costPrice: 500,
      sellPrice: 1000,
      stock: 10,
      expiryDate: expiry,
      purchaseCurrency: 'USD',
      purchaseForeignCost: 1.0,
      purchaseExchangeRate: 500,
    );
    await controller.attachBarcodeToProduct(product.id, '222222');

    final remoteUpdate = Product(
      id: product.id,
      name: 'Plinth Updated',
      category: 'Trim',
      sku: '111111',
      costPrice: 550,
      sellPrice: 1200,
      stock: -3,
      updatedAt: DateTime.now(),
    );

    await controller.applySyncedProducts(
      updatedProducts: [remoteUpdate],
      newProducts: const [],
    );

    final updated = controller.findProductById(product.id)!;
    expect(updated.name, 'Plinth Updated');
    expect(updated.sellPrice, 1200);
    expect(updated.stock, -3);
    expect(updated.imagePath, '/local/img.jpg');
    expect(updated.extraBarcodes, ['222222']);
    expect(updated.expiryDate, expiry);
    expect(updated.purchaseCurrency, 'USD');
    expect(updated.purchaseForeignCost, 1.0);
  });

  test('markAllCustomerDebtsPaid matches customer names case-insensitively', () async {
    final controller = ShopController(storage: InMemoryInventoryStorage());
    await controller.initialize();
    await controller.exitCashierMode('');
    final p = await controller.addProduct(
      name: 'Item',
      category: 'Cat',
      costPrice: 100,
      sellPrice: 500,
      stock: 10,
    );

    controller.addToCart(p.id, quantity: 1);
    await controller.completeSale(
      paymentMethod: PaymentMethod.postPay,
      customerName: 'Aidos',
    );
    controller.addToCart(p.id, quantity: 1);
    await controller.completeSale(
      paymentMethod: PaymentMethod.postPay,
      customerName: 'aidos',
    );

    expect(controller.debtors.length, 1);
    expect(controller.debtors.first.totalDebt, 1000);

    await controller.markAllCustomerDebtsPaid('Aidos');
    expect(controller.debtors, isEmpty);
  });

  test('receiveStock same-currency check is case-insensitive and deleteStockIn removes credit deposit expense', () async {
    final controller = ShopController(storage: InMemoryInventoryStorage());
    await controller.initialize();
    await controller.setCurrency(AppCurrency.kzt);
    final p = await controller.addProduct(
      name: 'Item',
      category: 'Cat',
      costPrice: 1000,
      sellPrice: 2000,
      stock: 5,
    );

    await controller.receiveStock(
      supplierName: 'Local Supplier',
      currencyCode: 'KZT',
      exchangeRate: 1,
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

    final afterReceive = controller.findProductById(p.id)!;
    expect(afterReceive.purchaseCurrency, isEmpty);
    expect(controller.expenses.length, 1);
    expect(controller.expenses.first.amount, 4000);

    await controller.deleteStockIn(controller.stockIns.first.id);
    expect(controller.expenses, isEmpty);
  });

  test('CatalogHealthService detects duplicate extraBarcodes', () {
    final now = DateTime.now();
    final p1 = Product(
      id: 'p1',
      name: 'A',
      category: 'C',
      sku: '111',
      extraBarcodes: const ['999'],
      costPrice: 10,
      sellPrice: 20,
      stock: 5,
      updatedAt: now,
    );
    final p2 = Product(
      id: 'p2',
      name: 'B',
      category: 'C',
      sku: '999',
      costPrice: 10,
      sellPrice: 20,
      stock: 5,
      updatedAt: now,
    );

    final issues = CatalogHealthService.analyze([p1, p2]);
    expect(
      issues.where((i) => i.type == CatalogHealthIssueType.duplicateBarcode).length,
      2,
    );
  });

  testWidgets('CurrencyRepriceSheet renders without bottom overflow when keyboard is open', (tester) async {
    final controller = ShopController(storage: InMemoryInventoryStorage());
    await controller.initialize();
    await controller.addProduct(
      name: 'Plinth USD',
      category: 'Trim',
      costPrice: 1000,
      sellPrice: 2000,
      stock: 5,
      purchaseCurrency: 'USD',
      purchaseForeignCost: 2,
      purchaseExchangeRate: 500,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 720),
            viewInsets: EdgeInsets.only(bottom: 340),
          ),
          child: Scaffold(
            body: CurrencyRepriceSheet(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  test('ShopController.initialize never hangs on loader if storage throws', () async {
    final ctrl = ShopController(storage: _FailingLoadStorage());
    await ctrl.initialize();
    expect(ctrl.isLoaded, isTrue);
    expect(ctrl.products, isEmpty);
  });

  test('Offline network errors are detected and formatted cleanly without raw SocketException', () {
    const rawSocketErr =
        'SocketException: Connection failed (OS Error: Network is unreachable, errno = 101), address = script.google.com, port = 443';
    expect(ShopController.isOfflineNetworkError(rawSocketErr), isTrue);
    expect(ShopController.isOfflineNetworkError('Failed host lookup: script.google.com'), isTrue);
    expect(ShopController.isOfflineNetworkError('HTTP 403: Forbidden'), isFalse);

    const ruStrings = AppStrings(AppLanguage.ru);
    final formatted = ShopController.formatSyncErrorMessage(rawSocketErr, ruStrings);
    expect(formatted, ruStrings.sheetSyncOfflineNotice);
    expect(formatted, isNot(contains('SocketException')));
  });

  testWidgets('ShiftClosingSheet cash withdrawal dialog closes without TextEditingController dispose crash', (tester) async {
    final controller = ShopController(storage: InMemoryInventoryStorage());
    await controller.initialize();
    await controller.setLanguage(AppLanguage.ru);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ShiftClosingSheet(controller: controller),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(controller.strings.cashWithdrawalBtn));
    await tester.pumpAndSettle();

    final fields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.at(0), '12500');
    await tester.enterText(fields.at(1), 'Инкассация');
    await tester.tap(find.text(controller.strings.confirm));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(controller.todayCashWithdrawalsTotal, 12500);
    expect(controller.cashDrawerMovements.length, 1);
    expect(controller.cashDrawerMovements.first.note, 'Инкассация');
  });

  test('Only Owner Mode can add or remove sellers when requireOwnerMode is true', () async {
    final controller = ShopController(storage: InMemoryInventoryStorage());
    await controller.initialize();
    expect(controller.cashierMode, isTrue);
    expect(controller.canManageSellers, isFalse);

    final blockedAdd = await controller.addSeller('Jason', requireOwnerMode: true);
    expect(blockedAdd, isFalse);
    expect(controller.sellers, isEmpty);

    await controller.exitCashierMode('');
    expect(controller.canManageSellers, isTrue);
    final allowedAdd = await controller.addSeller('Jason', requireOwnerMode: true);
    expect(allowedAdd, isTrue);
    expect(controller.sellers, ['Jason']);

    await controller.enterCashierMode();
    final blockedRemove = await controller.removeSeller('Jason', requireOwnerMode: true);
    expect(blockedRemove, isFalse);
    expect(controller.sellers, ['Jason']);

    await controller.exitCashierMode('');
    final allowedRemove = await controller.removeSeller('Jason', requireOwnerMode: true);
    expect(allowedRemove, isTrue);
    expect(controller.sellers, isEmpty);
  });

  testWidgets('PosScreen seller picker hides add/delete in cashier mode and shows in owner mode', (tester) async {
    final controller = ShopController(storage: InMemoryInventoryStorage());
    await controller.initialize();
    await controller.setLanguage(AppLanguage.ru);
    await controller.addSeller('Jason');

    await tester.pumpWidget(
      MaterialApp(
        home: PosScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Jason'));
    await tester.pumpAndSettle();
    expect(find.text(controller.strings.ownerOnlyManageSellersHint), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsNothing);
    expect(find.widgetWithText(FilledButton, controller.strings.addSellerBtn), findsNothing);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    await controller.exitCashierMode('');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Jason'));
    await tester.pumpAndSettle();
    expect(find.text(controller.strings.ownerOnlyManageSellersHint), findsNothing);
    expect(find.byIcon(Icons.delete_outline), findsOneWidget);
    expect(find.widgetWithText(FilledButton, controller.strings.addSellerBtn), findsOneWidget);
  });
}

class _FailingLoadStorage extends InMemoryInventoryStorage {
  @override
  Future<ShopDataSnapshot> load() async {
    throw StateError('Simulated SQLite corruption on reopen');
  }

  @override
  Future<({ShopDataSnapshot snapshot, DateTime savedAt})?>
      loadPreRestoreBackup() async {
    throw StateError('Simulated pre-restore read failure');
  }
}
