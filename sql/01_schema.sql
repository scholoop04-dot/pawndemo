-- =========================================================
-- royd'ko / หลุดจำนำ Select : Supabase schema
-- รันทั้งไฟล์ใน SQL Editor ของ Supabase ได้เลย
-- =========================================================

-- ---------- 1. profiles (บทบาทผู้ใช้) ----------
create table if not exists public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  role       text not null default 'customer' check (role in ('admin', 'customer')),
  full_name  text,
  phone      text,
  created_at timestamptz not null default now()
);

-- สร้างโปรไฟล์อัตโนมัติเมื่อมีคนสมัครสมาชิก
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, full_name)
  values (new.id, new.raw_user_meta_data->>'full_name');
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ฟังก์ชันเช็กว่าเป็น admin หรือไม่
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.profiles where id = auth.uid() and role = 'admin'
  );
$$;

-- ---------- 2. products (สินค้า) ----------
create table if not exists public.products (
  code            text primary key,                 -- รหัส เช่น NB-001
  category        text not null,                    -- หมวด
  name            text not null,                    -- ชื่อสินค้า
  price           numeric(12,2) not null,           -- ราคาขาย
  original_price  numeric(12,2),                    -- ราคาเดิม
  discount_pct    numeric(5,4) generated always as (
                    case when original_price > 0
                         then round(1 - price / original_price, 4)
                         else 0 end
                  ) stored,                         -- ส่วนลด (คำนวณเอง)
  grade           text,                             -- เกรดสภาพ A/B/...
  spec            text,                             -- สเปก
  defects         text,                             -- ตำหนิที่แจ้งไว้
  warranty        text,                             -- ประกัน
  car_year        int,                              -- ปีรถ
  mileage_km      int,                              -- เลขไมล์
  down_payment    numeric(12,2),                    -- เงินดาวน์
  status          text not null default 'พร้อมขาย'
                  check (status in ('พร้อมขาย', 'จองแล้ว', 'ขายแล้ว')),
  created_at      timestamptz not null default now()
);

-- ---------- 3. orders (คำขอจอง / ซื้อ / ผ่อน) ----------
create table if not exists public.orders (
  id              uuid primary key default gen_random_uuid(),
  customer_id     uuid not null references public.profiles(id) on delete cascade,
  product_code    text not null references public.products(code),
  order_type      text not null check (order_type in ('reserve', 'purchase', 'installment')),
  status          text not null default 'pending'
                  check (status in ('pending', 'confirmed', 'completed', 'cancelled')),
  -- ข้อมูลเฉพาะการผ่อน (เว้นว่างได้ถ้าไม่ใช่การผ่อน)
  down_payment    numeric(12,2),
  interest_rate   numeric(6,4),                     -- เช่น 0.07 = 7% ต่อปี
  months          int,
  note            text,
  created_at      timestamptz not null default now()
);

-- ---------- 4. เปิด RLS ----------
alter table public.profiles enable row level security;
alter table public.products enable row level security;
alter table public.orders   enable row level security;

-- ---------- 5. นโยบายสิทธิ์ (RLS policies) ----------

-- profiles: ดูและแก้โปรไฟล์ตัวเองได้ admin ดูทุกคน
create policy "profiles_select_own_or_admin" on public.profiles
  for select using (id = auth.uid() or public.is_admin());

create policy "profiles_update_own" on public.profiles
  for update using (id = auth.uid()) with check (id = auth.uid());

-- ไม่ให้ลูกค้าเปลี่ยน role ของตัวเองได้
revoke update on public.profiles from authenticated;
grant  update (full_name, phone) on public.profiles to authenticated;

-- products: ทุกคนอ่านได้เฉพาะสินค้า "พร้อมขาย" / admin อ่านทั้งหมดและจัดการได้
create policy "products_select_public" on public.products
  for select using (status = 'พร้อมขาย' or public.is_admin());

create policy "products_admin_insert" on public.products
  for insert with check (public.is_admin());

create policy "products_admin_update" on public.products
  for update using (public.is_admin()) with check (public.is_admin());

create policy "products_admin_delete" on public.products
  for delete using (public.is_admin());

-- orders: ลูกค้าดูและสร้างคำขอของตัวเองได้ (เฉพาะสินค้าที่พร้อมขาย)
-- admin ดูทั้งหมดและอัปเดตสถานะได้
create policy "orders_select_own_or_admin" on public.orders
  for select using (customer_id = auth.uid() or public.is_admin());

create policy "orders_insert_own" on public.orders
  for insert with check (
    customer_id = auth.uid()
    and exists (
      select 1 from public.products p
      where p.code = product_code and p.status = 'พร้อมขาย'
    )
  );

create policy "orders_admin_update" on public.orders
  for update using (public.is_admin()) with check (public.is_admin());

create policy "orders_admin_delete" on public.orders
  for delete using (public.is_admin());

-- ---------- 6. ข้อมูลเดโมสินค้า (จาก pawn-demo-data_1.xlsx) ----------
insert into public.products
  (code, category, name, price, original_price, grade, spec, defects, warranty, car_year, mileage_km, down_payment, status)
values
  ('NB-001','โน๊ตบุ๊ค','Lenovo ThinkPad T480',8900,10500,'B','Core i5-8350U / RAM 16GB / SSD 256GB / 14" FHD','รอยขีดข่วนเล็กน้อยที่ฝาหลัง','ประกัน 3 เดือน',null,null,null,'พร้อมขาย'),
  ('NB-002','โน๊ตบุ๊ค','Acer Aspire 5',11500,null,'A','Core i5-1235U / RAM 8GB / SSD 512GB / 15.6" FHD','ไม่พบ','ประกัน 3 เดือน',null,null,null,'พร้อมขาย'),
  ('PH-001','มือถือ','iPhone 12 128GB',9900,11500,'B','128GB / แบต 86% / Face ID ใช้ได้','รอยบางที่ขอบเครื่อง','ประกัน 7 วัน',null,null,null,'พร้อมขาย'),
  ('PH-002','มือถือ','Samsung Galaxy A54',6500,null,'A','8/128GB / จอ 6.4" AMOLED / กล้อง 50MP','ไม่พบ','ประกัน 7 วัน',null,null,null,'พร้อมขาย'),
  ('CM-001','กล้อง','Canon EOS 200D + เลนส์คิท',8200,null,'B','24.1MP APS-C / ชัตเตอร์ 12,000 / เลนส์ 18-55','ฝุ่นละเอียดในช่องมองภาพ ไม่กระทบภาพถ่าย','ขายตามสภาพ',null,null,null,'พร้อมขาย'),
  ('CM-002','กล้อง','Sony A6000 บอดี้',9500,10900,'A','24.3MP APS-C / ชัตเตอร์ 8,500 / ไม่มีเลนส์','ไม่พบ','ประกัน 1 เดือน',null,null,null,'พร้อมขาย'),
  ('TL-001','เครื่องมือช่าง','สว่านไร้สาย Makita 18V',2100,null,'A','18V / แบต 2 ก้อน / มีแท่นชาร์จ','ไม่พบ','ประกัน 7 วัน',null,null,null,'พร้อมขาย'),
  ('OT-001','นาฬิกา/ทีวี','Casio G-Shock GA-2100',2400,null,'B','กันน้ำ 200 ม. / สายเรซิน / ไม่มีกล่อง','รอยขนแมวที่กระจก','ขายตามสภาพ',null,null,null,'พร้อมขาย'),
  ('OT-002','นาฬิกา/ทีวี','ทีวี Samsung 43 นิ้ว 4K',5900,6900,'B','43" 4K Smart TV / มีรีโมต','ขอบเฟรมมีรอยถลอกเล็กน้อย','ประกัน 1 เดือน',null,null,null,'พร้อมขาย'),
  ('VH-001','รถ','Honda Wave 110i',21900,null,'A','110cc / เล่มพร้อมโอน','ไม่พบ','ตรวจสภาพก่อนส่งมอบ',2019,28000,3000,'พร้อมขาย'),
  ('VH-002','รถ','Honda Click 125i',32500,34900,'B','125cc / เล่มพร้อมโอน','รอยล้มเบาๆ ที่ฝาครอบข้างซ้าย','ตรวจสภาพก่อนส่งมอบ',2020,22000,4000,'พร้อมขาย'),
  ('VH-003','รถ','Toyota Vios 1.5',259000,null,'B','เกียร์ออโต้ / เล่มพร้อมโอน','สีกันชนหน้าทำใหม่ 1 จุด','ตรวจสภาพก่อนส่งมอบ',2016,98000,30000,'พร้อมขาย'),
  ('VH-004','รถ','Isuzu D-Max Cab 4',389000,null,'B','เกียร์ธรรมดา / เล่มพร้อมโอน','มีรอยใช้งานท้ายกระบะ','ตรวจสภาพก่อนส่งมอบ',2018,120000,50000,'พร้อมขาย')
on conflict (code) do nothing;

-- ---------- 7. ตั้งค่า admin ----------
-- สมัครสมาชิกด้วยอีเมลของแอดมินก่อน แล้วรันคำสั่งนี้ (แก้อีเมลให้ตรงกับของคุณ)
-- update public.profiles set role = 'admin'
--   where id = (select id from auth.users where email = 'admin@example.com');
