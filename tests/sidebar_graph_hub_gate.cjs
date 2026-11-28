const { test } = require('node:test');
const assert = require('node:assert/strict');
const d3 = require('../Resources/sidebar-graph/vendor/d3.min.js');
const edgeAvoidance = require('../Resources/sidebar-graph/edge-avoidance.js');
const hubGate = require('../Resources/sidebar-graph/hub-gate.js');

const isHub = d => d.kind === 'group' || d.kind === 'workspace';

function crossings(links) {
  const side = (p, a, b) => (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
  let count = 0;
  for (let i = 0; i < links.length; i++) {
    for (let j = i + 1; j < links.length; j++) {
      const a = links[i], b = links[j];
      if ([a.source, a.target].some(n => n === b.source || n === b.target)) continue;
      if (side(a.source, b.source, b.target) * side(a.target, b.source, b.target) < 0 &&
          side(b.source, a.source, a.target) * side(b.target, a.source, a.target) < 0) count++;
    }
  }
  return count;
}

// Two clusters whose places are on each other's side: each hub has to pass
// through the other's star, as when a new market rearranges the radial layout.
function swap(rand) {
  const nodes = [], links = [];
  function star(kind, cx, cy, sx, sy, n) {
    const hub = { kind, targetX: cx, targetY: cy, x: sx, y: sy, r: 8 };
    nodes.push(hub);
    for (let i = 0; i < n; i++) {
      const a = 2 * Math.PI * i / n + rand();
      const leaf = { kind: 'pane', targetX: cx + 50 * Math.cos(a), targetY: cy + 50 * Math.sin(a), r: 10 };
      leaf.x = sx + leaf.targetX - cx; leaf.y = sy + leaf.targetY - cy;
      nodes.push(leaf);
      links.push({ source: hub, target: leaf });
    }
  }
  const off = 40 + 60 * rand();
  star('workspace', -off, 0, off + 20 * (rand() - 0.5), 20 * (rand() - 0.5), 3 + Math.floor(rand() * 3));
  star('group', off, 0, -off + 20 * (rand() - 0.5), 20 * (rand() - 0.5), 3 + Math.floor(rand() * 3));
  return { nodes, links };
}

// The graph's forces (graph.js), on their own.
function settle({ nodes, links }, gated) {
  const gate = hubGate(isHub);
  const avoidance = edgeAvoidance(d3).links(links);
  if (gated) avoidance.scale(gate);
  const simulation = d3.forceSimulation(nodes).stop()
    .force('link', d3.forceLink(links)
      .distance(l => Math.hypot(l.target.targetX - l.source.targetX, l.target.targetY - l.source.targetY))
      .strength(0.15))
    .force('charge', d3.forceManyBody().strength(-40))
    .force('collide', d3.forceCollide(14))
    .force('avoidance', avoidance)
    .force('x', d3.forceX(d => d.targetX).strength(0.35))
    .force('y', d3.forceY(d => d.targetY).strength(0.35))
    .alphaDecay(0.035);
  if (gated) gate.hold(nodes);
  simulation.alpha(0.3).tick(400);
  const far = Math.max(...nodes.filter(isHub).map(n => Math.hypot(n.x - n.targetX, n.y - n.targetY)));
  return { far, crossings: crossings(links), gate };
}

test('a zero scale leaves velocities alone; a partial scale weakens the push', () => {
  function push(scale) {
    const a = { x: -40, y: 0, fx: -40, fy: 0, r: 6 }, b = { x: 40, y: 0, fx: 40, fy: 0, r: 6 };
    const p = { x: 0, y: 2, r: 6, vx: 0, vy: 0 };
    const force = edgeAvoidance(d3).links([{ source: a, target: b }]).scale(scale);
    force.initialize([a, b, p]);
    force(1);
    return p.vy;
  }
  assert.equal(push(0), 0);
  assert.ok(push(1) > 0);
  assert.ok(Math.abs(push(0.5) - push(1) / 2) < 1e-9);
});

test('avoidance waits for an off-place hub, then eases back in', () => {
  const hub = { kind: 'group', x: 100, y: 0, targetX: 0, targetY: 0, vx: -5, vy: 0 };
  const gate = hubGate(isHub).hold([hub]);
  assert.ok(gate.holding());
  assert.equal(gate([hub]), 0);
  hub.x = 5; // centred
  const ramp = [];
  for (let i = 0; i < 40; i++) ramp.push(gate([hub]));
  assert.ok(!gate.holding());
  assert.ok(ramp[0] > 0 && ramp[0] < 0.1);
  for (let i = 1; i < ramp.length; i++) assert.ok(ramp[i] >= ramp[i - 1]);
  assert.equal(ramp[ramp.length - 1], 1);
});

test('a centred graph, leaves and pinned hubs do not hold avoidance', () => {
  const centred = { kind: 'workspace', x: 3, y: 4, targetX: 0, targetY: 0 };
  const leaf = { kind: 'pane', x: 300, y: 0, targetX: 0, targetY: 0 };
  const dragged = { kind: 'group', x: 300, y: 0, targetX: 0, targetY: 0, fx: 300, fy: 0 };
  const gate = hubGate(isHub).hold([centred, leaf, dragged]);
  assert.ok(!gate.holding());
  assert.equal(gate([centred, leaf, dragged]), 1);
});

test('a hub that stops short, or a long hold, still brings avoidance back', () => {
  const stuck = { kind: 'group', x: 100, y: 0, targetX: 0, targetY: 0, vx: 0, vy: 0 };
  const opened = [];
  const gate = hubGate(isHub).onopen(() => opened.push(true)).hold([stuck]);
  let ticks = 0;
  while (gate.holding()) { gate([stuck]); ticks++; }
  assert.ok(ticks >= 5 && ticks <= 6, `stillness after ${ticks} ticks`);
  assert.equal(opened.length, 1);

  const moving = { kind: 'group', x: 100, y: 0, targetX: 0, targetY: 0, vx: 3, vy: 0 };
  gate.hold([moving]);
  ticks = 0;
  while (gate.holding()) { gate([moving]); ticks++; }
  assert.ok(ticks <= 90, `capped after ${ticks} ticks`);
});

test('hubs that pass through another branch reach their places untangled', () => {
  const rand = d3.randomLcg(42);
  let stuckWithout = 0;
  for (let k = 0; k < 40; k++) {
    const seed = rand();
    const gated = settle(swap(d3.randomLcg(seed)), true);
    assert.ok(gated.far <= 12, `case ${k}: a hub ended ${gated.far.toFixed(1)} from its place`);
    assert.equal(gated.crossings, 0, `case ${k}: edges still cross`);
    assert.ok(!gated.gate.holding());
    if (settle(swap(d3.randomLcg(seed)), false).far > 12) stuckWithout++;
  }
  // Without the gate the same cases snag: the reason it exists.
  assert.ok(stuckWithout > 0);
});
