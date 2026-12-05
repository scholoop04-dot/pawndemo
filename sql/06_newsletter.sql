-- =========================================================
-- สมัครรับข่าวสาร (Footer): รันใน SQL Editor ครั้งเดียว รันซ้ำได้
-- ใครก็สมัครได้ (เพิ่มอย่างเดียว) / เห็นและลบได้เฉพาะ admin
-- =========================================================
create table if not exists public.newsletter_subscribers (
  id         uuid primary key default gen_random_uuid(),
  email      text not null check (length(email) <= 254 and email ~* '^[^\s@]+@[^\s@]+\.[^\s@]{2,}$'),
  created_at timestamptz not null default now()
);
create unique index if not exists newsletter_email_uniq on public.newsletter_subscribers (lower(email));

alter table public.newsletter_subscribers enable row level security;
drop policy if exists "nl_insert_any" on public.newsletter_subscribers;
drop policy if exists "nl_admin_select" on public.newsletter_subscribers;
drop policy if exists "nl_admin_delete" on public.newsletter_subscribers;
create policy "nl_insert_any"   on public.newsletter_subscribers for insert to anon, authenticated with check (true);
create policy "nl_admin_select" on public.newsletter_subscribers for select to authenticated using (public.is_admin());
create policy "nl_admin_delete" on public.newsletter_subscribers for delete to authenticated using (public.is_admin());

grant insert on public.newsletter_subscribers to anon, authenticated;
grant select, delete on public.newsletter_subscribers to authenticated;
