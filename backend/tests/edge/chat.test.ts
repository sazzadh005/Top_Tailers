import test from 'node:test';
import assert from 'node:assert/strict';
import { decryptMessage, encryptMessage, loadChatKeys } from '../../supabase/functions/_shared/chat_crypto.ts';
import { makeChatHandler, makeCloudinarySignHandler, makeManagersHandler } from '../../supabase/functions/_shared/handlers.ts';
import { HttpError } from '../../supabase/functions/_shared/types.ts';
import type { ChatDb, ChatRow, ManagersDb, MediaDb } from '../../supabase/functions/_shared/types.ts';

const KEY = Buffer.alloc(32, 7).toString('base64');
const keys = loadChatKeys((n) => ({ CHAT_ENCRYPTION_KEY: KEY }[n]));
const S1 = '11111111-1111-4111-8111-111111111111';
const S2 = '22222222-2222-4222-8222-222222222222';
const U1 = '33333333-3333-4333-8333-333333333333';
const U2 = '44444444-4444-4444-8444-444444444444';
const U3 = '55555555-5555-4555-8555-555555555555';

// ---------------------------------------------------------------- crypto
test('encrypt/decrypt round-trips and the ciphertext hides the text', async () => {
  const ctx = { sessionId: S1, messageId: 'm1', senderId: U1 };
  const { ciphertext, keyVersion } = await encryptMessage(keys, 'Where is my order? 😀 ঢাকা', ctx);
  assert.equal(keyVersion, 1);
  assert.ok(!ciphertext.includes('order'));
  assert.equal(await decryptMessage(keys, ciphertext, keyVersion, ctx), 'Where is my order? 😀 ঢাকা');
});

test('the same text encrypts differently every time (random nonce)', async () => {
  const ctx = { sessionId: S1, messageId: 'm1', senderId: U1 };
  const a = await encryptMessage(keys, 'hello', ctx);
  const b = await encryptMessage(keys, 'hello', ctx);
  assert.notEqual(a.ciphertext, b.ciphertext);
});

test('tampering, moving to another session/message/sender, or a wrong key is detected', async () => {
  const ctx = { sessionId: S1, messageId: 'm1', senderId: U1 };
  const { ciphertext } = await encryptMessage(keys, 'secret', ctx);
  const flipped = ciphertext.slice(0, 20) + (ciphertext[20] === 'A' ? 'B' : 'A') + ciphertext.slice(21);
  await assert.rejects(decryptMessage(keys, flipped, 1, ctx));
  await assert.rejects(decryptMessage(keys, ciphertext, 1, { ...ctx, sessionId: S2 }));
  await assert.rejects(decryptMessage(keys, ciphertext, 1, { ...ctx, messageId: 'm2' }));
  await assert.rejects(decryptMessage(keys, ciphertext, 1, { ...ctx, senderId: U2 }));
  const other = loadChatKeys((n) => ({ CHAT_ENCRYPTION_KEY: Buffer.alloc(32, 9).toString('base64') }[n]));
  await assert.rejects(decryptMessage(other, ciphertext, 1, ctx));
  await assert.rejects(decryptMessage(keys, ciphertext, 5, ctx), /unknown key/);
  await assert.rejects(decryptMessage(keys, 'AAAA', 1, ctx), /short/);
});

test('key configuration is validated and supports rotation', async () => {
  assert.throws(() => loadChatKeys(() => undefined), /Missing chat encryption key/);
  assert.throws(() => loadChatKeys((n) => ({ CHAT_ENCRYPTION_KEY: 'c2hvcnQ=' }[n])), /32 bytes/);
  assert.throws(() => loadChatKeys((n) => ({ CHAT_ENCRYPTION_KEY: KEY, CHAT_KEY_VERSION: 'x' }[n])), /positive integer/);
  const k2 = Buffer.alloc(32, 8).toString('base64');
  const rotated = loadChatKeys((n) => ({ CHAT_ENCRYPTION_KEY: KEY, CHAT_ENCRYPTION_KEY_V2: k2, CHAT_KEY_VERSION: '2' }[n]));
  const ctx = { sessionId: S1, messageId: 'm', senderId: U1 };
  const old = await encryptMessage(keys, 'old message', ctx);
  const fresh = await encryptMessage(rotated, 'new message', ctx);
  assert.equal(fresh.keyVersion, 2);
  assert.equal(await decryptMessage(rotated, old.ciphertext, 1, ctx), 'old message');   // old messages still readable
  assert.equal(await decryptMessage(rotated, fresh.ciphertext, 2, ctx), 'new message');
});

// ---------------------------------------------------------------- chat handler
function fakeChat() {
  const rows: ChatRow[] = [];
  const calls: string[] = [];
  const db: ChatDb = {
    async prepareSend(token, sessionId) {
      calls.push(`prepare:${token}`);
      if (token === 'bad') throw new HttpError(403, 'FORBIDDEN', 'You do not have permission to do this.');
      if (token === 'disc') throw new HttpError(409, 'CHAT_DISCONNECTED', 'You were disconnected.');
      return token === 'officer' ? { senderId: U2, senderRole: 'officer' } : { senderId: U1, senderRole: 'customer' };
    },
    async store(m) {
      rows.push({ id: m.id, senderId: m.senderId, senderRole: m.senderRole, senderName: m.senderRole === 'officer' ? 'Officer' : 'Customer',
        ciphertext: m.ciphertext, keyVersion: m.keyVersion, createdAt: new Date(1_700_000_000_000 + rows.length * 1000).toISOString() });
      return { id: m.id, createdAt: rows[rows.length - 1].createdAt };
    },
    async authorizeRead(token) {
      if (token === 'bad') throw new HttpError(404, 'CHAT_NOT_FOUND', 'Chat not found.');
      return token === 'history' ? 'history' : 'active';
    },
    async fetch(_s, _scope, after) { return rows.filter((r) => !after || r.createdAt >= after); },
  };
  return { db, rows, calls };
}
const post = (h: (r: Request) => Promise<Response>, token: string | null, body: unknown) =>
  h(new Request('https://x/chat', { method: 'POST', headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) }, body: JSON.stringify(body) }));
let ids = 0;
const newId = () => `00000000-0000-4000-8000-${String(++ids).padStart(12, '0')}`;

test('send stores only ciphertext; messages come back decrypted for authorised readers', async () => {
  const { db, rows } = fakeChat();
  const h = makeChatHandler({ db, keys, newId });
  const r = await post(h, 'customer', { action: 'send', sessionId: S1, body: '  Hello support  ' });
  assert.equal(r.status, 200);
  assert.equal((await r.json()).message.body, 'Hello support');
  assert.equal(rows.length, 1);
  assert.ok(!JSON.stringify(rows).includes('Hello support'), 'plaintext must never reach the database');
  await post(h, 'officer', { action: 'send', sessionId: S1, body: 'How can I help?' });
  const list = await (await post(h, 'customer', { action: 'messages', sessionId: S1 })).json();
  assert.equal(list.scope, 'active');
  assert.deepEqual(list.messages.map((m: { body: string }) => m.body), ['Hello support', 'How can I help?']);
  assert.equal(list.messages[1].senderRole, 'officer');
  const after = await (await post(h, 'customer', { action: 'messages', sessionId: S1, after: list.messages[1].createdAt })).json();
  assert.equal(after.messages.length, 1);
});

test('history scope is passed through', async () => {
  const { db } = fakeChat();
  const h = makeChatHandler({ db, keys, newId });
  await post(h, 'customer', { action: 'send', sessionId: S1, body: 'old' });
  assert.equal((await (await post(h, 'history', { action: 'messages', sessionId: S1 })).json()).scope, 'history');
});

test('a tampered or re-attributed stored message is flagged unreadable, others still load', async () => {
  const { db, rows } = fakeChat();
  const h = makeChatHandler({ db, keys, newId });
  await post(h, 'customer', { action: 'send', sessionId: S1, body: 'genuine' });
  await post(h, 'customer', { action: 'send', sessionId: S1, body: 'victim' });
  rows[1].senderId = U2;                                    // someone re-attributed the row in the database
  const list = await (await post(h, 'customer', { action: 'messages', sessionId: S1 })).json();
  assert.equal(list.messages[0].body, 'genuine');
  assert.equal(list.messages[1].body, null);
  assert.equal(list.messages[1].unreadable, true);
});

test('chat input is validated and authorisation errors surface unchanged', async () => {
  const { db } = fakeChat();
  const h = makeChatHandler({ db, keys, newId });
  assert.equal((await post(h, null, { action: 'send', sessionId: S1, body: 'x' })).status, 401);
  assert.equal((await post(h, 'customer', { action: 'send', sessionId: 'nope', body: 'x' })).status, 400);
  assert.equal((await post(h, 'customer', { action: 'send', sessionId: S1, body: '   ' })).status, 400);
  assert.equal((await post(h, 'customer', { action: 'send', sessionId: S1, body: 'x'.repeat(2001) })).status, 400);
  assert.equal((await post(h, 'customer', { action: 'send', sessionId: S1 })).status, 400);
  assert.equal((await post(h, 'customer', { action: 'dance', sessionId: S1 })).status, 400);
  assert.equal((await post(h, 'customer', { action: 'messages', sessionId: S1, after: 'not a date' })).status, 400);
  const bad = await post(h, 'bad', { action: 'send', sessionId: S1, body: 'x' });
  assert.equal(bad.status, 403);
  const disc = await post(h, 'disc', { action: 'send', sessionId: S1, body: 'x' });
  assert.equal(disc.status, 409);
  assert.equal((await disc.json()).error.code, 'CHAT_DISCONNECTED');
  assert.equal((await post(h, 'bad', { action: 'messages', sessionId: S1 })).status, 404);
  assert.equal((await h(new Request('https://x/chat', { method: 'GET' }))).status, 405);
});

test('nothing is stored when authorisation fails', async () => {
  const { db, rows } = fakeChat();
  const h = makeChatHandler({ db, keys, newId });
  await post(h, 'bad', { action: 'send', sessionId: S1, body: 'x' });
  await post(h, 'disc', { action: 'send', sessionId: S1, body: 'x' });
  assert.equal(rows.length, 0);
});

// ---------------------------------------------------------------- complaint uploads
const cfg = { cloudName: 'demo', apiKey: '123', apiSecret: 'sekret' };
const media = (role: 'customer' | 'manager' | 'admin'): MediaDb & { tickets: string[] } => {
  const tickets: string[] = [];
  return { tickets, whoAmI: async () => ({ id: U1, role }), recordTicket: async (p) => { tickets.push(p); },
    queueOrphans: async () => 0, claimCleanup: async () => [], completeCleanup: async () => {}, failCleanup: async () => {} };
};
test('any signed-in role may get a complaint upload ticket; the server picks the id and records it', async () => {
  for (const role of ['customer', 'manager', 'admin'] as const) {
    const db = media(role);
    const h = makeCloudinarySignHandler({ cfg, db, newId });
    const r = await post(h, 't', { scope: 'complaint' });
    assert.equal(r.status, 200);
    const t = await r.json();
    assert.match(t.publicId, /^toptailers\/complaints\/[0-9a-f-]+$/);
    assert.deepEqual(db.tickets, [t.publicId]);
    assert.equal(t.overwrite, false);
    assert.equal(t.allowedFormats, 'jpg,jpeg,png,webp', 'only JPEG/JPG/PNG/WebP may be uploaded');
  }
});
test('product uploads stay admin-only; managers and customers cannot upload product images', async () => {
  for (const role of ['customer', 'manager'] as const) {
    const h = makeCloudinarySignHandler({ cfg, db: media(role), newId });
    assert.equal((await post(h, 't', { scope: 'product' })).status, 403);
  }
  const h = makeCloudinarySignHandler({ cfg, db: media('admin'), newId });
  assert.equal((await post(h, 't', { scope: 'product' })).status, 200);
});

// ---------------------------------------------------------------- admin-managers
function fakeManagers(role: 'customer' | 'manager' | 'admin' = 'admin') {
  const log: string[] = [];
  let failPromote = false; let roleLost = false; let denySuspend = false;
  const db: ManagersDb = {
    whoAmI: async (t) => { if (t === 'bad') throw new Error('boom'); return { id: U1, role }; },
    createAuthUser: async (u) => { log.push(`create:${u.email}:${u.name}`); if (u.email === 'taken@x.com') throw new HttpError(409, 'EMAIL_TAKEN', 'That email is already registered.'); return U2; },
    deleteAuthUser: async (id) => { log.push(`delete:${id}`); },
    promote: async (id, roleId, by) => { log.push(`promote:${id}:${roleId}:${by}`); if (failPromote) throw new HttpError(400, 'ROLE_NOT_FOUND', 'Role not found.'); return { id }; },
    listManagerIds: async () => [U2],
    setBlocked: async (_t, id, b) => { log.push(`blocked:${id}:${b}`); return { id, blocked: b }; },
    setBanned: async (id, b) => { log.push(`banned:${id}:${b}`); },
    setPassword: async (id) => { log.push(`password:${id}`); },
    getDeletedManager: async (id) => {
      if (id === S2) throw new HttpError(409, 'MANAGER_ALREADY_RESTORED', 'This manager has already been restored.');
      return { id, name: 'Old Mgr', email: 'old@shop.com', phone: '', roleName: 'Chat Support', roleId: roleLost ? null : S1 };
    },
    markRestored: async (d, n) => { log.push(`restored:${d}:${n}`); },
    setCustomerSuspended: async (_t, id, s, r) => {
      if (denySuspend) throw new HttpError(403, 'FORBIDDEN', 'You do not have permission to do this.');
      if (s && r.trim().length < 3) throw new HttpError(400, 'REMARK_REQUIRED', 'Enter a remark.');
      log.push(`suspend:${id}:${s}`); return { id, suspended: s };
    },
  };
  return { db, log, failPromote: () => { failPromote = true; }, loseRole: () => { roleLost = true; }, denySuspend: () => { denySuspend = true; } };
}
const mgr = { name: 'Karim', email: 'Karim@Shop.com', phone: '01712345678', password: 'longenough1', roleId: S1 };

test('only the admin can use admin-managers', async () => {
  for (const role of ['customer', 'manager'] as const) {
    const { db, log } = fakeManagers(role);
    const h = makeManagersHandler({ db });
    assert.equal((await post(h, 't', { action: 'create', ...mgr })).status, 403);
    assert.equal((await post(h, 't', { action: 'block', managerId: U2 })).status, 403);
    assert.deepEqual(log, [], 'no account operation may run for a non-admin');
  }
  const { db } = fakeManagers();
  const h = makeManagersHandler({ db });
  assert.equal((await post(h, null, { action: 'create', ...mgr })).status, 401);
  assert.equal((await post(h, 'bad', { action: 'create', ...mgr })).status, 401);
});

test('creating a manager creates the sign-in then assigns the role, with input validation', async () => {
  const { db, log } = fakeManagers();
  const h = makeManagersHandler({ db });
  const r = await post(h, 't', { action: 'create', ...mgr });
  assert.equal(r.status, 201);
  assert.deepEqual(log, ['create:karim@shop.com:Karim', `promote:${U2}:${S1}:${U1}`]);
  for (const bad of [{ name: 'K' }, { email: 'nope' }, { password: 'short' }, { password: 'x'.repeat(73) }, { roleId: 'nope' }]) {
    assert.equal((await post(h, 't', { action: 'create', ...mgr, ...bad })).status, 400, JSON.stringify(bad));
  }
  const dup = await post(h, 't', { action: 'create', ...mgr, email: 'taken@x.com' });
  assert.equal(dup.status, 409);
});

test('a failed role assignment rolls back the new sign-in', async () => {
  const f = fakeManagers();
  f.failPromote();
  const r = await post(makeManagersHandler({ db: f.db }), 't', { action: 'create', ...mgr });
  assert.equal(r.status, 400);
  assert.ok(f.log.includes(`delete:${U2}`), 'the half-created account must be removed');
});

test('block / unblock also ban the sign-in; reset password; targets must be managers', async () => {
  const { db, log } = fakeManagers();
  const h = makeManagersHandler({ db });
  assert.equal((await post(h, 't', { action: 'block', managerId: U2, reason: 'x' })).status, 200);
  assert.equal((await post(h, 't', { action: 'unblock', managerId: U2 })).status, 200);
  assert.deepEqual(log, [`blocked:${U2}:true`, `banned:${U2}:true`, `blocked:${U2}:false`, `banned:${U2}:false`]);
  assert.equal((await post(h, 't', { action: 'reset_password', managerId: U2, password: 'brandnewpass1' })).status, 200);
  assert.equal((await post(h, 't', { action: 'reset_password', managerId: U2, password: 'short' })).status, 400);
  // a customer (not in the manager list) can never be banned or have a password reset through this function
  assert.equal((await post(h, 't', { action: 'block', managerId: S2 })).status, 404);
  assert.equal((await post(h, 't', { action: 'reset_password', managerId: S2, password: 'brandnewpass1' })).status, 404);
  assert.equal((await post(h, 't', { action: 'block', managerId: 'nope' })).status, 400);
  assert.equal((await post(h, 't', { action: 'explode', managerId: U2 })).status, 400);
});

test('restore creates a NEW sign-in for the archived manager, re-assigns the role and marks it restored; admin only', async () => {
  const f = fakeManagers();
  const h = makeManagersHandler({ db: f.db });
  const r = await post(h, 't', { action: 'restore', deletedId: U3, password: 'longenough1', remarks: 'Rehired' });
  assert.equal(r.status, 201);
  assert.deepEqual(f.log, ['create:old@shop.com:Old Mgr', `promote:${U2}:${S1}:${U1}`, `restored:${U3}:${U2}`]);
  assert.equal((await post(h, 't', { action: 'restore', deletedId: U3, password: 'short' })).status, 400);
  assert.equal((await post(h, 't', { action: 'restore', deletedId: 'nope', password: 'longenough1' })).status, 400);
  assert.equal((await post(h, 't', { action: 'restore', deletedId: S2, password: 'longenough1' })).status, 409);
  const g = fakeManagers(); g.loseRole();
  assert.equal((await post(makeManagersHandler({ db: g.db }), 't', { action: 'restore', deletedId: U3, password: 'longenough1' })).status, 400);
  const c = fakeManagers('manager');
  assert.equal((await post(makeManagersHandler({ db: c.db }), 't', { action: 'restore', deletedId: U3, password: 'longenough1' })).status, 403);
  assert.deepEqual(c.log, []);
});

test('restore rolls the new sign-in back when the role cannot be assigned', async () => {
  const f = fakeManagers(); f.failPromote();
  assert.equal((await post(makeManagersHandler({ db: f.db }), 't', { action: 'restore', deletedId: U3, password: 'longenough1' })).status, 400);
  assert.ok(f.log.includes(`delete:${U2}`) && !f.log.some((l) => l.startsWith('restored:')));
});

test('customer suspension: database decides permission, ban only after it accepted, customers refused', async () => {
  const f = fakeManagers('manager');
  const h = makeManagersHandler({ db: f.db });
  assert.equal((await post(h, 't', { action: 'suspend_customer', customerId: S2, remarks: 'abuse' })).status, 200);
  assert.equal((await post(h, 't', { action: 'reactivate_customer', customerId: S2 })).status, 200);
  assert.deepEqual(f.log, [`suspend:${S2}:true`, `banned:${S2}:true`, `suspend:${S2}:false`, `banned:${S2}:false`]);
  assert.equal((await post(h, 't', { action: 'suspend_customer', customerId: S2, remarks: '' })).status, 400);
  assert.equal((await post(h, 't', { action: 'suspend_customer', customerId: 'nope', remarks: 'abuse' })).status, 400);
  const d = fakeManagers('manager'); d.denySuspend();
  assert.equal((await post(makeManagersHandler({ db: d.db }), 't', { action: 'suspend_customer', customerId: S2, remarks: 'abuse' })).status, 403);
  assert.deepEqual(d.log, [], 'no ban when the database refused');
  const c = fakeManagers('customer');
  assert.equal((await post(makeManagersHandler({ db: c.db }), 't', { action: 'suspend_customer', customerId: S2, remarks: 'abuse' })).status, 403);
  assert.deepEqual(c.log, []);
});

test('manager import: validates every row first, then creates all or none', async () => {
  const f = fakeManagers();
  const h = makeManagersHandler({ db: f.db });
  const good = (n: string) => ({ name: 'Mgr ' + n, email: `${n}@shop.com`, phone: '01712345678', password: 'longenough1', roleId: S1 });
  // bad rows: nothing is created, every problem is reported with its sheet row number
  const bad = await (await post(h, 't', { action: 'import', rows: [good('a'), { ...good('b'), email: 'nope' }, good('a'), { ...good('c'), roleId: 'x' }] })).json();
  assert.equal(bad.ok, false);
  assert.deepEqual(bad.errors.map((e: { row: number }) => e.row), [3, 4, 5]);
  assert.deepEqual(f.log, []);
  // all good: created with roles
  const ok = await post(h, 't', { action: 'import', rows: [good('a'), good('b')] });
  assert.equal(ok.status, 201);
  assert.equal((await ok.json()).created, 2);
  assert.equal(f.log.filter((l) => l.startsWith('create:')).length, 2);
  // a failure on row 2 undoes row 1
  const g = fakeManagers(); g.failPromote();
  const r = await (await post(makeManagersHandler({ db: g.db }), 't', { action: 'import', rows: [good('x'), good('y')] })).json();
  assert.equal(r.ok, false);
  assert.ok(g.log.some((l) => l.startsWith('delete:')), 'created account rolled back');
  assert.equal((await post(h, 't', { action: 'import', rows: [] })).status, 400);
  assert.equal((await post(h, 't', { action: 'import', rows: Array(101).fill(good('z')) })).status, 400);
  const c = fakeManagers('manager');
  assert.equal((await post(makeManagersHandler({ db: c.db }), 't', { action: 'import', rows: [good('a')] })).status, 403);
});
