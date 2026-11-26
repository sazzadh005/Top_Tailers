# Fixes: homepage search, image uploads, online payment validation

## 1. Homepage live search
* Only the homepage field changed (`lib/screens/customer/home_search_box.dart`); the shop and admin search fields are untouched.
* New read-only RPC `suggest_search` (migration `20261121000011`) - keyword split, filler words ignored, partial matches, ranked, max 12 rows, live data only. `search_products` is unchanged.
* Client: 300 ms debounce, stale replies ignored, loading / empty / error+retry states, arrow keys / Enter / Escape, "search the shop" fallback row. Demo mode uses the same rules (`lib/domain/search_suggest.dart`).

## 2. Image uploads
Root cause: on the web the picked image is a `blob:` URL. `pickImagePath` called `dart:io` `File(path).length()` on it, which throws on the web and was swallowed by a catch-all that showed "Could not open the gallery." The uploader (`File`, `MultipartFile.fromPath`) and `AppImage` (`Image.file`) had the same problem.
Fix: validation/reading through the cross-platform `XFile`; upload via `MultipartFile.fromBytes`; `AppImage` shows `blob:` URLs with `Image.network`; real error messages; JPG/PNG/WebP only, 5 MB. No backend change.

## 3. Online payment
Root cause (reproduced on PostgreSQL 16): when the verified gateway answer did not match (amount, currency, store, transaction id, missing amount) `record_payment_result` released the hidden draft, so a payment the server could not verify produced a visible placed order. Migration `20261121000010` keeps the draft hidden, flags the payment for review and tells the customer no order was placed. The "I have paid - check status" button is removed; status is still read automatically (polling and on return to the app). Failed, cancelled, expired and pending results already kept the order hidden.

## 4. Layout fixes (admin dashboard, admin orders, product page)
* Dashboard: `StatCard` is more compact and `ResponsiveWrap` lays tiles out in equal-height rows with at least two columns (`minColumns: 2`). Taps and numbers are unchanged.
* Orders: the 1 px "bottom overflowed" stripe came from an `IntrinsicHeight` row around a `Wrap`. The card now uses a left border for the status colour (no intrinsic measuring) and is shorter (customer/date on one line, items on one line).
* Product page: sizes were stacked because each button was a `Container` with `alignment`, which expands to the full row width; it now shrink-wraps so sizes sit side by side. The gallery is shorter (max 240 px on phones), slides by touch, mouse drag or arrows, and a tap opens a full-screen viewer (swipe between photos, pinch or double-tap to zoom).
