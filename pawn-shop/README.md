# หลุดจำนำ Select (royd'ko)

เว็บแคตตาล็อกร้านสินค้ามือสอง + หลังบ้าน ใช้ Supabase เป็นฐานข้อมูล

- `index.html` หน้าร้านสำหรับลูกค้า
- `admin/index.html` หลังบ้านสำหรับแอดมิน (เข้าได้เฉพาะบัญชีที่ role = admin)
- `sql/` ไฟล์ SQL รันใน Supabase SQL Editor **ตามเลขลำดับ 01 → 19**

## ความปลอดภัย
- ในหน้าเว็บมีเฉพาะ URL และคีย์สาธารณะของ Supabase (anon / publishable) ซึ่งออกแบบให้เปิดเผยได้ ความปลอดภัยอยู่ที่ RLS ในไฟล์ SQL
- ห้ามใส่ `service_role` หรือ secret key ในไฟล์ใด ๆ ของ repo นี้ ถ้าต้องใช้ให้เก็บใน `.env` (ถูกกันไว้ใน `.gitignore` แล้ว) หรือใน Supabase Edge Function

## ตั้งค่าแอดมินครั้งแรก
สมัครสมาชิกด้วยอีเมลแอดมินก่อน แล้วรันใน SQL Editor (แก้อีเมล):
`update public.profiles set role = 'admin' where id = (select id from auth.users where email = 'อีเมลของคุณ');`

## เปิดเว็บด้วย GitHub Pages
Settings → Pages → Source: Deploy from a branch → Branch: `main` / `(root)` → Save
- หน้าร้าน: `https://scholoop04-dot.github.io/<ชื่อ repo>/`
- หลังบ้าน: `https://scholoop04-dot.github.io/<ชื่อ repo>/admin/`
