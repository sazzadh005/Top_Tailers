-- Homepage live search suggestions.
--
-- search_products (used by the shop's own search box) matches the whole typed text as ONE phrase,
-- so "cotton white" or "blue cotton fabric for shirts" find nothing. That function is left exactly as
-- it is - the shop screen keeps its behaviour. This additive, read-only function powers only the
-- homepage search: it splits the text into keywords, ignores filler words, matches each keyword
-- (partial matches included) against name, code, category, description and colour/size names,
-- keeps the best-matching tier and returns a handful of ranked suggestions plus matching categories.
-- Results come straight from the live catalogue; nothing is cached or invented.

create or replace function public.suggest_search(p_text text, p_limit integer default 8)
returns jsonb language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 8), 1), 12);
  v_raw text := lower(left(btrim(coalesce(p_text, '')), 80));
  v_stop text[] := array['a','an','the','for','and','or','of','in','on','with','to','me','my','i','is','are',
                         'want','need','looking','show','find','get','some','any'];
  v_tokens text[];
  v_n integer;
  v_items jsonb;
  v_cats jsonb;
begin
  if auth.uid() is null then
    raise exception 'Please sign in.' using errcode = '28000', hint = 'UNAUTHENTICATED';
  end if;

  select coalesce(array_agg(t order by ord), '{}') into v_tokens
    from (select t, min(ord) as ord
            from unnest(regexp_split_to_array(v_raw, '[^[:alnum:]]+')) with ordinality as u(t, ord)
           where length(t) >= 2 and not (t = any (v_stop))
           group by t order by min(ord) limit 6) s;
  -- a query made only of filler words or single letters falls back to the raw words
  if cardinality(v_tokens) = 0 then
    select coalesce(array_agg(t), '{}') into v_tokens
      from (select distinct t from unnest(regexp_split_to_array(v_raw, '[^[:alnum:]]+')) t where t <> '' limit 6) s;
  end if;
  v_n := cardinality(v_tokens);
  if v_n = 0 then
    return jsonb_build_object('products', '[]'::jsonb, 'categories', '[]'::jsonb);
  end if;

  -- Score every live product against the keywords, keep the best-matching tier (every keyword if any
  -- product has them all, otherwise the products matching the most keywords) and rank it.
  select coalesce(jsonb_agg(public.product_json(pp) order by q.rn), '[]'::jsonb) into v_items
    from (
      select s.id, row_number() over (order by s.score desc, s.popularity desc, s.lname, s.id) as rn
        from (
          select x.*, max(x.matched) over () as best
            from (
              select p.id, p.popularity, lower(p.product_name) as lname,
                     (select count(*)::integer from unnest(v_tokens) t
                       where h.hay like '%' || public.escape_like(t) || '%' escape '\') as matched,
                     (select coalesce(sum(case
                               when lower(p.product_name) like '%' || public.escape_like(t) || '%' escape '\' then 4
                               when lower(p.code)         like '%' || public.escape_like(t) || '%' escape '\' then 4
                               when lower(p.category)     like '%' || public.escape_like(t) || '%' escape '\' then 2
                               when h.variants            like '%' || public.escape_like(t) || '%' escape '\' then 2
                               else 1 end), 0)::integer
                        from unnest(v_tokens) t where h.hay like '%' || public.escape_like(t) || '%' escape '\') as score
                from public.products p
               cross join lateral (
                 select lower(coalesce((select string_agg(v.name, ' ') from public.product_variants v
                                         where v.product_id = p.id), '')) as variants) vv
               cross join lateral (
                 select vv.variants,
                        lower(concat_ws(' ', p.product_name, p.code, p.category, p.description, vv.variants)) as hay) h
               where p.deleted_at is null
            ) x
        ) s
       where s.matched > 0 and s.matched = s.best
       limit v_limit
    ) q
    join public.products pp on pp.id = q.id;

  select coalesce(jsonb_agg(c order by c), '[]'::jsonb) into v_cats
    from (select distinct p.category as c from public.products p
           where p.deleted_at is null
             and not exists (select 1 from unnest(v_tokens) t
                              where lower(p.category) not like '%' || public.escape_like(t) || '%' escape '\')) x;

  return jsonb_build_object('products', v_items, 'categories', v_cats);
end $$;

revoke execute on function public.suggest_search(text, integer) from public, anon;
grant execute on function public.suggest_search(text, integer) to authenticated, service_role;
