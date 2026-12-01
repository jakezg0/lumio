import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_application_1/models/expense.dart';
import 'package:flutter_application_1/models/kaspi_config.dart';
import 'package:flutter_application_1/models/sale.dart';
import 'package:flutter_application_1/models/stock_in.dart';
import 'package:flutter_application_1/services/inventory_storage.dart';
import 'package:flutter_application_1/services/lakehouse_service.dart';
import 'package:flutter_application_1/state/shop_controller.dart';
import 'package:flutter_application_1/widgets/lakehouse_sheet.dart';

void main() {
  late Directory tempLakeDir;
  late Directory tempArchiveDir;

  setUp(() async {
    tempLakeDir = await Directory.systemTemp.createTemp('lumio_lake_test_');
    tempArchiveDir =
        await Directory.systemTemp.createTemp('lumio_archive_test_');
  });

  tearDown(() async {
    if (await tempLakeDir.exists()) {
      await tempLakeDir.delete(recursive: true);
    }
    if (await tempArchiveDir.exists()) {
      await tempArchiveDir.delete(recursive: true);
    }
  });

  Future<ShopController> buildController() async {
    final lake = LakehouseService(
      customRootDirectory: tempLakeDir,
      customArchiveDirectory: tempArchiveDir,
      useSqlite: false,
    );
    final controller = ShopController(
      storage: InMemoryInventoryStorage(),
      lakehouseService: lake,
    );
    await controller.initialize();
    return controller;
  }

  test('Bronze partitioning writes gzipped NDJSON + manifest and computes Gold P&L & ABC', () async {
    final controller = await buildController();
    await controller.updateKaspiConfig(
      const KaspiConfig(enabled: true, commissionPercent: 12),
    );
    final p1 = await controller.addProduct(
      name: 'Плинтус 80мм',
      category: 'Плинтусы',
      sku: 'SKU-100',
      costPrice: 1000,
      sellPrice: 2500,
      stock: 20,
      kaspiEnabled: true,
    );
    final p2 = await controller.addProduct(
      name: 'Клей ПВА',
      category: 'Клеи',
      sku: 'SKU-200',
      costPrice: 400,
      sellPrice: 800,
      stock: 15,
    );

    await controller.receiveStock(
      supplierName: 'ТОО СтройОпт',
      isCredit: true,
      paidAmount: 5000,
      items: [
        StockInItem(
          productId: p1.id,
          productName: p1.name,
          quantity: 10,
          unitCost: 1000,
        ),
      ],
    );

    await controller.addSeller('Алия');
    controller.addToCart(p1.id);
    controller.addToCart(p1.id);
    await controller.completeSale(
      paymentMethod: PaymentMethod.cash,
      customerName: 'Айдос',
    );

    controller.addToCart(p2.id);
    await controller.completeSale(
      paymentMethod: PaymentMethod.kaspiQr,
      customerName: 'Дана',
    );

    await controller.addExpense(
      title: 'Аренда',
      category: ExpenseCategory.rent,
      amount: 1000,
    );
    await controller.addExpense(
      title: 'Комиссия Kaspi #K-77 (12%)',
      category: ExpenseCategory.other,
      amount: 300,
    );
    // Owner withdrawal must NOT reduce net_profit in Gold P&L
    await controller.addExpense(
      title: 'На личные нужды',
      category: ExpenseCategory.ownerWithdrawal,
      amount: 9999,
    );

    final summary = await controller.syncLakehouse();
    expect(summary.bronzeFilesCount, greaterThanOrEqualTo(4));

    // Verify Bronze manifest & gzipped partition file exist on disk
    final manifestFile = File('${tempLakeDir.path}/_delta_log/manifest.json');
    expect(await manifestFile.exists(), isTrue);
    final salesPartition = summary.manifest.files
        .firstWhere((f) => f.entityType == 'sales');
    expect(salesPartition.format, 'ndjson.gz');
    expect(
      await File('${tempLakeDir.path}/${salesPartition.relativePath}').exists(),
      isTrue,
    );

    // Gold Monthly P&L query
    final pnl = await controller.runLakehouseSql(
      'SELECT month_key, orders_count, revenue, gross_profit, expenses, kaspi_commission, net_profit FROM gold_monthly_pnl',
    );
    expect(pnl.rows.length, 1);
    final row = pnl.rows.first;
    expect(row['orders_count'], 2);
    expect((row['revenue'] as num).toDouble(), closeTo(5800, 0.01));
    // Gross profit: 2*(2500-1000)=3000 + 1*(800-400)=400 => 3400
    expect((row['gross_profit'] as num).toDouble(), closeTo(3400, 0.01));
    // Business expenses: 5000 (stock-in paid) + 1000 (rent) + 300 (kaspi fee) = 6300 (ownerWithdrawal excluded!)
    expect((row['expenses'] as num).toDouble(), closeTo(6300, 0.01));
    expect((row['kaspi_commission'] as num).toDouble(), closeTo(300, 0.01));
    expect((row['net_profit'] as num).toDouble(), closeTo(3400 - 6300, 0.01));

    // Gold Product ABC query
    final abc = await controller.runLakehouseSql(
      'SELECT abc_class, product_name, revenue FROM gold_product_abc ORDER BY revenue DESC',
    );
    expect(abc.rows.length, 2);
    expect(abc.rows.first['product_name'], 'Плинтус 80мм');
    expect((abc.rows.first['revenue'] as num).toDouble(), closeTo(5000, 0.01));

    // Gold Supplier Analytics query
    final sup = await controller.runLakehouseSql(
      'SELECT supplier_name, total_cost, remaining_debt FROM gold_supplier_analytics',
    );
    expect(sup.rows.length, 1);
    expect(sup.rows.first['supplier_name'], 'ТОО СтройОпт');
    expect((sup.rows.first['total_cost'] as num).toDouble(), closeTo(10000, 0.01));
    expect((sup.rows.first['remaining_debt'] as num).toDouble(), closeTo(5000, 0.01));

    // Gold Seller KPI query
    final sellers = await controller.runLakehouseSql(
      'SELECT seller_name, orders_count, revenue FROM gold_seller_kpi',
    );
    expect(sellers.rows.first['seller_name'], 'Алия');
    expect(sellers.rows.first['orders_count'], 2);

    // Silver Products: kaspi_price must be a numeric value (never a Closure)
    final lakeProds = await controller.runLakehouseSql(
      "SELECT sku, kaspi_price FROM lake_products WHERE sku = 'SKU-100'",
    );
    expect(lakeProds.rows.length, 1);
    expect(lakeProds.rows.first['kaspi_price'], isA<num>());
    expect((lakeProds.rows.first['kaspi_price'] as num).toDouble(), closeTo(2500, 0.01));
  });

  test('Schema-on-Read ingests raw CSV and NDJSON into queryable SQL tables without manual mapping', () async {
    final controller = await buildController();

    // 1. Raw semicolon CSV with Russian headers (e.g., supplier price list / Kaspi report)
    const rawCsv = 'Товар;Категория;Цена;Количество\n'
        'Плинтус Белый;Плинтусы;2500;4\n'
        'Плинтус Серый;Плинтусы;2700;2\n'
        'Клей Титан;Клеи;1200;10\n';

    final csvEntry = await controller.ingestRawDataToLakehouse(
      fileName: 'kaspi_report.csv',
      rawContent: rawCsv,
      customTableName: 'kaspi_oct',
    );
    expect(csvEntry.tableName, 'ext_kaspi_oct');
    expect(csvEntry.rowCount, 3);
    expect(csvEntry.columnTypes['tsena'], 'INTEGER');
    expect(csvEntry.columnTypes['kolichestvo'], 'INTEGER');
    expect(csvEntry.columnTypes['tovar'], 'TEXT');

    // Immediately run GROUP BY SQL on raw ingested CSV table!
    final grouped = await controller.runLakehouseSql(
      'SELECT kategoriya, COUNT(*) AS cnt, SUM(kolichestvo) AS total_qty '
      'FROM ext_kaspi_oct GROUP BY kategoriya ORDER BY total_qty DESC',
    );
    expect(grouped.rows.length, 2);
    expect(grouped.rows.first['kategoriya'], 'Клеи');
    expect((grouped.rows.first['total_qty'] as num).toInt(), 10);
    expect(grouped.rows[1]['kategoriya'], 'Плинтусы');
    expect((grouped.rows[1]['cnt'] as num).toInt(), 2);

    // 2. Raw NDJSON ingestion
    const rawNdjson = '{"sku":"4601112223334","city":"Almaty","amount":12500.5}\n'
        '{"sku":"4601112223335","city":"Astana","amount":8400.0}\n';
    final ndjsonEntry = await controller.ingestRawDataToLakehouse(
      fileName: 'orders_dump.ndjson',
      rawContent: rawNdjson,
      customTableName: 'kaspi_ndjson',
    );
    expect(ndjsonEntry.tableName, 'ext_kaspi_ndjson');
    expect(ndjsonEntry.columnTypes['sku'], 'TEXT'); // 13-digit barcode kept as TEXT!
    expect(ndjsonEntry.columnTypes['amount'], 'REAL');

    final filtered = await controller.runLakehouseSql(
      "SELECT sku, amount FROM ext_kaspi_ndjson WHERE city = 'Almaty'",
    );
    expect(filtered.rows.length, 1);
    expect(filtered.rows.first['sku'], '4601112223334');
    expect((filtered.rows.first['amount'] as num).toDouble(), closeTo(12500.5, 0.01));

    // Export TSV & CSV from query result
    expect(filtered.toTsv(), contains('sku\tamount'));
    expect(filtered.toCsv(), contains('4601112223334'));

    // Removing external file drops it from Bronze + Silver
    await controller.removeLakehouseExternalFile(ndjsonEntry.id);
    expect(
      () => controller.runLakehouseSql('SELECT * FROM ext_kaspi_ndjson'),
      throwsA(isA<LakehouseSqlException>()),
    );
  });

  test('Cold year-end archive files are automatically discoverable and SQL-queryable without restoring live DB', () async {
    // Write a cold archive file `lumio_archive_2023.json` into exports dir
    final archiveSale = Sale(
      id: 'sal_2023_cold_1',
      items: const [
        SaleItem(
          productId: 'p_old',
          productName: 'Старый хит 2023',
          quantity: 3,
          unitCost: 1000,
          unitPrice: 2000,
        ),
      ],
      paymentMethod: PaymentMethod.cash,
      customerName: 'Архивный клиент',
      createdAt: DateTime(2023, 5, 14, 15, 30),
    );
    final archiveFile = File('${tempArchiveDir.path}/lumio_archive_2023.json');
    await archiveFile.writeAsString(
      jsonEncode({
        'year': 2023,
        'sales': [archiveSale.toJson()],
        'stockIns': const [],
      }),
    );

    final controller = await buildController();
    // Live POS sales remain empty!
    expect(controller.sales, isEmpty);

    await controller.syncLakehouse();

    // Yet SQL Lakehouse queries the cold 2023 archive seamlessly!
    final res = await controller.runLakehouseSql(
      'SELECT month_key, revenue, gross_profit FROM gold_monthly_pnl WHERE month_key = \'2023-05\'',
    );
    expect(res.rows.length, 1);
    expect((res.rows.first['revenue'] as num).toDouble(), closeTo(6000, 0.01));
    expect((res.rows.first['gross_profit'] as num).toDouble(), closeTo(3000, 0.01));
    // Live POS still completely untouched
    expect(controller.sales, isEmpty);
  });

  test('Read-only SQL guard blocks mutating statements and SQL injection attempts', () {
    expect(
      () => LakehouseService.validateReadOnlySql('DROP TABLE lake_sales'),
      throwsA(isA<LakehouseSqlException>()),
    );
    expect(
      () => LakehouseService.validateReadOnlySql('DELETE FROM lake_sales'),
      throwsA(isA<LakehouseSqlException>()),
    );
    expect(
      () => LakehouseService.validateReadOnlySql(
        'SELECT * FROM lake_sales; DROP TABLE lake_sales',
      ),
      throwsA(isA<LakehouseSqlException>()),
    );
    expect(
      () => LakehouseService.validateReadOnlySql('UPDATE lake_sales SET total = 0'),
      throwsA(isA<LakehouseSqlException>()),
    );
    expect(
      LakehouseService.validateReadOnlySql('  SELECT * FROM gold_monthly_pnl; '),
      'SELECT * FROM gold_monthly_pnl',
    );
  });

  testWidgets('LakehouseSheet renders without overflow on small phone with open keyboard', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(360, 720);
    tester.view.viewInsets = const FakeViewPadding(bottom: 340);
    addTearDown(tester.view.reset);

    final controller = await buildController();
    final p = await controller.addProduct(
      name: 'Товар Lakehouse',
      category: 'Тест',
      costPrice: 500,
      sellPrice: 1200,
      stock: 5,
    );
    controller.addToCart(p.id);
    await controller.completeSale(paymentMethod: PaymentMethod.cash);
    await tester.runAsync(() => controller.syncLakehouse());

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () {
                showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  useSafeArea: true,
                  builder: (_) => LakehouseSheet(controller: controller),
                );
              },
              child: const Text('OPEN'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('OPEN'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Switch to Bronze tab and Schema tab with open keyboard
    final strings = controller.strings;
    await tester.tap(find.textContaining(strings.lakeTabBronze));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.textContaining(strings.lakeTabSchema));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  test('SQLite batch.insert type & schema guard: all Silver, Bronze, and External rows use only valid SQLite primitives and declared columns', () async {
    final controller = await buildController();
    await controller.updateKaspiConfig(
      const KaspiConfig(
        enabled: true,
        defaultMarkupPercent: 10,
        commissionPercent: 12,
      ),
    );
    final p = await controller.addProduct(
      name: 'Плинтус 80мм',
      category: 'Плинтусы',
      sku: 'SKU-TYPE-1',
      costPrice: 1000,
      sellPrice: 2500,
      stock: 15,
      kaspiEnabled: true,
    );
    await controller.addCustomer(
      name: 'Айдос',
      phone: '+77015551122',
    );
    await controller.receiveStock(
      supplierName: 'ТОО СтройОпт',
      isCredit: true,
      paidAmount: 2000,
      items: [
        StockInItem(
          productId: p.id,
          productName: p.name,
          quantity: 5,
          unitCost: 1000,
        ),
      ],
    );
    controller.addToCart(p.id);
    await controller.completeSale(
      paymentMethod: PaymentMethod.cash,
      customerName: 'Айдос',
    );
    await controller.addExpense(
      title: 'Аренда',
      category: ExpenseCategory.rent,
      amount: 5000,
    );

    final summary = await controller.syncLakehouse();
    // Also ingest raw JSON containing booleans, nulls, and nested maps/lists
    // to ensure Schema-on-Read coerces everything to SQLite-safe primitives.
    final extEntry = await controller.ingestRawDataToLakehouse(
      fileName: 'mixed_types.json',
      rawContent: jsonEncode([
        {
          'sku': '4601112223334',
          'flag': true,
          'price': 1990.5,
          'qty': 3,
          'meta': {'nested': true},
          'empty': null,
        },
      ]),
      customTableName: 'type_guard',
    );

    final updatedSummary = controller.lakehouseSummary ?? summary;
    final schemaByTable = {
      for (final s in updatedSummary.schemas) s.name: s,
    };

    final tablesToVerify = [
      'lake_products',
      'lake_sales',
      'lake_sale_items',
      'lake_expenses',
      'lake_stock_ins',
      'lake_stock_in_items',
      'lake_customers',
      'lake_raw_files',
      extEntry.tableName,
    ];

    for (final table in tablesToVerify) {
      final schema = schemaByTable[table];
      expect(schema, isNotNull, reason: 'Missing schema for $table');
      final res = await controller.runLakehouseSql('SELECT * FROM $table');
      expect(res.rows, isNotEmpty, reason: '$table should contain rows');

      for (final row in res.rows) {
        for (final entry in row.entries) {
          final col = entry.key;
          final val = entry.value;
          final declaredType = schema!.columns[col];
          expect(
            declaredType,
            isNotNull,
            reason: '$table.$col is not declared in SQLite schema',
          );
          // sqflite batch.insert only accepts null, int, double, String, Uint8List
          expect(
            val == null || val is int || val is double || val is String,
            isTrue,
            reason:
                '$table.$col has unsupported SQLite type ${val.runtimeType} ($val)',
          );
          if (val is double) {
            expect(
              val.isFinite,
              isTrue,
              reason: '$table.$col must be finite, got $val',
            );
          }
          if (val != null) {
            if (declaredType == 'INTEGER') {
              expect(val, isA<int>(), reason: '$table.$col expects INTEGER');
            } else if (declaredType == 'REAL') {
              expect(val, isA<num>(), reason: '$table.$col expects REAL');
            } else if (declaredType == 'TEXT') {
              expect(val, isA<String>(), reason: '$table.$col expects TEXT');
            }
          }
        }
      }
    }
  });
}
