import { useEffect, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { supabase } from "@/integrations/supabase/client";
import { PRICING_KEYS, usePricingSettings, type PricingSettings } from "@/hooks/usePricingSettings";

const FIELDS: { key: keyof PricingSettings; label: string; hint?: string }[] = [
  { key: "newbuild_base", label: "新成屋初驗基本費" },
  { key: "resale_base", label: "中古屋基本費" },
  { key: "reinspection", label: "複驗加購" },
  { key: "group_base", label: "團報基本費" },
  { key: "group_reinspection", label: "團報複驗（不打折）" },
  { key: "base_ping", label: "基本坪數（坪）", hint: "超過才加價" },
  { key: "per_ping_surcharge", label: "超出每坪加價" },
  { key: "line_friend_discount", label: "LINE 好友折抵", hint: "綁定 LINE 後才折，團報不適用" },
];

const toForm = (s: PricingSettings) =>
  Object.fromEntries(PRICING_KEYS.map((k) => [k, String(s[k])])) as Record<keyof PricingSettings, string>;

/** 價格設定：官網首頁價格、預約表單估價、資料庫送出時的計價、LINE 綁定折抵都讀這裡 */
const PricingSettingsCard = () => {
  const settings = usePricingSettings();
  const queryClient = useQueryClient();
  const [form, setForm] = useState(() => toForm(settings));
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    setForm(toForm(settings));
  }, [settings]);

  const dirty = PRICING_KEYS.some((k) => form[k] !== String(settings[k]));

  const handleSave = async () => {
    const values = {} as PricingSettings;
    for (const { key, label } of FIELDS) {
      const n = Number(form[key]);
      if (!Number.isInteger(n) || n < 0 || (key === "base_ping" && n < 1)) {
        toast.error(`「${label}」請輸入${key === "base_ping" ? "至少 1 的" : " 0 以上的"}整數`);
        return;
      }
      values[key] = n;
    }
    if (!window.confirm("確定要更新價格嗎？只影響之後新增的預約，既有訂單金額不變。")) return;
    setSaving(true);
    const { error } = await supabase.from("pricing_settings").update(values).eq("id", true);
    setSaving(false);
    if (error) {
      toast.error(`儲存失敗：${error.message}`);
      return;
    }
    await queryClient.invalidateQueries({ queryKey: ["pricing-settings"] });
    toast.success("價格已更新");
  };

  return (
    <Card className="p-6 border border-border shadow-soft">
      <h2 className="text-lg font-light">價格設定</h2>
      <p className="mt-1 text-xs text-muted-foreground">
        官網首頁的方案價格、預約表單的估價、送出預約時資料庫的計價都以這裡為準。只影響之後新增的預約，既有訂單金額不變。
        （首頁方案卡上的劃線「原價」與文章、FAQ 裡的文字不會跟著變。）
      </p>
      <div className="mt-4 grid grid-cols-1 sm:grid-cols-2 gap-4">
        {FIELDS.map(({ key, label, hint }) => (
          <div key={key} className="space-y-1.5">
            <Label htmlFor={`price-${key}`}>
              {label}
              {hint && <span className="ml-1.5 text-[11px] font-normal text-muted-foreground">{hint}</span>}
            </Label>
            <Input
              id={`price-${key}`}
              type="number"
              min={key === "base_ping" ? 1 : 0}
              step={1}
              value={form[key]}
              onChange={(e) => setForm((f) => ({ ...f, [key]: e.target.value }))}
            />
          </div>
        ))}
      </div>
      <div className="mt-4 flex justify-end">
        <Button onClick={handleSave} disabled={saving || !dirty}>
          {saving ? "儲存中…" : "儲存價格"}
        </Button>
      </div>
    </Card>
  );
};

export default PricingSettingsCard;
