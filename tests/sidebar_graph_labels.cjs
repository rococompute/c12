// Roots and leaves keep their labels. Nodes between them are hover-only.
const assert = require('assert');
const model = require('../Resources/sidebar-graph/graph.js');
const d3 = { interpolateRgb: () => () => '#fff' };
const theme = { muted: '#888', accent: '#a7c080', waiting: '#a7c080', done: '#dbbc7f' };

const surface = (id, title) => ({ id, title, type: 'terminal' });
const pane = (id, surfaces) => ({ id, surfaces });
const workspace = (id, panes) => ({ id, kind: 'workspace', title: id, panes });
const hidden = node => assert.equal(node.labelOnHover, true, node.id);
const shown = node => assert.equal(node.labelOnHover, false, node.id);

const grouped = model({
  items: [{
    kind: 'group', id: 'agora', name: 'Agora', isAgora: true,
    members: [
      workspace('market', [pane('agent', [surface('term', 'grok'), surface('plan', 'PLAN.md')])]),
      workspace('idle', []),
    ],
  }],
}, theme, d3);
const byId = Object.fromEntries(grouped.nodes.map(node => [node.id, node]));
shown(byId.agora);
hidden(byId.market);
hidden(byId.agent);
shown(byId.term);
shown(byId.plan);
shown(byId.idle);

const loose = model({
  items: [workspace('notes', [pane('page', [surface('doc', 'Notes')])])],
}, theme, d3);
const looseById = Object.fromEntries(loose.nodes.map(node => [node.id, node]));
shown(looseById.notes);
shown(looseById.page);

const branched = model({
  items: [workspace('notes', [pane('page', [surface('doc', 'Notes'), surface('extra', 'More')])])],
}, theme, d3);
const branchedById = Object.fromEntries(branched.nodes.map(node => [node.id, node]));
shown(branchedById.notes);
hidden(branchedById.page);
shown(branchedById.doc);
shown(branchedById.extra);

const sole = model({
  items: [{
    kind: 'group', id: 'desk', name: 'Desk',
    members: [workspace('only', [pane('agent', [surface('a', 'one'), surface('b', 'two')])])],
  }],
}, theme, d3);
const soleById = Object.fromEntries(sole.nodes.map(node => [node.id, node]));
assert.equal(soleById.only, undefined);
shown(soleById.desk);
hidden(soleById.agent);
shown(soleById.a);
shown(soleById.b);

const orchestrator = model({
  items: [{ kind: 'group', id: 'registry', name: 'Studio', isAgora: true,
    members: [{ ...workspace('captain', [pane('agent', [surface('sh', 'sh')])]),
      orchestrator: true, title: 'captain · orchestrator on windows · running on runner' }] }],
}, theme, d3).nodes.find(node => node.id === 'captain');
hidden(orchestrator);
assert.ok(orchestrator.label.includes('running on runner'));

const registry = (id, expanded) => ({
  kind: 'group', id, isAgora: true, members: [],
  databases: [{ database: { id: id + '/databases/notes', name: 'notes' },
                expanded, tables: ['messages', 'requests'] }]
});
const databasePayload = { items: [registry('primary', false), registry('private', true)] };
const privateID = 'private/databases/notes';
const dbGraph = model(databasePayload, theme, d3, privateID);
const dbs = dbGraph.nodes.filter(n => n.kind === 'database');
assert.deepEqual(dbs.map(n => n.parent), ['primary', 'private']);
assert(dbs.every(n => n.fillColor === '#DBBC7F'));
assert.deepEqual(dbs.map(n => n.outlined), [false, true]); // closed, open
const closedID = 'primary/databases/notes'; // selected, but closed: no outline
assert.equal(model(databasePayload, theme, d3, closedID).nodes.find(n => n.id === closedID).outlined, false);
shown(dbs[0]);  // Collapsed database is a visible leaf.
hidden(dbs[1]); // Expanded database has table children.
assert(dbs[1].ring);
const tables = dbGraph.nodes.filter(n => n.kind === 'table');
assert.deepEqual(tables.map(n => n.label), ['messages', 'requests']);
assert(tables.every(n => n.parent === privateID));
tables.forEach(shown);
assert(tables.every(n => n.fillColor === '#DBBC7F'));
const selectedTable = model(databasePayload, theme, d3, tables[0].id).nodes.find(n => n.id === tables[0].id);
assert(selectedTable.ring && selectedTable.outlined);
assert.equal(selectedTable.fillColor, '#DBBC7F');

console.log('sidebar graph labels: roots and leaves stay visible');
