import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/supabase/cloudinary_uploader.dart';
import '../data/supabase/supabase_payment_gateway.dart';
import '../data/supabase/supabase_repositories.dart';
import '../data/supabase/supabase_support_repository.dart';
import 'app_services.dart';

/// The real backend: Supabase (Postgres + Auth + Edge Functions) with
/// AamarPay and SSLCommerz for online payments and Cloudinary for images.
AppServices buildSupabaseServices(SupabaseClient client) {
  final uploader = CloudinaryUploader(client);
  return AppServices(
    auth: SupabaseAuthRepository(client),
    catalog: SupabaseCatalogRepository(client),
    discounts: SupabaseDiscountRepository(client),
    vouchers: SupabaseVoucherRepository(client),
    orders: SupabaseOrderRepository(client),
    notifications: SupabaseNotificationRepository(client),
    payments: SupabasePaymentGateway(client),
    feedback: SupabaseFeedbackRepository(client),
    requests: SupabaseRequestRepository(client),
    wishlist: SupabaseWishlistRepository(client),
    images: uploader,
    support: SupabaseSupportRepository(client, uploader),
  );
}
