// The settings app's stories in the examples editor: each is the ViewModel
// over the stand-in services with the story's parameters and connection,
// mounted live in the preview, so every control works there as in the
// product.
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
  return openStory(page, "Pages", "Settings App / Pages", story, pageFrame);
}

function item(app: FrameLocator, label: string) {
  return app.locator(".settings-item", { hasText: label });
}

test("preferences: toggle, clamp, choose and switch group over the stand-in", async ({
  page,
}) => {
  const app = await openPage(page, "Preferences");
  await expect(app.locator("[data-editor-state]")).toHaveAttribute(
    "data-network-profile",
    "instant",
  );
  const darkMode = item(app, "Dark mode").locator('input[type="checkbox"]');
  await expect(darkMode).not.toBeChecked();
  await darkMode.click();
  // Checked once the stand-in has saved it and the values were read again.
  await expect(darkMode).toHaveAttribute("data-value", "true");
  await expect(darkMode).toBeChecked();

  const fontSize = item(app, "Font size").locator('input[type="number"]');
  await expect(fontSize).toHaveValue("14");
  await fontSize.fill("40");
  await fontSize.press("Tab");
  // Above the range: clamped to its maximum.
  await expect(fontSize).toHaveValue("32");
  await expect(item(app, "Font size").locator(".settings-number")).toHaveAttribute(
    "data-value",
    "32",
  );

  const theme = item(app, "Theme").locator("select");
  await theme.selectOption("Solarized");
  await expect(item(app, "Theme").locator(".settings-choice")).toHaveAttribute(
    "data-value",
    "Solarized",
  );

  await app.locator('button[data-group-id="editor"]').click();
  await expect(app.locator(".settings-pane .settings-group")).toHaveAttribute(
    "data-group-id",
    "editor",
  );
  await expect(item(app, "Tab width").locator('input[type="number"]')).toHaveValue(
    "4",
  );
  // Back to Appearance: the stand-in kept every change.
  await app.locator('button[data-group-id="appearance"]').click();
  await expect(item(app, "Dark mode").locator('input[type="checkbox"]')).toBeChecked();
  await expect(item(app, "Font size").locator('input[type="number"]')).toHaveValue(
    "32",
  );
});

test("customised (slow 3G): the defaults first, then the stored values", async ({
  page,
}) => {
  const app = await openPage(page, "Customised (slow 3G)");
  await expect(app.locator("[data-editor-state]")).toHaveAttribute(
    "data-network-profile",
    "slow-3g",
  );
  const darkMode = item(app, "Dark mode").locator('input[type="checkbox"]');
  // About two seconds of latency: the catalog's defaults show first.
  await expect(darkMode).not.toBeChecked();
  await expect(item(app, "Theme").locator(".settings-choice")).toHaveAttribute(
    "data-value",
    "Default",
  );
  await expect(darkMode).toBeChecked({ timeout: 15_000 });
  await expect(item(app, "Theme").locator(".settings-choice")).toHaveAttribute(
    "data-value",
    "Dracula",
  );
  await expect(item(app, "Font size").locator('input[type="number"]')).toHaveValue(
    "18",
  );
});

test("customised (slow 3G): the defaults are dimmed and disabled until the values arrive", async ({
  page,
}) => {
  const app = await openPage(page, "Customised (slow 3G)");
  const darkMode = item(app, "Dark mode").locator('input[type="checkbox"]');
  const group = app.locator(".settings-pane .settings-group");
  await expect(darkMode).toBeDisabled();
  await expect(item(app, "Theme").locator("select")).toBeDisabled();
  await expect(item(app, "Font size").locator('input[type="number"]')).toBeDisabled();
  await expect(group).toHaveAttribute("aria-busy", "true");
  await expect(darkMode).toBeEnabled({ timeout: 15_000 });
  await expect(darkMode).toBeChecked();
  await expect(group).not.toHaveAttribute("aria-busy", "true");
  await expect(item(app, "Theme").locator("select")).toBeEnabled();
});

test("load fails: the error with Retry, the defaults stay disabled", async ({
  page,
}) => {
  const app = await openPage(page, "Load fails (4G)");
  const error = app.locator('[data-testid="load-error"]');
  await expect(error).toBeVisible();
  await expect(error).toContainText("unavailable");
  await expect(error).toContainText("Could not load the settings");
  await expect(error).toHaveAttribute("data-error-kind", "load");
  await expect(item(app, "Dark mode").locator('input[type="checkbox"]')).toBeDisabled();
  // The stand-in still fails: after Retry the error is shown again.
  await app.locator('[data-testid="retry"]').click();
  await expect(error).toBeVisible();
  await expect(item(app, "Dark mode").locator('input[type="checkbox"]')).toBeDisabled();
});

test("save fails: the failure in a line that can be dismissed", async ({
  page,
}) => {
  const app = await openPage(page, "Save fails (4G)");
  const darkMode = item(app, "Dark mode").locator('input[type="checkbox"]');
  const line = app.locator('[data-testid="write-error"]');
  await expect(darkMode).toBeEnabled();
  await expect(line).toBeHidden();
  await darkMode.click();
  await expect(line).toBeVisible();
  await expect(line).toContainText("unavailable");
  // The value stays as stored.
  await expect(darkMode).toHaveAttribute("data-value", "false");
  await app.locator('[data-testid="dismiss-write-error"]').click();
  await expect(line).toBeHidden();
});

test("a component story mounts that one item, with its stored value", async ({
  page,
}) => {
  const toggle = await openStory(
    page,
    "Components",
    "Settings App / ToggleItem",
    "On",
    componentFrame,
  );
  const box = toggle.locator('input[type="checkbox"]');
  await expect(box).toHaveCount(1);
  await expect(box).toBeChecked();
  await expect(toggle.locator(".settings-sidebar")).toHaveCount(0);
  // Its control works too: clicking turns it off once saved.
  await box.click();
  await expect(box).toHaveAttribute("data-value", "false");
  await expect(box).not.toBeChecked();
});
