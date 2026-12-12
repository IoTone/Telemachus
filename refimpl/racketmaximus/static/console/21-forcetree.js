// The knowledge graph drawn as a FORCE-DIRECTED TREE (d3-force), after
// https://observablehq.com/@d3/force-directed-tree. Used by `entityGraphSVG`
// (22-research.js), so the Knowledge tab and a bookmark's entities both get it.
// The note graph (21-notegraph.js) keeps its own still layout: an authored
// graph is not a tree.
//
// d3 is VENDORED (static/console/vendor/, v7.9.0, ISC), because the console's
// `script-src 'self'` blocks a CDN. If it did not load, the old fixed-tick
// layout draws the picture instead, so a missing file costs the animation and
// not the graph.
//
// THE TREE. An entity graph is not a tree, so a spanning forest is taken by a
// breadth-first walk: from the focus when there is one, otherwise from the
// best-connected node of each component. Neighbours are visited in the order
// the server sent the nodes, which is deterministic. Only the tree's links are
// springs; every other relation is drawn as a dashed line that pulls nothing,
// so the picture reads as a hierarchy and still shows every edge.
//
// DETERMINISM. d3-force seeds its own generator (a fixed LCG per simulation)
// and places nodes on a phyllotaxis spiral, so the same input gives the same
// layout. The first layout is run to rest SYNCHRONOUSLY, before anything is
// painted, and the positions are rounded to a tenth — the SVG a gate reads is
// stable. The simulation only runs live while somebody drags a node; d3 stops
// its timer when it cools, so an idle tab animates nothing.
const FT_W = 760, FT_H = 460, FT_LINK = 64, FT_CHARGE = -420, FT_COLLIDE = 30;

// svgId -> the simulation behind the SVG most recently built for it, picked up
// when that SVG reaches the page (ftMount). Keyed by id, so it holds a few
// entries at most.
const FT_STATE = {};

function forceTreeAvailable(){
  return typeof d3 !== 'undefined' && !!d3.forceSimulation;
}

// -> { laid: [{node, x, y, kids, depth, i}], tree: Set of edge indices,
//      view: [minX, minY, w, h], sim, simNodes }
function forceTreeLayout(nodes, edges){
  const n = nodes.length;
  const ix = {};
  nodes.forEach((nd, i) => { ix[nd.id] = i; });
  const adj = nodes.map(() => []);
  edges.forEach((e, k) => {
    const a = ix[e.from], b = ix[e.to];
    if(a == null || b == null || a === b) return;
    adj[a].push([b, k]); adj[b].push([a, k]);
  });
  for(const l of adj) l.sort((p, q) => p[0] - q[0]);
  const parent = new Array(n).fill(-1), depth = new Array(n).fill(-1), kids = new Array(n).fill(0);
  const tree = new Set();
  // roots: the focus first, then the best-connected unvisited node, by degree
  // and then by the server's order
  const order = nodes.map((nd, i) => i).sort((a, b) =>
    ((nodes[b].focus ? 1 : 0) - (nodes[a].focus ? 1 : 0)) || (adj[b].length - adj[a].length) || (a - b));
  for(const r of order){
    if(depth[r] >= 0) continue;
    depth[r] = 0;
    const q = [r];
    for(let h = 0; h < q.length; h++){
      const u = q[h];
      for(const [v, k] of adj[u]){
        if(depth[v] >= 0) continue;
        depth[v] = depth[u] + 1; parent[v] = u; kids[u]++; tree.add(k); q.push(v);
      }
    }
  }
  const simNodes = nodes.map((nd, i) => ({ i, id: nd.id, focus: !!nd.focus }));
  for(const s of simNodes) if(s.focus){ s.fx = 0; s.fy = 0; }
  const links = [];
  for(let v = 0; v < n; v++) if(parent[v] >= 0) links.push({ source: parent[v], target: v });
  const sim = d3.forceSimulation(simNodes)
    .force('link', d3.forceLink(links).distance(FT_LINK).strength(1))
    .force('charge', d3.forceManyBody().strength(FT_CHARGE))
    .force('x', d3.forceX())
    .force('y', d3.forceY())
    // a label is wider than its dot, so nodes keep a label's width apart
    .force('collide', d3.forceCollide(FT_COLLIDE))
    .stop();
  const ticks = Math.ceil(Math.log(sim.alphaMin()) / Math.log(1 - sim.alphaDecay()));
  for(let t = 0; t < ticks; t++) sim.tick();
  for(const s of simNodes){ s.x = Math.round(s.x * 10) / 10; s.y = Math.round(s.y * 10) / 10; }
  // fit the view to what was drawn, with room for the labels, at no less than
  // the card's usual size so a small tree is not blown up
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for(const s of simNodes){ x0 = Math.min(x0, s.x); y0 = Math.min(y0, s.y); x1 = Math.max(x1, s.x); y1 = Math.max(y1, s.y); }
  const padX = 70, padY = 34;
  let w = Math.max(FT_W, x1 - x0 + 2 * padX), h = Math.max(FT_H, y1 - y0 + 2 * padY);
  const cx = (x0 + x1) / 2, cy = (y0 + y1) / 2;
  const view = [Math.round(cx - w / 2), Math.round(cy - h / 2), Math.round(w), Math.round(h)];
  const laid = simNodes.map(s => ({ node: nodes[s.i], x: s.x, y: s.y, kids: kids[s.i], depth: depth[s.i], i: s.i }));
  return { laid, tree, view, sim, simNodes };
}

// Hand the simulation to the SVG once it is on the page, so a node can be
// dragged. Called for each SVG the drawing produced; harmless for one that is
// built and never painted.
function ftRemember(svgId, sim, simNodes){ FT_STATE[svgId] = { sim, simNodes }; }

function ftMount(svg){
  svg.setAttribute('data-ft-live', '1');
  const st = FT_STATE[svg.id];
  if(!st || !forceTreeAvailable()) return;
  const { sim, simNodes } = st;
  const gs = svg.querySelectorAll('g.ng-g[data-i]');
  const lines = svg.querySelectorAll('line[data-a]');
  const place = () => {
    if(!svg.isConnected){ sim.stop(); return; }
    gs.forEach(g => {
      const s = simNodes[+g.getAttribute('data-i')];
      if(s) g.setAttribute('transform', 'translate(' + s.x.toFixed(1) + ',' + s.y.toFixed(1) + ')');
    });
    lines.forEach(l => {
      const a = simNodes[+l.getAttribute('data-a')], b = simNodes[+l.getAttribute('data-b')];
      if(!a || !b) return;
      l.setAttribute('x1', a.x.toFixed(1)); l.setAttribute('y1', a.y.toFixed(1));
      l.setAttribute('x2', b.x.toFixed(1)); l.setAttribute('y2', b.y.toFixed(1));
    });
  };
  sim.on('tick', place);
  d3.selectAll(gs)
    .datum(function(){ return simNodes[+this.getAttribute('data-i')]; })
    .call(d3.drag()
      .container(svg)
      .on('start', (ev, s) => { if(!ev.active) sim.alphaTarget(0.3).restart(); s.fx = s.x; s.fy = s.y; })
      .on('drag', (ev, s) => { s.fx = ev.x; s.fy = ev.y; })
      .on('end', (ev, s) => {
        if(!ev.active) sim.alphaTarget(0);
        // the focus stays pinned where it was put; anything else is let go
        if(!s.focus){ s.fx = null; s.fy = null; }
      }));
}

function ftMountAll(){
  document.querySelectorAll('svg.kg-force:not([data-ft-live])').forEach(ftMount);
}

// Renders swap markup with innerHTML in several places (a tab, a card swap),
// so the SVGs are picked up wherever they land rather than by every asker.
if(typeof MutationObserver !== 'undefined'){
  new MutationObserver(ftMountAll).observe(document.documentElement, { childList: true, subtree: true });
}
