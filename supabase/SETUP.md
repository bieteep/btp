# BTP chat + orders: setup (one time)

1. Create a free project at https://supabase.com (region close to Jordan, e.g. Frankfurt).
2. SQL Editor > New query > paste `supabase/schema.sql` > Run.
3. Authentication > Email Templates > "Magic Link": add the line `Your code: {{ .Token }}` to the body (the site asks for the code, not the link).
4. Authentication > SMTP Settings: connect a real SMTP (e.g. Resend free plan). The built-in email sender is limited to a few emails per hour.
5. Project Settings > API: copy the Project URL and the `anon public` key.
6. Site admin panel > "الدردشة" tab: paste both and save, then Save & Publish.
7. Open `/admin.html` on the public site, sign in with the store email, press "أنا مالكة المتجر" (first sign-in only).
8. Backups: Free plan has none; use Settings > "تنزيل نسخة كاملة" weekly (Pro plan adds daily backups).
