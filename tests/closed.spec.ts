import { test, expect } from "@playwright/test";
import { SITE_CLOSED } from "../src/config/site";

test.skip(!SITE_CLOSED, "官網營運中，不顯示結束公告");

// 結束服務後，任何公開網址都只能看到公告，不能再進到預約表單（只讀，不送出表單）。
for (const path of ["/", "/booking", "/group", "/group/any-project", "/faq", "/journal", "/area/taipei", "/contact", "/no-such-page"]) {
  test(`${path} 顯示結束公告且沒有表單`, async ({ page }) => {
    await page.goto(path);
    await expect(page.getByRole("heading", { level: 1 })).toContainText("服務已結束");
    await expect(page.locator("form, input")).toHaveCount(0);
    await expect(page.getByRole("link", { name: "聯絡官方 LINE" })).toHaveAttribute("href", /lin\.ee/);
    await expect(page).toHaveTitle("診斷室驗屋｜服務已結束");
  });
}

test("後台登入頁仍可使用", async ({ page }) => {
  await page.goto("/auth");
  await expect(page.locator('input[type="password"]').first()).toBeVisible();
});

test("隱私權頁保留，且沒有預約入口", async ({ page }) => {
  await page.goto("/privacy");
  await expect(page.locator("h1").first()).toBeVisible();
  await expect(page.locator('a[href="/booking"], button:has-text("預約")')).toHaveCount(0);
});
