-- =========================================================
-- Phase 2: รายการโปรด + ยกเลิกคำขอของตัวเอง: รันใน SQL Editor ครั้งเดียว รันซ้ำได้
-- =========================================================

-- 1) รายการโปรด (แต่ละคนเห็น/แก้ได้เฉพาะของตัวเอง)
create table if not exists public.wishlist (
  user_id      uuid not null default auth.uid() references auth.users(id) on delete cascade,
  product_code text not null references public.products(code) on delete cascade,
  created_at   timestamptz not null default now(),
  primary key (user_id, product_code)
);
alter table public.wishlist enable row level security;
drop policy if exists "wish_select_own" on public.wishlist;
drop policy if exists "wish_insert_own" on public.wishlist;
drop policy if exists "wish_delete_own" on public.wishlist;
create policy "wish_select_own" on public.wishlist for select to authenticated using (user_id = auth.uid());
create policy "wish_insert_own" on public.wishlist for insert to authenticated with check (user_id = auth.uid());
create policy "wish_delete_own" on public.wishlist for delete to authenticated using (user_id = auth.uid());
grant select, insert, delete on public.wishlist to authenticated;

-- 2) ลูกค้ายกเลิกคำขอของตัวเองได้ (เฉพาะที่ยัง pending) ผ่านฟังก์ชัน ไม่เปิดสิทธิ์แก้ตาราง orders ตรงๆ
create or replace function public.cancel_my_order(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.orders set status = 'cancelled'
   where id = p_id and customer_id = auth.uid() and status = 'pending';
  if not found then
    raise exception 'ยกเลิกไม่ได้ (ไม่พบคำขอ หรือร้านดำเนินการไปแล้ว)';
  end if;
end $$;
revoke all on function public.cancel_my_order(uuid) from public, anon;
grant execute on function public.cancel_my_order(uuid) to authenticated;
