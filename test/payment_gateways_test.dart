import 'package:flutter_test/flutter_test.dart';
import 'package:top_tailers_/models/payment.dart';
import 'package:top_tailers_/providers/orders_provider.dart';
import 'package:top_tailers_/repositories/repositories.dart';

import 'support.dart';

/// Records what the app asks of a real gateway, without any network.
class _RecordingGateway implements PaymentGateway {
  final List<PaymentProvider> started = [];
  final List<String?> keys = [];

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
    started.add(provider);
    keys.add(idempotencyKey);
    return PaymentSession(
      id: 'T-${started.length}',
      orderId: orderId,
      amountMinor: amountMinor,
      provider: provider,
      redirectUrl: 'https://pay.example/${provider.name}',
    );
  }
}

void main() {
  group('choosing a payment gateway', () {
    test('the provider labels and kinds', () {
      expect(PaymentProvider.aamarpay.label, 'AamarPay');
      expect(PaymentProvider.sslcommerz.label, 'SSLCommerz');
      expect(PaymentProvider.aamarpay.isHostedGateway, isTrue);
      expect(PaymentProvider.sslcommerz.isHostedGateway, isTrue);
      expect(PaymentProvider.none.isHostedGateway, isFalse);
      expect(PaymentProvider.demo.isHostedGateway, isFalse);
      for (final p in PaymentProvider.values) {
        expect(p.label, isNotEmpty);
        expect(p.description, isNotEmpty);
      }
    });

    test('the demo gateway offers only itself', () {
      final s = testServices();
      expect(s.payments.providers, [PaymentProvider.demo]);
      final orders = OrdersProvider(s.orders, s.payments, searchDelay: Duration.zero);
      expect(orders.availableGateways, [PaymentProvider.demo]);
    });

    test('the order screen offers both gateways and passes the chosen one through', () async {
      final s = testServices();
      final gateway = _RecordingGateway();
      final orders = OrdersProvider(s.orders, gateway, searchDelay: Duration.zero);
      expect(orders.availableGateways, [PaymentProvider.aamarpay, PaymentProvider.sslcommerz]);

      final order = makeOrder(method: PaymentMethod.online, total: 50000);
      final ssl = await orders.startOnlinePayment(order,
          idempotencyKey: 'key-1', provider: PaymentProvider.sslcommerz);
      expect(ssl.provider, PaymentProvider.sslcommerz);
      expect(ssl.redirectUrl, 'https://pay.example/sslcommerz');

      final aamar = await orders.startOnlinePayment(order, idempotencyKey: 'key-2');
      expect(aamar.provider, PaymentProvider.aamarpay, reason: 'the first gateway is the default');

      expect(gateway.started, [PaymentProvider.sslcommerz, PaymentProvider.aamarpay]);
      expect(gateway.keys, ['key-1', 'key-2']);
    });

    test('the demo gateway still returns a clearly-labelled demo session whatever is asked', () async {
      final s = testServices();
      final session = await s.payments.initiate(
        orderId: 'ORD-1002',
        amountMinor: 1000,
        provider: PaymentProvider.sslcommerz,
      );
      expect(session.provider, PaymentProvider.demo);
      expect(session.redirectUrl, isNull);
    });
  });
}
