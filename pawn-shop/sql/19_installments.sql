-- =========================================================
-- 1) ติดตามค่างวดของรายการผ่อน  2) คืนสิทธิ์คูปองเมื่อแอดมินลบออร์เดอร์
-- รันหลัง supabase_coupon_period.sql รันซ้ำได้
-- ปิดการขายรายการผ่อน: ลงรายรับเฉพาะเงินดาวน์ และสร้างตารางค่างวดรายเดือนให้อัตโนมัติ
-- =========================================================

-- ---------- 1) ตารางค่างวด ----------
create table if not exists public.installments (
  id          uuid primary key default gen_random_uuid(),
  order_id    uuid not null references public.orders(id) on delete cascade,
  customer_id uuid not null references public.profiles(id) on delete cascade,
  seq         int  not null,
  due_date    date not null,
  amount      numeric(12,2) not null check (amount > 0),
  status      text not null default 'unpaid' check (status in ('unpaid', 'paid')),
  paid_at     timestamptz,
  unique (order_id, seq)
);
alter table public.installments enable row level security;
drop policy if exists "inst_select_own_or_admin" on public.installments;
drop policy if exists "inst_admin_update" on public.installments;
drop policy if exists "inst_admin_delete" on public.installments;
create policy "inst_select_own_or_admin" on public.installments for select to authenticated
  using (customer_id = auth.uid() or public.is_admin());
create policy "inst_admin_update" on public.installments for update to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "inst_admin_delete" on public.installments for delete to authenticated using (public.is_admin());
grant select, update, delete on public.installments to authenticated;

-- สร้างตารางค่างวด: งวดละเท่ากัน (ดอกเบี้ยลดต้นแบบเดียวกับหน้าร้าน) งวดสุดท้ายปรับเศษสตางค์ งวดแรกครบ 1 เดือนนับจากวันปิดการขาย
create or replace function public.make_schedule(p_order uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  o record; v_price numeric; v_principal numeric; v_r numeric; v_n int;
  v_pmt numeric; v_total numeric; v_sum numeric := 0; v_amt numeric;
  v_start date := (now() at time zone 'Asia/Bangkok')::date;
begin
  select * into o from public.orders where id = p_order;
  select price into v_price from public.products where code = o.product_code;
  v_principal := v_price - coalesce(o.down_payment, 0);
  v_n := coalesce(o.months, 12);
  v_r := coalesce(o.interest_rate, 0) / 12;
  if v_r = 0 then v_pmt := v_principal / v_n;
  else v_pmt := v_principal * v_r / (1 - power(1 + v_r, -v_n)); end if;
  v_total := round(v_pmt * v_n, 2);
  for i in 1..v_n loop
    if i < v_n then v_amt := round(v_pmt, 2); else v_amt := v_total - v_sum; end if;
    v_sum := v_sum + v_amt;
    insert into public.installments (order_id, customer_id, seq, due_date, amount)
    values (p_order, o.customer_id, i, v_start + make_interval(months => i), v_amt)
    on conflict (order_id, seq) do nothing;
  end loop;
end $$;
revoke all on function public.make_schedule(uuid) from public, anon, authenticated;

-- ปิดการขาย (แทนเวอร์ชันเดิม): รองรับซื้อขาดและผ่อน
create or replace function public.close_sale(p_order uuid)
returns void language plpgsql security definer set search_path = public as $$
declare o record; r record; v_amt numeric; v_codes text[];
begin
  if not public.is_admin() then raise exception 'เฉพาะแอดมิน'; end if;
  select * into o from public.orders where id = p_order for update;
  if not found then raise exception 'ไม่พบคำขอ'; end if;
  if o.status in ('completed', 'cancelled') then raise exception 'คำขอนี้ปิดหรือยกเลิกไปแล้ว'; end if;

  if o.checkout_id is not null then
    select total into v_amt from public.checkouts where id = o.checkout_id;
    select array_agg(product_code) into v_codes from public.orders where checkout_id = o.checkout_id and status <> 'cancelled';
    for r in select id from public.orders where checkout_id = o.checkout_id and status <> 'cancelled' and order_type = 'installment' loop
      perform public.make_schedule(r.id);
    end loop;
    update public.orders set status = 'completed' where checkout_id = o.checkout_id and status <> 'cancelled';
  else
    if o.order_type not in ('purchase', 'installment') then raise exception 'ปิดการขายได้เฉพาะคำขอแบบซื้อหรือผ่อน'; end if;
    if o.order_type = 'installment' then
      v_amt := o.down_payment;
      if v_amt is null or v_amt <= 0 then raise exception 'ไม่มียอดเงินดาวน์ของรายการผ่อนนี้'; end if;
      perform public.make_schedule(o.id);
    else
      select price into v_amt from public.products where code = o.product_code;
    end if;
    v_codes := array[o.product_code];
    update public.orders set status = 'completed' where id = o.id;
  end if;

  update public.products set status = 'ขายแล้ว' where code = any(v_codes);
  insert into public.transactions (kind, category, amount, note, product_code)
  values ('income', 'ขายสินค้า', v_amt, 'ปิดการขาย ' || array_to_string(v_codes, ', '), v_codes[1]);
end $$;
revoke all on function public.close_sale(uuid) from public, anon;
grant execute on function public.close_sale(uuid) to authenticated;

-- แอดมินรับชำระค่างวด: ลงรายรับหมวด "ค่างวด"
create or replace function public.record_installment(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare i record; v_code text;
begin
  if not public.is_admin() then raise exception 'เฉพาะแอดมิน'; end if;
  select * into i from public.installments where id = p_id for update;
  if not found then raise exception 'ไม่พบงวดนี้'; end if;
  if i.status = 'paid' then raise exception 'งวดนี้รับชำระแล้ว'; end if;
  update public.installments set status = 'paid', paid_at = now() where id = p_id;
  select product_code into v_code from public.orders where id = i.order_id;
  insert into public.transactions (kind, category, amount, note, product_code)
  values ('income', 'ค่างวด', i.amount, 'งวดที่ ' || i.seq || ' · ' || v_code, v_code);
end $$;
revoke all on function public.record_installment(uuid) from public, anon;
grant execute on function public.record_installment(uuid) to authenticated;

-- ---------- 2) ลบออร์เดอร์ = คืนสิทธิ์คูปอง ----------
-- คืนเฉพาะเมื่อชุดนั้นไม่เหลือออร์เดอร์ที่ใช้งานอยู่ และไม่มีออร์เดอร์ที่ปิดการขายแล้ว (ขายจริงแล้วไม่คืน)
create or replace function public.refund_coupon_on_delete()
returns trigger language plpgsql security definer set search_path = public as $$
declare v text;
begin
  if old.checkout_id is not null and old.status <> 'completed'
     and not exists (select 1 from public.orders where checkout_id = old.checkout_id and id <> old.id and status <> 'cancelled')
     and not exists (select 1 from public.orders where checkout_id = old.checkout_id and status = 'completed') then
    update public.checkouts set coupon_refunded = true
     where id = old.checkout_id and coupon_code is not null and not coupon_refunded
    returning coupon_code into v;
    if v is not null then
      update public.coupons set used_count = greatest(used_count - 1, 0) where code = v;
    end if;
  end if;
  return old;
end $$;
drop trigger if exists orders_refund_coupon_del on public.orders;
create trigger orders_refund_coupon_del after delete on public.orders
  for each row execute function public.refund_coupon_on_delete();
