// The editor-chrome showcase's stories in the examples editor: each is the
// showcase's View over the ViewModel of the story's editor state (an icon
// set, a chat count, the active chat, the status dots), mounted live in the
// preview rather than copied into the document as HTML.
import { expect, type FrameLocator, type Page, test } from "@playwright/test";

const group = "Editor Chrome / Icons";
const componentFrame = 'iframe[data-component-project-frame="true"]';

async function openStory(page: Page, story: string): Promise<FrameLocator> {
  await page.setViewportSize({ width: 1440, height: 900 });
  await page.goto("/");
  await expect(page.locator(".editor-sidebar")).toBeVisible();
  const sectionToggle = page
    .locator('[aria-label="Toggle Components section"]')
    .first();
  if ((await sectionToggle.getAttribute("aria-expanded")) !== "true") {
    await sectionToggle.click();
  }
  const toggle = page.locator(`[aria-label="Toggle ${group} stories"]`).first();
  if ((await toggle.getAttribute("aria-expanded")) !== "true") {
    await toggle.click();
  }
  await selectStory(page, story);
  return page.frameLocator(componentFrame);
}

async function selectStory(page: Page, story: string) {
  await page
    .locator(`[aria-label="Select story ${group} / ${story}"]`)
    .first()
    .click();
  await expect(
    page.frameLocator(componentFrame).locator("[data-editor-state]"),
  ).toHaveAttribute("data-editor-state", story);
}

test("the baseline story mounts the tab bar in the in-house set", async ({
  page,
}) => {
  const frame = await openStory(page, "Sidebar Tab Bar");
  const root = frame.locator('.chrome-icons[data-app="editor-chrome"]');
  await expect(root).toHaveCount(1);
  const bar = root.locator('.chrome-icons-bar[role="toolbar"]');
  // Styled by the preview's stylesheet for the View's classes.
  await expect(bar).toHaveCSS("display", "flex");
  await expect(bar.locator(".ci-wrench svg")).toHaveCount(1);
  await expect(bar.locator(".ci-plus svg")).toHaveCount(1);
  const bots = bar.locator(".ci-bot");
  await expect(bots).toHaveCount(3);
  await expect(bots.nth(1)).toHaveAttribute("data-active", "true");
  await expect(bots.nth(0)).not.toHaveAttribute("data-active", "true");
  await expect(bar.locator(".ci-status")).toHaveCount(3);
  await expect(bots.nth(0).locator(".ci-status")).toHaveAttribute(
    "data-status-kind",
    "cisActive",
  );
  await expect(root.locator(".legend-label")).toHaveText("In-house");
  // The View itself, not the former string copy with its own picker.
  await expect(frame.locator("#ci-picker")).toHaveCount(0);
  await expect(frame.locator(".ci-stage")).toHaveCount(0);
});

test("each icon-set story shows that set's glyphs and legend", async ({
  page,
}) => {
  const frame = await openStory(page, "Sidebar Tab Bar");
  const inHouse = await frame.locator(".ci-wrench").innerHTML();
  await selectStory(page, "Lucide");
  const root = frame.locator(".chrome-icons");
  await expect(root).toHaveCount(1);
  await expect(root.locator(".legend-label")).toHaveText("Lucide");
  await expect(root.locator(".legend-license")).toHaveText("ISC");
  await expect(root.locator(".ci-wrench svg")).toHaveCount(1);
  expect(await root.locator(".ci-wrench").innerHTML()).not.toEqual(inHouse);
});

test("the chat-count and status-dot stories follow their parameters", async ({
  page,
}) => {
  const frame = await openStory(page, "Eight Chats");
  const bots = frame.locator(".chrome-icons .ci-bot");
  await expect(bots).toHaveCount(8);
  await expect(bots.nth(7)).toHaveAttribute("data-active", "true");
  await expect(frame.locator(".ci-status")).toHaveCount(8);

  await selectStory(page, "One Chat");
  await expect(frame.locator(".chrome-icons")).toHaveCount(1);
  await expect(bots).toHaveCount(1);
  await expect(bots.nth(0)).toHaveAttribute("data-active", "true");

  await selectStory(page, "No Status Dots");
  await expect(frame.locator(".chrome-icons")).toHaveCount(1);
  await expect(bots).toHaveCount(3);
  await expect(frame.locator(".ci-status")).toHaveCount(0);
});
