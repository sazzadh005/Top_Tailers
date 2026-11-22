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
