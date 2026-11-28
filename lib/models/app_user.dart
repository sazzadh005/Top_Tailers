import 'measurements.dart';

enum UserRole { customer, admin, manager }

/// Mirrors the `users` collection in the SRS (name, email, phone, address,
/// profileImage, role, createdAt) plus saved body measurements.
///
/// This is the *editable profile*. Orders keep their own snapshots of the
/// contact number, address and measurements.
class AppUser {
  const AppUser({
    required this.id,
    required this.name,
    required this.email,
    required this.phone,
    required this.address,
    required this.role,
    required this.createdAt,
    this.profileImage,
    this.profileImagePublicId,
    this.measurements = BodyMeasurements.empty,
    this.permissions = const <String>{},
    this.managerRole,
    this.suspended = false,
    this.suspendedReason,
  });

  final String id;
  final String name;
  final String email;
  final String phone;
  final String address;
  final String? profileImage;

  /// Cloudinary public id of the profile photo (null when none or local only).
  final String? profileImagePublicId;
  final UserRole role;
  final DateTime createdAt;
  final BodyMeasurements measurements;

  /// Permission keys granted through the manager's role (empty for others).
  final Set<String> permissions;

  /// Name of the manager's role (null for customers and the admin).
  final String? managerRole;

  /// Customer accounts the shop suspended (admin list only; remark is staff-internal).
  final bool suspended;
  final String? suspendedReason;

  bool get isAdmin => role == UserRole.admin;
  bool get isManager => role == UserRole.manager;
  bool get isCustomer => role == UserRole.customer;

  /// Staff are the admin and managers. This only shapes the UI; every action
  /// is authorised again by the backend.
  bool get isStaff => isAdmin || isManager;

  /// The admin holds every permission; a manager holds those of their role.
  bool can(String permission) => isAdmin || permissions.contains(permission);

  String get initials {
    final parts =
        name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return (parts.first[0] + parts.last[0]).toUpperCase();
  }

  AppUser copyWith({
    String? name,
    String? phone,
    String? address,
    String? profileImage,
    String? profileImagePublicId,
    bool clearProfileImage = false,
    BodyMeasurements? measurements,
    bool? suspended,
    String? suspendedReason,
  }) {
    return AppUser(
      id: id,
      name: name ?? this.name,
      email: email,
      phone: phone ?? this.phone,
      address: address ?? this.address,
      profileImage: clearProfileImage ? null : (profileImage ?? this.profileImage),
      profileImagePublicId: clearProfileImage
          ? null
          : (profileImagePublicId ?? this.profileImagePublicId),
      role: role,
      createdAt: createdAt,
      measurements: measurements ?? this.measurements,
      permissions: permissions,
      managerRole: managerRole,
      suspended: suspended ?? this.suspended,
      suspendedReason: suspended == false ? null : (suspendedReason ?? this.suspendedReason),
    );
  }
}
