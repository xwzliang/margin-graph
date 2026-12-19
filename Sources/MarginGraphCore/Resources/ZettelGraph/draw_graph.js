(() => {
  'use strict';
  const host = document.getElementById('graph');
  const label = document.getElementById('label');
  const empty = document.getElementById('empty');
  const stars = document.getElementById('stars');
  const state = window.__zettelGraphState = { mode: '2d', nodeCount: 0, linkCount: 0 };
  let graph, data, hover, resizeFrame;
  let neighbors = new Map();

  function resize() {
    const { clientWidth: w, clientHeight: h } = host;
    if (!w || !h) return;
    stars.width = w;
    stars.height = h;
    const ctx = stars.getContext('2d');
    let seed = 13;
    const random = () => (seed = seed * 16807 % 2147483647) / 2147483647;
    ctx.fillStyle = '#ccccff';
    for (let i = 0; i < w * h / 1700; i++) {
      ctx.globalAlpha = random() * 0.48;
      ctx.fillRect(random() * w, random() * h, 1.2, 1.2);
    }
    if (graph) {
      graph.width(w).height(h);
      highlight(null);
      fit(0);
    }
  }

  function fit(duration = 280) {
    if (!graph || !data.nodes.length) return;
    const box = graph.getGraphBbox();
    // ResizeObserver can run before the first force tick has assigned coordinates.
    if (!box || !Object.values(box).flat().every(Number.isFinite)) return;
    const center = axis => (box[axis][0] + box[axis][1]) / 2;
    const width = Math.max(1, host.clientWidth - 64);
    const height = Math.max(1, host.clientHeight - 64);
    const span = axis => box[axis][1] - box[axis][0] + 18;
    if (state.mode === '2d') {
      graph.centerAt(center('x'), center('y'), duration)
        .zoom(Math.min(3, width / span('x'), height / span('y')), duration);
    } else {
      const target = { x: center('x'), y: center('y'), z: center('z') };
      const distance = Math.max(100, span('x') * host.clientHeight / width,
        span('y') * host.clientHeight / height) / (2 * Math.tan(graph.camera().fov * Math.PI / 360));
      graph.cameraPosition({ ...target, z: target.z + distance + span('z') / 2 }, target, duration);
    }
  }

  function nodeColor(node) {
    if (hover === node) return '#ffffff';
    if (hover && !neighbors.get(hover.id).has(node.id)) return '#46476a';
    return node.kind === 'permanent' ? '#63dbf9' : '#ffb36c';
  }

  function linkColor(link) {
    if (!hover) return '#747ba8';
    return link.source === hover || link.target === hover ? '#f6f4ff' : '#30314c';
  }

  function highlight(node) {
    if (hover === node) return;
    hover = node;
    graph.nodeColor(nodeColor).linkColor(linkColor);
    label.hidden = !node;
    if (!node) return;
    // Both libraries normally put labels into innerHTML. Abstracts are plain text.
    label.textContent = node.label || 'Untitled note';
    const p = graph.graph2ScreenCoords(node.x, node.y, node.z);
    const clamp = (value, max) => Math.max(6, Math.min(max - 6, value)) + 'px';
    label.style.left = clamp(p.x - label.offsetWidth / 2, host.clientWidth - label.offsetWidth);
    label.style.top = clamp(p.y > label.offsetHeight + 32 ? p.y - label.offsetHeight - 24 : p.y + 24,
      host.clientHeight - label.offsetHeight);
  }

  // These library versions dispatch clicks against the previous animation
  // frame's hover target. A quick tap can arrive before that frame on WebKit.
  // Resolve short, single-pointer taps at their actual screen coordinates.
  let press;
  host.addEventListener('pointerdown', event => {
    press = event.isPrimary && event.button === 0 ? event : null;
  }, true);
  host.addEventListener('pointercancel', () => { press = null; }, true);
  host.addEventListener('pointermove', event => {
    if (press && Math.hypot(event.clientX - press.clientX, event.clientY - press.clientY) > 7) press = null;
  }, true);
  host.addEventListener('pointerup', event => {
    if (!graph || !press || event.pointerId !== press.pointerId) return;
    press = null;
    const rect = host.getBoundingClientRect();
    const x = event.clientX - rect.left, y = event.clientY - rect.top;
    let best = Infinity, target;
    const three = state.mode === '3d';
    const camera = three && graph.camera();
    const radius = three ? host.clientHeight * 2.5 / Math.tan(camera.fov * Math.PI / 360) : 5 * graph.zoom();
    for (const node of graph.graphData().nodes) {
      const p = graph.graph2ScreenCoords(node.x, node.y, node.z);
      const distance = Math.hypot(p.x - x, p.y - y);
      if (distance >= best) continue;
      const r = three ? radius / camera.position.distanceTo(node) : radius;
      if (distance <= Math.max(event.pointerType === 'touch' ? 22 : 7, r)) {
        best = distance;
        target = node;
      }
    }
    if (target) {
      highlight(target);
      window.webkit.messageHandlers.zettelGraph.postMessage({ type: 'openNode', id: target.id });
    }
  }, true);

  function dispose() {
    if (!graph) return;
    press = null;
    graph.pauseAnimation();
    const renderer = graph.renderer?.();
    graph.controls?.().dispose?.();
    graph._destructor();
    if (renderer) {
      renderer.dispose();
      renderer.forceContextLoss();
    }
    graph = null;
    host.replaceChildren();
    hover = null;
    label.hidden = true;
  }

  function render(mode) {
    const three = mode === '3d';
    if (mode !== state.mode || !data.nodes.length) dispose();
    state.mode = mode;
    state.nodeCount = data.nodes.length;
    state.linkCount = data.links.length;
    empty.hidden = !!state.nodeCount;
    if (!state.nodeCount) return;
    if (!graph) {
      graph = three ? ForceGraph3D({ rendererConfig: { alpha: true, antialias: true } })(host)
                    : ForceGraph()(host);
      graph.width(host.clientWidth).height(host.clientHeight)
        .backgroundColor('rgba(16,16,32,0)').nodeRelSize(5)
        .nodeLabel(() => '').linkLabel(() => '').nodeColor(nodeColor).linkColor(linkColor)
        .linkDirectionalArrowLength(3.5).linkDirectionalArrowRelPos(0.74)
        .onNodeHover(highlight).onBackgroundClick(() => highlight(null))
        .warmupTicks(12).cooldownTicks(80);
      if (three) graph.showNavInfo(false).nodeResolution(20).nodeOpacity(1).linkOpacity(0.8);
      else graph.linkWidth(1.2).onZoom(() => highlight(null));
      graph.d3Force('link').distance(58);
    }
    highlight(null);
    // The force engines replace endpoint IDs with objects and mutate coordinates.
    // Never pass a 2D simulation's nodes to Three.js, or vice versa.
    let initial = true;
    const active = graph;
    graph.onEngineTick(() => {
      if (initial && active === graph) {
        initial = false;
        fit(0);
      }
    }).graphData({
      nodes: data.nodes.map(node => ({ ...node })),
      links: data.links.map(link => ({ ...link }))
    });
  }

  window.renderZettelGraph = (json, mode) => {
    data = JSON.parse(json);
    neighbors = new Map(data.nodes.map(n => [n.id, new Set()]));
    for (const {source, target} of data.links) {
      neighbors.get(source).add(target);
      neighbors.get(target).add(source);
    }
    render(mode);
  };
  window.setZettelMode = render;
  window.fitZettelGraph = () => fit();
  host.addEventListener('pointerleave', () => { if (graph) highlight(null); });
  const observer = new ResizeObserver(() => {
    cancelAnimationFrame(resizeFrame);
    resizeFrame = requestAnimationFrame(resize);
  });
  observer.observe(host);
  window.disposeZettelGraph = () => {
    observer.disconnect();
    cancelAnimationFrame(resizeFrame);
    dispose();
  };
  window.addEventListener('pagehide', window.disposeZettelGraph);
})();
