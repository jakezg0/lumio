import 'package:flutter/material.dart';

import '../models/product.dart';
import '../state/shop_controller.dart';
import 'formatters.dart';

class CurrencyRepriceSheet extends StatefulWidget {
  const CurrencyRepriceSheet({super.key, required this.controller});

  final ShopController controller;

  @override
  State<CurrencyRepriceSheet> createState() => _CurrencyRepriceSheetState();
}

class _CurrencyRepriceSheetState extends State<CurrencyRepriceSheet> {
  static const _currencies = ['USD', 'CNY', 'RUB', 'EUR'];

  String _currency = 'USD';
  bool _linkedOnly = true;
  String? _selectedCategory;
  int _roundingStep = 50;
  bool _updateCostAndRate = true;

  final _oldRateCtrl = TextEditingController();
  final _newRateCtrl = TextEditingController();
  final Set<String> _selectedIds = {};
  final Map<String, TextEditingController> _sellCtrls = {};

  @override
  void initState() {
    super.initState();
    final hasAnyLinked = widget.controller.products.any((p) => p.hasForeignCost);
    if (hasAnyLinked) {
      final firstLinked =
          widget.controller.products.firstWhere((p) => p.hasForeignCost);
      _currency = _currencies.contains(firstLinked.purchaseCurrency)
          ? firstLinked.purchaseCurrency
          : 'USD';
      _linkedOnly = true;
    } else {
      _linkedOnly = false;
    }
    _prefillOldRate();
  }

  @override
  void dispose() {
    _oldRateCtrl.dispose();
    _newRateCtrl.dispose();
    for (final c in _sellCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _prefillOldRate() {
    final linked = widget.controller.products.where(
      (p) =>
          p.purchaseCurrency.toUpperCase() == _currency &&
          p.purchaseExchangeRate > 0,
    );
    if (linked.isNotEmpty) {
      final r = linked.first.purchaseExchangeRate;
      _oldRateCtrl.text =
          r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toStringAsFixed(2);
    } else {
      _oldRateCtrl.clear();
    }
  }

  double? get _oldRate {
    final v = double.tryParse(_oldRateCtrl.text.trim().replaceAll(',', '.'));
    return (v != null && v > 0) ? v : null;
  }

  double? get _newRate {
    final v = double.tryParse(_newRateCtrl.text.trim().replaceAll(',', '.'));
    return (v != null && v > 0) ? v : null;
  }

  double _roundPrice(double raw) {
    if (_roundingStep <= 1) return raw.roundToDouble();
    return (raw / _roundingStep).round() * _roundingStep.toDouble();
  }

  List<Product> _targetProducts() {
    return widget.controller.products.where((p) {
      if (_linkedOnly) {
        return p.purchaseCurrency.toUpperCase() == _currency &&
            p.hasForeignCost;
      }
      if (_selectedCategory != null && p.category != _selectedCategory) {
        return false;
      }
      return true;
    }).toList();
  }

  ({double newCost, double suggestedSell, double? suggestedWholesale})
      _computePreview(Product p) {
    final newR = _newRate;
    final oldR = _oldRate ?? (p.purchaseExchangeRate > 0 ? p.purchaseExchangeRate : null);
    if (newR == null) {
      return (
        newCost: p.costPrice,
        suggestedSell: p.sellPrice,
        suggestedWholesale: p.hasWholesalePrice ? p.wholesalePrice : null,
      );
    }

    double newCost = p.costPrice;
    double ratio = 1.0;

    if (p.hasForeignCost && p.purchaseCurrency.toUpperCase() == _currency) {
      newCost = p.costAtExchangeRate(newR) ?? p.costPrice;
      if (p.costPrice > 0) {
        ratio = newCost / p.costPrice;
      } else if (oldR != null && oldR > 0) {
        ratio = newR / oldR;
      }
    } else if (oldR != null && oldR > 0) {
      ratio = newR / oldR;
      if (p.costPrice > 0) {
        newCost = ((p.costPrice * ratio) * 100).roundToDouble() / 100;
      }
    }

    final rawSell = p.sellPrice > 0 ? p.sellPrice * ratio : 0.0;
    final suggestedSell = rawSell > 0 ? _roundPrice(rawSell) : p.sellPrice;
    final suggestedWholesale = p.hasWholesalePrice
        ? _roundPrice(p.wholesalePrice * ratio)
        : null;

    return (
      newCost: newCost,
      suggestedSell: suggestedSell,
      suggestedWholesale: suggestedWholesale,
    );
  }

  void _recalculateControllers() {
    final list = _targetProducts();
    _selectedIds.clear();
    for (final p in list) {
      final preview = _computePreview(p);
      final ctrl = _sellCtrls.putIfAbsent(p.id, () => TextEditingController());
      ctrl.text = preview.suggestedSell.toStringAsFixed(0);
      if ((preview.suggestedSell - p.sellPrice).abs() > 0.5) {
        _selectedIds.add(p.id);
      }
    }
  }

  Future<void> _applyReprice() async {
    final newR = _newRate;
    if (newR == null) return;
    final oldR = _oldRate;
    final strings = widget.controller.strings;
    final list = _targetProducts();
    final updates = <({
      String productId,
      double? newCostPrice,
      double newSellPrice,
      double? newWholesalePrice,
      String? purchaseCurrency,
      double? purchaseExchangeRate,
      double? purchaseForeignCost,
    })>[];

    for (final p in list) {
      if (!_selectedIds.contains(p.id)) continue;
      final preview = _computePreview(p);
      final customSell = double.tryParse(
        (_sellCtrls[p.id]?.text ?? '').trim().replaceAll(',', '.'),
      );
      final nextSell =
          (customSell != null && customSell > 0) ? customSell : preview.suggestedSell;

      double? nextForeignCost;
      if (_updateCostAndRate) {
        if (p.hasForeignCost && p.purchaseCurrency.toUpperCase() == _currency) {
          nextForeignCost = p.purchaseForeignCost;
        } else if (oldR != null && oldR > 0 && p.costPrice > 0) {
          nextForeignCost = ((p.costPrice / oldR) * 1000).roundToDouble() / 1000;
        }
      }

      updates.add((
        productId: p.id,
        newCostPrice: _updateCostAndRate ? preview.newCost : null,
        newSellPrice: nextSell,
        newWholesalePrice: preview.suggestedWholesale,
        purchaseCurrency: _updateCostAndRate ? _currency : null,
        purchaseExchangeRate: _updateCostAndRate ? newR : null,
        purchaseForeignCost: nextForeignCost,
      ));
    }

    if (updates.isEmpty) return;
    final count = await widget.controller.repriceProductsByExchangeRate(
      updates: updates,
    );
    if (!mounted) return;
    Navigator.of(context).pop(count);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(strings.repriceAppliedMsg(count))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.controller.strings;
    final currency = widget.controller.currency;
    final theme = Theme.of(context);
    final categories = widget.controller.categories;
    final products = _targetProducts();
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    final oldR = _oldRate;
    final newR = _newRate;
    final pctChange = (oldR != null && oldR > 0 && newR != null && newR > 0)
        ? ((newR - oldR) / oldR) * 100
        : null;

    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.90,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 12, 16, bottomInset + 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    strings.currencyRepriceTitle,
                    style: theme.textTheme.titleLarge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Expanded(
              child: CustomScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            for (final code in _currencies)
                              ChoiceChip(
                                visualDensity: VisualDensity.compact,
                                label: Text(code),
                                selected: _currency == code,
                                onSelected: (_) {
                                  setState(() {
                                    _currency = code;
                                    _prefillOldRate();
                                    _recalculateControllers();
                                  });
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SegmentedButton<bool>(
                          showSelectedIcon: false,
                          segments: [
                            ButtonSegment(
                              value: true,
                              label: Text(strings.repriceLinkedOnlyOption),
                            ),
                            ButtonSegment(
                              value: false,
                              label: Text(strings.repriceByCategoryOption),
                            ),
                          ],
                          selected: {_linkedOnly},
                          onSelectionChanged: (sel) {
                            setState(() {
                              _linkedOnly = sel.first;
                              _recalculateControllers();
                            });
                          },
                        ),
                        if (!_linkedOnly && categories.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          SizedBox(
                            height: 36,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: ChoiceChip(
                                    visualDensity: VisualDensity.compact,
                                    label: Text(strings.allCategory),
                                    selected: _selectedCategory == null,
                                    onSelected: (_) {
                                      setState(() {
                                        _selectedCategory = null;
                                        _recalculateControllers();
                                      });
                                    },
                                  ),
                                ),
                                for (final cat in categories)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: ChoiceChip(
                                      visualDensity: VisualDensity.compact,
                                      label: Text(cat),
                                      selected: _selectedCategory == cat,
                                      onSelected: (_) {
                                        setState(() {
                                          _selectedCategory = cat;
                                          _recalculateControllers();
                                        });
                                      },
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _oldRateCtrl,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                  decimal: true,
                                ),
                                onTap: () => selectAllText(_oldRateCtrl),
                                onChanged: (_) =>
                                    setState(_recalculateControllers),
                                decoration: InputDecoration(
                                  labelText:
                                      '${strings.oldExchangeRateLabel} ($_currency)',
                                  border: const OutlineInputBorder(),
                                  isDense: true,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: _newRateCtrl,
                                autofocus: true,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                  decimal: true,
                                ),
                                onTap: () => selectAllText(_newRateCtrl),
                                onChanged: (_) =>
                                    setState(_recalculateControllers),
                                decoration: InputDecoration(
                                  labelText:
                                      '${strings.newExchangeRateLabel} ($_currency)',
                                  border: const OutlineInputBorder(),
                                  isDense: true,
                                  suffixText: pctChange != null
                                      ? '${pctChange >= 0 ? '+' : ''}${pctChange.toStringAsFixed(1)}%'
                                      : null,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              '${strings.roundingStepLabel}:',
                              style: theme.textTheme.bodySmall,
                            ),
                            for (final step in const [0, 10, 50, 100])
                              ChoiceChip(
                                visualDensity: VisualDensity.compact,
                                label: Text(
                                  step == 0
                                      ? strings.noRoundingOption
                                      : '$step',
                                ),
                                selected: _roundingStep == step,
                                onSelected: (_) {
                                  setState(() {
                                    _roundingStep = step;
                                    _recalculateControllers();
                                  });
                                },
                              ),
                          ],
                        ),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                          value: _updateCostAndRate,
                          onChanged: (v) =>
                              setState(() => _updateCostAndRate = v ?? true),
                          title: Text(
                            strings.updateCostAndRateLabel,
                            style: theme.textTheme.bodySmall,
                          ),
                          controlAffinity: ListTileControlAffinity.leading,
                        ),
                        const Divider(height: 1),
                      ],
                    ),
                  ),
                  if (products.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(
                            _linkedOnly
                                ? strings.noLinkedCurrencyGoodsMsg
                                : strings.noGoodsMatch,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    )
                  else
                    SliverList.separated(
                      itemCount: products.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final p = products[index];
                        final preview = _computePreview(p);
                        final ctrl = _sellCtrls.putIfAbsent(
                          p.id,
                          () => TextEditingController(
                            text: preview.suggestedSell.toStringAsFixed(0),
                          ),
                        );
                        final selected = _selectedIds.contains(p.id);
                        final marginAtOldSell = p.sellPrice > 0
                            ? ((p.sellPrice - preview.newCost) / p.sellPrice) *
                                100
                            : 0.0;
                        final isMarginLow = newR != null &&
                            preview.newCost > p.costPrice + 0.009 &&
                            marginAtOldSell < 15;

                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            children: [
                              Checkbox(
                                value: selected,
                                onChanged: (v) {
                                  setState(() {
                                    if (v == true) {
                                      _selectedIds.add(p.id);
                                    } else {
                                      _selectedIds.remove(p.id);
                                    }
                                  });
                                },
                              ),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      p.name,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      '${strings.costShort}: ${formatMoney(p.costPrice, currency)} → ${formatMoney(preview.newCost, currency)} • ${strings.sellShort}: ${formatMoney(p.sellPrice, currency)}',
                                      style: theme.textTheme.bodySmall,
                                    ),
                                    if (isMarginLow)
                                      Text(
                                        strings.marginDropAtNewRateLabel(
                                          marginAtOldSell.toStringAsFixed(0),
                                        ),
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                          color: theme.colorScheme.error,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 92,
                                child: TextField(
                                  controller: ctrl,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                                  onTap: () => selectAllText(ctrl),
                                  onChanged: (_) {
                                    if (!selected) {
                                      setState(() => _selectedIds.add(p.id));
                                    }
                                  },
                                  decoration: InputDecoration(
                                    labelText: strings.sellShort,
                                    border: const OutlineInputBorder(),
                                    isDense: true,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: (newR != null && _selectedIds.isNotEmpty)
                  ? _applyReprice
                  : null,
              child: Text(strings.applyRepriceBtn(_selectedIds.length)),
            ),
          ],
        ),
      ),
    );
  }
}
