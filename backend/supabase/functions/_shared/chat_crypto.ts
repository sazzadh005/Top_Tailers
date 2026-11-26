// AES-256-GCM (authenticated encryption) for support-chat messages.
//
// The key lives ONLY in Edge Function secrets; the database stores ciphertext and the key version.
// Every ciphertext is bound (as GCM "additional authenticated data") to its session, message id and
// sender, so a row copied to another conversation, re-attributed to another sender or edited in
// place fails authentication and is never shown as genuine.

export interface ChatKeys { current: number; keys: Map<number, Uint8Array> }

type Getter = (name: string) => string | undefined;

function b64decode(s: string): Uint8Array {
  const bin = atob(s.replace(/-/g, '+').replace(/_/g, '/'));
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}
function b64urlEncode(bytes: Uint8Array): string {
  let bin = '';
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

/**
 * CHAT_ENCRYPTION_KEY = base64 of 32 random bytes (key version 1, or CHAT_KEY_VERSION).
 * To rotate: add CHAT_ENCRYPTION_KEY_V2, set CHAT_KEY_VERSION=2. Old messages keep decrypting with
 * their stored version.
 */
export function loadChatKeys(get: Getter): ChatKeys {
  const keys = new Map<number, Uint8Array>();
  const add = (version: number, name: string) => {
    const raw = get(name)?.trim();
    if (!raw) return;
    let bytes: Uint8Array;
    try { bytes = b64decode(raw); } catch { throw new Error(`${name} must be base64.`); }
    if (bytes.length !== 32) throw new Error(`${name} must be exactly 32 bytes (base64). Generate one with: openssl rand -base64 32`);
    keys.set(version, bytes);
  };
  const current = Number(get('CHAT_KEY_VERSION')?.trim() || '1');
  if (!Number.isInteger(current) || current < 1) throw new Error('CHAT_KEY_VERSION must be a positive integer.');
  add(1, 'CHAT_ENCRYPTION_KEY');
  for (let v = 1; v <= 50; v++) add(v, `CHAT_ENCRYPTION_KEY_V${v}`);
  if (!keys.has(current)) throw new Error('Missing chat encryption key. Set CHAT_ENCRYPTION_KEY. See docs/BACKEND_SETUP.md.');
  return { current, keys };
}

const enc = new TextEncoder();
const dec = new TextDecoder();

async function importKey(bytes: Uint8Array): Promise<CryptoKey> {
  return crypto.subtle.importKey('raw', bytes as BufferSource, 'AES-GCM', false, ['encrypt', 'decrypt']);
}
const aad = (sessionId: string, messageId: string, senderId: string) => enc.encode(`${sessionId}|${messageId}|${senderId}`);

export async function encryptMessage(keys: ChatKeys, plain: string, ctx: { sessionId: string; messageId: string; senderId: string }): Promise<{ ciphertext: string; keyVersion: number }> {
  const key = await importKey(keys.keys.get(keys.current)!);
  const iv = crypto.getRandomValues(new Uint8Array(12));            // fresh random 96-bit nonce per message
  const ct = new Uint8Array(await crypto.subtle.encrypt(
    { name: 'AES-GCM', iv: iv as BufferSource, additionalData: aad(ctx.sessionId, ctx.messageId, ctx.senderId) as BufferSource, tagLength: 128 },
    key, enc.encode(plain)));
  const out = new Uint8Array(iv.length + ct.length);
  out.set(iv, 0);
  out.set(ct, iv.length);
  return { ciphertext: b64urlEncode(out), keyVersion: keys.current };
}

/** Throws if the key is unknown, the data was altered, or it belongs to a different session/sender. */
export async function decryptMessage(keys: ChatKeys, ciphertext: string, keyVersion: number, ctx: { sessionId: string; messageId: string; senderId: string }): Promise<string> {
  const raw = keys.keys.get(keyVersion);
  if (!raw) throw new Error('unknown key version');
  const bytes = b64decode(ciphertext);
  if (bytes.length < 12 + 16) throw new Error('ciphertext too short');
  const key = await importKey(raw);
  const plain = await crypto.subtle.decrypt(
    { name: 'AES-GCM', iv: bytes.slice(0, 12) as BufferSource, additionalData: aad(ctx.sessionId, ctx.messageId, ctx.senderId) as BufferSource, tagLength: 128 },
    key, bytes.slice(12) as BufferSource);
  return dec.decode(plain);
}
