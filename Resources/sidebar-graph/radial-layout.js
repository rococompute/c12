// Visible hierarchy -> stable radial targets. Physics may yield around these
// targets for collision avoidance and dragging, without erasing the hierarchy.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.c12RadialLayout = factory();
})(typeof globalThis === "object" ? globalThis : this, function () {
  "use strict";

  var TURN = 2 * Math.PI;
  var RING_GAP = 88, SIBLING_GAP = 72, CLUSTER_GAP = 100;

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

    var clusters = roots.map(function (root) {
      var rings = [], members = [];
      function visit(entry, depth, angle, sector) {
        entry.depth = depth;
        entry.angle = angle;
        members.push(entry);
        (rings[depth] || (rings[depth] = [])).push(entry);
        var children = entry.children;
        // Only the centre spreads over a full circle. Descendants divide
        // their parent's angular sector and continue outwards, never wrapping
        // back around the parent as another independent circular cluster.
        var fan = depth === 0 ? TURN : Math.min(sector, TURN / 3);
        var step = fan / Math.max(1, children.length);
        children.forEach(function (child, index) {
          var childAngle = depth === 0 ? -Math.PI / 2 + index * step :
            angle - fan / 2 + (index + 0.5) * step;
          visit(child, depth + 1, childAngle, step);
        });
      }
      visit(root, 0, 0, TURN);

      var radius = 0;
      rings.forEach(function (ring, depth) {
        if (depth) {
          radius += RING_GAP;
          // Expand crowded rings, rather than bunching siblings or giving
          // large subtrees more of the root's circle than small subtrees.
          var angles = ring.map(function (entry) {
            return (entry.angle % TURN + TURN) % TURN;
          }).sort(function (a, b) { return a - b; });
          if (angles.length > 1) angles.forEach(function (angle, index) {
            var next = angles[(index + 1) % angles.length];
            var gap = (next - angle + TURN) % TURN;
            radius = Math.max(radius, SIBLING_GAP / (2 * Math.sin(gap / 2)));
          });
        }
        ring.forEach(function (entry) {
          entry.node.targetX = radius * Math.cos(entry.angle);
          entry.node.targetY = radius * Math.sin(entry.angle);
        });
      });
      return {
        members: members,
        top: Math.min.apply(null, members.map(function (e) { return e.node.targetY; })),
        bottom: Math.max.apply(null, members.map(function (e) { return e.node.targetY; }))
      };
    });

    // Disconnected groups/workspaces keep separate centres, in sidebar order.
    // Stack their actual bounds so an ungrouped terminal cannot sit inside an
    // Agora market's branches. Resizing only changes the camera, not the tree.
    var bottom = 0;
    clusters.forEach(function (cluster, index) {
      cluster.offset = index ? bottom + CLUSTER_GAP - cluster.top : -cluster.top;
      bottom = cluster.bottom + cluster.offset;
    });
    clusters.forEach(function (cluster) {
      cluster.members.forEach(function (entry) {
        entry.node.targetY += cluster.offset - bottom / 2;
      });
    });
    return nodes;
  };
});
