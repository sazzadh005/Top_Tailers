/// Permanent record that the shop refunded a cancelled, paid online order.
/// Only the shop admin can create one.
class RefundRecord {
  const RefundRecord({
    required this.amountMinor,
    this.reference = '',
    this.note = '',
    required this.refundedByName,
    required this.refundedAt,
  });

  final int amountMinor;

  /// Free text the admin enters, e.g. the gateway refund or transaction number.
  final String reference;
  final String note;
  final String refundedByName;
  final DateTime refundedAt;
}
