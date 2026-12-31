import { test, expect } from "@playwright/test";
import { SITE_CLOSED } from "../src/config/site";

test.skip(SITE_CLOSED, "官網已結束服務，沒有價格與預約表單");

// 價格顯示（只讀 pricing_settings，不送出表單）：
// 一般預約送出時以原價計，加入官方 LINE 綁定後才折抵，畫面要同時顯示原價與 LINE 好友價。
test("預約表單顯示原價與 LINE 好友價", async ({ page }) => {
  await page.goto("/booking");
  await page.getByRole("button", { name: /新成屋/ }).first().click();
  await expect(page.getByText(/LINE 好友價 \$NT 6,000/)).toBeVisible();
  await expect(page.getByText(/未加入官方 LINE 以原價 \$NT 6,666 計/)).toBeVisible();
  await expect(page.getByText(/現折 \$NT 666/)).toBeVisible();
});

test("首頁方案價格讀取價格設定", async ({ page }) => {
  await page.goto("/");
  await expect(page.getByText("$ 6,666").first()).toBeVisible();
  await expect(page.getByText(/每超過一坪 \$200/).first()).toBeVisible();
});
