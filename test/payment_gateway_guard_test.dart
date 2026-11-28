import 'package:flutter_test/flutter_test.dart';
import 'package:top_tailers_/data/supabase/supabase_payment_gateway.dart';
import 'package:top_tailers_/models/payment.dart';

void main() {
  test('a payment page must belong to the gateway the customer picked', () {
    expect(paymentUrlMatchesGateway('https://sandbox.sslcommerz.com/EasyCheckOut/S', PaymentProvider.sslcommerz), isTrue);
    expect(paymentUrlMatchesGateway('https://secure.aamarpay.com/paynow.php?track=A', PaymentProvider.aamarpay), isTrue);
    // The reported bug: SSLCommerz chosen but an AamarPay page came back.
    expect(paymentUrlMatchesGateway('https://sandbox.aamarpay.com/paynow.php', PaymentProvider.sslcommerz), isFalse);
    expect(paymentUrlMatchesGateway('https://sandbox.sslcommerz.com/x', PaymentProvider.aamarpay), isFalse);
  });

  test('look-alike hosts and non-https addresses are refused', () {
    expect(paymentUrlMatchesGateway('https://evilsslcommerz.com/x', PaymentProvider.sslcommerz), isFalse);
    expect(paymentUrlMatchesGateway('https://sslcommerz.com.evil.io/x', PaymentProvider.sslcommerz), isFalse);
    expect(paymentUrlMatchesGateway('http://sandbox.sslcommerz.com/x', PaymentProvider.sslcommerz), isFalse);
    expect(paymentUrlMatchesGateway('not a url', PaymentProvider.aamarpay), isFalse);
  });
}
