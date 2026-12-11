// Renders template.html with the synthetic demo data and screenshots the
// result for the README. Used by scripts/screenshot.sh. Never touches real
// project data — see scripts/demo-data.json.
//
// Usage: node scripts/screenshot.mjs <template.html> <demo-data.json> <out.png>

import { readFileSync, writeFileSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { chromium } from "playwright";

const [, , templatePath, dataPath, outPath] = process.argv;
if (!templatePath || !dataPath || !outPath) {
  console.error("usage: screenshot.mjs <template.html> <demo-data.json> <out.png>");
  process.exit(2);
}

const template = readFileSync(templatePath, "utf8");
const { projects } = JSON.parse(readFileSync(dataPath, "utf8"));

// Splice the demo projects into the template's data block, same markers the
// generator uses.
const json = JSON.stringify(projects, null, 0);
const begin = "<!-- BEGIN:PROJECTS -->";
const end = "<!-- END:PROJECTS -->";
const b = template.indexOf(begin);
const e = template.indexOf(end);
if (b === -1 || e === -1 || e < b) {
  console.error("error: splice markers not found in template");
  process.exit(1);
}
const html =
  template.slice(0, b + begin.length) + "\n" + json + "\n" + template.slice(e);

const dir = mkdtempSync(join(tmpdir(), "pp-shot-"));
const htmlPath = join(dir, "shot.html");
writeFileSync(htmlPath, html);

const browser = await chromium.launch();
const page = await browser.newPage({
  viewport: { width: 1200, height: 860 },
  deviceScaleFactor: 2,
});
await page.goto("file://" + htmlPath, { waitUntil: "networkidle" });
// Wait for the render script to populate the grid.
await page.waitForSelector("#grid .card", { timeout: 5000 });
await page.screenshot({ path: outPath });
await browser.close();
rmSync(dir, { recursive: true, force: true });

console.error(`wrote ${outPath}`);
