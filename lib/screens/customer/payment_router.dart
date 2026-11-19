import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/orders_provider.dart';
import 'online_payment_screen.dart';
import 'payment_demo_screen.dart';

/// Picks the payment screen for the configured gateway: the clearly-labelled
/// demonstration, or the real hosted-page flow.
///
/// With [checkout] true the screen belongs to a checkout that has not been paid
/// yet: it pops with `true` once the payment is confirmed and with `false` when
/// the customer cancels or the payment does not complete (no order is placed
/// and the cart is left untouched).
Widget paymentScreenFor(BuildContext context, String orderId, {bool checkout = false}) {
  final demo = context.read<OrdersProvider>().isDemoGateway;
  return demo
      ? PaymentDemoScreen(orderId: orderId, checkout: checkout)
      : OnlinePaymentScreen(orderId: orderId, checkout: checkout);
}
