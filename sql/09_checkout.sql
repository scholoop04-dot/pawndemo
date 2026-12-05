-- =========================================================
-- ตะกร้า + สั่งซื้อ (ที่อยู่จัดส่ง / ใบกำกับภาษี / วิธีชำระเงิน)
-- รันหลัง supabase_payments.sql (และ supabase_fixes.sql) รันซ้ำได้
-- สร้างคำสั่งซื้อผ่านฟังก์ชัน place_checkout เท่านั้น ตรวจสินค้า/ราคา/ค่าส่งที่ฝั่งฐานข้อมูล
-- =========================================================
create table if not exists public.checkouts (
  id             uuid primary key default gen_random_uuid(),
  customer_id    uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  delivery       text not null check (delivery in ('standard', 'pickup')),
  recipient_name text, recipient_phone text, address_line text,
  district       text, province text, postcode text,
  tax_invoice    boolean not null default false,
  tax_name text, tax_id text, tax_address text, tax_email text,
  payment_method text not null check (payment_method in ('bank_transfer', 'promptpay')),
  subtotal       numeric(12,2) not null,
  shipping_fee   numeric(12,2) not null default 0,
  total          numeric(12,2) not null,
  created_at     timestamptz not null default now()
);
-- วิธีชำระเงิน: เงินสด (cash) ใช้ได้เฉพาะรับที่ร้าน (ตรวจที่ระดับฐานข้อมูลด้วย)
alter table public.checkouts drop constraint if exists checkouts_payment_method_check;
alter table public.checkouts add constraint checkouts_payment_method_check
  check (payment_method in ('bank_transfer', 'promptpay', 'cash'));
alter table public.checkouts drop constraint if exists checkouts_cash_pickup_chk;
alter table public.checkouts add constraint checkouts_cash_pickup_chk
  check (payment_method <> 'cash' or delivery = 'pickup');
alter table public.orders add column if not exists checkout_id uuid references public.checkouts(id) on delete set null;
create index if not exists orders_checkout_idx on public.orders (checkout_id);

alter table public.checkouts enable row level security;
drop policy if exists "co_select_own_or_admin" on public.checkouts;
drop policy if exists "co_admin_update" on public.checkouts;
drop policy if exists "co_admin_delete" on public.checkouts;
create policy "co_select_own_or_admin" on public.checkouts for select to authenticated using (customer_id = auth.uid() or public.is_admin());
create policy "co_admin_update" on public.checkouts for update to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "co_admin_delete" on public.checkouts for delete to authenticated using (public.is_admin());
grant select, update, delete on public.checkouts to authenticated;   -- ไม่มีสิทธิ์ insert ตรงๆ ต้องผ่าน place_checkout

-- หลักฐานการชำระเงินแนบกับ "ชุดคำสั่งซื้อ" ได้ (แทนรายออร์เดอร์)
alter table public.payments alter column order_id drop not null;
alter table public.payments add column if not exists checkout_id uuid references public.checkouts(id) on delete cascade;
alter table public.payments drop constraint if exists payments_target_chk;
alter table public.payments add constraint payments_target_chk check (order_id is not null or checkout_id is not null);
drop policy if exists "pay_insert_own" on public.payments;
create policy "pay_insert_own" on public.payments
  for insert to authenticated with check (
    customer_id = auth.uid()
    and status = 'pending' and verified_at is null and reject_reason is null
    and proof_path like auth.uid()::text || '/%'
    and (
      exists (select 1 from public.orders o where o.id = order_id and o.customer_id = auth.uid())
      or exists (select 1 from public.checkouts c where c.id = checkout_id and c.customer_id = auth.uid())
    )
  );

-- สั่งซื้อทั้งตะกร้าในครั้งเดียว (ทั้งหมดสำเร็จ หรือไม่สำเร็จเลย)
create or replace function public.place_checkout(p_codes text[], p_shipping jsonb, p_tax jsonb, p_payment text)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_codes text[]; v_code text; v_price numeric;
  v_sub numeric := 0; v_fee numeric := 0; v_id uuid;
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

  insert into public.checkouts (customer_id, delivery, recipient_name, recipient_phone, address_line, district, province, postcode,
                                tax_invoice, tax_name, tax_id, tax_address, tax_email, payment_method, subtotal, shipping_fee, total)
  values (v_uid, v_del, p_shipping->>'name', p_shipping->>'phone', p_shipping->>'addr', p_shipping->>'district',
          p_shipping->>'province', p_shipping->>'postcode',
          v_tax, p_tax->>'name', p_tax->>'id', p_tax->>'addr', p_tax->>'email', p_payment, v_sub, v_fee, v_sub + v_fee)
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
revoke all on function public.place_checkout(text[], jsonb, jsonb, text) from public, anon;
grant execute on function public.place_checkout(text[], jsonb, jsonb, text) to authenticated;
