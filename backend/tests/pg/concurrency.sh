#!/usr/bin/env bash
# Simultaneous complaint submissions must never produce a duplicate ticket id.
# Usage: PGHOST=.. PGPORT=.. PGUSER=.. ./concurrency.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
db="tt_conc_$$"
P="psql -X -q -v ON_ERROR_STOP=1"
$P -d postgres -c "create database $db"
trap '$P -d postgres -c "drop database if exists $db" >/dev/null' EXIT
$P -d $db -c "do \$\$ begin if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls; end if; end \$\$"
$P -d $db -f "$here/shim.sql"
for f in $(ls "$here"/../../supabase/migrations/*.sql | sort); do $P -d $db -f "$f" >/dev/null; done
$P -d $db -f "$here/00_helpers.sql"
$P -d $db -c "select t.seed_people()" >/dev/null
# 20 customers, each submits one complaint from its own connection, all at once.
$P -d $db -At -c "
do \$\$ declare v uuid; begin for i in 1..20 loop
  v := t.signup('conc'||i||'@example.com', '{\"name\":\"Conc User\",\"phone\":\"01712345678\",\"address\":\"House 12, Road 4, Gazipur\"}');
  insert into t.people values ('conc'||i, v); end loop; end \$\$"
seq 1 20 | xargs -P 20 -I{} $P -d $db -c "
begin; select t.as_user(t.person('conc{}'));
select public.submit_complaint(t.complaint_input('{\"subject\":\"Concurrent complaint {}\"}')); commit;" >/dev/null
total=$($P -d $db -At -c "select count(*) from public.complaints")
uniq=$($P -d $db -At -c "select count(distinct ticket_no) from public.complaints")
last=$($P -d $db -At -c "select last from public.complaint_counters")
echo "complaints=$total distinct_tickets=$uniq counter=$last"
[ "$total" = 20 ] && [ "$uniq" = 20 ] && [ "$last" = 20 ] && echo "PASS  concurrency.sh" || { echo "FAIL  concurrency.sh"; exit 1; }

# ---- chat: the customer and an officer press "close" at the same moment ----
$P -d $db -At -c "
do \$\$ declare s uuid; begin
  perform t.reset(); perform t.as_user(t.person('conc1')); s := (public.chat_start() ->> 'id')::uuid; perform t.reset();
  for i in 1..5 loop
    perform public.chat_store_message(gen_random_uuid(), s, t.person('conc1'), 'customer', 'ciphertext-for-concurrency-test-'||i, 1);
  end loop;
  create table t.chat_sid as select s as id;
end \$\$" >/dev/null
sid=$($P -d $db -At -c "select id from t.chat_sid")
( $P -d $db -c "begin; select t.as_user(t.person('conc1')); select public.chat_close('$sid'); commit;" >/dev/null & \
  $P -d $db -c "begin; select t.as_user(t.person('admin')); select public.chat_close('$sid'); commit;" >/dev/null & wait )
hs=$($P -d $db -At -c "select count(*) from public.chat_history_sessions where id = '$sid'")
hm=$($P -d $db -At -c "select count(*) from public.chat_history_messages where session_id = '$sid'")
am=$($P -d $db -At -c "select count(*) from public.chat_messages where session_id = '$sid'")
as=$($P -d $db -At -c "select count(*) from public.chat_sessions where id = '$sid'")
echo "chat close race: history_sessions=$hs history_messages=$hm active_messages=$am active_sessions=$as"
[ "$hs" = 1 ] && [ "$hm" = 5 ] && [ "$am" = 0 ] && [ "$as" = 0 ] && echo "PASS  chat close race" || { echo "FAIL  chat close race"; exit 1; }

# ---- chat: inactivity sweeps run by 12 callers at once (plus a customer close) archive the chat exactly once ----
$P -d $db -At -c "
do \$\$ declare s uuid; begin
  perform t.reset(); perform t.as_user(t.person('conc2')); s := (public.chat_start() ->> 'id')::uuid; perform t.reset();
  for i in 1..4 loop
    perform public.chat_store_message(gen_random_uuid(), s, t.person('conc2'), 'customer', 'ciphertext-for-sweep-test-'||i, 1);
  end loop;
  update public.chat_sessions set last_customer_activity_at = now() - interval '400 seconds',
         last_officer_activity_at = now() - interval '400 seconds' where id = s;
  create table t.chat_sid2 as select s as id;
end \$\$" >/dev/null
sid2=$($P -d $db -At -c "select id from t.chat_sid2")
( for i in $(seq 1 12); do $P -d $db -c "select public.chat_mark_inactive()" >/dev/null & done; \
  $P -d $db -c "begin; select t.as_user(t.person('conc2')); select public.chat_close('$sid2'); commit;" >/dev/null & wait )
hs=$($P -d $db -At -c "select count(*) from public.chat_history_sessions where id = '$sid2'")
hm=$($P -d $db -At -c "select count(*) from public.chat_history_messages where session_id = '$sid2'")
as=$($P -d $db -At -c "select count(*) from public.chat_sessions where id = '$sid2'")
echo "inactivity race: history_sessions=$hs history_messages=$hm active_sessions=$as"
[ "$hs" = 1 ] && [ "$hm" = 4 ] && [ "$as" = 0 ] && echo "PASS  inactivity race" || { echo "FAIL  inactivity race"; exit 1; }
