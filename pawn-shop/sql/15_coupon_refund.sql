-- =========================================================
-- คืนสิทธิ์คูปองเมื่อยกเลิกชุดคำสั่งซื้อ (ยกเลิกครบทุกชิ้นในชุด) รันหลัง supabase_reviews_coupons.sql รันซ้ำได้
-- =========================================================
alter table public.checkouts add column if not exists coupon_refunded boolean not null default false;

-- โค้ดที่คืนสิทธิ์แล้วไม่นับว่า "ใช้ไปแล้ว" (ปรับฟังก์ชันตรวจโค้ดเดิมเพียงบรรทัดเดียว)
create or replace function public.coupon_discount(p_code text, p_sub numeric, p_uid uuid)
returns numeric language plpgsql security definer set search_path = public as $$
declare c record;
begin
  select * into c from public.coupons where code = upper(trim(p_code)) for update;
  if not found or not c.active then raise exception 'ไม่พบโค้ดส่วนลดนี้'; end if;
  if c.expires_at is not null and c.expires_at < current_date then raise exception 'โค้ดส่วนลดหมดอายุแล้ว'; end if;
  if c.max_uses is not null and c.used_count >= c.max_uses then raise exception 'โค้ดส่วนลดถูกใช้ครบแล้ว'; end if;
  if p_sub < c.min_subtotal then raise exception 'ต้องซื้อสินค้าอย่างน้อย % บาทจึงจะใช้โค้ดนี้ได้', c.min_subtotal; end if;
  if exists (select 1 from public.checkouts where customer_id = p_uid and coupon_code = c.code and not coupon_refunded) then
    raise exception 'คุณใช้โค้ดนี้ไปแล้ว';
  end if;
  return case when c.kind = 'percent' then round(p_sub * c.value / 100, 2) else least(c.value, p_sub) end;
end $$;
revoke all on function public.coupon_discount(text, numeric, uuid) from public, anon, authenticated;

create or replace function public.refund_coupon()
returns trigger language plpgsql security definer set search_path = public as $$
declare v text;
begin
  if new.status = 'cancelled' and old.status <> 'cancelled' and new.checkout_id is not null
     and not exists (select 1 from public.orders where checkout_id = new.checkout_id and status <> 'cancelled') then
    update public.checkouts set coupon_refunded = true
     where id = new.checkout_id and coupon_code is not null and not coupon_refunded
    returning coupon_code into v;
    if v is not null then
      update public.coupons set used_count = greatest(used_count - 1, 0) where code = v;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists orders_refund_coupon on public.orders;
create trigger orders_refund_coupon after update of status on public.orders for each row execute function public.refund_coupon();
