import { makeManagersHandler } from '../_shared/handlers.ts';
import { loadSupabaseEnv, makeDbs } from '../_shared/supabase_db.ts';

// deno-lint-ignore no-explicit-any
declare const Deno: any;
const get = (n: string) => Deno.env.get(n);
const { managers } = makeDbs(loadSupabaseEnv(get));

Deno.serve(makeManagersHandler({ db: managers }));
