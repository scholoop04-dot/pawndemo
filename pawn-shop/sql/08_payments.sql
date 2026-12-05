-- =========================================================
-- หลักฐานการชำระเงิน/เอกสาร: รันใน SQL Editor ครั้งเดียว รันซ้ำได้
-- ไฟล์เก็บใน bucket ส่วนตัว (ไม่ใช่ public) เห็นได้เฉพาะเจ้าของไฟล์และ admin
-- =========================================================
create table if not exists public.payments (
  id            uuid primary key default gen_random_uuid(),
  order_id      uuid not null references public.orders(id) on delete cascade,
  customer_id   uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  kind          text not null check (kind in ('payment_slip', 'id_card', 'income_doc', 'other')),
  amount        numeric(12,2) check (amount is null or amount > 0),
  proof_path    text not null,
  note          text,
  status        text not null default 'pending' check (status in ('pending', 'verified', 'rejected')),
  reject_reason text,
  verified_at   timestamptz,
  created_at    timestamptz not null default now(),
  check (kind <> 'payment_slip' or amount is not null)
);
create index if not exists payments_order_idx on public.payments (order_id);

alter table public.payments enable row level security;
drop policy if exists "pay_select_own_or_admin" on public.payments;
drop policy if exists "pay_insert_own" on public.payments;
drop policy if exists "pay_admin_update" on public.payments;
drop policy if exists "pay_admin_delete" on public.payments;
create policy "pay_select_own_or_admin" on public.payments
  for select to authenticated using (customer_id = auth.uid() or public.is_admin());
create policy "pay_insert_own" on public.payments
  for insert to authenticated with check (
    customer_id = auth.uid()
    and status = 'pending' and verified_at is null and reject_reason is null
    and proof_path like auth.uid()::text || '/%'
    and exists (select 1 from public.orders o where o.id = order_id and o.customer_id = auth.uid())
  );
create policy "pay_admin_update" on public.payments
  for update to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "pay_admin_delete" on public.payments
  for delete to authenticated using (public.is_admin());
grant select, insert, update, delete on public.payments to authenticated;

-- ที่เก็บไฟล์ส่วนตัว: ไม่เกิน 5 MB, jpg/png/webp/pdf, โฟลเดอร์แรก = id ผู้ใช้
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('payment-proofs', 'payment-proofs', false, 5242880,
        array['image/jpeg', 'image/png', 'image/webp', 'application/pdf'])
on conflict (id) do nothing;

drop policy if exists "proofs_insert_own" on storage.objects;
drop policy if exists "proofs_select_own_or_admin" on storage.objects;
drop policy if exists "proofs_admin_delete" on storage.objects;
create policy "proofs_insert_own" on storage.objects for insert to authenticated
  with check (bucket_id = 'payment-proofs' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "proofs_select_own_or_admin" on storage.objects for select to authenticated
  using (bucket_id = 'payment-proofs' and ((storage.foldername(name))[1] = auth.uid()::text or public.is_admin()));
create policy "proofs_admin_delete" on storage.objects for delete to authenticated
  using (bucket_id = 'payment-proofs' and public.is_admin());
