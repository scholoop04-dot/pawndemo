-- =========================================================
-- ผ่อนผ่านตะกร้า: สินค้าที่ติ๊ก "ผ่อน" จะเป็นออร์เดอร์แบบผ่อน ชำระเฉพาะเงินดาวน์ตอนนี้ (ต้องมี down_payment ในสินค้า)
-- รันหลัง supabase_coupon_refund.sql รันซ้ำได้ — ยอดชุดคำสั่งซื้อ = ราคาสินค้าที่ซื้อเลย + เงินดาวน์ของที่ผ่อน + ค่าส่ง - ส่วนลด
-- =========================================================
drop function if exists public.place_checkout(text[], jsonb, jsonb, text, text);
create or replace function public.place_checkout(p_codes text[], p_shipping jsonb, p_tax jsonb, p_payment text,
                                                 p_coupon text default null, p_inst jsonb default '{}'::jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_codes text[]; v_code text; v_price numeric; v_down numeric; v_inst boolean;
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
    select price, down_payment into v_price, v_down from public.products where code = v_code and status = 'พร้อมขาย' for update;
    if not found then raise exception 'สินค้า % ไม่พร้อมขายแล้ว กรุณาลบออกจากตะกร้า', v_code; end if;
    if jsonb_exists(coalesce(p_inst, '{}'::jsonb), v_code) then
      if v_down is null then raise exception 'สินค้า % ไม่รองรับการผ่อน', v_code; end if;
      v_sub := v_sub + v_down;          -- ผ่อน: ชำระเงินดาวน์ตอนนี้
    else
      v_sub := v_sub + v_price;
    end if;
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
    v_inst := jsonb_exists(coalesce(p_inst, '{}'::jsonb), v_code);
    begin
      if v_inst then
        insert into public.orders (customer_id, product_code, order_type, checkout_id, down_payment, interest_rate, months)
        select v_uid, v_code, 'installment', v_id, pr.down_payment,
               least(greatest(coalesce((p_inst->v_code->>'rate')::numeric, 0), 0), 1),
               least(greatest(coalesce((p_inst->v_code->>'months')::int, 12), 1), 60)
        from public.products pr where pr.code = v_code;
      else
        insert into public.orders (customer_id, product_code, order_type, checkout_id) values (v_uid, v_code, 'purchase', v_id);
      end if;
    exception when unique_violation then
      raise exception 'คุณมีคำขอที่รออยู่สำหรับสินค้า % แล้ว', v_code;
    end;
  end loop;
  return v_id;
end $$;
revoke all on function public.place_checkout(text[], jsonb, jsonb, text, text, jsonb) from public, anon;
grant execute on function public.place_checkout(text[], jsonb, jsonb, text, text, jsonb) to authenticated;
