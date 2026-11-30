import 'dart:convert';
import 'dart:io';

import '../l10n/app_strings.dart';
import '../models/cash_drawer_movement.dart';
import '../models/customer.dart';
import '../models/expense.dart';
import '../models/kaspi_config.dart';
import '../models/product.dart';
import '../models/sale.dart';
import '../models/stock_in.dart';
import '../widgets/formatters.dart';
import 'export_service.dart';
import 'input_normalizer.dart';
import 'inventory_storage.dart';

enum ConflictResolution {
  useSheet,
  keepLocal,
}

class SyncFieldDiff {
  const SyncFieldDiff({
    required this.fieldLabel,
    required this.localValue,
    required this.remoteValue,
    this.deltaLabel,
  });

  final String fieldLabel;
  final String localValue;
  final String remoteValue;
  final String? deltaLabel;
}

class SyncConflict {
  SyncConflict({
    required this.localProduct,
    required this.remoteProduct,
    required this.diffs,
    this.resolution = ConflictResolution.useSheet,
  });

  final Product localProduct;
  final Product remoteProduct;
  final List<SyncFieldDiff> diffs;
  ConflictResolution resolution;
}

class SheetDuplicateEntry {
  const SheetDuplicateEntry({
    required this.rowNumber,
    required this.firstRowNumber,
    required this.product,
    required this.reason,
  });

  final int rowNumber;
  final int firstRowNumber;
  final Product product;
  final String reason;
}

class ProductDuplicateGroup {
  const ProductDuplicateGroup({
    required this.reason,
    required this.products,
  });

  final String reason;
  final List<Product> products;
}

class SheetSyncPreview {
  const SheetSyncPreview({
    required this.conflicts,
    required this.onlyInSheet,
    required this.onlyOnPhone,
    required this.matchedCount,
    this.sheetDuplicates = const [],
    this.localDuplicates = const [],
  });

  final List<SyncConflict> conflicts;
  final List<Product> onlyInSheet;
  final List<Product> onlyOnPhone;
  final int matchedCount;
  final List<SheetDuplicateEntry> sheetDuplicates;
  final List<ProductDuplicateGroup> localDuplicates;

  bool get hasChanges =>
      conflicts.isNotEmpty ||
      onlyInSheet.isNotEmpty ||
      onlyOnPhone.isNotEmpty ||
      sheetDuplicates.isNotEmpty;
}

class GoogleSheetsSyncException implements Exception {
  const GoogleSheetsSyncException(this.message);
  final String message;

  @override
  String toString() => message;
}

class CloudBackupShrinkException implements Exception {
  const CloudBackupShrinkException({
    required this.message,
    required this.prevProducts,
    required this.currentProducts,
    required this.prevSales,
    required this.currentSales,
  });

  final String message;
  final int prevProducts;
  final int currentProducts;
  final int prevSales;
  final int currentSales;

  @override
  String toString() => message;
}

class CloudTimestampConflictException implements Exception {
  const CloudTimestampConflictException({
    required this.message,
    this.remoteUpdatedAt,
    this.localLastSyncAt,
    this.latestLocalDataAt,
    required this.isCloudNewer,
  });

  final String message;
  final DateTime? remoteUpdatedAt;
  final DateTime? localLastSyncAt;
  final DateTime? latestLocalDataAt;
  final bool isCloudNewer;

  @override
  String toString() => message;
}

class GoogleSheetsService {
  const GoogleSheetsService();

  static HttpClient? _sharedClient;

  static HttpClient _httpClient() {
    return _sharedClient ??= (HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..idleTimeout = const Duration(seconds: 30)
      ..maxConnectionsPerHost = 6);
  }

  static const String appsScriptTemplate = r'''
const SHEET_NAME = 'Catalog';
const SPREADSHEET_ID = ''; // Если скрипт создан отдельно на script.google.com, вставьте ID таблицы из URL
const SECRET = ''; // Необязательно: укажите такой же ключ, как в приложении

const HEADERS = [
  'id',
  'name',
  'category',
  'sku',
  'costPrice',
  'sellPrice',
  'wholesalePrice',
  'wholesaleMinQty',
  'stock',
  'lowStockThreshold',
  'packQty',
  'boxQty',
  'packBarcode',
  'boxBarcode',
  'unitWeight',
  'unit',
  'nomenclature',
  'printName',
  'updatedAt'
];

function getOrCreateSheet_() {
  const ss = SPREADSHEET_ID
    ? SpreadsheetApp.openById(SPREADSHEET_ID)
    : SpreadsheetApp.getActiveSpreadsheet();
  if (!ss) {
    throw new Error('Укажите SPREADSHEET_ID в скрипте или откройте Apps Script из самой Google Таблицы (Расширения -> Apps Script)');
  }
  let sheet = ss.getSheetByName(SHEET_NAME);
  if (!sheet) {
    sheet = ss.insertSheet(SHEET_NAME);
  }
  if (sheet.getLastRow() === 0) {
    sheet.appendRow(HEADERS);
  }
  return sheet;
}

function checkSecret_(provided) {
  if (SECRET && String(provided || '') !== SECRET) {
    throw new Error('Invalid secret key');
  }
}

function jsonOut_(obj) {
  return ContentService
    .createTextOutput(JSON.stringify(obj))
    .setMimeType(ContentService.MimeType.JSON);
}

function rotateBackupPrevIfNeeded_(ss, bSheet) {
  if (!bSheet || bSheet.getLastRow() <= 1) return;
  const tz = Session.getScriptTimeZone() || 'UTC';
  const today = Utilities.formatDate(new Date(), tz, 'yyyy-MM-dd');
  const props = PropertiesService.getScriptProperties();
  const lastDate = props.getProperty('BACKUP_PREV_DATE') || '';
  let prevSheet = ss.getSheetByName('_Backup_Prev');
  if (lastDate === today && prevSheet && prevSheet.getLastRow() > 1) {
    return;
  }
  const values = bSheet.getDataRange().getValues();
  if (values.length <= 1) return;
  if (!prevSheet) {
    prevSheet = ss.insertSheet('_Backup_Prev');
  }
  prevSheet.clearContents();
  prevSheet.getRange(1, 1, values.length, values[0].length).setValues(values);
  props.setProperty('BACKUP_PREV_DATE', today);
}

function doGet(e) {
  try {
    checkSecret_(e && e.parameter ? e.parameter.secret : '');
    if (e && e.parameter && e.parameter.action === 'backupMeta') {
      const ss = SPREADSHEET_ID
        ? SpreadsheetApp.openById(SPREADSHEET_ID)
        : SpreadsheetApp.getActiveSpreadsheet();
      if (!ss) {
        throw new Error('Укажите SPREADSHEET_ID в скрипте или откройте Apps Script из самой Google Таблицы');
      }
      let latestAt = '';
      let hasBackup = false;
      const bSheet = ss.getSheetByName('_Backup');
      if (bSheet && bSheet.getLastRow() > 1) {
        hasBackup = true;
        const bValues = bSheet.getDataRange().getValues();
        const firstHeader = String(bValues[0][0] || '').trim();
        const tsCol = (firstHeader === 'section') ? 1 : 0;
        for (let i = 1; i < bValues.length; i++) {
          const ts = String(bValues[i][tsCol] || '').trim();
          if (ts > latestAt) latestAt = ts;
        }
      }
      let catalogUpdatedAt = '';
      const cSheet = ss.getSheetByName(SHEET_NAME);
      if (cSheet && cSheet.getLastRow() > 1) {
        const cValues = cSheet.getDataRange().getValues();
        const headers = cValues[0].map(h => String(h).trim());
        const tsIdx = headers.indexOf('updatedAt');
        if (tsIdx >= 0) {
          for (let i = 1; i < cValues.length; i++) {
            const ts = String(cValues[i][tsIdx] || '').trim();
            if (ts > catalogUpdatedAt) catalogUpdatedAt = ts;
          }
        }
      }
      return jsonOut_({ ok: true, hasBackup, updatedAt: latestAt, catalogUpdatedAt });
    }
    if (e && e.parameter && e.parameter.action === 'backup') {
      const ss = SPREADSHEET_ID
        ? SpreadsheetApp.openById(SPREADSHEET_ID)
        : SpreadsheetApp.getActiveSpreadsheet();
      if (!ss) {
        throw new Error('Укажите SPREADSHEET_ID в скрипте или откройте Apps Script из самой Google Таблицы');
      }
      const backupSheetName = (e.parameter.source === 'prev') ? '_Backup_Prev' : '_Backup';
      const bSheet = ss.getSheetByName(backupSheetName);
      if (!bSheet || bSheet.getLastRow() <= 1) {
        return jsonOut_({ ok: true, sections: {}, backupJson: '', updatedAt: '' });
      }
      const bValues = bSheet.getDataRange().getValues();
      const firstHeader = String(bValues[0][0] || '').trim();
      if (firstHeader === 'section') {
        const grouped = {};
        let latestAt = '';
        for (let i = 1; i < bValues.length; i++) {
          const r = bValues[i];
          const sec = String(r[0] || '').trim();
          if (!sec) continue;
          const ts = String(r[1] || '');
          if (ts > latestAt) latestAt = ts;
          if (!grouped[sec]) grouped[sec] = [];
          grouped[sec].push({ idx: Number(r[2] || 0), data: String(r[4] || '') });
        }
        const sections = {};
        Object.keys(grouped).forEach(sec => {
          grouped[sec].sort((a, b) => a.idx - b.idx);
          sections[sec] = grouped[sec].map(item => item.data).join('');
        });
        return jsonOut_({ ok: true, sections, updatedAt: latestAt });
      }
      const rows = [];
      let updatedAt = '';
      for (let i = 1; i < bValues.length; i++) {
        const r = bValues[i];
        if (!updatedAt && r[0]) updatedAt = String(r[0]);
        rows.push({ idx: Number(r[1] || 0), data: String(r[3] || '') });
      }
      rows.sort((a, b) => a.idx - b.idx);
      const backupJson = rows.map(r => r.data).join('');
      return jsonOut_({ ok: true, backupJson, updatedAt });
    }

    const sheet = getOrCreateSheet_();
    const values = sheet.getDataRange().getValues();
    if (values.length <= 1) {
      return jsonOut_({ ok: true, products: [] });
    }
    const headers = values[0].map(h => String(h).trim());
    const products = [];
    for (let i = 1; i < values.length; i++) {
      const row = values[i];
      const obj = {};
      let hasData = false;
      for (let c = 0; c < headers.length; c++) {
        const key = headers[c];
        if (!key) continue;
        const val = row[c];
        if (val !== '' && val !== null && val !== undefined) hasData = true;
        obj[key] = val;
      }
      if (hasData && String(obj.name || '').trim() !== '') {
        products.push(obj);
      }
    }
    return jsonOut_({ ok: true, products });
  } catch (err) {
    return jsonOut_({ ok: false, error: String(err) });
  }
}

function doPost(e) {
  try {
    const body = JSON.parse((e && e.postData && e.postData.contents) || '{}');
    checkSecret_(body.secret);

    if (body.action === 'saveBackupDelta' && body.sections && typeof body.sections === 'object') {
      const ss = SPREADSHEET_ID
        ? SpreadsheetApp.openById(SPREADSHEET_ID)
        : SpreadsheetApp.getActiveSpreadsheet();
      if (!ss) {
        throw new Error('Укажите SPREADSHEET_ID в скрипте или откройте Apps Script из самой Google Таблицы');
      }
      let bSheet = ss.getSheetByName('_Backup');
      if (!bSheet) {
        bSheet = ss.insertSheet('_Backup');
      } else {
        rotateBackupPrevIfNeeded_(ss, bSheet);
      }
      const bHeaders = ['section', 'updatedAt', 'chunkIndex', 'totalChunks', 'data'];
      const ts = String(body.updatedAt || new Date().toISOString());
      const incoming = body.sections;
      const incomingKeys = Object.keys(incoming);
      const removed = Array.isArray(body.removedSections) ? body.removedSections : [];
      const skipSet = {};
      incomingKeys.forEach(k => { skipSet[k] = true; });
      removed.forEach(k => { skipSet[String(k)] = true; });

      const keptRows = [];
      if (!body.resetAll && bSheet.getLastRow() > 1) {
        const existing = bSheet.getDataRange().getValues();
        if (String(existing[0][0] || '').trim() === 'section') {
          for (let i = 1; i < existing.length; i++) {
            const sec = String(existing[i][0] || '').trim();
            if (sec && !skipSet[sec]) {
              keptRows.push(existing[i].slice(0, 5));
            }
          }
        }
      }

      incomingKeys.forEach(sec => {
        const chunks = Array.isArray(incoming[sec]) ? incoming[sec] : [String(incoming[sec] || '')];
        const total = chunks.length;
        chunks.forEach((c, idx) => {
          keptRows.push([sec, ts, idx, total, String(c || '')]);
        });
      });

      bSheet.clearContents();
      bSheet.appendRow(bHeaders);
      if (keptRows.length > 0) {
        bSheet.getRange(2, 1, keptRows.length, bHeaders.length).setValues(keptRows);
      }
      return jsonOut_({ ok: true, action: 'saveBackupDelta', updatedSections: incomingKeys.length });
    }

    if (body.action === 'saveBackup' && Array.isArray(body.chunks)) {
      const ss = SPREADSHEET_ID
        ? SpreadsheetApp.openById(SPREADSHEET_ID)
        : SpreadsheetApp.getActiveSpreadsheet();
      if (!ss) {
        throw new Error('Укажите SPREADSHEET_ID в скрипте или откройте Apps Script из самой Google Таблицы');
      }
      let bSheet = ss.getSheetByName('_Backup');
      if (!bSheet) {
        bSheet = ss.insertSheet('_Backup');
      } else {
        rotateBackupPrevIfNeeded_(ss, bSheet);
      }
      bSheet.clearContents();
      const bHeaders = ['updatedAt', 'chunkIndex', 'totalChunks', 'data'];
      bSheet.appendRow(bHeaders);
      const ts = String(body.updatedAt || new Date().toISOString());
      const total = body.chunks.length;
      if (total > 0) {
        const bRows = body.chunks.map((c, idx) => [ts, idx, total, String(c || '')]);
        bSheet.getRange(2, 1, bRows.length, bHeaders.length).setValues(bRows);
      }
      return jsonOut_({ ok: true, action: 'saveBackup', chunks: total });
    }

    if (body.sheetName && Array.isArray(body.headers) && Array.isArray(body.rows)) {
      const ss = SPREADSHEET_ID
        ? SpreadsheetApp.openById(SPREADSHEET_ID)
        : SpreadsheetApp.getActiveSpreadsheet();
      if (!ss) {
        throw new Error('Укажите SPREADSHEET_ID в скрипте или откройте Apps Script из самой Google Таблицы');
      }
      const targetName = String(body.sheetName).trim() || 'Export';
      let targetSheet = ss.getSheetByName(targetName);
      if (!targetSheet) {
        targetSheet = ss.insertSheet(targetName);
      }
      if (!body.append) {
        targetSheet.clearContents();
        targetSheet.appendRow(body.headers);
      }
      if (body.rows.length > 0) {
        const startRow = targetSheet.getLastRow() + 1;
        targetSheet.getRange(startRow, 1, body.rows.length, body.headers.length).setValues(body.rows);
      }
      return jsonOut_({ ok: true, count: body.rows.length, sheetName: targetName });
    }

    const products = Array.isArray(body.products) ? body.products : [];
    const sheet = getOrCreateSheet_();
    if (!body.append) {
      sheet.clearContents();
      sheet.appendRow(HEADERS);
    }
    if (products.length > 0) {
      const rows = products.map(p => HEADERS.map(h => (p[h] !== undefined && p[h] !== null) ? p[h] : ''));
      const startRow = sheet.getLastRow() + 1;
      sheet.getRange(startRow, 1, rows.length, HEADERS.length).setValues(rows);
    }
    return jsonOut_({ ok: true, count: products.length });
  } catch (err) {
    return jsonOut_({ ok: false, error: String(err) });
  }
}
''';

  Uri _buildGetUri(String rawUrl, String secret) {
    final uri = Uri.parse(rawUrl.trim());
    if (secret.trim().isEmpty) return uri;
    final params = Map<String, String>.from(uri.queryParameters);
    params['secret'] = secret.trim();
    return uri.replace(queryParameters: params);
  }

  Future<List<Product>> fetchProducts(
    String webAppUrl, {
    String secret = '',
  }) async {
    final cleanUrl = webAppUrl.trim();
    if (cleanUrl.isEmpty) {
      throw const GoogleSheetsSyncException('URL is empty');
    }
    final client = _httpClient();
    final request = await client.getUrl(_buildGetUri(cleanUrl, secret));
    request.followRedirects = true;
    request.maxRedirects = 6;
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw GoogleSheetsSyncException('HTTP ${response.statusCode}: $body');
    }
    if (body.trimLeft().startsWith('<')) {
      throw const GoogleSheetsSyncException(
        'Google вернул HTML вместо JSON. Проверьте, что в Apps Script в поле «Who has access» выбрано «Anyone».',
      );
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const GoogleSheetsSyncException('Invalid JSON response from Google Sheets');
    }
    if (decoded['ok'] != true) {
      throw GoogleSheetsSyncException(
        (decoded['error'] as String?) ?? 'Google Sheets script error',
      );
    }
    final rawList = decoded['products'] as List<dynamic>? ?? const [];
    final now = DateTime.now();
    return rawList
        .whereType<Map<String, dynamic>>()
        .map((row) => _productFromSheetRow(row, now))
        .where((p) => p.name.trim().isNotEmpty)
        .toList();
  }

  static String normalizeName(String raw) =>
      InputNormalizer.normalizeNameKey(raw);

  static Set<String> extractBarcodes(Product p) {
    final codes = <String>{};
    for (final raw in [p.sku, p.packBarcode, p.boxBarcode, ...p.extraBarcodes]) {
      final clean = InputNormalizer.normalizeBarcode(raw).toLowerCase();
      if (clean.isNotEmpty) {
        codes.add(clean);
      }
    }
    return codes;
  }

  static List<Product> deduplicateProducts(List<Product> items) {
    final seenIds = <String>{};
    final seenBarcodes = <String>{};
    final seenNames = <String>{};
    final result = <Product>[];

    for (final p in items) {
      final id = p.id.trim();
      final barcodes = extractBarcodes(p);
      final normName = normalizeName(p.name);

      var isDup = false;
      if (id.isNotEmpty && seenIds.contains(id)) {
        isDup = true;
      } else if (barcodes.any(seenBarcodes.contains)) {
        isDup = true;
      } else if (normName.isNotEmpty && seenNames.contains(normName)) {
        isDup = true;
      }
      if (isDup) continue;

      if (id.isNotEmpty) seenIds.add(id);
      seenBarcodes.addAll(barcodes);
      if (normName.isNotEmpty) seenNames.add(normName);
      result.add(p);
    }
    return result;
  }

  static List<ProductDuplicateGroup> findDuplicateGroups(
    List<Product> items,
    AppStrings strings,
  ) {
    final groups = <ProductDuplicateGroup>[];
    final groupedPairs = <String>{};

    final byBarcode = <String, List<Product>>{};
    final barcodeDisplay = <String, String>{};
    for (final p in items) {
      for (final raw in [p.sku, p.packBarcode, p.boxBarcode, ...p.extraBarcodes]) {
        final trimmed = raw.trim();
        final lower = trimmed.toLowerCase();
        if (lower.isEmpty) continue;
        barcodeDisplay.putIfAbsent(lower, () => trimmed);
        final list = byBarcode.putIfAbsent(lower, () => []);
        if (!list.any((e) => e.id == p.id)) {
          list.add(p);
        }
      }
    }
    for (final entry in byBarcode.entries) {
      if (entry.value.length > 1) {
        groups.add(
          ProductDuplicateGroup(
            reason: '${strings.duplicateMatchBarcode}: ${barcodeDisplay[entry.key]}',
            products: entry.value,
          ),
        );
        for (var i = 0; i < entry.value.length; i++) {
          for (var j = i + 1; j < entry.value.length; j++) {
            final a = entry.value[i].id;
            final b = entry.value[j].id;
            groupedPairs.add(a.compareTo(b) <= 0 ? '$a|$b' : '$b|$a');
          }
        }
      }
    }

    final byName = <String, List<Product>>{};
    for (final p in items) {
      final norm = normalizeName(p.name);
      if (norm.isEmpty) continue;
      byName.putIfAbsent(norm, () => []).add(p);
    }
    for (final entry in byName.entries) {
      if (entry.value.length > 1) {
        var allAlreadyPaired = true;
        for (var i = 0; i < entry.value.length && allAlreadyPaired; i++) {
          for (var j = i + 1; j < entry.value.length; j++) {
            final a = entry.value[i].id;
            final b = entry.value[j].id;
            final key = a.compareTo(b) <= 0 ? '$a|$b' : '$b|$a';
            if (!groupedPairs.contains(key)) {
              allAlreadyPaired = false;
              break;
            }
          }
        }
        if (!allAlreadyPaired) {
          groups.add(
            ProductDuplicateGroup(
              reason: '${strings.duplicateMatchName}: ${entry.value.first.name}',
              products: entry.value,
            ),
          );
        }
      }
    }

    return groups;
  }

  static List<Product> _deduplicateByIdOnly(List<Product> items) {
    final seenIds = <String>{};
    final result = <Product>[];
    for (final p in items) {
      final id = p.id.trim();
      if (id.isNotEmpty && !seenIds.add(id)) continue;
      result.add(p);
    }
    return result;
  }

  Future<void> _runWithRetry(Future<void> Function() action) async {
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await action();
        return;
      } catch (e) {
        lastError = e;
        if (attempt < 2) {
          await Future<void>.delayed(Duration(milliseconds: 250 * (attempt + 1)));
        }
      }
    }
    throw lastError!;
  }

  Future<int> pushProducts(
    String webAppUrl,
    List<Product> products, {
    String secret = '',
    void Function(int sent, int total)? onProgress,
  }) async {
    final cleanUrl = webAppUrl.trim();
    if (cleanUrl.isEmpty) {
      throw const GoogleSheetsSyncException('URL is empty');
    }
    final uniqueProducts = _deduplicateByIdOnly(products);
    const batchSize = 5000;
    if (uniqueProducts.isEmpty) {
      await _runWithRetry(
        () => _pushBatch(cleanUrl, const [], secret: secret, append: false),
      );
      onProgress?.call(0, 0);
      return 0;
    }
    var totalPushed = 0;
    for (var i = 0; i < uniqueProducts.length; i += batchSize) {
      final end = (i + batchSize < uniqueProducts.length)
          ? i + batchSize
          : uniqueProducts.length;
      final batch = uniqueProducts.sublist(i, end);
      if (i > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await _runWithRetry(
        () => _pushBatch(
          cleanUrl,
          batch,
          secret: secret,
          append: i > 0,
        ),
      );
      totalPushed += batch.length;
      onProgress?.call(totalPushed, uniqueProducts.length);
    }
    return totalPushed;
  }

  static String buildTsv(List<String> headers, List<List<dynamic>> rows) {
    String cleanCell(dynamic val) {
      final s = '${val ?? ''}'.replaceAll('\t', ' ').replaceAll('\r', ' ').replaceAll('\n', ' ');
      return s;
    }

    final lines = <String>[
      headers.map(cleanCell).join('\t'),
      for (final row in rows) row.map(cleanCell).join('\t'),
    ];
    return lines.join('\n');
  }

  Future<int> pushTable({
    required String webAppUrl,
    required String sheetName,
    required List<String> headers,
    required List<List<dynamic>> rows,
    String secret = '',
    void Function(int sent, int total)? onProgress,
  }) async {
    final cleanUrl = webAppUrl.trim();
    if (cleanUrl.isEmpty) {
      throw const GoogleSheetsSyncException('URL is empty');
    }
    const batchSize = 5000;
    if (rows.isEmpty) {
      await _runWithRetry(
        () => _postJsonPayload(
          cleanUrl,
          {
            'secret': secret.trim(),
            'sheetName': sheetName.trim(),
            'headers': headers,
            'append': false,
            'rows': const [],
          },
          expectSheetName: true,
        ),
      );
      onProgress?.call(0, 0);
      return 0;
    }
    var totalPushed = 0;
    for (var i = 0; i < rows.length; i += batchSize) {
      final end = (i + batchSize < rows.length) ? i + batchSize : rows.length;
      final batch = rows.sublist(i, end);
      if (i > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await _runWithRetry(
        () => _postJsonPayload(
          cleanUrl,
          {
            'secret': secret.trim(),
            'sheetName': sheetName.trim(),
            'headers': headers,
            'append': i > 0,
            'rows': batch,
          },
          expectSheetName: true,
        ),
      );
      totalPushed += batch.length;
      onProgress?.call(totalPushed, rows.length);
    }
    return totalPushed;
  }

  static int _stableBucket(String id, int buckets) {
    var hash = 2166136261;
    for (var i = 0; i < id.length; i++) {
      hash ^= id.codeUnitAt(i);
      hash = (hash * 16777619) & 0xffffffff;
    }
    return hash % buckets;
  }

  static String hashText(String input) {
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193;
    for (var i = 0; i < input.length; i++) {
      final c = input.codeUnitAt(i);
      h1 ^= c;
      h1 = (h1 * 16777619) & 0xffffffff;
      h2 ^= (c + i);
      h2 = (h2 * 16777619) & 0xffffffff;
    }
    return '${input.length}_${h1.toRadixString(16)}_${h2.toRadixString(16)}';
  }

  static String _monthKey(DateTime dt) {
    final m = dt.month.toString().padLeft(2, '0');
    return '${dt.year}_$m';
  }

  static Map<String, String> buildBackupSectionJsons(ShopDataSnapshot snapshot) {
    final sections = <String, String>{};

    final productBuckets = <int, List<Map<String, dynamic>>>{};
    for (final p in snapshot.products) {
      final b = _stableBucket(p.id, 8);
      productBuckets.putIfAbsent(b, () => []).add(p.toJson());
    }
    for (final entry in productBuckets.entries) {
      sections['products_${entry.key}'] = jsonEncode(entry.value);
    }

    final salesByMonth = <String, List<Map<String, dynamic>>>{};
    for (final s in snapshot.sales) {
      final key = 'sales_${_monthKey(s.createdAt)}';
      salesByMonth.putIfAbsent(key, () => []).add(s.toJson());
    }
    for (final entry in salesByMonth.entries) {
      sections[entry.key] = jsonEncode(entry.value);
    }

    final changesByMonth = <String, List<Map<String, dynamic>>>{};
    for (final c in snapshot.productChanges) {
      final key = 'changes_${_monthKey(c.createdAt)}';
      changesByMonth.putIfAbsent(key, () => []).add(c.toJson());
    }
    for (final entry in changesByMonth.entries) {
      sections[entry.key] = jsonEncode(entry.value);
    }

    sections['expenses'] = jsonEncode(
      snapshot.expenses.map((e) => e.toJson()).toList(),
    );
    sections['customers'] = jsonEncode(
      snapshot.customers.map((c) => c.toJson()).toList(),
    );
    sections['stockIns'] = jsonEncode(
      snapshot.stockIns.map((s) => s.toJson()).toList(),
    );
    sections['meta'] = jsonEncode({
      'languageCode': snapshot.languageCode,
      'currencyCode': snapshot.currencyCode,
      'shopName': snapshot.shopName,
      'shopAddress': snapshot.shopAddress,
      'shopPhone': snapshot.shopPhone,
      'receiptFooter': snapshot.receiptFooter,
      'ownerPin': snapshot.ownerPin,
      'useBiometricUnlock': snapshot.useBiometricUnlock,
      'cashierMode': snapshot.cashierMode,
      'catalogSeeded': snapshot.catalogSeeded,
      'googleSheetsUrl': snapshot.googleSheetsUrl,
      'googleSheetsSecret': snapshot.googleSheetsSecret,
      'customCategories': snapshot.customCategories,
      'hiddenCustomerSuggestions': snapshot.hiddenCustomerSuggestions,
      'stockInDraft': snapshot.stockInDraft?.toJson(),
      'stocktakeDraft': snapshot.stocktakeDraft?.toJson(),
      'heldSales': snapshot.heldSales.map((h) => h.toJson()).toList(),
      'approvalReserves':
          snapshot.approvalReserves.map((r) => r.toJson()).toList(),
      'negativeStockReminders': snapshot.negativeStockReminders,
      'allowNegativeStock': snapshot.allowNegativeStock,
      'allowCashierDiscounts': snapshot.allowCashierDiscounts,
      'autoBackupEnabled': snapshot.autoBackupEnabled,
      if (snapshot.lastExternalBackupAt.isNotEmpty)
        'lastExternalBackupAt': snapshot.lastExternalBackupAt,
      if (snapshot.lastExternalBackupReminderAt.isNotEmpty)
        'lastExternalBackupReminderAt': snapshot.lastExternalBackupReminderAt,
      if (snapshot.sheetCatalogBaseline.isNotEmpty)
        'sheetCatalogBaseline': snapshot.sheetCatalogBaseline,
      if (snapshot.inventorySnapshots.isNotEmpty)
        'inventorySnapshots':
            snapshot.inventorySnapshots.map((s) => s.toJson()).toList(),
      if (snapshot.featureUsage.isNotEmpty)
        'featureUsage': snapshot.featureUsage.map(
          (k, v) => MapEntry(k, v.toJson()),
        ),
      if (snapshot.trashRetentionDays != 30)
        'trashRetentionDays': snapshot.trashRetentionDays,
      if (snapshot.inventorySelectedCategory.isNotEmpty)
        'inventorySelectedCategory': snapshot.inventorySelectedCategory,
      if (snapshot.inventorySort != 'newest' &&
          snapshot.inventorySort.isNotEmpty)
        'inventorySort': snapshot.inventorySort,
      if (snapshot.posSelectedCategory.isNotEmpty)
        'posSelectedCategory': snapshot.posSelectedCategory,
      if (snapshot.sellers.isNotEmpty) 'sellers': snapshot.sellers,
      if (snapshot.activeSeller.isNotEmpty)
        'activeSeller': snapshot.activeSeller,
      if (snapshot.priceTagQueue.isNotEmpty)
        'priceTagQueue': snapshot.priceTagQueue,
      if (snapshot.cashDrawerMovements.isNotEmpty)
        'cashDrawerMovements': snapshot.cashDrawerMovements
            .map((e) => e.toJson())
            .toList(),
      if (snapshot.kaspiConfig.isConfigured || snapshot.kaspiConfig.enabled)
        'kaspiConfig': snapshot.kaspiConfig.toJson(),
    });

    return sections;
  }

  static String compressSection(String rawJson) {
    final gzBytes = gzip.encode(utf8.encode(rawJson));
    return 'gz:${base64Encode(gzBytes)}';
  }

  static String decompressSection(String stored) {
    if (stored.startsWith('gz:')) {
      final gzBytes = base64Decode(stored.substring(3));
      return utf8.decode(gzip.decode(gzBytes));
    }
    return stored;
  }

  static List<String> _splitIntoChunks(String data, {int chunkSize = 40000}) {
    if (data.isEmpty) return const [''];
    final chunks = <String>[];
    for (var i = 0; i < data.length; i += chunkSize) {
      final end = (i + chunkSize < data.length) ? i + chunkSize : data.length;
      chunks.add(data.substring(i, end));
    }
    return chunks;
  }

  static ShopDataSnapshot parseSnapshotFromSections(
    Map<String, String> encodedSections,
  ) {
    final products = <Product>[];
    final sales = <Sale>[];
    final productChanges = <ProductChangeEntry>[];
    var expenses = <Expense>[];
    var customers = <Customer>[];
    var stockIns = <StockInRecord>[];
    var meta = <String, dynamic>{};

    for (final entry in encodedSections.entries) {
      final key = entry.key;
      final raw = decompressSection(entry.value);
      if (raw.trim().isEmpty) continue;
      final decoded = jsonDecode(raw);
      if (key.startsWith('products_') && decoded is List) {
        products.addAll(
          decoded
              .whereType<Map<String, dynamic>>()
              .map(Product.fromJson),
        );
      } else if (key.startsWith('sales_') && decoded is List) {
        sales.addAll(
          decoded
              .whereType<Map<String, dynamic>>()
              .map(Sale.fromJson),
        );
      } else if (key.startsWith('changes_') && decoded is List) {
        productChanges.addAll(
          decoded
              .whereType<Map<String, dynamic>>()
              .map(ProductChangeEntry.fromJson),
        );
      } else if (key == 'expenses' && decoded is List) {
        expenses = decoded
            .whereType<Map<String, dynamic>>()
            .map(Expense.fromJson)
            .toList();
      } else if (key == 'customers' && decoded is List) {
        customers = decoded
            .whereType<Map<String, dynamic>>()
            .map(Customer.fromJson)
            .toList();
      } else if (key == 'stockIns' && decoded is List) {
        stockIns = decoded
            .whereType<Map<String, dynamic>>()
            .map(StockInRecord.fromJson)
            .toList();
      } else if (key == 'meta' && decoded is Map<String, dynamic>) {
        meta = decoded;
      }
    }

    final rawCustomCats = meta['customCategories'] as List<dynamic>? ?? const [];
    final rawHiddenCustomers =
        meta['hiddenCustomerSuggestions'] as List<dynamic>? ?? const [];
    final rawHeldSales = meta['heldSales'] as List<dynamic>? ?? const [];
    final rawApprovalReserves =
        meta['approvalReserves'] as List<dynamic>? ?? const [];
    final rawSnapshots =
        meta['inventorySnapshots'] as List<dynamic>? ?? const [];
    final rawFeatureUsage =
        meta['featureUsage'] as Map<String, dynamic>? ?? const {};
    final parsedFeatureUsage = <String, FeatureUsageStat>{};
    for (final entry in rawFeatureUsage.entries) {
      if (entry.value is Map<String, dynamic>) {
        final stat =
            FeatureUsageStat.fromJson(entry.value as Map<String, dynamic>);
        if (stat.count > 0) parsedFeatureUsage[entry.key] = stat;
      }
    }
    final rawReminders =
        meta['negativeStockReminders'] as Map<String, dynamic>? ?? const {};

    return ShopDataSnapshot(
      products: products,
      sales: sales,
      expenses: expenses,
      customers: customers,
      stockIns: stockIns,
      productChanges: productChanges,
      languageCode: (meta['languageCode'] as String?) ?? 'auto',
      currencyCode: (meta['currencyCode'] as String?) ?? 'kzt',
      shopName: (meta['shopName'] as String?) ?? 'Lumio',
      shopAddress: (meta['shopAddress'] as String?) ?? '',
      shopPhone: (meta['shopPhone'] as String?) ?? '',
      receiptFooter: (meta['receiptFooter'] as String?) ?? '',
      ownerPin: (meta['ownerPin'] as String?) ?? '',
      useBiometricUnlock: (meta['useBiometricUnlock'] as bool?) ?? false,
      cashierMode: (meta['cashierMode'] as bool?) ?? true,
      catalogSeeded: (meta['catalogSeeded'] as bool?) ?? true,
      googleSheetsUrl: (meta['googleSheetsUrl'] as String?) ?? '',
      googleSheetsSecret: (meta['googleSheetsSecret'] as String?) ?? '',
      customCategories: rawCustomCats.map((e) => '$e').toList(),
      hiddenCustomerSuggestions: rawHiddenCustomers.map((e) => '$e').toList(),
      stockInDraft: meta['stockInDraft'] is Map<String, dynamic>
          ? StockInDraft.fromJson(meta['stockInDraft'] as Map<String, dynamic>)
          : null,
      stocktakeDraft: meta['stocktakeDraft'] is Map<String, dynamic>
          ? StocktakeDraft.fromJson(
              meta['stocktakeDraft'] as Map<String, dynamic>,
            )
          : null,
      heldSales: rawHeldSales
          .whereType<Map<String, dynamic>>()
          .map(HeldSale.fromJson)
          .toList(),
      approvalReserves: rawApprovalReserves
          .whereType<Map<String, dynamic>>()
          .map(ApprovalReserve.fromJson)
          .toList(),
      negativeStockReminders: rawReminders
          .map((k, v) => MapEntry(k, (v as num?)?.toInt() ?? 0))
        ..removeWhere((_, v) => v <= 0),
      allowNegativeStock: (meta['allowNegativeStock'] as bool?) ?? true,
      allowCashierDiscounts: (meta['allowCashierDiscounts'] as bool?) ?? true,
      autoBackupEnabled: (meta['autoBackupEnabled'] as bool?) ?? true,
      lastExternalBackupAt: (meta['lastExternalBackupAt'] as String?) ?? '',
      lastExternalBackupReminderAt:
          (meta['lastExternalBackupReminderAt'] as String?) ?? '',
      sheetCatalogBaseline:
          (meta['sheetCatalogBaseline'] as Map<String, dynamic>? ?? const {})
              .map((k, v) => MapEntry(k, '$v')),
      inventorySnapshots: rawSnapshots
          .whereType<Map<String, dynamic>>()
          .map(InventoryValueSnapshot.fromJson)
          .toList(),
      featureUsage: parsedFeatureUsage,
      trashRetentionDays:
          (meta['trashRetentionDays'] as num?)?.toInt() ?? 30,
      inventorySelectedCategory:
          (meta['inventorySelectedCategory'] as String?) ?? '',
      inventorySort: (meta['inventorySort'] as String?) ?? 'newest',
      posSelectedCategory: (meta['posSelectedCategory'] as String?) ?? '',
      sellers: (meta['sellers'] as List<dynamic>? ?? const [])
          .map((e) => '$e')
          .where((e) => e.trim().isNotEmpty)
          .toList(),
      activeSeller: (meta['activeSeller'] as String?) ?? '',
      priceTagQueue: (meta['priceTagQueue'] as List<dynamic>? ?? const [])
          .map((e) => '$e')
          .where((e) => e.trim().isNotEmpty)
          .toList(),
      cashDrawerMovements:
          (meta['cashDrawerMovements'] as List<dynamic>? ?? const [])
              .whereType<Map<String, dynamic>>()
              .map(CashDrawerMovement.fromJson)
              .toList(),
      kaspiConfig: meta['kaspiConfig'] is Map<String, dynamic>
          ? KaspiConfig.fromJson(meta['kaspiConfig'] as Map<String, dynamic>)
          : const KaspiConfig(),
    );
  }

  Future<int> pushBackupDelta({
    required String webAppUrl,
    required Map<String, String> changedCompressedSections,
    List<String> removedSections = const [],
    bool resetAll = false,
    String secret = '',
  }) async {
    final cleanUrl = webAppUrl.trim();
    if (cleanUrl.isEmpty) {
      throw const GoogleSheetsSyncException('URL is empty');
    }
    if (!resetAll &&
        changedCompressedSections.isEmpty &&
        removedSections.isEmpty) {
      return 0;
    }
    final payloadSections = <String, List<String>>{
      for (final entry in changedCompressedSections.entries)
        entry.key: _splitIntoChunks(entry.value),
    };
    await _postJsonPayload(
      cleanUrl,
      {
        'secret': secret.trim(),
        'action': 'saveBackupDelta',
        'resetAll': resetAll,
        'updatedAt': DateTime.now().toIso8601String(),
        'sections': payloadSections,
        if (removedSections.isNotEmpty) 'removedSections': removedSections,
      },
      expectAction: 'saveBackupDelta',
    );
    return changedCompressedSections.length;
  }

  Future<({bool hasBackup, DateTime? updatedAt, DateTime? catalogUpdatedAt})>
      fetchCloudBackupMeta(
    String webAppUrl, {
    String secret = '',
  }) async {
    final cleanUrl = webAppUrl.trim();
    if (cleanUrl.isEmpty) {
      throw const GoogleSheetsSyncException('URL is empty');
    }
    final client = _httpClient();
    final baseUri = _buildGetUri(cleanUrl, secret);
    final params = Map<String, String>.from(baseUri.queryParameters);
    params['action'] = 'backupMeta';
    final request = await client.getUrl(
      baseUri.replace(queryParameters: params),
    );
    request.followRedirects = true;
    request.maxRedirects = 6;
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw GoogleSheetsSyncException('HTTP ${response.statusCode}: $body');
    }
    if (body.trimLeft().startsWith('<')) {
      throw const GoogleSheetsSyncException(
        'Google вернул HTML вместо JSON. Проверьте, что в Apps Script в поле «Who has access» выбрано «Anyone».',
      );
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const GoogleSheetsSyncException(
        'Invalid JSON response from Google Sheets',
      );
    }
    if (decoded['ok'] != true) {
      throw GoogleSheetsSyncException(
        (decoded['error'] as String?) ?? 'Google Sheets script error',
      );
    }
    if (decoded.containsKey('hasBackup') || decoded.containsKey('updatedAt')) {
      final hasBackup = decoded['hasBackup'] == true;
      final rawUpdated = (decoded['updatedAt'] as String?)?.trim() ?? '';
      final rawCatalogUpdated =
          (decoded['catalogUpdatedAt'] as String?)?.trim() ?? '';
      return (
        hasBackup: hasBackup,
        updatedAt: DateTime.tryParse(rawUpdated),
        catalogUpdatedAt: DateTime.tryParse(rawCatalogUpdated),
      );
    }
    // Fallback for older Apps Script deployments that ignore action=backupMeta:
    // extract max updatedAt from Catalog products and query action=backup.
    DateTime? catalogUpdatedAt;
    if (decoded['products'] is List) {
      for (final row in (decoded['products'] as List)) {
        if (row is Map<String, dynamic>) {
          final ts = DateTime.tryParse('${row['updatedAt'] ?? ''}'.trim());
          if (ts != null &&
              (catalogUpdatedAt == null || ts.isAfter(catalogUpdatedAt))) {
            catalogUpdatedAt = ts;
          }
        }
      }
    }
    try {
      final backup = await fetchCloudBackup(cleanUrl, secret: secret);
      return (
        hasBackup: backup.snapshot != null,
        updatedAt: DateTime.tryParse((backup.updatedAt ?? '').trim()),
        catalogUpdatedAt: catalogUpdatedAt,
      );
    } catch (_) {
      return (
        hasBackup: false,
        updatedAt: null,
        catalogUpdatedAt: catalogUpdatedAt,
      );
    }
  }

  Future<({ShopDataSnapshot? snapshot, String? updatedAt})> fetchCloudBackup(
    String webAppUrl, {
    String secret = '',
    bool usePreviousBackup = false,
  }) async {
    final cleanUrl = webAppUrl.trim();
    if (cleanUrl.isEmpty) {
      throw const GoogleSheetsSyncException('URL is empty');
    }
    final client = _httpClient();
    final baseUri = _buildGetUri(cleanUrl, secret);
    final params = Map<String, String>.from(baseUri.queryParameters);
    params['action'] = 'backup';
    if (usePreviousBackup) {
      params['source'] = 'prev';
    }
    final request = await client.getUrl(
      baseUri.replace(queryParameters: params),
    );
    request.followRedirects = true;
    request.maxRedirects = 6;
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw GoogleSheetsSyncException('HTTP ${response.statusCode}: $body');
    }
    if (body.trimLeft().startsWith('<')) {
      throw const GoogleSheetsSyncException(
        'Google вернул HTML вместо JSON. Проверьте, что в Apps Script в поле «Who has access» выбрано «Anyone».',
      );
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const GoogleSheetsSyncException(
        'Invalid JSON response from Google Sheets',
      );
    }
    if (decoded['ok'] != true) {
      throw GoogleSheetsSyncException(
        (decoded['error'] as String?) ?? 'Google Sheets script error',
      );
    }
    final updatedAt = (decoded['updatedAt'] as String?)?.trim();
    if (decoded['sections'] is Map<String, dynamic>) {
      final rawSections =
          (decoded['sections'] as Map<String, dynamic>).map(
        (k, v) => MapEntry(k, '$v'),
      );
      if (rawSections.isEmpty) {
        return (snapshot: null, updatedAt: updatedAt);
      }
      return (
        snapshot: parseSnapshotFromSections(rawSections),
        updatedAt: updatedAt,
      );
    }
    if (decoded.containsKey('backupJson')) {
      final backupJson = (decoded['backupJson'] as String?) ?? '';
      if (backupJson.trim().isEmpty) {
        return (snapshot: null, updatedAt: updatedAt);
      }
      return (
        snapshot: ExportService.parseBackupJson(backupJson),
        updatedAt: updatedAt,
      );
    }
    throw const GoogleSheetsSyncException(
      'В Google Таблице всё ещё старая версия Apps Script. Скопируйте новый скрипт, сохраните и выберите «Управление развёртываниями -> Новая версия».',
    );
  }

  Future<void> _pushBatch(
    String cleanUrl,
    List<Product> batch, {
    required String secret,
    required bool append,
  }) async {
    await _postJsonPayload(
      cleanUrl,
      {
        'secret': secret.trim(),
        'append': append,
        'products': batch.map((p) => _productToSheetRow(p)).toList(),
      },
    );
  }

  Future<void> _postJsonPayload(
    String cleanUrl,
    Map<String, dynamic> bodyMap, {
    bool expectSheetName = false,
    String? expectAction,
  }) async {
    final client = _httpClient();
    final uri = Uri.parse(cleanUrl);
    final payload = jsonEncode(bodyMap);
    final bytes = utf8.encode(payload);
    final request = await client.postUrl(uri);
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.contentLength = bytes.length;
    request.add(bytes);
    var response = await request.close();

    // Google Apps Script Web Apps respond to POST with 302 redirect to script.googleusercontent.com
    if (response.statusCode == 301 ||
        response.statusCode == 302 ||
        response.statusCode == 303 ||
        response.statusCode == 307) {
      final location = response.headers.value(HttpHeaders.locationHeader);
      await response.drain<void>();
      if (location != null && location.isNotEmpty) {
        final redirectUri = uri.resolve(location);
        final getReq = await client.getUrl(redirectUri);
        getReq.followRedirects = true;
        response = await getReq.close();
      }
    }

    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw GoogleSheetsSyncException('HTTP ${response.statusCode}: $body');
    }
    if (body.trimLeft().startsWith('<')) {
      throw const GoogleSheetsSyncException(
        'Google вернул HTML вместо JSON. Проверьте, что в Apps Script в поле «Who has access» выбрано «Anyone».',
      );
    }
    if (body.trim().isNotEmpty) {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        if (decoded['ok'] == false) {
          throw GoogleSheetsSyncException(
            (decoded['error'] as String?) ?? 'Google Sheets script error',
          );
        }
        if ((expectSheetName && decoded['sheetName'] == null) ||
            (expectAction != null && decoded['action'] != expectAction)) {
          throw const GoogleSheetsSyncException(
            'В Google Таблице всё ещё работает старая версия Apps Script. Скопируйте новый скрипт, вставьте его в Apps Script, сохраните и выберите «Управление развёртываниями -> Новая версия».',
          );
        }
      }
    }
  }

  SheetSyncPreview buildPreview({
    required List<Product> localProducts,
    required List<Product> remoteProducts,
    required AppStrings strings,
    required AppCurrency currency,
  }) {
    final seenRemoteIdRow = <String, int>{};
    final seenRemoteBarcodeRow = <String, int>{};
    final seenRemoteNameRow = <String, int>{};
    final sheetDuplicates = <SheetDuplicateEntry>[];
    final uniqueRemote = <Product>[];

    for (var i = 0; i < remoteProducts.length; i++) {
      final remote = remoteProducts[i];
      final rowNum = i + 2;
      final id = remote.id.trim();
      final barcodes = extractBarcodes(remote);
      final normName = normalizeName(remote.name);

      int? firstRow;
      String? dupReason;
      if (id.isNotEmpty && seenRemoteIdRow.containsKey(id)) {
        firstRow = seenRemoteIdRow[id];
        dupReason = '${strings.duplicateMatchId}: $id';
      } else {
        for (final code in barcodes) {
          if (seenRemoteBarcodeRow.containsKey(code)) {
            firstRow = seenRemoteBarcodeRow[code];
            dupReason = '${strings.duplicateMatchBarcode}: $code';
            break;
          }
        }
        if (firstRow == null && normName.isNotEmpty && seenRemoteNameRow.containsKey(normName)) {
          firstRow = seenRemoteNameRow[normName];
          dupReason = strings.duplicateMatchName;
        }
      }

      if (firstRow != null && dupReason != null) {
        sheetDuplicates.add(
          SheetDuplicateEntry(
            rowNumber: rowNum,
            firstRowNumber: firstRow,
            product: remote,
            reason: dupReason,
          ),
        );
        continue;
      }

      if (id.isNotEmpty) seenRemoteIdRow[id] = rowNum;
      for (final code in barcodes) {
        seenRemoteBarcodeRow.putIfAbsent(code, () => rowNum);
      }
      if (normName.isNotEmpty) {
        seenRemoteNameRow.putIfAbsent(normName, () => rowNum);
      }
      uniqueRemote.add(remote);
    }

    final localById = <String, Product>{
      for (final p in localProducts) p.id: p,
    };
    final localByBarcode = <String, Product>{};
    final localByName = <String, Product>{};
    for (final p in localProducts) {
      for (final code in extractBarcodes(p)) {
        localByBarcode.putIfAbsent(code, () => p);
      }
      final norm = normalizeName(p.name);
      if (norm.isNotEmpty) {
        localByName.putIfAbsent(norm, () => p);
      }
    }

    final matchedLocalIds = <String>{};
    final conflicts = <SyncConflict>[];
    final onlyInSheet = <Product>[];
    var matchedCount = 0;

    for (final remote in uniqueRemote) {
      Product? local;
      if (remote.id.trim().isNotEmpty && localById.containsKey(remote.id)) {
        local = localById[remote.id];
      }
      if (local == null) {
        for (final code in extractBarcodes(remote)) {
          if (localByBarcode.containsKey(code)) {
            local = localByBarcode[code];
            break;
          }
        }
      }
      if (local == null) {
        final norm = normalizeName(remote.name);
        if (norm.isNotEmpty && localByName.containsKey(norm)) {
          local = localByName[norm];
        }
      }

      if (local == null) {
        onlyInSheet.add(remote);
        continue;
      }

      matchedLocalIds.add(local.id);
      matchedCount += 1;

      final normalizedRemote = remote.copyWith(
        id: local.id,
        extraBarcodes: local.extraBarcodes,
        imagePath: local.imagePath,
        expiryDate: local.expiryDate,
        purchaseCurrency: local.purchaseCurrency,
        purchaseForeignCost: local.purchaseForeignCost,
        purchaseExchangeRate: local.purchaseExchangeRate,
        outOfStockSince: local.outOfStockSince,
        totalOutOfStockDays: local.totalOutOfStockDays,
        kaspiEnabled: local.kaspiEnabled,
        kaspiSku: local.kaspiSku,
        kaspiPrice: local.kaspiPrice,
        kaspiBrand: local.kaspiBrand,
        kaspiPreOrderDays: local.kaspiPreOrderDays,
      );
      final diffs = _computeDiffs(
        local: local,
        remote: normalizedRemote,
        strings: strings,
        currency: currency,
      );
      if (diffs.isNotEmpty) {
        conflicts.add(
          SyncConflict(
            localProduct: local,
            remoteProduct: normalizedRemote,
            diffs: diffs,
          ),
        );
      }
    }

    final onlyOnPhone = localProducts
        .where((p) => !matchedLocalIds.contains(p.id))
        .toList();
    final localDuplicates = findDuplicateGroups(localProducts, strings);

    return SheetSyncPreview(
      conflicts: conflicts,
      onlyInSheet: onlyInSheet,
      onlyOnPhone: onlyOnPhone,
      matchedCount: matchedCount,
      sheetDuplicates: sheetDuplicates,
      localDuplicates: localDuplicates,
    );
  }

  List<SyncFieldDiff> _computeDiffs({
    required Product local,
    required Product remote,
    required AppStrings strings,
    required AppCurrency currency,
  }) {
    final diffs = <SyncFieldDiff>[];

    if (local.name.trim() != remote.name.trim()) {
      diffs.add(
        SyncFieldDiff(
          fieldLabel: strings.productNameRequired.replaceAll(' *', ''),
          localValue: local.name,
          remoteValue: remote.name,
        ),
      );
    }
    if (local.category.trim() != remote.category.trim()) {
      diffs.add(
        SyncFieldDiff(
          fieldLabel: strings.categoryLabel,
          localValue: local.category,
          remoteValue: remote.category,
        ),
      );
    }
    if (local.sku.trim() != remote.sku.trim()) {
      diffs.add(
        SyncFieldDiff(
          fieldLabel: strings.skuLabel,
          localValue: local.sku.isEmpty ? '—' : local.sku,
          remoteValue: remote.sku.isEmpty ? '—' : remote.sku,
        ),
      );
    }
    if ((local.costPrice - remote.costPrice).abs() > 0.009) {
      final delta = remote.costPrice - local.costPrice;
      final sign = delta > 0 ? '+' : '-';
      diffs.add(
        SyncFieldDiff(
          fieldLabel: strings.costShort,
          localValue: formatMoney(local.costPrice, currency),
          remoteValue: formatMoney(remote.costPrice, currency),
          deltaLabel: '$sign${formatMoney(delta.abs(), currency)}',
        ),
      );
    }
    if ((local.sellPrice - remote.sellPrice).abs() > 0.009) {
      final delta = remote.sellPrice - local.sellPrice;
      final sign = delta > 0 ? '+' : '-';
      diffs.add(
        SyncFieldDiff(
          fieldLabel: strings.sellShort,
          localValue: formatMoney(local.sellPrice, currency),
          remoteValue: formatMoney(remote.sellPrice, currency),
          deltaLabel: '$sign${formatMoney(delta.abs(), currency)}',
        ),
      );
    }
    if ((local.wholesalePrice - remote.wholesalePrice).abs() > 0.009) {
      final delta = remote.wholesalePrice - local.wholesalePrice;
      final sign = delta > 0 ? '+' : '-';
      diffs.add(
        SyncFieldDiff(
          fieldLabel: strings.wholesaleShort,
          localValue: formatMoney(local.wholesalePrice, currency),
          remoteValue: formatMoney(remote.wholesalePrice, currency),
          deltaLabel: '$sign${formatMoney(delta.abs(), currency)}',
        ),
      );
    }
    if (local.wholesaleMinQty != remote.wholesaleMinQty) {
      diffs.add(
        SyncFieldDiff(
          fieldLabel: strings.wholesaleMinQtyLabel,
          localValue: '${local.wholesaleMinQty}',
          remoteValue: '${remote.wholesaleMinQty}',
        ),
      );
    }
    if (local.stock != remote.stock) {
      final delta = remote.stock - local.stock;
      final sign = delta > 0 ? '+' : '';
      diffs.add(
        SyncFieldDiff(
          fieldLabel: strings.stockQtyRequired.replaceAll(' *', ''),
          localValue: '${local.stock}',
          remoteValue: '${remote.stock}',
          deltaLabel: '$sign$delta',
        ),
      );
    }
    if (local.lowStockThreshold != remote.lowStockThreshold) {
      diffs.add(
        SyncFieldDiff(
          fieldLabel: strings.lowStockAlertLabel,
          localValue: '${local.lowStockThreshold}',
          remoteValue: '${remote.lowStockThreshold}',
        ),
      );
    }
    if (local.packBarcode.trim() != remote.packBarcode.trim()) {
      diffs.add(
        SyncFieldDiff(
          fieldLabel: strings.packBarcodeLabel,
          localValue: local.packBarcode.isEmpty ? '—' : local.packBarcode,
          remoteValue: remote.packBarcode.isEmpty ? '—' : remote.packBarcode,
        ),
      );
    }
    if (local.boxBarcode.trim() != remote.boxBarcode.trim()) {
      diffs.add(
        SyncFieldDiff(
          fieldLabel: strings.boxBarcodeLabel,
          localValue: local.boxBarcode.isEmpty ? '—' : local.boxBarcode,
          remoteValue: remote.boxBarcode.isEmpty ? '—' : remote.boxBarcode,
        ),
      );
    }
    if (local.unitWeight.trim() != remote.unitWeight.trim()) {
      diffs.add(
        SyncFieldDiff(
          fieldLabel: strings.unitWeightLabel,
          localValue: local.unitWeight.isEmpty ? '—' : local.unitWeight,
          remoteValue: remote.unitWeight.isEmpty ? '—' : remote.unitWeight,
        ),
      );
    }
    if (local.unit.trim() != remote.unit.trim()) {
      diffs.add(
        SyncFieldDiff(
          fieldLabel: strings.unitMeasureLabel,
          localValue: local.unit.isEmpty ? '—' : local.unit,
          remoteValue: remote.unit.isEmpty ? '—' : remote.unit,
        ),
      );
    }
    return diffs;
  }

  Map<String, dynamic> _productToSheetRow(Product p) {
    return {
      'id': p.id,
      'name': p.name,
      'category': p.category,
      'sku': p.sku,
      'costPrice': p.costPrice,
      'sellPrice': p.sellPrice,
      'wholesalePrice': p.wholesalePrice > 0 ? p.wholesalePrice : '',
      'wholesaleMinQty': p.wholesaleMinQty > 0 ? p.wholesaleMinQty : '',
      'stock': p.stock,
      'lowStockThreshold': p.lowStockThreshold,
      'packQty': p.packQty,
      'boxQty': p.boxQty,
      'packBarcode': p.packBarcode,
      'boxBarcode': p.boxBarcode,
      'unitWeight': p.unitWeight,
      'unit': p.unit,
      'nomenclature': p.nomenclature,
      'printName': p.printName,
      'updatedAt': p.updatedAt.toIso8601String(),
    };
  }

  Product _productFromSheetRow(Map<String, dynamic> row, DateTime fallbackNow) {
    double parseDouble(dynamic val) {
      if (val is num) return val.toDouble();
      final clean = '${val ?? ''}'.trim().replaceAll(' ', '').replaceAll(',', '.');
      return double.tryParse(clean) ?? 0.0;
    }

    int parseInt(dynamic val, {int fallback = 0}) {
      if (val is num) return val.round();
      final clean = '${val ?? ''}'.trim().replaceAll(' ', '');
      return int.tryParse(clean) ?? fallback;
    }

    String parseStr(dynamic val) => '${val ?? ''}'.trim();

    final cat = InputNormalizer.normalizeDisplayName(parseStr(row['category']));
    final updatedRaw = parseStr(row['updatedAt']);
    return Product(
      id: parseStr(row['id']),
      name: InputNormalizer.normalizeDisplayName(parseStr(row['name'])),
      category: cat.isEmpty ? 'General' : cat,
      sku: InputNormalizer.normalizeBarcode(parseStr(row['sku'])),
      nomenclature:
          InputNormalizer.normalizeDisplayName(parseStr(row['nomenclature'])),
      printName:
          InputNormalizer.normalizeDisplayName(parseStr(row['printName'])),
      packQty: InputNormalizer.normalizeDisplayName(parseStr(row['packQty'])),
      boxQty: InputNormalizer.normalizeDisplayName(parseStr(row['boxQty'])),
      packBarcode:
          InputNormalizer.normalizeBarcode(parseStr(row['packBarcode'])),
      boxBarcode:
          InputNormalizer.normalizeBarcode(parseStr(row['boxBarcode'])),
      unitWeight: parseStr(row['unitWeight']),
      unit: parseStr(row['unit']),
      costPrice: parseDouble(row['costPrice']).clamp(0.0, double.infinity),
      sellPrice: parseDouble(row['sellPrice']).clamp(0.0, double.infinity),
      wholesalePrice:
          parseDouble(row['wholesalePrice']).clamp(0.0, double.infinity),
      wholesaleMinQty:
          parseInt(row['wholesaleMinQty']).clamp(0, 999999),
      stock: parseDouble(row['stock']).clamp(-9999999.0, 9999999.0),
      lowStockThreshold: parseInt(row['lowStockThreshold'], fallback: 5).clamp(0, 999999),
      updatedAt: DateTime.tryParse(updatedRaw) ?? fallbackNow,
    );
  }
}
