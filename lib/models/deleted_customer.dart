import 'customer_discount.dart';
import 'measurements.dart';

/// Archive entry for a customer who deleted their own account. Holds
/// everything the shop knew about them at the time. If the same email
/// registers again, that is a new customer record; this one is untouched.
class DeletedCustomer {
  const DeletedCustomer({
    required this.id,
    required this.originalUserId,
    required this.name,
    required this.email,
    required this.phone,
    required this.address,
    this.profileImage,
    required this.measurements,
    this.discount,
    required this.orderCount,
    required this.lifetimeSpendingMinor,
    required this.accountCreatedAt,
    required this.deletedAt,
  });

  final String id;

  /// The id the customer had while the account existed (orders still carry it).
  final String originalUserId;
  final String name;
  final String email;
  final String phone;
  final String address;
  final String? profileImage;
  final BodyMeasurements measurements;
  final CustomerDiscount? discount;
  final int orderCount;
  final int lifetimeSpendingMinor;
  final DateTime accountCreatedAt;
  final DateTime deletedAt;
}
