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
  await page.addInitScript(() => {
    window.graphMessages = [];
    window.webkit = { messageHandlers: { c12graph: { postMessage: message => {
      window.graphMessages.push(message);
      window.graphMessage(message);
    } } } };
  });
  await page.goto(pathToFileURL(path.join(root, 'Resources/sidebar-graph/index.html')).href);
  await page.waitForFunction(() => window.c12Graph);
  const pane = (id, tabs = 1) => ({ id, surfaces: Array.from({ length: tabs }, (_, i) => ({ id: `${id}-s${i}`, title: `Agent ${i}`, type: 'terminal' })) });
  const ws = (id, panes) => ({ id, kind: 'workspace', title: id, panes });
  const group = members => ({ kind: 'group', id: 'agora', name: 'Agora', members });
  async function render(items, settle = true, selectedId = null, recenter = null) {
    await page.evaluate(({ items, settle, selectedId, recenter }) => {
      window.c12Graph.render({ theme: { fontSize: 12, accent: "#1670ba" }, items, selectedId, recenter });
      if (settle && items.length) window.c12Graph.settle();
    }, { items, settle, selectedId, recenter });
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

  const observer = stream => ({ root: '/local/agora', market: 'calc', participant: 'grok-1', stream });
  const participant = {
    id: 'grok-pane', selectedSurfaceId: 'grok-node', focused: true,
    surfaces: [
      { id: 'grok-agent', title: 'grok-1', type: 'terminal', focused: false, waiting: true, agoraObserver: observer('agent') },
      { id: 'grok-node', title: 'grok-1 / Market', type: 'terminal', focused: true, waiting: false, agoraObserver: observer('node') },
    ],
  };
  const participantItems = p => [group([ws('market', [p]), ws('backend', [])])];
  const datum = id => page.locator(`g.node[data-id="${id}"]`).evaluate(g => structuredClone(g.__data__));
  async function clicked(id) {
    await page.locator(`g.node[data-id="${id}"] circle.dot`).click();
    return page.evaluate(() => window.graphMessages.filter(m => m.type === 'select').at(-1));
  }
  const databaseID = '/private/databases/notes';
  const dbGroup = expanded => ({ ...group([]), databases: [{
    database: { id: databaseID, name: 'notes' }, expanded, tables: ['jobs', 'messages'],
  }] });
  await render([dbGroup(false)]);
  await page.locator('g.node[data-id="/private/databases/notes"] circle.dot').click();
  assert.deepEqual(await page.evaluate(() => window.graphMessages.at(-1)),
    { type: 'toggleDatabase', group: 'agora', id: databaseID });
  await render([dbGroup(true)]);
  const databaseDot = name => page.locator(`g.node[data-id="${databaseID}"] circle.dot`).getAttribute(name);
  assert.equal(await databaseDot('fill'), '#DBBC7F');
  assert.equal(await databaseDot('stroke'), '#1670ba');
  assert.equal((await datum(databaseID)).ring, true);
  const table = page.locator('g.node').filter({ has: page.locator('text', { hasText: /^messages$/ }) });
  await table.locator('circle.dot').click();
  await render([dbGroup(true)]);
  assert(await table.evaluate(g => g.__data__.ring));
  assert.equal(await table.locator('circle.dot').getAttribute('fill'), '#DBBC7F');
  assert.equal(await table.locator('circle.dot').getAttribute('stroke'), '#1670ba');
  // open, it keeps its outline with a table selected
  assert.equal(await databaseDot('stroke'), '#1670ba');
  await page.locator(`g.node[data-id="${databaseID}"] circle.dot`).click();
  await render([dbGroup(false)]);
  assert.equal(await databaseDot('fill'), '#DBBC7F');
  assert.notEqual(await databaseDot('stroke'), '#1670ba'); // closed, though selected
  checks.push('database expansion, yellow with a highlight outline while open, and table selection across refresh');

  const plan = { id: 'thread-plan', title: 'PLAN.md', type: 'markdown', focused: true };
  for (const extraTab of [false, true]) {
    const id = extraTab ? plan.id : 'plan-pane';
    for (const done of [false, true, false]) {
      const tabs = [{ ...plan, completedThreadPlan: done }];
      if (extraTab) tabs.push({ id: 'notes', type: 'markdown', title: 'PLAN.md' });
      await render([ws('thread', [{ id: 'plan-pane', focused: true, surfaces: tabs }])], true, 'thread');
      const leaf = page.locator(`g.node[data-id="${id}"]`);
      assert.equal(await leaf.locator('text').textContent(), done ? 'Done' : 'PLAN.md');
      assert.equal(await leaf.locator('.dot').getAttribute('fill'), done ? '#dbbc7f' : '#1670ba');
      assert.equal(await leaf.locator('.dot').getAttribute('stroke'), '#1670ba');
      if (extraTab) assert.equal((await datum('notes')).label, 'PLAN.md');
    }
  }
  checks.push('Completed thread plans turn yellow and retain their focus outline.');
  const builds = { id: 'build-log', type: 'terminal', title: 'Builds', agoraObserver: { root: '/local/agora', market: 'calc', stream: 'builds' } };
  await render([ws('market', [{ id: 'build-pane', surfaces: [builds] }])]);
  assert.equal(await page.locator('g.node[data-id="build-pane"] circle.dot').getAttribute('fill'), '#E69875');
  await render(participantItems({ ...participant, surfaces: [...participant.surfaces, builds] }));
  assert.equal((await datum('build-log')).color, '#E69875');
  // A thread's CI is a node of its workspace, dimmed while it waits for a slot.
  const colours = {};
  for (const ci of ['waiting', 'running']) {
    await render([{ ...ws('lander', [pane('lander-plan')]), ci }]);
    const node = await datum('lander/ci');
    assert.deepEqual([node.parent, node.label, node.depth], ['lander', 'CI', 1]);
    colours[ci] = node.color;
  }
  assert.equal(colours.running, '#E69875');
  assert.notEqual(colours.waiting, colours.running);
  await page.locator('g.node[data-id="lander/ci"] circle.hit').dispatchEvent('click');
  assert.deepEqual(await page.evaluate(() => window.graphMessages.at(-1)), { type: 'select', kind: 'workspace', id: 'lander' });
  await render([ws('lander', [pane('lander-plan')])]);
  assert.equal(await page.locator('g.node[data-id="lander/ci"]').count(), 0);
  // The only workspace of a group is folded into it: its CI hangs off the group.
  await render([group([{ ...ws('lander', [pane('lander-plan')]), ci: 'running' }])]);
  assert.equal((await datum('lander/ci')).parent, 'agora');

  // The legend names the colours; waiting and done join it while they show.
  const key = () => page.locator('#legend div').evaluateAll(rows => rows.map(r => r.textContent));
  assert.deepEqual(await key(), ['Focused', 'Remote', 'Browser', 'CI', 'Database']);
  await render([ws('asks', [{ id: 'asks-pane', surfaces: [{ id: 'asks-tab', title: 'Agent', type: 'terminal', waiting: true }] }]),
    ws('over', [{ id: 'over-pane', surfaces: [{ id: 'over-tab', title: 'PLAN.md', type: 'markdown', completedThreadPlan: true }] }])]);
  assert.deepEqual(await key(), ['Focused', 'Waiting', 'Remote', 'Browser', 'CI', 'Database', 'Done']);
  const corner = await page.locator('#legend').boundingBox();
  assert.deepEqual([corner.x + corner.width, corner.y + corner.height], [354, 894]);
  await render([]);
  assert.ok(await page.locator('#legend').isHidden());
  checks.push('thread CI nodes and the colour legend');
  checks.push('Builds are purple in a dedicated pane and as a tab.');
  const browserTab = { id: 'qa', type: 'terminal', title: 'renamed', agoraObserver: observer('browser') };
  const qaPane = { ...participant, surfaces: [...participant.surfaces, browserTab] };
  const incoming = id => page.locator('g.links line').evaluateAll((lines, id) =>
    lines.map(line => line.__data__).filter(edge => edge.target.id === id).map(edge => edge.source.id).sort(), id);
  await render(participantItems(qaPane));
  assert.equal((await datum('qa')).color, '#7FBBB3');
  assert.equal((await datum('grok-pane')).label, '');
  assert.equal(await page.locator('g.node[data-id="grok-pane"] text').textContent(), '');
  assert.equal((await datum('qa')).label, 'grok-1 browser');
  const labelShown = id => page.locator(`g.node[data-id="${id}"]`).evaluate(g =>
    !g.classList.contains('label-on-hover') && getComputedStyle(g.querySelector('text')).opacity === '1');
  assert.ok(await labelShown('qa'), 'the browser leaf keeps its label on');
  assert.ok(await labelShown('grok-agent'), 'the agent leaf keeps its label on');
  assert.equal(await page.locator('g.node[data-id="grok-agent"] text').textContent(), 'grok-1');
  await render(participantItems({ ...qaPane, surfaces: [...qaPane.surfaces, builds] }));
  assert.ok(await labelShown('qa') && await labelShown('grok-agent') && await labelShown('build-log'));
  assert.ok(!(await labelShown('market')), 'a workspace inside a group hides its label');
  assert.ok(!(await labelShown('grok-pane')), 'a pane between a workspace and its tabs hides its label');
  assert.ok(await labelShown('agora'), 'the group root keeps its label');
  assert.ok(await labelShown('backend'), 'a workspace with nothing under it keeps its label');
  await render([{ ...group([ws('backend', [{ id: 'services', surfaces: [
    { id: 'service', title: 'Agora service', type: 'terminal' },
    { id: 'feed', title: 'Watch feed', type: 'terminal' },
  ] }]), ws('market', [])]), isAgora: true }]);
  for (const [id, title] of [['service', 'Agora service'], ['feed', 'Watch feed']]) {
    assert.ok(await labelShown(id));
    assert.equal(await page.locator(`g.node[data-id="${id}"] text`).textContent(), title);
  }
  await render(participantItems(qaPane));
  checks.push('an agent and its browser: unlabelled grouping node, leaf labels always on');
  assert.deepEqual(await incoming('qa'), ['grok-pane']);
  assert.deepEqual(await incoming('grok-agent'), ['grok-pane']);
  assert.equal((await clicked('qa')).surfaceId, 'qa');
  await render([ws('market', [participant, { id: 'detached', surfaces: [browserTab] }])]);
  assert.deepEqual(await incoming('detached'), ['market']);
  assert.equal((await datum('detached')).label, 'grok-1 browser');
  await render([ws('local', [{ id: 'local-pane', focused: true, surfaces: [{ id: 'web', type: 'browser' }] }])], true, 'local');
  const dot = page.locator('g.node[data-id="local-pane"] circle.dot');
  assert.equal(await dot.getAttribute('fill'), '#1670ba');
  assert.equal((await datum('local-pane')).color, '#7FBBB3');
  const animationName = () => dot.evaluate(el => getComputedStyle(el).animationName);
  assert.equal(await animationName(), 'none');
  const waitingPane = { id: 'local-pane', focused: true, surfaces: [{ id: 'web', type: 'browser', waiting: true }] };
  await render([ws('local', [waitingPane])]);
  assert.equal(await dot.getAttribute('fill'), '#a7c080');
  assert.equal(await animationName(), 'waiting-pulse');
  assert.equal(await dot.getAttribute('stroke'), '#a7c080');
  assert.deepEqual(await dot.evaluate(el => {
    const pulse = el.getAnimations()[0];
    pulse.pause();
    return [0, 800].map(t => {
      pulse.currentTime = t;
      const style = getComputedStyle(el);
      return [Number(style.fillOpacity), Number(style.strokeOpacity), parseFloat(style.strokeWidth)];
    });
  }), [[1, 1, 3.5], [0.4, 0.55, 1.5]]);
  await render([ws('local', [waitingPane])], true, 'local');
  assert.equal(await dot.getAttribute('fill'), '#1670ba');
  assert.equal(await animationName(), 'waiting-pulse');
  await page.emulateMedia({ reducedMotion: 'reduce' });
  assert.equal(await animationName(), 'none');
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  waitingPane.surfaces[0].waiting = false;
  await render([ws('local', [waitingPane])]);
  assert.equal(await animationName(), 'none');
  assert.equal(await dot.getAttribute('fill'), '#7FBBB3');
  checks.push('focus matches the pane accent and waiting pulses independently, respecting reduced motion');
  checks.push('The agent and blue browser are sibling leaves; moving the browser preserves only its new parent edge.');
  const remoteAgent = { ...participant.surfaces[0], waiting: false, remoteCompute: true };
  const remoteBrowser = { ...browserTab, remoteCompute: true };
  const remotePane = { ...participant, surfaces: [remoteAgent, participant.surfaces[1], remoteBrowser] };
  await render(participantItems(remotePane));
  assert.equal((await datum('grok-pane')).color, '#D699B6');
  assert.equal((await datum('grok-agent')).color, '#D699B6');
  assert.equal((await datum('qa')).color, '#D699B6');
  await render(participantItems({ ...participant, surfaces: [remoteAgent, participant.surfaces[1]] }));
  assert.equal((await datum('grok-pane')).color, '#D699B6');
  remoteAgent.remoteCompute = false;
  await render(participantItems({ ...participant, surfaces: [remoteAgent, participant.surfaces[1]] }));
  assert.notEqual((await datum('grok-pane')).color, '#D699B6');
  checks.push('Remote agents and their browsers are purple, and local placements reset.');
  const serviceWorkspace = ws('service-workspace', [{
    id: 'service-pane', selectedSurfaceId: 'service-surface', focused: true,
    surfaces: [{ id: 'service-surface', title: 'Agora service', type: 'terminal',
      agoraObserver: { root: '/local/agora', market: null, participant: null } }],
  }]);
  serviceWorkspace.title = 'Agora backend';
  await render([group([serviceWorkspace, ws('market', [])])], true, 'service-workspace');
  assert.deepEqual((await nodes()).map(n => n.id).sort(), ['agora', 'service-pane', 'market'].sort());
  let service = await datum('service-pane');
  assert.equal(service.label, 'Agora service');
  assert.equal(service.depth, 1);
  assert.equal(service.ring, true);
  let serviceClick = await clicked('service-pane');
  assert.equal(serviceClick.workspaceId, 'service-workspace');
  assert.equal(serviceClick.surfaceId, 'service-surface');
  assert.equal(await page.evaluate(() => c12Graph.lastPayload().items[0].members[0].title), 'Agora backend');
  await render([group([serviceWorkspace])]);
  assert.deepEqual((await nodes()).map(n => n.id).sort(), ['agora', 'service-pane'].sort());
  await render([serviceWorkspace]);
  assert.deepEqual((await nodes()).map(n => n.id), ['service-pane']);
  service = await datum('service-pane');
  assert.equal(service.depth, 0);
  assert.equal((await clicked('service-pane')).surfaceId, 'service-surface');

  // A first market: the shown nodes move to their new places before the
  // market's nodes appear, so the service node isn't caught in their edges.
  await render([]);
  const home = ws('home', [pane('shell')]);
  await render([group([serviceWorkspace]), home]);
  const serviceBefore = await datum('service-pane');
  const firstMarket = ws('first-market', [pane('plan'), pane('agent-1', 2), pane('agent-2', 2), pane('agent-3', 2)]);
  await render([group([serviceWorkspace, firstMarket]), home], false);
  assert.equal(await page.evaluate(() => c12Graph.staging()), true, 'a move that relocates shown nodes holds new ones back');
  assert.deepEqual((await nodes()).map(n => n.id).sort(), ['agora', 'home', 'service-pane', 'shell'].sort(),
    'no market node is drawn while the shown nodes move');
  const moving = await datum('service-pane');
  const start = Math.hypot(serviceBefore.x - moving.targetX, serviceBefore.y - moving.targetY);
  assert.ok(start > 12, `the service node gets a new place: ${start}`);
  await page.waitForFunction(() => !c12Graph.staging(), null, { timeout: 3000 });
  const arrived = (await nodes()).find(n => n.id === 'service-pane');
  assert.ok((await nodes()).some(n => n.id === 'first-market'), 'the market appears once the move ends');
  assert.ok(Math.hypot(arrived.x - arrived.targetX, arrived.y - arrived.targetY) < start * 0.25,
    'the service node reached its new place before the market appeared');
  await page.waitForTimeout(2500); // the market grows in and cools without a forced settle
  checkGeometry(await nodes());
  // A render during the move is the one drawn when it ends.
  await render([group([serviceWorkspace]), home]);
  await render([group([serviceWorkspace, firstMarket]), home], false);
  const renamedMarket = { ...firstMarket, title: 'renamed-market' };
  await render([group([serviceWorkspace, renamedMarket]), home], false);
  await page.waitForFunction(() => !c12Graph.staging(), null, { timeout: 3000 });
  assert.equal((await datum('first-market')).label, 'renamed-market');
  // A settled render of a staged move draws everything at once.
  await render([group([serviceWorkspace]), home]);
  await render([group([serviceWorkspace, firstMarket]), home]);
  assert.equal(await page.evaluate(() => c12Graph.staging()), false);
  assert.ok((await nodes()).some(n => n.id === 'first-market'));
  checks.push('service-only backend coalesces in mixed groups, singleton groups and ungrouped workspaces');

  // A real first Market market (plan view, paired agent/node tabs, listed
  // first in the group) beside the service: its star used to start packed
  // around the workspace and recoil it past the group, where edge avoidance
  // held it (the group ended outside its market until dragged).
  await render([]);
  await render([group([serviceWorkspace]), home]);
  const marketObserverOf = (participant, stream) => ({ root: '/local/agora', market: 'calc-1', participant, stream });
  const marketAgent = name => ({ id: `${name}-pane`, selectedSurfaceId: `${name}-agent`, surfaces: [
    { id: `${name}-agent`, title: name, type: 'terminal', agoraObserver: marketObserverOf(name, 'agent') },
    { id: `${name}-node`, title: `${name} / Market`, type: 'terminal', agoraObserver: marketObserverOf(name, 'node') }] });
  const marketParent = ws('calc-1', [
    { id: 'calc-plan', surfaces: [{ id: 'calc-plan-md', title: 'plan.md', type: 'markdown', filePath: '/local/agora/runtime/calc-1/plan.md' }] },
    ...['claude-1', 'grok-1', 'codex-1', 'muse-1'].map(marketAgent)]);
  for (const order of [[marketParent, serviceWorkspace], [serviceWorkspace, marketParent]]) {
    await render([group([serviceWorkspace]), home]);
    await page.waitForTimeout(1500);
    await render([group(order), home], false);
    await page.waitForFunction(() => !c12Graph.staging(), null, { timeout: 3000 });
    await page.waitForTimeout(3000); // grows in and cools without a forced settle
    const grown = await nodes();
    const at = id => grown.find(n => n.id === id);
    assert.ok(Math.hypot(at('calc-1').x, at('calc-1').y) > Math.hypot(at('agora').x, at('agora').y) + 40,
      `the market stays outside its group: ${JSON.stringify([at('agora'), at('calc-1')])}`);
    checkGeometry(grown);
  }
  checks.push('a first Market market grows in outside its group, in either member order');

  // Agora adding or removing a market changes payload.recenter: once the
  // change is drawn and cools, the camera fits as a double click does.
  // Other updates leave a moved camera where the user put it.
  const transform = () => page.evaluate(() => {
    const t = d3.zoomTransform(document.querySelector('svg.graph'));
    return { k: t.k, x: t.x, y: t.y };
  });
  const sameCamera = (a, b, tolerance) => Math.abs(a.k - b.k) < tolerance && Math.abs(a.x - b.x) < 1 && Math.abs(a.y - b.y) < 1;
  await render([]);
  await render([group([serviceWorkspace]), home], true, null, 0);
  await page.evaluate(() => window.c12Graph.zoomAt(40, 40, 400));
  const moved = await transform();
  await render([group([serviceWorkspace]), { ...home, title: 'home-renamed' }], false, null, 0);
  await page.waitForTimeout(1200);
  assert.equal(await page.evaluate(() => c12Graph.recentering()), false);
  assert.ok(sameCamera(await transform(), moved, 1e-9), 'an ordinary update keeps the camera');
  for (const [items, recenter] of [[[group([serviceWorkspace, marketParent]), home], 1], [[group([serviceWorkspace]), home], 2]]) {
    await page.evaluate(() => window.c12Graph.zoomAt(40, 40, 400));
    const before = await transform();
    await render(items, false, null, recenter);
    assert.equal(await page.evaluate(() => c12Graph.recentering()), true, 'a market change waits to fit');
    await page.waitForFunction(() => !c12Graph.recentering(), null, { timeout: 5000 });
    await page.waitForTimeout(400); // the fit's transition
    const fitted = await transform();
    assert.ok(!sameCamera(fitted, before, 1e-3), 'the market change moved the camera');
    await page.evaluate(() => window.c12Graph.resetCamera());
    await page.waitForTimeout(400);
    assert.ok(sameCamera(await transform(), fitted, 0.005), 'the camera fits as a double click does');
  }
  checks.push('Agora market creation and removal refit the camera after drawing; other updates do not');

  const extraServiceTab = structuredClone(serviceWorkspace);
  extraServiceTab.panes[0].surfaces.push({ id: 'service-notes', title: 'Notes', type: 'terminal' });
  const extraServicePane = structuredClone(serviceWorkspace);
  extraServicePane.panes.push(pane('service-extra-pane'));
  const ordinaryServiceTitle = structuredClone(serviceWorkspace);
  delete ordinaryServiceTitle.panes[0].surfaces[0].agoraObserver;
  const marketObserver = structuredClone(serviceWorkspace);
  marketObserver.panes[0].surfaces[0].agoraObserver.market = 'calc';
  for (const uncollapsed of [extraServiceTab, extraServicePane, ordinaryServiceTitle, marketObserver]) {
    await render([group([uncollapsed, ws('market', [])])]);
    assert.ok((await nodes()).some(n => n.id === 'service-workspace'));
  }
  checks.push('extra service tabs/panes and similarly named non-service observers retain their workspace node');
  await render([]);

  await render(participantItems(participant), true, 'market');
  let represented = await nodes();
  assert.deepEqual(represented.map(n => n.id).sort(), ['agora', 'market', 'grok-pane', 'backend'].sort());
  const combined = await datum('grok-pane');
  assert.equal(combined.label, 'grok-1');
  assert.equal(combined.surfaceId, 'grok-agent');
  assert.equal(combined.waiting, true);
  assert.equal(combined.ring, true);
  assert.equal(combined.depth, 2);
  assert.equal((await clicked('grok-pane')).surfaceId, 'grok-agent');
  assert.equal(await page.evaluate(() => c12Graph.lastPayload().items[0].members[0].panes[0].surfaces.length), 2);
  checks.push('agent and Market tabs coalesce; a focused log tab still clicks through to the waiting agent');

  const extra = structuredClone(participant);
  extra.surfaces.push({ id: 'notes', title: 'Notes', type: 'terminal', focused: false });
  await render(participantItems(extra), true, 'market');
  represented = await nodes();
  assert.ok(!represented.some(n => n.id === 'grok-node'));
  assert.ok(represented.some(n => n.id === 'notes'));
  assert.equal((await datum('grok-agent')).ring, true);
  assert.equal((await datum('grok-pane')).hoverLabel, '3 tabs');
  assert.equal((await clicked('grok-pane')).surfaceId, 'grok-agent');
  assert.equal((await clicked('grok-agent')).surfaceId, 'grok-agent');
  checks.push('additional user tabs stay visible and log focus transfers to the agent representation');

  for (const field of ['root', 'market', 'participant', 'stream']) {
    const unmatched = structuredClone(participant);
    unmatched.surfaces[1].agoraObserver[field] = field === 'stream' ? null : 'different';
    await render(participantItems(unmatched));
    const ids = (await nodes()).map(n => n.id);
    assert.ok(ids.includes('grok-agent') && ids.includes('grok-node'), `mismatched ${field} should not pair`);
  }
  checks.push('other registries, markets, participants and legacy streams are not coalesced');

  const ambiguous = structuredClone(participant);
  ambiguous.surfaces.push({ ...ambiguous.surfaces[0], id: 'another-agent' });
  await render(participantItems(ambiguous));
  assert.ok((await nodes()).some(n => n.id === 'grok-node'));
  const nodeOnly = { ...participant, surfaces: [participant.surfaces[1]] };
  await render(participantItems(nodeOnly));
  assert.equal((await datum('grok-pane')).surfaceId, 'grok-node');
  checks.push('ambiguous pairs and node-only panes retain their actual tab targets');

  const multiple = structuredClone(participant);
  multiple.surfaces[1].focused = false;
  multiple.surfaces.push(
    { id: 'claude-agent', title: 'claude-1', type: 'terminal', waiting: false, agoraObserver: { ...observer('agent'), participant: 'claude-1' } },
    { id: 'claude-node', title: 'claude-1 / Market', type: 'terminal', focused: true, waiting: true, agoraObserver: { ...observer('node'), participant: 'claude-1' } },
  );
  multiple.selectedSurfaceId = 'claude-node';
  await render(participantItems(multiple), true, 'market');
  represented = await nodes();
  assert.ok(!represented.some(n => n.id === 'grok-node' || n.id === 'claude-node'));
  assert.equal((await datum('claude-agent')).waiting, false);
  assert.equal((await datum('claude-agent')).ring, true);
  assert.equal((await clicked('grok-agent')).surfaceId, 'grok-agent');
  assert.equal((await clicked('claude-agent')).surfaceId, 'claude-agent');
  checks.push('multiple participants pair independently and log activity does not replace agent waiting state');
  await render([]);

  // Use real observer identities and plan paths; tab titles may be renamed.
  for (const count of [1, 2]) {
    const markets = Array.from({ length: count }, (_, m) => {
      const id = `calc-${m}`;
      const plan = { id: `plan-${m}`, surfaces: [{ id: `plan-surface-${m}`, title: 'Goals', type: 'markdown', filePath: `/local/agora/runtime/${id}/plan.md` }] };
      const agents = Array.from({ length: 4 }, (_, a) => ({
        id: `worker-${m}-${a}`, selectedSurfaceId: `agent-${m}-${a}`,
        surfaces: ['agent', 'node'].map(stream => ({ id: `${stream}-${m}-${a}`, title: `Worker ${a}`, type: 'terminal',
          agoraObserver: { root: '/local/agora', market: id, participant: `worker-${a}`, stream } })),
      }));
      const notes = { id: `ordinary-plan-${m}`, surfaces: [{ id: `notes-${m}`, title: 'plan.md', type: 'markdown', filePath: '/unrelated/plan.md' }] };
      return ws(id, [plan, ...agents, notes]);
    });
    await render([]);
    await render([group(markets), ws('home', [pane('shell')])], false);
    const arranged = await nodes();
    checkGeometry(arranged);
    for (let m = 0; m < count; m++) {
      const plan = await datum(`plan-${m}`);
      const parent = await datum(plan.parent);
      const targetLength = n => Math.hypot(n.targetX - parent.targetX, n.targetY - parent.targetY);
      const drawnLength = n => Math.hypot(n.x - parent.x, n.y - parent.y);
      assert.equal(plan.marketRole, 'plan');
      assert.equal((await datum(`ordinary-plan-${m}`)).marketRole, null);
      for (let a = 0; a < 4; a++) {
        const agent = await datum(`worker-${m}-${a}`);
        assert.equal(agent.marketRole, 'agent');
        assert.ok(Math.abs(targetLength(plan) / targetLength(agent) - 0.5) < 1e-7);
        assert.ok(Math.abs(drawnLength(plan) / drawnLength(agent) - 0.5) < 0.05, 'settled plan edge should remain close to half an agent edge');
      }
      assert.equal((await clicked(`plan-${m}`)).surfaceId, `plan-surface-${m}`);
    }
    if (count === 2 && evidence) {
      await fs.mkdir(evidence, { recursive: true });
      await page.evaluate(() => { document.body.style.background = '#202020'; });
      await page.screenshot({ path: path.join(evidence, 'plan-branches.png') });
    }
  }
  checks.push('actual market plans use half-length agent branches; renamed plans and collapsed workspaces work; unrelated plan.md tabs stay ordinary');
  await render([]);

  // One workspace is hidden; only the visible root -> pane hierarchy counts.
  await render([group([ws('only', [pane('a'), pane('b')])])]);
  let data = await nodes();
  assert.deepEqual(data.map(n => n.id), ['agora', 'a', 'b']);
  assert.deepEqual(data.map(n => n.r), [8, 10, 10]);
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

  // Agora's service plus 1, 2 and 3 Market markets, each with four agents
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
  // Labels use the terminal's font: the bundled JetBrains Mono (Ghostty's
  // default) unless Ghostty's font-family names one, which comes first.
  const labelFont = () => page.evaluate(async () => {
    await document.fonts.ready;
    const text = document.querySelector('g.node text');
    return { family: getComputedStyle(text).fontFamily, loaded: document.fonts.check('500 12px "JetBrains Mono Variable"') };
  });
  let font = await labelFont();
  assert.match(font.family, /^"JetBrains Mono Variable", ui-monospace, Menlo, monospace$/);
  assert.equal(font.loaded, true, 'the bundled JetBrains Mono loads from the page');
  await page.evaluate(() => {
    const payload = window.c12Graph.lastPayload();
    window.c12Graph.render({ ...payload, theme: { ...payload.theme, fontFamilies: ['Berkeley "Mono"', 'Symbols Nerd Font'] } });
  });
  font = await labelFont();
  assert.match(font.family, /^"Berkeley \\"Mono\\"", "Symbols Nerd Font", "JetBrains Mono Variable"/);
  await page.evaluate(() => {
    const payload = window.c12Graph.lastPayload();
    window.c12Graph.render({ ...payload, theme: { ...payload.theme, fontFamilies: [] } });
  });
  assert.match((await labelFont()).family, /^"JetBrains Mono Variable"/);
  checks.push('labels use the terminal font: bundled JetBrains Mono, or the Ghostty font-family first');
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
