// Runtime check of the shipped renderer, including its real D3 forces and input.
// Install the existing browser-check dependencies in scripts/markdown-viewer first.
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { chromium } from '../scripts/markdown-viewer/node_modules/playwright/index.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const browser = await chromium.launch({
  executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  headless: true,
});
const evidence = process.env.C12_GRAPH_EVIDENCE;
const checks = [];
try {
  const page = await browser.newPage({ viewport: { width: 360, height: 900 } });
  const errors = [], requests = [];
  page.on('pageerror', error => errors.push(String(error)));
  page.on('request', request => { if (!request.url().startsWith('file:')) requests.push(request.url()); });
  await page.exposeFunction('graphMessage', message => { if (message.type === 'error') errors.push(message.message); });
  await page.addInitScript(() => { window.webkit = { messageHandlers: { c12graph: { postMessage: message => window.graphMessage(message) } } }; });
  await page.goto(pathToFileURL(path.join(root, 'Resources/sidebar-graph/index.html')).href);
  await page.waitForFunction(() => window.c12Graph);
  const pane = (id, tabs = 1) => ({ id, surfaces: Array.from({ length: tabs }, (_, i) => ({ id: `${id}-s${i}`, title: `Agent ${i}`, type: 'terminal' })) });
  const ws = (id, panes) => ({ id, kind: 'workspace', title: id, panes });
  const group = members => ({ kind: 'group', id: 'agora', name: 'Agora', members });
  async function render(items, settle = true) {
    await page.evaluate(({ items, settle }) => {
      window.c12Graph.render({ theme: { fontSize: 12 }, items });
      if (settle && items.length) window.c12Graph.settle();
    }, { items, settle });
    assert.deepEqual(errors, []);
  }
  async function nodes() {
    return page.evaluate(() => Array.from(document.querySelectorAll('g.node'), g => {
      const d = g.__data__;
      return { id: d.id, parent: d.parent, depth: d.depth, x: d.x, y: d.y, targetX: d.targetX, targetY: d.targetY, r: d.r };
    }));
  }
  function checkGeometry(data) {
    const byId = new Map(data.map(n => [n.id, n]));
    for (const n of data) {
      assert.ok([n.x, n.y, n.targetX, n.targetY].every(Number.isFinite));
      assert.ok(Math.hypot(n.x - n.targetX, n.y - n.targetY) < 15, `${n.id} lost its radial target: ${JSON.stringify(n)}`);
      if (n.parent) {
        const parent = byId.get(n.parent);
        assert.ok(Math.hypot(n.x, n.y) > Math.hypot(parent.x, parent.y), 'each visible generation should expand from the common origin');
      }
    }
    // A node must not sit on an unrelated straight edge after first layout.
    for (const n of data) for (const end of data.filter(n => n.parent)) {
      const start = byId.get(end.parent);
      if (n === start || n === end) continue;
      const dx = end.x - start.x, dy = end.y - start.y;
      const t = Math.max(0, Math.min(1, ((n.x - start.x) * dx + (n.y - start.y) * dy) / (dx * dx + dy * dy)));
      assert.ok(Math.hypot(n.x - start.x - t * dx, n.y - start.y - t * dy) >= n.r + 1, `${n.id} overlaps ${end.id}'s edge`);
    }
    const edges = data.filter(n => n.parent).map(n => [byId.get(n.parent), n]);
    const side = (p, a, b) => (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
    for (let i = 0; i < edges.length; i++) for (let j = i + 1; j < edges.length; j++) {
      const [a, b] = edges[i], [c, d] = edges[j];
      if (a === c || a === d || b === c || b === d) continue;
      assert.ok(!(side(a, c, d) * side(b, c, d) < 0 && side(c, a, b) * side(d, a, b) < 0), 'unrelated edges crossed');
    }
  }

  // One workspace is hidden; only the visible root -> pane hierarchy counts.
  await render([group([ws('only', [pane('a'), pane('b')])])]);
  let data = await nodes();
  assert.deepEqual(data.map(n => n.id), ['agora', 'a', 'b']);
  assert.deepEqual(data.map(n => n.r), [4, 6, 6]);
  checkGeometry(data);
  const [r, a, b] = data;
  const cos = ((a.x - r.x) * (b.x - r.x) + (a.y - r.y) * (b.y - r.y)) /
    (Math.hypot(a.x - r.x, a.y - r.y) * Math.hypot(b.x - r.x, b.y - r.y));
  assert.ok(cos < -0.999, 'two siblings should be opposite');
  checks.push('opposite root children after visible-level collapse');

  // Reproduce the six-node startup case without calling settle or interacting.
  await render([]);
  await render([ws('six', [pane('branch', 2), pane('leaf-a'), pane('leaf-b')])], false);
  checkGeometry(await nodes());
  checks.push('first mount clears sibling edges before interaction');

  // Agora's service plus 1, 2 and 3 Pantheon markets, each with four agents
  // (two tabs) and a plan pane. Home and Agora share the same radial origin.
  for (const count of [1, 2, 3]) {
    const members = [ws('backend', [pane('service')])];
    for (let i = 0; i < count; i++) members.push(ws(`market-${i}`, [pane(`plan-${i}`), ...Array.from({ length: 4 }, (_, p) => pane(`agent-${i}-${p}`, 2))]));
    const items = [group(members), ws('home', [pane('shell')])];
    if (count > 1) {
      await render(items);
      checkGeometry(await nodes());
      checks.push(`adding market ${count} reassigns live radial targets`);
    }
    await render([]);
    await render(items);
    const arranged = await nodes();
    checkGeometry(arranged);
    const roots = arranged.filter(n => !n.parent);
    assert.equal(roots.length, 2);
    assert.ok(Math.abs(roots[0].targetX + roots[1].targetX) < 1e-6);
    assert.ok(Math.abs(roots[0].targetY + roots[1].targetY) < 1e-6);
    const origin = await page.evaluate(() => d3.zoomTransform(document.querySelector('svg')).apply([0, 0]));
    assert.deepEqual(origin, [360 / 2, 900 / 2]);
    const labelBounds = await page.locator('g.node text').evaluateAll(texts => texts.map(text => {
      const b = text.getBoundingClientRect();
      return { left: b.left, right: b.right, top: b.top, bottom: b.bottom };
    }));
    assert.ok(labelBounds.every(b => b.left >= 10 && b.right <= 350 && b.top >= 10 && b.bottom <= 890), 'fitted labels should stay inside the sidebar');
    checks.push(`${count} markets expand around shared central roots and a centred camera`);
    if (count === 2 && evidence) {
      await fs.mkdir(evidence, { recursive: true });
      // The native web view is transparent over the sidebar's dark backdrop.
      await page.evaluate(() => { document.body.style.background = '#202020'; });
      await page.screenshot({ path: path.join(evidence, 'two-markets.png') });
    }
  }

  const marketPayload = await page.evaluate(() => structuredClone(window.c12Graph.lastPayload()));
  await render([
    marketPayload.items[0],
    { ...group([ws('other-workspace', [pane('other-a'), pane('other-b', 2)])]), id: 'other-group', name: 'Other group' },
    marketPayload.items[1],
  ]);
  const multiRoot = await nodes();
  checkGeometry(multiRoot);
  const rootTargets = multiRoot.filter(n => !n.parent);
  assert.equal(rootTargets.length, 3);
  assert.equal(await page.locator('.links line').count(), multiRoot.length - rootTargets.length);
  assert.ok(Math.abs(rootTargets.reduce((sum, n) => sum + n.targetX, 0)) < 1e-6);
  assert.ok(Math.abs(rootTargets.reduce((sum, n) => sum + n.targetY, 0)) < 1e-6);
  assert.ok(Math.max(...rootTargets.map(n => Math.hypot(n.targetX, n.targetY))) < Math.min(...multiRoot.filter(n => n.parent).map(n => Math.hypot(n.targetX, n.targetY))));
  checks.push('three topmost parents share the innermost ring without extra nodes or edges');

  // Live updates preserve positions/angles for name and status changes.
  const before = await nodes();
  await page.evaluate(() => {
    const p = structuredClone(window.c12Graph.lastPayload());
    p.items[0].name = 'Renamed Agora';
    p.items[0].members[1].panes[1].surfaces[0].waiting = true;
    window.c12Graph.render(p);
    window.c12Graph.settle();
  });
  const renamed = await nodes();
  assert.deepEqual(renamed.map(n => [n.id, n.targetX, n.targetY]), before.map(n => [n.id, n.targetX, n.targetY]));
  checks.push('rename and waiting updates preserve sectors');
  await page.setViewportSize({ width: 600, height: 900 });
  assert.deepEqual((await nodes()).map(n => [n.targetX, n.targetY]), renamed.map(n => [n.targetX, n.targetY]));
  checks.push('resize preserves circular arrangement');

  // Use a small scene for pointer tests, avoiding labels near the viewport edge.
  await render([]);
  await render([ws('drag', [pane('drag-a'), pane('drag-b')])]);
  const camera = () => page.evaluate(() => {
    const transform = d3.zoomTransform(document.querySelector('svg'));
    return { k: transform.k, font: Number(document.querySelector('g.node text').getAttribute('font-size')) };
  });
  const cameraBefore = await camera();
  await page.mouse.move(250, 400);
  await page.mouse.wheel(0, -100);
  await page.waitForTimeout(200);
  const cameraAfter = await camera();
  assert.ok(cameraAfter.k > cameraBefore.k);
  assert.ok(Math.abs(cameraAfter.k * cameraAfter.font - 12) < 1e-6);
  checks.push('wheel zoom retains terminal-sized labels');
  const nativeBefore = await camera();
  await page.evaluate(() => window.c12Graph.zoomAt(250, 400, -100));
  const nativeAfter = await camera();
  assert.ok(Math.abs(nativeAfter.k / nativeBefore.k - Math.pow(2, 0.2)) < 1e-6);
  assert.ok(Math.abs(nativeAfter.k * nativeAfter.font - 12) < 1e-6);
  await page.evaluate(() => window.c12Graph.zoomAt(250, 400, 1e6));
  assert.equal((await camera()).k, 0.2);
  await page.evaluate(() => window.c12Graph.zoomAt(250, 400, -1e6));
  assert.equal((await camera()).k, 4);
  await page.evaluate(() => window.c12Graph.zoomAt(NaN, 0, -100));
  assert.equal((await camera()).k, 4);
  checks.push('native zoom bridge shares pointer zoom, bounds and label sizing');
  await page.evaluate(() => window.c12Graph.settle());
  const position = await page.evaluate(() => window.c12Graph.nodeViewportPosition('drag-a'));
  await page.mouse.move(position.x, position.y);
  await page.mouse.down();
  await page.mouse.move(position.x + 45, position.y + 30, { steps: 5 });
  const dragged = await page.evaluate(() => window.c12Graph.nodeViewportPosition('drag-a'));
  assert.ok(Math.hypot(dragged.x - position.x - 45, dragged.y - position.y - 30) < 2);
  await page.mouse.up();
  await page.evaluate(() => window.c12Graph.settle());
  checkGeometry(await nodes());
  checks.push('drag follows pointer and rejoins radial layout');
  await render([]);
  assert.equal((await nodes()).length, 0);
  assert.deepEqual(errors, []);
  assert.deepEqual(requests, []);
  checks.push('empty model clears safely; no page errors or network requests');
  if (evidence) await fs.writeFile(path.join(evidence, 'results.json'), JSON.stringify({ checks, errors, requests }, null, 2));
  console.log(JSON.stringify({ checks, errors, requests }, null, 2));
} finally {
  await browser.close();
}
