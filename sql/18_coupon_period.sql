-- =========================================================
-- คูปอง: กำหนดช่วงวัน-เวลาที่ใช้ได้ (เริ่ม / สิ้นสุด) รันหลัง supabase_exact_slip_stats.sql รันซ้ำได้
-- คูปองเดิมที่มีแค่วันหมดอายุ (expires_at) จะถูกแปลงเป็นเวลาสิ้นสุด = สิ้นวันนั้นตามเวลาไทย
-- =========================================================
alter table public.coupons add column if not exists starts_at timestamptz;
alter table public.coupons add column if not exists ends_at   timestamptz;
alter table public.coupons drop constraint if exists coupons_period_chk;
alter table public.coupons add constraint coupons_period_chk check (starts_at is null or ends_at is null or ends_at > starts_at);

update public.coupons set ends_at = ((expires_at + 1)::timestamp at time zone 'Asia/Bangkok')
 where expires_at is not null and ends_at is null;

create or replace function public.coupon_discount(p_code text, p_sub numeric, p_uid uuid)
returns numeric language plpgsql security definer set search_path = public as $$
declare c record;
begin
  select * into c from public.coupons where code = upper(trim(p_code)) for update;
  if not found or not c.active then raise exception 'ไม่พบโค้ดส่วนลดนี้'; end if;
  if c.starts_at is not null and now() < c.starts_at then
    raise exception 'โค้ดส่วนลดยังไม่เริ่มใช้งาน (เริ่ม %)', to_char(c.starts_at at time zone 'Asia/Bangkok', 'DD/MM/YYYY HH24:MI');
  end if;
  if c.ends_at is not null and now() >= c.ends_at then raise exception 'โค้ดส่วนลดหมดอายุแล้ว'; end if;
  if c.max_uses is not null and c.used_count >= c.max_uses then raise exception 'โค้ดส่วนลดถูกใช้ครบแล้ว'; end if;
  if p_sub < c.min_subtotal then raise exception 'ต้องซื้อสินค้าอย่างน้อย % บาทจึงจะใช้โค้ดนี้ได้', c.min_subtotal; end if;
  if exists (select 1 from public.checkouts where customer_id = p_uid and coupon_code = c.code and not coupon_refunded) then
    raise exception 'คุณใช้โค้ดนี้ไปแล้ว';
  end if;
  return case when c.kind = 'percent' then round(p_sub * c.value / 100, 2) else least(c.value, p_sub) end;
end $$;
revoke all on function public.coupon_discount(text, numeric, uuid) from public, anon, authenticated;
