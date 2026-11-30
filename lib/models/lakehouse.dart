class LakehouseRawFile {
  const LakehouseRawFile({
    required this.id,
    required this.name,
    required this.tableName,
    required this.zone,
    required this.entityType,
    required this.format,
    required this.partitionKey,
    required this.relativePath,
    required this.rowCount,
    required this.rawBytes,
    required this.storedBytes,
    required this.contentHash,
    required this.ingestedAt,
    this.minDate = '',
    this.maxDate = '',
    this.columns = const [],
    this.columnTypes = const {},
    this.isExternal = false,
  });

  final String id;
  final String name;
  final String tableName;
  final String zone;
  final String entityType;
  final String format;
  final String partitionKey;
  final String relativePath;
  final int rowCount;
  final int rawBytes;
  final int storedBytes;
  final String contentHash;
  final DateTime ingestedAt;
  final String minDate;
  final String maxDate;
  final List<String> columns;
  final Map<String, String> columnTypes;
  final bool isExternal;

  double get compressionRatio =>
      storedBytes > 0 ? rawBytes / storedBytes : 1.0;

  double get savingsPercent => rawBytes > 0
      ? ((rawBytes - storedBytes) / rawBytes * 100).clamp(0.0, 99.9)
      : 0.0;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'tableName': tableName,
        'zone': zone,
        'entityType': entityType,
        'format': format,
        'partitionKey': partitionKey,
        'relativePath': relativePath,
        'rowCount': rowCount,
        'rawBytes': rawBytes,
        'storedBytes': storedBytes,
        'contentHash': contentHash,
        'ingestedAt': ingestedAt.toIso8601String(),
        'minDate': minDate,
        'maxDate': maxDate,
        'columns': columns,
        'columnTypes': columnTypes,
        'isExternal': isExternal,
      };

  factory LakehouseRawFile.fromJson(Map<String, dynamic> json) {
    final rawCols = (json['columns'] as List?) ?? const [];
    final rawTypes = (json['columnTypes'] as Map?) ?? const {};
    return LakehouseRawFile(
      id: '${json['id'] ?? ''}',
      name: '${json['name'] ?? ''}',
      tableName: '${json['tableName'] ?? ''}',
      zone: '${json['zone'] ?? 'bronze'}',
      entityType: '${json['entityType'] ?? 'custom'}',
      format: '${json['format'] ?? 'ndjson.gz'}',
      partitionKey: '${json['partitionKey'] ?? ''}',
      relativePath: '${json['relativePath'] ?? ''}',
      rowCount: (json['rowCount'] as num?)?.toInt() ?? 0,
      rawBytes: (json['rawBytes'] as num?)?.toInt() ?? 0,
      storedBytes: (json['storedBytes'] as num?)?.toInt() ?? 0,
      contentHash: '${json['contentHash'] ?? ''}',
      ingestedAt:
          DateTime.tryParse('${json['ingestedAt'] ?? ''}') ?? DateTime.now(),
      minDate: '${json['minDate'] ?? ''}',
      maxDate: '${json['maxDate'] ?? ''}',
      columns: [for (final c in rawCols) '$c'],
      columnTypes: {
        for (final entry in rawTypes.entries) '${entry.key}': '${entry.value}',
      },
      isExternal: json['isExternal'] == true,
    );
  }
}

class LakehouseManifest {
  const LakehouseManifest({
    this.version = 1,
    required this.updatedAt,
    required this.files,
  });

  final int version;
  final DateTime updatedAt;
  final List<LakehouseRawFile> files;

  int get totalRawBytes => files.fold(0, (sum, f) => sum + f.rawBytes);
  int get totalStoredBytes => files.fold(0, (sum, f) => sum + f.storedBytes);
  int get totalRows => files.fold(0, (sum, f) => sum + f.rowCount);

  double get savingsPercent => totalRawBytes > 0
      ? ((totalRawBytes - totalStoredBytes) / totalRawBytes * 100)
          .clamp(0.0, 99.9)
      : 0.0;

  Map<String, dynamic> toJson() => {
        'version': version,
        'updatedAt': updatedAt.toIso8601String(),
        'files': files.map((f) => f.toJson()).toList(),
      };

  factory LakehouseManifest.fromJson(Map<String, dynamic> json) {
    final rawFiles = (json['files'] as List?) ?? const [];
    return LakehouseManifest(
      version: (json['version'] as num?)?.toInt() ?? 1,
      updatedAt:
          DateTime.tryParse('${json['updatedAt'] ?? ''}') ?? DateTime.now(),
      files: [
        for (final item in rawFiles)
          if (item is Map)
            LakehouseRawFile.fromJson(Map<String, dynamic>.from(item)),
      ],
    );
  }
}

class LakehouseTableSchema {
  const LakehouseTableSchema({
    required this.name,
    required this.layer,
    required this.rowCount,
    required this.columns,
    this.description = '',
    this.isView = false,
  });

  final String name;
  final String layer;
  final int rowCount;
  final Map<String, String> columns;
  final String description;
  final bool isView;
}

class LakehouseQueryResult {
  const LakehouseQueryResult({
    required this.sql,
    required this.columns,
    required this.rows,
    required this.elapsedMs,
    required this.engine,
    this.truncated = false,
    this.totalRowCount = 0,
  });

  final String sql;
  final List<String> columns;
  final List<Map<String, Object?>> rows;
  final int elapsedMs;
  final String engine;
  final bool truncated;
  final int totalRowCount;

  String toTsv() {
    if (columns.isEmpty) return '';
    final buf = StringBuffer();
    buf.writeln(columns.join('\t'));
    for (final row in rows) {
      buf.writeln(
        columns.map((c) => _cleanTsvCell(row[c])).join('\t'),
      );
    }
    return buf.toString();
  }

  String toCsv({String delimiter = ';'}) {
    if (columns.isEmpty) return '';
    final buf = StringBuffer('\uFEFF');
    buf.writeln(
      columns.map((c) => _csvCell(c, delimiter)).join(delimiter),
    );
    for (final row in rows) {
      buf.writeln(
        columns
            .map((c) => _csvCell(_formatCellValue(row[c]), delimiter))
            .join(delimiter),
      );
    }
    return buf.toString();
  }

  static String _cleanTsvCell(Object? value) =>
      _formatCellValue(value).replaceAll('\t', ' ').replaceAll('\n', ' ');

  static String _formatCellValue(Object? value) {
    if (value == null) return '';
    if (value is double) {
      if (value == value.roundToDouble()) return value.toStringAsFixed(0);
      return value.toStringAsFixed(2);
    }
    return '$value';
  }

  static String _csvCell(String raw, String delimiter) {
    final escaped = raw.replaceAll('"', '""');
    if (escaped.contains(delimiter) ||
        escaped.contains('"') ||
        escaped.contains('\n') ||
        escaped.contains('\r')) {
      return '"$escaped"';
    }
    return escaped;
  }
}

class LakehousePreset {
  const LakehousePreset({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.sql,
    this.category = 'gold',
  });

  final String id;
  final String title;
  final String subtitle;
  final String sql;
  final String category;
}

class LakehouseSummary {
  const LakehouseSummary({
    required this.manifest,
    required this.schemas,
    required this.engineName,
    required this.lastSyncAt,
    required this.lakeRootPath,
  });

  final LakehouseManifest manifest;
  final List<LakehouseTableSchema> schemas;
  final String engineName;
  final DateTime lastSyncAt;
  final String lakeRootPath;

  int get bronzeFilesCount => manifest.files.length;
  int get externalTablesCount =>
      manifest.files.where((f) => f.isExternal).length;
  int get totalRawBytes => manifest.totalRawBytes;
  int get totalStoredBytes => manifest.totalStoredBytes;
  double get savingsPercent => manifest.savingsPercent;
}
