-- SOUQNA BARQ: real customer reviews for public shop profiles.
-- Additive only. Uses the existing public.souqna_shop_ratings table.
-- This file is not applied to the production database automatically.

create or replace function public.souqna_shop_reviews_list(p_shop_id bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_count bigint;
  v_average numeric;
  v_reviews jsonb;
begin
  if p_shop_id is null or not exists (
    select 1 from public.shops where id = p_shop_id
  ) then
    raise exception 'shop_not_found';
  end if;

  select count(*), coalesce(round(avg(rating)::numeric, 2), 0)
    into v_count, v_average
  from public.souqna_shop_ratings
  where shop_id = p_shop_id;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'rating', r.rating,
        'review_text', r.review_text,
        'created_at', r.created_at
      ) order by r.created_at desc
    ),
    '[]'::jsonb
  )
  into v_reviews
  from (
    select rating, review_text, created_at
    from public.souqna_shop_ratings
    where shop_id = p_shop_id
    order by created_at desc
    limit 100
  ) r;

  return jsonb_build_object(
    'rating_count', v_count,
    'rating_average', v_average,
    'reviews', v_reviews
  );
end;
$$;

create or replace function public.souqna_shop_submit_review(
  p_shop_id bigint,
  p_rating smallint,
  p_review_text text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_text text := nullif(btrim(coalesce(p_review_text, '')), '');
begin
  if v_uid is null then
    raise exception 'authentication_required';
  end if;

  if p_shop_id is null or not exists (
    select 1 from public.shops where id = p_shop_id
  ) then
    raise exception 'shop_not_found';
  end if;

  if exists (
    select 1 from public.shops
    where id = p_shop_id and owner_id = v_uid
  ) then
    raise exception 'cannot_review_own_shop';
  end if;

  if p_rating is null or p_rating < 1 or p_rating > 5 then
    raise exception 'rating_must_be_1_to_5';
  end if;

  if v_text is not null and char_length(v_text) > 1000 then
    raise exception 'review_text_too_long';
  end if;

  insert into public.souqna_shop_ratings (
    shop_id, user_id, rating, review_text, created_at, updated_at
  )
  values (
    p_shop_id, v_uid, p_rating, v_text, now(), now()
  )
  on conflict (shop_id, user_id)
  do update set
    rating = excluded.rating,
    review_text = excluded.review_text,
    updated_at = now();

  return public.souqna_shop_reviews_list(p_shop_id);
end;
$$;

revoke all on function public.souqna_shop_reviews_list(bigint) from public;
revoke all on function public.souqna_shop_submit_review(bigint, smallint, text) from public;
grant execute on function public.souqna_shop_reviews_list(bigint) to anon, authenticated;
grant execute on function public.souqna_shop_submit_review(bigint, smallint, text) to authenticated;
