-- 2026-12-17：資安小修（2026-12-16 健檢結果）
--
-- 1) slugify_group_name 沒有固定 search_path（Supabase 安全建議 0011）。
--    函式只用 pg_catalog 的內建函式，固定成空字串即可。
-- 2) 移除 bootstrap_first_admin：「資料庫裡還沒有管理員時，第一個登入的人自動變成管理員」。
--    正式庫早已有管理員，這個入口只剩風險（萬一管理員資料被清空，任何註冊者都能取得後台權限）。
--    之後新增管理員請用後台「管理員設定」（add_admin_by_email，只有管理員能呼叫）。
-- 3) 移除 admin_exists：前端已不再使用，且它是訪客也能呼叫的 security definer 函式。

alter function public.slugify_group_name(text) set search_path = '';

drop function if exists public.bootstrap_first_admin();
drop function if exists public.admin_exists();
