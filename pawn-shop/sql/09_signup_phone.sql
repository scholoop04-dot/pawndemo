-- =========================================================
-- เก็บเบอร์โทรตอนสมัคร (แม้เปิด Confirm email): รันใน SQL Editor ครั้งเดียว รันซ้ำได้
-- =========================================================
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, full_name, phone)
  values (new.id,
          new.raw_user_meta_data->>'full_name',
          nullif(new.raw_user_meta_data->>'phone', ''));
  return new;
end $$;
