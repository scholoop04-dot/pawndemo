-- =========================================================
-- มุมมองออร์เดอร์ (รวมชื่อลูกค้า/สินค้าไว้ให้ค้นและแบ่งหน้าจาก server)
-- รันใน SQL Editor ครั้งเดียว รันซ้ำได้ — ใช้สิทธิ์ RLS เดิม (admin เห็นทั้งหมด ลูกค้าเห็นของตัวเอง)
-- =========================================================
create or replace view public.orders_view with (security_invoker = true) as
select o.id, o.created_at, o.order_type, o.status, o.product_code, o.customer_id,
       p.full_name as customer_name, p.phone as customer_phone,
       pr.name as product_name, pr.price as product_price,
       lower(coalesce(p.full_name, '') || ' ' || coalesce(p.phone, '') || ' ' ||
             o.product_code || ' ' || coalesce(pr.name, '')) as search
from public.orders o
left join public.profiles p  on p.id = o.customer_id
left join public.products pr on pr.code = o.product_code;

grant select on public.orders_view to authenticated;
