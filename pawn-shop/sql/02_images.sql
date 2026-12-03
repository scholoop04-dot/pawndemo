-- =========================================================
-- ภาพสินค้าหลายภาพ: รันใน SQL Editor หลังรัน supabase_schema.sql แล้ว
-- =========================================================

-- 1) ตารางเก็บภาพของแต่ละสินค้า
create table if not exists public.product_images (
  id           uuid primary key default gen_random_uuid(),
  product_code text not null references public.products(code) on delete cascade,
  url          text not null,          -- ลิงก์ภาพสำหรับแสดงผล
  path         text not null,          -- ตำแหน่งไฟล์ใน Storage (ใช้ตอนลบ)
  label        text,                   -- เช่น ด้านหน้า / ด้านข้าง / จุดตำหนิ
  sort_order   int  not null default 0,
  created_at   timestamptz not null default now()
);

alter table public.product_images enable row level security;

-- ทุกคนดูภาพของสินค้า "พร้อมขาย" ได้ / admin ดูได้ทั้งหมด
create policy "images_select" on public.product_images
  for select using (
    public.is_admin()
    or exists (select 1 from public.products p
               where p.code = product_code and p.status = 'พร้อมขาย')
  );

create policy "images_admin_insert" on public.product_images
  for insert with check (public.is_admin());
create policy "images_admin_update" on public.product_images
  for update using (public.is_admin()) with check (public.is_admin());
create policy "images_admin_delete" on public.product_images
  for delete using (public.is_admin());

grant select on public.product_images to anon, authenticated;
grant insert, update, delete on public.product_images to authenticated;

-- 2) ที่เก็บไฟล์ (ภาพไม่เกิน 1 MB, เฉพาะ jpg/png/webp)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('product-images', 'product-images', true, 1048576,
        array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do nothing;

-- ทุกคนดูภาพได้ (bucket เป็น public) / เขียน-ลบได้เฉพาะ admin
create policy "product_images_admin_insert" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'product-images' and public.is_admin());
create policy "product_images_admin_update" on storage.objects
  for update to authenticated
  using (bucket_id = 'product-images' and public.is_admin());
create policy "product_images_admin_delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'product-images' and public.is_admin());
