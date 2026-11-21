// Visible hierarchy -> stable radial targets. Physics may yield around these
// targets for collision avoidance and dragging, without erasing the hierarchy.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.c12RadialLayout = factory();
})(typeof globalThis === "object" ? globalThis : this, function () {
  "use strict";

  var TURN = 2 * Math.PI;
  var RING_GAP = 88, SIBLING_GAP = 72;

  return function (nodes) {
    var byId = new Map(nodes.map(function (node) {
      return [node.id, { node: node, children: [] }];
    }));
    var roots = [];
    byId.forEach(function (entry) {
      var parent = byId.get(entry.node.parent);
      if (parent) parent.children.push(entry);
      else roots.push(entry);
    });

    // A layout-only common centre, never a rendered node or an extra edge.
    // One root sits at the centre; several roots share a compact inner ring
    // and equal sectors. All descendants expand around this same origin.
    var rings = [];
    var rootSector = TURN / Math.max(1, roots.length);
    function visit(entry, depth, angle, sector) {
      entry.angle = angle;
      (rings[depth] || (rings[depth] = [])).push(entry);
      var children = entry.children;
      var atCentre = roots.length === 1 && depth === 0;
      var fan = atCentre ? TURN : Math.min(sector, TURN / 3);
      var step = fan / Math.max(1, children.length);
      children.forEach(function (child, index) {
        var childAngle = atCentre ? -Math.PI / 2 + index * step :
          angle - fan / 2 + (index + 0.5) * step;
        visit(child, depth + 1, childAngle, step);
      });
    }
    roots.forEach(function (root, index) {
      visit(root, 0, -Math.PI / 2 + index * rootSector, rootSector);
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
    return nodes;
  };
});
