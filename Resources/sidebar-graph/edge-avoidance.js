// Soft segment constraints for the sidebar's straight edges. Like forceCollide,
// this changes velocities, not graph topology or the pointer's pinned position.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory;
  else root.c12ForceEdgeAvoidance = factory;
})(typeof globalThis === "object" ? globalThis : this, function (d3) {
  "use strict";

  var nodes = [], links = [];
  // Strength from 0 to 1 each tick (hub-gate.js holds it off while hubs move).
  var gate = function () { return 1; };
  var GAP = 4, MAX_PUSH = 8, STRENGTH = 0.7, EPSILON = 1e-8;

  function force() {
    if (!links.length) return;
    var strength = gate(nodes);
    if (!(strength > 0)) return;
    var points = new Map();
    var maxRadius = 0;
    nodes.forEach(function (node) {
      var point = {
        node: node,
        x: node.fx == null ? node.x + node.vx : node.fx,
        y: node.fy == null ? node.y + node.vy : node.fy,
        radius: node.r || 0, degree: 0,
        dx: 0, dy: 0
      };
      points.set(node, point);
      maxRadius = Math.max(maxRadius, point.radius);
    });
    var tree = d3.quadtree(Array.from(points.values()), function (p) { return p.x; }, function (p) { return p.y; });
    var segments = links.map(function (link) {
      var a = points.get(link.source), b = points.get(link.target);
      a.degree++; b.degree++;
      return { a: a, b: b, x0: Math.min(a.x, b.x), x1: Math.max(a.x, b.x),
        y0: Math.min(a.y, b.y), y1: Math.max(a.y, b.y) };
    });

    // An endpoint can be far from the other segment even when the two edges
    // cross. Move a movable endpoint toward its partner's side, preferring leaves.
    // Sorting by the left bound avoids testing pairs separated on the x axis.
    segments.sort(function (a, b) { return a.x0 - b.x0; });
    segments.forEach(function (a, i) {
      for (var j = i + 1; j < segments.length && segments[j].x0 <= a.x1; j++) {
        var b = segments[j];
        if (a.y0 > b.y1 || b.y0 > a.y1 ||
            a.a === b.a || a.a === b.b || a.b === b.a || a.b === b.b) continue;
        if (crosses(a, b)) untangle(a, b);
      }
    });

    // Clearance yields to the chosen crossing correction for the same pair.
    // Otherwise the two pushes can cancel and trap an endpoint on the line.
    // Query only nearby nodes; an edge's own endpoints must touch it.
    segments.forEach(function (edge) {
      var pad = maxRadius + GAP;
      tree.visit(function (quad, x0, y0, x1, y1) {
        if (x0 > edge.x1 + pad || x1 < edge.x0 - pad ||
            y0 > edge.y1 + pad || y1 < edge.y0 - pad) return true;
        if (!quad.length) {
          do {
            var p = quad.data;
            if (p !== edge.a && p !== edge.b && !(edge.untangling && edge.untangling.has(p))) repelNode(p, edge);
          } while ((quad = quad.next));
        }
        return false;
      });
    });

    points.forEach(function (p) {
      var amount = Math.hypot(p.dx, p.dy);
      var scale = (amount > MAX_PUSH ? MAX_PUSH / amount : 1) * strength;
      if (p.node.fx == null) p.node.vx += p.dx * scale;
      if (p.node.fy == null) p.node.vy += p.dy * scale;
    });
  }

  function projection(p, edge) {
    var x = edge.b.x - edge.a.x, y = edge.b.y - edge.a.y;
    var length2 = x * x + y * y;
    if (length2 < EPSILON) return null;
    var t = Math.max(0, Math.min(1, ((p.x - edge.a.x) * x + (p.y - edge.a.y) * y) / length2));
    return { x: edge.a.x + x * t, y: edge.a.y + y * t, t: t, length: Math.sqrt(length2) };
  }

  function mobility(p, nx, ny) {
    return (p.node.fx == null ? nx * nx : 0) + (p.node.fy == null ? ny * ny : 0);
  }

  // Spread the reaction over the edge's endpoints, respecting axis-level pins.
  function separate(p, edge, t, nx, ny, distance) {
    var wa = 1 - t, wb = t;
    var mass = mobility(p, nx, ny) + wa * wa * mobility(edge.a, nx, ny) + wb * wb * mobility(edge.b, nx, ny);
    if (mass < EPSILON) return;
    var push = Math.min(MAX_PUSH, distance * STRENGTH) / mass;
    move(p, nx * push, ny * push);
    move(edge.a, -nx * push * wa, -ny * push * wa);
    move(edge.b, -nx * push * wb, -ny * push * wb);
  }

  function move(p, x, y) {
    if (p.node.fx == null) p.dx += x;
    if (p.node.fy == null) p.dy += y;
  }

  function repelNode(p, edge) {
    var q = projection(p, edge);
    if (!q) return; // Coincident endpoints have no segment to collide with.
    var x = p.x - q.x, y = p.y - q.y, distance = Math.hypot(x, y);
    var clearance = p.radius + GAP;
    if (distance >= clearance) return;
    if (distance < EPSILON) {
      // A deterministic perpendicular breaks exact collinearity without jitter.
      x = -(edge.b.y - edge.a.y) / q.length;
      y = (edge.b.x - edge.a.x) / q.length;
    } else {
      x /= distance; y /= distance;
    }
    separate(p, edge, q.t, x, y, clearance - distance);
  }

  function side(p, edge) {
    return (edge.b.x - edge.a.x) * (p.y - edge.a.y) - (edge.b.y - edge.a.y) * (p.x - edge.a.x);
  }

  function crosses(a, b) {
    return side(a.a, b) * side(a.b, b) < -EPSILON && side(b.a, a) * side(b.b, a) < -EPSILON;
  }

  function untangle(a, b) {
    var best = null;
    function candidate(p, partner, edge) {
      var q = projection(p, edge);
      if (!q) return;
      var sign = side(partner, edge) > 0 ? 1 : -1;
      var nx = -(edge.b.y - edge.a.y) / q.length * sign;
      var ny = (edge.b.x - edge.a.x) / q.length * sign;
      var mass = mobility(p, nx, ny) + (1 - q.t) * (1 - q.t) * mobility(edge.a, nx, ny) + q.t * q.t * mobility(edge.b, nx, ny);
      if (mass < EPSILON) return;
      var distance = p.radius + GAP - ((p.x - q.x) * nx + (p.y - q.y) * ny);
      var cost = distance / Math.sqrt(mass);
      // Prefer leaves over branch points. Moving a hub across one edge can
      // make its other child cross it, then move the hub straight back again.
      if (!best || p.degree < best.p.degree || (p.degree === best.p.degree && cost < best.cost)) {
        best = { p: p, edge: edge, t: q.t, nx: nx, ny: ny, distance: distance, cost: cost };
      }
    }
    candidate(a.a, a.b, b); candidate(a.b, a.a, b);
    candidate(b.a, b.b, a); candidate(b.b, b.a, a);
    if (best) {
      if (!best.edge.untangling) best.edge.untangling = new Set();
      best.edge.untangling.add(best.p);
      separate(best.p, best.edge, best.t, best.nx, best.ny, best.distance);
    }
  }

  force.initialize = function (value) { nodes = value; };
  // Set after forceLink has resolved source/target IDs to node objects.
  force.links = function (value) { links = value; return force; };
  force.scale = function (value) {
    gate = typeof value === "function" ? value : function () { return value; };
    return force;
  };
  return force;
});
