import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_exception.dart';
import '../../core/format.dart';
import '../../core/idempotency.dart';
import '../../core/theme.dart';
import '../../models/order.dart';
import '../../models/payment.dart';
import '../../providers/orders_provider.dart';
import '../../widgets/common.dart';
import 'order_success_screen.dart';

/// Real online payment: the customer chooses AamarPay or SSLCommerz, the chosen
/// gateway's hosted page opens in the browser, then this screen asks the
/// BACKEND what happened.
///
/// This screen never decides that a payment succeeded. It only reads the
/// payment status the server recorded after verifying with the gateway, so
/// closing the browser, a forged redirect or a tampered app cannot mark an
/// order paid.
class OnlinePaymentScreen extends StatefulWidget {
  const OnlinePaymentScreen({super.key, required this.orderId, this.checkout = false});

  final String orderId;

  /// True when opened from checkout for an order that is not placed until paid.
  final bool checkout;

  @override
  State<OnlinePaymentScreen> createState() => _OnlinePaymentScreenState();
}

class _OnlinePaymentScreenState extends State<OnlinePaymentScreen> with WidgetsBindingObserver {
  /// Same key for taps on the same attempt, so a double tap or a retry after a
  /// network error reuses one payment attempt instead of creating several.
  String _attemptKey = newIdempotencyKey();
  Timer? _poll;
  int _polls = 0;
  bool _launching = false;
  bool _checking = false;
  bool _launched = false;
  String? _message;
  bool _messageIsError = false;

  /// The gateway the customer picked; null until they pick one.
  PaymentProvider? _selected;

  static const int _maxPolls = 30; // about two minutes at 4 s

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _poll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from the browser: ask the server for the verified status.
    if (state == AppLifecycleState.resumed && _launched) _check();
  }

  /// The gateway to use: the customer's pick, else the one this order last used,
  /// else the first available.
  PaymentProvider _providerFor(OrdersProvider orders, AppOrder order) {
    final options = orders.availableGateways;
    final chosen = _selected;
    if (chosen != null && options.contains(chosen)) return chosen;
    if (options.contains(order.payment.provider)) return order.payment.provider;
    return options.first;
  }

  void _choose(PaymentProvider provider) {
    if (provider == _selected) return;
    setState(() {
      _selected = provider;
      // A different gateway is a different payment attempt, so it needs its own key.
      _attemptKey = newIdempotencyKey();
      _message = null;
    });
  }

  Future<void> _pay(AppOrder order) async {
    final orders = context.read<OrdersProvider>();
    final provider = _providerFor(orders, order);
    setState(() {
      _launching = true;
      _message = null;
    });
    try {
      final session = await orders.startOnlinePayment(
        order,
        idempotencyKey: _attemptKey,
        provider: provider,
      );
      final url = session.redirectUrl;
      if (url == null) throw AppException('The payment page could not be opened. Please try again.');
      final opened = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      if (!opened) throw AppException('Could not open the payment page. Please try again.');
      _launched = true;
      _startPolling();
      if (mounted) {
        setState(() {
          _message = 'Complete the payment in your browser, then return here.';
          _messageIsError = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = errorText(e);
          _messageIsError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _launching = false);
    }
  }

  void _startPolling() {
    _poll?.cancel();
    _polls = 0;
    _poll = Timer.periodic(const Duration(seconds: 4), (_) {
      if (_polls++ >= _maxPolls) {
        _poll?.cancel();
        // The server confirms payments on its own; this screen picks the result up again when the
        // customer returns to it. Nothing is placed until then.
        if (mounted && !_checking) {
          setState(() {
            _message = 'We have not received a payment confirmation yet. Your order is only placed '
                'once the payment is confirmed. Return to this page after paying, or cancel to go back.';
            _messageIsError = false;
          });
        }
        return;
      }
      _check(silent: true);
    });
  }

  Future<void> _check({bool silent = false}) async {
    if (_checking) return;
    final orders = context.read<OrdersProvider>();
    final navigator = Navigator.of(context);
    setState(() => _checking = true);
    try {
      final order = await orders.refreshOrder(widget.orderId);
      if (!mounted) return;
      switch (order.payment.status) {
        case PaymentStatus.successful:
        case PaymentStatus.refunded:
          _poll?.cancel();
          if (widget.checkout) {
            navigator.pop(true);
          } else {
            navigator.pushReplacement(
              MaterialPageRoute<void>(builder: (_) => OrderSuccessScreen(orderId: order.id)),
            );
          }
          return;
        case PaymentStatus.failed:
        case PaymentStatus.cancelled:
          _poll?.cancel();
          if (widget.checkout) {
            // Not paid: no order is placed. Back to checkout with the cart as it was.
            navigator.pop(false);
            return;
          }
          _attemptKey = newIdempotencyKey(); // the next tap starts a fresh attempt
          setState(() {
            _message = order.payment.status == PaymentStatus.failed
                ? 'The payment did not complete. You can try again.'
                : 'The payment was cancelled. You can try again.';
            _messageIsError = true;
          });
        case PaymentStatus.pending:
          if (!silent) {
            setState(() {
              _message = 'Still waiting for the payment gateway to confirm. This can take a moment.';
              _messageIsError = false;
            });
          }
      }
    } catch (e) {
      if (mounted && !silent) {
        setState(() {
          _message = errorText(e);
          _messageIsError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  void _cancelCheckout() {
    _poll?.cancel();
    Navigator.of(context).pop(false);
  }

  void _payLater() {
    _poll?.cancel();
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(builder: (_) => OrderSuccessScreen(orderId: widget.orderId)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final orders = context.watch<OrdersProvider>();
    final order = orders.byId(widget.orderId);
    final textTheme = Theme.of(context).textTheme;

    if (order == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Online payment')),
        body: const EmptyState(
          icon: Icons.search_off,
          title: 'Order not found',
          message: 'You can find your orders in the Orders tab.',
        ),
      );
    }

    final provider = _providerFor(orders, order);
    final options = orders.availableGateways;
    return Scaffold(
      appBar: AppBar(title: const Text('Online payment')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    Text('Amount to pay', style: textTheme.bodySmall?.copyWith(color: AppColors.muted)),
                    const SizedBox(height: 4),
                    Text(
                      formatMoney(order.totalMinor),
                      style: textTheme.headlineMedium
                          ?.copyWith(fontWeight: FontWeight.w800, color: AppColors.burgundy),
                    ),
                    const SizedBox(height: 12),
                    InfoRow(icon: Icons.receipt_long_outlined, label: 'Order reference', value: order.reference),
                    Row(
                      children: [
                        Text('Payment status: ', style: textTheme.bodyMedium),
                        PaymentChip(payment: order.payment),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (options.length > 1) ...[
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Choose a payment gateway',
                          style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                      const SizedBox(height: 4),
                      for (final option in options)
                        ChoiceTile<PaymentProvider>(
                          value: option,
                          groupValue: provider,
                          title: option.label,
                          subtitle: option.description,
                          enabled: !_launching,
                          onChanged: _choose,
                        ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Text(
              widget.checkout
                  ? 'You will pay on ${provider.label}\u2019s secure page in your browser. This app never sees your card or wallet details. Your order is placed only after the payment is verified by our server. If you cancel or the payment does not complete, no order is placed and your cart stays as it is.'
                  : 'You will pay on ${provider.label}\u2019s secure page in your browser. This app never sees your card or wallet details. Your order is marked paid only after the payment is verified by our server.',
              style: textTheme.bodySmall?.copyWith(color: AppColors.muted),
            ),
            if (_message != null) ...[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    _messageIsError ? Icons.error_outline : Icons.info_outline,
                    size: 18,
                    color: _messageIsError ? AppColors.danger : AppColors.info,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _message!,
                      style: textTheme.bodyMedium?.copyWith(
                        color: _messageIsError ? AppColors.danger : AppColors.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 20),
            PrimaryButton(
              label: order.payment.status == PaymentStatus.pending
                  ? 'Pay with ${provider.label}'
                  : 'Try payment again with ${provider.label}',
              icon: Icons.lock_outline,
              busy: _launching,
              onPressed: () => _pay(order),
            ),
            const SizedBox(height: 10),
            const SizedBox(height: 8),
            if (widget.checkout)
              TextButton(
                onPressed: _cancelCheckout,
                child: const Text('Cancel payment and return to cart'),
              )
            else
              TextButton(
                onPressed: _payLater,
                child: const Text('Pay later (the order stays placed, payment pending)'),
              ),
          ],
        ),
      ),
    );
  }
}
