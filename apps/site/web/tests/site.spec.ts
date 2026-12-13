import { expect, test, type Page } from "@playwright/test";

// Google Fonts is a third-party stylesheet (same as the Angular site). If it
// can't be reached (offline, proxy), that is not a site error.
const THIRD_PARTY = /fonts\.(googleapis|gstatic)\.com/;

function trackErrors(page: Page) {
  const errors: string[] = [];
  page.on("console", (msg) => {
    if (msg.type() !== "error") return;
    const url = msg.location()?.url ?? "";
    if (THIRD_PARTY.test(url) || THIRD_PARTY.test(msg.text())) return;
    errors.push(msg.text());
  });
  page.on("pageerror", (err) => errors.push(String(err)));
  page.on("requestfailed", (req) => {
    if (!THIRD_PARTY.test(req.url())) errors.push(`request failed: ${req.url()}`);
  });
  page.on("response", (res) => {
    if (res.status() >= 400 && !THIRD_PARTY.test(res.url())) errors.push(`${res.status()} ${res.url()}`);
  });
  return errors;
}

async function expectAllImagesLoaded(page: Page) {
  const imgs = page.locator("img");
  const count = await imgs.count();
  expect(count).toBeGreaterThan(0);
  for (let i = 0; i < count; i++) {
    const img = imgs.nth(i);
    await img.scrollIntoViewIfNeeded();
    await expect
      .poll(() => img.evaluate((el: HTMLImageElement) => el.complete && el.naturalWidth > 0), {
        message: `image ${await img.getAttribute("src")} should load`,
      })
      .toBe(true);
  }
}

test.describe("home page /", () => {
  test("shows name, title, contact and social links", async ({ page }) => {
    const errors = trackErrors(page);
    await page.goto("/");

    await expect(page).toHaveTitle("Matt A Green");
    await expect(page.locator("h1.content-name")).toHaveText("Matt Green");
    await expect(page.locator("#content-title")).toHaveText("Software Developer");

    const email = page.locator("a.content-email");
    await expect(email).toHaveText("verde.mateo.a@gmail.com");
    await expect(email).toHaveAttribute("href", /^mailto:/);

    await expect(page.locator('a[href="https://github.com/TYMG"] img')).toBeVisible();
    await expect(page.locator('a[href="https://www.linkedin.com/in/mattalangreen/"] img')).toBeVisible();
    await expect(page.locator("#main-footer")).toContainText("Powered by Amazon Web Services.");

    await expectAllImagesLoaded(page);
    await page.waitForLoadState("networkidle");
    expect(errors).toEqual([]);
  });

  test("favicon is served", async ({ request }) => {
    const res = await request.get("/favicon.ico");
    expect(res.ok()).toBe(true);
  });

  test("footer link navigates to /how-it-works client-side", async ({ page }) => {
    await page.goto("/");
    await page.getByRole("link", { name: "Curious? Click Me! See How!" }).click();
    await expect(page).toHaveURL(/\/how-it-works$/);
    await expect(page.getByRole("heading", { level: 1, name: "How It Works" })).toBeVisible();
  });
});

test.describe("how it works /how-it-works", () => {
  test("deep link renders the full page with images and code blocks", async ({ page }) => {
    const errors = trackErrors(page);
    await page.goto("/how-it-works");

    await expect(page.getByRole("heading", { level: 1, name: "How It Works" })).toBeVisible();
    await expect(page.getByRole("heading", { name: "Update: October 2020" })).toBeVisible();

    // Escaped braces / quotes in the code blocks render as literal characters.
    const code = page.locator("pre code");
    await expect(code.first()).toContainText('"Version": "2012-10-17"');
    await expect(page.locator("pre code", { hasText: "--directory {name of directory}" })).toHaveCount(1);
    await expect(page.locator("pre code", { hasText: "ng build --${BUILD_ENV}" })).toHaveCount(1);
    await expect(page.locator("pre code", { hasText: "code-{name of code pipeline project}-cb-service-role" })).toHaveCount(1);

    await expect(page.locator('a[href="mailto:verde.mateo.a@gmail.com"]')).toHaveText("email");

    await expectAllImagesLoaded(page);
    await page.waitForLoadState("networkidle");
    expect(errors).toEqual([]);
  });

  test("Back link returns to /", async ({ page }) => {
    await page.goto("/how-it-works");
    await page.getByRole("link", { name: "Back", exact: true }).click();
    await expect(page).toHaveURL(/\/$/);
    await expect(page.locator("h1.content-name")).toHaveText("Matt Green");
  });
});

test("static assets keep their legacy URLs (including the resume PDF)", async ({ request }) => {
  for (const path of [
    "/assets/Matt%20A%20Green%20-%20Resume%20-%202020.pdf",
    "/assets/css/cyborg-bootstrap.min.css",
    "/assets/images/profile/Waterfall__16-9__desktop.jpg",
  ]) {
    const res = await request.get(path);
    expect(res.status(), path).toBe(200);
  }
});
