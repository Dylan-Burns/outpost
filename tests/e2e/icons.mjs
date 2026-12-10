// Draws the dashboard's Home Screen icons from its favicon: iPhones and
// iPads want a PNG, not an SVG. Run it again after changing favicon.svg.
// Usage: node icons.mjs
import { chromium } from "playwright";
import { readFileSync } from "node:fs";

const src = new URL("../../node/web/src/", import.meta.url).pathname;
const svg = readFileSync(src + "favicon.svg", "utf8");
const browser = await chromium.launch();
// 180 is what an iPhone asks for; 512 is for the manifest's larger uses.
for (const n of [180, 512]) {
  const page = await browser.newPage({ viewport: { width: n, height: n }, deviceScaleFactor: 1 });
  await page.setContent(`<style>html,body{margin:0;background:#000}svg{display:block;width:${n}px;height:${n}px}</style>${svg}`);
  await page.screenshot({ path: `${src}icon-${n}.png` });
  await page.close();
}
await browser.close();
