-- =========================================================
-- การเงิน (รายรับ-รายจ่าย): รันใน SQL Editor ครั้งเดียว รันซ้ำได้ — เห็นและแก้ได้เฉพาะ admin
-- =========================================================
create table if not exists public.transactions (
  id           uuid primary key default gen_random_uuid(),
  tx_date      date not null default current_date,
  kind         text not null check (kind in ('income', 'expense')),   -- รายรับ / รายจ่าย
  category     text not null,                                         -- หมวด (ตั้งรายการในหลังบ้าน CONFIG)
  amount       numeric(12,2) not null check (amount > 0),
  note         text,
  product_code text references public.products(code) on delete set null,
  created_at   timestamptz not null default now()
);
create index if not exists transactions_date_idx on public.transactions (tx_date desc);

alter table public.transactions enable row level security;
drop policy if exists "tx_admin_all" on public.transactions;
create policy "tx_admin_all" on public.transactions
  for all using (public.is_admin()) with check (public.is_admin());
grant select, insert, update, delete on public.transactions to authenticated;

-- สรุปรายเดือน/หมวด สำหรับ Dashboard (ใช้สิทธิ์ RLS เดิม)
create or replace view public.finance_monthly with (security_invoker = true) as
select date_trunc('month', tx_date)::date as month, kind, category,
       sum(amount) as total, count(*) as n
from public.transactions group by 1, 2, 3;
grant select on public.finance_monthly to authenticated;
