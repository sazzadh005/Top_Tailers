import { AamarPayConfig, CloudinaryConfig, SslCommerzConfig } from './types.ts';

type Getter = (name: string) => string | undefined;

function need(get: Getter, name: string): string {
  const v = get(name)?.trim();
  if (!v) throw new Error(`Missing required secret/environment variable ${name}. See docs/BACKEND_SETUP.md.`);
  return v;
}

/** Secrets are read from Edge Function secrets at start-up; values are never logged. */
export function loadAamarPayConfig(get: Getter): AamarPayConfig {
  const base = (get('AAMARPAY_BASE_URL')?.trim() || 'https://sandbox.aamarpay.com').replace(/\/$/, '');
  if (!/^https:\/\/(sandbox|secure)\.aamarpay\.com$/.test(base)) {
    throw new Error('AAMARPAY_BASE_URL must be https://sandbox.aamarpay.com or https://secure.aamarpay.com');
  }
  const functionsBase = get('FUNCTIONS_BASE_URL')?.trim() || `${need(get, 'SUPABASE_URL').replace(/\/$/, '')}/functions/v1`;
  const returnUrl = get('PAYMENT_RETURN_URL')?.trim() || undefined;
  if (returnUrl && !/^(https:\/\/|[a-z][a-z0-9+.-]*:\/\/)/i.test(returnUrl)) {
    throw new Error('PAYMENT_RETURN_URL must be an https URL or an app deep link.');
  }
  return { baseUrl: base, storeId: need(get, 'AAMARPAY_STORE_ID'), signatureKey: need(get, 'AAMARPAY_SIGNATURE_KEY'), functionsBase, returnUrl };
}

/** Sandbox and live hosts documented by SSLCOMMERZ. Anything else is refused. */
export function loadSslCommerzConfig(get: Getter): SslCommerzConfig {
  const base = (get('SSLCOMMERZ_BASE_URL')?.trim() || 'https://sandbox.sslcommerz.com').replace(/\/$/, '');
  if (!/^https:\/\/(sandbox|securepay)\.sslcommerz\.com$/.test(base)) {
    throw new Error('SSLCOMMERZ_BASE_URL must be https://sandbox.sslcommerz.com or https://securepay.sslcommerz.com');
  }
  const functionsBase = get('FUNCTIONS_BASE_URL')?.trim() || `${need(get, 'SUPABASE_URL').replace(/\/$/, '')}/functions/v1`;
  const returnUrl = get('PAYMENT_RETURN_URL')?.trim() || undefined;
  if (returnUrl && !/^(https:\/\/|[a-z][a-z0-9+.-]*:\/\/)/i.test(returnUrl)) {
    throw new Error('PAYMENT_RETURN_URL must be an https URL or an app deep link.');
  }
  return { baseUrl: base, storeId: need(get, 'SSLCOMMERZ_STORE_ID'), storePassword: need(get, 'SSLCOMMERZ_STORE_PASSWORD'), functionsBase, returnUrl };
}

/**
 * Loads every gateway that has been configured. A gateway whose secrets are not
 * set at all is simply unavailable (customers are told to pick another one); a
 * half-configured gateway fails loudly so a typo is never silently ignored.
 */
export function loadPaymentConfigs(get: Getter): { aamarpay?: AamarPayConfig; sslcommerz?: SslCommerzConfig } {
  const set = (n: string) => !!get(n)?.trim();
  const aamarpay = set('AAMARPAY_STORE_ID') || set('AAMARPAY_SIGNATURE_KEY') ? loadAamarPayConfig(get) : undefined;
  const sslcommerz = set('SSLCOMMERZ_STORE_ID') || set('SSLCOMMERZ_STORE_PASSWORD') ? loadSslCommerzConfig(get) : undefined;
  if (!aamarpay && !sslcommerz) {
    throw new Error('No payment gateway is configured. Set the AAMARPAY_* and/or SSLCOMMERZ_* secrets. See docs/BACKEND_SETUP.md.');
  }
  return { aamarpay, sslcommerz };
}

export function loadCloudinaryConfig(get: Getter): CloudinaryConfig {
  return {
    cloudName: need(get, 'CLOUDINARY_CLOUD_NAME'),
    apiKey: need(get, 'CLOUDINARY_API_KEY'),
    apiSecret: need(get, 'CLOUDINARY_API_SECRET'),
  };
}
