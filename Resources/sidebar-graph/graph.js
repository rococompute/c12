// c12 sidebar graph: the window's workspace groups and workspaces drawn with
// sigma.js. The app pushes the model with window.c12Graph.render(payload) and
// hears clicks through the "c12graph" message handler (SidebarGraphView.swift).
//
// payload = {
//   theme: { ink, muted, edge, accent, surface },
//   selectedId: "<workspace uuid>" | null,
//   items: [ { kind: "group", id, name, color, members: [{ id, title, color }] }
//          | { kind: "workspace", id, title, color } ]   // sidebar root order
// }
(function () {
  "use strict";

  var ROOT = "c12:root";
  var container = document.getElementById("graph");
  var empty = document.getElementById("empty");
  var graph = new graphology.Graph({ type: "undirected", multi: false });
  var theme = { ink: "#e6e6e6", muted: "#8a8a8a", edge: "#5a5a5a", accent: "#4f8cff", surface: "#1e1e1e" };
  var renderer = null;
  var lastPayload = null;

  function post(message) {
    var handlers = window.webkit && window.webkit.messageHandlers;
    if (handlers && handlers.c12graph) handlers.c12graph.postMessage(message);
  }

  var MAX_LABEL = 18;

  function shortLabel(label) {
    return label.length > MAX_LABEL ? label.slice(0, MAX_LABEL - 1) + "\u2026" : label;
  }

  // Labels sit centred under their nodes, so a narrow sidebar clips neither
  // side, and long names are shortened (the hover box shows the whole name).
  function drawLabel(context, data, settings) {
    if (!data.label) return;
    var size = settings.labelSize;
    context.font = settings.labelWeight + " " + size + "px " + settings.labelFont;
    context.fillStyle = data.labelColor || theme.ink;
    context.textAlign = "center";
    context.fillText(shortLabel(data.label), data.x, data.y + data.size + size + 2);
    context.textAlign = "left";
  }

  // A hovered or selected node's whole label on a box in the sidebar's own
  // colours (sigma's default box is white, which hides a light label).
  function drawHover(context, data, settings) {
    if (!data.label) return;
    var size = settings.labelSize;
    context.font = settings.labelWeight + " " + size + "px " + settings.labelFont;
    var width = context.measureText(data.label).width;
    var pad = 4;
    var canvasWidth = context.canvas.width / (window.devicePixelRatio || 1);
    var x = Math.max(pad + 2, Math.min(data.x - width / 2, canvasWidth - width - pad - 2));
    var top = data.y + data.size + 2;
    context.fillStyle = theme.surface;
    context.strokeStyle = theme.edge;
    context.lineWidth = 1;
    context.beginPath();
    if (context.roundRect) context.roundRect(x - pad, top, width + pad * 2, size + pad * 2, 4);
    else context.rect(x - pad, top, width + pad * 2, size + pad * 2);
    context.fill();
    context.stroke();
    context.fillStyle = theme.ink;
    context.fillText(data.label, x, top + pad + size - 2);
  }

  function ensureRenderer() {
    if (renderer) return renderer;
    renderer = new Sigma(graph, container, {
      allowInvalidContainer: true,
      renderEdgeLabels: false,
      labelFont: "-apple-system, BlinkMacSystemFont, sans-serif",
      labelSize: 11,
      labelWeight: "500",
      labelColor: { attribute: "labelColor" },
      labelRenderedSizeThreshold: 0,
      labelDensity: 1,
      labelGridCellSize: 50,
      stagePadding: 48,
      defaultEdgeColor: theme.edge,
      defaultDrawNodeLabel: drawLabel,
      defaultDrawNodeHover: drawHover,
      zIndex: true,
      minCameraRatio: 0.1,
      maxCameraRatio: 4
    });
    renderer.on("clickNode", function (event) {
      var attrs = graph.getNodeAttributes(event.node);
      if (attrs.kind === "group" || attrs.kind === "workspace") {
        post({ type: "select", kind: attrs.kind, id: event.node });
      }
    });
    // A double click on empty space fits the whole graph again.
    renderer.on("doubleClickStage", function (event) {
      event.preventSigmaDefault();
      renderer.getCamera().animatedReset({ duration: 200 });
    });
    renderer.on("enterNode", function () { container.style.cursor = "pointer"; });
    renderer.on("leaveNode", function () { container.style.cursor = ""; });
    return renderer;
  }

  // Radial tree: the window in the centre, its root items (groups and
  // ungrouped workspaces) on the first ring, each group's workspaces on the
  // second ring inside the group's sector. Sectors are sized by member count,
  // so the layout is stable: the same model always draws the same picture.
  // The rings are stretched to the sidebar's shape, which is usually tall.
  function layout(items) {
    var aspect = Math.max(1, Math.min(2.5, (container.clientHeight || 1) / (container.clientWidth || 1)));
    var weights = items.map(function (item) {
      return item.kind === "group" ? Math.max(1, item.members.length) : 1;
    });
    var total = weights.reduce(function (a, b) { return a + b; }, 0) || 1;
    var ring1 = 1;
    var ring2 = 2;
    var angle = -Math.PI / 2;
    var placed = [];
    items.forEach(function (item, index) {
      var sweep = (weights[index] / total) * Math.PI * 2;
      var mid = angle + sweep / 2;
      var entry = { item: item, x: Math.cos(mid) * ring1, y: Math.sin(mid) * ring1 * aspect, members: [] };
      if (item.kind === "group") {
        var n = item.members.length;
        item.members.forEach(function (member, i) {
          var a = n === 1 ? mid : angle + sweep * (i + 0.5) / n;
          entry.members.push({ member: member, x: Math.cos(a) * ring2, y: Math.sin(a) * ring2 * aspect });
        });
      }
      placed.push(entry);
      angle += sweep;
    });
    return placed;
  }

  function addWorkspace(id, title, color, x, y, selectedId) {
    var selected = id === selectedId;
    graph.addNode(id, {
      kind: "workspace",
      label: title || "Workspace",
      x: x,
      y: -y,
      size: selected ? 9 : 6,
      color: color || theme.muted,
      labelColor: theme.ink,
      highlighted: selected,
      zIndex: selected ? 2 : 1
    });
  }

  function render(payload) {
    lastPayload = payload;
    if (payload.theme) theme = Object.assign({}, theme, payload.theme);
    var items = payload.items || [];
    graph.clear();
    empty.hidden = items.length > 0;
    empty.style.color = theme.muted;
    if (items.length === 0) {
      ensureRenderer().refresh();
      return;
    }
    graph.addNode(ROOT, { kind: "root", label: null, x: 0, y: 0, size: 4, color: theme.edge, zIndex: 0 });
    layout(items).forEach(function (entry) {
      var item = entry.item;
      if (item.kind === "group") {
        graph.addNode(item.id, {
          kind: "group",
          label: item.name || "Group",
          x: entry.x,
          y: -entry.y,
          size: 11,
          color: item.color || theme.accent,
          labelColor: theme.ink,
          zIndex: 1
        });
        graph.addEdge(ROOT, item.id, { size: 1.5, color: theme.edge });
        entry.members.forEach(function (m) {
          addWorkspace(m.member.id, m.member.title, m.member.color || item.color, m.x, m.y, payload.selectedId);
          graph.addEdge(item.id, m.member.id, { size: 1, color: item.color || theme.edge });
        });
      } else {
        addWorkspace(item.id, item.title, item.color, entry.x, entry.y, payload.selectedId);
        graph.addEdge(ROOT, item.id, { size: 1, color: theme.edge });
      }
    });
    var r = ensureRenderer();
    r.setSetting("defaultEdgeColor", theme.edge);
    r.refresh();
  }

  window.c12Graph = {
    render: function (payload) {
      try {
        render(typeof payload === "string" ? JSON.parse(payload) : payload);
      } catch (error) {
        post({ type: "error", message: String(error && error.message || error) });
      }
    },
    resetCamera: function () {
      if (renderer) renderer.getCamera().animatedReset({ duration: 200 });
    },
    lastPayload: function () { return lastPayload; },
    // Where a node is drawn, in page pixels (for tests and automation).
    nodeViewportPosition: function (id) {
      if (!renderer || !graph.hasNode(id)) return null;
      var data = renderer.getNodeDisplayData(id);
      return data ? renderer.framedGraphToViewport({ x: data.x, y: data.y }) : null;
    }
  };

  // The layout depends on the sidebar's shape; lay out again when it changes.
  var resizeTimer = null;
  window.addEventListener("resize", function () {
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(function () { if (lastPayload) render(lastPayload); }, 100);
  });

  post({ type: "ready" });
})();
