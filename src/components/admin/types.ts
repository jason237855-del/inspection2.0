export type BookingRequest = {
  id: string;
  preferred_date: string;
  time_slot?: string | null;
  inspection_type: string;
  property_type: string;
  region: string;
  project_name: string | null;
  project_region?: string | null;
  house_type?: string | null;
  floor_unit?: string | null;
  group_project_id?: string | null;
  ping?: number | null;
  original_price?: number | null;
  discounted_price?: number | null;
  price?: number | null;
  needs_reinspection?: boolean;
  name: string | null;
  phone: string | null;
  email: string | null;
  address: string | null;
  notes: string | null;
  status: string;
  source: string;
  created_at: string;
  line_user_id?: string | null;
  // 內部 LINE 群組通知：官網預約若一直是 null，代表通知還沒送出（排程每 5 分鐘自動補發）
  admin_notified_at?: string | null;
  admin_notify_attempts?: number | null;
  admin_notify_last_error?: string | null;
  // 同步到驗屋 App（Pro）的結果：失敗原因或「案件已開始驗屋／已取消，未同步修改」等註記
  pro_synced_at?: string | null;
  pro_sync_last_error?: string | null;
  line_display_name?: string | null;
};

export type GroupProject = {
  id: string;
  name: string;
  region: string;
  slug: string;
  cover_image_url: string | null;
  status: "pending" | "active" | "closed";
  min_units: number;
  discount_rate: number;
  proposer_name: string | null;
  proposer_phone: string | null;
  sort_order: number;
  created_at: string;
};

export type Availability = {
  date: string;
  max_slots: number;
  is_blocked: boolean;
  reason: string | null;
};

export type TimeSlot = {
  id: string;
  value: string;
  label: string;
  default_max_slots: number;
  is_active: boolean;
  sort_order: number;
};

export const statusLabels: Record<string, string> = {
  pending: "待確認",
  confirmed: "已確認",
  completed: "已完成",
  cancelled: "已取消",
};

export const statusColors: Record<string, string> = {
  pending: "bg-primary/10 text-primary border-primary/20",
  confirmed: "bg-secondary/10 text-secondary border-secondary/20",
  completed: "bg-emerald-500/10 text-emerald-600 border-emerald-500/20",
  cancelled: "bg-destructive/10 text-destructive border-destructive/20",
};

export const statusOptions = [
  { value: "pending", label: "待確認" },
  { value: "confirmed", label: "已確認" },
  { value: "completed", label: "已完成" },
  { value: "cancelled", label: "已取消" },
];

export const inspectionLabels: Record<string, string> = {
  newfirst: "新成屋初驗",
  newfirst_recheck: "新成屋初驗 + 複驗方案",
  newrecheck: "新成屋複驗",
  resale: "中古屋驗屋",
  // Admin-only custom plan; not offered on the public booking form.
  newcustom: "新成屋客製方案",
};

export const inspectionOptions = [
  { value: "newfirst", label: "新成屋初驗" },
  { value: "newfirst_recheck", label: "新成屋初驗 + 複驗方案" },
  { value: "newrecheck", label: "新成屋複驗" },
  { value: "resale", label: "中古屋驗屋" },
  { value: "newcustom", label: "新成屋客製方案" },
];

export const propertyLabels: Record<string, string> = {
  townhouse: "透天",
  apartment: "華夏",
};

export const propertyOptions = [
  { value: "townhouse", label: "透天" },
  { value: "apartment", label: "華夏" },
];

export const regionLabels: Record<string, string> = {
  taipei: "台北",
  newtaipei: "新北",
  taoyuan: "桃園",
  hsinchu: "新竹",
  keelung: "基隆",
  yilan: "宜蘭",
};

export const regionOptions = [
  { value: "taipei", label: "台北" },
  { value: "newtaipei", label: "新北" },
  { value: "taoyuan", label: "桃園" },
  { value: "hsinchu", label: "新竹" },
  { value: "keelung", label: "基隆" },
  { value: "yilan", label: "宜蘭" },
];

// Legacy display fallback for bookings created before time slots became
// admin-managed (see time_slots table) — historical values only, not offered
// as options anywhere.
export const legacyTimeSlotLabels: Record<string, string> = {
  morning: "上午 09:00–12:00",
  afternoon: "下午 13:00–17:00",
  evening: "傍晚 17:00–19:00",
};
