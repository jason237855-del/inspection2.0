-- 2026-12-17：預約送到 Pro（inspection-app 的 booking-intake）改成「有追蹤、會重送、失敗會通知」
--
-- 原本的 "booking-intake" Database Webhook（supabase_functions.http_request）是送出就不管：
-- Pro 當機或回錯誤時，這筆預約不會進 Pro，結果只在 net._http_response 留約 6 小時就被清掉，沒有人會知道。
-- 改成：
--   • 新增預約時由 public.send_booking_to_pro() 用 pg_net 送出（payload 格式與原本的 Database Webhook 相同，
--     Pro 端不用改），並在訂單上記下 request id、送出時間、次數
--   • pg_cron 每 5 分鐘執行 public.check_pro_sync()：回 2xx 就標記 pro_synced_at；失敗或逾時就重送
--     （最多 10 次、只處理 3 天內）；連續失敗 3 次呼叫 send-line-notification 的 pro_sync_alert 模式通知管理員群組
--   • Pro 端以 booking_source_id upsert（ignoreDuplicates），重送不會重複建案
--   • 刪除預約時照舊通知 Pro（Pro 會刪掉尚未開始的案件、已有紀錄的改成已取消）；
--     訂單已刪除無處記錄，刪除通知維持送出即可（失敗會寫進 Postgres log）
-- Pro 的共用密鑰從原本寫在 trigger 定義裡，搬到 Vault 的 booking_intake_secret（不進版控）。
--
-- 同時加上「防止重複預約」（使用者 2026-12-17 決定的規則）：
--   同一支電話（只比數字）＋同日期＋同時段＋同建案＋同樓層戶號（忽略大小寫與空白），
--   且前一筆還沒取消，才算重複；同一人同時段驗不同戶（例如 19F、20F）照常可以預約。

-- ── 1. 追蹤欄位 ──
alter table public.booking_requests
    add column pro_synced_at timestamp with time zone,
    add column pro_sync_request_id bigint,
    add column pro_sync_requested_at timestamp with time zone,
    add column pro_sync_attempts integer not null default 0,
    add column pro_sync_last_error text,
    add column pro_sync_alerted_at timestamp with time zone;

-- 既有訂單都是舊機制送過的，視為已同步，不回頭重送
update public.booking_requests set pro_synced_at = created_at where pro_synced_at is null;

-- ── 2. 密鑰搬到 Vault（從現有 trigger 定義取出，不經過任何檔案）──
do $$
declare
    v_def text;
    v_secret text;
begin
    if exists (select 1 from vault.secrets where name = 'booking_intake_secret') then
        return;
    end if;
    select pg_get_triggerdef(t.oid) into v_def
    from pg_trigger t
    where t.tgrelid = 'public.booking_requests'::regclass and t.tgname = 'booking-intake';
    v_secret := substring(v_def from 'x-webhook-secret\\?":\\?"([^"\\]+)');
    if v_secret is null then
        raise exception '找不到現有 booking-intake trigger 的密鑰，請先在 Vault 建立 booking_intake_secret 再套用';
    end if;
    perform vault.create_secret(v_secret, 'booking_intake_secret', 'Pro booking-intake x-webhook-secret');
end;
$$;

-- ── 3. 送出函式 ──
create or replace function public.post_booking_to_pro(p_type text, p_record jsonb, p_old_record jsonb)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare
    v_secret text;
begin
    select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'booking_intake_secret';
    if v_secret is null then
        raise warning 'booking_intake_secret 未設定，略過送出到 Pro';
        return null;
    end if;
    return net.http_post(
        url := 'https://ralwrsmiwqqzmaimonfx.supabase.co/functions/v1/booking-intake',
        headers := jsonb_build_object('Content-Type', 'application/json', 'x-webhook-secret', v_secret),
        body := jsonb_build_object(
            'type', p_type,
            'table', 'booking_requests',
            'schema', 'public',
            'record', p_record,
            'old_record', p_old_record
        ),
        timeout_milliseconds := 10000
    );
end;
$$;

create or replace function public.send_booking_to_pro(p_booking_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_row public.booking_requests%rowtype;
    v_req bigint;
begin
    select * into v_row from public.booking_requests where id = p_booking_id;
    if not found then
        return;
    end if;
    v_req := public.post_booking_to_pro('INSERT', to_jsonb(v_row), null);
    update public.booking_requests
    set pro_sync_request_id = v_req,
        pro_sync_requested_at = now(),
        pro_sync_attempts = pro_sync_attempts + 1
    where id = p_booking_id;
end;
$$;

create or replace function public.booking_pro_sync_trigger()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
    if tg_op = 'INSERT' then
        perform public.send_booking_to_pro(new.id);
        return new;
    elsif tg_op = 'DELETE' then
        perform public.post_booking_to_pro('DELETE', null, to_jsonb(old));
        return old;
    end if;
    return null;
end;
$$;

-- ── 4. 定期檢查與重送 ──
create or replace function public.check_pro_sync()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    b record;
    v_status integer;
    v_error text;
    v_timed_out boolean;
    v_found boolean;
    v_alert_ids uuid[] := '{}';
    v_cron_secret text;
begin
    for b in
        select id, pro_sync_request_id, pro_sync_requested_at, pro_sync_attempts, pro_sync_alerted_at
        from public.booking_requests
        where pro_synced_at is null
          and created_at > now() - interval '3 days'
        order by created_at
        limit 50
    loop
        v_found := false;
        v_status := null;
        v_error := null;
        v_timed_out := false;
        if b.pro_sync_request_id is not null then
            select true, r.status_code, r.error_msg, r.timed_out
            into v_found, v_status, v_error, v_timed_out
            from net._http_response r
            where r.id = b.pro_sync_request_id;
            v_found := coalesce(v_found, false);
        end if;

        if v_found and v_status between 200 and 299 then
            update public.booking_requests
            set pro_synced_at = now(), pro_sync_last_error = null
            where id = b.id;
            continue;
        end if;

        -- 還在等回應（送出不到 2 分鐘）就先不動
        if not v_found and b.pro_sync_request_id is not null
           and b.pro_sync_requested_at > now() - interval '2 minutes' then
            continue;
        end if;

        update public.booking_requests
        set pro_sync_last_error = case
                when v_found then coalesce('HTTP ' || v_status, '') || coalesce(' ' || v_error, '')
                                  || case when v_timed_out then ' (逾時)' else '' end
                else '沒有收到回應'
            end
        where id = b.id;

        if b.pro_sync_attempts < 10 then
            perform public.send_booking_to_pro(b.id);
        end if;

        if b.pro_sync_attempts >= 3 and b.pro_sync_alerted_at is null then
            v_alert_ids := v_alert_ids || b.id;
        end if;
    end loop;

    if array_length(v_alert_ids, 1) > 0 then
        select decrypted_secret into v_cron_secret from vault.decrypted_secrets where name = 'notify_cron_secret';
        if v_cron_secret is not null then
            perform net.http_post(
                url := 'https://gzewuphhnxzyhiwnhjpm.supabase.co/functions/v1/send-line-notification',
                headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret', v_cron_secret),
                body := jsonb_build_object('mode', 'pro_sync_alert', 'booking_ids', to_jsonb(v_alert_ids)),
                timeout_milliseconds := 30000
            );
            update public.booking_requests set pro_sync_alerted_at = now() where id = any(v_alert_ids);
        end if;
    end if;
end;
$$;

revoke all on function public.post_booking_to_pro(text, jsonb, jsonb) from public, anon, authenticated;
revoke all on function public.send_booking_to_pro(uuid) from public, anon, authenticated;
revoke all on function public.booking_pro_sync_trigger() from public, anon, authenticated;
revoke all on function public.check_pro_sync() from public, anon, authenticated;

-- ── 5. 換掉舊的 Database Webhook（沿用同一個 trigger 名稱，執行順序不變）──
drop trigger if exists "booking-intake" on public.booking_requests;

create trigger "booking-intake"
    after insert or delete on public.booking_requests
    for each row execute function public.booking_pro_sync_trigger();

select cron.schedule('check-pro-sync', '*/5 * * * *', 'select public.check_pro_sync()');

-- ── 6. 防止重複預約 ──
-- 一般訪客送出時檢查（管理員手動建立不受限），並清掉訪客不該設定的系統欄位。放在 enforce_public_booking_rules 之後執行：
-- 該函式已對「同日期＋時段」取得 advisory lock，同時送出的重複單會排隊，不會兩筆都過。
create or replace function public.reject_duplicate_booking()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
    v_role text := auth.role();
begin
    if not coalesce(
        v_role = 'anon'
        or (v_role = 'authenticated' and not coalesce(public.has_role(auth.uid(), 'admin'), false)),
        false
    ) then
        return new;
    end if;

    -- 系統欄位一律由伺服器管理：訪客送什麼都清掉（避免自己標成「已通知」「已同步」而略過通知與重送）
    new.admin_notified_at := null;
    new.admin_notify_attempts := 0;
    new.admin_notify_last_error := null;
    new.pro_synced_at := null;
    new.pro_sync_request_id := null;
    new.pro_sync_requested_at := null;
    new.pro_sync_attempts := 0;
    new.pro_sync_last_error := null;
    new.pro_sync_alerted_at := null;

    if new.phone is null then
        return new;
    end if;

    if exists (
        select 1 from public.booking_requests b
        where b.preferred_date = new.preferred_date
          and b.time_slot is not distinct from new.time_slot
          and b.status in ('pending', 'confirmed')
          and regexp_replace(coalesce(b.phone, ''), '\D', '', 'g') = regexp_replace(new.phone, '\D', '', 'g')
          and lower(regexp_replace(coalesce(b.project_name, ''), '\s', '', 'g'))
              = lower(regexp_replace(coalesce(new.project_name, ''), '\s', '', 'g'))
          and lower(regexp_replace(coalesce(b.floor_unit, ''), '\s', '', 'g'))
              = lower(regexp_replace(coalesce(new.floor_unit, ''), '\s', '', 'g'))
    ) then
        raise exception '您已預約過這個時段（同一戶），不用重複送出；如需更改請聯繫官方 LINE';
    end if;

    return new;
end;
$$;

revoke all on function public.reject_duplicate_booking() from public, anon, authenticated;

-- trigger 名稱依字母順序執行：enforce_public_booking_rules（取得 lock）→ zz_reject_duplicate_booking
create trigger zz_reject_duplicate_booking
    before insert on public.booking_requests
    for each row execute function public.reject_duplicate_booking();
