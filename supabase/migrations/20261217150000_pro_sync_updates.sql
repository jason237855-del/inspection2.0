-- 2026-12-17：預約被修改時，也同步更新驗屋 App（Pro）的案件
--
-- 原本 "booking-intake" trigger 只在新增、刪除預約時送到 App，後台改了日期、時間、方案後 App 案件不會跟著變
-- （例：12/26 台北富境那筆，App 還留著 13:00、加購複驗，使用者手動修好）。
-- 沿用 20261217130000_pro_sync_tracking.sql 的同一套機制（pg_net 送出＋pro_sync_* 追蹤＋check_pro_sync 重送）：
--   • 新增 trigger "booking-intake-update"：只有日期、時段、方案（inspection_type、needs_reinspection）、坪數
--     真的有變時才送 type = 'UPDATE'
--   • App 端（Pro booking-intake）只更新這四項；案件已取消、已開始驗屋（狀態不是待檢驗，或已有任何檢驗紀錄）就跳過
--   • 新增 pro_sync_type 記下要重送的類型；還沒確認建案成功的訂單（pro_synced_at 為 null 且類型是 INSERT）
--     被修改時維持送 INSERT（內容是最新資料）；App 端收到重複的 INSERT 會當成修改處理，不會遺漏
--   • App 回應若是「跳過」，在 pro_sync_last_error 註記原因，後台查得到

alter table public.booking_requests
    add column pro_sync_type text not null default 'INSERT' check (pro_sync_type in ('INSERT', 'UPDATE'));

-- 舊的單參數版本換成可指定類型的版本（同名不同參數會變成兩個函式，先移除舊的）
drop function if exists public.send_booking_to_pro(uuid);

create or replace function public.send_booking_to_pro(p_booking_id uuid, p_type text default 'INSERT')
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_row public.booking_requests%rowtype;
    v_type text;
    v_req bigint;
begin
    select * into v_row from public.booking_requests where id = p_booking_id;
    if not found then
        return;
    end if;
    -- 建案還沒確認成功前被修改：仍送 INSERT（帶最新資料），避免 App 還沒有案件而收不到修改
    v_type := case
        when p_type = 'UPDATE' and v_row.pro_synced_at is null and v_row.pro_sync_type = 'INSERT' then 'INSERT'
        else p_type
    end;
    v_req := public.post_booking_to_pro(v_type, to_jsonb(v_row), null);
    update public.booking_requests
    set pro_sync_request_id = v_req,
        pro_sync_requested_at = now(),
        -- 上一輪已同步成功、這次是新的修改：次數從 1 重新算；否則（重送）累加
        pro_sync_attempts = case when pro_synced_at is not null then 1 else pro_sync_attempts + 1 end,
        pro_sync_type = v_type,
        pro_synced_at = null,
        pro_sync_alerted_at = case when pro_synced_at is not null then null else pro_sync_alerted_at end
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
        perform public.send_booking_to_pro(new.id, 'INSERT');
        return new;
    elsif tg_op = 'UPDATE' then
        perform public.send_booking_to_pro(new.id, 'UPDATE');
        return new;
    elsif tg_op = 'DELETE' then
        perform public.post_booking_to_pro('DELETE', null, to_jsonb(old));
        return old;
    end if;
    return null;
end;
$$;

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
    v_content text;
    v_found boolean;
    v_alert_ids uuid[] := '{}';
    v_cron_secret text;
begin
    for b in
        select id, pro_sync_request_id, pro_sync_requested_at, pro_sync_attempts, pro_sync_alerted_at, pro_sync_type
        from public.booking_requests
        where pro_synced_at is null
          and coalesce(pro_sync_requested_at, created_at) > now() - interval '3 days'
        order by created_at
        limit 50
    loop
        v_found := false;
        v_status := null;
        v_error := null;
        v_timed_out := false;
        v_content := null;
        if b.pro_sync_request_id is not null then
            select true, r.status_code, r.error_msg, r.timed_out, r.content::text
            into v_found, v_status, v_error, v_timed_out, v_content
            from net._http_response r
            where r.id = b.pro_sync_request_id;
            v_found := coalesce(v_found, false);
        end if;

        if v_found and v_status between 200 and 299 then
            update public.booking_requests
            set pro_synced_at = now(),
                -- App 端跳過（案件已取消／已開始驗屋）或找不到案件時留下註記，後台查得到
                pro_sync_last_error = case
                    when v_content like '%"skipped":"cancelled"%' then 'App 案件已取消，未同步修改'
                    when v_content like '%"skipped":"started"%' then 'App 案件已開始驗屋，未同步修改'
                    when v_content like '%"reason":"no_case"%' then 'App 找不到對應案件，未同步修改'
                    else null
                end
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
            perform public.send_booking_to_pro(b.id, b.pro_sync_type);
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

revoke all on function public.send_booking_to_pro(uuid, text) from public, anon, authenticated;
revoke all on function public.booking_pro_sync_trigger() from public, anon, authenticated;
revoke all on function public.check_pro_sync() from public, anon, authenticated;

-- 只在這四項（日期、時段、方案、坪數）真的改變時觸發；
-- 追蹤欄位（pro_sync_*）的更新不在這個欄位清單裡，不會再觸發自己
create trigger "booking-intake-update"
    after update of preferred_date, time_slot, inspection_type, needs_reinspection, ping
    on public.booking_requests
    for each row
    when (
        old.preferred_date is distinct from new.preferred_date
        or old.time_slot is distinct from new.time_slot
        or old.inspection_type is distinct from new.inspection_type
        or old.needs_reinspection is distinct from new.needs_reinspection
        or old.ping is distinct from new.ping
    )
    execute function public.booking_pro_sync_trigger();
