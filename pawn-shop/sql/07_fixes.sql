-- =========================================================
-- แพตช์แก้ไขระบบออร์เดอร์: รันใน SQL Editor ครั้งเดียว รันซ้ำได้
-- 1) กันลูกค้าตั้งสถานะออร์เดอร์เอง
-- 2) ให้ลูกค้าเห็นชื่อ/ราคาสินค้าในออร์เดอร์ของตัวเอง แม้สินค้าจะถูกจอง/ขายแล้ว
-- 3) เปลี่ยนสถานะสินค้าอัตโนมัติเมื่อแอดมินเปลี่ยนสถานะออร์เดอร์
-- 4) กันลูกค้าส่งคำขอซ้ำ (สินค้าเดียวกัน ขณะยังรออยู่)
-- =========================================================

-- ---------- 1) ลูกค้าสร้างออร์เดอร์ได้เฉพาะสถานะ pending ----------
drop policy if exists "orders_insert_own" on public.orders;
create policy "orders_insert_own" on public.orders
  for insert with check (
    customer_id = auth.uid()
    and status = 'pending'
    and exists (select 1 from public.products p
                where p.code = product_code and p.status = 'พร้อมขาย')
  );

-- ---------- 2) orders_view: กรองแถวเอง ไม่ผูกกับ RLS ของ products ----------
-- (ไม่เปิดให้ลูกค้าเห็นสินค้าที่จอง/ขายแล้วในหน้าแคตตาล็อก)
-- ลูกค้าเห็นเฉพาะออร์เดอร์ของตัวเอง admin เห็นทั้งหมด
create or replace view public.orders_view with (security_invoker = false) as
select o.id, o.created_at, o.order_type, o.status, o.product_code, o.customer_id,
       p.full_name as customer_name, p.phone as customer_phone,
       pr.name as product_name, pr.price as product_price,
       lower(coalesce(p.full_name, '') || ' ' || coalesce(p.phone, '') || ' ' ||
             o.product_code || ' ' || coalesce(pr.name, '')) as search
from public.orders o
left join public.profiles p  on p.id = o.customer_id
left join public.products pr on pr.code = o.product_code
where o.customer_id = auth.uid() or public.is_admin();

revoke all on public.orders_view from anon;
grant select on public.orders_view to authenticated;

-- ---------- 3) เปลี่ยนสถานะสินค้าอัตโนมัติ ----------
-- confirmed  -> สินค้า "จองแล้ว"
-- completed  -> สินค้า "ขายแล้ว"
-- cancelled  -> คืนเป็น "พร้อมขาย" ถ้าสินค้ายัง "จองแล้ว" และไม่มีออร์เดอร์ยืนยันอื่นค้างอยู่
create or replace function public.sync_product_status()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status is not distinct from old.status then
    return new;
  end if;

  if new.status = 'confirmed' then
    update public.products set status = 'จองแล้ว'
     where code = new.product_code and status = 'พร้อมขาย';

  elsif new.status = 'completed' then
    update public.products set status = 'ขายแล้ว'
     where code = new.product_code;

  elsif new.status = 'cancelled' then
    update public.products set status = 'พร้อมขาย'
     where code = new.product_code
       and status = 'จองแล้ว'
       and not exists (select 1 from public.orders o
                       where o.product_code = new.product_code
                         and o.id <> new.id
                         and o.status = 'confirmed');
  end if;
  return new;
end $$;

drop trigger if exists orders_sync_product_status on public.orders;
create trigger orders_sync_product_status
  after update of status on public.orders
  for each row execute function public.sync_product_status();

-- ---------- 4) กันคำขอซ้ำ: 1 คน / 1 สินค้า / 1 คำขอที่ยังรออยู่ ----------
-- ถ้าบรรทัดนี้ error ว่ามีข้อมูลซ้ำ ให้ยกเลิก (cancelled) คำขอ pending ที่ซ้ำก่อน แล้วรันใหม่
create unique index if not exists orders_one_pending_per_customer_product
  on public.orders (customer_id, product_code)
  where status = 'pending';
