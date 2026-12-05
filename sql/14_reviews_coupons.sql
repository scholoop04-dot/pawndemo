-- =========================================================
-- รีวิวร้าน (แอดมินตรวจก่อนแสดง แสดงชื่อจริง) + คูปองส่วนลด
-- รันหลัง supabase_queue_close.sql รันซ้ำได้
-- =========================================================

-- ---------- 1) รีวิวร้าน ----------
create table if not exists public.reviews (
  id          uuid primary key default gen_random_uuid(),
  order_id    uuid not null unique references public.orders(id) on delete cascade,   -- 1 ออร์เดอร์ รีวิวได้ 1 ครั้ง
  customer_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  rating      int  not null check (rating between 1 and 5),
  body        text not null check (length(body) between 1 and 500),
  status      text not null default 'pending' check (status in ('pending', 'shown', 'hidden')),
  created_at  timestamptz not null default now()
);
alter table public.reviews enable row level security;
drop policy if exists "rv_select" on public.reviews;
drop policy if exists "rv_insert_own" on public.reviews;
drop policy if exists "rv_admin_update" on public.reviews;
drop policy if exists "rv_admin_delete" on public.reviews;
create policy "rv_select" on public.reviews for select to authenticated using (customer_id = auth.uid() or public.is_admin());
create policy "rv_insert_own" on public.reviews for insert to authenticated with check (
  customer_id = auth.uid() and status = 'pending'
  and exists (select 1 from public.orders o where o.id = order_id and o.customer_id = auth.uid() and o.status = 'completed'));
create policy "rv_admin_update" on public.reviews for update to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "rv_admin_delete" on public.reviews for delete to authenticated using (public.is_admin());
grant select, insert, update, delete on public.reviews to authenticated;

-- มุมมองสาธารณะ: เฉพาะรีวิวที่แอดมินอนุมัติ พร้อมชื่อจริงของผู้รีวิว (เปิดเผยแค่ชื่อ ไม่เปิดตาราง profiles)
create or replace view public.reviews_public as
select r.id, r.rating, r.body, r.created_at, p.full_name
from public.reviews r join public.profiles p on p.id = r.customer_id
where r.status = 'shown';
grant select on public.reviews_public to anon, authenticated;

-- ---------- 2) คูปองส่วนลด ----------
create table if not exists public.coupons (
  code         text primary key check (code = upper(code)),
  kind         text not null check (kind in ('amount', 'percent')),
  value        numeric(12,2) not null check (value > 0 and (kind = 'amount' or value <= 100)),
  min_subtotal numeric(12,2) not null default 0,
  max_uses     int check (max_uses is null or max_uses > 0),      -- ว่าง = ไม่จำกัด
  used_count   int not null default 0,
  expires_at   date,
  active       boolean not null default true,
  created_at   timestamptz not null default now()
);
alter table public.coupons enable row level security;
drop policy if exists "cp_admin_all" on public.coupons;
create policy "cp_admin_all" on public.coupons for all to authenticated using (public.is_admin()) with check (public.is_admin());
grant select, insert, update, delete on public.coupons to authenticated;   -- ลูกค้าไม่เห็นตารางนี้ ตรวจโค้ดผ่านฟังก์ชันเท่านั้น

alter table public.checkouts add column if not exists coupon_code text;
alter table public.checkouts add column if not exists discount numeric(12,2) not null default 0;

-- คำนวณส่วนลด (ใช้ภายใน): โค้ดต้องใช้ได้ ไม่หมดอายุ ไม่เกินจำนวนครั้ง ยอดถึงขั้นต่ำ และหนึ่งคนใช้โค้ดละครั้ง
create or replace function public.coupon_discount(p_code text, p_sub numeric, p_uid uuid)
returns numeric language plpgsql security definer set search_path = public as $$
declare c record;
begin
  select * into c from public.coupons where code = upper(trim(p_code)) for update;
  if not found or not c.active then raise exception 'ไม่พบโค้ดส่วนลดนี้'; end if;
  if c.expires_at is not null and c.expires_at < current_date then raise exception 'โค้ดส่วนลดหมดอายุแล้ว'; end if;
  if c.max_uses is not null and c.used_count >= c.max_uses then raise exception 'โค้ดส่วนลดถูกใช้ครบแล้ว'; end if;
  if p_sub < c.min_subtotal then raise exception 'ต้องซื้อสินค้าอย่างน้อย % บาทจึงจะใช้โค้ดนี้ได้', c.min_subtotal; end if;
  if exists (select 1 from public.checkouts where customer_id = p_uid and coupon_code = c.code) then
    raise exception 'คุณใช้โค้ดนี้ไปแล้ว';
  end if;
  return case when c.kind = 'percent' then round(p_sub * c.value / 100, 2) else least(c.value, p_sub) end;
end $$;
revoke all on function public.coupon_discount(text, numeric, uuid) from public, anon, authenticated;

-- ตรวจโค้ดให้หน้าเว็บแสดงยอดลด (ยอดจริงคำนวณซ้ำตอนสั่งซื้อ)
create or replace function public.check_coupon(p_code text, p_sub numeric)
returns numeric language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'กรุณาเข้าสู่ระบบ'; end if;
  return public.coupon_discount(p_code, p_sub, auth.uid());
end $$;
revoke all on function public.check_coupon(text, numeric) from public, anon;
grant execute on function public.check_coupon(text, numeric) to authenticated;

-- place_checkout เวอร์ชันมี p_coupon (ลบของเดิมก่อน กันเรียกซ้ำซ้อน)
drop function if exists public.place_checkout(text[], jsonb, jsonb, text);
create or replace function public.place_checkout(p_codes text[], p_shipping jsonb, p_tax jsonb, p_payment text, p_coupon text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_codes text[]; v_code text; v_price numeric;
  v_sub numeric := 0; v_fee numeric := 0; v_disc numeric := 0; v_id uuid;
  v_del text := coalesce(p_shipping->>'delivery', 'standard');
  v_tax boolean := coalesce((p_tax->>'on')::boolean, false);
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบ'; end if;
  select array_agg(distinct c) into v_codes from unnest(p_codes) c;
  if v_codes is null or array_length(v_codes, 1) > 10 then raise exception 'ตะกร้าต้องมี 1–10 รายการ'; end if;
  if v_del not in ('standard', 'pickup') then raise exception 'วิธีจัดส่งไม่ถูกต้อง'; end if;
  if p_payment not in ('bank_transfer', 'promptpay', 'cash') then raise exception 'วิธีชำระเงินไม่ถูกต้อง'; end if;
  if p_payment = 'cash' and v_del <> 'pickup' then raise exception 'ชำระเงินสดได้เฉพาะรับสินค้าที่ร้าน'; end if;
  if v_del = 'standard' and (
       coalesce(trim(p_shipping->>'name'), '') = '' or coalesce(trim(p_shipping->>'phone'), '') = ''
    or coalesce(trim(p_shipping->>'addr'), '') = '' or coalesce(trim(p_shipping->>'province'), '') = ''
    or coalesce(trim(p_shipping->>'postcode'), '') = '') then
    raise exception 'กรอกที่อยู่จัดส่งให้ครบ';
  end if;
  if v_tax and (coalesce(trim(p_tax->>'name'), '') = '' or coalesce(trim(p_tax->>'addr'), '') = ''
                or coalesce(p_tax->>'id', '') !~ '^\d{13}$') then
    raise exception 'กรอกข้อมูลใบกำกับภาษีให้ครบ (เลขผู้เสียภาษี 13 หลัก)';
  end if;

  foreach v_code in array v_codes loop
    select price into v_price from public.products where code = v_code and status = 'พร้อมขาย' for update;
    if not found then raise exception 'สินค้า % ไม่พร้อมขายแล้ว กรุณาลบออกจากตะกร้า', v_code; end if;
    v_sub := v_sub + v_price;
  end loop;

  if v_del = 'standard' then
    select coalesce(nullif(value, '')::numeric, 0) into v_fee from public.settings where key = 'shipping_fee';
    v_fee := coalesce(v_fee, 0);
  end if;

  if coalesce(trim(p_coupon), '') <> '' then
    v_disc := public.coupon_discount(p_coupon, v_sub, v_uid);
    update public.coupons set used_count = used_count + 1 where code = upper(trim(p_coupon));
  end if;

  insert into public.checkouts (customer_id, delivery, recipient_name, recipient_phone, address_line, district, province, postcode,
                                tax_invoice, tax_name, tax_id, tax_address, tax_email, payment_method, subtotal, shipping_fee, total,
                                coupon_code, discount)
  values (v_uid, v_del, p_shipping->>'name', p_shipping->>'phone', p_shipping->>'addr', p_shipping->>'district',
          p_shipping->>'province', p_shipping->>'postcode',
          v_tax, p_tax->>'name', p_tax->>'id', p_tax->>'addr', p_tax->>'email', p_payment, v_sub, v_fee, v_sub + v_fee - v_disc,
          case when v_disc > 0 then upper(trim(p_coupon)) end, v_disc)
  returning id into v_id;

  foreach v_code in array v_codes loop
    begin
      insert into public.orders (customer_id, product_code, order_type, checkout_id)
      values (v_uid, v_code, 'purchase', v_id);
    exception when unique_violation then
      raise exception 'คุณมีคำขอที่รออยู่สำหรับสินค้า % แล้ว', v_code;
    end;
  end loop;
  return v_id;
end $$;
revoke all on function public.place_checkout(text[], jsonb, jsonb, text, text) from public, anon;
grant execute on function public.place_checkout(text[], jsonb, jsonb, text, text) to authenticated;
