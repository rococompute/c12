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
        near((angles[i] - angles[next] + Math.PI * 2) % (Math.PI * 2), Math.PI * 2 / count);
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

test('disconnected roots share a central ring and their descendants expand outward', () => {
  for (const count of [2, 3, 7]) {
    const nodes = [];
    for (let r = 0; r < count; r++) {
      nodes.push(node(`root${r}`));
      for (let c = 0; c <= r; c++) {
        nodes.push(node(`child${r}-${c}`, `root${r}`));
        nodes.push(node(`leaf${r}-${c}`, `child${r}-${c}`));
      }
    }
    radial(nodes);
    const roots = nodes.filter(n => !n.parent);
    const byId = new Map(nodes.map(n => [n.id, n]));
    const radius = Math.hypot(roots[0].targetX, roots[0].targetY);
    near(roots.reduce((sum, r) => sum + r.targetX, 0), 0);
    near(roots.reduce((sum, r) => sum + r.targetY, 0), 0);
    roots.forEach((r, i) => {
      near(Math.hypot(r.targetX, r.targetY), radius);
      const next = roots[(i + 1) % count];
      const angle = n => Math.atan2(n.targetY, n.targetX);
      near((angle(r) - angle(next) + Math.PI * 2) % (Math.PI * 2), Math.PI * 2 / count);
      assert.ok(Math.hypot(...vector(r, next)) >= 71.999);
    });
    for (const n of nodes.filter(n => n.parent)) {
      const parent = byId.get(n.parent);
      assert.ok(Math.hypot(n.targetX, n.targetY) > Math.hypot(parent.targetX, parent.targetY));
      const p = [parent.targetX, parent.targetY], delta = vector(n, parent);
      assert.ok(p[0] * delta[0] + p[1] * delta[1] > 0);
    }
  }
});

test('an asymmetric single tree keeps its actual root at the common origin', () => {
  const nodes = [node('root'), node('child', 'root'), node('grandchild', 'child')];
  radial(nodes);
  near(nodes[0].targetX, 0); near(nodes[0].targetY, 0);
  assert.ok(nodes[1].targetY < 0 && nodes[2].targetY < nodes[1].targetY);
});

test('each Pantheon plan edge is half its agent edges, including off-centre markets', () => {
  for (const marketCount of [1, 2, 3]) {
    const nodes = [node('agora'), node('home')];
    for (let m = 0; m < marketCount; m++) {
      const id = `market${m}`;
      nodes.push(node(id, 'agora'));
      nodes.push({ ...node(`plan${m}`, id), pantheonMarket: id, pantheonRole: 'plan', r: 12 });
      for (let a = 0; a < 4; a++) nodes.push({ ...node(`agent${m}-${a}`, id), pantheonMarket: id, pantheonRole: 'agent', r: 12 });
      nodes.push(node(`notes${m}`, id));
    }
    const ordinary = structuredClone(nodes).map(n => { delete n.pantheonRole; return n; });
    radial(ordinary);
    const before = new Map(ordinary.map(n => [n.id, n]));
    radial(nodes, n => n.r ? 35 : 45);
    for (let m = 0; m < marketCount; m++) {
      const parent = nodes.find(n => n.id === `market${m}`);
      const plan = nodes.find(n => n.id === `plan${m}`);
      const planLength = Math.hypot(...vector(plan, parent));
      assert.ok(planLength >= 84 - 1e-7, 'plan must clear parent and label collision radii');
      for (const agent of nodes.filter(n => n.pantheonMarket === parent.id && n.pantheonRole === 'agent')) {
        near(Math.hypot(...vector(agent, parent)), planLength * 2);
      }
      for (const id of [parent.id, `notes${m}`]) {
        const now = nodes.find(n => n.id === id), old = before.get(id);
        near(now.targetX, old.targetX); near(now.targetY, old.targetY);
      }
    }
  }
});

test('plan-like nodes without agent siblings keep their ordinary ring targets', () => {
  const nodes = [node('root'), { ...node('plan', 'root'), pantheonMarket: 'm', pantheonRole: 'plan' }, node('other', 'root')];
  const ordinary = structuredClone(nodes).map(n => { delete n.pantheonRole; return n; });
  radial(nodes); radial(ordinary);
  assert.deepEqual(nodes.map(n => [n.targetX, n.targetY]), ordinary.map(n => [n.targetX, n.targetY]));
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

test('tabs read left to right on up and down subgraphs and top to bottom on side ones', () => {
  // Four directions, as separate roots on the shared ring and as children of
  // one centred root. Index 0 is up; the rest follow counterclockwise: left,
  // down, right. Both side directions read top to bottom.
  const expect = [['targetX', 1], ['targetY', 1], ['targetX', 1], ['targetY', 1]];
  function check(nodes, tops, label) {
    radial(nodes);
    tops.forEach((top, direction) => {
      const tabs = nodes.filter(n => n.parent === top);
      const [axis, sign] = expect[direction];
      for (let i = 1; i < tabs.length; i++) {
        assert.ok(sign * (tabs[i][axis] - tabs[i - 1][axis]) > 0,
          `${label}: ${top} tab ${i} should follow tab ${i - 1} along ${axis}`);
      }
      // Grandchildren keep the same winding so every leaf stays in tab order.
      const leaves = tabs.flatMap(tab => nodes.filter(n => n.parent === tab.id));
      for (let i = 1; i < leaves.length; i++) {
        assert.ok(sign * (leaves[i][axis] - leaves[i - 1][axis]) > 0,
          `${label}: ${top} leaf ${i} should follow leaf ${i - 1} along ${axis}`);
      }
    });
  }
  for (const count of [2, 4]) {
    const nodes = [], tops = [];
    for (let r = 0; r < count; r++) {
      tops.push(`root${r}`);
      nodes.push(node(`root${r}`));
      for (let t = 0; t < 3; t++) {
        nodes.push(node(`tab${r}-${t}`, `root${r}`));
        for (let l = 0; l < 2; l++) nodes.push(node(`leaf${r}-${t}-${l}`, `tab${r}-${t}`));
      }
    }
    // With two roots the second points down, which reads like direction 2.
    check(nodes, count === 2 ? [tops[0], , tops[1]] : tops, `${count} roots`);
  }
  const nodes = [node('centre')], tops = [];
  for (let w = 0; w < 4; w++) {
    tops.push(`ws${w}`);
    nodes.push(node(`ws${w}`, 'centre'));
    for (let t = 0; t < 3; t++) {
      nodes.push(node(`tab${w}-${t}`, `ws${w}`));
      for (let l = 0; l < 2; l++) nodes.push(node(`leaf${w}-${t}-${l}`, `tab${w}-${t}`));
    }
  }
  check(nodes, tops, 'centred root');
});

test('the second sibling around the centre sits on the left, for roots and centred children', () => {
  for (const count of [3, 4, 5]) {
    const roots = Array.from({ length: count }, (_, i) => node(`r${i}`));
    radial(roots);
    near(roots[0].targetX, 0);
    assert.ok(roots[0].targetY < 0, 'the first root is straight up');
    assert.ok(roots[1].targetX < 0, `${count} roots: the second root should be on the left`);
    assert.ok(roots[count - 1].targetX > 0, `${count} roots: the last root should be on the right`);
    const centred = [node('centre'), ...Array.from({ length: count }, (_, i) => node(`c${i}`, 'centre'))];
    radial(centred);
    assert.ok(centred[1].targetY < 0 && Math.abs(centred[1].targetX) < 1e-7, 'the first child is straight up');
    assert.ok(centred[2].targetX < 0, `${count} children: the second child should be on the left`);
  }
});

test('Agora anchors twelve o’clock with regular roots counterclockwise and members clockwise', () => {
  for (const regularCount of [0, 1, 3, 8]) {
    const regular = Array.from({ length: regularCount }, (_, i) => node('ws' + i));
    const agora = { ...node('managed-group'), isAgora: true };
    const members = [node('backend', agora.id), node('thread', agora.id), node('market', agora.id)];
    radial([...regular, agora, ...members]);
    near(agora.targetX, 0);
    if (regularCount) assert.ok(agora.targetY < 0);
    regular.forEach((ws, i) => {
      const angle = -Math.PI / 2 - (i + 1) * 2 * Math.PI / (regularCount + 1);
      const radius = Math.hypot(ws.targetX, ws.targetY);
      near(ws.targetX, radius * Math.cos(angle));
      near(ws.targetY, radius * Math.sin(angle));
    });
    members.forEach((ws, i) => {
      assert.ok(ws.targetY < agora.targetY);
      if (i) assert.ok(ws.targetX > members[i - 1].targetX);
    });
  }
});
