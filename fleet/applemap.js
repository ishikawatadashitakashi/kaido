// Apple Maps (MapKit JS) for the dashboard maps, with a map type switch.
// Loads only when config.js has a mapkitToken; otherwise the pages keep the OpenFreeMap map.
// The token is restricted by Apple to this site's domain, so it is safe in a public file.
(function () {
  const cfg = window.KAIDO_FLEET || {};
  const TYPES = [["standard", "地図"], ["hybrid", "地図＋写真"], ["satellite", "写真"]];
  const KEY = "kf.maptype";
  let loading = null;

  function load() {
    if (loading) return loading;
    loading = new Promise((resolve, reject) => {
      if (!cfg.mapkitToken) return reject(new Error("no token"));
      window.__kfMapkitReady = () => {
        try {
          // A token made for another domain is refused by Apple: fall back to OpenFreeMap instead of a blank map.
          mapkit.addEventListener("error", e => reject(new Error("mapkit " + (e.status || "error"))));
          mapkit.addEventListener("configuration-change", e => { if (e.status === "Initialized" || e.status === "Refreshed") resolve(window.mapkit); });
          mapkit.init({ authorizationCallback: done => done(cfg.mapkitToken), language: "ja" });
        } catch (e) { reject(e); }
      };
      const s = document.createElement("script");
      s.src = "https://cdn.apple-mapkit.com/mk/5.x.x/mapkit.core.js";
      s.crossOrigin = "anonymous";
      s.dataset.callback = "__kfMapkitReady";
      s.dataset.libraries = "map,overlays,annotations";
      s.onerror = () => reject(new Error("mapkit load failed"));
      document.head.appendChild(s);
      setTimeout(() => reject(new Error("mapkit timeout")), 8000);
    });
    return loading;
  }

  const C = (lon, lat) => new mapkit.Coordinate(lat, lon);
  // 地図 uses Apple's muted style: labels stay, colours step back so the drive lines read clearly.
  const typeOf = t => ({ standard: mapkit.Map.MapTypes.MutedStandard, hybrid: mapkit.Map.MapTypes.Hybrid, satellite: mapkit.Map.MapTypes.Satellite }[t] || mapkit.Map.MapTypes.Standard);

  // One map in a container. Lines: [{ coords: [[lon, lat]...], color, width, opacity }]; dots: [{ coord: [lon, lat], color, ring, size, opacity }].
  async function create(el, { center, dark, switcher = true } = {}) {
    await load();
    const saved = localStorage.getItem(KEY) || "standard";
    const map = new mapkit.Map(el, {
      mapType: typeOf(saved),
      // Always the dark scheme: bright van colours stand out on it, in light or dark pages alike.
      colorScheme: mapkit.Map.ColorSchemes.Dark,
      showsCompass: mapkit.FeatureVisibility.Hidden,
      showsMapTypeControl: false,
      showsZoomControl: true,
      showsScale: mapkit.FeatureVisibility.Adaptive,
      isRotationEnabled: false,
      padding: new mapkit.Padding(52, 12, 12, 12)
    });
    if (center) map.region = new mapkit.CoordinateRegion(C(center[0], center[1]), new mapkit.CoordinateSpan(0.06, 0.08));

    let bar = null;
    if (switcher) {
      // A plain segmented switch in the map's corner: 地図 / 地図＋写真 / 写真
      bar = document.createElement("div");
      bar.className = "maptype";
      bar.setAttribute("role", "group"); bar.setAttribute("aria-label", "地図の種類");
      bar.innerHTML = TYPES.map(([k, label]) => `<button type="button" data-t="${k}" aria-pressed="${k === saved}">${label}</button>`).join("");
      bar.addEventListener("click", e => {
        const b = e.target.closest("button[data-t]"); if (!b) return;
        localStorage.setItem(KEY, b.dataset.t);
        map.mapType = typeOf(b.dataset.t);
        bar.querySelectorAll("button").forEach(x => x.setAttribute("aria-pressed", String(x === b)));
      });
      el.parentElement.appendChild(bar);
    }

    let overlays = [], annots = [];
    const api = {
      map,
      draw({ lines = [], dots = [] }) {
        if (overlays.length) map.removeOverlays(overlays);
        if (annots.length) map.removeAnnotations(annots);
        overlays = lines.filter(l => l.coords.length > 1).map(l => new mapkit.PolylineOverlay(l.coords.map(p => C(p[0], p[1])), {
          style: new mapkit.Style({ strokeColor: l.color, lineWidth: l.width || 4, strokeOpacity: l.opacity ?? 1, lineCap: "round", lineJoin: "round", ...(l.dash ? { lineDash: l.dash.map(x => x * (l.width || 2) * 2) } : {}) })
        }));
        annots = dots.map(d => new mapkit.Annotation(C(d.coord[0], d.coord[1]), () => {
          const e = document.createElement("div");
          if (d.text != null) {
            e.textContent = d.text;
            e.style.cssText = `font:700 11px/1 -apple-system,'Hiragino Sans',sans-serif;color:${d.textColor};text-shadow:0 0 3px #000,0 0 3px #000;white-space:nowrap`;
            return e;
          }
          const s = d.size || 12;
          e.style.cssText = `width:${s}px;height:${s}px;border-radius:50%;background:${d.fill || d.color};border:${d.ring || 2}px solid ${d.stroke || "#fff"};opacity:${d.opacity ?? 1};box-sizing:border-box`;
          if (d.label) e.title = d.label;
          return e;
        }, { anchorOffset: new DOMPoint(0, d.text != null ? (d.below ? 20 : 6) : (d.size || 12) / 2), enabled: false, calloutEnabled: false }));
        if (overlays.length) map.addOverlays(overlays);
        if (annots.length) map.addAnnotations(annots);
      },
      fit(coords, animate = true) {
        if (coords.length < 2) return;
        // showItems frames exactly what is drawn, minus the map's padding (the chips on top)
        const probe = new mapkit.PolylineOverlay(coords.map(p => C(p[0], p[1])), { style: new mapkit.Style({ strokeOpacity: 0, lineWidth: 1 }) });
        map.addOverlay(probe);
        map.showItems([probe], { animate, padding: new mapkit.Padding(40, 24, 24, 24) });
        setTimeout(() => map.removeOverlay(probe), 50);
      },
      resize() {},
      destroy() { map.destroy(); bar?.remove(); }
    };
    return api;
  }


  // A small stand-in for the parts of the MapLibre API the dashboard's smaller maps use
  // (geojson sources, line / circle / symbol layers, setPaintProperty, jumpTo), drawn with MapKit.
  function compat(el, opts = {}) {
    const srcs = {}, layers = [], subs = {};
    let am = null;
    const m = {
      _ready: false, _apple: true,
      once(ev, f) { (subs[ev] = subs[ev] || []).push(f); },
      fire(ev) { (subs[ev] || []).splice(0).forEach(f => f()); },
      getSource(id) { return srcs[id] && { setData: d => { srcs[id] = d; render(); } }; },
      addSource(id, s) { srcs[id] = s.data; },
      getLayer(id) { return layers.find(l => l.id === id); },
      addLayer(l) { layers.push(JSON.parse(JSON.stringify(l))); render(); },
      setPaintProperty(id, k, v) { const l = m.getLayer(id); if (l) { (l.paint = l.paint || {})[k] = v; render(); } },
      resize() {},
      jumpTo({ center, zoom }) { if (am?.map) am.map.region = new mapkit.CoordinateRegion(C(center[0], center[1]), new mapkit.CoordinateSpan(0.01, 0.012)); },
      fit(coords) { am?.fit(coords, false); }
    };
    const ev = (x, p) => {
      if (!Array.isArray(x)) return x;
      if (x[0] === "get") return p[x[1]];
      if (x[0] === "==") return ev(x[1], p) === ev(x[2], p);
      if (x[0] === "case") { for (let i = 1; i < x.length - 1; i += 2) if (ev(x[i], p)) return ev(x[i + 1], p); return ev(x[x.length - 1], p); }
      return x;
    };
    function render() {
      if (!am) return;
      const lines = [], dots = [];
      for (const l of layers) {
        const fs = srcs[l.source || l.id]?.features || [], pt = l.paint || {}, lay = l.layout || {};
        const pass = f => !l.filter || ev(l.filter, f.properties || {});
        for (const f of fs.filter(pass)) {
          const p = f.properties || {}, g = f.geometry; if (!g) continue;
          if (l.type === "line") {
            const parts = g.type === "MultiLineString" ? g.coordinates : g.type === "LineString" ? [g.coordinates] : [];
            parts.forEach(c => lines.push({ coords: c, color: ev(pt["line-color"], p), width: ev(pt["line-width"], p) || 3, opacity: ev(pt["line-opacity"], p) ?? 1, dash: pt["line-dasharray"] }));
          } else if (l.type === "circle" && g.type === "Point") {
            const r = ev(pt["circle-radius"], p) || 5;
            dots.push({ coord: g.coordinates, fill: ev(pt["circle-color"], p), stroke: ev(pt["circle-stroke-color"], p) || "transparent", ring: ev(pt["circle-stroke-width"], p) || 0, size: 2 * r, opacity: ev(pt["circle-opacity"], p) ?? 1 });
          } else if (l.type === "symbol" && g.type === "Point") {
            dots.push({ coord: g.coordinates, text: String(ev(lay["text-field"], p) ?? ""), textColor: ev(pt["text-color"], p) || "#fff", below: !!lay["text-offset"] });
          }
        }
      }
      am.draw({ lines, dots });
    }
    const ready = a => { am = a; m._ready = true; render(); m.fire("kfready"); };
    create(el, { center: opts.center, dark: true }).then(ready).catch(() => ready(plain(el)));
    return m;
  }

  // When no map can load (offline, blocked), still show the routes and points on a plain background.
  function plain(el) {
    el.innerHTML = "";
    const NS = "http://www.w3.org/2000/svg", svg = document.createElementNS(NS, "svg");
    svg.setAttribute("class", "plainmap"); svg.style.cssText = "width:100%;height:100%;display:block;color:var(--text);background:var(--map-bg,#eceeed)";
    el.appendChild(svg);
    let last = { lines: [], dots: [] };
    const paint = () => {
      const W = el.clientWidth || 600, H = el.clientHeight || 400, pts = [...last.lines.flatMap(l => l.coords), ...last.dots.map(d => d.coord)];
      svg.setAttribute("viewBox", `0 0 ${W} ${H}`); svg.innerHTML = "";
      if (!pts.length) return;
      const k = Math.cos(pts[0][1] * Math.PI / 180);
      let x0 = Math.min(...pts.map(p => p[0] * k)), x1 = Math.max(...pts.map(p => p[0] * k)), y0 = Math.min(...pts.map(p => p[1])), y1 = Math.max(...pts.map(p => p[1]));
      const span = Math.max(x1 - x0, y1 - y0, 0.004), sc = Math.min((W - 60) / Math.max(x1 - x0, span * 0.2), (H - 60) / Math.max(y1 - y0, span * 0.2));
      const X = p => W / 2 + (p[0] * k - (x0 + x1) / 2) * sc, Y = p => H / 2 - (p[1] - (y0 + y1) / 2) * sc;
      const el_ = (t, a) => { const e = document.createElementNS(NS, t); for (const [n, v] of Object.entries(a)) e.setAttribute(n, v); svg.appendChild(e); return e; };
      last.lines.forEach(l => el_("polyline", { points: l.coords.map(c => `${X(c).toFixed(1)},${Y(c).toFixed(1)}`).join(" "), fill: "none", stroke: l.color || "#888", "stroke-width": l.width || 3, "stroke-opacity": l.opacity ?? 1, "stroke-linecap": "round", "stroke-linejoin": "round", ...(l.dash ? { "stroke-dasharray": l.dash.map(n => n * (l.width || 3)).join(" ") } : {}) }));
      last.dots.forEach(d => {
        if (d.text != null && !d.fill) { const t = el_("text", { x: X(d.coord), y: Y(d.coord) + (d.below ? 18 : 4), "text-anchor": "middle", "font-size": 11, "font-weight": 700, fill: "currentColor" }); t.textContent = d.text; return; }
        el_("circle", { cx: X(d.coord), cy: Y(d.coord), r: (d.size || 10) / 2, fill: d.fill || "#888", stroke: d.stroke || "none", "stroke-width": d.ring || 0, opacity: d.opacity ?? 1 });
      });
    };
    new ResizeObserver(paint).observe(el);
    return { map: null, draw(d) { last = d; paint(); }, fit() { paint(); }, resize: paint, destroy() {} };
  }

  window.AppleMap = { available: () => !!cfg.mapkitToken, load, create, compat };
})();
