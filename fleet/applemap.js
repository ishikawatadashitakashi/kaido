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
          mapkit.init({ authorizationCallback: done => done(cfg.mapkitToken), language: "ja" });
          resolve(window.mapkit);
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
          style: new mapkit.Style({ strokeColor: l.color, lineWidth: l.width || 4, strokeOpacity: l.opacity ?? 1, lineCap: "round", lineJoin: "round" })
        }));
        annots = dots.map(d => new mapkit.Annotation(C(d.coord[0], d.coord[1]), () => {
          const e = document.createElement("div");
          const s = d.size || 12;
          e.style.cssText = `width:${s}px;height:${s}px;border-radius:50%;background:${d.fill || d.color};border:${d.ring || 2}px solid ${d.stroke || "#fff"};opacity:${d.opacity ?? 1};box-sizing:border-box`;
          if (d.label) e.title = d.label;
          return e;
        }, { anchorOffset: new DOMPoint(0, 0), enabled: false, calloutEnabled: false }));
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

  window.AppleMap = { available: () => !!cfg.mapkitToken, load, create };
})();
