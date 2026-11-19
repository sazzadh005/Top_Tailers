import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/app_exception.dart';
import '../../models/payment.dart';
import '../../repositories/repositories.dart';
import 'error_mapper.dart';

/// Starts an online payment with the gateway the customer chose (AamarPay or
/// SSLCommerz) through the backend's `payments-initiate` function. The app
/// sends only the order id and the gateway name: the amount, customer details
/// and merchant credentials are all server-side, and the payment is marked
/// paid only after the SERVER verifies it with that gateway. This class never
/// reports success.
class SupabasePaymentGateway implements PaymentGateway {
  SupabasePaymentGateway(this._client);

  final SupabaseClient _client;

  @override
  bool get isDemo => false;

  @override
  String get displayName => 'AamarPay or SSLCommerz';

  @override
  List<PaymentProvider> get providers => const [PaymentProvider.aamarpay, PaymentProvider.sslcommerz];

  @override
  Future<PaymentSession> initiate({
    required String orderId,
    required int amountMinor,
    String? idempotencyKey,
    PaymentProvider provider = PaymentProvider.aamarpay,
  }) async {
    if (!provider.isHostedGateway) {
      throw AppException('Please choose a valid payment gateway.');
    }
    try {
      final res = await _client.functions.invoke(
        'payments-initiate',
        body: {
          'orderId': orderId,
          'gateway': provider.name,
          if (idempotencyKey != null) 'idempotencyKey': idempotencyKey,
        },
      );
      final data = res.data;
      if (data is! Map || data['paymentUrl'] is! String) {
        throw AppException('The payment page could not be opened. Please try again.');
      }
      return PaymentSession(
        id: data['tranId'] as String,
        orderId: orderId,
        amountMinor: (data['amountMinor'] as num).toInt(),
        provider: provider,
        redirectUrl: data['paymentUrl'] as String,
      );
    } catch (e) {
      throw appExceptionFrom(e);
    }
  }
}
