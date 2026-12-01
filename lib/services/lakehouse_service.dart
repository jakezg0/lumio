import 'dart:convert';
import 'dart:io';

import 'package:sqflite/sqflite.dart';

import '../l10n/app_strings.dart';
import '../models/expense.dart';
import '../models/lakehouse.dart';
import '../models/product.dart';
import '../models/sale.dart';
import '../models/stock_in.dart';
import 'inventory_storage.dart';

class LakehouseSqlException implements Exception {
  const LakehouseSqlException(this.message);
  final String message;

  @override
  String toString() => message;
}

class _ParsedExternalDataset {
  const _ParsedExternalDataset({
    required this.format,
    required this.columns,
    required this.columnTypes,
    required this.rows,
  });

  final String format;
  final List<String> columns;
  final Map<String, String> columnTypes;
  final List<Map<String, Object?>> rows;
}

class LakehouseService {
  LakehouseService({
    this.customRootDirectory,
    this.customArchiveDirectory,
    this.dbName = 'lumio_lakehouse.db',
    this.useSqlite = true,
  });

  final Directory? customRootDirectory;
  final Directory? customArchiveDirectory;
  final String dbName;
  final bool useSqlite;

  Database? _db;
  bool _sqliteUnavailable = false;
  LakehouseManifest? _manifest;
  DateTime? _lastSyncAt;

  // In-memory Silver + Gold + External tables mirror (also powers fallback SQL).
  final Map<String, List<Map<String, Object?>>> _tables = {};
  final Map<String, Map<String, String>> _tableColumns = {};
  final Map<String, String> _tableLayers = {};
  final Set<String> _viewNames = {};

  static const int maxResultRows = 500;

  static const List<String> _forbiddenSqlKeywords = [
    'DROP',
    'DELETE',
    'UPDATE',
    'INSERT',
    'REPLACE',
    'ALTER',
    'CREATE',
    'ATTACH',
    'DETACH',
    'PRAGMA',
    'VACUUM',
    'REINDEX',
    'TRIGGER',
  ];

  static String validateReadOnlySql(String rawSql) {
    final cleaned = rawSql.trim().replaceAll(RegExp(r';+\s*$'), '').trim();
    if (cleaned.isEmpty) {
      throw const LakehouseSqlException('SQL query is empty');
    }
    // Strip string literals before checking for semicolons or write keywords.
    final withoutStrings = cleaned
        .replaceAll(RegExp(r"'(?:''|[^'])*'"), "''")
        .replaceAll(RegExp(r'"(?:""|[^"])*"'), '""');

    if (withoutStrings.contains(';')) {
      throw const LakehouseSqlException(
        'Only a single read-only SELECT statement is allowed',
      );
    }

    final upper = withoutStrings.toUpperCase();
    if (!upper.startsWith('SELECT') && !upper.startsWith('WITH')) {
      throw const LakehouseSqlException(
        'Only read-only SELECT / WITH queries are allowed',
      );
    }

    for (final kw in _forbiddenSqlKeywords) {
      if (RegExp('\\b$kw\\b').hasMatch(upper)) {
        throw LakehouseSqlException(
          'Keyword "$kw" is blocked: Lakehouse SQL console is read-only',
        );
      }
    }
    return cleaned;
  }

  static List<LakehousePreset> presetsFor(AppStrings strings) {
    return [
      LakehousePreset(
        id: 'monthly_pnl',
        title: strings.lakePresetMonthlyPnl,
        subtitle: 'gold_monthly_pnl',
        sql: 'SELECT month_key, orders_count, ROUND(revenue, 0) AS revenue, '
            'ROUND(gross_profit, 0) AS gross_profit, ROUND(expenses, 0) AS expenses, '
            'ROUND(kaspi_commission, 0) AS kaspi_fee, ROUND(net_profit, 0) AS net_profit '
            'FROM gold_monthly_pnl ORDER BY month_key DESC LIMIT 24',
      ),
      LakehousePreset(
        id: 'daily_pnl',
        title: strings.lakePresetDailyPnl,
        subtitle: 'gold_daily_pnl',
        sql: 'SELECT date_key, orders_count, ROUND(revenue, 0) AS revenue, '
            'ROUND(gross_profit, 0) AS gross_profit, ROUND(expenses, 0) AS expenses, '
            'ROUND(net_profit, 0) AS net_profit, ROUND(avg_check, 0) AS avg_check '
            'FROM gold_daily_pnl ORDER BY date_key DESC LIMIT 30',
      ),
      LakehousePreset(
        id: 'channel_economics',
        title: strings.lakePresetChannelEcon,
        subtitle: 'gold_channel_economics',
        sql: 'SELECT channel, orders_count, ROUND(revenue, 0) AS revenue, '
            'ROUND(gross_profit, 0) AS gross_profit, ROUND(avg_check, 0) AS avg_check, '
            'ROUND(margin_pct, 1) AS margin_pct '
            'FROM gold_channel_economics ORDER BY revenue DESC',
      ),
      LakehousePreset(
        id: 'product_abc',
        title: strings.lakePresetProductAbc,
        subtitle: 'gold_product_abc',
        sql: 'SELECT abc_class, product_name, category, ROUND(qty_sold, 1) AS qty_sold, '
            'ROUND(revenue, 0) AS revenue, ROUND(profit, 0) AS profit, '
            'ROUND(margin_pct, 1) AS margin_pct, ROUND(current_stock, 1) AS stock '
            'FROM gold_product_abc ORDER BY revenue DESC LIMIT 50',
      ),
      LakehousePreset(
        id: 'category_perf',
        title: strings.lakePresetCategories,
        subtitle: 'gold_category_performance',
        sql: 'SELECT category, products_count, ROUND(qty_sold, 1) AS qty_sold, '
            'ROUND(revenue, 0) AS revenue, ROUND(profit, 0) AS profit, '
            'ROUND(margin_pct, 1) AS margin_pct '
            'FROM gold_category_performance ORDER BY revenue DESC',
      ),
      LakehousePreset(
        id: 'suppliers',
        title: strings.lakePresetSuppliers,
        subtitle: 'gold_supplier_analytics',
        sql: 'SELECT supplier_name, deliveries_count, ROUND(total_units, 1) AS units, '
            'ROUND(total_cost, 0) AS total_cost, ROUND(remaining_debt, 0) AS debt '
            'FROM gold_supplier_analytics ORDER BY total_cost DESC LIMIT 30',
      ),
      LakehousePreset(
        id: 'customer_ltv',
        title: strings.lakePresetCustomerLtv,
        subtitle: 'gold_customer_ltv',
        sql: 'SELECT customer_name, orders_count, ROUND(total_spent, 0) AS total_spent, '
            'ROUND(avg_check, 0) AS avg_check, ROUND(remaining_debt, 0) AS debt '
            'FROM gold_customer_ltv ORDER BY total_spent DESC LIMIT 30',
      ),
      LakehousePreset(
        id: 'seller_kpi',
        title: strings.lakePresetSellerKpi,
        subtitle: 'gold_seller_kpi',
        sql: 'SELECT seller_name, orders_count, ROUND(revenue, 0) AS revenue, '
            'ROUND(avg_check, 0) AS avg_check '
            'FROM gold_seller_kpi ORDER BY revenue DESC',
      ),
      LakehousePreset(
        id: 'bronze_catalog',
        title: strings.lakePresetRawCatalog,
        subtitle: 'lake_raw_files',
        category: 'bronze',
        sql: 'SELECT name, table_name, format, partition_key, row_count, '
            'raw_bytes, stored_bytes FROM lake_raw_files ORDER BY ingested_at DESC',
      ),
    ];
  }

  Directory resolveLakeRoot() {
    final custom = customRootDirectory;
    if (custom != null) {
      if (!custom.existsSync()) custom.createSync(recursive: true);
      return custom;
    }
    Directory root;
    if (Platform.isAndroid) {
      var pkg = 'com.example.flutter_application_1';
      try {
        final raw = File('/proc/self/cmdline').readAsStringSync();
        final clean = raw.split('\x00').first.split(':').first.trim();
        if (clean.isNotEmpty) pkg = clean;
      } catch (_) {}
      String? appDataRoot;
      for (final candidate in ['/data/user/0/$pkg', '/data/data/$pkg']) {
        if (Directory(candidate).existsSync()) {
          appDataRoot = candidate;
          break;
        }
      }
      root = appDataRoot != null
          ? Directory('$appDataRoot/files/small_shop_inventory/lumio_lake')
          : Directory('${Directory.systemTemp.path}/small_shop_inventory/lumio_lake');
    } else {
      final home =
          Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
      root = home != null && home.isNotEmpty
          ? Directory('$home/.small_shop_inventory/lumio_lake')
          : Directory('${Directory.systemTemp.path}/small_shop_inventory/lumio_lake');
    }
    if (!root.existsSync()) root.createSync(recursive: true);
    return root;
  }

  Directory? _resolveExportsArchiveDir() {
    if (customArchiveDirectory != null) return customArchiveDirectory;
    if (customRootDirectory != null) return null;
    if (Platform.isAndroid) {
      var pkg = 'com.example.flutter_application_1';
      try {
        final raw = File('/proc/self/cmdline').readAsStringSync();
        final clean = raw.split('\x00').first.split(':').first.trim();
        if (clean.isNotEmpty) pkg = clean;
      } catch (_) {}
      for (final candidate in ['/data/user/0/$pkg', '/data/data/$pkg']) {
        final dir = Directory('$candidate/files/small_shop_inventory/exports');
        if (dir.existsSync()) return dir;
      }
      return null;
    }
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    if (home != null && home.isNotEmpty) {
      final dir = Directory('$home/.small_shop_inventory/exports');
      if (dir.existsSync()) return dir;
    }
    return null;
  }

  static String _fnv1aHex(List<int> bytes) {
    var hash = 0x811c9dc5;
    for (final b in bytes) {
      hash ^= (b & 0xff);
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return '${bytes.length.toRadixString(16)}_${hash.toRadixString(16).padLeft(8, '0')}';
  }

  static String sanitizeSqlIdentifier(String raw, {String fallback = 'col'}) {
    var s = raw.trim().toLowerCase();
    // Transliterate common Cyrillic letters so table/column names stay clean SQL.
    const map = <String, String>{
      'а': 'a', 'б': 'b', 'в': 'v', 'г': 'g', 'д': 'd', 'е': 'e', 'ё': 'e',
      'ж': 'zh', 'з': 'z', 'и': 'i', 'й': 'y', 'к': 'k', 'л': 'l', 'м': 'm',
      'н': 'n', 'о': 'o', 'п': 'p', 'р': 'r', 'с': 's', 'т': 't', 'у': 'u',
      'ф': 'f', 'х': 'h', 'ц': 'ts', 'ч': 'ch', 'ш': 'sh', 'щ': 'sch',
      'ъ': '', 'ы': 'y', 'ь': '', 'э': 'e', 'ю': 'yu', 'я': 'ya',
      'ә': 'a', 'ғ': 'g', 'қ': 'q', 'ң': 'n', 'ө': 'o', 'ұ': 'u', 'ү': 'u',
      'һ': 'h', 'і': 'i',
    };
    final out = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (map.containsKey(ch)) {
        out.write(map[ch]);
      } else if (RegExp(r'[a-z0-9_]').hasMatch(ch)) {
        out.write(ch);
      } else {
        out.write('_');
      }
    }
    s = out.toString().replaceAll(RegExp(r'_+'), '_').replaceAll(RegExp(r'^_|_$'), '');
    if (s.isEmpty) s = fallback;
    if (RegExp(r'^[0-9]').hasMatch(s)) s = 'c_$s';
    if (s.length > 48) s = s.substring(0, 48);
    return s;
  }

  Future<void> _writeBytesAtomically(File target, List<int> bytes) async {
    if (!await target.parent.exists()) {
      await target.parent.create(recursive: true);
    }
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    if (await target.exists()) {
      await target.delete();
    }
    await tmp.rename(target.path);
  }

  Future<LakehouseManifest> _loadManifest() async {
    if (_manifest != null) return _manifest!;
    final root = resolveLakeRoot();
    final manifestFile = File('${root.path}/_delta_log/manifest.json');
    if (await manifestFile.exists()) {
      try {
        final raw = await manifestFile.readAsString();
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _manifest = LakehouseManifest.fromJson(
            Map<String, dynamic>.from(decoded),
          );
          return _manifest!;
        }
      } catch (_) {}
    }
    _manifest = LakehouseManifest(updatedAt: DateTime.now(), files: const []);
    return _manifest!;
  }

  Future<void> _saveManifest(LakehouseManifest manifest) async {
    _manifest = manifest;
    final root = resolveLakeRoot();
    final manifestFile = File('${root.path}/_delta_log/manifest.json');
    final bytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(manifest.toJson()),
    );
    await _writeBytesAtomically(manifestFile, bytes);
  }

  Future<Database?> _getAnalyticsDb() async {
    if (!useSqlite || _sqliteUnavailable) return null;
    if (_db != null && _db!.isOpen) return _db;
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) {
      _sqliteUnavailable = true;
      return null;
    }
    try {
      final dbDir = await getDatabasesPath();
      final dbPath = '$dbDir/$dbName';
      _db = await openDatabase(
        dbPath,
        version: 1,
        onConfigure: (db) async {
          await db.rawQuery('PRAGMA journal_mode = WAL');
          await db.rawQuery('PRAGMA synchronous = NORMAL');
        },
        onCreate: (db, version) async {
          await _createSilverAndGoldSchema(db);
        },
      );
      return _db;
    } catch (_) {
      _sqliteUnavailable = true;
      return null;
    }
  }

  Future<void> _createSilverAndGoldSchema(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS lake_sales (
        sale_id TEXT PRIMARY KEY,
        created_at TEXT NOT NULL,
        date_key TEXT NOT NULL,
        month_key TEXT NOT NULL,
        year INTEGER NOT NULL,
        hour INTEGER NOT NULL,
        payment_method TEXT NOT NULL,
        secondary_payment_method TEXT NOT NULL,
        channel TEXT NOT NULL,
        is_kaspi INTEGER NOT NULL,
        kaspi_order_code TEXT NOT NULL,
        customer_name TEXT NOT NULL,
        seller_name TEXT NOT NULL,
        subtotal REAL NOT NULL,
        discount REAL NOT NULL,
        total REAL NOT NULL,
        total_cost REAL NOT NULL,
        profit REAL NOT NULL,
        margin_pct REAL NOT NULL,
        paid_amount REAL NOT NULL,
        remaining_debt REAL NOT NULL,
        refunded_amount REAL NOT NULL,
        is_paid INTEGER NOT NULL,
        status TEXT NOT NULL,
        source_file TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_lake_sales_date ON lake_sales(date_key)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_lake_sales_month ON lake_sales(month_key)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_lake_sales_channel ON lake_sales(channel)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS lake_sale_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        sale_id TEXT NOT NULL,
        created_at TEXT NOT NULL,
        date_key TEXT NOT NULL,
        month_key TEXT NOT NULL,
        year INTEGER NOT NULL,
        product_id TEXT NOT NULL,
        product_name TEXT NOT NULL,
        category TEXT NOT NULL,
        sku TEXT NOT NULL,
        quantity REAL NOT NULL,
        unit_cost REAL NOT NULL,
        unit_price REAL NOT NULL,
        line_revenue REAL NOT NULL,
        line_cost REAL NOT NULL,
        line_profit REAL NOT NULL,
        channel TEXT NOT NULL,
        seller_name TEXT NOT NULL,
        customer_name TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_lake_items_product ON lake_sale_items(product_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_lake_items_cat ON lake_sale_items(category)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_lake_items_date ON lake_sale_items(date_key)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS lake_products (
        product_id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        category TEXT NOT NULL,
        sku TEXT NOT NULL,
        cost_price REAL NOT NULL,
        sell_price REAL NOT NULL,
        wholesale_price REAL NOT NULL,
        stock REAL NOT NULL,
        inventory_cost_value REAL NOT NULL,
        potential_revenue REAL NOT NULL,
        margin_pct REAL NOT NULL,
        kaspi_enabled INTEGER NOT NULL,
        kaspi_price REAL NOT NULL,
        status TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_lake_products_cat ON lake_products(category)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS lake_expenses (
        expense_id TEXT PRIMARY KEY,
        created_at TEXT NOT NULL,
        date_key TEXT NOT NULL,
        month_key TEXT NOT NULL,
        year INTEGER NOT NULL,
        title TEXT NOT NULL,
        category TEXT NOT NULL,
        amount REAL NOT NULL,
        is_owner_withdrawal INTEGER NOT NULL,
        is_kaspi_commission INTEGER NOT NULL,
        status TEXT NOT NULL,
        source_file TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_lake_expenses_month ON lake_expenses(month_key)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS lake_stock_ins (
        stock_in_id TEXT PRIMARY KEY,
        created_at TEXT NOT NULL,
        date_key TEXT NOT NULL,
        month_key TEXT NOT NULL,
        year INTEGER NOT NULL,
        supplier_name TEXT NOT NULL,
        currency_code TEXT NOT NULL,
        total_units REAL NOT NULL,
        total_cost REAL NOT NULL,
        paid_amount REAL NOT NULL,
        remaining_debt REAL NOT NULL,
        is_paid INTEGER NOT NULL,
        source_file TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_lake_stock_ins_sup ON lake_stock_ins(supplier_name)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS lake_stock_in_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        stock_in_id TEXT NOT NULL,
        created_at TEXT NOT NULL,
        supplier_name TEXT NOT NULL,
        product_id TEXT NOT NULL,
        product_name TEXT NOT NULL,
        quantity REAL NOT NULL,
        unit_cost REAL NOT NULL,
        line_cost REAL NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS lake_customers (
        customer_id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        phone TEXT NOT NULL,
        segment TEXT NOT NULL,
        note TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS lake_raw_files (
        file_id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        table_name TEXT NOT NULL,
        zone TEXT NOT NULL,
        entity_type TEXT NOT NULL,
        format TEXT NOT NULL,
        partition_key TEXT NOT NULL,
        relative_path TEXT NOT NULL,
        row_count INTEGER NOT NULL,
        raw_bytes INTEGER NOT NULL,
        stored_bytes INTEGER NOT NULL,
        ingested_at TEXT NOT NULL
      )
    ''');

    // Gold Layer Analytical Views
    await db.execute('DROP VIEW IF EXISTS gold_monthly_pnl');
    await db.execute('''
      CREATE VIEW gold_monthly_pnl AS
      WITH months AS (
        SELECT DISTINCT month_key FROM lake_sales WHERE status = 'active'
        UNION
        SELECT DISTINCT month_key FROM lake_expenses WHERE status = 'active' AND is_owner_withdrawal = 0
      ),
      s AS (
        SELECT
          month_key,
          COUNT(*) AS orders_count,
          SUM(total) AS revenue,
          SUM(total_cost) AS cost,
          SUM(profit) AS gross_profit
        FROM lake_sales
        WHERE status = 'active'
        GROUP BY month_key
      ),
      e AS (
        SELECT
          month_key,
          SUM(amount) AS expenses,
          SUM(CASE WHEN is_kaspi_commission = 1 THEN amount ELSE 0 END) AS kaspi_commission
        FROM lake_expenses
        WHERE status = 'active' AND is_owner_withdrawal = 0
        GROUP BY month_key
      )
      SELECT
        m.month_key AS month_key,
        COALESCE(s.orders_count, 0) AS orders_count,
        COALESCE(s.revenue, 0.0) AS revenue,
        COALESCE(s.cost, 0.0) AS cost,
        COALESCE(s.gross_profit, 0.0) AS gross_profit,
        COALESCE(e.expenses, 0.0) AS expenses,
        COALESCE(e.kaspi_commission, 0.0) AS kaspi_commission,
        COALESCE(s.gross_profit, 0.0) - COALESCE(e.expenses, 0.0) AS net_profit
      FROM months m
      LEFT JOIN s ON s.month_key = m.month_key
      LEFT JOIN e ON e.month_key = m.month_key
    ''');

    await db.execute('DROP VIEW IF EXISTS gold_daily_pnl');
    await db.execute('''
      CREATE VIEW gold_daily_pnl AS
      WITH days AS (
        SELECT DISTINCT date_key FROM lake_sales WHERE status = 'active'
        UNION
        SELECT DISTINCT date_key FROM lake_expenses WHERE status = 'active' AND is_owner_withdrawal = 0
      ),
      s AS (
        SELECT
          date_key,
          COUNT(*) AS orders_count,
          SUM(total) AS revenue,
          SUM(profit) AS gross_profit,
          AVG(total) AS avg_check
        FROM lake_sales
        WHERE status = 'active'
        GROUP BY date_key
      ),
      e AS (
        SELECT date_key, SUM(amount) AS expenses
        FROM lake_expenses
        WHERE status = 'active' AND is_owner_withdrawal = 0
        GROUP BY date_key
      )
      SELECT
        d.date_key AS date_key,
        COALESCE(s.orders_count, 0) AS orders_count,
        COALESCE(s.revenue, 0.0) AS revenue,
        COALESCE(s.gross_profit, 0.0) AS gross_profit,
        COALESCE(e.expenses, 0.0) AS expenses,
        COALESCE(s.gross_profit, 0.0) - COALESCE(e.expenses, 0.0) AS net_profit,
        COALESCE(s.avg_check, 0.0) AS avg_check
      FROM days d
      LEFT JOIN s ON s.date_key = d.date_key
      LEFT JOIN e ON e.date_key = d.date_key
    ''');

    await db.execute('DROP VIEW IF EXISTS gold_channel_economics');
    await db.execute('''
      CREATE VIEW gold_channel_economics AS
      SELECT
        channel,
        COUNT(*) AS orders_count,
        SUM(total) AS revenue,
        SUM(total_cost) AS cost,
        SUM(profit) AS gross_profit,
        AVG(total) AS avg_check,
        CASE WHEN SUM(total) > 0 THEN (SUM(profit) * 100.0 / SUM(total)) ELSE 0.0 END AS margin_pct
      FROM lake_sales
      WHERE status = 'active'
      GROUP BY channel
    ''');

    await db.execute('DROP VIEW IF EXISTS gold_product_abc');
    await db.execute('''
      CREATE VIEW gold_product_abc AS
      WITH prod_sales AS (
        SELECT
          i.product_id,
          MAX(i.product_name) AS product_name,
          MAX(i.category) AS category,
          SUM(i.quantity) AS qty_sold,
          SUM(i.line_revenue) AS revenue,
          SUM(i.line_profit) AS profit
        FROM lake_sale_items i
        INNER JOIN lake_sales s ON s.sale_id = i.sale_id
        WHERE s.status = 'active'
        GROUP BY i.product_id
      ),
      ranked AS (
        SELECT
          ps.product_id,
          COALESCE(p.name, ps.product_name) AS product_name,
          COALESCE(p.category, ps.category) AS category,
          ps.qty_sold,
          ps.revenue,
          ps.profit,
          COALESCE(p.stock, 0.0) AS current_stock,
          CASE WHEN ps.revenue > 0 THEN (ps.profit * 100.0 / ps.revenue) ELSE 0.0 END AS margin_pct,
          SUM(ps.revenue) OVER () AS total_rev,
          SUM(ps.revenue) OVER (ORDER BY ps.revenue DESC ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cum_rev
        FROM prod_sales ps
        LEFT JOIN lake_products p ON p.product_id = ps.product_id
      )
      SELECT
        CASE
          WHEN total_rev <= 0 THEN 'C'
          WHEN (cum_rev * 1.0 / total_rev) <= 0.80 THEN 'A'
          WHEN (cum_rev * 1.0 / total_rev) <= 0.95 THEN 'B'
          ELSE 'C'
        END AS abc_class,
        product_id,
        product_name,
        category,
        qty_sold,
        revenue,
        profit,
        margin_pct,
        current_stock
      FROM ranked
    ''');

    await db.execute('DROP VIEW IF EXISTS gold_category_performance');
    await db.execute('''
      CREATE VIEW gold_category_performance AS
      SELECT
        i.category AS category,
        COUNT(DISTINCT i.product_id) AS products_count,
        SUM(i.quantity) AS qty_sold,
        SUM(i.line_revenue) AS revenue,
        SUM(i.line_profit) AS profit,
        CASE WHEN SUM(i.line_revenue) > 0 THEN (SUM(i.line_profit) * 100.0 / SUM(i.line_revenue)) ELSE 0.0 END AS margin_pct
      FROM lake_sale_items i
      INNER JOIN lake_sales s ON s.sale_id = i.sale_id
      WHERE s.status = 'active'
      GROUP BY i.category
    ''');

    await db.execute('DROP VIEW IF EXISTS gold_supplier_analytics');
    await db.execute('''
      CREATE VIEW gold_supplier_analytics AS
      SELECT
        CASE WHEN TRIM(supplier_name) = '' THEN 'Не указан' ELSE supplier_name END AS supplier_name,
        COUNT(*) AS deliveries_count,
        SUM(total_units) AS total_units,
        SUM(total_cost) AS total_cost,
        SUM(paid_amount) AS paid_amount,
        SUM(remaining_debt) AS remaining_debt
      FROM lake_stock_ins
      GROUP BY CASE WHEN TRIM(supplier_name) = '' THEN 'Не указан' ELSE supplier_name END
    ''');

    await db.execute('DROP VIEW IF EXISTS gold_customer_ltv');
    await db.execute('''
      CREATE VIEW gold_customer_ltv AS
      SELECT
        CASE WHEN TRIM(customer_name) = '' THEN 'Без имени' ELSE customer_name END AS customer_name,
        COUNT(*) AS orders_count,
        SUM(total) AS total_spent,
        AVG(total) AS avg_check,
        SUM(remaining_debt) AS remaining_debt
      FROM lake_sales
      WHERE status = 'active'
      GROUP BY CASE WHEN TRIM(customer_name) = '' THEN 'Без имени' ELSE customer_name END
    ''');

    await db.execute('DROP VIEW IF EXISTS gold_seller_kpi');
    await db.execute('''
      CREATE VIEW gold_seller_kpi AS
      SELECT
        CASE WHEN TRIM(seller_name) = '' THEN 'Без продавца' ELSE seller_name END AS seller_name,
        COUNT(*) AS orders_count,
        SUM(total) AS revenue,
        AVG(total) AS avg_check
      FROM lake_sales
      WHERE status = 'active'
      GROUP BY CASE WHEN TRIM(seller_name) = '' THEN 'Без продавца' ELSE seller_name END
    ''');
  }

  static String _dateKey(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static String _monthKey(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    return '$y-$m';
  }

  static String _saleStatus(Sale s) {
    if (s.isTrashed) return 'trashed';
    if (s.isArchived) return 'archived';
    return 'active';
  }

  static String _productStatus(Product p) {
    if (p.isTrashed) return 'trashed';
    if (p.isArchived) return 'archived';
    return 'active';
  }

  /// Writes cheap gzipped Bronze partitions for [year] before operational
  /// compression so archived years remain queryable in SQL forever.
  Future<void> persistYearArchivePartition({
    required int year,
    required List<Sale> sales,
    required List<StockInRecord> stockIns,
  }) async {
    final root = resolveLakeRoot();
    final now = DateTime.now();
    final manifest = await _loadManifest();
    final existingById = {for (final f in manifest.files) f.id: f};

    if (sales.isNotEmpty) {
      final ndjson = sales.map((s) => jsonEncode(s.toJson())).join('\n');
      final rawBytes = utf8.encode(ndjson);
      final gzBytes = gzip.encode(rawBytes);
      final relPath = 'bronze/archives/sales_year=$year.ndjson.gz';
      await _writeBytesAtomically(File('${root.path}/$relPath'), gzBytes);
      final id = 'archive_sales_$year';
      existingById[id] = LakehouseRawFile(
        id: id,
        name: 'sales_year=$year.ndjson.gz',
        tableName: 'lake_sales',
        zone: 'bronze',
        entityType: 'sales_archive',
        format: 'ndjson.gz',
        partitionKey: 'year=$year',
        relativePath: relPath,
        rowCount: sales.length,
        rawBytes: rawBytes.length,
        storedBytes: gzBytes.length,
        contentHash: _fnv1aHex(rawBytes),
        ingestedAt: now,
        minDate: _dateKey(
          sales.map((s) => s.createdAt).reduce((a, b) => a.isBefore(b) ? a : b),
        ),
        maxDate: _dateKey(
          sales.map((s) => s.createdAt).reduce((a, b) => a.isAfter(b) ? a : b),
        ),
      );
    }

    if (stockIns.isNotEmpty) {
      final ndjson = stockIns.map((r) => jsonEncode(r.toJson())).join('\n');
      final rawBytes = utf8.encode(ndjson);
      final gzBytes = gzip.encode(rawBytes);
      final relPath = 'bronze/archives/stock_ins_year=$year.ndjson.gz';
      await _writeBytesAtomically(File('${root.path}/$relPath'), gzBytes);
      final id = 'archive_stock_ins_$year';
      existingById[id] = LakehouseRawFile(
        id: id,
        name: 'stock_ins_year=$year.ndjson.gz',
        tableName: 'lake_stock_ins',
        zone: 'bronze',
        entityType: 'stock_ins_archive',
        format: 'ndjson.gz',
        partitionKey: 'year=$year',
        relativePath: relPath,
        rowCount: stockIns.length,
        rawBytes: rawBytes.length,
        storedBytes: gzBytes.length,
        contentHash: _fnv1aHex(rawBytes),
        ingestedAt: now,
        minDate: _dateKey(
          stockIns
              .map((r) => r.createdAt)
              .reduce((a, b) => a.isBefore(b) ? a : b),
        ),
        maxDate: _dateKey(
          stockIns
              .map((r) => r.createdAt)
              .reduce((a, b) => a.isAfter(b) ? a : b),
        ),
      );
    }

    await _saveManifest(
      LakehouseManifest(
        updatedAt: now,
        files: existingById.values.toList(),
      ),
    );
  }

  /// Syncs live [snapshot] + cold archive partitions + external raw files into
  /// the Bronze file lake and refreshes Silver SQL tables & Gold views.
  Future<LakehouseSummary> syncFromSnapshot(ShopDataSnapshot snapshot) async {
    final root = resolveLakeRoot();
    final now = DateTime.now();
    final oldManifest = await _loadManifest();
    final oldById = {for (final f in oldManifest.files) f.id: f};
    final nextFiles = <String, LakehouseRawFile>{};

    // Preserve external files and explicit archive partitions.
    for (final f in oldManifest.files) {
      if (f.isExternal || f.entityType.endsWith('_archive')) {
        final diskFile = File('${root.path}/${f.relativePath}');
        if (await diskFile.exists()) {
          nextFiles[f.id] = f;
        }
      }
    }

    // Helper: write gzipped NDJSON partition only when content hash changed.
    Future<void> writePartition({
      required String id,
      required String name,
      required String tableName,
      required String entityType,
      required String partitionKey,
      required String relativePath,
      required int rowCount,
      required String rawText,
      String minDate = '',
      String maxDate = '',
    }) async {
      final rawBytes = utf8.encode(rawText);
      final hash = _fnv1aHex(rawBytes);
      final diskFile = File('${root.path}/$relativePath');
      final prev = oldById[id];
      if (prev != null &&
          prev.contentHash == hash &&
          await diskFile.exists()) {
        nextFiles[id] = prev;
        return;
      }
      final gzBytes = gzip.encode(rawBytes);
      await _writeBytesAtomically(diskFile, gzBytes);
      nextFiles[id] = LakehouseRawFile(
        id: id,
        name: name,
        tableName: tableName,
        zone: 'bronze',
        entityType: entityType,
        format: relativePath.endsWith('.json.gz') ? 'json.gz' : 'ndjson.gz',
        partitionKey: partitionKey,
        relativePath: relativePath,
        rowCount: rowCount,
        rawBytes: rawBytes.length,
        storedBytes: gzBytes.length,
        contentHash: hash,
        ingestedAt: now,
        minDate: minDate,
        maxDate: maxDate,
      );
    }

    // 1. Partition live sales by year/month into cheap Bronze .ndjson.gz files.
    final salesByMonth = <String, List<Sale>>{};
    for (final s in snapshot.sales) {
      salesByMonth.putIfAbsent(_monthKey(s.createdAt), () => []).add(s);
    }
    for (final entry in salesByMonth.entries) {
      final parts = entry.key.split('-');
      final y = parts[0];
      final m = parts[1];
      final items = entry.value;
      final ndjson = items.map((s) => jsonEncode(s.toJson())).join('\n');
      await writePartition(
        id: 'sales_${entry.key}',
        name: 'sales_$y-$m.ndjson.gz',
        tableName: 'lake_sales',
        entityType: 'sales',
        partitionKey: 'year=$y/month=$m',
        relativePath: 'bronze/sales/year=$y/month=$m.ndjson.gz',
        rowCount: items.length,
        rawText: ndjson,
        minDate: _dateKey(
          items.map((s) => s.createdAt).reduce((a, b) => a.isBefore(b) ? a : b),
        ),
        maxDate: _dateKey(
          items.map((s) => s.createdAt).reduce((a, b) => a.isAfter(b) ? a : b),
        ),
      );
    }

    // 2. Partition expenses by year/month.
    final expensesByMonth = <String, List<Expense>>{};
    for (final e in snapshot.expenses) {
      expensesByMonth.putIfAbsent(_monthKey(e.createdAt), () => []).add(e);
    }
    for (final entry in expensesByMonth.entries) {
      final parts = entry.key.split('-');
      final y = parts[0];
      final m = parts[1];
      final items = entry.value;
      final ndjson = items.map((e) => jsonEncode(e.toJson())).join('\n');
      await writePartition(
        id: 'expenses_${entry.key}',
        name: 'expenses_$y-$m.ndjson.gz',
        tableName: 'lake_expenses',
        entityType: 'expenses',
        partitionKey: 'year=$y/month=$m',
        relativePath: 'bronze/expenses/year=$y/month=$m.ndjson.gz',
        rowCount: items.length,
        rawText: ndjson,
      );
    }

    // 3. Partition stock-ins by year/month.
    final stockInsByMonth = <String, List<StockInRecord>>{};
    for (final r in snapshot.stockIns) {
      stockInsByMonth.putIfAbsent(_monthKey(r.createdAt), () => []).add(r);
    }
    for (final entry in stockInsByMonth.entries) {
      final parts = entry.key.split('-');
      final y = parts[0];
      final m = parts[1];
      final items = entry.value;
      final ndjson = items.map((r) => jsonEncode(r.toJson())).join('\n');
      await writePartition(
        id: 'stock_ins_${entry.key}',
        name: 'stock_ins_$y-$m.ndjson.gz',
        tableName: 'lake_stock_ins',
        entityType: 'stock_ins',
        partitionKey: 'year=$y/month=$m',
        relativePath: 'bronze/stock_ins/year=$y/month=$m.ndjson.gz',
        rowCount: items.length,
        rawText: ndjson,
      );
    }

    // 4. Products & Customers Bronze snapshots.
    if (snapshot.products.isNotEmpty) {
      await writePartition(
        id: 'products_latest',
        name: 'products_snapshot.json.gz',
        tableName: 'lake_products',
        entityType: 'products',
        partitionKey: 'latest',
        relativePath: 'bronze/products/snapshot_latest.json.gz',
        rowCount: snapshot.products.length,
        rawText: jsonEncode(snapshot.products.map((p) => p.toJson()).toList()),
      );
    }
    if (snapshot.customers.isNotEmpty) {
      await writePartition(
        id: 'customers_latest',
        name: 'customers_snapshot.json.gz',
        tableName: 'lake_customers',
        entityType: 'customers',
        partitionKey: 'latest',
        relativePath: 'bronze/customers/snapshot_latest.json.gz',
        rowCount: snapshot.customers.length,
        rawText: jsonEncode(snapshot.customers.map((c) => c.toJson()).toList()),
      );
    }

    // 5. Auto-discover cold year-end archive files (lumio_archive_YYYY.json).
    final mergedSalesById = <String, ({Sale sale, String sourceFile})>{
      for (final s in snapshot.sales)
        s.id: (sale: s, sourceFile: 'sales_${_monthKey(s.createdAt)}'),
    };
    final mergedStockInsById =
        <String, ({StockInRecord stockIn, String sourceFile})>{
      for (final r in snapshot.stockIns)
        r.id: (stockIn: r, sourceFile: 'stock_ins_${_monthKey(r.createdAt)}'),
    };

    // Load persisted Bronze archive partitions (from archiveAndCompressYear).
    for (final f in nextFiles.values.toList()) {
      if (f.entityType == 'sales_archive') {
        final diskFile = File('${root.path}/${f.relativePath}');
        if (await diskFile.exists()) {
          try {
            final text = utf8.decode(gzip.decode(await diskFile.readAsBytes()));
            for (final line in text.split('\n')) {
              final trimmed = line.trim();
              if (trimmed.isEmpty) continue;
              final sale = Sale.fromJson(
                Map<String, dynamic>.from(jsonDecode(trimmed) as Map),
              );
              mergedSalesById.putIfAbsent(
                sale.id,
                () => (sale: sale, sourceFile: f.name),
              );
            }
          } catch (_) {}
        }
      } else if (f.entityType == 'stock_ins_archive') {
        final diskFile = File('${root.path}/${f.relativePath}');
        if (await diskFile.exists()) {
          try {
            final text = utf8.decode(gzip.decode(await diskFile.readAsBytes()));
            for (final line in text.split('\n')) {
              final trimmed = line.trim();
              if (trimmed.isEmpty) continue;
              final rec = StockInRecord.fromJson(
                Map<String, dynamic>.from(jsonDecode(trimmed) as Map),
              );
              mergedStockInsById.putIfAbsent(
                rec.id,
                () => (stockIn: rec, sourceFile: f.name),
              );
            }
          } catch (_) {}
        }
      }
    }

    // Also scan cold exports/lumio_archive_*.json files without copying live DB.
    final exportsDir = _resolveExportsArchiveDir();
    if (exportsDir != null && await exportsDir.exists()) {
      await for (final entity in exportsDir.list()) {
        if (entity is! File) continue;
        final fileName = entity.uri.pathSegments.last;
        if (!fileName.startsWith('lumio_archive_') ||
            !fileName.endsWith('.json')) {
          continue;
        }
        try {
          final rawStr = await entity.readAsString();
          final decoded = jsonDecode(rawStr);
          if (decoded is! Map) continue;
          final rawSales = (decoded['sales'] as List?) ?? const [];
          final rawStockIns = (decoded['stockIns'] as List?) ?? const [];
          var importedRows = 0;
          for (final item in rawSales) {
            if (item is Map) {
              final sale = Sale.fromJson(Map<String, dynamic>.from(item));
              if (!mergedSalesById.containsKey(sale.id)) {
                mergedSalesById[sale.id] = (sale: sale, sourceFile: fileName);
                importedRows++;
              }
            }
          }
          for (final item in rawStockIns) {
            if (item is Map) {
              final rec = StockInRecord.fromJson(
                Map<String, dynamic>.from(item),
              );
              if (!mergedStockInsById.containsKey(rec.id)) {
                mergedStockInsById[rec.id] = (
                  stockIn: rec,
                  sourceFile: fileName,
                );
                importedRows++;
              }
            }
          }
          if (rawSales.isNotEmpty || rawStockIns.isNotEmpty) {
            final rawBytes = utf8.encode(rawStr);
            final id = 'cold_export_${sanitizeSqlIdentifier(fileName)}';
            nextFiles[id] = LakehouseRawFile(
              id: id,
              name: fileName,
              tableName: 'lake_sales',
              zone: 'bronze',
              entityType: 'cold_archive',
              format: 'json',
              partitionKey: fileName
                  .replaceAll('lumio_archive_', '')
                  .replaceAll('.json', ''),
              relativePath: entity.path,
              rowCount: importedRows > 0
                  ? importedRows
                  : rawSales.length + rawStockIns.length,
              rawBytes: rawBytes.length,
              storedBytes: rawBytes.length,
              contentHash: _fnv1aHex(rawBytes),
              ingestedAt: now,
            );
          }
        } catch (_) {}
      }
    }

    final manifest = LakehouseManifest(
      updatedAt: now,
      files: nextFiles.values.toList()
        ..sort((a, b) => b.ingestedAt.compareTo(a.ingestedAt)),
    );
    await _saveManifest(manifest);

    // 6. Build Silver normalized rows + Gold materialized tables in memory
    //    AND sync into analytical SQLite DB (`lumio_lakehouse.db`).
    await _rebuildSilverAndGold(
      snapshot: snapshot,
      manifest: manifest,
      mergedSales: mergedSalesById.values.toList(),
      mergedStockIns: mergedStockInsById.values.toList(),
    );

    _lastSyncAt = now;
    return currentSummary();
  }

  /// Schema-on-Read ingestion of ANY raw CSV, TSV, JSON, NDJSON, or Lumio
  /// archive text into Bronze (gzipped raw file) + instant SQL table `ext_*`.
  Future<LakehouseRawFile> ingestRawContent({
    required String fileName,
    required String rawContent,
    String? customTableName,
  }) async {
    final trimmed = rawContent.replaceFirst('\uFEFF', '').trim();
    if (trimmed.isEmpty) {
      throw const LakehouseSqlException('Raw content is empty');
    }

    final baseSlug = sanitizeSqlIdentifier(
      (customTableName != null && customTableName.trim().isNotEmpty)
          ? customTableName
          : fileName.replaceAll(RegExp(r'\.[^.]+$'), ''),
      fallback: 'table',
    );
    final tableName =
        baseSlug.startsWith('ext_') ? baseSlug : 'ext_$baseSlug';

    final parsed = _parseRawDataset(trimmed, fileName: fileName);
    if (parsed.columns.isEmpty) {
      throw const LakehouseSqlException(
        'Could not detect columns from raw file',
      );
    }

    final root = resolveLakeRoot();
    final now = DateTime.now();
    final rawBytes = utf8.encode(trimmed);
    final gzBytes = gzip.encode(rawBytes);
    final relPath = 'bronze/external/$tableName.${parsed.format}.gz';
    await _writeBytesAtomically(File('${root.path}/$relPath'), gzBytes);

    final entry = LakehouseRawFile(
      id: 'ext_$tableName',
      name: fileName.trim().isEmpty ? '$tableName.${parsed.format}' : fileName.trim(),
      tableName: tableName,
      zone: 'bronze',
      entityType: 'external',
      format: '${parsed.format}.gz',
      partitionKey: 'external',
      relativePath: relPath,
      rowCount: parsed.rows.length,
      rawBytes: rawBytes.length,
      storedBytes: gzBytes.length,
      contentHash: _fnv1aHex(rawBytes),
      ingestedAt: now,
      columns: parsed.columns,
      columnTypes: parsed.columnTypes,
      isExternal: true,
    );

    // Register in manifest.
    final oldManifest = await _loadManifest();
    final updatedFiles = [
      for (final f in oldManifest.files)
        if (f.id != entry.id) f,
      entry,
    ];
    final nextManifest = LakehouseManifest(
      updatedAt: now,
      files: updatedFiles,
    );
    await _saveManifest(nextManifest);

    // Load into Silver (in-memory + SQLite).
    await _materializeExternalTable(entry, parsed.rows);
    await _refreshRawFilesTable(nextManifest);

    _lastSyncAt = now;
    return entry;
  }

  Future<void> removeExternalFile(String fileId) async {
    final manifest = await _loadManifest();
    LakehouseRawFile? removed;
    final remaining = <LakehouseRawFile>[];
    for (final f in manifest.files) {
      if (f.id == fileId && f.isExternal) {
        removed = f;
      } else {
        remaining.add(f);
      }
    }
    if (removed == null) return;

    final root = resolveLakeRoot();
    final file = File('${root.path}/${removed.relativePath}');
    if (await file.exists()) {
      await file.delete();
    }

    _tables.remove(removed.tableName);
    _tableColumns.remove(removed.tableName);
    _tableLayers.remove(removed.tableName);

    final db = await _getAnalyticsDb();
    if (db != null) {
      await db.execute('DROP TABLE IF EXISTS "${removed.tableName}"');
    }

    final nextManifest = LakehouseManifest(
      updatedAt: DateTime.now(),
      files: remaining,
    );
    await _saveManifest(nextManifest);
    await _refreshRawFilesTable(nextManifest);
  }

  Future<void> _materializeExternalTable(
    LakehouseRawFile entry,
    List<Map<String, Object?>> rows,
  ) async {
    _tables[entry.tableName] = rows;
    _tableColumns[entry.tableName] = Map<String, String>.from(entry.columnTypes);
    _tableLayers[entry.tableName] = 'external';

    final db = await _getAnalyticsDb();
    if (db == null) return;

    await db.transaction((txn) async {
      await txn.execute('DROP TABLE IF EXISTS "${entry.tableName}"');
      final colDefs = entry.columns
          .map((c) => '"$c" ${entry.columnTypes[c] ?? 'TEXT'}')
          .join(', ');
      await txn.execute('CREATE TABLE "${entry.tableName}" ($colDefs)');
      final batch = txn.batch();
      for (final row in rows) {
        batch.insert(entry.tableName, row);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> _refreshRawFilesTable(LakehouseManifest manifest) async {
    final rawRows = manifest.files
        .map(
          (f) => <String, Object?>{
            'file_id': f.id,
            'name': f.name,
            'table_name': f.tableName,
            'zone': f.zone,
            'entity_type': f.entityType,
            'format': f.format,
            'partition_key': f.partitionKey,
            'relative_path': f.relativePath,
            'row_count': f.rowCount,
            'raw_bytes': f.rawBytes,
            'stored_bytes': f.storedBytes,
            'ingested_at': f.ingestedAt.toIso8601String(),
          },
        )
        .toList();
    _tables['lake_raw_files'] = rawRows;
    _tableLayers['lake_raw_files'] = 'bronze';
    _tableColumns['lake_raw_files'] = const {
      'file_id': 'TEXT',
      'name': 'TEXT',
      'table_name': 'TEXT',
      'zone': 'TEXT',
      'entity_type': 'TEXT',
      'format': 'TEXT',
      'partition_key': 'TEXT',
      'relative_path': 'TEXT',
      'row_count': 'INTEGER',
      'raw_bytes': 'INTEGER',
      'stored_bytes': 'INTEGER',
      'ingested_at': 'TEXT',
    };

    final db = await _getAnalyticsDb();
    if (db == null) return;
    await db.transaction((txn) async {
      await txn.delete('lake_raw_files');
      final batch = txn.batch();
      for (final row in rawRows) {
        batch.insert('lake_raw_files', row);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> _rebuildSilverAndGold({
    required ShopDataSnapshot snapshot,
    required LakehouseManifest manifest,
    required List<({Sale sale, String sourceFile})> mergedSales,
    required List<({StockInRecord stockIn, String sourceFile})> mergedStockIns,
  }) async {
    final productsById = {for (final p in snapshot.products) p.id: p};

    // 1. Silver: lake_products
    final productRows = <Map<String, Object?>>[
      for (final p in snapshot.products)
        {
          'product_id': p.id,
          'name': p.name,
          'category': p.category.trim().isEmpty ? 'General' : p.category.trim(),
          'sku': p.sku,
          'cost_price': p.costPrice,
          'sell_price': p.sellPrice,
          'wholesale_price': p.wholesalePrice,
          'stock': p.stock,
          'inventory_cost_value': p.inventoryValue,
          'potential_revenue': p.potentialRevenue,
          'margin_pct': p.marginPercent,
          'kaspi_enabled': p.kaspiEnabled ? 1 : 0,
          'kaspi_price': p.effectiveKaspiPrice(
            defaultMarkupPercent: snapshot.kaspiConfig.defaultMarkupPercent,
          ),
          'status': _productStatus(p),
          'updated_at': p.updatedAt.toIso8601String(),
        },
    ];

    // 2. Silver: lake_sales + lake_sale_items
    final saleRows = <Map<String, Object?>>[];
    final saleItemRows = <Map<String, Object?>>[];
    for (final entry in mergedSales) {
      final s = entry.sale;
      final isKaspi =
          s.paymentMethod == PaymentMethod.kaspiShop || s.isKaspiOrder;
      final channel = isKaspi
          ? 'Kaspi Магазин'
          : switch (s.paymentMethod) {
              PaymentMethod.cash => 'Наличные',
              PaymentMethod.kaspiQr => 'Kaspi QR',
              PaymentMethod.card => 'Карта',
              PaymentMethod.transfer => 'Перевод',
              PaymentMethod.postPay => 'В долг',
              PaymentMethod.kaspiShop => 'Kaspi Магазин',
            };
      final marginPct = s.total > 0 ? (s.profit / s.total * 100.0) : 0.0;
      final dKey = _dateKey(s.createdAt);
      final mKey = _monthKey(s.createdAt);
      final status = _saleStatus(s);

      saleRows.add({
        'sale_id': s.id,
        'created_at': s.createdAt.toIso8601String(),
        'date_key': dKey,
        'month_key': mKey,
        'year': s.createdAt.year,
        'hour': s.createdAt.hour,
        'payment_method': s.paymentMethod.name,
        'secondary_payment_method': s.secondaryPaymentMethod?.name ?? '',
        'channel': channel,
        'is_kaspi': isKaspi ? 1 : 0,
        'kaspi_order_code': s.externalOrderCode,
        'customer_name': s.customerName,
        'seller_name': s.sellerName,
        'subtotal': s.subtotal,
        'discount': s.discount,
        'total': s.total,
        'total_cost': s.totalCost,
        'profit': s.profit,
        'margin_pct': marginPct,
        'paid_amount': s.paidAmount,
        'remaining_debt': s.remainingDebt,
        'refunded_amount': s.refundedAmount,
        'is_paid': s.isPaid ? 1 : 0,
        'status': status,
        'source_file': entry.sourceFile,
      });

      for (final item in s.items) {
        final prod = productsById[item.productId];
        final cat = (prod != null && prod.category.trim().isNotEmpty)
            ? prod.category.trim()
            : 'General';
        saleItemRows.add({
          'sale_id': s.id,
          'created_at': s.createdAt.toIso8601String(),
          'date_key': dKey,
          'month_key': mKey,
          'year': s.createdAt.year,
          'product_id': item.productId,
          'product_name': item.productName,
          'category': cat,
          'sku': prod?.sku ?? '',
          'quantity': item.quantity,
          'unit_cost': item.unitCost,
          'unit_price': item.unitPrice,
          'line_revenue': item.lineTotal,
          'line_cost': item.lineCost,
          'line_profit': item.lineProfit,
          'channel': channel,
          'seller_name': s.sellerName,
          'customer_name': s.customerName,
        });
      }
    }

    // 3. Silver: lake_expenses
    final expenseRows = <Map<String, Object?>>[
      for (final e in snapshot.expenses)
        {
          'expense_id': e.id,
          'created_at': e.createdAt.toIso8601String(),
          'date_key': _dateKey(e.createdAt),
          'month_key': _monthKey(e.createdAt),
          'year': e.createdAt.year,
          'title': e.title,
          'category': e.category.code,
          'amount': e.amount,
          'is_owner_withdrawal':
              e.category == ExpenseCategory.ownerWithdrawal ? 1 : 0,
          'is_kaspi_commission':
              (e.linkedSaleId.trim().isNotEmpty ||
                      e.title.toLowerCase().contains('kaspi'))
                  ? 1
                  : 0,
          'status': e.isTrashed ? 'trashed' : 'active',
          'source_file': 'expenses_${_monthKey(e.createdAt)}',
        },
    ];

    // 4. Silver: lake_stock_ins + lake_stock_in_items
    final stockInRows = <Map<String, Object?>>[];
    final stockInItemRows = <Map<String, Object?>>[];
    for (final entry in mergedStockIns) {
      final r = entry.stockIn;
      stockInRows.add({
        'stock_in_id': r.id,
        'created_at': r.createdAt.toIso8601String(),
        'date_key': _dateKey(r.createdAt),
        'month_key': _monthKey(r.createdAt),
        'year': r.createdAt.year,
        'supplier_name': r.supplierName,
        'currency_code': r.currencyCode,
        'total_units': r.totalUnits,
        'total_cost': r.totalCost,
        'paid_amount': r.paidAmount,
        'remaining_debt': r.remainingDebt,
        'is_paid': r.isPaid ? 1 : 0,
        'source_file': entry.sourceFile,
      });
      for (final item in r.items) {
        stockInItemRows.add({
          'stock_in_id': r.id,
          'created_at': r.createdAt.toIso8601String(),
          'supplier_name': r.supplierName,
          'product_id': item.productId,
          'product_name': item.productName,
          'quantity': item.quantity,
          'unit_cost': item.unitCost,
          'line_cost': item.lineTotal,
        });
      }
    }

    // 5. Silver: lake_customers
    final customerRows = <Map<String, Object?>>[
      for (final c in snapshot.customers)
        {
          'customer_id': c.id,
          'name': c.name,
          'phone': c.phone,
          'segment': c.segment.name,
          'note': c.note,
          'created_at': c.createdAt.toIso8601String(),
        },
    ];

    // Populate in-memory Silver tables.
    _tables['lake_products'] = productRows;
    _tableLayers['lake_products'] = 'silver';
    _tableColumns['lake_products'] = const {
      'product_id': 'TEXT',
      'name': 'TEXT',
      'category': 'TEXT',
      'sku': 'TEXT',
      'cost_price': 'REAL',
      'sell_price': 'REAL',
      'wholesale_price': 'REAL',
      'stock': 'REAL',
      'inventory_cost_value': 'REAL',
      'potential_revenue': 'REAL',
      'margin_pct': 'REAL',
      'kaspi_enabled': 'INTEGER',
      'kaspi_price': 'REAL',
      'status': 'TEXT',
      'updated_at': 'TEXT',
    };

    _tables['lake_sales'] = saleRows;
    _tableLayers['lake_sales'] = 'silver';
    _tableColumns['lake_sales'] = const {
      'sale_id': 'TEXT',
      'created_at': 'TEXT',
      'date_key': 'TEXT',
      'month_key': 'TEXT',
      'year': 'INTEGER',
      'hour': 'INTEGER',
      'payment_method': 'TEXT',
      'secondary_payment_method': 'TEXT',
      'channel': 'TEXT',
      'is_kaspi': 'INTEGER',
      'kaspi_order_code': 'TEXT',
      'customer_name': 'TEXT',
      'seller_name': 'TEXT',
      'subtotal': 'REAL',
      'discount': 'REAL',
      'total': 'REAL',
      'total_cost': 'REAL',
      'profit': 'REAL',
      'margin_pct': 'REAL',
      'paid_amount': 'REAL',
      'remaining_debt': 'REAL',
      'refunded_amount': 'REAL',
      'is_paid': 'INTEGER',
      'status': 'TEXT',
      'source_file': 'TEXT',
    };

    _tables['lake_sale_items'] = saleItemRows;
    _tableLayers['lake_sale_items'] = 'silver';
    _tableColumns['lake_sale_items'] = const {
      'sale_id': 'TEXT',
      'created_at': 'TEXT',
      'date_key': 'TEXT',
      'month_key': 'TEXT',
      'year': 'INTEGER',
      'product_id': 'TEXT',
      'product_name': 'TEXT',
      'category': 'TEXT',
      'sku': 'TEXT',
      'quantity': 'REAL',
      'unit_cost': 'REAL',
      'unit_price': 'REAL',
      'line_revenue': 'REAL',
      'line_cost': 'REAL',
      'line_profit': 'REAL',
      'channel': 'TEXT',
      'seller_name': 'TEXT',
      'customer_name': 'TEXT',
    };

    _tables['lake_expenses'] = expenseRows;
    _tableLayers['lake_expenses'] = 'silver';
    _tableColumns['lake_expenses'] = const {
      'expense_id': 'TEXT',
      'created_at': 'TEXT',
      'date_key': 'TEXT',
      'month_key': 'TEXT',
      'year': 'INTEGER',
      'title': 'TEXT',
      'category': 'TEXT',
      'amount': 'REAL',
      'is_owner_withdrawal': 'INTEGER',
      'is_kaspi_commission': 'INTEGER',
      'status': 'TEXT',
      'source_file': 'TEXT',
    };

    _tables['lake_stock_ins'] = stockInRows;
    _tableLayers['lake_stock_ins'] = 'silver';
    _tableColumns['lake_stock_ins'] = const {
      'stock_in_id': 'TEXT',
      'created_at': 'TEXT',
      'date_key': 'TEXT',
      'month_key': 'TEXT',
      'year': 'INTEGER',
      'supplier_name': 'TEXT',
      'currency_code': 'TEXT',
      'total_units': 'REAL',
      'total_cost': 'REAL',
      'paid_amount': 'REAL',
      'remaining_debt': 'REAL',
      'is_paid': 'INTEGER',
      'source_file': 'TEXT',
    };

    _tables['lake_stock_in_items'] = stockInItemRows;
    _tableLayers['lake_stock_in_items'] = 'silver';
    _tableColumns['lake_stock_in_items'] = const {
      'stock_in_id': 'TEXT',
      'created_at': 'TEXT',
      'supplier_name': 'TEXT',
      'product_id': 'TEXT',
      'product_name': 'TEXT',
      'quantity': 'REAL',
      'unit_cost': 'REAL',
      'line_cost': 'REAL',
    };

    _tables['lake_customers'] = customerRows;
    _tableLayers['lake_customers'] = 'silver';
    _tableColumns['lake_customers'] = const {
      'customer_id': 'TEXT',
      'name': 'TEXT',
      'phone': 'TEXT',
      'segment': 'TEXT',
      'note': 'TEXT',
      'created_at': 'TEXT',
    };

    // Reload external raw Bronze files into Silver if not yet loaded in memory.
    final root = resolveLakeRoot();
    for (final f in manifest.files) {
      if (!f.isExternal) continue;
      if (_tables.containsKey(f.tableName)) continue;
      final diskFile = File('${root.path}/${f.relativePath}');
      if (!await diskFile.exists()) continue;
      try {
        final rawText = utf8.decode(gzip.decode(await diskFile.readAsBytes()));
        final parsed = _parseRawDataset(rawText, fileName: f.name);
        await _materializeExternalTable(f, parsed.rows);
      } catch (_) {}
    }

    // Build Gold materialized views in memory (exact parity with SQLite Views).
    _rebuildInMemoryGoldViews(
      saleRows: saleRows,
      saleItemRows: saleItemRows,
      productRows: productRows,
      expenseRows: expenseRows,
      stockInRows: stockInRows,
    );

    await _refreshRawFilesTable(manifest);

    // Sync into analytical SQLite DB (`lumio_lakehouse.db`) when available.
    final db = await _getAnalyticsDb();
    if (db != null) {
      await db.transaction((txn) async {
        await txn.delete('lake_products');
        await txn.delete('lake_sales');
        await txn.delete('lake_sale_items');
        await txn.delete('lake_expenses');
        await txn.delete('lake_stock_ins');
        await txn.delete('lake_stock_in_items');
        await txn.delete('lake_customers');

        final batch = txn.batch();
        for (final r in productRows) {
          batch.insert('lake_products', r);
        }
        for (final r in saleRows) {
          batch.insert('lake_sales', r);
        }
        for (final r in saleItemRows) {
          batch.insert('lake_sale_items', r);
        }
        for (final r in expenseRows) {
          batch.insert('lake_expenses', r);
        }
        for (final r in stockInRows) {
          batch.insert('lake_stock_ins', r);
        }
        for (final r in stockInItemRows) {
          batch.insert('lake_stock_in_items', r);
        }
        for (final r in customerRows) {
          batch.insert('lake_customers', r);
        }
        await batch.commit(noResult: true);
      });
    }
  }

  void _rebuildInMemoryGoldViews({
    required List<Map<String, Object?>> saleRows,
    required List<Map<String, Object?>> saleItemRows,
    required List<Map<String, Object?>> productRows,
    required List<Map<String, Object?>> expenseRows,
    required List<Map<String, Object?>> stockInRows,
  }) {
    final activeSales = saleRows.where((r) => r['status'] == 'active').toList();
    final activeSaleIds = {for (final s in activeSales) '${s['sale_id']}'};
    final activeBizExpenses = expenseRows
        .where(
          (r) => r['status'] == 'active' && (r['is_owner_withdrawal'] == 0),
        )
        .toList();
    final productById = {for (final p in productRows) '${p['product_id']}': p};

    // gold_monthly_pnl
    final months = <String>{
      for (final s in activeSales) '${s['month_key']}',
      for (final e in activeBizExpenses) '${e['month_key']}',
    }.toList()
      ..sort((a, b) => b.compareTo(a));
    final monthlyRows = <Map<String, Object?>>[];
    for (final m in months) {
      final ms = activeSales.where((s) => s['month_key'] == m);
      final me = activeBizExpenses.where((e) => e['month_key'] == m);
      final orders = ms.length;
      final rev = ms.fold<double>(0, (a, b) => a + _asDouble(b['total']));
      final cost = ms.fold<double>(0, (a, b) => a + _asDouble(b['total_cost']));
      final gp = ms.fold<double>(0, (a, b) => a + _asDouble(b['profit']));
      final exp = me.fold<double>(0, (a, b) => a + _asDouble(b['amount']));
      final kaspiFee = me
          .where((e) => e['is_kaspi_commission'] == 1)
          .fold<double>(0, (a, b) => a + _asDouble(b['amount']));
      monthlyRows.add({
        'month_key': m,
        'orders_count': orders,
        'revenue': rev,
        'cost': cost,
        'gross_profit': gp,
        'expenses': exp,
        'kaspi_commission': kaspiFee,
        'net_profit': gp - exp,
      });
    }
    _registerGoldView('gold_monthly_pnl', monthlyRows, const {
      'month_key': 'TEXT',
      'orders_count': 'INTEGER',
      'revenue': 'REAL',
      'cost': 'REAL',
      'gross_profit': 'REAL',
      'expenses': 'REAL',
      'kaspi_commission': 'REAL',
      'net_profit': 'REAL',
    });

    // gold_daily_pnl
    final days = <String>{
      for (final s in activeSales) '${s['date_key']}',
      for (final e in activeBizExpenses) '${e['date_key']}',
    }.toList()
      ..sort((a, b) => b.compareTo(a));
    final dailyRows = <Map<String, Object?>>[];
    for (final d in days) {
      final ds = activeSales.where((s) => s['date_key'] == d);
      final de = activeBizExpenses.where((e) => e['date_key'] == d);
      final orders = ds.length;
      final rev = ds.fold<double>(0, (a, b) => a + _asDouble(b['total']));
      final gp = ds.fold<double>(0, (a, b) => a + _asDouble(b['profit']));
      final exp = de.fold<double>(0, (a, b) => a + _asDouble(b['amount']));
      dailyRows.add({
        'date_key': d,
        'orders_count': orders,
        'revenue': rev,
        'gross_profit': gp,
        'expenses': exp,
        'net_profit': gp - exp,
        'avg_check': orders > 0 ? rev / orders : 0.0,
      });
    }
    _registerGoldView('gold_daily_pnl', dailyRows, const {
      'date_key': 'TEXT',
      'orders_count': 'INTEGER',
      'revenue': 'REAL',
      'gross_profit': 'REAL',
      'expenses': 'REAL',
      'net_profit': 'REAL',
      'avg_check': 'REAL',
    });

    // gold_channel_economics
    final byChannel = <String, List<Map<String, Object?>>>{};
    for (final s in activeSales) {
      byChannel.putIfAbsent('${s['channel']}', () => []).add(s);
    }
    final channelRows = <Map<String, Object?>>[];
    for (final entry in byChannel.entries) {
      final list = entry.value;
      final rev = list.fold<double>(0, (a, b) => a + _asDouble(b['total']));
      final cost =
          list.fold<double>(0, (a, b) => a + _asDouble(b['total_cost']));
      final gp = list.fold<double>(0, (a, b) => a + _asDouble(b['profit']));
      channelRows.add({
        'channel': entry.key,
        'orders_count': list.length,
        'revenue': rev,
        'cost': cost,
        'gross_profit': gp,
        'avg_check': list.isNotEmpty ? rev / list.length : 0.0,
        'margin_pct': rev > 0 ? gp * 100.0 / rev : 0.0,
      });
    }
    _registerGoldView('gold_channel_economics', channelRows, const {
      'channel': 'TEXT',
      'orders_count': 'INTEGER',
      'revenue': 'REAL',
      'cost': 'REAL',
      'gross_profit': 'REAL',
      'avg_check': 'REAL',
      'margin_pct': 'REAL',
    });

    // gold_product_abc
    final byProduct = <String, Map<String, Object?>>{};
    for (final i in saleItemRows) {
      if (!activeSaleIds.contains('${i['sale_id']}')) continue;
      final pid = '${i['product_id']}';
      final prev = byProduct[pid];
      final prod = productById[pid];
      final qty = _asDouble(i['quantity']);
      final rev = _asDouble(i['line_revenue']);
      final prof = _asDouble(i['line_profit']);
      if (prev == null) {
        byProduct[pid] = {
          'product_id': pid,
          'product_name': prod?['name'] ?? i['product_name'],
          'category': prod?['category'] ?? i['category'],
          'qty_sold': qty,
          'revenue': rev,
          'profit': prof,
          'current_stock': prod != null ? _asDouble(prod['stock']) : 0.0,
        };
      } else {
        prev['qty_sold'] = _asDouble(prev['qty_sold']) + qty;
        prev['revenue'] = _asDouble(prev['revenue']) + rev;
        prev['profit'] = _asDouble(prev['profit']) + prof;
      }
    }
    final prodSorted = byProduct.values.toList()
      ..sort((a, b) => _asDouble(b['revenue']).compareTo(_asDouble(a['revenue'])));
    final totalAbcRev = prodSorted.fold<double>(
      0,
      (a, b) => a + _asDouble(b['revenue']),
    );
    var cumRev = 0.0;
    final abcRows = <Map<String, Object?>>[];
    for (final r in prodSorted) {
      final rev = _asDouble(r['revenue']);
      final prof = _asDouble(r['profit']);
      cumRev += rev;
      final share = totalAbcRev > 0 ? cumRev / totalAbcRev : 1.0;
      final cls = totalAbcRev <= 0
          ? 'C'
          : (share <= 0.80 ? 'A' : (share <= 0.95 ? 'B' : 'C'));
      abcRows.add({
        'abc_class': cls,
        'product_id': r['product_id'],
        'product_name': r['product_name'],
        'category': r['category'],
        'qty_sold': r['qty_sold'],
        'revenue': rev,
        'profit': prof,
        'margin_pct': rev > 0 ? prof * 100.0 / rev : 0.0,
        'current_stock': r['current_stock'],
      });
    }
    _registerGoldView('gold_product_abc', abcRows, const {
      'abc_class': 'TEXT',
      'product_id': 'TEXT',
      'product_name': 'TEXT',
      'category': 'TEXT',
      'qty_sold': 'REAL',
      'revenue': 'REAL',
      'profit': 'REAL',
      'margin_pct': 'REAL',
      'current_stock': 'REAL',
    });

    // gold_category_performance
    final byCat = <String, ({Set<String> pids, double qty, double rev, double prof})>{};
    for (final i in saleItemRows) {
      if (!activeSaleIds.contains('${i['sale_id']}')) continue;
      final cat = '${i['category']}';
      final prev = byCat[cat] ??
          (pids: <String>{}, qty: 0.0, rev: 0.0, prof: 0.0);
      prev.pids.add('${i['product_id']}');
      byCat[cat] = (
        pids: prev.pids,
        qty: prev.qty + _asDouble(i['quantity']),
        rev: prev.rev + _asDouble(i['line_revenue']),
        prof: prev.prof + _asDouble(i['line_profit']),
      );
    }
    final catRows = <Map<String, Object?>>[
      for (final e in byCat.entries)
        {
          'category': e.key,
          'products_count': e.value.pids.length,
          'qty_sold': e.value.qty,
          'revenue': e.value.rev,
          'profit': e.value.prof,
          'margin_pct': e.value.rev > 0 ? e.value.prof * 100.0 / e.value.rev : 0.0,
        },
    ];
    _registerGoldView('gold_category_performance', catRows, const {
      'category': 'TEXT',
      'products_count': 'INTEGER',
      'qty_sold': 'REAL',
      'revenue': 'REAL',
      'profit': 'REAL',
      'margin_pct': 'REAL',
    });

    // gold_supplier_analytics
    final bySupplier = <String, List<Map<String, Object?>>>{};
    for (final r in stockInRows) {
      final rawName = '${r['supplier_name']}'.trim();
      final name = rawName.isEmpty ? 'Не указан' : rawName;
      bySupplier.putIfAbsent(name, () => []).add(r);
    }
    final supplierRows = <Map<String, Object?>>[
      for (final e in bySupplier.entries)
        {
          'supplier_name': e.key,
          'deliveries_count': e.value.length,
          'total_units': e.value
              .fold<double>(0, (a, b) => a + _asDouble(b['total_units'])),
          'total_cost': e.value
              .fold<double>(0, (a, b) => a + _asDouble(b['total_cost'])),
          'paid_amount': e.value
              .fold<double>(0, (a, b) => a + _asDouble(b['paid_amount'])),
          'remaining_debt': e.value
              .fold<double>(0, (a, b) => a + _asDouble(b['remaining_debt'])),
        },
    ];
    _registerGoldView('gold_supplier_analytics', supplierRows, const {
      'supplier_name': 'TEXT',
      'deliveries_count': 'INTEGER',
      'total_units': 'REAL',
      'total_cost': 'REAL',
      'paid_amount': 'REAL',
      'remaining_debt': 'REAL',
    });

    // gold_customer_ltv
    final byCustomer = <String, List<Map<String, Object?>>>{};
    for (final s in activeSales) {
      final rawName = '${s['customer_name']}'.trim();
      final name = rawName.isEmpty ? 'Без имени' : rawName;
      byCustomer.putIfAbsent(name, () => []).add(s);
    }
    final customerLtvRows = <Map<String, Object?>>[
      for (final e in byCustomer.entries)
        {
          'customer_name': e.key,
          'orders_count': e.value.length,
          'total_spent':
              e.value.fold<double>(0, (a, b) => a + _asDouble(b['total'])),
          'avg_check': e.value.isNotEmpty
              ? e.value.fold<double>(0, (a, b) => a + _asDouble(b['total'])) /
                  e.value.length
              : 0.0,
          'remaining_debt': e.value
              .fold<double>(0, (a, b) => a + _asDouble(b['remaining_debt'])),
        },
    ];
    _registerGoldView('gold_customer_ltv', customerLtvRows, const {
      'customer_name': 'TEXT',
      'orders_count': 'INTEGER',
      'total_spent': 'REAL',
      'avg_check': 'REAL',
      'remaining_debt': 'REAL',
    });

    // gold_seller_kpi
    final bySeller = <String, List<Map<String, Object?>>>{};
    for (final s in activeSales) {
      final rawName = '${s['seller_name']}'.trim();
      final name = rawName.isEmpty ? 'Без продавца' : rawName;
      bySeller.putIfAbsent(name, () => []).add(s);
    }
    final sellerRows = <Map<String, Object?>>[
      for (final e in bySeller.entries)
        {
          'seller_name': e.key,
          'orders_count': e.value.length,
          'revenue':
              e.value.fold<double>(0, (a, b) => a + _asDouble(b['total'])),
          'avg_check': e.value.isNotEmpty
              ? e.value.fold<double>(0, (a, b) => a + _asDouble(b['total'])) /
                  e.value.length
              : 0.0,
        },
    ];
    _registerGoldView('gold_seller_kpi', sellerRows, const {
      'seller_name': 'TEXT',
      'orders_count': 'INTEGER',
      'revenue': 'REAL',
      'avg_check': 'REAL',
    });
  }

  void _registerGoldView(
    String name,
    List<Map<String, Object?>> rows,
    Map<String, String> columns,
  ) {
    _tables[name] = rows;
    _tableColumns[name] = columns;
    _tableLayers[name] = 'gold';
    _viewNames.add(name);
  }

  /// Executes a validated read-only SQL query against the Lakehouse.
  Future<LakehouseQueryResult> executeSql(String rawSql) async {
    final sql = validateReadOnlySql(rawSql);
    final sw = Stopwatch()..start();

    final db = await _getAnalyticsDb();
    if (db != null) {
      try {
        final rawRows = await db.rawQuery(sql);
        sw.stop();
        final truncated = rawRows.length > maxResultRows;
        final limited = truncated ? rawRows.sublist(0, maxResultRows) : rawRows;
        final cols = limited.isNotEmpty
            ? limited.first.keys.toList()
            : const <String>[];
        return LakehouseQueryResult(
          sql: sql,
          columns: cols,
          rows: limited
              .map((r) => Map<String, Object?>.from(r))
              .toList(),
          elapsedMs: sw.elapsedMilliseconds,
          engine: 'SQLite Lakehouse',
          truncated: truncated,
          totalRowCount: rawRows.length,
        );
      } catch (e) {
        throw LakehouseSqlException('SQL error: $e');
      }
    }

    // Pure-Dart in-memory SQL fallback (used in headless tests / desktop).
    final result = _executeInMemorySql(sql);
    sw.stop();
    return LakehouseQueryResult(
      sql: sql,
      columns: result.columns,
      rows: result.rows,
      elapsedMs: sw.elapsedMilliseconds,
      engine: 'Lakehouse SQL Engine',
      truncated: result.truncated,
      totalRowCount: result.totalRowCount,
    );
  }

  LakehouseSummary currentSummary() {
    final manifest =
        _manifest ?? LakehouseManifest(updatedAt: DateTime.now(), files: const []);
    final schemas = <LakehouseTableSchema>[];
    final orderedNames = _tableColumns.keys.toList()
      ..sort((a, b) {
        int rank(String layer) => switch (layer) {
              'gold' => 0,
              'external' => 1,
              'silver' => 2,
              _ => 3,
            };
        final rA = rank(_tableLayers[a] ?? 'silver');
        final rB = rank(_tableLayers[b] ?? 'silver');
        if (rA != rB) return rA.compareTo(rB);
        return a.compareTo(b);
      });
    for (final name in orderedNames) {
      schemas.add(
        LakehouseTableSchema(
          name: name,
          layer: _tableLayers[name] ?? 'silver',
          rowCount: _tables[name]?.length ?? 0,
          columns: _tableColumns[name] ?? const {},
          isView: _viewNames.contains(name),
        ),
      );
    }
    final engine = (_db != null && _db!.isOpen)
        ? 'SQLite Lakehouse'
        : 'Lakehouse SQL Engine';
    return LakehouseSummary(
      manifest: manifest,
      schemas: schemas,
      engineName: engine,
      lastSyncAt: _lastSyncAt ?? manifest.updatedAt,
      lakeRootPath: resolveLakeRoot().path,
    );
  }

  // ---------------------------------------------------------------------------
  // Schema-on-Read Raw Parser (CSV / TSV / JSON / NDJSON)
  // ---------------------------------------------------------------------------

  static _ParsedExternalDataset _parseRawDataset(
    String rawText, {
    required String fileName,
  }) {
    final trimmed = rawText.trim();
    final lowerName = fileName.toLowerCase();

    // 1. JSON array or object (including Lumio backup / archive JSON)
    if (trimmed.startsWith('[') || trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is List) {
          return _buildFromMapList(decoded, format: 'json');
        }
        if (decoded is Map) {
          // If it's a wrapper object (e.g. {"sales": [...]} or {"data": [...]}),
          // pick the largest List of Maps automatically!
          List<dynamic>? bestList;
          for (final val in decoded.values) {
            if (val is List && val.isNotEmpty && val.first is Map) {
              if (bestList == null || val.length > bestList.length) {
                bestList = val;
              }
            }
          }
          if (bestList != null) {
            return _buildFromMapList(bestList, format: 'json');
          }
          return _buildFromMapList([decoded], format: 'json');
        }
      } catch (_) {
        // Might be NDJSON (multiple JSON objects separated by newlines)
      }
    }

    // 2. NDJSON / JSONL
    final lines = trimmed
        .split(RegExp(r'\r?\n'))
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isNotEmpty &&
        lines.first.startsWith('{') &&
        lines.first.endsWith('}')) {
      final objects = <dynamic>[];
      var allJson = true;
      for (final line in lines) {
        try {
          final obj = jsonDecode(line);
          if (obj is Map) {
            objects.add(obj);
          } else {
            allJson = false;
            break;
          }
        } catch (_) {
          allJson = false;
          break;
        }
      }
      if (allJson && objects.isNotEmpty) {
        return _buildFromMapList(objects, format: 'ndjson');
      }
    }

    // 3. Delimited text: TSV or CSV (auto-detect \t, ;, or ,)
    final headerLine = lines.first;
    final tabCount = '\t'.allMatches(headerLine).length;
    final semiCount = ';'.allMatches(headerLine).length;
    final commaCount = ','.allMatches(headerLine).length;
    final String delimiter;
    final String format;
    if (lowerName.endsWith('.tsv') ||
        (tabCount > 0 && tabCount >= semiCount && tabCount >= commaCount)) {
      delimiter = '\t';
      format = 'tsv';
    } else if (semiCount > commaCount) {
      delimiter = ';';
      format = 'csv';
    } else {
      delimiter = ',';
      format = 'csv';
    }

    final parsedRows = _parseDelimitedRows(trimmed, delimiter);
    if (parsedRows.isEmpty) {
      return const _ParsedExternalDataset(
        format: 'csv',
        columns: [],
        columnTypes: {},
        rows: [],
      );
    }

    final rawHeaders = parsedRows.first;
    final columns = <String>[];
    final used = <String>{};
    for (var i = 0; i < rawHeaders.length; i++) {
      var col = sanitizeSqlIdentifier(rawHeaders[i], fallback: 'col_${i + 1}');
      var suffix = 2;
      while (!used.add(col)) {
        col = '${sanitizeSqlIdentifier(rawHeaders[i], fallback: 'col')}_$suffix';
        suffix++;
      }
      columns.add(col);
    }

    final dataMatrix = parsedRows.skip(1).toList();
    final inferredTypes = <String, String>{};
    for (var c = 0; c < columns.length; c++) {
      inferredTypes[columns[c]] = _inferColumnType([
        for (final row in dataMatrix) c < row.length ? row[c] : '',
      ]);
    }

    final rows = <Map<String, Object?>>[];
    for (final rawRow in dataMatrix) {
      final map = <String, Object?>{};
      for (var c = 0; c < columns.length; c++) {
        final col = columns[c];
        final cell = c < rawRow.length ? rawRow[c].trim() : '';
        map[col] = _coerceValue(cell, inferredTypes[col] ?? 'TEXT');
      }
      rows.add(map);
    }

    return _ParsedExternalDataset(
      format: format,
      columns: columns,
      columnTypes: inferredTypes,
      rows: rows,
    );
  }

  static _ParsedExternalDataset _buildFromMapList(
    List<dynamic> list, {
    required String format,
  }) {
    final keyMap = <String, String>{}; // rawKey -> sanitizedSqlCol
    final columns = <String>[];
    final used = <String>{};

    for (final item in list) {
      if (item is! Map) continue;
      for (final key in item.keys) {
        final rawKey = '$key';
        if (keyMap.containsKey(rawKey)) continue;
        var col = sanitizeSqlIdentifier(rawKey, fallback: 'col_${columns.length + 1}');
        var suffix = 2;
        while (!used.add(col)) {
          col = '${sanitizeSqlIdentifier(rawKey, fallback: 'col')}_$suffix';
          suffix++;
        }
        keyMap[rawKey] = col;
        columns.add(col);
      }
    }

    final samplesByCol = <String, List<Object?>>{
      for (final c in columns) c: [],
    };
    for (final item in list) {
      if (item is! Map) continue;
      for (final entry in keyMap.entries) {
        final v = item[entry.key];
        samplesByCol[entry.value]!.add(v);
      }
    }

    final types = <String, String>{};
    for (final col in columns) {
      types[col] = _inferObjectColumnType(samplesByCol[col]!);
    }

    final rows = <Map<String, Object?>>[];
    for (final item in list) {
      if (item is! Map) continue;
      final row = <String, Object?>{};
      for (final entry in keyMap.entries) {
        final col = entry.value;
        final val = item[entry.key];
        row[col] = _coerceObjectValue(val, types[col] ?? 'TEXT');
      }
      rows.add(row);
    }

    return _ParsedExternalDataset(
      format: format,
      columns: columns,
      columnTypes: types,
      rows: rows,
    );
  }

  static List<List<String>> _parseDelimitedRows(String text, String delimiter) {
    final rows = <List<String>>[];
    var currentRow = <String>[];
    final currentCell = StringBuffer();
    var inQuotes = false;

    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < text.length && text[i + 1] == '"') {
            currentCell.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          currentCell.write(ch);
        }
      } else {
        if (ch == '"' && currentCell.isEmpty) {
          inQuotes = true;
        } else if (ch == delimiter) {
          currentRow.add(currentCell.toString());
          currentCell.clear();
        } else if (ch == '\r') {
          // ignore CR, handle on LF
        } else if (ch == '\n') {
          currentRow.add(currentCell.toString());
          currentCell.clear();
          if (currentRow.any((c) => c.trim().isNotEmpty)) {
            rows.add(currentRow);
          }
          currentRow = <String>[];
        } else {
          currentCell.write(ch);
        }
      }
    }
    currentRow.add(currentCell.toString());
    if (currentRow.any((c) => c.trim().isNotEmpty)) {
      rows.add(currentRow);
    }
    return rows;
  }

  static String _inferColumnType(List<String> values) {
    var hasAny = false;
    var allInt = true;
    var allNum = true;
    for (final raw in values) {
      final clean = raw.trim().replaceAll(' ', '').replaceAll(',', '.');
      if (clean.isEmpty) continue;
      hasAny = true;
      // Preserve long digit strings (barcodes/phones/IDs with leading 0) as TEXT.
      if ((clean.length >= 10 && RegExp(r'^\d+$').hasMatch(clean)) ||
          (clean.length > 1 && clean.startsWith('0') && !clean.contains('.'))) {
        return 'TEXT';
      }
      if (int.tryParse(clean) == null) {
        allInt = false;
      }
      if (double.tryParse(clean) == null) {
        allNum = false;
        break;
      }
    }
    if (!hasAny) return 'TEXT';
    if (allInt) return 'INTEGER';
    if (allNum) return 'REAL';
    return 'TEXT';
  }

  static String _inferObjectColumnType(List<Object?> values) {
    var hasAny = false;
    var allInt = true;
    var allNum = true;
    for (final val in values) {
      if (val == null) continue;
      if (val is int) {
        hasAny = true;
        continue;
      }
      if (val is double) {
        hasAny = true;
        allInt = false;
        continue;
      }
      if (val is bool) {
        hasAny = true;
        continue;
      }
      if (val is Map || val is List) {
        return 'TEXT';
      }
      final clean = '$val'.trim().replaceAll(' ', '').replaceAll(',', '.');
      if (clean.isEmpty) continue;
      hasAny = true;
      if ((clean.length >= 10 && RegExp(r'^\d+$').hasMatch(clean)) ||
          (clean.length > 1 && clean.startsWith('0') && !clean.contains('.'))) {
        return 'TEXT';
      }
      if (int.tryParse(clean) == null) allInt = false;
      if (double.tryParse(clean) == null) {
        allNum = false;
        break;
      }
    }
    if (!hasAny) return 'TEXT';
    if (allInt) return 'INTEGER';
    if (allNum) return 'REAL';
    return 'TEXT';
  }

  static Object? _coerceValue(String raw, String sqlType) {
    if (raw.isEmpty) return sqlType == 'TEXT' ? '' : 0;
    final clean = raw.replaceAll(' ', '').replaceAll(',', '.');
    if (sqlType == 'INTEGER') return int.tryParse(clean) ?? 0;
    if (sqlType == 'REAL') return double.tryParse(clean) ?? 0.0;
    return raw;
  }

  static Object? _coerceObjectValue(Object? val, String sqlType) {
    if (val == null) return sqlType == 'TEXT' ? '' : 0;
    if (val is Map || val is List) return jsonEncode(val);
    if (val is bool) return val ? 1 : 0;
    if (sqlType == 'INTEGER') {
      if (val is num) return val.toInt();
      return int.tryParse('$val'.trim().replaceAll(' ', '')) ?? 0;
    }
    if (sqlType == 'REAL') {
      if (val is num) return val.toDouble();
      return double.tryParse(
            '$val'.trim().replaceAll(' ', '').replaceAll(',', '.'),
          ) ??
          0.0;
    }
    return '$val';
  }

  // ---------------------------------------------------------------------------
  // Pure-Dart In-Memory SQL Evaluator (fallback when SQLite is unavailable)
  // Supports: SELECT <cols|aggregates|ROUND|AS>, FROM <table>, WHERE,
  //           GROUP BY, ORDER BY ASC|DESC, LIMIT, OFFSET
  // ---------------------------------------------------------------------------

  ({
    List<String> columns,
    List<Map<String, Object?>> rows,
    bool truncated,
    int totalRowCount,
  }) _executeInMemorySql(String sql) {
    final normalized = sql.replaceAll(RegExp(r'\s+'), ' ').trim();
    final match = RegExp(
      r'^SELECT\s+(.+?)\s+FROM\s+"?([a-zA-Z0-9_]+)"?'
      r'(?:\s+WHERE\s+(.+?))?'
      r'(?:\s+GROUP\s+BY\s+(.+?))?'
      r'(?:\s+ORDER\s+BY\s+(.+?))?'
      r'(?:\s+LIMIT\s+(\d+))?'
      r'(?:\s+OFFSET\s+(\d+))?$',
      caseSensitive: false,
    ).firstMatch(normalized);

    if (match == null) {
      throw const LakehouseSqlException(
        'Unsupported SQL syntax in fallback engine. Use: SELECT ... FROM <table> [WHERE ...] [GROUP BY ...] [ORDER BY ...] [LIMIT n]',
      );
    }

    final selectClause = match.group(1)!.trim();
    final tableName = match.group(2)!.trim();
    final whereClause = match.group(3)?.trim();
    final groupByClause = match.group(4)?.trim();
    final orderByClause = match.group(5)?.trim();
    final limit = match.group(6) != null ? int.tryParse(match.group(6)!) : null;
    final offset =
        match.group(7) != null ? int.tryParse(match.group(7)!) ?? 0 : 0;

    final sourceRows = _tables[tableName];
    if (sourceRows == null) {
      throw LakehouseSqlException('No such table or view: $tableName');
    }

    // 1. WHERE filter
    var filtered = whereClause == null
        ? List<Map<String, Object?>>.from(sourceRows)
        : sourceRows.where((row) => _evalWhere(row, whereClause)).toList();

    // 2. Parse SELECT items
    final selectItems = _splitTopLevelComma(selectClause);
    final hasAggregate = selectItems.any(
      (item) => RegExp(
        r'\b(COUNT|SUM|AVG|MIN|MAX)\s*\(',
        caseSensitive: false,
      ).hasMatch(item),
    );

    // 3. GROUP BY & Projection
    List<Map<String, Object?>> projected;
    List<String> outColumns;

    if (groupByClause != null || hasAggregate) {
      final groupCols = groupByClause == null
          ? const <String>[]
          : groupByClause
              .split(',')
              .map((c) => c.trim().replaceAll('"', ''))
              .where((c) => c.isNotEmpty)
              .toList();
      final groups = <String, List<Map<String, Object?>>>{};
      if (groupCols.isEmpty) {
        groups['__all__'] = filtered;
      } else {
        for (final row in filtered) {
          final key = groupCols.map((c) => '${row[c] ?? ''}').join('\u0001');
          groups.putIfAbsent(key, () => []).add(row);
        }
      }

      projected = <Map<String, Object?>>[];
      outColumns = <String>[];
      for (final item in selectItems) {
        final parsed = _parseSelectExpr(item);
        outColumns.add(parsed.alias);
      }

      for (final grpRows in groups.values) {
        if (grpRows.isEmpty && groupCols.isNotEmpty) continue;
        final outRow = <String, Object?>{};
        for (final item in selectItems) {
          final parsed = _parseSelectExpr(item);
          outRow[parsed.alias] = _evalGroupExpr(parsed.expr, grpRows);
        }
        projected.add(outRow);
      }
    } else if (selectClause == '*') {
      outColumns = _tableColumns[tableName]?.keys.toList() ??
          (filtered.isNotEmpty ? filtered.first.keys.toList() : const []);
      projected = filtered
          .map((r) => Map<String, Object?>.from(r))
          .toList();
    } else {
      outColumns = <String>[];
      final parsedItems = selectItems.map(_parseSelectExpr).toList();
      for (final p in parsedItems) {
        outColumns.add(p.alias);
      }
      projected = <Map<String, Object?>>[];
      for (final row in filtered) {
        final outRow = <String, Object?>{};
        for (final p in parsedItems) {
          outRow[p.alias] = _evalScalarExpr(p.expr, row);
        }
        projected.add(outRow);
      }
    }

    // 4. ORDER BY
    if (orderByClause != null && projected.isNotEmpty) {
      final orderSpecs = orderByClause.split(',').map((part) {
        final tokens = part.trim().split(RegExp(r'\s+'));
        final col = tokens.first.replaceAll('"', '');
        final desc =
            tokens.length > 1 && tokens[1].toUpperCase() == 'DESC';
        return (col: col, desc: desc);
      }).toList();

      projected.sort((a, b) {
        for (final spec in orderSpecs) {
          final va = a[spec.col];
          final vb = b[spec.col];
          final cmp = _compareValues(va, vb);
          if (cmp != 0) return spec.desc ? -cmp : cmp;
        }
        return 0;
      });
    }

    final totalCount = projected.length;
    if (offset > 0) {
      projected = offset >= projected.length
          ? <Map<String, Object?>>[]
          : projected.sublist(offset);
    }
    final effectiveLimit = limit ?? maxResultRows;
    final truncated = projected.length > effectiveLimit;
    if (truncated) {
      projected = projected.sublist(0, effectiveLimit);
    }

    return (
      columns: outColumns,
      rows: projected,
      truncated: truncated,
      totalRowCount: totalCount,
    );
  }

  static List<String> _splitTopLevelComma(String s) {
    final parts = <String>[];
    final buf = StringBuffer();
    var depth = 0;
    var inSingleQuote = false;
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == "'") {
        inSingleQuote = !inSingleQuote;
        buf.write(ch);
      } else if (!inSingleQuote && ch == '(') {
        depth++;
        buf.write(ch);
      } else if (!inSingleQuote && ch == ')') {
        depth--;
        buf.write(ch);
      } else if (!inSingleQuote && depth == 0 && ch == ',') {
        parts.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    if (buf.isNotEmpty) parts.add(buf.toString().trim());
    return parts;
  }

  static ({String expr, String alias}) _parseSelectExpr(String raw) {
    final asMatch = RegExp(
      r'^(.+?)\s+AS\s+"?([a-zA-Z0-9_]+)"?$',
      caseSensitive: false,
    ).firstMatch(raw.trim());
    if (asMatch != null) {
      return (expr: asMatch.group(1)!.trim(), alias: asMatch.group(2)!.trim());
    }
    final clean = raw.trim().replaceAll('"', '');
    return (expr: clean, alias: clean);
  }

  static Object? _evalScalarExpr(String expr, Map<String, Object?> row) {
    final roundMatch = RegExp(
      r'^ROUND\s*\(\s*(.+?)\s*(?:,\s*(\d+)\s*)?\)$',
      caseSensitive: false,
    ).firstMatch(expr);
    if (roundMatch != null) {
      final inner = _evalScalarExpr(roundMatch.group(1)!.trim(), row);
      final digits = int.tryParse(roundMatch.group(2) ?? '0') ?? 0;
      final val = _asDouble(inner);
      return double.parse(val.toStringAsFixed(digits));
    }
    final cleanCol = expr.replaceAll('"', '').trim();
    if (row.containsKey(cleanCol)) return row[cleanCol];
    final numVal = double.tryParse(cleanCol);
    if (numVal != null) return numVal;
    if (cleanCol.startsWith("'") && cleanCol.endsWith("'")) {
      return cleanCol.substring(1, cleanCol.length - 1);
    }
    return null;
  }

  static Object? _evalGroupExpr(
    String expr,
    List<Map<String, Object?>> grpRows,
  ) {
    final roundMatch = RegExp(
      r'^ROUND\s*\(\s*(.+?)\s*(?:,\s*(\d+)\s*)?\)$',
      caseSensitive: false,
    ).firstMatch(expr);
    if (roundMatch != null) {
      final inner = _evalGroupExpr(roundMatch.group(1)!.trim(), grpRows);
      final digits = int.tryParse(roundMatch.group(2) ?? '0') ?? 0;
      return double.parse(_asDouble(inner).toStringAsFixed(digits));
    }

    final aggMatch = RegExp(
      r'^(COUNT|SUM|AVG|MIN|MAX)\s*\(\s*(.+?)\s*\)$',
      caseSensitive: false,
    ).firstMatch(expr);
    if (aggMatch != null) {
      final fn = aggMatch.group(1)!.toUpperCase();
      final arg = aggMatch.group(2)!.trim().replaceAll('"', '');
      if (fn == 'COUNT') {
        if (arg == '*') return grpRows.length;
        return grpRows.where((r) => r[arg] != null && '${r[arg]}'.isNotEmpty).length;
      }
      if (grpRows.isEmpty) return 0.0;
      final vals = grpRows.map((r) => _asDouble(r[arg])).toList();
      return switch (fn) {
        'SUM' => vals.fold<double>(0, (a, b) => a + b),
        'AVG' => vals.fold<double>(0, (a, b) => a + b) / vals.length,
        'MIN' => vals.reduce((a, b) => a < b ? a : b),
        'MAX' => vals.reduce((a, b) => a > b ? a : b),
        _ => 0.0,
      };
    }

    if (grpRows.isEmpty) return null;
    return _evalScalarExpr(expr, grpRows.first);
  }

  static bool _evalWhere(Map<String, Object?> row, String clause) {
    final orParts = clause.split(RegExp(r'\s+OR\s+', caseSensitive: false));
    for (final orPart in orParts) {
      final andParts = orPart.split(RegExp(r'\s+AND\s+', caseSensitive: false));
      var allTrue = true;
      for (final cond in andParts) {
        if (!_evalSingleCondition(row, cond.trim())) {
          allTrue = false;
          break;
        }
      }
      if (allTrue) return true;
    }
    return false;
  }

  static bool _evalSingleCondition(Map<String, Object?> row, String cond) {
    final likeMatch = RegExp(
      r'''^"?([a-zA-Z0-9_]+)"?\s+LIKE\s+'(.*)'$''',
      caseSensitive: false,
    ).firstMatch(cond);
    if (likeMatch != null) {
      final col = likeMatch.group(1)!;
      final pattern = likeMatch.group(2)!;
      final val = '${row[col] ?? ''}'.toLowerCase();
      final regex = RegExp(
        '^${RegExp.escape(pattern.toLowerCase()).replaceAll('%', '.*').replaceAll('_', '.')}\$',
      );
      return regex.hasMatch(val);
    }

    final opMatch = RegExp(
      r'''^"?([a-zA-Z0-9_]+)"?\s*(=|!=|<>|>=|<=|>|<)\s*(.+)$''',
    ).firstMatch(cond);
    if (opMatch == null) return true;

    final col = opMatch.group(1)!;
    final op = opMatch.group(2)!;
    var rhsRaw = opMatch.group(3)!.trim();
    Object? rhs;
    if (rhsRaw.startsWith("'") && rhsRaw.endsWith("'")) {
      rhs = rhsRaw.substring(1, rhsRaw.length - 1);
    } else {
      rhs = double.tryParse(rhsRaw) ?? rhsRaw;
    }
    final lhs = row[col];
    final cmp = _compareValues(lhs, rhs);
    return switch (op) {
      '=' => cmp == 0,
      '!=' || '<>' => cmp != 0,
      '>' => cmp > 0,
      '>=' => cmp >= 0,
      '<' => cmp < 0,
      '<=' => cmp <= 0,
      _ => false,
    };
  }

  static int _compareValues(Object? a, Object? b) {
    if (a == null && b == null) return 0;
    if (a == null) return -1;
    if (b == null) return 1;
    final numA = a is num ? a.toDouble() : double.tryParse('$a');
    final numB = b is num ? b.toDouble() : double.tryParse('$b');
    if (numA != null && numB != null) {
      return numA.compareTo(numB);
    }
    return '$a'.toLowerCase().compareTo('$b'.toLowerCase());
  }

  static double _asDouble(Object? val) {
    if (val is num) return val.toDouble();
    return double.tryParse('${val ?? ''}'.trim().replaceAll(',', '.')) ?? 0.0;
  }

  Future<void> close() async {
    if (_db != null && _db!.isOpen) {
      await _db!.close();
    }
    _db = null;
  }
}
