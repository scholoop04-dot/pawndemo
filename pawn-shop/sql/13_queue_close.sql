-- =========================================================
-- เลขคิวต่อสินค้า + ปิดการขาย (สถานะเสร็จสิ้น + สินค้าขายแล้ว + ลงรายรับ): รันหลัง supabase_checkout.sql และ supabase_finance.sql รันซ้ำได้
-- =========================================================

-- 1) เลขคิว: ลำดับคำขอของสินค้าชิ้นเดียวกัน (ให้ฟังก์ชันของระบบนับ เพราะลูกค้าเห็นแค่ออร์เดอร์ของตัวเอง)
alter table public.orders add column if not exists queue_no int;

create or replace function public.set_queue_no()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform pg_advisory_xact_lock(hashtext(new.product_code));   -- กันเลขชนกันเมื่อมีคนสั่งพร้อมกัน
  select coalesce(max(queue_no), 0) + 1 into new.queue_no
    from public.orders where product_code = new.product_code and status <> 'cancelled';
  return new;
end $$;
drop trigger if exists orders_queue_no on public.orders;
create trigger orders_queue_no before insert on public.orders for each row execute function public.set_queue_no();

-- เติมเลขคิวให้ออร์เดอร์เดิมตามวันที่สั่ง
update public.orders o set queue_no = s.rn
from (select id, row_number() over (partition by product_code order by created_at) rn
      from public.orders where status <> 'cancelled') s
where o.id = s.id and o.queue_no is null;

-- เพิ่ม queue_no ต่อท้ายมุมมองเดิม (คอลัมน์เดิมไม่เปลี่ยน)
create or replace view public.orders_view with (security_invoker = true) as
select o.id, o.created_at, o.order_type, o.status, o.product_code, o.customer_id,
       p.full_name as customer_name, p.phone as customer_phone,
       pr.name as product_name, pr.price as product_price,
       lower(coalesce(p.full_name, '') || ' ' || coalesce(p.phone, '') || ' ' ||
             o.product_code || ' ' || coalesce(pr.name, '')) as search,
       o.queue_no
from public.orders o
left join public.profiles p  on p.id = o.customer_id
left join public.products pr on pr.code = o.product_code;
grant select on public.orders_view to authenticated;

-- 2) ปิดการขาย (เฉพาะ admin): ทั้งหมดสำเร็จ หรือไม่สำเร็จเลย
--    ชุดคำสั่งซื้อ = ปิดทุกชิ้นในชุด ลงรายรับยอดรวมของชุด / คำขอเดี่ยว = ต้องเป็นแบบ "ซื้อ" ลงรายรับตามราคาสินค้า
create or replace function public.close_sale(p_order uuid)
returns void language plpgsql security definer set search_path = public as $$
declare o record; v_amt numeric; v_codes text[];
begin
  if not public.is_admin() then raise exception 'เฉพาะแอดมิน'; end if;
  select * into o from public.orders where id = p_order for update;
  if not found then raise exception 'ไม่พบคำขอ'; end if;
  if o.status in ('completed', 'cancelled') then raise exception 'คำขอนี้ปิดหรือยกเลิกไปแล้ว'; end if;

  if o.checkout_id is not null then
    select total into v_amt from public.checkouts where id = o.checkout_id;
    select array_agg(product_code) into v_codes from public.orders where checkout_id = o.checkout_id and status <> 'cancelled';
    update public.orders set status = 'completed' where checkout_id = o.checkout_id and status <> 'cancelled';
  else
    if o.order_type <> 'purchase' then raise exception 'ปิดการขายได้เฉพาะคำขอแบบซื้อ'; end if;
    select price into v_amt from public.products where code = o.product_code;
    v_codes := array[o.product_code];
    update public.orders set status = 'completed' where id = o.id;
  end if;

  update public.products set status = 'ขายแล้ว' where code = any(v_codes);
  insert into public.transactions (kind, category, amount, note, product_code)
  values ('income', 'ขายสินค้า', v_amt, 'ปิดการขาย ' || array_to_string(v_codes, ', '), v_codes[1]);
end $$;
revoke all on function public.close_sale(uuid) from public, anon;
grant execute on function public.close_sale(uuid) to authenticated;
