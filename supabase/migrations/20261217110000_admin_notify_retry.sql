-- 2026-12-17：管理員 LINE 通知失敗時自動補發
--
-- 原本 send-line-notification 只在客人送出預約的當下由前端呼叫一次，LINE 推播失敗就沒有人會再試，
-- 客人看到「預約已送出」，管理員卻沒收到通知。改成：
--   • 記錄每筆訂單的通知嘗試次數與最後一次錯誤（後台可看到「尚未通知」的訂單）
--   • pg_cron 每 5 分鐘檢查一次，有「官網送出超過 2 分鐘仍未通知」的訂單才呼叫
--     send-line-notification 的補發模式（帶 x-cron-secret，密鑰存在 Vault 的 notify_cron_secret，
--     Edge Function 端是 NOTIFY_CRON_SECRET；兩者都不進版控）
--   • 最多嘗試 10 次、只補發 3 天內的訂單，避免無止境重試

alter table public.booking_requests
    add column admin_notify_attempts integer not null default 0,
    add column admin_notify_last_error text;

create extension if not exists pg_cron;

select cron.schedule(
    'retry-admin-line-notifications',
    '*/5 * * * *',
    $cron$
    select net.http_post(
        url := 'https://gzewuphhnxzyhiwnhjpm.supabase.co/functions/v1/send-line-notification',
        headers := jsonb_build_object(
            'Content-Type', 'application/json',
            'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'notify_cron_secret')
        ),
        body := '{"mode":"retry"}'::jsonb,
        timeout_milliseconds := 30000
    )
    where exists (
        select 1 from public.booking_requests
        where source = 'web'
          and admin_notified_at is null
          and status <> 'cancelled'
          and admin_notify_attempts < 10
          and created_at < now() - interval '2 minutes'
          and created_at > now() - interval '3 days'
    )
    and exists (select 1 from vault.decrypted_secrets where name = 'notify_cron_secret');
    $cron$
);
