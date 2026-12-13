-- orders: discount code, discount amount, payment method
alter table public.orders add column if not exists discount numeric not null default 0;
alter table public.orders add column if not exists promo text;
alter table public.orders add column if not exists pay text;

drop function if exists public.place_order(text,text,jsonb,text,text,text,numeric);

create or replace function public.place_order(p_name text, p_phone text, p_items jsonb, p_address text,
  p_pref text default null, p_notes text default null, p_fee numeric default 0,
  p_discount numeric default 0, p_promo text default null, p_pay text default null)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid := auth.uid(); conv uuid; it jsonb; sub numeric := 0; q int; pr numeric; o public.orders; clean jsonb := '[]'::jsonb; summary text := ''; disc numeric;
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  select id into conv from public.conversations where customer_id=uid;
  if conv is null then raise exception 'no_profile'; end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 20 then raise exception 'invalid_items'; end if;
  for it in select * from jsonb_array_elements(p_items) loop
    q := (it->>'qty')::int; pr := coalesce((it->>'price')::numeric,0);
    if q is null or q not between 1 and 99 or pr < 0 or pr > 100000 or coalesce(btrim(it->>'n'),'')='' then raise exception 'invalid_items'; end if;
    sub := sub + q*pr;
    clean := clean || jsonb_build_array(jsonb_build_object('n',left(it->>'n',120),'qty',q,'price',pr,
        'variant',left(coalesce(it->>'variant',''),200),'img',case when length(coalesce(it->>'img',''))<20000 then it->>'img' else null end));
    summary := summary || E'\n• ' || left(it->>'n',60) || ' × ' || q || coalesce(' (' || nullif(left(it->>'variant',80),'') || ')','');
  end loop;
  p_fee := least(greatest(coalesce(p_fee,0),0),100);
  disc := round(least(greatest(coalesce(p_discount,0),0),sub),2);
  p_promo := nullif(left(btrim(coalesce(p_promo,'')),40),'');
  p_pay := nullif(left(btrim(coalesce(p_pay,'')),20),'');
  insert into public.orders(customer_id,conversation_id,name,phone,items,address,delivery_pref,notes,subtotal,delivery_fee,discount,promo,pay,total)
    values (uid,conv,btrim(p_name),btrim(p_phone),clean,btrim(p_address),nullif(btrim(coalesce(p_pref,'')),''),nullif(btrim(coalesce(p_notes,'')),''),sub,p_fee,disc,p_promo,p_pay,sub-disc+p_fee)
    returning * into o;
  insert into public.messages(conversation_id,sender_id,sender_role,body,order_id)
    values (conv,uid,'customer','طلب جديد ' || o.order_no || summary
      || case when disc>0 then E'\nخصم' || coalesce(' ('||p_promo||')','') || ': -' || disc || ' د.أ' else '' end
      || E'\nالإجمالي: ' || o.total || ' د.أ' || coalesce(E'\nالدفع: ' || p_pay,''), o.id);
  return jsonb_build_object('order_no',o.order_no,'id',o.id,'total',o.total);
end $$;

revoke all on function public.place_order(text,text,jsonb,text,text,text,numeric,numeric,text,text) from public, anon;
grant execute on function public.place_order(text,text,jsonb,text,text,text,numeric,numeric,text,text) to authenticated;
