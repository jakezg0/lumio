import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../models/kaspi_config.dart';
import '../models/sale.dart';
import '../services/export_service.dart';
import '../services/kaspi_service.dart';
import '../state/shop_controller.dart';
import 'formatters.dart';

class KaspiSyncSheet extends StatefulWidget {
  const KaspiSyncSheet({
    super.key,
    required this.controller,
  });

  final ShopController controller;

  @override
  State<KaspiSyncSheet> createState() => _KaspiSyncSheetState();
}

class _KaspiSyncSheetState extends State<KaspiSyncSheet> {
  late bool _enabled;
  late bool _useWorkerProxy;
  late bool _autoPushXml;
  late bool _autoPullOrders;
  late final TextEditingController _workerBaseUrlController;
  late final TextEditingController _merchantIdController;
  late final TextEditingController _companyController;
  late final TextEditingController _storeIdController;
  late final TextEditingController _apiTokenController;
  late final TextEditingController _xmlPushUrlController;
  late final TextEditingController _xmlSecretController;
  late final TextEditingController _markupController;
  late final TextEditingController _commissionController;
  late final TextEditingController _reserveController;
  bool _obscureToken = true;
  bool _busy = false;
  String? _statusMessage;
  String? _errorMessage;
  KaspiWorkerHealth? _workerHealth;

  @override
  void initState() {
    super.initState();
    final cfg = widget.controller.kaspiConfig;
    _enabled = cfg.enabled;
    _useWorkerProxy = cfg.useWorkerProxy ||
        (!cfg.isConfigured && cfg.apiToken.trim().isEmpty);
    _autoPushXml = cfg.autoPushXml;
    _autoPullOrders = cfg.autoPullOrders;
    _workerBaseUrlController = TextEditingController(text: cfg.workerBaseUrl);
    _merchantIdController = TextEditingController(text: cfg.merchantId);
    _companyController = TextEditingController(
      text: cfg.companyName.isNotEmpty
          ? cfg.companyName
          : widget.controller.shopName,
    );
    _storeIdController = TextEditingController(text: cfg.effectiveStoreId);
    _apiTokenController = TextEditingController(text: cfg.apiToken);
    _xmlPushUrlController = TextEditingController(text: cfg.xmlFeedPushUrl);
    _xmlSecretController = TextEditingController(text: cfg.xmlFeedSecret);
    _markupController = TextEditingController(
      text: cfg.defaultMarkupPercent == 0
          ? ''
          : (cfg.defaultMarkupPercent == cfg.defaultMarkupPercent.roundToDouble()
              ? cfg.defaultMarkupPercent.toStringAsFixed(0)
              : cfg.defaultMarkupPercent.toStringAsFixed(1)),
    );
    _commissionController = TextEditingController(
      text: cfg.commissionPercent <= 0
          ? ''
          : (cfg.commissionPercent == cfg.commissionPercent.roundToDouble()
              ? cfg.commissionPercent.toStringAsFixed(0)
              : cfg.commissionPercent.toStringAsFixed(1)),
    );
    _reserveController = TextEditingController(
      text: cfg.stockReserve > 0 ? '${cfg.stockReserve}' : '',
    );
  }

  @override
  void dispose() {
    _workerBaseUrlController.dispose();
    _merchantIdController.dispose();
    _companyController.dispose();
    _storeIdController.dispose();
    _apiTokenController.dispose();
    _xmlPushUrlController.dispose();
    _xmlSecretController.dispose();
    _markupController.dispose();
    _commissionController.dispose();
    _reserveController.dispose();
    super.dispose();
  }

  KaspiConfig _buildConfigFromForm() {
    final prev = widget.controller.kaspiConfig;
    final markup = double.tryParse(
          _markupController.text.trim().replaceAll(',', '.'),
        ) ??
        0.0;
    final commission = double.tryParse(
          _commissionController.text.trim().replaceAll(',', '.'),
        ) ??
        0.0;
    final reserve = int.tryParse(_reserveController.text.trim()) ?? 0;
    return prev.copyWith(
      enabled: _enabled,
      useWorkerProxy: _useWorkerProxy,
      workerBaseUrl: _workerBaseUrlController.text.trim(),
      merchantId: _merchantIdController.text.trim(),
      companyName: _companyController.text.trim(),
      storeId: _storeIdController.text.trim().isEmpty
          ? 'PP1'
          : _storeIdController.text.trim(),
      apiToken: _apiTokenController.text.trim(),
      xmlFeedPushUrl: _xmlPushUrlController.text.trim(),
      xmlFeedSecret: _xmlSecretController.text.trim(),
      defaultMarkupPercent: markup.clamp(-90.0, 500.0),
      commissionPercent: commission.clamp(0.0, 50.0),
      stockReserve: reserve.clamp(0, 9999),
      autoPushXml: _autoPushXml,
      autoPullOrders: _autoPullOrders,
    );
  }

  Future<void> _saveSettings() async {
    await widget.controller.updateKaspiConfig(_buildConfigFromForm());
    if (!mounted) return;
    setState(() {
      _statusMessage = widget.controller.strings.savedMsg;
      _errorMessage = null;
    });
  }

  Future<void> _checkServerHealth() async {
    await widget.controller.updateKaspiConfig(_buildConfigFromForm());
    setState(() {
      _busy = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      final health = await widget.controller.checkKaspiWorkerHealth();
      if (!mounted) return;
      setState(() {
        _workerHealth = health;
        _statusMessage = health.hasKaspiToken
            ? '24/7 Worker OK • XML: ${health.offersCount} • Заказов: ${health.cachedOrdersCount}'
            : 'Worker отвечает, но не задан секрет KASPI_API_TOKEN';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _syncOrders() async {
    await widget.controller.updateKaspiConfig(_buildConfigFromForm());
    setState(() {
      _busy = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      final res = await widget.controller.syncKaspiOrders(
        daysBack: 7,
        forceRefresh: true,
      );
      if (!mounted) return;
      final strings = widget.controller.strings;
      setState(() {
        _statusMessage = strings.kaspiOrdersSyncedMsg(
          res.importedCount,
          res.cancelledRestoredCount,
          res.unmatchedSkus.length,
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pushXml() async {
    await widget.controller.updateKaspiConfig(_buildConfigFromForm());
    setState(() {
      _busy = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      final res = await widget.controller.pushKaspiXmlFeed();
      if (!mounted) return;
      setState(() {
        _statusMessage = widget.controller.strings.kaspiXmlPushedMsg(
          res.includedCount,
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _shareXml() async {
    await widget.controller.updateKaspiConfig(_buildConfigFromForm());
    final res = widget.controller.buildKaspiPriceListXml(
      includeAllWithSku: widget.controller.kaspiProductsCount == 0,
    );
    final bytes = Uint8List.fromList(utf8.encode(res.xml));
    try {
      await ExportService.saveExportFile('kaspi_catalog.xml', res.xml);
    } catch (_) {}
    await Share.shareXFiles(
      [
        XFile.fromData(
          bytes,
          name: 'kaspi_catalog.xml',
          mimeType: 'application/xml',
        ),
      ],
      subject: 'Kaspi Catalog XML (${res.includedCount})',
    );
    if (!mounted) return;
    setState(() {
      _statusMessage = 'kaspi_catalog.xml (${res.includedCount})';
      _errorMessage = null;
    });
  }

  Future<void> _copyText(String text, String msg) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _enableAllValid() async {
    final added = await widget.controller.enableKaspiForAllValidSkuProducts();
    if (!mounted) return;
    setState(() {
      _statusMessage = widget.controller.strings.kaspiEnabledCountMsg(added);
      _errorMessage = null;
    });
  }

  Future<void> _acceptOrder(Sale sale) async {
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      await widget.controller.acceptKaspiOrder(sale);
      if (!mounted) return;
      setState(() {
        _statusMessage = widget.controller.strings.kaspiOrderAcceptedMsg;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final strings = widget.controller.strings;
        final cfg = widget.controller.kaspiConfig;
        final previewCfg = _buildConfigFromForm();
        final publicXmlUrl = previewCfg.effectivePublicXmlUrl;
        final kaspiCount = widget.controller.kaspiProductsCount;
        final kaspiSales = widget.controller.kaspiSales;
        final xmlPreview = widget.controller.buildKaspiPriceListXml();
        final lastOrdersAt = DateTime.tryParse(cfg.lastOrdersSyncAt);
        final lastXmlAt = DateTime.tryParse(cfg.lastXmlPushAt);
        final maxHeight = MediaQuery.sizeOf(context).height * 0.9;

        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              16,
              0,
              16,
              16 + MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.store_mall_directory_outlined),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        strings.kaspiShopTitle,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: strings.close,
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Card(
                  margin: EdgeInsets.zero,
                  elevation: 0,
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          strings.kaspiSettingsSubtitle(
                            cfg.isConfigured && cfg.enabled,
                            kaspiCount,
                          ),
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'XML: ${xmlPreview.includedCount} • '
                          '${lastXmlAt != null ? formatDateTime(lastXmlAt) : '—'}'
                          '${lastOrdersAt != null ? ' • API: ${formatDateTime(lastOrdersAt)}' : ''}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        if (_workerHealth != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            '24/7 Cron: ${_workerHealth!.lastCronAt.isNotEmpty ? _workerHealth!.lastCronAt : 'ожидает'} • '
                            'Резерв заказов: ${_workerHealth!.pendingDeductionsCount} • '
                            'Telegram: ${_workerHealth!.hasTelegram ? 'ON' : 'OFF'}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          if (_workerHealth!.lastCronError.isNotEmpty)
                            Text(
                              _workerHealth!.lastCronError,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                            ),
                        ],
                        if (xmlPreview.warnings.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            xmlPreview.warnings.take(3).join('\n'),
                            style:
                                Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: Theme.of(context).colorScheme.error,
                                    ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (_statusMessage != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _statusMessage!,
                    style: TextStyle(
                      color: Colors.green.shade700,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (_errorMessage != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _errorMessage!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _busy ? null : _syncOrders,
                        icon: const Icon(Icons.sync, size: 18),
                        label: Text(strings.kaspiSyncOrdersBtn),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.tonalIcon(
                        onPressed: _busy ? null : _pushXml,
                        icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                        label: Text(strings.kaspiPushXmlBtn),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : _shareXml,
                        icon: const Icon(Icons.ios_share, size: 18),
                        label: Text(strings.kaspiShareXmlBtn),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : _enableAllValid,
                        icon: const Icon(Icons.playlist_add_check, size: 18),
                        label: Text(
                          strings.kaspiEnableAllValidBtn,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment<bool>(
                      value: true,
                      icon: const Icon(Icons.cloud_done_outlined, size: 18),
                      label: Text(strings.kaspiModeWorkerLabel),
                    ),
                    ButtonSegment<bool>(
                      value: false,
                      icon: const Icon(Icons.smartphone_outlined, size: 18),
                      label: Text(strings.kaspiModeDirectLabel),
                    ),
                  ],
                  selected: {_useWorkerProxy},
                  onSelectionChanged: (val) =>
                      setState(() => _useWorkerProxy = val.first),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(strings.kaspiEnabledSwitch),
                  value: _enabled,
                  onChanged: (v) => setState(() => _enabled = v),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _merchantIdController,
                        decoration: InputDecoration(
                          labelText: strings.kaspiMerchantIdLabel,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _storeIdController,
                        decoration: InputDecoration(
                          labelText: strings.kaspiStoreIdLabel,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _companyController,
                  decoration: InputDecoration(
                    labelText: strings.kaspiCompanyLabel,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                if (_useWorkerProxy) ...[
                  TextField(
                    controller: _workerBaseUrlController,
                    keyboardType: TextInputType.url,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: strings.kaspiWorkerBaseUrlLabel,
                      hintText: 'https://lumio-kaspi-sync.yourname.workers.dev',
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _xmlSecretController,
                    decoration: InputDecoration(
                      labelText: strings.kaspiXmlSecretLabel,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  if (publicXmlUrl.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .secondaryContainer
                            .withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  strings.kaspiPublicXmlUrlLabel,
                                  style: Theme.of(context).textTheme.labelSmall,
                                ),
                                Text(
                                  publicXmlUrl,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: strings.copyTextBtn,
                            onPressed: () => _copyText(
                              publicXmlUrl,
                              strings.copiedToClipboardMsg,
                            ),
                            icon: const Icon(Icons.copy, size: 18),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    strings.kaspiTokenOnServerHint,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _checkServerHealth,
                    icon: const Icon(Icons.monitor_heart_outlined, size: 18),
                    label: Text(strings.kaspiCheckServerBtn),
                  ),
                ] else ...[
                  TextField(
                    controller: _apiTokenController,
                    obscureText: _obscureToken,
                    decoration: InputDecoration(
                      labelText: strings.kaspiApiTokenLabel,
                      border: const OutlineInputBorder(),
                      isDense: true,
                      suffixIcon: IconButton(
                        onPressed: () =>
                            setState(() => _obscureToken = !_obscureToken),
                        icon: Icon(
                          _obscureToken
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 20,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _xmlPushUrlController,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(
                      labelText: strings.kaspiXmlPushUrlLabel,
                      hintText: 'https://your-shop.workers.dev/update-kaspi',
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _xmlSecretController,
                    decoration: InputDecoration(
                      labelText: strings.kaspiXmlSecretLabel,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _markupController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: InputDecoration(
                          labelText: strings.kaspiDefaultMarkupLabel,
                          hintText: '0',
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _reserveController,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: strings.kaspiStockReserveLabel,
                          hintText: '0',
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _commissionController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: strings.kaspiCommissionPercentLabel,
                    hintText: '12',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 4),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(strings.kaspiAutoPushXmlLabel),
                  value: _autoPushXml,
                  onChanged: (v) => setState(() => _autoPushXml = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(strings.kaspiAutoPullOrdersLabel),
                  value: _autoPullOrders,
                  onChanged: (v) => setState(() => _autoPullOrders = v),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: _busy ? null : _saveSettings,
                        child: Text(strings.saveChanges),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: () => _copyText(
                        KaspiService.cloudflareWorkerTemplate,
                        strings.kaspiWorkerCopiedMsg,
                      ),
                      icon: const Icon(Icons.code, size: 18),
                      label: const Text('Worker'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  strings.kaspiRecentOrdersTitle,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                if (kaspiSales.isEmpty)
                  Text(
                    strings.kaspiNoOrdersYet,
                    style: Theme.of(context).textTheme.bodySmall,
                  )
                else
                  for (final sale in kaspiSales.take(15))
                    Card(
                      margin: const EdgeInsets.only(bottom: 6),
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: BorderSide(
                          color: Theme.of(context).colorScheme.outlineVariant,
                        ),
                      ),
                      child: ListTile(
                        dense: true,
                        title: Text(
                          '#${sale.externalOrderCode.isNotEmpty ? sale.externalOrderCode : sale.receiptCode} • ${formatMoney(sale.total, widget.controller.currency)}',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          '${sale.customerName} • ${sale.externalOrderStatus.isNotEmpty ? sale.externalOrderStatus : 'Kaspi'} • ${formatDateTime(sale.createdAt)}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: sale.externalOrderStatus == 'APPROVED_BY_BANK'
                            ? FilledButton.tonal(
                                onPressed:
                                    _busy ? null : () => _acceptOrder(sale),
                                child: Text(strings.kaspiAcceptOrderBtn),
                              )
                            : null,
                      ),
                    ),
              ],
            ),
          ),
        );
      },
    );
  }
}
