-- =========================================================
-- สถานะจัดส่ง + เลขพัสดุ + ลูกค้าลบสลิปที่ยังรอตรวจ: รันหลัง supabase_checkout.sql รันซ้ำได้
-- แอดมินแก้สถานะจัดส่งผ่านนโยบาย co_admin_update ที่มีอยู่แล้ว ลูกค้าแก้เองไม่ได้
-- =========================================================
alter table public.checkouts add column if not exists ship_status text not null default 'preparing';
alter table public.checkouts add column if not exists carrier text;
alter table public.checkouts add column if not exists tracking_no text;
alter table public.checkouts add column if not exists shipped_at timestamptz;
alter table public.checkouts drop constraint if exists checkouts_ship_status_check;
alter table public.checkouts add constraint checkouts_ship_status_check
  check (ship_status in ('preparing', 'shipped', 'delivered'));

-- ลูกค้าลบหลักฐานของตัวเองได้ เฉพาะที่ยังรอตรวจ (pending)
drop policy if exists "pay_delete_own_pending" on public.payments;
create policy "pay_delete_own_pending" on public.payments
  for delete to authenticated using (customer_id = auth.uid() and status = 'pending');
drop policy if exists "proofs_delete_own" on storage.objects;
create policy "proofs_delete_own" on storage.objects for delete to authenticated
  using (bucket_id = 'payment-proofs' and (storage.foldername(name))[1] = auth.uid()::text);
