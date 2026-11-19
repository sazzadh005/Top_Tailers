import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_exception.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/order.dart';
import '../../models/payment.dart';
import '../../providers/orders_provider.dart';
import '../../widgets/common.dart';

/// Admin-only refund dialog for a CANCELLED order that was paid online.
/// Returns true when the refund was recorded.
///
/// Recording a refund marks the payment "Refunded", stores who did it and when,
/// and notifies the customer. Returning the money itself is done in the
/// merchant panel of the gateway used (AamarPay or SSLCommerz); the optional reference field keeps its refund or
/// transaction number with the order.
Future<bool> showRefundSheet(BuildContext context, {required AppOrder order}) async {
  final done = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _RefundSheet(order: order),
  );
  return done ?? false;
}

class _RefundSheet extends StatefulWidget {
  const _RefundSheet({required this.order});

  final AppOrder order;

  @override
  State<_RefundSheet> createState() => _RefundSheetState();
}

class _RefundSheetState extends State<_RefundSheet> {
  final _reference = TextEditingController();
  final _note = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _reference.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final amount = formatMoney(widget.order.payment.amountMinor);
    final confirmed = await confirmDialog(
      context,
      title: 'Refund $amount?',
      message:
          'Order ${widget.order.reference} will be marked as refunded and the customer will be notified. This cannot be undone.',
      confirmLabel: 'Yes, refund',
      destructive: true,
    );
    if (!confirmed || !mounted) return;

    final orders = context.read<OrdersProvider>();
    final navigator = Navigator.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await orders.refundOrder(
        widget.order.id,
        reference: _reference.text,
        note: _note.text,
      );
      navigator.pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = errorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    final textTheme = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Refund customer',
                style: textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text(
              'Order ${widget.order.reference} was cancelled after the customer paid online.',
              style: textTheme.bodySmall?.copyWith(color: AppColors.muted),
            ),
            const SizedBox(height: 12),
            InfoRow(
              icon: Icons.payments_outlined,
              label: 'Amount to refund',
              value: formatMoney(widget.order.payment.amountMinor),
            ),
            if (widget.order.payment.transactionRef != null)
              InfoRow(
                icon: Icons.tag,
                label: '${widget.order.payment.provider.label} transaction',
                value: widget.order.payment.transactionRef!,
              ),
            const SizedBox(height: 4),
            Text(
              'Return the money to the customer in the merchant panel of the gateway used (AamarPay or SSLCommerz), then record it here.',
              style: textTheme.bodySmall?.copyWith(color: AppColors.muted),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _reference,
              maxLength: 100,
              decoration: const InputDecoration(
                labelText: 'Refund reference (optional)',
                hintText: 'Gateway refund or transaction number',
              ),
            ),
            TextField(
              controller: _note,
              maxLines: 2,
              maxLength: 300,
              decoration: const InputDecoration(
                labelText: 'Note (optional)',
                alignLabelWithHint: true,
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_error!, style: textTheme.bodySmall?.copyWith(color: AppColors.danger)),
              ),
            const SizedBox(height: 8),
            ElevatedButton(
              onPressed: _busy ? null : _submit,
              child: _busy
                  ? const SizedBox(
                      height: 22,
                      width: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                    )
                  : const Text('Refund'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: _busy ? null : () => Navigator.of(context).pop(false),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
  }
}
