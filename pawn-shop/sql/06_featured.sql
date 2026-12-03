-- =========================================================
-- สินค้าแนะนำ (หน้าแรก): รันใน SQL Editor ครั้งเดียว รันซ้ำได้
-- =========================================================
alter table public.products add column if not exists is_featured boolean not null default false;
