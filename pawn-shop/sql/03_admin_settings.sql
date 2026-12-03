-- =========================================================
-- ตั้งค่าร้าน (หน้า "ตั้งค่า" ในหลังบ้าน): รันใน SQL Editor ครั้งเดียว รันซ้ำได้
-- =========================================================
create table if not exists public.settings (
  key        text primary key,          -- เช่น name, phone, line, loan_rate
  value      text,
  updated_at timestamptz not null default now()
);

alter table public.settings enable row level security;

drop policy if exists "settings_read" on public.settings;
drop policy if exists "settings_admin_insert" on public.settings;
drop policy if exists "settings_admin_update" on public.settings;
drop policy if exists "settings_admin_delete" on public.settings;

-- ทุกคนอ่านได้ (หน้าแคตตาล็อกใช้แสดงข้อมูลร้าน) / แก้ได้เฉพาะ admin
create policy "settings_read" on public.settings for select using (true);
create policy "settings_admin_insert" on public.settings for insert with check (public.is_admin());
create policy "settings_admin_update" on public.settings for update using (public.is_admin()) with check (public.is_admin());
create policy "settings_admin_delete" on public.settings for delete using (public.is_admin());

grant select on public.settings to anon, authenticated;
grant insert, update, delete on public.settings to authenticated;
