import { loadChatKeys } from '../_shared/chat_crypto.ts';
import { makeChatHandler } from '../_shared/handlers.ts';
import { loadSupabaseEnv, makeDbs } from '../_shared/supabase_db.ts';

// deno-lint-ignore no-explicit-any
declare const Deno: any;
const get = (n: string) => Deno.env.get(n);
const { chat } = makeDbs(loadSupabaseEnv(get));

Deno.serve(makeChatHandler({ db: chat, keys: loadChatKeys(get) }));
