// c12 sidebar graph: the window's workspace groups and workspaces as a d3
// force-directed graph. The app pushes the model with
// window.c12Graph.render(payload) and hears clicks through the "c12graph"
// message handler (SidebarGraphView.swift).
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
  var MAX_LABEL = 18;
  var container = document.getElementById("graph");
  var empty = document.getElementById("empty");
  var theme = { ink: "#e6e6e6", muted: "#8a8a8a", edge: "#5a5a5a", accent: "#4f8cff", surface: "#1e1e1e" };
  var lastPayload = null;
  var fittedOnce = false; // the first layout has been computed and fitted
  var fitPending = false;  // a fit waits for the page to have a real size
  var positions = new Map(); // node id -> {x, y}: kept across renders

  var svg = d3.select(container).append("svg").attr("class", "graph");
  var viewport = svg.append("g").attr("class", "viewport");
  var linkLayer = viewport.append("g").attr("class", "links");
  var nodeLayer = viewport.append("g").attr("class", "nodes");

  var zoom = d3.zoom()
    .scaleExtent([0.2, 4])
    .on("zoom", function (event) { viewport.attr("transform", event.transform); });
  // Double click on empty space fits the graph instead of zooming in.
  svg.call(zoom).on("dblclick.zoom", null);
  svg.on("dblclick", function (event) {
    if (event.target === svg.node()) fit(250);
  });

  var simulation = d3.forceSimulation()
    .force("link", d3.forceLink().id(function (d) { return d.id; })
      .distance(function (l) { return l.source.kind === "root" ? 70 : 42; })
      .strength(0.7))
    .force("charge", d3.forceManyBody().strength(function (d) { return d.kind === "group" ? -260 : -120; }))
    // Room for the node and, roughly, its label under it.
    .force("collide", d3.forceCollide().radius(function (d) {
      return d.r + 10 + Math.min(26, shortLabel(d.label).length * 1.6);
    }))
    .force("x", d3.forceX(0).strength(0.08))
    .force("y", d3.forceY(0).strength(0.03))
    .alphaDecay(0.035)
    .on("tick", ticked);

  var linkSel = linkLayer.selectAll("line");
  var nodeSel = nodeLayer.selectAll("g.node");

  function post(message) {
    var handlers = window.webkit && window.webkit.messageHandlers;
    if (handlers && handlers.c12graph) handlers.c12graph.postMessage(message);
  }

  // A link's end: an id before the simulation binds it, a node after.
  function endId(end) {
    return typeof end === "object" ? end.id : end;
  }

  function shortLabel(label) {
    if (!label) return "";
    return label.length > MAX_LABEL ? label.slice(0, MAX_LABEL - 1) + "…" : label;
  }

  function size() {
    return { width: container.clientWidth || 1, height: container.clientHeight || 1 };
  }

  // The model as nodes and links: the window in the centre (pinned), its
  // root items (groups and ungrouped workspaces) linked to it, and each
  // group's workspaces linked to the group.
  function model(payload) {
    var nodes = [];
    var links = [];
    var selectedId = payload.selectedId;
    function workspace(id, title, color, parent) {
      var selected = id === selectedId;
      nodes.push({ id: id, kind: "workspace", label: title || "Workspace", color: color || theme.muted,
                   r: selected ? 8 : 6, selected: selected, parent: parent });
      links.push({ source: parent, target: id, color: null, width: 1 });
    }
    nodes.push({ id: ROOT, kind: "root", label: "", color: theme.edge, r: 4, selected: false, parent: null });
    (payload.items || []).forEach(function (item) {
      if (item.kind === "group") {
        var color = item.color || theme.accent;
        nodes.push({ id: item.id, kind: "group", label: item.name || "Group", color: color, r: 11,
                     selected: false, parent: ROOT });
        links.push({ source: ROOT, target: item.id, color: null, width: 1.5 });
        (item.members || []).forEach(function (m) {
          workspace(m.id, m.title, m.color || color, item.id);
          links[links.length - 1].color = color;
        });
      } else {
        workspace(item.id, item.title, item.color, ROOT);
      }
    });
    return { nodes: nodes, links: links };
  }

  // A new node starts beside its parent (or the centre), so it grows out of
  // the graph instead of flying in from a corner.
  function place(node, index) {
    var known = positions.get(node.id);
    if (known) { node.x = known.x; node.y = known.y; return; }
    var parent = node.parent && positions.get(node.parent);
    var angle = index * 2.399963; // golden angle: spread new nodes evenly
    var radius = parent ? 24 : 40 + 6 * index;
    node.x = (parent ? parent.x : 0) + Math.cos(angle) * radius;
    node.y = (parent ? parent.y : 0) + Math.sin(angle) * radius;
  }

  function render(payload) {
    lastPayload = payload;
    if (payload.theme) theme = Object.assign({}, theme, payload.theme);
    var items = payload.items || [];
    empty.hidden = items.length > 0;
    empty.style.color = theme.muted;

    var graph = items.length ? model(payload) : { nodes: [], links: [] };
    graph.nodes.forEach(function (node, i) {
      place(node, i);
      // The window is the anchor: pinned where it is (the centre at first,
      // or wherever it was dragged).
      if (node.kind === "root") { node.fx = node.x; node.fy = node.y; }
      positions.set(node.id, { x: node.x, y: node.y });
    });
    var ids = new Set(graph.nodes.map(function (n) { return n.id; }));
    positions.forEach(function (_, id) { if (!ids.has(id)) positions.delete(id); });

    linkSel = linkSel
      .data(graph.links, function (l) { return endId(l.source) + ">" + endId(l.target); })
      .join("line")
      .attr("stroke", function (l) { return l.color || theme.edge; })
      .attr("stroke-opacity", function (l) { return l.color ? 0.75 : 1; })
      .attr("stroke-width", function (l) { return l.width; });

    nodeSel = nodeSel
      .data(graph.nodes, function (n) { return n.id; })
      .join(function (enter) {
        var g = enter.append("g").attr("class", "node");
        // A larger, invisible target, so small dots are easy to grab.
        g.append("circle").attr("class", "hit").attr("fill", "transparent");
        g.append("circle").attr("class", "dot");
        g.append("text").attr("text-anchor", "middle");
        g.on("mouseenter", function (event, d) {
          d3.select(this).raise().select("text").text(d.label);
        }).on("mouseleave", function (event, d) {
          d3.select(this).select("text").text(shortLabel(d.label));
        }).on("click", function (event, d) {
          if (event.defaultPrevented) return; // the end of a drag
          if (d.kind === "group" || d.kind === "workspace") post({ type: "select", kind: d.kind, id: d.id });
        });
        g.call(drag());
        return g;
      })
      .attr("data-id", function (d) { return d.id; })
      .classed("clickable", function (d) { return d.kind !== "root"; });

    nodeSel.select("circle.hit")
      .attr("r", function (d) { return Math.max(d.r + 3, 10); });
    nodeSel.select("circle.dot")
      .attr("r", function (d) { return d.r; })
      .attr("fill", function (d) { return d.color; })
      .attr("stroke", function (d) { return d.selected ? theme.accent : theme.surface; })
      .attr("stroke-width", function (d) { return d.selected ? 3 : 1.5; });
    nodeSel.select("text")
      .text(function (d) { return shortLabel(d.label); })
      .attr("dy", function (d) { return d.r + 12; })
      .attr("fill", theme.ink)
      .attr("font-weight", function (d) { return d.kind === "group" || d.selected ? 600 : 500; });
    nodeSel.filter(function (d) { return d.selected; }).raise();

    simulation.nodes(graph.nodes);
    simulation.force("link").links(graph.links);
    resize();
    if (!items.length) {
      fittedOnce = false;
      simulation.stop();
      return;
    }
    if (!fittedOnce) {
      // The first layout is computed at once and shown already centred and
      // fitted, rather than animating out from the page's top-left corner.
      layoutNow();
      fittedOnce = true;
      fitWhenSized();
    } else {
      // Later ones settle from where the nodes already are, so a rename or
      // a new workspace nudges the graph instead of reshuffling it.
      simulation.alpha(0.3).restart();
    }
  }

  function layoutNow() {
    simulation.stop();
    simulation.alpha(1);
    for (var i = 0; i < 300; i++) simulation.tick();
    ticked();
  }

  // Fit once the page has a real size: the web view can load before the
  // sidebar gives it its frame, and a fit at that size would be wrong. Until
  // then, try again each frame (and on any resize).
  function fitWhenSized() {
    var s = size();
    if (s.width < 40 || s.height < 40) {
      if (!fitPending) {
        fitPending = true;
        requestAnimationFrame(function retry() {
          if (!fitPending) return;
          var now = size();
          if (now.width < 40 || now.height < 40) { requestAnimationFrame(retry); return; }
          fitPending = false;
          resize();
          fit(0);
        });
      }
      return;
    }
    fitPending = false;
    fit(0);
  }

  function ticked() {
    linkSel
      .attr("x1", function (l) { return l.source.x; })
      .attr("y1", function (l) { return l.source.y; })
      .attr("x2", function (l) { return l.target.x; })
      .attr("y2", function (l) { return l.target.y; });
    nodeSel.attr("transform", function (d) { return "translate(" + d.x + "," + d.y + ")"; });
    simulation.nodes().forEach(function (d) { positions.set(d.id, { x: d.x, y: d.y }); });
  }

  // Every node drags. A dropped node rejoins the layout; the window's root
  // stays where it is dropped, since it anchors the graph.
  function drag() {
    return d3.drag()
      .clickDistance(4)
      .on("start", function (event, d) {
        if (!event.active) simulation.alphaTarget(0.2).restart();
        d.fx = d.x; d.fy = d.y;
      })
      .on("drag", function (event, d) {
        // Move it now, not on the simulation's next frame, so the dot stays
        // under the pointer.
        d.fx = d.x = event.x; d.fy = d.y = event.y;
        ticked();
      })
      .on("end", function (event, d) {
        if (!event.active) simulation.alphaTarget(0);
        if (d.kind !== "root") { d.fx = null; d.fy = null; }
      });
  }

  // Fit every node, with room for labels, into the sidebar.
  function fit(duration) {
    var nodes = simulation.nodes();
    var s = size();
    if (!nodes.length) return;
    var x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
    nodes.forEach(function (d) {
      x0 = Math.min(x0, d.x - d.r - 40); x1 = Math.max(x1, d.x + d.r + 40);
      y0 = Math.min(y0, d.y - d.r - 6); y1 = Math.max(y1, d.y + d.r + 18);
    });
    var pad = 12;
    var k = Math.min(2, (s.width - pad * 2) / (x1 - x0), (s.height - pad * 2) / (y1 - y0));
    var t = d3.zoomIdentity
      .translate(s.width / 2, s.height / 2)
      .scale(k)
      .translate(-(x0 + x1) / 2, -(y0 + y1) / 2);
    (duration ? svg.transition().duration(duration) : svg).call(zoom.transform, t);
  }

  // Tall sidebars get a weaker pull up and down, so the graph uses the height.
  function resize() {
    var s = size();
    svg.attr("width", s.width).attr("height", s.height);
    var aspect = Math.max(1, Math.min(3, s.height / s.width));
    simulation.force("x").strength(0.08);
    simulation.force("y").strength(0.08 / aspect);
  }

  // When the sidebar gives the page its size, or the size changes, fit the
  // graph to it again, so it stays centred.
  var lastSize = "";
  function sizeChanged() {
    var s = size();
    var key = s.width + "x" + s.height;
    if (key === lastSize && !fitPending) return;
    lastSize = key;
    resize();
    if (fittedOnce) fitWhenSized();
  }
  if (window.ResizeObserver) new ResizeObserver(sizeChanged).observe(container);
  window.addEventListener("resize", sizeChanged);

  window.c12Graph = {
    render: function (payload) {
      try {
        render(typeof payload === "string" ? JSON.parse(payload) : payload);
      } catch (error) {
        post({ type: "error", message: String(error && error.message || error) });
      }
    },
    resetCamera: function () { fit(250); },
    lastPayload: function () { return lastPayload; },
    // Where a node is drawn, in page pixels (for tests and automation).
    nodeViewportPosition: function (id) {
      var node = simulation.nodes().find(function (d) { return d.id === id; });
      if (!node) return null;
      var p = d3.zoomTransform(svg.node()).apply([node.x, node.y]);
      return { x: p[0], y: p[1] };
    },
    // Run the layout to rest at once (for tests).
    settle: function () {
      layoutNow();
      fittedOnce = true;
      fitWhenSized();
    }
  };

  post({ type: "ready" });
})();
