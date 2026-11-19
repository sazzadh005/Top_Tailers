import '../domain/discount.dart';

/// A voucher (coupon) *definition*. Eligibility and discount maths live in
/// domain/pricing.dart so a backend can become the authority later.
class Voucher {
  const Voucher({
    required this.code,
    required this.title,
    required this.kind,
    required this.value,
    this.expiresAt,
    this.categories = const {},
    this.productIds = const {},
    this.customerIds = const {},
    this.isActive = true,
    this.isPublic = false,
  });

  /// Always stored upper-case.
  final String code;
  final String title;
  final DiscountKind kind;

  /// Whole percent when [kind] is percent, otherwise an amount in paisa.
  final int value;
  final DateTime? expiresAt;

  /// Categories the voucher applies to. Empty means every category.
  final Set<String> categories;

  /// Specific products the voucher applies to. Empty means every product.
  final Set<String> productIds;

  /// Customers allowed to use the voucher. Empty means every customer.
  final Set<String> customerIds;
  final bool isActive;

  /// Public vouchers are advertised as offers on the home screen.
  final bool isPublic;

  bool get isCustomerRestricted => customerIds.isNotEmpty;
  bool get isProductRestricted => productIds.isNotEmpty || categories.isNotEmpty;

  /// Whether [customerId] may use this voucher.
  bool allowsCustomer(String? customerId) =>
      customerIds.isEmpty || (customerId != null && customerIds.contains(customerId));

  Voucher copyWith({
    String? title,
    DiscountKind? kind,
    int? value,
    DateTime? expiresAt,
    bool clearExpiry = false,
    Set<String>? categories,
    Set<String>? productIds,
    Set<String>? customerIds,
    bool? isActive,
    bool? isPublic,
  }) {
    return Voucher(
      code: code,
      title: title ?? this.title,
      kind: kind ?? this.kind,
      value: value ?? this.value,
      expiresAt: clearExpiry ? null : (expiresAt ?? this.expiresAt),
      categories: categories ?? this.categories,
      productIds: productIds ?? this.productIds,
      customerIds: customerIds ?? this.customerIds,
      isActive: isActive ?? this.isActive,
      isPublic: isPublic ?? this.isPublic,
    );
  }
}
