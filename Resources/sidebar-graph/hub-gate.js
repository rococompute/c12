// Holds edge avoidance off while the hierarchy's hubs (groups and workspaces)
// travel to their radial places. Edges act as walls: a hub still on its way
// snags on another branch's edges and leaves a mesh to untangle by hand.
// Avoidance stays off until every unpinned hub is centred (near its target),
// has stopped moving, or MAX_HOLD ticks pass, then eases back in over RAMP
// ticks. Only a new layout or a dropped hub starts a hold (hold()), so the
// gate never flaps while avoidance itself jostles a settled graph.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.c12HubGate = factory();
})(typeof globalThis === "object" ? globalThis : this, function () {
  "use strict";

  var CENTRED = 12;     // graph units from its target that count as centred
  var SETTLED = 0.05;   // a hub this slow has gone as far as it will
  var MIN_HOLD = 5;     // ticks before stillness counts (new nodes start at rest)
  var MAX_HOLD = 90;    // the longest avoidance stays off
  var RAMP = 30;        // ticks to ease avoidance back to full strength

  return function (isHub) {
    var held = 0;
    var opened = RAMP; // ticks since avoidance came back; < 0 while held off
    var onopen = null; // told when avoidance comes back, to leave it time to act

    // The farthest unpinned hub from its target, and the fastest one.
    function measure(nodes) {
      var far = 0, fast = 0;
      nodes.forEach(function (node) {
        if (!isHub(node) || node.fx != null || node.fy != null) return;
        if (!Number.isFinite(node.targetX) || !Number.isFinite(node.targetY)) return;
        far = Math.max(far, Math.hypot(node.x - node.targetX, node.y - node.targetY));
        fast = Math.max(fast, Math.hypot(node.vx || 0, node.vy || 0));
      });
      return { far: far, fast: fast };
    }

    // Edge avoidance's strength this tick, from 0 (held off) to 1.
    function scale(nodes) {
      if (opened < 0) {
        held++;
        var spread = measure(nodes);
        if (spread.far > CENTRED && !(held >= MIN_HOLD && spread.fast < SETTLED) && held < MAX_HOLD) return 0;
        opened = 0;
        if (onopen) onopen();
      }
      if (opened < RAMP) opened++;
      return opened / RAMP;
    }

    // A new layout or a dropped hub: hold avoidance off if any hub is away
    // from its place.
    scale.hold = function (nodes) {
      if (measure(nodes).far > CENTRED) { opened = -1; held = 0; }
      return scale;
    };
    scale.holding = function () { return opened < 0; };
    scale.onopen = function (fn) { onopen = fn; return scale; };
    return scale;
  };
});
