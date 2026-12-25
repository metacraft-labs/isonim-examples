// The task app's stories in the examples editor: each is the ViewModel over
// the stand-in services with the story's parameters and connection, mounted
// live in the preview, so every control works there as in the product.
import { expect, type FrameLocator, type Page, test } from "@playwright/test";

async function openStory(
  page: Page,
  section: string,
  group: string,
  story: string,
  frameSelector: string,
): Promise<FrameLocator> {
  await page.setViewportSize({ width: 1440, height: 900 });
  await page.goto("/");
  await expect(page.locator(".editor-sidebar")).toBeVisible();
  const sectionToggle = page
    .locator(`[aria-label="Toggle ${section} section"]`)
    .first();
  if ((await sectionToggle.getAttribute("aria-expanded")) !== "true") {
    await sectionToggle.click();
  }
  const toggle = page.locator(`[aria-label="Toggle ${group} stories"]`).first();
  if ((await toggle.getAttribute("aria-expanded")) !== "true") {
    await toggle.click();
  }
  await page
    .locator(`[aria-label="Select story ${group} / ${story}"]`)
    .first()
    .click();
  const frame = page.frameLocator(frameSelector);
  await expect(frame.locator("[data-editor-state]")).toHaveAttribute(
    "data-editor-state",
    story,
  );
  return frame;
}

const pageFrame = 'iframe[data-page-project-frame="true"]';
const componentFrame = 'iframe[data-component-project-frame="true"]';

function openPage(page: Page, story: string): Promise<FrameLocator> {
  return openStory(page, "Pages", "Task App / Pages", story, pageFrame);
}

test("inbox: add, toggle, remove and filter over the stand-in", async ({
  page,
}) => {
  const app = await openPage(page, "Inbox");
  await expect(app.locator("[data-editor-state]")).toHaveAttribute(
    "data-network-profile",
    "instant",
  );
  const rows = app.locator("li[data-task-id]");
  const summary = app.locator(".task-summary");
  await expect(rows).toHaveCount(3);
  await expect(summary).toHaveText("3 of 3 remaining");

  const input = app.locator('.task-input input[type="text"]');
  await input.fill("Water the plants");
  await app.getByRole("button", { name: "Add Task" }).click();
  await expect(rows).toHaveCount(4);
  await expect(rows.nth(3)).toContainText("Water the plants");
  await expect(input).toHaveValue("");

  // Toggle the first task, then remove the second: the stand-in keeps
  // both, so the list read again after each write shows them.
  await rows.nth(0).locator("button").first().click();
  await expect(summary).toHaveText("3 of 4 remaining");
  await rows.nth(1).locator("button").last().click();
  await expect(rows).toHaveCount(3);
  await expect(summary).toHaveText("2 of 3 remaining");

  await app.locator('[data-filter="active"]').click();
  await expect(app.locator('[data-filter="active"]')).toHaveAttribute(
    "aria-pressed",
    "true",
  );
  await expect(rows).toHaveCount(2);
});

test("slow 3G: loading rows first, then the inbox", async ({ page }) => {
  const app = await openPage(page, "Inbox (slow 3G)");
  await expect(app.locator("[data-editor-state]")).toHaveAttribute(
    "data-network-profile",
    "slow-3g",
  );
  // About two seconds of latency: loading rows show first, never the
  // empty-state row, since the list has not been reported empty.
  const loadingRows = app.locator('[data-testid="task-list-loading"]');
  await expect(loadingRows).toBeVisible();
  await expect(app.locator(".task-list-area")).not.toContainText(
    "(no tasks yet)",
  );
  await expect(app.locator("li[data-task-id]")).toHaveCount(0);
  await expect(app.locator("li[data-task-id]")).toHaveCount(3, {
    timeout: 15_000,
  });
  await expect(loadingRows).toHaveCount(0);
  await expect(app.locator(".task-list-area")).not.toContainText(
    "(no tasks yet)",
  );
  await expect(app.locator(".task-summary")).toHaveText("3 of 3 remaining");
});

test("load fails: the error with Retry, which asks again", async ({ page }) => {
  const app = await openPage(page, "Load fails (4G)");
  const error = app.locator('[data-testid="load-error"]');
  await expect(error).toBeVisible();
  await expect(error).toContainText("unavailable");
  await expect(app.locator("li[data-task-id]")).toHaveCount(0);
  await expect(app.locator('[data-testid="task-list-loading"]')).toHaveCount(0);
  await expect(app.locator(".task-list-area")).not.toContainText(
    "(no tasks yet)",
  );
  // The stand-in still fails: after Retry the error is shown again.
  await app.locator('[data-testid="retry"]').click();
  await expect(error).toBeVisible();
  await expect(error).toContainText("unavailable");
});

test("save fails: the failure in a line that can be dismissed", async ({
  page,
}) => {
  const app = await openPage(page, "Save fails (4G)");
  const rows = app.locator("li[data-task-id]");
  await expect(rows).toHaveCount(3);
  const line = app.locator('[data-testid="write-error"]');
  await expect(line).toBeHidden();
  await app.locator('.task-input input[type="text"]').fill("Never saved");
  await app.getByRole("button", { name: "Add Task" }).click();
  await expect(line).toBeVisible();
  await expect(line).toContainText("unavailable");
  // The list and the draft stay as they were.
  await expect(rows).toHaveCount(3);
  await expect(app.locator('.task-input input[type="text"]')).toHaveValue(
    "Never saved",
  );
  await app.locator('[data-testid="dismiss-write-error"]').click();
  await expect(line).toBeHidden();
});

test("a component story mounts that one component", async ({ page }) => {
  const list = await openStory(
    page,
    "Components",
    "Task App / TaskList",
    "Two Active",
    componentFrame,
  );
  const rows = list.locator("li[data-task-id]");
  await expect(rows).toHaveCount(2);
  await expect(rows.nth(0)).toContainText("Pick up groceries");
  await expect(list.locator(".task-input")).toHaveCount(0);
  // Its controls work too: toggling marks the row done.
  await rows.nth(0).locator("button").first().click();
  await expect(rows.nth(0).locator("button").first()).toHaveText("✓");
});
