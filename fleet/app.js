// Kaidō Fleet manager dashboard. Uses the Supabase server when config.js is filled in, otherwise sample data.
{
const cfg = window.KAIDO_FLEET || {};
const demo = !!window.KF_DEMO_CLIENT; // 体験モード (demo/demo-mode.js): a saved sample company, read-only, no account
const live = demo || !!(cfg.supabaseUrl && cfg.supabaseAnonKey && window.supabase);
const sb = demo ? window.KF_DEMO_CLIENT : live ? window.supabase.createClient(cfg.supabaseUrl, cfg.supabaseAnonKey) : null;
const D = { depot: [139.7454, 35.6012] }; // fallback map centre (Shinagawa) until the office depot loads
const $ = id => document.getElementById(id);
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
// Every time and day is shown in Japan time, wherever the manager's computer is.
const TZ = "Asia/Tokyo", JST = 9 * 36e5;
const jstHour = (d = new Date()) => ((d.getTime() + JST) / 36e5) % 24;
const addDays = (s, n) => localDay(new Date(Date.parse(s + "T12:00:00+09:00") + n * 864e5));
const hm = iso => iso ? new Date(iso).toLocaleTimeString("ja-JP", { timeZone: TZ, hour: "2-digit", minute: "2-digit" }) : "—";
const localDay = (d = new Date()) => new Date(d.getTime() + JST).toISOString().slice(0, 10);
let day = localDay(), depot = D.depot, comp = [];
const isToday = () => day === localDay();
const vanNo = n => parseInt(String(n).replace(/\D/g, ""), 10) || 1e9;
const byVan = (a, b) => vanNo(a.name ?? a.vehicle) - vanNo(b.name ?? b.vehicle);
const daysTo = s => Math.round((new Date(s + "T00:00:00+09:00") - new Date(localDay() + "T00:00:00+09:00")) / 864e5);

// ---------- data ----------
const api0 = {
  async me() {
    if (!live) return { name: D.me, office: D.office, invite: D.invite };
    const { data: { user } } = await sb.auth.getUser();
    const { data: m } = await sb.from("members").select("display_name, role, company_id, offices(name)").eq("user_id", user.id).single();
    const { data: c } = await sb.from("companies").select("invite_code").single();
    return { name: m.display_name, office: m.offices?.name || "", invite: c?.invite_code, role: m.role };
  },
  async board() { const { data, error } = await sb.rpc("day_board", { p_day: day }); if (error) throw error; return (data || []).sort(byVan); },
  async depot() { if (!live) return D.depot; const { data } = await sb.rpc("my_depot"); return Array.isArray(data) ? data : D.depot; },
  async approve(id) { if (!live) return; const { error } = await sb.rpc("approve_report", { report_id: id }); if (error) throw error; },
  async stats(from, to) { if (!live) return []; const { data } = await sb.rpc("van_stats", { p_from: from, p_to: to }); return data || []; },
  async alerts() { if (!live) return D.alerts.filter(a => !a.done); const { data } = await sb.from("alerts").select("*").is("resolved_at", null).order("created_at", { ascending: false }); return data || []; },
  async tracks() {
    if (!live) return D.tracks.map(t => ({ ...t, points: t.points.map(p => [p.t, p.lon, p.lat, p.v]) }));
    const { data } = await sb.rpc("day_tracks", { p_day: day }); return (data || []).map(t => ({ ...t, points: t.points || [] }));
  },
  async speed() { if (!live) return D.speed_events; const { data } = await sb.rpc("day_speed_events", { p_day: day }); return data || []; },
  async vehicles() { const { data } = await sb.from("vehicles").select("*"); return (data || []).sort(byVan); },
  async vanDays(from, to) { const { data } = await sb.rpc("van_days", { p_from: from, p_to: to }); return data || []; },
  async spots(from, to) { const { data } = await sb.rpc("park_spots", { p_from: from, p_to: to }); return data || []; },
  async plans(from, to) { const { data } = await sb.rpc("route_plans_list", { p_from: from, p_to: to }); return data || []; },
  async plan(v, d) { const { data } = await sb.rpc("route_plan_detail", { p_vehicle: v, p_day: d }); return data; },
  async records(from, to) {
    if (!live) return D.checks.filter(c => { const d = localDay(new Date(c.checked_at)); return d >= from && d <= to; });
    const { data } = await sb.rpc("check_records", { p_from: from, p_to: to }); return data || [];
  },
  async compliance() { const { data } = await sb.rpc("compliance_due"); return data || []; },
  async pending(from, to) { const { data, error } = await sb.rpc("pending_checks", { p_from: from, p_to: to }); if (error) throw error; return data || []; },
  async confirmMany(ids, method) { const { data, error } = await sb.rpc("confirm_checks", { ids, p_method: method }); if (error) throw error; return data; },
  async missing(from, to) { await sb.rpc("raise_missing_post_alerts"); const { data } = await sb.rpc("missing_post_checks", { p_from: from, p_to: to }); return data || []; },
  async book(month) { const { data, error } = await sb.rpc("record_book", { p_month: month + "-01" }); if (error) throw error; return data || []; },
  async correct(id, field, value, reason) { const { error } = await sb.rpc("correct_check", { p_check: id, p_field: field, p_value: value, p_reason: reason }); if (error) throw error; },
  async detectors() { const { data } = await sb.from("detectors").select("*").is("retired_on", null); return (data || []).sort((a, b) => (a.kind === "office" ? 0 : 1) - (b.kind === "office" ? 0 : 1) || vanNo(a.name) - vanNo(b.name) || a.name.localeCompare(b.name, "ja")); },
  async detectorUses(id) { const { data } = await sb.rpc("detector_uses", { p_detector: id }); return data || 0; },
  async addDetector(d) { const { data: me } = await sb.from("members").select("company_id, office_id").eq("user_id", (await sb.auth.getUser()).data.user.id).single(); const { error } = await sb.from("detectors").insert({ ...d, company_id: me.company_id, office_id: me.office_id }); if (error) throw error; },
  async detectorChecked(id) { const { error } = await sb.from("detectors").update({ checked_on: localDay() }).eq("id", id); if (error) throw error; },
  async managers() { const { data } = await sb.from("safety_managers").select("*").is("ended_on", null).order("appointed_on"); return (data || []).sort((a, b) => (a.role === "manager" ? 0 : 1) - (b.role === "manager" ? 0 : 1)); },
  async addManager(m) { const { data: me } = await sb.from("members").select("company_id, office_id").eq("user_id", (await sb.auth.getUser()).data.user.id).single(); const { error } = await sb.from("safety_managers").insert({ ...m, company_id: me.company_id, office_id: me.office_id }); if (error) throw error; },
  async endManager(id) { const { error } = await sb.from("safety_managers").update({ ended_on: localDay() }).eq("id", id); if (error) throw error; },
  async setMyName(n) { const { error } = await sb.rpc("set_my_name", { p_name: n }); if (error) throw error; },
  async setActive(u, on) { const { error } = await sb.rpc("set_member_active", { p_user: u, p_active: on }); if (error) throw error; },
  async createInvite(n) { const { data, error } = await sb.rpc("create_invite", { p_name: n }); if (error) throw error; return data; },
  async holidays() { const { data } = await sb.from("company_holidays").select("day, name").gte("day", localDay()).order("day").limit(40); return data || []; },
  async addHoliday(day, name) { const { data: me } = await sb.from("members").select("company_id").eq("user_id", (await sb.auth.getUser()).data.user.id).single(); const { error } = await sb.from("company_holidays").insert({ company_id: me.company_id, day, name }); if (error) throw error; },
  async delHoliday(day) { const { error } = await sb.from("company_holidays").delete().eq("day", day); if (error) throw error; },
  async addJpHolidays() { const { data, error } = await sb.rpc("add_japan_holidays"); if (error) throw error; return data; },
  async incidents(from, to) { const { data } = await sb.rpc("incident_list", { p_from: from, p_to: to }); return data || []; },
  async reviewIncident(id, note) { const { error } = await sb.rpc("review_incident", { p_id: id, p_note: note }); if (error) throw error; },
  async team() { if (!live) return D.members; const { data } = await sb.from("members").select("user_id, display_name, role, active, left_on, location_status, location_consent_at").order("display_name"); const R = { admin: 0, manager: 1, driver: 2 }; return (data || []).sort((a, b) => (a.active === false) - (b.active === false) || (R[a.role] ?? 3) - (R[b.role] ?? 3)); },
  async setRole(uid, role) { if (!live) { D.members.find(m => m.user_id === uid).role = role; return; } const { error } = await sb.from("members").update({ role }).eq("user_id", uid); if (error) throw error; },
  async addVehicle(v) {
    const inks = ["#2F6FD6", "#E07A2C", "#2E9A5E", "#8B5CF6", "#0EA5B7", "#D946A6", "#C9A227", "#5B6B7F", "#84A31A", "#9A5B2E", "#E8608A", "#1E3A8A"];
    if (!live) { D.vehicles.push({ id: "v" + Date.now(), ink: inks[D.vehicles.length % inks.length], ...v }); return; }
    const { data: me } = await sb.from("members").select("company_id, office_id").single();
    const { count } = await sb.from("vehicles").select("id", { count: "exact", head: true });
    const { error } = await sb.from("vehicles").insert({ ...v, company_id: me.company_id, office_id: me.office_id, ink: inks[(count || 0) % inks.length] }); if (error) throw error;
  },
  async resolve(alert, note, unlock, method) {
    if (!live) { alert.done = true; if (unlock) { const b = D.board.find(b => b.vehicle_id === alert.vehicle_id); if (b) b.locked_reason = null; } return; }
    if (alert.kind === "incident") { await api.reviewIncident(alert.ref_id, note); return; }
    if (CHECKISH.has(alert.kind)) { const { error } = await sb.rpc("confirm_check", { check_id: alert.ref_id, instruction_text: note, p_method: method, unlock }); if (error) throw error; }
    else { const { error } = await sb.rpc("resolve_alert", { alert_id: alert.id, note }); if (error) throw error; }
  }
};
// Without a server (sample mode) only the calls that know the sample data run; the rest come back empty.
const api = new Proxy(api0, { get: (t, k) => { const f = t[k]; if (typeof f !== "function") return f;
  return (...a) => (!live && !f.toString().includes("!live")) ? Promise.resolve([]) : f.apply(t, a); } });

// ---------- map ----------
let map, tracks = [], speed = [], sel = null, board = [];
const dark = matchMedia("(prefers-color-scheme: dark)").matches;
const M = dark ? { bg: "#0b0b0d", water: "#0d1622", road: "#2a2a30", major: "#3a3a42", park: "#0f1a12", building: "#141417", rail: "#4a4a52", label: "#c8c8cc", minor: "#8a8a90", halo: "#000000", depot: "#f5f5f7" }
               : { bg: "#eef0ef", water: "#cddbe6", road: "#ffffff", major: "#fbe9c6", park: "#dde8d6", building: "#e2e4e3", rail: "#9a9ea2", label: "#3a3c3e", minor: "#6a6e72", halo: "#ffffff", depot: "#141516" };
const JA = ["coalesce", ["get", "name:ja"], ["get", "name"]];
const paper = M.bg;
function makeMap() {
  if (!window.maplibregl) return;
  try {
    map = new maplibregl.Map({
      container: "map", center: depot, zoom: 13.4, attributionControl: { compact: true },
      style: { version: 8, glyphs: "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf", sources: {},
        layers: [{ id: "bg", type: "background", paint: { "background-color": paper } }] },
      localIdeographFontFamily: "'Hiragino Sans', 'IBM Plex Sans JP', 'Noto Sans JP', sans-serif"
    });
    map.addControl(new maplibregl.NavigationControl({ showCompass: false }), "bottom-right");
    map.addControl(new maplibregl.ScaleControl({ maxWidth: 90 }), "bottom-left");
    map.on("error", () => {}); // street tiles may be unreachable; the ink layers still draw
    map.on("load", () => {
      mapReady = true; drawMap();
      // Street context under the ink, from OpenFreeMap (free, OpenStreetMap data)
      try {
        map.addSource("omt", { type: "vector", url: "https://tiles.openfreemap.org/planet", attribution: "© OpenStreetMap · OpenFreeMap" });
        const under = (l) => map.addLayer(l, "speed"), over = (l) => map.addLayer(l, "heads");
        const font = ["Noto Sans Regular"], fontB = ["Noto Sans Bold"];
        under({ id: "park", type: "fill", source: "omt", "source-layer": "park", paint: { "fill-color": M.park } });
        under({ id: "water", type: "fill", source: "omt", "source-layer": "water", paint: { "fill-color": M.water } });
        under({ id: "building", type: "fill", source: "omt", "source-layer": "building", minzoom: 15, paint: { "fill-color": M.building } });
        under({ id: "rail", type: "line", source: "omt", "source-layer": "transportation", filter: ["==", ["get", "class"], "rail"],
          paint: { "line-color": M.rail, "line-width": 1.2, "line-dasharray": [3, 2] } });
        under({ id: "roads", type: "line", source: "omt", "source-layer": "transportation", filter: ["!", ["in", ["get", "class"], ["literal", ["rail", "transit", "path", "ferry"]]]],
          layout: { "line-join": "round", "line-cap": "round" },
          paint: { "line-color": M.road, "line-width": ["interpolate", ["linear"], ["zoom"], 11, 0.4, 16, 3] } });
        under({ id: "majors", type: "line", source: "omt", "source-layer": "transportation", filter: ["in", ["get", "class"], ["literal", ["motorway", "trunk", "primary"]]],
          layout: { "line-join": "round", "line-cap": "round" },
          paint: { "line-color": M.major, "line-width": ["interpolate", ["linear"], ["zoom"], 10, 1, 16, 6] } });
        // Japanese labels above the routes, with a halo so they read over the ink
        const halo = { "text-halo-color": M.halo, "text-halo-width": 1.6 };
        over({ id: "roadnames", type: "symbol", source: "omt", "source-layer": "transportation_name", minzoom: 13,
          filter: ["in", ["get", "class"], ["literal", ["motorway", "trunk", "primary", "secondary"]]],
          layout: { "symbol-placement": "line", "text-field": JA, "text-font": font, "text-size": 11 },
          paint: { "text-color": M.minor, ...halo } });
        over({ id: "areas", type: "symbol", source: "omt", "source-layer": "place",
          filter: ["in", ["get", "class"], ["literal", ["city", "town", "suburb", "quarter", "neighbourhood"]]],
          layout: { "text-field": JA, "text-font": fontB, "text-size": ["match", ["get", "class"], ["city", "town"], 14, "suburb", 13, 11.5], "text-padding": 6 },
          paint: { "text-color": M.label, ...halo } });
        over({ id: "stations", type: "symbol", source: "omt", "source-layer": "poi", minzoom: 12,
          filter: ["==", ["get", "class"], "railway"],
          layout: { "text-field": JA, "text-font": font, "text-size": 11, "icon-optional": true, "text-anchor": "top", "text-offset": [0, 0.3] },
          paint: { "text-color": M.label, ...halo } });
        over({ id: "stationdots", type: "circle", source: "omt", "source-layer": "poi", minzoom: 12, filter: ["==", ["get", "class"], "railway"],
          paint: { "circle-radius": 3, "circle-color": M.halo, "circle-stroke-color": M.label, "circle-stroke-width": 1.5 } });
        over({ id: "landmarks", type: "symbol", source: "omt", "source-layer": "poi", minzoom: 15,
          filter: ["all", ["!=", ["get", "class"], "railway"], ["<=", ["get", "rank"], 3]],
          layout: { "text-field": JA, "text-font": font, "text-size": 10.5 },
          paint: { "text-color": M.minor, ...halo } });
      } catch (e) {}
    });
  } catch (e) { map = null; }
}
let mapReady = false;
const fc = f => ({ type: "FeatureCollection", features: f });
function upsert(id, data, layer) {
  if (map.getSource(id)) map.getSource(id).setData(data);
  else { map.addSource(id, { type: "geojson", data }); map.addLayer({ id, source: id, ...layer }); }
}
let cut = Infinity;
function drawMap() {
  if (!map || !mapReady) return;
  const lines = tracks.map(t => {
    const pts = t.points.filter(p => p[0] <= cut);
    return { type: "Feature", properties: { ink: t.ink, on: !sel || sel === t.vehicle_id ? 1 : 0 }, geometry: { type: "LineString", coordinates: pts.map(p => [p[1], p[2]]) } };
  }).filter(f => f.geometry.coordinates.length > 1);
  const heads = tracks.map(t => { const pts = t.points.filter(p => p[0] <= cut); const p = pts[pts.length - 1]; return p && { type: "Feature", properties: { ink: t.ink, on: !sel || sel === t.vehicle_id ? 1 : 0 }, geometry: { type: "Point", coordinates: [p[1], p[2]] } }; }).filter(Boolean);
  const sp = speed.filter(s => (!sel || s.vehicle_id === sel) && new Date(s.started_at).getTime() <= cut).map(s => ({ type: "Feature", properties: {}, geometry: { type: "LineString", coordinates: s.path } }));
  upsert("speed", fc(sp), { type: "line", paint: { "line-color": "#b4570f", "line-width": 12, "line-opacity": 0.3 }, layout: { "line-cap": "round" } });
  upsert("routes", fc(lines), { type: "line", paint: { "line-color": ["get", "ink"], "line-width": 3, "line-opacity": ["case", ["==", ["get", "on"], 1], 1, 0.12] }, layout: { "line-cap": "round", "line-join": "round" } });
  upsert("heads", fc(heads), { type: "circle", paint: { "circle-radius": 6, "circle-color": ["get", "ink"], "circle-stroke-color": M.halo, "circle-stroke-width": 2, "circle-opacity": ["case", ["==", ["get", "on"], 1], 1, 0.2], "circle-stroke-opacity": ["case", ["==", ["get", "on"], 1], 1, 0.2] } });
  upsert("depot", fc([{ type: "Feature", properties: {}, geometry: { type: "Point", coordinates: depot } }]), { type: "circle", paint: { "circle-radius": 6, "circle-color": M.halo, "circle-stroke-color": M.depot, "circle-stroke-width": 2.5 } });
}
// The map box takes whatever height the screen leaves, so follow its size and keep the routes framed.
let fitT = 0;
new ResizeObserver(() => { if (!map) return; map.resize(); clearTimeout(fitT); fitT = setTimeout(fit, 150); }).observe(document.querySelector("#v-today .mapwrap"));
function fit() {
  if (!map) return;
  const pts = tracks.filter(t => !sel || t.vehicle_id === sel).flatMap(t => t.points.map(p => [p[1], p[2]]));
  if (pts.length < 2) return;
  const b = pts.reduce((b, p) => b.extend(p), new maplibregl.LngLatBounds(pts[0], pts[0]));
  map.fitBounds(b, { padding: { top: 56, bottom: 28, left: 24, right: 24 }, duration: matchMedia("(prefers-reduced-motion: reduce)").matches ? 0 : 600, maxZoom: 15.5 });
}

// ---------- replay ----------
const PLAY = `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true"><path d="M4 2.5v11l9-5.5z" fill="currentColor"/></svg>`, PAUSE = `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true"><path d="M4 2.5h3v11H4zm5 0h3v11H9z" fill="currentColor"/></svg>`;
let playing = null;
function range() { const t = tracks.filter(t => t.vehicle_id === sel)[0]; return t && t.points.length ? [t.points[0][0], t.points[t.points.length - 1][0]] : null; }
function setCut(v) {
  const r = range(); if (!r) { cut = Infinity; return; }
  cut = v >= 1000 ? Infinity : r[0] + (r[1] - r[0]) * v / 1000;
  $("rtime").textContent = hm(new Date(cut === Infinity ? r[1] : cut).toISOString());
  drawMap();
}
$("scrub").addEventListener("input", e => { stop(); setCut(+e.target.value); });
function stop() { if (playing) { cancelAnimationFrame(playing); playing = null; $("play").innerHTML = PLAY; } }
$("play").addEventListener("click", () => {
  if (playing) return stop();
  const s = $("scrub"); if (+s.value >= 1000) s.value = 0;
  $("play").innerHTML = PAUSE;
  let last = performance.now();
  const step = now => { s.value = Math.min(1000, +s.value + (now - last) / 12); last = now; setCut(+s.value); if (+s.value < 1000) playing = requestAnimationFrame(step); else stop(); };
  playing = requestAnimationFrame(step);
});

// ---------- today ----------
function chips() {
  const all = `<button class="chip${sel ? "" : " on"}" data-v="">全車 ${board.length}</button>`;
  if (!board.length) { $("chips").innerHTML = ""; return; }
  $("chips").innerHTML = all + board.map(b => `<button class="chip${sel === b.vehicle_id ? " on" : ""}${b.locked_reason ? " lock" : ""}" data-v="${esc(b.vehicle_id)}"><i style="background:${esc(b.ink)}"></i>${esc(b.vehicle)}</button>`).join("");
}
$("chips").addEventListener("click", e => {
  const c = e.target.closest(".chip"); if (!c) return;
  sel = c.dataset.v || null; stop(); $("scrub").value = 1000; cut = Infinity;
  $("replay").hidden = !sel; if (sel) setCut(1000);
  chips(); renderToday(); drawMap(); fit();
});
let alerts = [], vans = [];
const md = d => new Date(d + "T00:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, month: "long", day: "numeric" });
function dueList() {
  const kinds = [["shaken_due", "車検", "Shaken"], ["periodic_inspection_due", "定期点検", "12-month"], ["insurance_due", "保険", "Insurance"]];
  return vans.flatMap(v => kinds.filter(k => v[k[0]] && daysTo(v[k[0]]) <= 30).map(k => ({ v, label: k[1], en: k[2], date: v[k[0]], n: daysTo(v[k[0]]) })))
    .concat(comp.filter(c => !c.due || daysTo(c.due) <= 30).map(c => ({ v: { name: c.name, ink: "var(--muted)" }, label: c.note, date: c.due, n: c.due ? daysTo(c.due) : 0, href: c.kind === "届出" ? "#team" : "#vehicles" })))
    .sort((a, b) => a.n - b.n);
}
const pos = iso => Math.max(0, Math.min(100, (jstHour(new Date(iso)) - 6) / 16 * 100));
function strip(b) {
  const t = tracks.find(t => t.vehicle_id === b.vehicle_id), p = t?.points || [];
  const run = p.length > 1 ? `<i class="run" style="left:${pos(new Date(p[0][0]).toISOString())}%;width:${Math.max(1, pos(new Date(p[p.length - 1][0]).toISOString()) - pos(new Date(p[0][0]).toISOString()))}%;background:${esc(b.ink)}"></i>` : "";
  const tk = (iso, bad) => iso ? `<i class="tk${bad ? " bad" : ""}" style="left:calc(${pos(iso)}% - 1px)"></i>` : "";
  return `<span class="strip" title="乗車前 ${hm(b.pre_at)}・乗車後 ${hm(b.post_at)}">${run}${tk(b.pre_at, b.pre_alcohol > 0)}${tk(b.post_at, b.post_alcohol > 0)}${isToday() ? `<i class="now" style="left:${pos(new Date().toISOString())}%"></i>` : ""}</span>`;
}
function renderToday() {
  const working = board.filter(b => !b.rest), n = working.length, checked = working.filter(b => b.pre_at).length, resting = board.length - n;
  const needs = alerts.filter(a => a.kind !== "due_date"), dues = dueList();
  const km = board.reduce((s, b) => s + (b.distance_m_today || 0), 0) / 1000, driving = board.filter(b => b.distance_m_today > 0).length;
  const kp = (ja, en, val, unit, cap, warn) => `<div class="${warn ? "w" : ""}"><dl><dt>${ja}</dt><dd>${val}${unit ? `<small>${unit}</small>` : ""}</dd></dl><p>${cap}</p></div>`;
  $("kpis").innerHTML =
    kp("乗車前点検", "", `${checked}`, `/ ${n}台`, board.length ? `未実施 ${n - checked}台${resting ? `・休み ${resting}台` : ""}` : "車両なし", n && checked < n && isToday()) +
    kp("要確認", "", `${needs.length + rollN}`, "件", rollN ? `点呼の確認 ${rollN}件・アラート ${needs.length}件` : "アルコール・点検・速度", needs.length + rollN > 0) +
    kp("走行距離", "", km.toFixed(1), "km", `${board.length}台中 ${driving}台が運行`) +
    kp("30日以内の期限", "", `${dues.length}`, "件", "車検・点検・保険・検知器", dues.length > 0);
  // The one finding, under the title
  const alc = needs.find(a => a.kind === "alcohol"), late = working.filter(b => !b.pre_at);
  $("todo").hidden = board.length > 0;
  $("daytitle").textContent = isToday() ? "今日の運行" : `${md(day)}の運行`;
  $("finding").innerHTML = !board.length ? "まだ車両がありません。車両を追加すると、地図と点検表が動き始めます。"
    : alc ? `<b>${esc(alc.title)}</b> ${esc(alc.body || "")}`
    : needs.length ? `<b>${needs.length}件の確認待ち</b>　${esc(needs[0].title)}`
    : !isToday() ? `${n}台が運行、${resting}台が休み。走行 ${km.toFixed(1)} km。`
    : late.length && jstHour() >= 9 ? `<b>乗車前点検が未実施: ${late.map(b => esc(b.vehicle)).join("、")}</b>`
    : `本日の点検はすべて問題ありません。${resting ? `休み ${resting}台。` : ""}`;
  const rollRow = rollN ? `<div><div><b>点呼の確認待ち ${rollN}件</b><p>乗車前・乗車後チェックに安全運転管理者の確認が必要です。</p></div><a class="btn" href="#roll">確認する</a></div>` : "";
  $("alerts").innerHTML = rollRow + (needs.length ? needs.map(a => `<div><div><b>${esc(a.title)}</b><p>${esc(a.body)}</p></div><button class="btn${a.kind === "alcohol" ? "" : " ghost"}" data-i="${alerts.indexOf(a)}">${a.kind === "alcohol" ? "指示を記録" : "確認"}</button></div>`).join("")
    : rollN ? "" : `<p class="empty">確認待ちはありません。</p>`);
  $("dues").innerHTML = dues.length ? dues.slice(0, 5).map(d => `<div><div><b><span class="van" style="background:${esc(d.v.ink)}"></span>${esc(d.v.name)}　${d.label}</b><p>${d.date ? (d.n < 0 ? `${md(d.date)}・${-d.n}日過ぎています` : `${md(d.date)}まで・あと${d.n}日`) : "上限に近づいています"}</p></div><a class="btn ghost" href="${d.href || "#vehicles"}">${d.href === "#team" ? "管理者" : d.href ? "検知器" : "車両"}</a></div>`).join("")
    : `<p class="empty">${n ? "30日以内の期限はありません。" : "車両を追加すると車検・点検・保険の期限がここに出ます。"}</p>`;
  $("boardcount").textContent = board.length ? `${board.length}台` : "";
  const mg = (v, at) => at ? `<span class="${v > 0 ? "wa" : ""}">${Number(v).toFixed(2)}</span>` : "";
  const rep = b => b.rest ? "" : b.approved_at ? `<span class="ok">確認済み</span>` : b.submitted_at ? `<button class="btn ghost sm" data-r="${esc(b.report_id)}">確認</button>` : b.locked_reason && !b.post_at ? `<span class="mut">運転不可</span>` : b.pre_at && !b.post_at && isToday() ? `<span class="mut">運行中</span>` : !b.pre_at ? "" : `<span class="pill">未提出</span>`;
  $("board").tBodies[0].innerHTML = board.length ? board.map(b => `<tr class="click${sel === b.vehicle_id ? " sel" : ""}" data-v="${esc(b.vehicle_id)}">
    <td class="vn"><span class="van" style="background:${esc(b.ink)}"></span>${esc(b.vehicle)}${b.locked_reason ? ` <span class="pill" title="アルコール検知のため運転不可">ロック</span>` : ""}</td>
    <td class="dr">${b.driver ? esc(b.driver) : `<span class="mut">—</span>`}</td>
    <td class="num" data-l="乗車前">${b.pre_at && !b.inspection_ok ? `<span class="pill" title="日常点検で要確認">点検</span> ` : ""}${b.pre_at ? mg(b.pre_alcohol, b.pre_at) : b.rest ? `<span class="pill n">${esc(b.holiday || "休み")}</span>` : `<span class="pill">未実施</span>`}${b.holiday_work ? ` <span class="pill hol">休日出勤</span>` : ""}</td>
    <td class="num" data-l="乗車後">${b.post_at ? mg(b.post_alcohol, b.post_at) : `<span class="mut">—</span>`}</td>
    <td class="st">${strip(b)}</td>
    <td class="num" data-l="走行">${(b.distance_m_today / 1000).toFixed(1)}<small> km</small></td>
    <td data-l="日報" title="${esc(b.note || "")}">${rep(b)}</td></tr>`).join("")
    : `<tr><td colspan="7"><p class="empty">車両がまだありません。<br><a class="btn" href="#vehicles">車両を追加</a></p></td></tr>`;
}
$("board").addEventListener("click", async e => {
  const a = e.target.closest("button[data-r]");
  if (a) { e.stopPropagation(); a.disabled = true; try { await api.approve(a.dataset.r); await loadToday(); } catch (err) { alertErr(err); a.disabled = false; } return; }
  const r = e.target.closest("tr[data-v]"); if (r) $("chips").querySelector(`[data-v="${CSS.escape(r.dataset.v)}"]`)?.click(); });

let current = null;
// Kinds that confirm a check: the manager states how they confirmed it (never copied from the driver).
const CHECKISH = new Set(["alcohol", "inspection", "check"]);
function openConfirm(c, instr) {
  current = c;
  $("ctitle").textContent = c.title; $("cbody").textContent = c.body || "";
  $("cinstr").value = instr;
  $("cunlock").parentElement.hidden = c.kind !== "alcohol"; $("cunlock").checked = false;
  const m = CHECKISH.has(c.kind); $("cmethod").parentElement.hidden = !m; $("cmethod").required = m; $("cmethod").value = "";
  $("clate").hidden = !(c.age_min > 30); $("clate").textContent = c.age_min > 30 ? `チェックから${c.age_min >= 120 ? Math.floor(c.age_min / 60) + "時間" : c.age_min + "分"}たっています。記録簿には「事後確認」と残ります。` : "";
  $("confirm").showModal();
}
$("alerts").addEventListener("click", e => {
  const b = e.target.closest("button[data-i]"); if (!b) return;
  const a = alerts[+b.dataset.i];
  openConfirm(a, a.kind === "alcohol" ? "本日の運転禁止。帰宅を指示。" : a.kind === "speeding" ? "制限速度を守るよう指導。" : "確認済み。");
});
$("ccancel").addEventListener("click", () => $("confirm").close());
$("cform").addEventListener("submit", async e => {
  e.preventDefault();
  try { await api.resolve(current, $("cinstr").value.trim(), $("cunlock").checked, $("cmethod").value || null); $("confirm").close(); await (location.hash === "#roll" ? loadRoll() : loadToday()); }
  catch (err) { $("cbody").textContent = "保存できませんでした: " + err.message; }
});

const dayLabel = () => { $("daytext").textContent = new Date(day + "T12:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, month: "long", day: "numeric", weekday: "short" }); };
function setDay(d) { day = d > localDay() ? localDay() : d; $("day").value = day; dayLabel(); sel = null; $("replay").hidden = true; cut = Infinity; loadToday().then(() => setTimeout(fit, 50)); }
$("day").addEventListener("change", e => e.target.value && setDay(e.target.value));
$("dtoday").addEventListener("click", () => setDay(localDay()));
const shift = n => setDay(addDays(day, n));
$("dprev").addEventListener("click", () => shift(-1)); $("dnext").addEventListener("click", () => shift(1));
async function loadToday() {
  [board, alerts, tracks, speed, vans, comp] = await Promise.all([api.board(), api.alerts(), api.tracks(), api.speed(), api.vehicles(), api.compliance()]);
  rollBadge();
  chips(); renderToday(); drawMap();
  $("fresh").textContent = isToday() ? `${hm(new Date().toISOString())} 更新・1分ごとに自動更新` : `${md(day)}の記録`;
  $("dnext").disabled = isToday(); $("dtoday").hidden = isToday();
}

// ---------- other views ----------
async function loadVehicles() {
  loadDetectors(); loadHolidays();
  const vs = await api.vehicles();
  $("dvan").innerHTML = vs.map(v => `<option value="${esc(v.id)}">${esc(v.name)}</option>`).join("");
  const due = s => { if (!s) return `<span class="mut">—</span>`; const n = daysTo(s); return n <= 30 ? `<span class="pill">${md(s)}・あと${n}日</span>` : md(s); };
  $("vtable").tBodies[0].innerHTML = (vs.map(v => `<tr><td data-l="車両"><span class="van" style="background:${esc(v.ink)}"></span>${esc(v.name)}</td><td data-l="ナンバー">${esc(v.plate || "")}</td><td data-l="車検">${due(v.shaken_due)}</td><td data-l="定期点検">${due(v.periodic_inspection_due)}</td><td data-l="保険">${due(v.insurance_due)}</td><td data-l="状態">${v.locked_reason ? `<span class="pill">ロック中</span>` : `<span class="ok">運行可</span>`}</td></tr>`).join("") || `<tr><td colspan="6"><p class="empty">まだ車両がありません。上のフォームから追加してください。</p></td></tr>`);
}
let recs = [];
const KIND = { pre: "乗車前", post: "乗車後" }, METH = { in_person: "対面", remote_video: "ビデオ通話", remote_phone: "電話" };
const FIELD = { note: "点検・その他", instruction: "指示事項", method: "確認方法", vehicle: "車両", alcohol_mg_per_l: "結果 mg/L", kind: "種別" };
const when = iso => new Date(iso).toLocaleString("ja-JP", { timeZone: TZ, month: "numeric", day: "numeric", hour: "2-digit", minute: "2-digit" });
async function loadRecords() {
  const m = $("month").value; $("print").href = `book.html?m=${m}${demo ? "&demo" : ""}`;
  recs = await api.book(m); loadIncidents();
  $("rtable").tBodies[0].innerHTML = recs.map((r, i) => `<tr><td>${esc(when(r.checked_at))}</td><td>${KIND[r.kind]}</td><td>${esc(r.driver)}</td><td>${esc(r.vehicle)}</td><td>${METH[r.method] || esc(r.method)}</td><td>${esc(r.detector || "—")}</td><td class="num ${r.alcohol_mg_per_l > 0 ? "wa" : ""}">${Number(r.alcohol_mg_per_l).toFixed(2)}</td>
    <td>${r.confirmed_at ? `${esc(r.confirmed_name || "")}<small> ${esc(r.confirmed_role || "")}・${METH[r.confirm_method] || ""}</small>${r.late_confirm ? `<span class="pill">事後確認</span>` : ""}` : `<span class="pill">未確認</span>`}</td>
    <td>${esc(r.instruction || "")}${(r.corrections || []).map(c => `<span class="fix">訂正 ${esc(FIELD[c.field] || c.field)}: ${esc(c.new)}（${esc(c.reason)}・${esc(c.by)}）</span>`).join("")}</td>
    <td><button class="link" data-x="${i}">訂正</button></td></tr>`).join("") || `<tr><td colspan="10" class="empty">この月の記録はありません。</td></tr>`;
}
$("month").addEventListener("change", loadRecords);
$("csv").addEventListener("click", async () => {
  const head = ["日時", "種別", "運転者", "車両", "ナンバー", "確認方法", "検知器", "アルコール(mg/L)", "体調", "日常点検", "確認者", "確認者の役職", "確認の方法", "確認日時", "確認までの分", "事後確認", "指示事項", "訂正"];
  const q = v => `"${String(v ?? "").replace(/"/g, '""')}"`;
  const csv = [head.map(q).join(",")].concat(recs.map(r => [new Date(r.checked_at).toLocaleString("ja-JP", { timeZone: TZ }), KIND[r.kind], r.driver, r.vehicle, r.plate, METH[r.method], r.detector, Number(r.alcohol_mg_per_l).toFixed(2), r.feeling_ok ? "良" : "不良", r.inspection_ok ? "良" : "要確認", r.confirmed_name, r.confirmed_role, METH[r.confirm_method] || "", r.confirmed_at ? new Date(r.confirmed_at).toLocaleString("ja-JP", { timeZone: TZ }) : "", r.confirm_delay_min ?? "", r.late_confirm ? "事後確認" : "", r.instruction, (r.corrections || []).map(c => `${FIELD[c.field] || c.field}: ${c.new}（${c.reason}・${c.by}）`).join(" / ")].map(q).join(","))).join("\n");
  try { await navigator.clipboard.writeText(csv); $("copied").textContent = `${recs.length}件をコピーしました`; }
  catch { $("copied").textContent = "コピーできませんでした"; }
});
let fixing = null;
$("rtable").addEventListener("click", e => {
  const b = e.target.closest("button[data-x]"); if (!b) return;
  fixing = recs[+b.dataset.x];
  $("fbody").textContent = `${when(fixing.checked_at)} ${KIND[fixing.kind]} ${fixing.driver} ${fixing.vehicle}`;
  $("fvalue").value = ""; $("freason").value = ""; $("fix").showModal();
});
$("fcancel").addEventListener("click", () => $("fix").close());
$("fform").addEventListener("submit", async e => {
  e.preventDefault();
  try { await api.correct(fixing.id, $("ffield").value, $("fvalue").value.trim(), $("freason").value.trim()); $("fix").close(); loadRecords(); }
  catch (err) { $("fbody").textContent = "保存できませんでした: " + err.message; }
});

// ---------- 点呼: confirmation queue ----------
let pend = [], rollN = 0;
async function rollBadge() {
  const to = localDay(), f = addDays(to, -30);
  const n = (await api.pending(f, to).catch(() => [])).length;
  $("rollbadge").hidden = !n; $("rollbadge").textContent = n;
  if (n !== rollN) { rollN = n; if (!location.hash || location.hash === "#today") renderToday(); }
}
async function loadRoll() {
  const to = localDay(), from = addDays(to, -30);
  const [p, miss] = await Promise.all([api.pending(from, to), api.missing(from, to)]);
  const flagged = p.filter(r => r.flagged); pend = p.filter(r => !r.flagged);
  $("rollbadge").hidden = !p.length; $("rollbadge").textContent = p.length; rollN = p.length;
  $("flagged").innerHTML = flagged.map((r, i) => `<div><div><b><span class="van" style="background:${esc(r.ink)}"></span>${esc(r.vehicle)}　${esc(r.driver)}　${KIND[r.kind]}</b><p>${esc(when(r.checked_at))}・${r.alcohol_mg_per_l > 0 ? `アルコール ${Number(r.alcohol_mg_per_l).toFixed(2)} mg/L` : !r.feeling_ok ? "体調不良の申告" : `点検: ${esc(r.note || "要確認")}`}</p></div>${r.own ? `<span class="mut">自分のチェックは副管理者が確認</span>` : `<button class="btn" data-f="${i}">確認して記録</button>`}</div>`).join("") || `<p class="empty">問題のあるチェックはありません。</p>`;
  $("flagged").onclick = e => { const b = e.target.closest("button[data-f]"); if (!b) return; const r = flagged[+b.dataset.f];
    const kind = r.alcohol_mg_per_l > 0 ? "alcohol" : "inspection";
    openConfirm({ kind, ref_id: r.id, age_min: r.age_min, title: `${r.vehicle} ${r.driver} ${KIND[r.kind]}`, body: when(r.checked_at) }, kind === "alcohol" ? "本日の運転禁止。帰宅を指示。" : "整備担当が確認し、運行可。"); };
  const fresh = pend.filter(r => !r.own && r.age_min <= 30).length;
  $("pendcount").textContent = pend.length ? `${pend.length}件・すべて 0.00 mg/L、体調・点検とも問題なし${fresh < pend.length ? `。30分を過ぎたものは1件ずつ確認` : ""}` : "";
  $("ptable").tBodies[0].innerHTML = pend.map((r, i) => `<tr><td class="pk">${!r.own && r.age_min <= 30 ? `<input type="checkbox" data-p="${i}" checked aria-label="選ぶ">` : ""}</td><td class="pt">${esc(when(r.checked_at))}</td><td class="pkind">${KIND[r.kind]}</td><td class="pd">${esc(r.driver)}</td><td class="pv"><span class="van" style="background:${esc(r.ink)}"></span>${esc(r.vehicle)}</td><td class="pm">${METH[r.method]}</td><td class="num pr">${Number(r.alcohol_mg_per_l).toFixed(2)}<small class="ph"> mg/L</small></td>
    <td class="pa">${r.own ? `<span class="mut">自分のチェック</span>` : r.age_min > 30 ? `<button class="link" data-one="${i}">確認する</button>` : `<span class="mut">${r.age_min}分前</span><button class="btn ghost ph" data-one="${i}">確認する</button>`}</td></tr>`).join("") || `<tr><td colspan="8"><p class="empty">確認待ちはありません。</p></td></tr>`;
  $("pall").checked = true; $("pall").hidden = !fresh; $("pmethod").parentElement.hidden = $("confirmall").hidden = !fresh; syncConfirm();
  $("missing").innerHTML = miss.map(m => `<div><div><b>${esc(m.vehicle)}　${esc(m.driver)}</b><p>${md(m.day)}・乗車前 ${hm(m.pre_at)}、乗車後のチェックなし</p></div><span class="pill">未実施</span></div>`).join("") || `<p class="empty">ありません。</p>`;
}
const picked = () => [...$("ptable").querySelectorAll("input[data-p]:checked")].map(c => pend[+c.dataset.p].id);
function syncConfirm() { const n = picked().length; $("confirmall").disabled = !n || !$("pmethod").value; $("confirmall").textContent = n ? `まとめて確認（${n}件）` : "まとめて確認"; }
$("ptable").addEventListener("click", e => { const b = e.target.closest("button[data-one]"); if (!b) return; const r = pend[+b.dataset.one];
  openConfirm({ kind: "check", ref_id: r.id, age_min: r.age_min, title: `${r.vehicle} ${r.driver} ${KIND[r.kind]}`, body: `${when(r.checked_at)}・${METH[r.method]}・${Number(r.alcohol_mg_per_l).toFixed(2)} mg/L` }, r.kind === "post" ? "異常なし。" : "異常なし。運行可。"); });
$("ptable").addEventListener("change", e => { if (e.target.id === "pall") $("ptable").querySelectorAll("input[data-p]").forEach(c => c.checked = e.target.checked); syncConfirm(); });
$("pmethod").addEventListener("change", syncConfirm);
$("confirmall").addEventListener("click", async () => {
  $("confirmall").disabled = true;
  try { const n = await api.confirmMany(picked(), $("pmethod").value); $("confirmed").textContent = `${n}件を確認しました`; await loadRoll(); }
  catch (err) { alertErr(err); syncConfirm(); }
});

// ---------- registers ----------
async function loadDetectors() {
  const ds = await api.detectors(), uses = await Promise.all(ds.map(d => api.detectorUses(d.id)));
  $("dtable").tBodies[0].innerHTML = ds.map((d, i) => { const late = !d.checked_on || daysTo(d.checked_on) < -7, soon = d.sensor_due && daysTo(d.sensor_due) <= 30;
    return `<tr><td data-l="検知器">${esc(d.name)}</td><td data-l="種類">${d.kind === "portable" ? "携帯型" : "事務所"}</td><td data-l="型式・番号">${esc([d.model, d.serial].filter(Boolean).join("・"))}</td><td data-l="最終点検">${d.checked_on ? (late ? `<span class="pill">${md(d.checked_on)}</span>` : md(d.checked_on)) : `<span class="pill">未記録</span>`}</td><td data-l="センサー交換">${d.sensor_due ? (soon ? `<span class="pill">${md(d.sensor_due)}・あと${daysTo(d.sensor_due)}日</span>` : md(d.sensor_due)) : "—"}</td><td class="num" data-l="使用回数">${uses[i]}${d.max_uses ? ` / ${d.max_uses}` : ""}</td><td><button class="btn ghost" data-d="${esc(d.id)}">今日点検した</button></td></tr>`; }).join("")
    || `<tr><td colspan="7"><p class="empty">検知器がまだ登録されていません。直行・直帰する車には携帯型を登録してください。</p></td></tr>`;
}
$("dtable").addEventListener("click", async e => { const b = e.target.closest("button[data-d]"); if (!b) return; try { await api.detectorChecked(b.dataset.d); loadDetectors(); } catch (err) { alertErr(err); } });
$("dform").addEventListener("submit", async e => {
  e.preventDefault();
  const port = $("dkind").value === "portable";
  try { await api.addDetector({ name: $("dname").value.trim(), model: $("dmodel").value.trim() || null, serial: $("dserial").value.trim() || null, sensor_due: $("ddue").value || null, checked_on: localDay(), kind: port ? "portable" : "office", vehicle_id: port ? $("dvan").value || null : null }); e.target.reset(); $("dvan").parentElement.hidden = true; jdates(); loadDetectors(); }
  catch (err) { alertErr(err); }
});
async function loadManagers(team) {
  const ms = await api.managers(), role = { manager: "安全運転管理者", deputy: "副安全運転管理者" };
  $("suser").innerHTML = team.filter(m => m.role !== "driver").map(m => `<option value="${esc(m.user_id)}">${esc(m.display_name)}</option>`).join("");
  $("stable").tBodies[0].innerHTML = ms.map(m => `<tr><td data-l="名前">${esc(m.name)}</td><td data-l="役職">${role[m.role]}</td><td data-l="選任日">${md(m.appointed_on)}</td><td data-l="届出日">${m.notified_on ? md(m.notified_on) : `<span class="pill">未届出・${md(m.appointed_on)}から15日以内</span>`}</td><td><button class="btn ghost" data-s="${esc(m.id)}">解任</button></td></tr>`).join("")
    || `<tr><td colspan="5"><p class="empty">まだ登録がありません。5台以上（または定員11人以上の車1台以上）の事業所では選任が必要です。</p></td></tr>`;
}
$("stable").addEventListener("click", async e => { const b = e.target.closest("button[data-s]"); if (!b) return; if (!confirm("解任日を今日にして、一覧から外しますか？")) return; try { await api.endManager(b.dataset.s); loadTeam(); } catch (err) { alertErr(err); } });
$("sform").addEventListener("submit", async e => {
  e.preventDefault(); const sel = $("suser").selectedOptions[0];
  try { await api.addManager({ user_id: sel.value, name: sel.textContent, role: $("srole").value, appointed_on: $("sfrom").value, notified_on: $("snote").value || null }); e.target.reset(); loadTeam(); }
  catch (err) { alertErr(err); }
});
async function loadTeam() {
  const t = await api.team();
  const role = { driver: "ドライバー", manager: "管理者", admin: "管理者（オーナー）" };
  loadManagers(t);
  const myId = live ? (await sb.auth.getUser()).data.user?.id : null;
  const loc = { when_in_use: "位置情報「使用中のみ」", denied: "位置情報オフ", off: "位置情報オフ" };
  $("ttable").tBodies[0].innerHTML = t.map(m => `<tr class="${m.active === false ? "off" : ""}"><td>${esc(m.display_name)}</td><td>${role[m.role] || esc(m.role)}</td>
    <td>${m.active === false ? `<span class="mut">無効（${m.left_on ? md(m.left_on) : ""}）</span>` : loc[m.location_status] ? `<span class="pill">${loc[m.location_status]}</span>` : `<span class="mut">有効</span>`}</td>
    <td>${m.role !== "driver" ? `<span class="mut">—</span>` : m.location_consent_at ? `${md(m.location_consent_at.slice(0, 10))} 同意` : `<span class="pill">未同意</span>`}</td>
    <td class="row">${m.active !== false && m.role === "driver" ? `<button class="btn ghost" data-u="${esc(m.user_id)}" data-r="manager">管理者にする</button>` : ""}${m.active !== false && m.role === "manager" && m.user_id !== myId ? `<button class="btn ghost" data-u="${esc(m.user_id)}" data-r="driver">ドライバーにする</button>` : ""}${m.role !== "admin" && m.user_id !== myId ? `<button class="btn ghost" data-act="${esc(m.user_id)}" data-on="${m.active === false ? 1 : 0}">${m.active === false ? "有効に戻す" : "退職・無効にする"}</button>` : ""}</td></tr>`).join("");
}
$("ttable").addEventListener("click", async e => {
  const a = e.target.closest("button[data-act]");
  if (a) { const on = a.dataset.on === "1"; if (!on && !confirm("この人はアプリもダッシュボードも使えなくなります。記録は残ります。無効にしますか？")) return; try { await api.setActive(a.dataset.act, on); loadTeam(); } catch (err) { alertErr(err); } return; }
  const b = e.target.closest("button[data-u]"); if (!b) return; try { await api.setRole(b.dataset.u, b.dataset.r); loadTeam(); } catch (err) { alertErr(err); } });
$("vform").addEventListener("submit", async e => {
  e.preventDefault();
  const v = { name: $("vname").value.trim(), plate: $("vplate").value.trim() || null, shaken_due: $("vshaken").value || null, periodic_inspection_due: $("vperiodic").value || null };
  try { await api.addVehicle(v); e.target.reset(); loadVehicles(); } catch (err) { alertErr(err); }
});
// ---------- invites, 氏名, holidays, incidents ----------
$("iform").addEventListener("submit", async e => { e.preventDefault();
  try { const c = await api.createInvite($("iname").value.trim()); $("icode").hidden = false; $("icode").textContent = c; $("iname").value = ""; } catch (err) { alertErr(err); } });
$("rename").addEventListener("click", () => { $("nname").value = $("user").textContent; $("namedlg").showModal(); });
$("ncancel").addEventListener("click", () => $("namedlg").close());
$("nform").addEventListener("submit", async e => { e.preventDefault();
  try { await api.setMyName($("nname").value.trim()); $("user").textContent = $("nname").value.trim(); $("avatar").textContent = $("nname").value.trim().slice(0, 1); $("namedlg").close(); if (location.hash === "#team") loadTeam(); } catch (err) { alertErr(err); } });
async function loadHolidays() {
  const hs = await api.holidays();
  $("hlist").innerHTML = hs.map(h => `<div><div><b>${esc(h.name)}</b><p>${esc(new Date(h.day + "T12:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, year: "numeric", month: "long", day: "numeric", weekday: "short" }))}</p></div><button class="btn ghost" data-h="${esc(h.day)}">削除</button></div>`).join("")
    || `<p class="empty">休日がまだありません。「祝日・年末年始を入れる」で今年と来年の祝日が入ります。</p>`;
}
$("hlist").addEventListener("click", async e => { const b = e.target.closest("button[data-h]"); if (!b) return; try { await api.delHoliday(b.dataset.h); loadHolidays(); } catch (err) { alertErr(err); } });
$("hjp").addEventListener("click", async () => { try { await api.addJpHolidays(); loadHolidays(); } catch (err) { alertErr(err); } });
$("hform").addEventListener("submit", async e => { e.preventDefault(); try { await api.addHoliday($("hday").value, $("hname").value.trim()); e.target.reset(); jdates(); loadHolidays(); } catch (err) { alertErr(err); } });
$("dkind").addEventListener("change", () => { $("dvan").parentElement.hidden = $("dkind").value !== "portable"; });
let incs = [];
async function loadIncidents() {
  incs = await api.incidents(addDays(localDay(), -90), localDay());
  const K = { accident: "事故", near_miss: "ヒヤリハット", damage: "車両の損傷" };
  $("ilist").innerHTML = incs.map((r, i) => `<div><div><b><span class="van" style="background:${esc(r.ink || "#888")}"></span>${esc(r.vehicle || "")}　${esc(r.driver || "")}　${K[r.kind]}</b>
    <p>${esc(when(r.occurred_at))}${r.place ? "・" + esc(r.place) : ""}${r.injured ? "・けが人あり" : ""}${r.police ? "・警察に届出済み" : ""}${r.photos ? `・写真${r.photos}枚` : ""}</p><p>${esc(r.description)}</p>${r.manager_note ? `<p class="mut">対応: ${esc(r.manager_note)}</p>` : ""}</div>
    ${r.reviewed_at ? `<span class="ok">確認済み</span>` : `<button class="btn" data-inc="${i}">確認して記録</button>`}</div>`).join("") || `<p class="empty">過去90日の報告はありません。</p>`;
}
$("ilist").addEventListener("click", e => { const b = e.target.closest("button[data-inc]"); if (!b) return; const r = incs[+b.dataset.inc];
  openConfirm({ kind: "incident", ref_id: r.id, title: `${r.vehicle || ""} ${r.driver || ""}`, body: r.description }, "内容を確認。再発防止を指導。"); });
// Date fields read as Japanese everywhere: the browser's own date text follows the computer's language, so cover it.
function jdates() {
  document.querySelectorAll('input[type=date]:not(#day)').forEach(inp => {
    let w = inp.parentElement.classList.contains("jdate") ? inp.parentElement : null;
    if (!w) { w = document.createElement("span"); w.className = "jdate"; inp.before(w); w.append(document.createElement("span"), inp); inp.addEventListener("change", () => jdates()); }
    const t = w.firstChild;
    t.className = inp.value ? "" : "ph";
    t.textContent = inp.value ? new Date(inp.value + "T12:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, year: "numeric", month: "long", day: "numeric", weekday: "short" }) : "日付を選ぶ";
  });
}
jdates();
document.addEventListener("reset", () => setTimeout(jdates));
// The map style is picked for light or dark when the page opens; follow a change of the computer's setting.
matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => location.reload());

function alertErr(err) { $("demo-note").hidden = false; $("demo-note").textContent = "エラー: " + err.message; }

// ---------- routing ----------
let pmap = null, smap = null, plans = [];
function miniMap(id) {
  if (!window.maplibregl) return null;
  const m = new maplibregl.Map({ container: id, center: depot, zoom: 12.6, attributionControl: { compact: true },
    style: { version: 8, glyphs: "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf", sources: {}, layers: [{ id: "bg", type: "background", paint: { "background-color": paper } }] },
    localIdeographFontFamily: "'Hiragino Sans', 'IBM Plex Sans JP', 'Noto Sans JP', sans-serif" });
  m.on("error", () => {});
  m.on("load", () => { try {
    m.addSource("omt", { type: "vector", url: "https://tiles.openfreemap.org/planet", attribution: "© OpenStreetMap · OpenFreeMap" });
    m.addLayer({ id: "water", type: "fill", source: "omt", "source-layer": "water", paint: { "fill-color": M.water } });
    m.addLayer({ id: "roads", type: "line", source: "omt", "source-layer": "transportation", paint: { "line-color": M.road, "line-width": ["interpolate", ["linear"], ["zoom"], 11, 0.5, 16, 3] } });
  } catch (e) {} m._ready = true; m.fire("kfready"); });
  return m;
}
const whenReady = (m, f) => m && (m._ready ? f() : m.once("kfready", f));
function put(m, id, data, layer) { if (m.getSource(id)) m.getSource(id).setData(data); else { m.addSource(id, { type: "geojson", data }); m.addLayer({ id, source: id, ...layer }); } }
const fitTo = (m, coords, pad = 40) => { if (coords.length < 2) return; const b = coords.reduce((b, p) => b.extend(p), new maplibregl.LngLatBounds(coords[0], coords[0])); m.fitBounds(b, { padding: pad, duration: 0, maxZoom: 15 }); };
async function showPlan(i) {
  const p = plans[i]; if (!p) return;
  document.querySelectorAll("#sugg button").forEach((b, k) => b.classList.toggle("on", k === i));
  const d = await api.plan(p.vehicle_id, p.day); if (!d) return;
  const actual = (d.actual || []).map(g => ({ type: "Feature", properties: {}, geometry: g }));
  const best = d.best ? [{ type: "Feature", properties: {}, geometry: d.best }] : [];
  // Number the stops in the suggested order: each stop takes its place along the suggested line.
  const bc = d.best?.coordinates || [], st = d.stops || [];
  const near = q => { let bi = 0, bd = Infinity; bc.forEach((c, i) => { const dd = (c[0] - q[0]) ** 2 + (c[1] - q[1]) ** 2; if (dd < bd) { bd = dd; bi = i; } }); return bi; };
  const order = st.map((q, i) => ({ i, k: near(q) })).sort((a, b) => a.k - b.k || a.i - b.i), rank = [];
  order.forEach((o, n) => { rank[o.i] = n + 1; });
  const moved = st.map((q, i) => ({ q, was: i + 1, now: rank[i] })).filter(x => Math.abs(x.now - x.was) >= 2);
  const pts = st.map((q, i) => ({ type: "Feature", properties: { n: String(rank[i]), m: Math.abs(rank[i] - (i + 1)) >= 2 ? 1 : 0 }, geometry: { type: "Point", coordinates: [q[0], q[1]] } }));
  $("plegend").innerHTML = `<span><i class="dash"></i>実際 ${(p.actual_m / 1000).toFixed(1)} km</span><span><i style="background:${esc(p.ink)}"></i>提案 ${(p.best_m / 1000).toFixed(1)} km</span><span class="mut">番号は順番が変わる訪問先（提案の順）</span>`
    + (moved.length ? `<ul class="moves">${moved.slice(0, 3).map(x => `<li><b>${esc(x.q[2] || "訪問先")}</b>　${x.was}番目 → <b>${x.now}番目</b></li>`).join("")}${moved.length > 3 ? `<li class="mut">ほか ${moved.length - 3}件の順番が変わります</li>` : ""}</ul>` : "");
  whenReady(pmap, () => {
    // Suggested route underneath (wide, soft), the driven route on top as a thin dashed line
    put(pmap, "best", fc(best), { type: "line", paint: { "line-color": p.ink, "line-width": 4, "line-opacity": 0.6 }, layout: { "line-cap": "round", "line-join": "round" } });
    put(pmap, "actual", fc(actual), { type: "line", paint: { "line-color": dark ? "#d0d0d4" : "#3a3c3e", "line-width": 2, "line-dasharray": [2, 1.6] }, layout: { "line-join": "round" } });
    put(pmap, "pdepot", fc([{ type: "Feature", properties: {}, geometry: { type: "Point", coordinates: depot } }]), { type: "circle", paint: { "circle-radius": 6, "circle-color": M.halo, "circle-stroke-color": M.depot, "circle-stroke-width": 2.5 } });
    put(pmap, "pstops", fc(pts), { type: "circle", paint: { "circle-radius": ["case", ["==", ["get", "m"], 1], 9, 4], "circle-color": ["case", ["==", ["get", "m"], 1], p.ink, M.halo], "circle-stroke-color": p.ink, "circle-stroke-width": 1.5 } });
    // Numbers get their own source, so the dots still draw if the label font can't load
    if (!pmap.getSource("pnums")) pmap.addSource("pnums", { type: "geojson", data: fc(pts) }); else pmap.getSource("pnums").setData(fc(pts));
    if (!pmap.getLayer("pnums")) pmap.addLayer({ id: "pnums", type: "symbol", source: "pnums", filter: ["==", ["get", "m"], 1], layout: { "text-field": ["get", "n"], "text-font": ["Noto Sans Bold"], "text-size": 10, "text-allow-overlap": true },
      paint: { "text-color": ["case", ["==", ["get", "m"], 1], "#ffffff", M.label] } });
    pmap.getSource("actual").setData(fc(actual)); pmap.getSource("best").setData(fc(best)); pmap.getSource("pstops").setData(fc(pts));
    pmap.getSource("pdepot").setData(fc([{ type: "Feature", properties: {}, geometry: { type: "Point", coordinates: depot } }]));
    pmap.setPaintProperty("best", "line-color", p.ink);
    pmap.setPaintProperty("pstops", "circle-color", ["case", ["==", ["get", "m"], 1], p.ink, M.halo]); pmap.setPaintProperty("pstops", "circle-stroke-color", p.ink);
    fitTo(pmap, [...actual, ...best].flatMap(f => f.geometry.coordinates), { top: 30, left: 30, right: 30, bottom: 40 + $("plegend").offsetHeight });
  });
}
function kmChart(rows) {
  const days = [...new Set(rows.map(r => r.day))].sort(), vansIn = [...new Map(rows.map(r => [r.vehicle_id, r])).values()].sort(byVan);
  if (!days.length) { $("kmchart").innerHTML = `<p class="empty">まだ運行記録がありません。</p>`; return; }
  const tot = days.map(d => rows.filter(r => r.day === d).reduce((s, r) => s + +r.km, 0)), max = Math.max(...tot) || 1;
  const W = 1000, H = 220, L = 8, R = 60, B = 22, T = 10, bw = (W - L - R) / days.length;
  let g = "";
  for (const f of [1 / 3, 2 / 3, 1]) { const y = H - B - f * (H - B - T); g += `<line x1="${L}" x2="${W - R + 6}" y1="${y.toFixed(1)}" y2="${y.toFixed(1)}" class="grid"/><text x="${W - 2}" y="${(y + 4).toFixed(1)}" text-anchor="end" class="gl">${Math.round(max * f)} km</text>`; }
  days.forEach((d, i) => {
    let y = H - B; const part = d === localDay();
    for (const v of vansIn) { const r = rows.find(r => r.day === d && r.vehicle_id === v.vehicle_id); if (!r) continue; const h = (+r.km / max) * (H - B - T); y -= h;
      g += `<rect x="${(L + i * bw + 2).toFixed(1)}" y="${y.toFixed(1)}" width="${(bw - 4).toFixed(1)}" height="${h.toFixed(1)}" fill="${esc(v.ink)}"${part ? ` opacity=".35"` : ""}><title>${esc(v.vehicle)} ${md(d)} ${(+r.km).toFixed(1)} km${part ? "（途中）" : ""}</title></rect>`; }
    if (part) g += `<text x="${(L + i * bw + bw / 2).toFixed(1)}" y="${(y - 4).toFixed(1)}" text-anchor="middle" class="gl">途中</text>`;
    if (i % 7 === 0 || i === days.length - 1) g += `<text x="${(L + i * bw + bw / 2).toFixed(1)}" y="${H - 6}" text-anchor="middle">${new Date(d + "T12:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, month: "numeric", day: "numeric" })}</text>`;
  });
  $("kmchart").innerHTML = `<svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none" role="img" aria-label="日ごとの走行距離">${g}</svg>`;
}
async function loadInsights() {
  const T = localDay(), F = addDays(T, -30);
  const [st0, vd, sp, pl] = await Promise.all([api.stats(F, T), api.vanDays(F, T), api.spots(F, T), api.plans(F, T)]);
  const st = st0.filter(v => v.days > 0).sort(byVan), max = Math.max(...st.map(v => +v.km_per_stop || 0), 0.01);
  // One suggestion per van (its biggest), most to gain first
  const seen = new Set(); plans = pl.filter(p => !seen.has(p.vehicle_id) && seen.add(p.vehicle_id)).slice(0, 6);
  const total = pl.reduce((s, p) => s + +p.saving_m, 0) / 1000;
  $("sugg").innerHTML = plans.length ? `<p class="mut" style="padding:0 16px 10px;margin:0">30日で合計 ${total.toFixed(0)} km 短くできた計算です（${pl.length}件）。距離だけで順番を並べ替えた計算で、渋滞や納品時間の指定は考えていません。</p>` + plans.map((p, i) => `<button data-i="${i}"><span><b><span class="van" style="background:${esc(p.ink)}"></span>${md(p.day)} ${esc(p.vehicle)}</b><p>同じ訪問先で ${(p.actual_m / 1000).toFixed(1)} → ${(p.best_m / 1000).toFixed(1)} km</p></span><span class="save">−${(p.saving_m / 1000).toFixed(1)} km</span></button>`).join("")
    : `<p class="empty">運行記録がたまると、ここに提案が出ます。</p>`;
  if (!pmap) pmap = miniMap("pmap"); else pmap.resize();
  if (plans.length) showPlan(0);
  kmChart(vd);
  const top = sp.slice(0, 8), mx = Math.max(...sp.map(s => s.total_min), 1);
  $("spots").innerHTML = top.map(s => `<div class="spot"><b>${esc(s.name.replace(/^S-\d+\s*/, ""))}</b><span>${Math.floor(s.total_min / 60)}時間${s.total_min % 60}分・${s.visits}回</span></div>`).join("") || `<p class="empty">まだ記録がありません。</p>`;
  if (!smap) smap = miniMap("smap"); else smap.resize();
  whenReady(smap, () => {
    put(smap, "spots", fc(sp.map(s => ({ type: "Feature", properties: { r: 4 + 14 * s.total_min / mx, n: s.name }, geometry: { type: "Point", coordinates: [s.lon, s.lat] } }))),
      { type: "circle", paint: { "circle-radius": ["get", "r"], "circle-color": dark ? "#F0924A" : "#E07A2C", "circle-opacity": 0.55, "circle-stroke-color": dark ? "#F0924A" : "#E07A2C", "circle-stroke-width": 1 } });
    fitTo(smap, sp.map(s => [s.lon, s.lat]));
  });
  $("itable").tBodies[0].innerHTML = st.map(v => `<tr><td><span class="van" style="background:${esc(v.ink)}"></span>${esc(v.vehicle)}</td><td class="num">${v.days}<small> 日</small></td><td class="num">${Math.round(v.km)}<small> km</small></td><td class="num">${v.drive_h}<small> 時間</small></td><td class="num">${v.stops}</td><td class="num">${v.stops_per_h ?? "—"}</td><td class="num">${v.dwell_min}<small> 分</small></td><td><span class="kps"><i style="width:${Math.round(110 * v.km_per_stop / max)}px;background:${esc(v.ink)}"></i><span>${(+v.km_per_stop).toFixed(2)} km</span></span></td><td class="num ${v.speeding ? "wa" : ""}">${v.speeding}</td></tr>`).join("") || `<tr><td colspan="9"><p class="empty">まだ運行記録がありません。</p></td></tr>`;
}
$("sugg").addEventListener("click", e => { const b = e.target.closest("button[data-i]"); if (b) showPlan(+b.dataset.i); });
const views = { today: loadToday, roll: loadRoll, vehicles: loadVehicles, insights: loadInsights, records: loadRecords, team: loadTeam };
function route() {
  const v = views[location.hash.slice(1)] ? location.hash.slice(1) : "today";
  document.querySelectorAll(".view").forEach(s => s.hidden = s.id !== "v-" + v);
  document.querySelectorAll("#tabs a").forEach(a => a.classList.toggle("on", a.dataset.v === v));
  // Loading: a thin bar under the top bar. Error: a line in the view with a retry, never a blank page.
  const sec = $("v-" + v); sec.querySelector(".loaderr")?.remove();
  document.body.classList.add("busy");
  views[v]().catch(err => {
    console.error(err);
    const p = document.createElement("p"); p.className = "loaderr";
    p.innerHTML = `読み込めませんでした。電波やログインを確かめてください。<button class="btn ghost">もう一度</button>`;
    p.querySelector("button").onclick = route;
    sec.prepend(p);
  }).finally(() => document.body.classList.remove("busy"));
  if (v === "today" && map) setTimeout(() => map.resize(), 0);
}
addEventListener("hashchange", route);

function tick() { $("clock").textContent = new Date().toLocaleString("ja-JP", { timeZone: TZ, month: "long", day: "numeric", weekday: "short", hour: "2-digit", minute: "2-digit" }); }
$("copyinv").addEventListener("click", async () => { try { await navigator.clipboard.writeText($("invite").textContent); $("copyinv").textContent = "コピーしました"; } catch {} });

async function start() {
  const me = await api.me();
  $("office").textContent = me.office; $("user").textContent = me.name; $("avatar").textContent = (me.name || "?").trim().slice(0, 1); $("invite").textContent = me.invite || "—";
  // Records are kept a year: the last 13 months, labelled in Japanese
  $("month").innerHTML = [...Array(13)].map((_, i) => { const [y, m] = localDay().split("-").map(Number), k = y * 12 + (m - 1) - i, Y = Math.floor(k / 12), M = k % 12 + 1; return `<option value="${Y}-${String(M).padStart(2, "0")}">${Y}年${M}月</option>`; }).join("");
  $("day").value = day; $("day").max = localDay(); dayLabel();
  depot = await api.depot().catch(() => D.depot);
  makeMap(); route(); setTimeout(fit, 400);
  tick(); setInterval(tick, 30000);
  setInterval(() => { if ((!location.hash || location.hash === "#today") && isToday()) loadToday(); }, 60000);
  if (live) sb.channel("alerts").on("postgres_changes", { event: "INSERT", schema: "public", table: "alerts" }, () => loadToday()).subscribe();
}

if (!live) { $("demo-note").hidden = false; $("demo-note").textContent = "config.js にサーバーの設定がありません。"; }
else if (demo) {
  // A banner that says what this is, and a way out. Writes come back with 体験モードのため保存されません。
  document.body.classList.add("demo-on");
  $("demo-note").hidden = false;
  $("demo-note").innerHTML = `<b>体験モード</b>サンプルの会社です。操作は自由に試せますが、保存はされません。<button class="link" id="demoend">体験を終える</button>`;
  $("demoend").onclick = () => { sessionStorage.removeItem("kfDemo"); location.href = location.pathname; };
  $("signout").hidden = false; $("signout").textContent = "体験を終える";
  $("signout").addEventListener("click", () => $("demoend").click());
  start();
}
else {
  $("signout").hidden = false;
  $("signout").addEventListener("click", async () => { await sb.auth.signOut(); location.reload(); });
  sb.auth.getSession().then(({ data }) => data.session ? start() : $("login").showModal());
  $("ldemo").addEventListener("click", () => { sessionStorage.setItem("kfDemo", "1"); location.reload(); });
  $("lnew").addEventListener("change", e => { $("lnewf").hidden = !e.target.checked; });
  $("lform").addEventListener("submit", async e => {
    e.preventDefault();
    const email = $("lemail").value, password = $("lpass").value;
    if ($("lnew").checked) {
      const { error } = await sb.auth.signUp({ email, password });
      if (error) { $("lerr").textContent = error.message; return; }
    }
    const { error } = await sb.auth.signInWithPassword({ email, password });
    if (error) { $("lerr").textContent = error.message; return; }
    if ($("lnew").checked) {
      const { error: e2 } = await sb.rpc("create_company", { company_name: $("lco").value.trim(), admin_name: $("lname").value.trim() });
      if (e2) { $("lerr").textContent = e2.message; return; }
    }
    $("login").close(); start();
  });
}
}
