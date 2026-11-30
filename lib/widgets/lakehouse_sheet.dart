import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../models/lakehouse.dart';
import '../state/shop_controller.dart';

enum _LakeTab { gold, bronze, schema }

class LakehouseSheet extends StatefulWidget {
  const LakehouseSheet({super.key, required this.controller});

  final ShopController controller;

  @override
  State<LakehouseSheet> createState() => _LakehouseSheetState();
}

class _LakehouseSheetState extends State<LakehouseSheet> {
  _LakeTab _tab = _LakeTab.gold;
  late final TextEditingController _sqlCtrl;
  String _activePresetId = 'monthly_pnl';
  LakehouseQueryResult? _result;
  String? _sqlError;
  bool _running = false;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    final presets = widget.controller.lakehousePresets;
    _sqlCtrl = TextEditingController(
      text: presets.isNotEmpty
          ? presets.first.sql
          : 'SELECT * FROM gold_monthly_pnl LIMIT 24',
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncAndRunInitial();
    });
  }

  @override
  void dispose() {
    _sqlCtrl.dispose();
    super.dispose();
  }

  Future<void> _syncAndRunInitial() async {
    if (!mounted) return;
    if (widget.controller.lakehouseSummary != null) {
      await _runSql(_sqlCtrl.text);
      return;
    }
    setState(() => _syncing = true);
    try {
      await widget.controller.syncLakehouse();
      if (!mounted) return;
      await _runSql(_sqlCtrl.text);
    } catch (e) {
      if (mounted) setState(() => _sqlError = '$e');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _syncOnly() async {
    if (_syncing) return;
    setState(() {
      _syncing = true;
      _sqlError = null;
    });
    try {
      await widget.controller.syncLakehouse();
      if (mounted && _sqlCtrl.text.trim().isNotEmpty) {
        await _runSql(_sqlCtrl.text);
      }
    } catch (e) {
      if (mounted) setState(() => _sqlError = '$e');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _runSql(String sql) async {
    if (_running) return;
    setState(() {
      _running = true;
      _sqlError = null;
    });
    try {
      final res = await widget.controller.runLakehouseSql(sql);
      if (!mounted) return;
      setState(() => _result = res);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sqlError = '$e';
        _result = null;
      });
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  void _selectTableToQuery(String tableName) {
    final sql = 'SELECT * FROM $tableName LIMIT 50';
    setState(() {
      _tab = _LakeTab.gold;
      _activePresetId = '';
      _sqlCtrl.text = sql;
    });
    _runSql(sql);
  }

  Future<void> _copyResultTsv() async {
    final res = _result;
    if (res == null || res.rows.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: res.toTsv()));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(widget.controller.strings.copiedToClipboardMsg)),
    );
  }

  Future<void> _shareResultCsv() async {
    final res = _result;
    if (res == null || res.rows.isEmpty) return;
    final bytes = Uint8List.fromList(utf8.encode(res.toCsv()));
    final stamp = DateTime.now().toIso8601String().split('T').first;
    await Share.shareXFiles(
      [
        XFile.fromData(
          bytes,
          name: 'lumio_lakehouse_$stamp.csv',
          mimeType: 'text/csv',
        ),
      ],
      subject: 'Lumio SQL Lakehouse ($stamp)',
    );
  }

  Future<void> _showIngestRawDialog() async {
    final strings = widget.controller.strings;
    final nameCtrl = TextEditingController(text: 'kaspi_report');
    final rawCtrl = TextEditingController();
    String? dialogError;

    final result = await showDialog<({String name, String content})>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) => AlertDialog(
          title: Text(strings.lakeIngestDialogTitle),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(
                      labelText: strings.lakeTableNameLabel,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: rawCtrl,
                    maxLines: 6,
                    decoration: InputDecoration(
                      hintText: strings.lakeRawPasteHint,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final clip =
                            await Clipboard.getData(Clipboard.kTextPlain);
                        final text = clip?.text ?? '';
                        if (text.trim().isNotEmpty) {
                          setDialogState(() {
                            rawCtrl.text = text;
                            dialogError = null;
                          });
                        }
                      },
                      icon: const Icon(Icons.content_paste, size: 18),
                      label: const Text('Вставить из буфера'),
                    ),
                  ),
                  if (dialogError != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      dialogError!,
                      style: TextStyle(
                        color: Theme.of(dialogCtx).colorScheme.error,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () {
                if (rawCtrl.text.trim().isEmpty) {
                  setDialogState(() => dialogError = strings.lakeRawPasteHint);
                  return;
                }
                Navigator.of(dialogCtx).pop((
                  name: nameCtrl.text.trim(),
                  content: rawCtrl.text,
                ));
              },
              child: Text(strings.confirm),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    rawCtrl.dispose();

    if (result == null || !mounted) return;
    try {
      final entry = await widget.controller.ingestRawDataToLakehouse(
        fileName: result.name.isEmpty ? 'raw_import.csv' : '${result.name}.csv',
        rawContent: result.content,
        customTableName: result.name,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(strings.lakeIngestedMsg(entry.tableName, entry.rowCount)),
        ),
      );
      _selectTableToQuery(entry.tableName);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$e')),
      );
    }
  }

  static String _fmtBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  static String _fmtCell(Object? value) {
    if (value == null) return '—';
    if (value is double) {
      if (value == value.roundToDouble()) return value.toStringAsFixed(0);
      return value.toStringAsFixed(2);
    }
    return '$value';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final theme = Theme.of(context);
        final strings = widget.controller.strings;
        final summary = widget.controller.lakehouseSummary;
        final presets = widget.controller.lakehousePresets;
        final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

        return SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.90,
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + bottomInset),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.storage_rounded,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        strings.lakehouseTitle,
                        style: theme.textTheme.titleLarge,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      tooltip: strings.lakeSyncBtn,
                      onPressed: _syncing ? null : _syncOnly,
                      icon: _syncing
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.sync),
                    ),
                    IconButton(
                      tooltip: strings.close,
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: CustomScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    slivers: [
                      SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildSummaryBanner(theme, summary),
                            const SizedBox(height: 10),
                            SegmentedButton<_LakeTab>(
                              showSelectedIcon: false,
                              segments: [
                                ButtonSegment(
                                  value: _LakeTab.gold,
                                  label: Text(
                                    strings.lakeTabGold,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                ButtonSegment(
                                  value: _LakeTab.bronze,
                                  label: Text(
                                    '${strings.lakeTabBronze} (${summary?.bronzeFilesCount ?? 0})',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                ButtonSegment(
                                  value: _LakeTab.schema,
                                  label: Text(
                                    '${strings.lakeTabSchema} (${summary?.schemas.length ?? 0})',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                              selected: {_tab},
                              onSelectionChanged: (sel) =>
                                  setState(() => _tab = sel.first),
                            ),
                            const SizedBox(height: 10),
                            if (_tab == _LakeTab.gold)
                              _buildGoldSqlTab(theme, presets)
                            else if (_tab == _LakeTab.bronze)
                              _buildBronzeTab(theme, summary)
                            else
                              _buildSchemaTab(theme, summary),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSummaryBanner(ThemeData theme, LakehouseSummary? summary) {
    final rawText = summary != null ? _fmtBytes(summary.totalRawBytes) : '—';
    final gzText = summary != null ? _fmtBytes(summary.totalStoredBytes) : '—';
    final savings = summary != null
        ? '${summary.savingsPercent.toStringAsFixed(0)}%'
        : '—';
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  summary != null
                      ? 'Bronze: ${summary.bronzeFilesCount} файлов ($rawText → $gzText, -$savings)'
                      : widget.controller.strings.lakehouseSubtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (summary != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    summary.engineName,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onPrimaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
          if (summary != null) ...[
            const SizedBox(height: 4),
            Text(
              'Silver/Gold SQL: ${summary.schemas.length} таблиц и витрин • '
              'Подключённых сырых таблиц: ${summary.externalTablesCount}',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildGoldSqlTab(ThemeData theme, List<LakehousePreset> presets) {
    final strings = widget.controller.strings;
    final res = _result;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 38,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: presets.length,
            separatorBuilder: (_, _) => const SizedBox(width: 6),
            itemBuilder: (_, idx) {
              final preset = presets[idx];
              return ChoiceChip(
                visualDensity: VisualDensity.compact,
                label: Text(preset.title),
                selected: _activePresetId == preset.id,
                onSelected: (_) {
                  setState(() {
                    _activePresetId = preset.id;
                    _sqlCtrl.text = preset.sql;
                  });
                  _runSql(preset.sql);
                },
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _sqlCtrl,
          minLines: 2,
          maxLines: 4,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          decoration: InputDecoration(
            hintText: strings.lakeSqlHint,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            FilledButton.icon(
              onPressed: _running ? null : () => _runSql(_sqlCtrl.text),
              icon: _running
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.play_arrow, size: 18),
              label: Text(strings.lakeRunSqlBtn),
            ),
            if (res != null && res.rows.isNotEmpty) ...[
              OutlinedButton.icon(
                onPressed: _copyResultTsv,
                icon: const Icon(Icons.content_copy, size: 16),
                label: const Text('TSV'),
              ),
              OutlinedButton.icon(
                onPressed: _shareResultCsv,
                icon: const Icon(Icons.share_outlined, size: 16),
                label: const Text('CSV'),
              ),
            ],
          ],
        ),
        if (_sqlError != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              _sqlError!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
          ),
        ],
        if (res != null) ...[
          const SizedBox(height: 10),
          Text(
            strings.lakeQueryMeta(res.rows.length, res.elapsedMs, res.engine) +
                (res.truncated ? ' (max ${res.rows.length}/${res.totalRowCount})' : ''),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          if (res.rows.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(child: Text(strings.lakeNoRowsMsg)),
            )
          else
            Container(
              decoration: BoxDecoration(
                border: Border.all(color: theme.colorScheme.outlineVariant),
                borderRadius: BorderRadius.circular(10),
              ),
              clipBehavior: Clip.antiAlias,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  headingRowHeight: 34,
                  dataRowMinHeight: 32,
                  dataRowMaxHeight: 44,
                  columnSpacing: 16,
                  horizontalMargin: 12,
                  headingRowColor: WidgetStatePropertyAll(
                    theme.colorScheme.surfaceContainerHighest,
                  ),
                  columns: [
                    for (final col in res.columns)
                      DataColumn(
                        label: Text(
                          col,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                  rows: [
                    for (final row in res.rows)
                      DataRow(
                        cells: [
                          for (final col in res.columns)
                            DataCell(
                              Text(
                                _fmtCell(row[col]),
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildBronzeTab(ThemeData theme, LakehouseSummary? summary) {
    final strings = widget.controller.strings;
    final files = summary?.manifest.files ?? const <LakehouseRawFile>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.tonalIcon(
          onPressed: _showIngestRawDialog,
          icon: const Icon(Icons.upload_file_outlined),
          label: Text(strings.lakeIngestRawBtn),
        ),
        const SizedBox(height: 10),
        if (files.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Center(child: Text(strings.lakeNoRowsMsg)),
          )
        else
          for (final f in files)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                dense: true,
                onTap: () => _selectTableToQuery(f.tableName),
                leading: Icon(
                  f.isExternal
                      ? Icons.table_chart_outlined
                      : Icons.folder_zip_outlined,
                  color: f.isExternal
                      ? theme.colorScheme.tertiary
                      : theme.colorScheme.primary,
                ),
                title: Text(
                  f.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  'SQL: ${f.tableName} • ${f.rowCount} строк • '
                  '${_fmtBytes(f.rawBytes)} → ${_fmtBytes(f.storedBytes)} '
                  '(-${f.savingsPercent.toStringAsFixed(0)}%)',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: f.isExternal
                    ? IconButton(
                        tooltip: strings.delete,
                        icon: const Icon(Icons.delete_outline, size: 18),
                        onPressed: () =>
                            widget.controller.removeLakehouseExternalFile(f.id),
                      )
                    : const Icon(Icons.play_arrow, size: 18),
              ),
            ),
      ],
    );
  }

  Widget _buildSchemaTab(ThemeData theme, LakehouseSummary? summary) {
    final schemas = summary?.schemas ?? const <LakehouseTableSchema>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final schema in schemas)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: switch (schema.layer) {
                            'gold' => Colors.amber.shade100,
                            'external' => theme.colorScheme.tertiaryContainer,
                            'bronze' => Colors.brown.shade100,
                            _ => theme.colorScheme.secondaryContainer,
                          },
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          schema.layer.toUpperCase(),
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          schema.name,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w700,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        '${schema.rowCount}',
                        style: theme.textTheme.labelSmall,
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'SELECT *',
                        onPressed: () => _selectTableToQuery(schema.name),
                        icon: const Icon(Icons.play_arrow, size: 18),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final col in schema.columns.entries)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: theme.colorScheme.outlineVariant,
                            ),
                          ),
                          child: Text(
                            '${col.key}: ${col.value}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontFamily: 'monospace',
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
