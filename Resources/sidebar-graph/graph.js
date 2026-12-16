// c12 sidebar graph: the window as a d3 force-directed graph. Each group's
// workspaces link to the group, workspaces link to their panes,
// and panes link to their surfaces (tabs). Nothing links groups or
// ungrouped workspaces to each other. Roots share the centre of one radial
// forest; equal angular sectors keep siblings spread and descendants outward.
// Each cluster's root is grey; descendants
// grow lighter toward white and larger by two units per visible edge.
// A group's sole workspace is collapsed, linking the group to its panes.
// The app pushes the model with
// window.c12Graph.render(payload) and hears clicks through the "c12graph"
// message handler (SidebarGraphView.swift).
//
// pane = { id, selectedSurfaceId, focused, surfaces: [{ id, title, type, focused, waiting }] }
// A pane with a single surface is drawn as one node, without the surface.
// payload = {
//   theme: { ink, muted, edge, accent, surface, waiting, fontSize, fontFamilies },
//   selectedId: "<workspace uuid>" | null,
//   recenter: n,   // changes when Agora adds or removes a market: fit again
//   items: [ { kind: "group", id, name, color, members: [{ id, title, color, ci, panes }] }
//                // ci: "waiting" (for a shared slot) | "running", an Agora thread's CI: a node of its own
//          | { kind: "workspace", id, title, color, panes } ]   // sidebar root order
// }
(function () {
  "use strict";

  var MAX_LABEL = 18;
  // Charge yields to the hierarchy's position targets; links retain their
  // radial length instead of pulling all branches into an equivalent tangle.
  var CHARGE = { group: -260, workspace: -140, pane: -90, surface: -40, database: -140, table: -60, ci: -60 };
  // What a node is, where that isn't its place in the hierarchy (Everforest).
  var COLORS = { remote: "#D699B6", browser: "#7FBBB3", ci: "#E69875", database: "#DBBC7F" };
  var ROOT_RADIUS = 8;
  var RADIUS_STEP = 2;
  var NODE_COLOR_LEVELS = 4;
  // The watch feed uses the same visible hierarchy and focus rules as the sidebar.
  if (typeof module === "object" && module.exports) {
    module.exports = model;
    return;
  }
  var container = document.getElementById("graph");
  var empty = document.getElementById("empty");
  var legend = document.getElementById("legend");
  var theme = { ink: "#e6e6e6", muted: "#8a8a8a", edge: "#5a5a5a", accent: "#a7c080", surface: "#1e1e1e", done: "#dbbc7f", waiting: "#a7c080", fontSize: 12, fontFamilies: [] };
  // Labels use the terminal's font. Ghostty's default, JetBrains Mono, is
  // bundled (vendor/fonts.css); start loading it before the first fit
  // measures label widths.
  var LABEL_FONT_FALLBACK = '"JetBrains Mono Variable", ui-monospace, Menlo, monospace';
  var labelFont = null;
  if (document.fonts && document.fonts.load) {
    document.fonts.load('500 12px "JetBrains Mono Variable"').catch(function () {});
  }
  var lastPayload = null;
  var selectedResource = null;
  var fittedOnce = false; // the first layout has been computed and fitted
  var fitPending = false;  // a fit waits for the page to have a real size
  var mountSettlePending = false;
  var mountSettleFrame = null;
  var positions = new Map(); // node id -> {x, y}: kept across renders
  var targets = new Map();   // node id -> its last radial target
  // While nodes already shown move to new places, nodes being added wait:
  // { payload: the newest payload, drawn when the move ends; timer }.
  var staging = null;
  var STAGE_MAX_MS = 900;    // the longest a move holds new nodes back
  var STAGE_MOVE = 12;       // a target shift (graph units) that is a move
  // A changed payload.recenter (Agora added or removed a market) fits the
  // graph, as a double click on empty space does, once the change is drawn
  // and has cooled: { timer } while it waits.
  var lastRecenter = null;
  var recentering = null;
  var RECENTER_ALPHA = 0.05;  // cool enough: what is left barely moves the fit
  var RECENTER_MAX_MS = 2000; // the longest the fit waits for the layout to cool

  var svg = d3.select(container).append("svg").attr("class", "graph");
  var viewport = svg.append("g").attr("class", "viewport");
  var linkLayer = viewport.append("g").attr("class", "links");
  var nodeLayer = viewport.append("g").attr("class", "nodes");

  var zoom = d3.zoom()
    .scaleExtent([0.2, 4])
    // Plain vertical scrolling zooms at the pointer: up in, down out.
    // Normalize mouse-wheel lines and pages to the trackpad's pixel units.
    .wheelDelta(function (event) {
      var pixels = event.deltaY * (event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? size().height : 1);
      return -pixels * 0.002;
    })
    .on("zoom", function (event) {
      viewport.attr("transform", event.transform);
      updateLabelSizes(event.transform.k);
    });
  // Double click on empty space fits the graph instead of zooming in.
  svg.call(zoom).on("dblclick.zoom", null)
    // Keep wheel events inside the graph even at the zoom limits.
    .on("wheel.graph", function (event) { event.preventDefault(); }, { passive: false });
  svg.on("dblclick", function (event) {
    if (event.target === svg.node()) fit(250);
  });

  // Edge avoidance waits while groups and workspaces travel to their places,
  // so they don't snag on other branches' edges on the way (hub-gate.js).
  var hubGate = c12HubGate(function (d) { return d.kind === "group" || d.kind === "workspace"; })
    .onopen(function () {
      // Leave avoidance time to act if the hold used up most of the cooling.
      if (simulation.alpha() < 0.12) simulation.alpha(0.12);
    });
  var simulation = d3.forceSimulation()
    .force("link", d3.forceLink().id(function (d) { return d.id; })
      .distance(function (l) { return Math.hypot(l.target.targetX - l.source.targetX, l.target.targetY - l.source.targetY); })
      .strength(0.15))
    .force("charge", d3.forceManyBody().strength(function (d) { return CHARGE[d.kind] * 0.25; }))
    // Room for the node and, roughly, its label under it.
    .force("collide", d3.forceCollide().radius(nodeClearance))
    .force("edgeAvoidance", c12ForceEdgeAvoidance(d3).scale(hubGate))
    .force("x", d3.forceX(function (d) { return d.targetX; }).strength(0.35))
    .force("y", d3.forceY(function (d) { return d.targetY; }).strength(0.35))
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

  function nodeClearance(d) {
    return d.r + (d.kind === "surface" ? 6 : 10) + Math.min(26, shortLabel(d.label).length * 1.4);
  }

  function size() {
    return { width: container.clientWidth || 1, height: container.clientHeight || 1 };
  }

  // Graph coordinates zoom; labels retain the terminal's configured size in
  // screen points, including when the initial fit enlarges a small cluster.
  function labelFontSize() {
    return Number.isFinite(theme.fontSize) && theme.fontSize > 0 ? theme.fontSize : 12;
  }

  // The user's Ghostty font-family list, primary first, then the bundled
  // default for any family WebKit can't find.
  function applyLabelFont() {
    var families = (Array.isArray(theme.fontFamilies) ? theme.fontFamilies : [])
      .filter(function (f) { return typeof f === "string" && f.trim(); })
      .map(function (f) { return '"' + f.replace(/["\\]/g, "\\$&") + '"'; });
    var font = families.concat(LABEL_FONT_FALLBACK).join(", ");
    if (font === labelFont) return;
    labelFont = font;
    document.documentElement.style.setProperty("--terminal-font", font);
  }

  // The key to the node colours, in the bottom right corner. The first five
  // always show. Waiting and done share a colour with another entry (waiting
  // pulses), so they show only while the graph has one. payload.legend has
  // the words, in the app's language.
  function drawLegend(nodes, words) {
    words = words || {};
    var entries = [
      { key: "focused", word: "Focused", color: theme.accent },
      { key: "waiting", word: "Waiting", color: theme.waiting, hidden: !nodes.some(function (n) { return n.waiting; }) },
      { key: "remote", word: "Remote", color: COLORS.remote },
      { key: "browser", word: "Browser", color: COLORS.browser },
      { key: "ci", word: "CI", color: COLORS.ci },
      { key: "database", word: "Database", color: COLORS.database },
      { key: "done", word: "Done", color: theme.done, hidden: !nodes.some(function (n) { return n.completedThreadPlan; }) },
    ].filter(function (e) { return !e.hidden; });
    legend.hidden = !nodes.length;
    legend.style.color = theme.ink;
    legend.style.fontSize = Math.max(9, labelFontSize() * 0.8) + "px";
    legend.style.setProperty("--legend-surface", theme.surface);
    d3.select(legend).selectAll("div").data(entries, function (e) { return e.key; })
      .join(function (enter) {
        var row = enter.append("div").attr("data-key", function (e) { return e.key; });
        row.append("i");
        row.append("span");
        return row;
      })
      .order()
      .each(function (e) {
        this.firstChild.style.background = e.color;
        this.lastChild.textContent = words[e.key] || e.word;
      });
  }

  function updateLabelSizes(scale) {
    var fontSize = labelFontSize();
    nodeSel.select("text")
      .attr("font-size", fontSize / scale)
      .attr("dy", function (d) { return d.r + (fontSize + 3) / scale; });
  }

  // The model as nodes and links. Groups and ungrouped workspaces have no
  // parent; every other node is linked to its parent.
  function surfaceLabel(surface) {
    var observer = surface.agoraObserver;
    if (observer && observer.participant && observer.stream === "browser") return observer.participant + " browser";
    return surface.title || surface.type || "Surface";
  }

  function surfaceHover(surface) {
    return surface.type || "";
  }

  // Agora participant panes retain their two real tabs. Only the graph folds
  // a matching agent/node observer pair into the agent's representation.
  // Keep unrelated tabs and ambiguous/partial pairs visible as normal.
  function participantPane(pane) {
    var surfaces = pane.surfaces || [];
    var pairs = new Map();
    surfaces.forEach(function (surface) {
      var observer = surface.agoraObserver;
      if (!observer || !observer.root || !observer.market || !observer.participant ||
          (observer.stream !== "agent" && observer.stream !== "node")) return;
      var key = JSON.stringify([observer.root, observer.market, observer.participant]);
      var pair = pairs.get(key);
      if (!pair) { pair = { agent: [], node: [] }; pairs.set(key, pair); }
      pair[observer.stream].push(surface);
    });
    var aliases = new Map();
    var focusedAgents = new Set();
    pairs.forEach(function (pair) {
      if (pair.agent.length !== 1 || pair.node.length !== 1) return;
      aliases.set(pair.node[0].id, pair.agent[0].id);
      if (pair.node[0].focused) focusedAgents.add(pair.agent[0].id);
    });
    return {
      surfaces: surfaces.filter(function (surface) { return !aliases.has(surface.id); })
        .map(function (surface) {
          return focusedAgents.has(surface.id) ? Object.assign({}, surface, { focused: true }) : surface;
        }),
      selectedSurfaceId: aliases.get(pane.selectedSurfaceId) || pane.selectedSurfaceId
    };
  }

  function workspaceMarket(panes) {
    var markets = new Map();
    panes.forEach(function (pane) {
      (pane.surfaces || []).forEach(function (surface) {
        var observer = surface.agoraObserver;
        if (observer && observer.root && observer.market && observer.participant &&
            (observer.stream === "agent" || observer.stream === "node")) {
          markets.set(JSON.stringify([observer.root, observer.market]), observer);
        }
      });
    });
    return markets.size === 1 ? markets.values().next().value : null;
  }

  function marketRole(surface, market) {
    if (!surface || !market) return null;
    var observer = surface.agoraObserver;
    if (observer && observer.stream === "agent" && observer.root === market.root && observer.market === market.market) return "agent";
    var planPath = market.root.replace(/\/+$/, "") + "/runtime/" + market.market + (market.thread ? "/PLAN.md" : "/plan.md");
    return surface.type === "markdown" && surface.filePath === planPath ? "plan" : null;
  }

  function model(payload, theme, d3, selectedResource) {
    var nodes = [];
    var nodesById = new Map();
    var links = [];
    var nodeColor = d3.interpolateRgb(theme.muted, "#ffffff");
    var selectedId = payload.selectedId;
    function add(node, parent, surface) {
      var observer = surface && surface.agoraObserver;
      var browser = observer && observer.stream === "browser";
      node.parent = parent;
      var parentNode = parent && nodesById.get(parent);
      node.depth = parentNode ? parentNode.depth + 1 : 0;
      node.r = ROOT_RADIUS + RADIUS_STEP * node.depth;
      node.browserTab = !!(browser || (surface && surface.type === "browser"));
      node.completedThreadPlan = !!(surface && surface.completedThreadPlan);
      if (node.completedThreadPlan) {
        node.label = "Done";
        node.color = theme.done;
      } else if (node.waiting) node.color = theme.waiting;
      // CI (a market's builds, a thread's check) keeps its colour wherever it
      // runs; remote compute wins over a browser's. A check waiting for a
      // shared slot is dimmed until it runs.
      else if (node.kind === "ci" || (observer && observer.stream === "builds")) {
        node.color = node.queued ? d3.interpolateRgb(COLORS.ci, theme.surface || theme.muted)(0.5) : COLORS.ci;
      } else if (surface && surface.remoteCompute) node.color = COLORS.remote;
      else if (node.kind === "database" || node.kind === "table") node.color = COLORS.database;
      else if (node.browserTab) node.color = COLORS.browser;
      else node.color = nodeColor(Math.min(node.depth, NODE_COLOR_LEVELS - 1) / (NODE_COLOR_LEVELS - 1));
      node.agoraGroup = node.isAgora === true || !!(parentNode && parentNode.agoraGroup);
      nodesById.set(node.id, node);
      nodes.push(node);
      if (parentNode) links.push({ source: parent, target: node.id, color: parentNode.color,
                               width: node.kind === "group" ? 1.5 : 1 });
    }
    function workspace(ws, parent, collapsed) {
      var selected = ws.id === selectedId;
      var panes = ws.panes || [];
      var market = workspaceMarket(panes);
      var onlySurface = panes.length === 1 && (panes[0].surfaces || []).length === 1 ? panes[0].surfaces[0] : null;
      var observer = onlySurface && onlySurface.agoraObserver;
      // The dedicated backend has no useful intermediate workspace node.
      // Preserve any workspace with added tabs/panes or a different observer.
      var serviceOnly = !!(observer && observer.root && observer.market == null &&
        observer.participant == null && observer.stream == null);
      var hideWorkspace = (collapsed && !ws.orchestrator) || serviceOnly;
      var paneParent = hideWorkspace ? parent : ws.id;
      if (!hideWorkspace) {
        add({ id: ws.id, kind: "workspace", label: ws.title || "Workspace", orchestrator: ws.orchestrator,
              ring: selected }, parent);
      }
      panes.forEach(function (pane) {
        var projected = participantPane(pane);
        var surfaces = projected.surfaces;
        // A pane with one surface is a leaf: one node, named after the
        // surface, with no child. Panes with several surfaces show them.
        var only = surfaces.length === 1 ? surfaces[0] : null;
        var agents = surfaces.filter(function (s) { return s.agoraObserver && s.agoraObserver.stream === "agent"; });
        var owner = agents.length === 1 ? agents[0].agoraObserver : null;
        function ownBrowser(s) {
          var b = s.agoraObserver;
          return !!(owner && b && b.stream === "browser" && b.root === owner.root && b.market === owner.market && b.participant === owner.participant);
        }
        var hasOwnerBrowser = surfaces.some(ownBrowser);
        // An agent and its browser: the pane is only their grouping node, so
        // it stays unlabelled and both leaves keep their labels on.
        var paneLabel = only ? surfaceLabel(only) : "";
        add({ id: pane.id, kind: "pane", label: paneLabel,
              marketRole: marketRole(only, market), marketParent: ws.id,
              workspaceId: ws.id, surfaceId: only ? only.id : projected.selectedSurfaceId,
              hoverLabel: only ? surfaceHover(only) : (pane.surfaces || []).length + " tabs",
              waiting: !!(only && only.waiting),
              ring: selected && (pane.focused || serviceOnly) }, paneParent, only || (hasOwnerBrowser ? agents[0] : null));
        if (only) return;
        surfaces.forEach(function (surface) {
          add({ id: surface.id, kind: "surface", label: surfaceLabel(surface),
                hoverLabel: surfaceHover(surface),
                workspaceId: ws.id, surfaceId: surface.id,
                waiting: !!surface.waiting,
                ring: selected && surface.focused }, pane.id, surface);
        });
      });
      if (ws.ci === "waiting" || ws.ci === "running") {
        add({ id: ws.id + "/ci", kind: "ci", label: "CI", queued: ws.ci === "waiting", workspaceId: ws.id,
              hoverLabel: ws.ci === "waiting" ? "CI, waiting for a slot" : "CI, running" }, paneParent);
      }
    }
    (payload.items || []).forEach(function (item) {
      if (item.kind === "group") {
        var members = item.members || [];
        add({ id: item.id, kind: "group", isAgora: item.isAgora === true, label: item.name || "Group",
              ring: members.some(function (m) { return m.id === selectedId; }) }, null);
        (item.databases || []).forEach(function (entry) {
          var db = entry.database;
          add({ id: db.id, kind: "database", group: item.id, label: db.name, expanded: !!entry.expanded,
                hoverLabel: entry.error || db.name }, item.id);
          if (entry.expanded) (entry.tables || []).forEach(function (name) {
            add({ id: JSON.stringify([db.id, name]), kind: "table", label: name }, db.id);
          });
        });
        members.forEach(function (m) { workspace(m, item.id, members.length === 1); });
      } else {
        workspace(item, null, false);
      }
    });
    // Focus can mark the workspace, pane and surface in the same branch.
    // Collapse rules have already run: highlight only its deepest visible node.
    var highlighted = null;
    nodes.forEach(function (node) {
      if (node.ring && (!highlighted || node.depth > highlighted.depth)) highlighted = node;
    });
    nodes.forEach(function (node) {
      node.ring = nodesById.has(selectedResource) ? node.id === selectedResource : node === highlighted;
      // Databases and tables stay yellow. A highlight outline marks a database
      // while it is open (its tables showing), whether or not it is selected,
      // and the selected table.
      var keepsColor = node.completedThreadPlan || node.kind === "database" || node.kind === "table";
      node.fillColor = node.ring && !keepsColor ? theme.accent : node.color;
      node.outlined = node.kind === "database" ? node.expanded : node.ring;
    });
    // A group, and a workspace that is not in a group, are the roots. Leaves
    // are the ends of each branch. Labels stay on those nodes; every node
    // between them appears only while the pointer is over it.
    var branch = new Set(links.map(function (link) { return link.source; }));
    nodes.forEach(function (node) {
      node.labelOnHover = !!(node.parent && branch.has(node.id) && !node.orchestrator && node.kind !== "database");
    });
    return { nodes: nodes, links: links };
  }

  // A new node starts at its place in the layout, offset from where its
  // parent actually is (a root, or a node whose parent isn't placed, at its
  // target). It used to start 24 units from its parent: a market's whole star
  // then began packed around its workspace, and the children's burst outward
  // threw the workspace back past its own parent. Edge avoidance then kept
  // the two from passing each other again, so the group stayed outside its
  // market until dragged.
  function place(node) {
    var known = positions.get(node.id);
    if (known) { node.x = known.x; node.y = known.y; return; }
    var parent = node.parent && positions.get(node.parent);
    var parentTarget = node.parent && targets.get(node.parent);
    node.x = parent && parentTarget ? parent.x + node.targetX - parentTarget.x : node.targetX;
    node.y = parent && parentTarget ? parent.y + node.targetY - parentTarget.y : node.targetY;
  }

  // When new nodes would push shown ones to new places (a first market
  // turning the Agora group's one service node into a branch, say), the shown
  // nodes move first, and the new ones grow in once they are there. Drawing
  // both at once tangled the moving nodes in the new nodes' edges.
  function render(payload, now) {
    if (lastPayload && lastPayload.selectedId !== payload.selectedId) selectedResource = null;
    lastPayload = payload;
    if (payload.theme) theme = Object.assign({}, theme, payload.theme);
    applyLabelFont();
    var items = payload.items || [];
    var recenter = payload.recenter == null ? null : payload.recenter;
    if (recenter !== lastRecenter) {
      // The first layout is fitted anyway.
      if (fittedOnce && lastRecenter !== null) recentering = recentering || { timer: null };
      lastRecenter = recenter;
    }
    if (staging) {
      if (items.length && !now) { staging.payload = payload; return; }
      staging.timer.stop(); staging = null;
    }
    empty.hidden = items.length > 0;
    empty.style.color = theme.muted;
    empty.style.fontSize = labelFontSize() + "px";

    var graph = items.length ? model(payload, theme, d3, selectedResource) : { nodes: [], links: [] };
    if (selectedResource && !graph.nodes.some(function (n) { return n.id === selectedResource; })) selectedResource = null;
    drawLegend(graph.nodes, payload.legend);
    c12RadialLayout(graph.nodes, nodeClearance);
    var shown = graph.nodes.filter(function (n) { return positions.has(n.id); });
    var moves = shown.some(function (n) {
      var t = targets.get(n.id);
      return t && Math.hypot(t.x - n.targetX, t.y - n.targetY) > STAGE_MOVE;
    });
    if (!now && fittedOnce && moves && shown.length < graph.nodes.length) {
      var keep = new Set(shown.map(function (n) { return n.id; }));
      draw({ nodes: shown, links: graph.links.filter(function (l) {
        return keep.has(l.source) && keep.has(l.target);
      }) }, items, 0.5);
      staging = { payload: payload, timer: d3.timer(function (elapsed) {
        var still = simulation.nodes().every(function (d) { return Math.hypot(d.vx || 0, d.vy || 0) < 0.3; });
        if (elapsed > STAGE_MAX_MS || (elapsed > 200 && still)) finishStage();
      }) };
      return;
    }
    draw(graph, items, 0.3);
    if (recentering) recenterWhenCool();
  }

  // Fit once the drawn change has cooled, or after RECENTER_MAX_MS. Fitting
  // while it still spreads (an early velocity check did) leaves it a few
  // percent too tight. Later renders reheat the layout, delaying the fit.
  function recenterWhenCool() {
    if (!simulation.nodes().length) { cancelRecenter(); return; }
    if (recentering.timer) return;
    recentering.timer = d3.timer(function (elapsed) {
      if (elapsed > RECENTER_MAX_MS || simulation.alpha() < RECENTER_ALPHA) {
        cancelRecenter();
        fit(250);
      }
    });
  }

  function cancelRecenter() {
    if (recentering && recentering.timer) recentering.timer.stop();
    recentering = null;
  }

  // The move is over: draw the newest payload, new nodes and all.
  function finishStage() {
    if (!staging) return;
    var payload = staging.payload;
    staging.timer.stop(); staging = null;
    render(payload, true);
  }

  function draw(graph, items, alpha) {
    graph.nodes.forEach(function (node) {
      place(node);
      positions.set(node.id, { x: node.x, y: node.y });
      targets.set(node.id, { x: node.targetX, y: node.targetY });
    });
    var ids = new Set(graph.nodes.map(function (n) { return n.id; }));
    positions.forEach(function (_, id) { if (!ids.has(id)) positions.delete(id); });
    targets.forEach(function (_, id) { if (!ids.has(id)) targets.delete(id); });

    linkSel = linkSel
      .data(graph.links, function (l) { return endId(l.source) + ">" + endId(l.target); })
      .join("line")
      .attr("stroke", function (l) { return l.color || theme.edge; })
      .attr("stroke-opacity", 1)
      .attr("stroke-width", function (l) { return l.width; });

    nodeSel = nodeSel
      .data(graph.nodes, function (n) { return n.id; })
      .join(function (enter) {
        var g = enter.append("g").attr("class", "node");
        g.append("title");
        // A larger, invisible target, so small dots are easy to grab.
        g.append("circle").attr("class", "hit").attr("fill", "transparent");
        g.append("circle").attr("class", "dot");
        g.append("text").attr("text-anchor", "middle");
        g.on("mouseenter", function () {
          d3.select(this).raise();
        }).on("click", function (event, d) {
          if (event.defaultPrevented) return; // the end of a drag
          if (d.kind === "database" || d.kind === "table") {
            selectedResource = d.id;
            if (d.kind === "database") post({ type: "toggleDatabase", group: d.group, id: d.id });
            render(lastPayload, true);
            return;
          }
          if (selectedResource) { selectedResource = null; render(lastPayload, true); }
          if (d.kind === "group" || d.kind === "workspace") {
            post({ type: "select", kind: d.kind, id: d.id });
          } else if (d.kind === "ci") {
            post({ type: "select", kind: "workspace", id: d.workspaceId });
          } else if ((d.kind === "pane" || d.kind === "surface") && d.surfaceId) {
            post({ type: "select", kind: d.kind, id: d.id, workspaceId: d.workspaceId, surfaceId: d.surfaceId });
          }
        });
        g.call(drag());
        return g;
      })
      .attr("data-id", function (d) { return d.id; })
      .classed("label-on-hover", function (d) { return !!d.labelOnHover; })
      .classed("clickable", true);

    nodeSel.select("title")
      .text(function (d) { return d.hoverLabel || d.label; });
    nodeSel.select("circle.hit")
      .attr("r", function (d) { return d.r * 1.5; });
    nodeSel.select("circle.dot")
      .attr("r", function (d) { return d.r; })
      .classed("waiting", function (d) { return !!d.waiting; })
      .attr("fill", function (d) { return d.fillColor; })
      .attr("fill-opacity", 1)
      .attr("stroke", function (d) { return d.outlined ? theme.accent : d.waiting ? theme.waiting : theme.surface; })
      .attr("stroke-width", 1.5);
    nodeSel.select("text")
      .text(function (d) { return shortLabel(d.label); })
      .attr("fill", function (d) { return d.fillColor; })
      .attr("font-weight", function (d) { return d.kind === "group" || d.ring ? 600 : 500; });
    updateLabelSizes(d3.zoomTransform(svg.node()).k);
    nodeSel.filter(function (d) { return d.ring; }).raise();

    simulation.nodes(graph.nodes);
    simulation.force("link").links(graph.links);
    simulation.force("edgeAvoidance").links(graph.links);
    hubGate.hold(graph.nodes);
    resize();
    if (!items.length) {
      fittedOnce = false;
      fitPending = false;
      mountSettlePending = false;
      if (mountSettleFrame !== null) cancelAnimationFrame(mountSettleFrame);
      mountSettleFrame = null;
      simulation.stop();
      return;
    }
    if (!fittedOnce) {
      // The first layout is computed at once and shown already centred and
      // fitted, rather than animating out from the page's top-left corner.
      layoutNow();
      fittedOnce = true;
      mountSettlePending = true;
      fitWhenSized();
    } else {
      // Later ones settle from where the nodes already are, so a rename or
      // a new workspace nudges the graph instead of reshuffling it.
      simulation.alpha(alpha).restart();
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
          settleAfterMount();
        });
      }
      return;
    }
    fitPending = false;
    fit(0);
    settleAfterMount();
  }

  // The synchronous layout provides a centred first frame. Once the view has
  // its real size, run one normal cooling cycle so constraints can settle
  // visibly without requiring a click. Resizes do not replay the animation.
  function settleAfterMount() {
    if (!mountSettlePending || mountSettleFrame !== null) return;
    mountSettlePending = false;
    mountSettleFrame = requestAnimationFrame(function () {
      mountSettleFrame = null;
      if (fittedOnce && simulation.nodes().length) simulation.alpha(0.3).restart();
    });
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

  // Every node drags; a dropped node rejoins the layout.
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
        d.fx = null; d.fy = null;
        // A dropped group or workspace returns to its place before edges push.
        hubGate.hold(simulation.nodes());
      });
  }

  // Fit every node, with room for labels, into the sidebar.
  function fit(duration) {
    var nodes = simulation.nodes();
    var s = size();
    if (!nodes.length) return;
    var x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
    nodes.forEach(function (d) {
      x0 = Math.min(x0, d.x - d.r); x1 = Math.max(x1, d.x + d.r);
      y0 = Math.min(y0, d.y - d.r); y1 = Math.max(y1, d.y + d.r);
    });
    // Labels stay a fixed screen size, so reserve their padding in pixels,
    // not graph units that shrink away when a large forest is fitted.
    var labelHalfWidth = 0;
    nodeSel.select("text").each(function () {
      labelHalfWidth = Math.max(labelHalfWidth, this.getComputedTextLength() * d3.zoomTransform(svg.node()).k / 2);
    });
    var padX = 12 + labelHalfWidth;
    var padY = 12 + labelFontSize() + 3;
    // Keep the common hierarchy origin at the viewport centre, including
    // when one root has many more descendants than another. Symmetric
    // extents fit every branch without shifting the roots off-centre.
    var halfWidth = Math.max(Math.abs(x0), Math.abs(x1));
    var halfHeight = Math.max(Math.abs(y0), Math.abs(y1));
    var k = Math.min(2, Math.max(1, s.width - padX * 2) / (2 * halfWidth), Math.max(1, s.height - padY * 2) / (2 * halfHeight));
    var t = d3.zoomIdentity
      .translate(s.width / 2, s.height / 2)
      .scale(k);
    (duration ? svg.transition().duration(duration) : svg).call(zoom.transform, t);
  }

  // Hierarchy targets are independent of the viewport; preserve its angles
  // when the sidebar resizes and fit the camera instead.
  function resize() {
    var s = size();
    svg.attr("width", s.width).attr("height", s.height);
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
    // AppKit's graph-scoped wheel monitor uses this same pointer-centred D3
    // zoom operation when native scroll routing would bypass the DOM listener.
    zoomAt: function (x, y, deltaPixels) {
      if (![x, y, deltaPixels].every(Number.isFinite) || !simulation.nodes().length) return;
      svg.call(zoom.scaleBy, Math.pow(2, -deltaPixels * 0.002), [x, y]);
    },
    lastPayload: function () { return lastPayload; },
    // Whether edge avoidance waits for groups and workspaces to centre (for tests).
    edgeAvoidanceHeld: function () { return hubGate.holding(); },
    // Whether an Agora market change waits to fit the graph (for tests).
    recentering: function () { return !!recentering; },
    // Whether shown nodes are moving before new ones appear (for tests).
    staging: function () { return !!staging; },
    // Where a node is drawn, in page pixels (for tests and automation).
    nodeViewportPosition: function (id) {
      var node = simulation.nodes().find(function (d) { return d.id === id; });
      if (!node) return null;
      var p = d3.zoomTransform(svg.node()).apply([node.x, node.y]);
      return { x: p[0], y: p[1] };
    },
    // Run the layout to rest at once (for tests).
    settle: function () {
      finishStage();
      mountSettlePending = false;
      if (mountSettleFrame !== null) cancelAnimationFrame(mountSettleFrame);
      mountSettleFrame = null;
      layoutNow();
      fittedOnce = true;
      fitWhenSized();
    }
  };

  post({ type: "ready" });
})();
