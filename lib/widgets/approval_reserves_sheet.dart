import 'package:flutter/material.dart';

import '../models/sale.dart';
import '../services/input_normalizer.dart';
import '../services/whatsapp_launcher.dart';
import '../state/shop_controller.dart';
import 'formatters.dart';

Future<ApprovalReserve?> showReserveForApprovalDialog(
  BuildContext context,
  ShopController controller,
) async {
  final strings = controller.strings;
  final nameCtrl = TextEditingController();
  final phoneCtrl = TextEditingController();
  final noteCtrl = TextEditingController();
  final now = DateTime.now();
  var returnBy = DateTime(now.year, now.month, now.day, 18, 0);
  if (returnBy.isBefore(now)) {
    returnBy = DateTime(now.year, now.month, now.day, 20, 0);
    if (returnBy.isBefore(now)) {
      returnBy = now.add(const Duration(hours: 2));
    }
  }
  String? nameError;
  String? phoneError;
  final customers = controller.customers;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogCtx) => StatefulBuilder(
      builder: (dialogCtx, setDialogState) {
        final formattedTime = formatDateTime(returnBy);
        return AlertDialog(
          title: Text(strings.approvalReservesTitle),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: nameCtrl,
                  autofocus: true,
                  maxLength: 120,
                  onChanged: (_) {
                    if (nameError != null) {
                      setDialogState(() => nameError = null);
                    }
                  },
                  decoration: InputDecoration(
                    labelText: strings.reserveCustomerNameRequired,
                    errorText: nameError,
                    counterText: '',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                if (customers.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  SizedBox(
                    height: 34,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: customers.take(8).length,
                      separatorBuilder: (_, _) => const SizedBox(width: 6),
                      itemBuilder: (_, idx) {
                        final c = customers[idx];
                        return ActionChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(c.name),
                          onPressed: () {
                            setDialogState(() {
                              nameCtrl.text = c.name;
                              if (c.phone.isNotEmpty) {
                                phoneCtrl.text = c.phone;
                              }
                              nameError = null;
                            });
                          },
                        );
                      },
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: phoneCtrl,
                  keyboardType: TextInputType.phone,
                  maxLength: 24,
                  onChanged: (_) {
                    if (phoneError != null) {
                      setDialogState(() => phoneError = null);
                    }
                  },
                  decoration: InputDecoration(
                    labelText: strings.reserveCustomerPhoneLabel,
                    errorText: phoneError,
                    counterText: '',
                    prefixIcon: const Icon(Icons.phone_outlined, size: 18),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '${strings.reserveReturnByLabel}: $formattedTime',
                  style: Theme.of(dialogCtx).textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(strings.reserveTodayEvening18),
                      onPressed: () {
                        final n = DateTime.now();
                        setDialogState(() {
                          returnBy = DateTime(n.year, n.month, n.day, 18, 0);
                        });
                      },
                    ),
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(strings.reserveTodayEvening20),
                      onPressed: () {
                        final n = DateTime.now();
                        setDialogState(() {
                          returnBy = DateTime(n.year, n.month, n.day, 20, 0);
                        });
                      },
                    ),
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(strings.reserveTomorrowNoon),
                      onPressed: () {
                        final t = DateTime.now().add(const Duration(days: 1));
                        setDialogState(() {
                          returnBy = DateTime(t.year, t.month, t.day, 12, 0);
                        });
                      },
                    ),
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.schedule, size: 16),
                      label: Text(strings.reserveCustomTimeBtn),
                      onPressed: () async {
                        final date = await showDatePicker(
                          context: dialogCtx,
                          initialDate: returnBy,
                          firstDate: DateTime.now(),
                          lastDate: DateTime.now().add(const Duration(days: 60)),
                        );
                        if (date == null || !dialogCtx.mounted) return;
                        final time = await showTimePicker(
                          context: dialogCtx,
                          initialTime: TimeOfDay.fromDateTime(returnBy),
                        );
                        if (time == null || !dialogCtx.mounted) return;
                        setDialogState(() {
                          returnBy = DateTime(
                            date.year,
                            date.month,
                            date.day,
                            time.hour,
                            time.minute,
                          );
                        });
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: noteCtrl,
                  decoration: InputDecoration(
                    labelText: strings.reserveNoteHint,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () {
                var hasErr = false;
                if (nameCtrl.text.trim().isEmpty) {
                  nameError = strings.reserveCustomerNameRequired;
                  hasErr = true;
                }
                if (!InputNormalizer.isValidPhone(
                  phoneCtrl.text,
                  allowEmpty: true,
                )) {
                  phoneError = strings.invalidPhoneError;
                  hasErr = true;
                }
                if (hasErr) {
                  setDialogState(() {});
                  return;
                }
                Navigator.of(dialogCtx).pop(true);
              },
              child: Text(strings.confirm),
            ),
          ],
        );
      },
    ),
  );

  final cleanName = nameCtrl.text.trim();
  final cleanPhone = phoneCtrl.text.trim();
  final cleanNote = noteCtrl.text.trim();
  nameCtrl.dispose();
  phoneCtrl.dispose();
  noteCtrl.dispose();

  if (confirmed != true) return null;
  return controller.reserveCartForApproval(
    customerName: cleanName,
    customerPhone: cleanPhone,
    returnBy: returnBy,
    note: cleanNote,
  );
}

class ApprovalReservesSheet extends StatelessWidget {
  const ApprovalReservesSheet({super.key, required this.controller});

  final ShopController controller;

  Future<void> _settleReserve(
    BuildContext context,
    ApprovalReserve reserve,
  ) async {
    final strings = controller.strings;
    final keptCtrls = <String, TextEditingController>{
      for (final item in reserve.items)
        item.productId: TextEditingController(text: formatQty(item.quantity)),
    };

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(strings.reserveSettleDialogTitle),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final item in reserve.items) ...[
                Text(
                  '${item.productName} (${formatQty(item.quantity)})',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                TextField(
                  controller: keptCtrls[item.productId],
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  onTap: () => selectAllText(keptCtrls[item.productId]!),
                  decoration: InputDecoration(
                    labelText: strings.reserveKeptQtyLabel,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: Text(strings.confirm),
          ),
        ],
      ),
    );

    final kept = <String, double>{};
    for (final item in reserve.items) {
      final parsed = parseQty(keptCtrls[item.productId]!.text) ?? 0;
      kept[item.productId] = parsed.clamp(0.0, item.quantity);
    }
    for (final c in keptCtrls.values) {
      c.dispose();
    }
    if (confirmed != true || !context.mounted) return;

    await controller.settleApprovalReserveToCart(
      reserve.id,
      keptQuantities: kept,
    );
    if (!context.mounted) return;
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(strings.reserveLoadedToCartMsg)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final strings = controller.strings;
        final currency = controller.currency;
        final reserves = controller.approvalReserves;
        final theme = Theme.of(context);

        return SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.85,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        strings.approvalReservesTitle,
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    Text(
                      '${reserves.length}',
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: reserves.isEmpty
                      ? Center(
                          child: Text(strings.noInvoicesMsg),
                        )
                      : ListView.separated(
                          itemCount: reserves.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final r = reserves[index];
                            final overdue = r.isOverdue();
                            final returnTimeStr = formatDateTime(r.returnBy);
                            return Card(
                              margin: EdgeInsets.zero,
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            r.customerPhone.isNotEmpty
                                                ? '${r.customerName} • ${r.customerPhone}'
                                                : r.customerName,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                        Text(
                                          formatMoney(r.totalAmount, currency),
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '${strings.reserveReturnByLabel}: $returnTimeStr'
                                      '${overdue ? ' (${strings.overdueBadge})' : ''}',
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: overdue
                                            ? theme.colorScheme.error
                                            : Colors.deepOrange.shade700,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (r.note.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        r.note,
                                        style: theme.textTheme.bodySmall,
                                      ),
                                    ],
                                    const Divider(height: 14),
                                    for (final item in r.items)
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 1,
                                        ),
                                        child: Text(
                                          '• ${item.productName}: ${formatQty(item.quantity)} × ${formatMoney(item.unitPrice, currency)}',
                                          style: theme.textTheme.bodySmall,
                                        ),
                                      ),
                                    const SizedBox(height: 10),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 6,
                                      children: [
                                        OutlinedButton.icon(
                                          onPressed: () async {
                                            final itemsText = r.items
                                                .map(
                                                  (i) =>
                                                      '- ${i.productName} (${formatQty(i.quantity)})',
                                                )
                                                .join('\n');
                                            final msg =
                                                strings.reserveReminderMessage(
                                              customerName: r.customerName,
                                              returnTime: returnTimeStr,
                                              itemsList: itemsText,
                                              shopName: controller.shopName,
                                            );
                                            await WhatsAppLauncher
                                                .openChatOrShare(
                                              phone: r.customerPhone,
                                              message: msg,
                                              subject:
                                                  strings.approvalReservesTitle,
                                            );
                                          },
                                          icon: const Icon(
                                            Icons.chat_outlined,
                                            size: 16,
                                          ),
                                          label: Text(strings.remindWhatsAppBtn),
                                        ),
                                        OutlinedButton.icon(
                                          onPressed: () async {
                                            await controller
                                                .returnAllApprovalReserve(r.id);
                                            if (context.mounted) {
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                SnackBar(
                                                  content: Text(
                                                    strings.reserveReturnedAllMsg,
                                                  ),
                                                ),
                                              );
                                            }
                                          },
                                          icon: const Icon(
                                            Icons.undo,
                                            size: 16,
                                          ),
                                          label: Text(
                                            strings.reserveReturnAllBtn,
                                          ),
                                        ),
                                        FilledButton.tonalIcon(
                                          onPressed: () =>
                                              _settleReserve(context, r),
                                          icon: const Icon(
                                            Icons.point_of_sale,
                                            size: 16,
                                          ),
                                          label: Text(strings.reserveSettleBtn),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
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
