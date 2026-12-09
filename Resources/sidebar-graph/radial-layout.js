// Visible hierarchy -> stable radial targets. Physics may yield around these
// targets for collision avoidance and dragging, without erasing the hierarchy.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.c12RadialLayout = factory();
})(typeof globalThis === "object" ? globalThis : this, function () {
  "use strict";

  var TURN = 2 * Math.PI;
  var RING_GAP = 88, SIBLING_GAP = 72;

  return function (nodes, nodeClearance) {
    var byId = new Map(nodes.map(function (node) {
      return [node.id, { node: node, children: [] }];
    }));
    var roots = [];
    byId.forEach(function (entry) {
      var parent = byId.get(entry.node.parent);
      if (parent) parent.children.push(entry);
      else roots.push(entry);
    });

    // The managed Agora group anchors twelve o’clock regardless of its sidebar number.
    var agoraIndex = roots.findIndex(function (entry) { return entry.node.isAgora; });
    if (agoraIndex > 0) roots.unshift(roots.splice(agoraIndex, 1)[0]);

    // A layout-only common centre, never a rendered node or an extra edge.
    // One root sits at the centre; several roots share a compact inner ring
    // and equal sectors. All descendants expand around this same origin.
    var rings = [];
    var rootSector = TURN / Math.max(1, roots.length);
    // Tab order reads left to right on a subgraph pointing up or down and top
    // to bottom on one pointing sideways. Measured counterclockwise from
    // straight up, a subgraph in (0, 180] degrees lays its children out
    // counterclockwise; one in (180, 360) or exactly up lays them out
    // clockwise. Screen y grows downward, so a growing angle turns clockwise.
    // The whole subgraph keeps its top node's winding, so leaves stay in tab
    // order around the ring even where a branch crosses straight down.
    function counterclockwise(angle) {
      var fromUp = ((-Math.PI / 2 - angle) % TURN + TURN) % TURN;
      return fromUp > 1e-9 && fromUp <= Math.PI + 1e-9;
    }
    function visit(entry, depth, angle, sector, ccw) {
      entry.angle = angle;
      (rings[depth] || (rings[depth] = [])).push(entry);
      var children = entry.children;
      var atCentre = roots.length === 1 && depth === 0 && !entry.node.isAgora;
      var fan = atCentre ? TURN : Math.min(sector, TURN / 3);
      var step = fan / Math.max(1, children.length);
      children.forEach(function (child, index) {
        var childAngle = atCentre ? -Math.PI / 2 - index * step :
          ccw ? angle + fan / 2 - (index + 0.5) * step :
          angle - fan / 2 + (index + 0.5) * step;
        visit(child, depth + 1, childAngle, step, atCentre ? counterclockwise(childAngle) : ccw);
      });
    }
    // Siblings around the centre start straight up and continue
    // counterclockwise, so the item after the first sits on the left.
    roots.forEach(function (root, index) {
      var angle = -Math.PI / 2 - index * rootSector;
      visit(root, 0, angle, rootSector, counterclockwise(angle));
    });

    var rootOffset = roots.length > 1 ? 0.5 : 0;
    var ringStep = RING_GAP;
    rings.forEach(function (ring, depth) {
      // Expand the ring spacing across the entire forest to accommodate its
      // most crowded generation. Uniform steps keep the central generations
      // from bunching together beneath a very large outer ring.
      var angles = ring.map(function (entry) {
        return (entry.angle % TURN + TURN) % TURN;
      }).sort(function (a, b) { return a - b; });
      if (angles.length > 1) angles.forEach(function (angle, index) {
        var next = angles[(index + 1) % angles.length];
        var gap = (next - angle + TURN) % TURN;
        ringStep = Math.max(ringStep, SIBLING_GAP / (2 * Math.sin(gap / 2)) / (depth + rootOffset));
      });
    });
    rings.forEach(function (ring, depth) {
      var radius = ringStep * (depth + rootOffset);
      ring.forEach(function (entry) {
        entry.node.targetX = radius * Math.cos(entry.angle);
        entry.node.targetY = radius * Math.sin(entry.angle);
      });
    });

    // Pantheon stars use one agent-edge length and a half-length plan edge.
    // Work from each parent's actual target position, not the common origin:
    // subtracting half a ring would give the wrong ratio off-centre. Preserve
    // each branch's direction and leave unrelated children on their rings.
    var clearance = nodeClearance || function (node) { return node.r || 0; };
    byId.forEach(function (parent) {
      var markets = new Map();
      parent.children.forEach(function (child) {
        var node = child.node;
        if (!node.pantheonMarket || (node.pantheonRole !== "agent" && node.pantheonRole !== "plan")) return;
        var market = markets.get(node.pantheonMarket);
        if (!market) { market = { agent: [], plan: [] }; markets.set(node.pantheonMarket, market); }
        market[node.pantheonRole].push(node);
      });
      markets.forEach(function (market) {
        if (!market.agent.length || !market.plan.length) return;
        var p = parent.node;
        var length = Math.max.apply(null, market.agent.map(function (agent) {
          return Math.hypot(agent.targetX - p.targetX, agent.targetY - p.targetY);
        }));
        market.plan.forEach(function (plan) {
          length = Math.max(length, 2 * (clearance(p) + clearance(plan) + 4));
        });
        market.agent.concat(market.plan).forEach(function (node) {
          var dx = node.targetX - p.targetX, dy = node.targetY - p.targetY;
          var distance = Math.hypot(dx, dy);
          if (!distance) return;
          var scale = length * (node.pantheonRole === "plan" ? 0.5 : 1) / distance;
          node.targetX = p.targetX + dx * scale;
          node.targetY = p.targetY + dy * scale;
        });
      });
    });
    return nodes;
  };
});
