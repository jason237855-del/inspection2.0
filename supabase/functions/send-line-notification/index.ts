import { corsHeaders } from "npm:@supabase/supabase-js@2/cors";
import { createClient, type SupabaseClient } from "npm:@supabase/supabase-js@2";
import { z } from "npm:zod@3.23.8";
import { buildAdminMessage, type NotificationBooking } from "../_shared/booking-notification.ts";

const ADMIN_URL = "https://inspection20.vercel.app/admin";
const LINE_PUSH_ENDPOINT = "https://api.line.me/v2/bot/message/push";

// 公開模式（前端送出預約後呼叫）：只接受「最近才建立」的訂單，且每筆訂單只通知一次，
// 避免有人拿這個公開端點重複轟炸內部群組、消耗 LINE 訊息額度。
const MAX_BOOKING_AGE_MS = 10 * 60 * 1000;

// 補發模式（pg_cron 每 5 分鐘呼叫，帶 x-cron-secret）：補發官網送出超過 2 分鐘仍未通知的訂單。
// 條件要跟 migration 20261217110000_admin_notify_retry.sql 裡排程的 where exists 一致。
const RETRY_MIN_AGE_MS = 2 * 60 * 1000;
const RETRY_MAX_AGE_MS = 3 * 24 * 60 * 60 * 1000;
const RETRY_MAX_ATTEMPTS = 10;
const RETRY_BATCH = 20;

const PublicBodySchema = z.object({
  booking_id: z.string().uuid(),
});

type NotifyResult = "sent" | "already_sent" | "failed";

type PendingBooking = NotificationBooking & {
  id: string;
  admin_notify_attempts?: number | null;
  admin_notify_last_error?: string | null;
};

async function pushMessage(token: string, to: string, messages: unknown[]) {
  const res = await fetch(LINE_PUSH_ENDPOINT, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${token}`,
    },
    body: JSON.stringify({ to, messages }),
  });
  if (!res.ok) {
    const text = await res.text();
    throw new Error(`LINE push failed (${res.status}): ${text.slice(0, 300)}`);
  }
}

function safeEqual(a: string, b: string) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

// 原子式「認領」：只有第一個把 admin_notified_at 從 null 改成現在時間的請求可以發送；
// 發送失敗就放回未通知狀態並記錄錯誤，讓補發排程之後再試。
async function notifyBooking(
  supabase: SupabaseClient,
  booking: PendingBooking,
  token: string,
  adminTarget: string,
): Promise<NotifyResult> {
  const { data: claimed, error: claimError } = await supabase
    .from("booking_requests")
    .update({
      admin_notified_at: new Date().toISOString(),
      admin_notify_attempts: (booking.admin_notify_attempts ?? 0) + 1,
    })
    .eq("id", booking.id)
    .is("admin_notified_at", null)
    .select("id");
  if (claimError) throw claimError;
  if (!claimed || claimed.length === 0) return "already_sent";

  let groupName: string | null = null;
  if (booking.group_project_id) {
    const { data: group } = await supabase
      .from("group_projects")
      .select("name")
      .eq("id", booking.group_project_id)
      .maybeSingle();
    groupName = group?.name ?? null;
  }

  try {
    await pushMessage(token, adminTarget, [
      buildAdminMessage(booking, groupName, ADMIN_URL),
    ]);
  } catch (e) {
    console.error("admin group push error", booking.id, e);
    await supabase
      .from("booking_requests")
      .update({ admin_notified_at: null, admin_notify_last_error: String(e).slice(0, 500) })
      .eq("id", booking.id);
    return "failed";
  }

  if (booking.admin_notify_last_error) {
    await supabase.from("booking_requests").update({ admin_notify_last_error: null }).eq("id", booking.id);
  }
  return "sent";
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  const json = (data: unknown, status = 200) =>
    new Response(JSON.stringify(data), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  try {
    const token = Deno.env.get("LINE_CHANNEL_ACCESS_TOKEN");
    // 管理員團隊群組 ID（優先），相容舊版單一管理員 User ID
    const adminTarget = Deno.env.get("LINE_ADMIN_GROUP_ID") || Deno.env.get("ADMIN_LINE_USER_ID");
    // 設定缺漏要回錯誤（不是 200），前端與補發排程才會知道通知沒有送出
    if (!token || !adminTarget) {
      console.error("send-line-notification 設定不完整：", { hasToken: !!token, hasAdminTarget: !!adminTarget });
      return json({ error: "not_configured" }, 500);
    }

    const supabase = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    );

    // ── 補發模式（只有帶正確 x-cron-secret 的排程能用）──
    const cronSecret = Deno.env.get("NOTIFY_CRON_SECRET");
    const providedSecret = req.headers.get("x-cron-secret");
    if (providedSecret !== null) {
      if (!cronSecret || !safeEqual(providedSecret, cronSecret)) {
        return json({ error: "unauthorized" }, 401);
      }
      const cronBody = await req.json().catch(() => null);

      // 預約送到 Pro（新增或修改）連續失敗 3 次：由 check_pro_sync() 呼叫，通知管理員群組手動處理
      if (cronBody?.mode === "pro_sync_alert") {
        const ids = z.array(z.string().uuid()).min(1).max(50).safeParse(cronBody.booking_ids);
        if (!ids.success) return json({ error: "invalid_request" }, 400);
        const { data: rows, error: alertReadError } = await supabase
          .from("booking_requests")
          .select("id, name, preferred_date, time_slot, project_name, floor_unit, pro_sync_attempts, pro_sync_last_error")
          .in("id", ids.data);
        if (alertReadError) throw alertReadError;
        const lines = (rows ?? []).map(
          (r) =>
            `・#${String(r.id).slice(0, 8).toUpperCase()} ${r.name || "未提供姓名"}｜${r.preferred_date} ${r.time_slot || ""}｜${
              [r.project_name, r.floor_unit].filter(Boolean).join(" ") || "未提供建案"
            }\n\u3000已試 ${r.pro_sync_attempts} 次：${r.pro_sync_last_error || "未知錯誤"}`,
        );
        const text = `⚠️ 有 ${lines.length} 筆預約同步到驗屋 App 失敗（新增或修改，系統會繼續重試）\n\n${lines.join("\n")}\n\n若一直失敗，請到驗屋 App 手動建立或修改案件，或檢查 App 的 booking-intake 函式。\n${ADMIN_URL}`;
        try {
          await pushMessage(token, adminTarget, [{ type: "text", text: text.slice(0, 4900) }]);
        } catch (e) {
          console.error("pro sync alert push error", e);
          return json({ success: false }, 502);
        }
        return json({ success: true, alerted: lines.length });
      }

      const now = Date.now();
      const { data: pending, error: listError } = await supabase
        .from("booking_requests")
        .select("*")
        .eq("source", "web")
        .is("admin_notified_at", null)
        .neq("status", "cancelled")
        .lt("admin_notify_attempts", RETRY_MAX_ATTEMPTS)
        .lt("created_at", new Date(now - RETRY_MIN_AGE_MS).toISOString())
        .gt("created_at", new Date(now - RETRY_MAX_AGE_MS).toISOString())
        .order("created_at", { ascending: true })
        .limit(RETRY_BATCH);
      if (listError) throw listError;

      const results: Record<string, NotifyResult> = {};
      for (const booking of pending ?? []) {
        results[booking.id] = await notifyBooking(supabase, booking, token, adminTarget);
      }
      const failed = Object.values(results).filter((r) => r === "failed").length;
      return json({ success: failed === 0, retried: Object.keys(results).length, failed }, failed ? 502 : 200);
    }

    // ── 公開模式（前端送出預約後呼叫）──
    const parsed = PublicBodySchema.safeParse(await req.json().catch(() => null));
    if (!parsed.success) return json({ error: "invalid_request" }, 400);
    const { booking_id } = parsed.data;

    const { data: booking, error: readError } = await supabase
      .from("booking_requests")
      .select("*")
      .eq("id", booking_id)
      .maybeSingle();
    if (readError) throw readError;
    if (!booking) return json({ error: "booking_not_found" }, 404);

    if (Date.now() - new Date(booking.created_at).getTime() > MAX_BOOKING_AGE_MS) {
      return json({ error: "booking_too_old" }, 400);
    }

    const result = await notifyBooking(supabase, booking, token, adminTarget);
    if (result === "failed") {
      // 回 502 讓呼叫端知道沒送出；補發排程會在幾分鐘內再試
      return json({ success: false, results: { admin: "failed" } }, 502);
    }
    return json({ success: true, results: { admin: result } });
  } catch (e) {
    console.error("send-line-notification error", e);
    return json({ error: "internal_error" }, 500);
  }
});
