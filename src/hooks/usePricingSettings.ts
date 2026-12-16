import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";

/** 驗屋價格設定（資料表 pricing_settings，後台「價格設定」可調整）。
 *  資料庫送出預約時也是讀同一張表重新計價，前端這份只用來顯示。 */
export type PricingSettings = {
  newbuild_base: number;
  resale_base: number;
  reinspection: number;
  group_base: number;
  group_reinspection: number;
  base_ping: number;
  per_ping_surcharge: number;
  line_friend_discount: number;
};

// 讀不到資料庫時的備用值（2026-11 調價後的價格）
export const PRICING_FALLBACK: PricingSettings = {
  newbuild_base: 6666,
  resale_base: 10000,
  reinspection: 2000,
  group_base: 6666,
  group_reinspection: 2000,
  base_ping: 20,
  per_ping_surcharge: 200,
  line_friend_discount: 666,
};

export const PRICING_KEYS = Object.keys(PRICING_FALLBACK) as (keyof PricingSettings)[];

const CACHE_KEY = "pricing-settings-cache";

const isValid = (v: unknown): v is PricingSettings =>
  !!v && typeof v === "object" && PRICING_KEYS.every((k) => Number.isInteger((v as Record<string, unknown>)[k]));

// 用上次讀到的值當初始值，避免價格改過後、每次載入先閃一下舊數字
const readCache = (): PricingSettings => {
  try {
    const v = JSON.parse(localStorage.getItem(CACHE_KEY) || "null");
    if (isValid(v)) return v;
  } catch {
    // 讀不到就用預設
  }
  return PRICING_FALLBACK;
};

export function usePricingSettings(): PricingSettings {
  const { data } = useQuery({
    queryKey: ["pricing-settings"],
    queryFn: async (): Promise<PricingSettings> => {
      const { data, error } = await supabase
        .from("pricing_settings")
        .select(PRICING_KEYS.join(", "))
        .maybeSingle();
      if (error || !data) throw error ?? new Error("pricing_settings missing");
      const v = data as unknown as PricingSettings;
      try {
        localStorage.setItem(CACHE_KEY, JSON.stringify(v));
      } catch {
        // 忽略
      }
      return v;
    },
    initialData: readCache,
    initialDataUpdatedAt: 0, // 視為過期，載入後立刻重新讀取
    staleTime: 5 * 60 * 1000,
    retry: 1,
  });
  return data ?? PRICING_FALLBACK;
}

export const formatNTD = (n: number) => `$${n.toLocaleString("en-US")}`;
