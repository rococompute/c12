const { test } = require('node:test');
const assert = require('node:assert/strict');
const radial = require('../Resources/sidebar-graph/radial-layout.js');

function node(id, parent = null) { return { id, parent }; }
function vector(a, b) { return [a.targetX - b.targetX, a.targetY - b.targetY]; }
function near(a, b, epsilon = 1e-7) { assert.ok(Math.abs(a - b) < epsilon, `${a} != ${b}`); }

test('two root children are opposite, even when only one has descendants', () => {
  const nodes = [node('root'), node('a', 'root'), node('b', 'root'), node('a1', 'a'), node('a2', 'a')];
  radial(nodes);
  const a = vector(nodes[1], nodes[0]), b = vector(nodes[2], nodes[0]);
  near(a[0], -b[0]); near(a[1], -b[1]);
  for (const child of nodes.slice(3)) {
    const outward = vector(child, nodes[1]);
    assert.ok(outward[0] * a[0] + outward[1] * a[1] > 0, 'descendant should expand outward');
  }
});

test('root siblings divide the full circle evenly for one, two and many children', () => {
  for (const count of [1, 2, 3, 4, 9, 64]) {
    const nodes = [node('root'), ...Array.from({ length: count }, (_, i) => node(`c${i}`, 'root'))];
    radial(nodes);
    const angles = nodes.slice(1).map(n => Math.atan2(...vector(n, nodes[0]).reverse()));
    const radius = Math.hypot(...vector(nodes[1], nodes[0]));
    nodes.slice(1).forEach((n, i) => {
      near(Math.hypot(...vector(n, nodes[0])), radius);
      if (count > 1) {
        const next = (i + 1) % count;
        near((angles[next] - angles[i] + Math.PI * 2) % (Math.PI * 2), Math.PI * 2 / count);
        assert.ok(Math.hypot(...vector(n, nodes[next + 1])) >= 71.999);
      }
    });
  }
});

test('market branches remain in separate sectors with increasing visible-depth rings', () => {
  const nodes = [node('agora')];
  for (let m = 0; m < 3; m++) {
    nodes.push(node(`market${m}`, 'agora'));
    for (let p = 0; p < 5; p++) {
      nodes.push(node(`pane${m}-${p}`, `market${m}`));
      for (let s = 0; s < 2; s++) nodes.push(node(`tab${m}-${p}-${s}`, `pane${m}-${p}`));
    }
  }
  radial(nodes);
  const byId = new Map(nodes.map(n => [n.id, n]));
  const root = nodes[0];
  for (const n of nodes.slice(1)) {
    const parent = byId.get(n.parent);
    assert.ok(Math.hypot(...vector(n, root)) > Math.hypot(...vector(parent, root)));
    if (parent === root) continue;
    const p = vector(parent, root), delta = vector(n, parent);
    assert.ok(p[0] * delta[0] + p[1] * delta[1] > 0, `${n.id} should point outward`);
    const angle = Math.atan2(...vector(n, root).reverse());
    const market = byId.get(n.id.startsWith('pane') ? n.parent : parent.parent);
    const centre = Math.atan2(...vector(market, root).reverse());
    const difference = Math.atan2(Math.sin(angle - centre), Math.cos(angle - centre));
    assert.ok(Math.abs(difference) < Math.PI / 3);
  }
  for (let i = 1; i < nodes.length; i++) for (let j = i + 1; j < nodes.length; j++) {
    assert.ok(Math.hypot(...vector(nodes[i], nodes[j])) >= 71.999);
  }
});

test('disconnected roots stack in sidebar order with room between their bounds', () => {
  const nodes = [node('a'), node('a1', 'a'), node('a2', 'a'), node('b'), node('c'), node('c1', 'c')];
  radial(nodes);
  const bounds = groups => [Math.min(...groups.map(n => n.targetY)), Math.max(...groups.map(n => n.targetY))];
  const [a, b, c] = [bounds(nodes.slice(0, 3)), bounds(nodes.slice(3, 4)), bounds(nodes.slice(4))];
  near(b[0] - a[1], 100); near(c[0] - b[1], 100);
});

test('renames and waiting statuses do not reshuffle targets; replaced models leave no stale state', () => {
  const nodes = [node('a'), node('a1', 'a'), node('a2', 'a')];
  radial(nodes);
  const before = nodes.map(n => [n.targetX, n.targetY]);
  nodes.forEach(n => { n.label = 'renamed'; n.waiting = true; });
  radial(nodes);
  assert.deepEqual(nodes.map(n => [n.targetX, n.targetY]), before);
  const replacement = [node('new')];
  radial(replacement);
  near(replacement[0].targetX, 0); near(replacement[0].targetY, 0);
  assert.deepEqual(radial([]), []);
});
