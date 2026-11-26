-- Shop managers: a third account role. Kept in its own migration because a new
-- enum value cannot be used in the transaction that adds it.
alter type public.user_role add value if not exists 'manager';
