-- =========================================================
-- 1) ยอดสลิปต้องตรงกับยอดที่ต้องชำระเป๊ะ  2) สลิปที่ยังใช้งานได้มีได้ 1 ใบต่อชุดคำสั่งซื้อ
-- 3) สถิติหน้าร้าน (ยอดขายต่อหมวด + คะแนนรีวิวต่อสินค้า) และสวิตช์เปิด/ปิดยอดขายในหลังบ้าน
-- รันหลัง supabase_cart_installment.sql รันซ้ำได้
-- ถ้ามีสลิปซ้ำอยู่แล้วในฐานข้อมูล ข้อ 2 จะสร้างไม่ได้ ให้ลบสลิปที่ซ้ำก่อน
-- =========================================================

-- 1) บังคับยอดสลิป = ยอดสุทธิของชุดคำสั่งซื้อ
drop policy if exists "pay_insert_own" on public.payments;
create policy "pay_insert_own" on public.payments
  for insert to authenticated with check (
    customer_id = auth.uid()
    and status = 'pending' and verified_at is null and reject_reason is null
    and proof_path like auth.uid()::text || '/%'
    and (
      exists (select 1 from public.orders o where o.id = order_id and o.customer_id = auth.uid())
      or exists (select 1 from public.checkouts c
                 where c.id = checkout_id and c.customer_id = auth.uid()
                   and (kind <> 'payment_slip' or c.total = amount))
    )
  );

-- 2) สลิปที่ยังไม่ถูกปฏิเสธ มีได้ใบเดียวต่อชุดคำสั่งซื้อ
create unique index if not exists payments_one_active_slip
  on public.payments (checkout_id) where kind = 'payment_slip' and status in ('pending', 'verified');

-- 3) สถิติหน้าร้าน
insert into public.settings (key, value) values ('show_sales', 'on') on conflict (key) do nothing;

create or replace function public.shop_stats()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'show_sales', coalesce((select value from public.settings where key = 'show_sales'), 'on') = 'on',
    'sold', coalesce((select jsonb_object_agg(cat, n) from (
              select p.category as cat, count(*) as n
              from public.orders o join public.products p on p.code = o.product_code
              where o.status = 'completed' group by p.category) s), '{}'::jsonb),
    'ratings', coalesce((select jsonb_object_agg(code, jsonb_build_object('avg', avg, 'n', n)) from (
              select o.product_code as code, round(avg(r.rating), 1) as avg, count(*) as n
              from public.reviews r join public.orders o on o.id = r.order_id
              where r.status = 'shown' group by o.product_code) s), '{}'::jsonb)
  );
$$;
revoke all on function public.shop_stats() from public;
grant execute on function public.shop_stats() to anon, authenticated;
