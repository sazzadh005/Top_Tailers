# Top Tailers & Fabrics

**Flutter-based tailoring and fabrics shopping application with an
integrated Shop Admin panel.**

Top Tailers & Fabrics is a mobile application developed for a tailoring
and fabrics business. It provides customers with a complete shopping
experience, including product browsing, fabric selection, tailoring
measurements, cart management, discount coupons, order placement, online
payments, and order tracking.

The application also includes a dedicated Shop Admin area for managing
products, categories, customers, orders, discounts, coupons, and other
shop operations.

The application is integrated with a real **Supabase backend
(PostgreSQL, Authentication, and Edge Functions)**, **AamarPay /
SSLCommerz payment gateways**, and **Cloudinary image hosting**.

An optional in-memory demo environment is also available for
demonstrations and offline development.

------------------------------------------------------------------------

## Technology Stack

  Component                Technology
  ------------------------ --------------------------
  Mobile application       Flutter
  Programming language     Dart
  Backend                  Supabase
  Database                 PostgreSQL
  Authentication           Supabase Auth
  Server-side operations   Supabase Edge Functions
  Payment integration      AamarPay / SSLCommerz
  Image hosting            Cloudinary
  State management         Provider
  Image selection          image_picker
  Currency handling        Integer-based paisa
  Platform                 Android (primary target)

## Application Features

### Customer Application

-   Customer registration, login, and authentication.
-   Browse available fabrics and tailoring products.
-   Product details, images, categories, and pricing.
-   Add products to cart and manage quantities.
-   Submit tailoring measurements.
-   Manage customer profiles and delivery addresses.
-   Apply promotional discounts and voucher codes.
-   Automatic calculation of applicable discounts.
-   View complete pricing breakdowns.
-   Place and manage orders.
-   Track order status and history.
-   Cancel eligible orders.
-   Select an available online payment gateway.
-   View payment and transaction information.

### Shop Admin Panel

-   Secure admin access with backend-enforced authorization.
-   Product creation, editing, and deletion.
-   Product category management.
-   Product pricing and inventory management.
-   Customer and order management.
-   Order status updates.
-   Order cancellation management.
-   Customer discount management.
-   Coupon and voucher management.
-   Activate and deactivate promotional offers.
-   Restrict coupons to selected products, categories, or customers.

### Coupon and Discount Management

The application supports percentage-based and fixed-value discounts,
along with eligibility restrictions.

Administrators can:

-   Create, edit, and delete coupons.
-   Activate or deactivate coupons.
-   Configure percentage or fixed-amount discounts.
-   Set coupon validity and usage restrictions.
-   Restrict coupons to selected products.
-   Restrict coupons to selected product categories.
-   Restrict coupon usage to selected customers.

Coupon eligibility is validated on the backend and checked again during
checkout. Pricing and discount stacking follow the rules documented in
`docs/REQUIREMENTS_CHECKLIST.md`.

### Payment Integration

The application supports two online payment gateways:

-   AamarPay
-   SSLCommerz

Customers can select their preferred available gateway during checkout.

Payment initiation, verification, and order payment status updates are
handled through the Supabase backend. The backend verifies transactions
with the gateway responsible for the payment.

Payment gateway credentials are maintained on the server and must never
be embedded in the Flutter application.

A gateway without the required server-side credentials is reported as
unavailable.

------------------------------------------------------------------------

## Backend Architecture

The production application uses Supabase as its primary backend.

The backend consists of:

-   PostgreSQL database for persistent application data.
-   Supabase Auth for customer and administrator authentication.
-   Row Level Security (RLS) for database access control.
-   Supabase Edge Functions for sensitive business operations.
-   Server-side pricing and coupon validation.
-   Payment initiation and verification.
-   Cloudinary for product and application image hosting.

The Flutter application communicates with the backend through repository
interfaces. This keeps the user interface independent of the underlying
data source and makes it possible to run the same application against
either the real backend or the mock implementation.

**Important:** Hiding an admin screen in Flutter is not an authorization
mechanism. Administrative permissions and sensitive operations must be
enforced by the backend.

------------------------------------------------------------------------

## Project Structure

    lib/
    ├── core/
    │   ├── theme/
    │   ├── money/
    │   ├── formatting/
    │   └── validators/
    │
    ├── models/
    │   ├── Product
    │   ├── CartItem
    │   ├── AppOrder
    │   ├── PaymentRecord
    │   └── CancellationRecord
    │
    ├── domain/
    │   ├── pricing/
    │   ├── discounts/
    │   ├── spending/
    │   ├── notification_retention/
    │   └── order_search/
    │
    ├── repositories/
    │   └── Repository interfaces
    │
    ├── data/
    │   └── mock/
    │       ├── In-memory store
    │       ├── Seed data
    │       ├── Mock repositories
    │       └── Demo payment gateway
    │
    ├── app/
    │   └── AppServices
    │
    ├── providers/
    │   └── Application state management
    │
    ├── widgets/
    │   └── Reusable application components
    │
    └── screens/
        ├── auth/
        ├── customer/
        ├── admin/
        └── shared/

    test/
    ├── pricing/
    ├── vouchers/
    ├── discounts/
    ├── retention/
    ├── search/
    ├── spending/
    ├── snapshots/
    ├── cancellation/
    ├── payments/
    └── providers/

    docs/
    branding/
    assets/

------------------------------------------------------------------------

## Development Environment Setup

### Requirements

Install the following before running the application:

-   Flutter SDK
-   Dart SDK (included with Flutter)
-   Android Studio or Visual Studio Code
-   Android Emulator or a physical Android device
-   Supabase project with the required database migrations
-   Configured payment gateway credentials
-   Cloudinary account and upload configuration

### 1. Clone the Repository

    git clone <repository-url>
    cd <project-directory>

### 2. Install Dependencies

    flutter pub get

### 3. Configure the Production Backend

Create a Supabase project and follow the backend configuration
instructions.

Run the application with the required Supabase configuration:

    flutter run \
      --dart-define=SUPABASE_URL=https://<project-ref>.supabase.co \
      --dart-define=SUPABASE_ANON_KEY=<supabase-anon-key>

The Supabase URL and publishable/anon client key are supplied through
build configuration. Never put service-role keys, database passwords,
payment secrets, or private Cloudinary credentials inside the Flutter
application.

For complete configuration instructions, see:

`docs/BACKEND_SETUP.md`

### 4. Run in Demo Mode

For offline demonstrations, the application supports an optional
in-memory mock data environment.

    flutter run --dart-define=USE_MOCK_DATA=true

Demo mode uses sample data and simulated authentication and payment
functionality. Changes made in this mode are not saved to Supabase.

A visible **DEMO DATA** banner identifies this environment.

If neither mock mode nor valid backend configuration is provided, the
application displays a **Backend not configured** screen instead of
presenting sample data as real production data.

------------------------------------------------------------------------

## Demo Accounts

The following accounts are available exclusively in demo mode.

  Role        | Email                 | Password
  ------------| ----------------------| --------------
  Customer    | customer@example.com  | Customer@123
  Customer    | nusrat@example.com    | Customer@123
  Customer    | tanvir@example.com    | Customer@123
  Shop Admin  | admin@toptailers.com  | Admin@123

Demo account details:

-   Rahim: Includes tailoring measurements and orders in different
    states.
-   Nusrat: Includes an active 8% customer discount.
-   Tanvir: Includes customer-cancelled and admin-cancelled orders.
-   Admin: Provides access to the Shop Admin demonstration environment.

These credentials are not production Supabase accounts.

### Demo Coupons

  Coupon        Description
  ------------- -------------------------
  DEMO10        10% discount
  DEMOFAB15     15% discount on fabrics
  DEMOFLAT100   Fixed-amount discount
  DEMOEXPIRED   Expired coupon
  DEMOOFF       Inactive coupon

These coupons exist only in the mock data environment.

------------------------------------------------------------------------

## Developer Testing and Verification

Testing should cover both the customer application and Shop Admin
functionality, using actual Supabase records and configured external
services.

The real-backend testing process should verify the following areas.

### Authentication and Authorization

-   Customer registration and login.
-   Invalid credential handling.
-   Session persistence.
-   Logout functionality.
-   Customer and administrator role separation.
-   Unauthorized access prevention.
-   Row Level Security enforcement.

### Products and Inventory

-   Fetch products from Supabase.
-   Create and update products through the admin interface.
-   Delete products.
-   Verify category relationships.
-   Verify product pricing and availability.
-   Confirm image upload and retrieval.

### Cart, Pricing, and Discounts

-   Add and remove products.
-   Update cart quantities.
-   Verify subtotal calculations.
-   Verify customer-specific discounts.
-   Verify coupon eligibility.
-   Verify product and category restrictions.
-   Verify fixed and percentage discounts.
-   Verify discount stacking rules.
-   Confirm that checkout pricing is calculated and validated by the
    backend.

### Orders and Tailoring Measurements

-   Place orders using real customer data.
-   Verify that orders are persisted in PostgreSQL.
-   Verify delivery address and contact information.
-   Verify tailoring measurement snapshots.
-   Update order statuses through the admin interface.
-   Test customer and administrator cancellation workflows.
-   Confirm that editing a customer profile does not modify existing
    order snapshots.

### Payments

-   Initiate AamarPay transactions.
-   Initiate SSLCommerz transactions.
-   Verify successful payment callbacks.
-   Verify failed and cancelled transactions.
-   Verify server-side transaction validation.
-   Confirm that duplicate callbacks cannot incorrectly mark an order as
    paid.
-   Confirm that payment status matches the verified gateway
    transaction.

### Database and Backend

-   Verify database relationships and constraints.
-   Verify RLS policies.
-   Verify Edge Function authorization.
-   Test invalid and unauthorized requests.
-   Verify transaction consistency.
-   Check database persistence after application restart.

**Testing policy:** A feature should only be reported as successfully
tested against the production backend after the operation has been
executed and its result has been verified.
