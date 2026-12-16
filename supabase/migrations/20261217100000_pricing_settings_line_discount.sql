-- 2026-12-17：價格集中到一張設定表＋LINE 好友折抵改成「綁定 LINE 後才套用」
--
-- 1) 價格原本寫死在三個地方（前端 BookingForm.tsx、Edge Function bind-line-booking、這裡的資料庫函式），
--    漏改一處就會前後台不一致。改成全部讀 public.pricing_settings（單列設定表，後台可調整）。
-- 2) 原本官網預約一律直接以「原價 − LINE 好友折抵」計價，跟頁面上「加入官方 LINE 才現折」不符。
--    改成：送出時 price = 原價；discounted_price 記「綁定 LINE 後的價格」；
--    bind-line-booking 綁定成功才把 price 改成 discounted_price（該函式原本就是這樣寫的）。
--    團報訂單不適用 LINE 折抵，計價維持由 booking_group_pricing 處理。
-- 3) 新增 booking_requests.reinspection_amount，記下送出當時的複驗加購金額。
--    團報重算時「複驗不打折」要扣掉這個金額，日後調整複驗價也不會算錯舊訂單。
--
-- 只影響之後新增的預約，既有訂單金額不變。

create table public.pricing_settings (
    id boolean primary key default true check (id),  -- 固定只有一列
    newbuild_base integer not null default 6666 check (newbuild_base >= 0),
    resale_base integer not null default 10000 check (resale_base >= 0),
    reinspection integer not null default 2000 check (reinspection >= 0),
    group_base integer not null default 6666 check (group_base >= 0),
    group_reinspection integer not null default 2000 check (group_reinspection >= 0),
    base_ping integer not null default 20 check (base_ping >= 1),
    per_ping_surcharge integer not null default 200 check (per_ping_surcharge >= 0),
    line_friend_discount integer not null default 666 check (line_friend_discount >= 0),
    updated_at timestamp with time zone not null default now()
);

insert into public.pricing_settings (id) values (true);

grant select on public.pricing_settings to anon, authenticated;
grant update on public.pricing_settings to authenticated;
grant all on public.pricing_settings to service_role;

alter table public.pricing_settings enable row level security;

create policy "Public can view pricing settings"
    on public.pricing_settings
    for select
    to anon, authenticated
    using (true);

create policy "Admins can update pricing settings"
    on public.pricing_settings
    for update
    to authenticated
    using (public.has_role(auth.uid(), 'admin'))
    with check (public.has_role(auth.uid(), 'admin'));

create trigger update_pricing_settings_updated_at
    before update on public.pricing_settings
    for each row execute function public.update_updated_at_column();

alter table public.booking_requests
    add column reinspection_amount integer;

-- 既有訂單補上當時的複驗金額（目前價格 $2,000；套用時正式庫沒有團報訂單）
update public.booking_requests
set reinspection_amount = case when needs_reinspection then 2000 else 0 end
where reinspection_amount is null;

create or replace function public.enforce_public_booking_rules()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
    v_role text := auth.role();
    s public.pricing_settings%rowtype;
    v_base integer;
    v_ping integer;
    v_original integer;
    v_reins integer;
    v_slot_id uuid;
    v_slot_default integer;
    v_max integer;
    v_count integer;
begin
    -- 只約束訪客與一般（非管理員）登入者
    -- v_role 為 null（直接連資料庫的維運操作）時 coalesce 成 false，同樣直接放行
    if not coalesce(
        v_role = 'anon'
        or (v_role = 'authenticated' and not coalesce(public.has_role(auth.uid(), 'admin'), false)),
        false
    ) then
        return new;
    end if;

    select * into s from public.pricing_settings limit 1;
    if not found then
        raise exception '價格設定遺失，請聯繫客服';
    end if;

    -- 價格：忽略客戶端送來的數字，依 pricing_settings 自行計算
    if new.group_project_id is not null then
        if new.property_type <> 'newbuild' then
            raise exception '團報僅適用新成屋';
        end if;
        v_base := s.group_base;
        v_reins := s.group_reinspection;
    elsif new.property_type = 'newbuild' then
        v_base := s.newbuild_base;
        v_reins := s.reinspection;
    elsif new.property_type = 'resale' then
        v_base := s.resale_base;
        v_reins := s.reinspection;
    else
        raise exception '房屋類型不正確';
    end if;

    v_ping := coalesce(new.ping, s.base_ping);
    if v_ping < 1 or v_ping > 500 then
        raise exception '房屋坪數不正確';
    end if;

    new.reinspection_amount := case when new.needs_reinspection then v_reins else 0 end;
    v_original := v_base
        + new.reinspection_amount
        + greatest(0, v_ping - s.base_ping) * s.per_ping_surcharge;

    new.ping := v_ping;
    new.original_price := v_original;
    -- 一般預約：discounted_price 是「綁定 LINE 後」的價格，送出時先以原價計（price = 原價），
    -- 綁定 LINE（bind-line-booking）成功才改成 discounted_price。
    -- 團報：不與 LINE 折扣並用，先以原價計，成團折扣由 booking_group_pricing 處理。
    new.discounted_price := case
        when new.group_project_id is null then greatest(0, v_original - s.line_friend_discount)
        else v_original
    end;
    new.price := v_original;

    -- 日期／時段
    if exists (
        select 1 from public.booking_availability
        where date = new.preferred_date and is_blocked
    ) then
        raise exception '所選日期目前不開放預約，請選擇其他日期';
    end if;

    if new.time_slot is null then
        raise exception '請選擇預約時段';
    end if;

    select id, default_max_slots into v_slot_id, v_slot_default
    from public.time_slots
    where value = new.time_slot and is_active;
    if not found then
        raise exception '所選時段不存在或已停用';
    end if;

    -- 同一日期＋時段的並行送出排隊，避免同時搶最後一個名額而超收
    perform pg_advisory_xact_lock(hashtext(new.preferred_date::text || '|' || new.time_slot));

    select coalesce(
        (select max_slots from public.time_slot_availability
         where date = new.preferred_date and time_slot_id = v_slot_id),
        v_slot_default
    ) into v_max;

    select count(*) into v_count
    from public.booking_requests
    where preferred_date = new.preferred_date
      and time_slot = new.time_slot
      and status in ('pending', 'confirmed');

    if v_count >= v_max then
        raise exception '所選時段已額滿，請選擇其他時段';
    end if;

    -- 頻率限制
    if new.phone is not null and (
        select count(*) from public.booking_requests
        where phone = new.phone and created_at > now() - interval '1 hour'
    ) >= 5 then
        raise exception '此電話號碼短時間內預約次數過多，請稍後再試或聯繫客服';
    end if;

    if (
        select count(*) from public.booking_requests
        where source = 'web' and created_at > now() - interval '10 minutes'
    ) >= 60 then
        raise exception '目前預約人數較多，請稍後再試';
    end if;

    return new;
end;
$$;

create or replace function public.recalc_group_pricing(p_group_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_min integer;
    v_rate numeric;
    v_count integer;
    v_factor numeric;
    v_default_reins integer;
begin
    if p_group_id is null then
        return;
    end if;

    select min_units, discount_rate into v_min, v_rate
    from public.group_projects where id = p_group_id;
    if not found then
        return;
    end if;

    select group_reinspection into v_default_reins from public.pricing_settings limit 1;

    select count(*) into v_count
    from public.booking_requests
    where group_project_id = p_group_id and status <> 'cancelled';

    v_factor := case when v_count >= v_min then v_rate else 1 end;

    -- 複驗固定不打折：只有（原價 − 複驗）乘以折數。複驗金額用訂單送出當時記下的 reinspection_amount
    update public.booking_requests b
    set discounted_price = t.p, price = t.p
    from (
        select id,
               round((original_price - r) * v_factor) + r as p
        from (
            select id, original_price,
                   case when needs_reinspection
                        then coalesce(reinspection_amount, v_default_reins, 0)
                        else 0 end as r
            from public.booking_requests
            where group_project_id = p_group_id
              and status <> 'cancelled'
              and original_price is not null
        ) x
    ) t
    where b.id = t.id
      and (b.discounted_price is distinct from t.p or b.price is distinct from t.p);
end;
$$;

revoke all on function public.recalc_group_pricing(uuid) from public, anon, authenticated;
