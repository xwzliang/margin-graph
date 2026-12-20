(() => {
  'use strict';
  const host = document.getElementById('graph');
  const label = document.getElementById('label');
  const empty = document.getElementById('empty');
  const stars = document.getElementById('stars');
  const state = window.__zettelGraphState = { mode: '2d', nodeCount: 0, linkCount: 0 };
  let graph, data, hover, resizeFrame;
  const colors = { permanent: '#63dbf9', literature: '#ffb36c', study: '#71e3bb', fleeting: '#ce9bff' };
  let original, filterKey, query = '', matches = new Set(), adjacent = new Set();
  let best, pendingFocus, fadeFrame, leaveTimer, lastTap, pinned, interacted;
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
      if (pinned && hover && state.mode === '2d') graph.centerAt(hover.x, hover.y, 0);
      else fit(0);
      if (hover) placePreview(hover);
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

  function filter(hidden, connected) {
    let nodes = original.nodes.filter(n => !hidden.includes(n.kind));
    neighbors = new Map(nodes.map(n => [n.id, new Set()]));
    const links = original.links.filter(l => neighbors.has(l.source) && neighbors.has(l.target));
    const incoming = new Map(), outgoing = new Map();
    for (const {source, target} of links) {
      neighbors.get(source).add(target);
      neighbors.get(target).add(source);
      outgoing.set(source, (outgoing.get(source) || 0) + 1);
      incoming.set(target, (incoming.get(target) || 0) + 1);
    }
    if (connected) nodes = nodes.filter(n => neighbors.get(n.id).size);
    data = { links, nodes: nodes.map(n => ({
      ...n, incoming: incoming.get(n.id) || 0, outgoing: outgoing.get(n.id) || 0
    })) };
  }

  function search(text) {
    query = text.trim().toLocaleLowerCase();
    matches = new Set();
    adjacent = new Set();
    pendingFocus = best = null;
    let score = Infinity;
    if (query) {
      const terms = query.split(/\s+/);
      for (const node of data.nodes) {
        const title = node.label.toLocaleLowerCase();
        const fields = [title, node.citationKey, node.source].join(' ').toLocaleLowerCase();
        if (!terms.every(term => fields.includes(term))) continue;
        matches.add(node.id);
        for (const id of neighbors.get(node.id)) adjacent.add(id);
        const rank = title === query ? 0 : title.startsWith(query) ? 1 : title.includes(query) ? 2 : 3;
        if (rank < score) { best = node.id; score = rank; }
      }
    }
    for (const id of matches) adjacent.delete(id);
    state.matches = [...matches];
    state.neighbors = [...adjacent];
    state.best = best;
  }

  function brightness(node) {
    if (node === hover || matches.has(node.id)) return 1;
    if (hover && neighbors.get(hover.id).has(node.id)) return 0.8;
    if (query) return adjacent.has(node.id) ? 0.57 : 0.12;
    return hover ? 0.27 : 1;
  }

  function tint(color, factor) {
    if (factor === 1) return color;
    const value = parseInt(color.slice(1), 16);
    const mix = (shift, base) => Math.round(base + (((value >> shift) & 255) - base) * factor);
    return 'rgb(' + [mix(16, 16), mix(8, 16), mix(0, 32)].join(',') + ')';
  }

  function nodeColor(node) {
    if (hover === node) return '#ffffff';
    return tint(matches.has(node.id) ? '#fff0a8' : colors[node.kind], node.light ?? brightness(node));
  }

  function linkColor(link) {
    if (hover && (link.source === hover || link.target === hover)) return '#dedff4';
    return tint('#747ba8', Math.min(link.source.light ?? 1, link.target.light ?? 1));
  }

  function fade() {
    cancelAnimationFrame(fadeFrame);
    if (!graph) return;
    const nodes = graph.graphData().nodes;
    for (const n of nodes) { n.start = n.light ?? 1; n.end = brightness(n); }
    const start = performance.now();
    function step(now) {
      const t = Math.min(1, (now - start) / 180);
      for (const n of nodes) n.light = n.start + (n.end - n.start) * t;
      graph.nodeColor(nodeColor).linkColor(linkColor);
      if (t < 1) fadeFrame = requestAnimationFrame(step);
    }
    fadeFrame = requestAnimationFrame(step);
  }

  function placePreview(node) {
    const p = graph.graph2ScreenCoords(node.x, node.y, node.z);
    if (!Number.isFinite(p.x) || !Number.isFinite(p.y)) return;
    const w = label.offsetWidth, h = label.offsetHeight;
    const width = host.clientWidth, height = host.clientHeight;
    const above = p.y >= h + 28;
    const beside = !above && p.y + h + 28 > height && Math.max(p.x, width - p.x) >= w + 28;
    const x = beside ? (p.x > width / 2 ? p.x - w - 20 : p.x + 20) : p.x - w / 2;
    const y = beside ? p.y - h / 2 : above ? p.y - h - 20 : p.y + 20;
    const clamp = (value, max) => Math.round(Math.max(8, Math.min(max - 8, value))) + 'px';
    label.style.left = clamp(x, width - w);
    label.style.top = clamp(y, height - h);
  }

  function highlight(node, pin = false) {
    clearTimeout(leaveTimer);
    pinned = pin;
    if (hover === node) return;
    hover = node;
    fade();
    label.hidden = !node;
    if (!node) return;
    // Never interpolate imported abstracts into HTML.
    document.getElementById('title').textContent = node.label || 'Untitled note';
    document.getElementById('kind').textContent = node.kind;
    document.getElementById('source').textContent = node.citationKey || node.source || '';
    document.getElementById('degrees').textContent = node.incoming +
      (node.incoming === 1 ? ' backlink · ' : ' backlinks · ') + node.outgoing + ' outgoing';
    placePreview(node);
  }

  function onHover(node) {
    if (pinned || press || !matchMedia('(hover: hover)').matches) return;
    clearTimeout(leaveTimer);
    if (node) highlight(node);
    else leaveTimer = setTimeout(() => highlight(null), 340);
  }

  function open(node) {
    if (node) window.webkit.messageHandlers.zettelGraph.postMessage({ type: 'openNode', id: node.id });
  }
  label.addEventListener('pointerenter', () => clearTimeout(leaveTimer));
  label.addEventListener('pointerleave', () => onHover(null));
  document.getElementById('open').onclick = () => open(hover);
  document.getElementById('local').onclick = () => {
    if (hover) window.webkit.messageHandlers.zettelGraph.postMessage({ type: 'focusNode', id: hover.id });
  };
  document.getElementById('done').onclick = () => highlight(null);

  // Draw priority labels first. Reserve screen rectangles, not world-space
  // widths, so adjacent hubs cannot print over one another when zoomed out.
  function labels(ctx, scale) {
    if (hover) placePreview(hover);
    const boxes = [];
    const nodes = graph.graphData().nodes;
    const priority = n => n === hover ? 3 : matches.has(n.id) ? 2 : neighbors.get(n.id).size >= 3 ? 1 : 0;
    const visible = nodes.filter(n => (scale >= 1.4 || priority(n)) && brightness(n) >= 0.5);
    visible.sort((a, b) => priority(b) - priority(a));
    ctx.save();
    ctx.font = (12 / scale) + 'px -apple-system, sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    for (const n of visible) {
      const p = graph.graph2ScreenCoords(n.x, n.y);
      const y = p.y + 5 * scale + 12;
      if (y < 8 || y > host.clientHeight - 8 || p.x < 0 || p.x > host.clientWidth) continue;
      const limit = scale >= 1.4 ? 64 : 24;
      const chars = Array.from(n.label.replace(/\s+/g, ' '));
      const available = host.clientWidth - 16;
      const measure = count => chars.slice(0, count).join('') + (count < chars.length ? '…' : '');
      const count = Math.min(limit, chars.length);
      let text = measure(count);
      if (ctx.measureText(text).width * scale > available) {
        let low = 0, high = count;
        while (low < high) {
          const mid = Math.ceil((low + high) / 2);
          if (ctx.measureText(measure(mid)).width * scale <= available) low = mid;
          else high = mid - 1;
        }
        if (!low) continue;
        text = measure(low);
      }
      const half = ctx.measureText(text).width * scale / 2 + 5;
      const x = Math.max(half, Math.min(host.clientWidth - half, p.x));
      if (boxes.some(b => Math.abs(y - b.y) < 18 && Math.abs(x - b.x) < half + b.half)) continue;
      boxes.push({ x, y, half });
      ctx.fillStyle = priority(n) >= 2 ? '#fff8dc' : '#cacbe1';
      ctx.fillText(text, n.x + (x - p.x) / scale, n.y + 5 + 12 / scale);
    }
    ctx.restore();
  }

  // These library versions dispatch clicks against the previous animation
  // frame's hover target. A quick tap can arrive before that frame on WebKit.
  // Resolve short, single-pointer taps at their actual screen coordinates.
  let press;
  host.addEventListener('pointerdown', event => {
    interacted = true;
    press = event.isPrimary && event.button === 0 ? event : null;
  }, true);
  host.addEventListener('pointercancel', () => { press = null; }, true);
  host.addEventListener('pointermove', event => {
    if (press && Math.hypot(event.clientX - press.clientX, event.clientY - press.clientY) > 7) {
      press = lastTap = null;
      highlight(null);
    }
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
    if (!target) { highlight(null); lastTap = null; return; }
    if (event.pointerType === 'mouse' ||
        (lastTap?.id === target.id && event.timeStamp - lastTap.time < 400)) {
      open(target);
    } else {
      highlight(target, true);
      lastTap = { id: target.id, time: event.timeStamp };
    }
  }, true);
  host.addEventListener('wheel', () => { interacted = true; highlight(null); }, true);

  function dispose() {
    if (!graph) return;
    press = lastTap = null;
    cancelAnimationFrame(fadeFrame);
    clearTimeout(leaveTimer);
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
    pinned = false;
    label.hidden = true;
  }

  function render(mode) {
    const three = mode === '3d';
    if (mode !== state.mode || !data.nodes.length) dispose();
    state.mode = mode;
    state.nodeCount = data.nodes.length;
    state.linkCount = data.links.length;
    empty.hidden = !!state.nodeCount;
    empty.querySelector('strong').textContent = original.nodes.length ? 'No nodes match these filters' : 'No notes to map yet';
    empty.lastChild.textContent = original.nodes.length ? 'Try another kind or turn off Connected only.' :
      'Save a Permanent or Literature note to see it here.';
    if (!state.nodeCount) return;
    if (!graph) {
      graph = three ? ForceGraph3D({ rendererConfig: { alpha: true, antialias: true } })(host)
                    : ForceGraph()(host);
      graph.width(host.clientWidth).height(host.clientHeight)
        .backgroundColor('rgba(16,16,32,0)').nodeRelSize(5)
        .nodeLabel(() => '').linkLabel(() => '').nodeColor(nodeColor).linkColor(linkColor)
        .linkDirectionalArrowLength(3.5).linkDirectionalArrowRelPos(0.74)
        .onNodeHover(onHover)
        .warmupTicks(12).cooldownTicks(80);
      if (three) {
        graph.showNavInfo(false).nodeResolution(16).nodeOpacity(1).linkOpacity(0.8);
        graph.controls().addEventListener('change', () => { if (hover) placePreview(hover); });
      }
      else graph.linkWidth(1.2).onRenderFramePost(labels);
      graph.d3Force('link').distance(58);
    }
    highlight(null);
    // The force engines replace endpoint IDs with objects and mutate coordinates.
    // Never pass a 2D simulation's nodes to Three.js, or vice versa.
    let initial = true;
    interacted = false;
    const active = graph;
    graph.onEngineTick(() => {
      if (hover && three && active === graph) placePreview(hover);
      if (initial && active === graph) {
        initial = false;
        fit(0);
        if (pendingFocus) focusBest();
      }
    }).onEngineStop(() => {
      if (active !== graph) return;
      if (!interacted) fit(220);
      else if (!three && pinned && hover?.id === best) graph.centerAt(hover.x, hover.y, 220);
    }).graphData({
      nodes: data.nodes.map((node, index) => {
        const copy = { ...node, light: brightness(node) };
        if (!three) {
          // Stable ID order and golden-angle seeds also cover isolated nodes.
          const angle = index * Math.PI * (3 - Math.sqrt(5)), radius = 10 * Math.sqrt(index);
          copy.x = radius * Math.cos(angle);
          copy.y = radius * Math.sin(angle);
        }
        return copy;
      }),
      links: data.links.map(link => ({ ...link }))
    });
  }

  function focusBest() {
    const n = graph.graphData().nodes.find(n => n.id === best);
    // WebKit can deliver Return before the engine has its first coordinates.
    pendingFocus = !n || !Number.isFinite(n.x) || !Number.isFinite(n.y);
    if (pendingFocus) return;
    interacted = true;
    if (state.mode === '2d') graph.centerAt(n.x, n.y, 380).zoom(2.5, 380);
    highlight(n, true);
  }

  window.updateZettelGraph = (json, mode, hidden, connected, text, focus, reset) => {
    const key = JSON.stringify([hidden.sort(), connected]);
    const changed = json || key !== filterKey;
    if (json) original = JSON.parse(json);
    if (changed) {
      filterKey = key;
      filter(hidden, connected);
    }
    const rebuild = changed || mode !== state.mode;
    if (rebuild || text.trim().toLocaleLowerCase() !== query) {
      highlight(null);
      search(text);
      if (rebuild) render(mode);
      else fade();
    }
    if (reset) { pendingFocus = false; highlight(null); fit(); }
    if (focus && best && graph) focusBest();
    return [state.nodeCount, state.linkCount, matches.size];
  };
  window.renderZettelGraph = (json, mode) => window.updateZettelGraph(json, mode, [], false, '');
  window.setZettelMode = render;
  window.fitZettelGraph = () => fit();
  host.addEventListener('pointerleave', () => onHover(null));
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
