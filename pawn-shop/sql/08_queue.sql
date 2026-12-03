-- =========================================================
-- ระบบคิว: ใครสั่งก่อนได้ก่อน (รันหลัง supabase_fixes.sql) รันซ้ำได้
-- 1) ไม่นับซ้ำ: คนเดียวมีคำขอ pending ต่อสินค้าได้ 1 รายการ (unique index จาก supabase_fixes.sql)
-- 2) แอดมินยืนยัน/ปิดการขายได้เฉพาะคิวแรกของสินค้านั้น
-- 3) orders_view มีคอลัมน์ queue_no ให้แสดงลำดับคิว (1 = คิวแรก)
-- =========================================================

-- ---------- 1) บังคับลำดับคิวตอนเปลี่ยนสถานะ ----------
create or replace function public.enforce_order_queue()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.status = 'pending' and new.status in ('confirmed', 'completed') then
    -- มีคิวก่อนหน้าที่ยังรออยู่ ต้องจัดการคิวนั้นก่อน (ยืนยันหรือยกเลิก)
    if exists (select 1 from public.orders o
               where o.product_code = new.product_code
                 and o.status = 'pending'
                 and o.id <> new.id
                 and (o.created_at, o.id) < (new.created_at, new.id)) then
      raise exception 'ยังมีคิวก่อนหน้าของสินค้า % ที่รอดำเนินการ ต้องยืนยันหรือยกเลิกคิวนั้นก่อน', new.product_code
        using errcode = 'P0001';
    end if;

    -- มีคนได้สิทธิ์สินค้านี้ไปแล้ว
    if exists (select 1 from public.orders o
               where o.product_code = new.product_code
                 and o.status = 'confirmed'
                 and o.id <> new.id) then
      raise exception 'สินค้า % มีออร์เดอร์ที่ยืนยันแล้ว ต้องยกเลิกหรือปิดการขายออร์เดอร์นั้นก่อน', new.product_code
        using errcode = 'P0001';
    end if;
  end if;
  return new;
end $$;

drop trigger if exists orders_enforce_queue on public.orders;
create trigger orders_enforce_queue
  before update of status on public.orders
  for each row execute function public.enforce_order_queue();

-- ---------- 2) orders_view พร้อมลำดับคิว ----------
-- คำนวณลำดับจากทุกคำขอก่อน แล้วค่อยกรองแถวตามสิทธิ์ ลูกค้าจึงเห็นลำดับจริง
-- (ไม่เห็นข้อมูลคนอื่น) ส่วน queue_no ว่าง = ไม่ได้อยู่ในคิว (ยืนยัน/เสร็จ/ยกเลิกแล้ว)
create or replace view public.orders_view with (security_invoker = false) as
select id, created_at, order_type, status, product_code, customer_id,
       customer_name, customer_phone, product_name, product_price, search, queue_no
from (
  select o.id, o.created_at, o.order_type, o.status, o.product_code, o.customer_id,
         p.full_name as customer_name, p.phone as customer_phone,
         pr.name as product_name, pr.price as product_price,
         lower(coalesce(p.full_name, '') || ' ' || coalesce(p.phone, '') || ' ' ||
               o.product_code || ' ' || coalesce(pr.name, '')) as search,
         case when o.status = 'pending' then
           row_number() over (partition by o.product_code, (o.status = 'pending')
                              order by o.created_at, o.id)
         end::int as queue_no
  from public.orders o
  left join public.profiles p  on p.id = o.customer_id
  left join public.products pr on pr.code = o.product_code
) q
where customer_id = auth.uid() or public.is_admin();

revoke all on public.orders_view from anon;
grant select on public.orders_view to authenticated;
