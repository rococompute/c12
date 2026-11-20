const { test } = require('node:test');
const assert = require('node:assert/strict');
const d3 = require('../Resources/sidebar-graph/vendor/d3.min.js');
const edgeAvoidance = require('../Resources/sidebar-graph/edge-avoidance.js');

function node(x, y, extra = {}) { return { x, y, r: 6, ...extra }; }
function edge(a, b) { return { source: a, target: b }; }
function layout(nodes, links, ticks = 300) {
  const avoidance = edgeAvoidance(d3).links(links);
  const simulation = d3.forceSimulation(nodes).stop().force('avoidance', avoidance);
  simulation.tick(ticks);
  nodes.forEach(n => assert.ok([n.x, n.y, n.vx, n.vy].every(Number.isFinite)));
  return { simulation, avoidance };
}
function distance(p, e) {
  const a = e.source, b = e.target;
  const dx = b.x - a.x, dy = b.y - a.y;
  const t = Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / (dx * dx + dy * dy)));
  return Math.hypot(p.x - a.x - t * dx, p.y - a.y - t * dy);
}
function side(p, e) {
  const a = e.source, b = e.target;
  return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
}
function crosses(a, b) {
  return side(a.source, b) * side(a.target, b) < 0 && side(b.source, a) * side(b.target, a) < 0;
}

test('an unrelated node clears an edge interior, including exact collinearity', () => {
  for (const y of [0, 2, -2]) {
    const a = node(-40, 0, { fx: -40, fy: 0 }), b = node(40, 0, { fx: 40, fy: 0 }), p = node(0, y);
    const link = edge(a, b);
    layout([a, b, p], [link]);
    assert.ok(distance(p, link) >= p.r + 3.9);
    assert.equal(a.x, -40); assert.equal(b.x, 40);
  }
});

test('an edge moves away from a pinned unrelated node', () => {
  const a = node(-40, 0), b = node(40, 0), p = node(0, 0, { fx: 0, fy: 0 });
  const link = edge(a, b);
  layout([a, b, p], [link]);
  assert.ok(distance(p, link) >= p.r + 3.9);
  assert.equal(p.x, 0); assert.equal(p.y, 0);
});

test('two crossing edges untangle instead of only colliding at endpoints', () => {
  for (const offset of [-15, 0, 15]) {
    const nodes = [node(-40, 0), node(40, 0), node(offset, -40), node(offset, 40)];
    const links = [edge(nodes[0], nodes[1]), edge(nodes[2], nodes[3])];
    assert.ok(crosses(...links));
    layout(nodes, links);
    assert.ok(!crosses(...links));
  }
});

test('a branch point does not get trapped on a sibling edge during startup', () => {
  // Six-node first-mount layout: a parent with three children, one with two
  // children of its own. Clearance and greedy hub untangling used to cancel.
  const nodes = [[80.14048, -25.89793], [44.2959, -2.8800], [14.6633, -31.5046],
    [57.9963, 35.9754], [7.9452, 20.4628], [49.8326, -70.3486]]
    .map(([x, y], i) => node(x, y, { r: i === 0 ? 4 : i === 2 || i === 3 ? 8 : 6 }));
  const links = [[0, 1], [1, 2], [1, 3], [0, 4], [0, 5]]
    .map(([a, b]) => edge(nodes[a], nodes[b]));
  layout(nodes, links);
  for (const p of nodes) for (const link of links) {
    if (p !== link.source && p !== link.target) assert.ok(distance(p, link) >= p.r + 3.9);
  }
});

test('a crossing clears a completely pinned edge', () => {
  const nodes = [node(-40, 0, { fx: -40, fy: 0 }), node(40, 0, { fx: 40, fy: 0 }), node(0, -40), node(0, 40)];
  const links = [edge(nodes[0], nodes[1]), edge(nodes[2], nodes[3])];
  layout(nodes, links);
  assert.ok(!crosses(...links));
  assert.deepEqual(nodes.slice(0, 2).map(n => [n.x, n.y]), [[-40, 0], [40, 0]]);
});

test('near-parallel edges gain clearance', () => {
  const nodes = [node(-40, 0), node(40, 0), node(-30, 2), node(30, 2)];
  const links = [edge(nodes[0], nodes[1]), edge(nodes[2], nodes[3])];
  layout(nodes, links);
  assert.ok(distance(nodes[2], links[0]) >= nodes[2].r + 3.9);
  assert.ok(distance(nodes[3], links[0]) >= nodes[3].r + 3.9);
});

test('edges can meet at their shared endpoint without repulsion', () => {
  const nodes = [node(0, 0), node(-40, 40), node(40, 40)];
  const before = nodes.map(n => [n.x, n.y]);
  layout(nodes, [edge(nodes[0], nodes[1]), edge(nodes[0], nodes[2])]);
  assert.deepEqual(nodes.map(n => [n.x, n.y]), before);
});

test('axis-level pins are preserved', () => {
  const a = node(-40, 0, { fx: -40, fy: 0 }), b = node(40, 0, { fx: 40, fy: 0 }), p = node(0, 0, { fx: 0 });
  const link = edge(a, b);
  layout([a, b, p], [link]);
  assert.equal(p.x, 0);
  assert.ok(distance(p, link) >= p.r + 3.9);
});

test('impossible fixed crossings and zero-length edges stay finite', () => {
  const nodes = [[-40, 0], [40, 0], [0, -40], [0, 40], [0, 0], [0, 0]]
    .map(([x, y]) => node(x, y, { fx: x, fy: y }));
  layout(nodes, [edge(nodes[0], nodes[1]), edge(nodes[2], nodes[3]), edge(nodes[4], nodes[5])]);
  assert.deepEqual(nodes.map(n => [n.x, n.y]), nodes.map(n => [n.fx, n.fy]));
});

test('replacing and clearing the model discards old edge constraints', () => {
  const oldNodes = [node(-40, 0), node(40, 0), node(0, 0)];
  const { simulation, avoidance } = layout(oldNodes, [edge(oldNodes[0], oldNodes[1])]);
  const newNodes = [node(100, 100), node(120, 120)];
  const before = newNodes.map(n => [n.x, n.y]);
  simulation.nodes(newNodes);
  avoidance.links([]);
  simulation.tick(10);
  assert.deepEqual(newNodes.map(n => [n.x, n.y]), before);
  simulation.nodes([]);
  simulation.tick();
});
