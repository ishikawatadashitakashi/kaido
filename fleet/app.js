// Kaidō Fleet manager dashboard. Uses the Supabase server when config.js is filled in, otherwise sample data.
{
const cfg = window.KAIDO_FLEET || {};
const demo = !!window.KF_DEMO_CLIENT; // 体験モード (demo/demo-mode.js): a saved sample company, read-only, no account
const live = demo || !!(cfg.supabaseUrl && cfg.supabaseAnonKey && window.supabase);
const sb = demo ? window.KF_DEMO_CLIENT : live ? window.supabase.createClient(cfg.supabaseUrl, cfg.supabaseAnonKey) : null;
const D = { depot: [139.7454, 35.6012] }; // fallback map centre (Shinagawa) until the office depot loads
const $ = id => document.getElementById(id);
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
// Phone tables stack into label/value rows: each cell gets its column heading as data-l.
const labelCells = t => { const h = [...t.tHead.rows[0].cells].map(c => c.textContent.trim()); for (const r of t.tBodies[0].rows) [...r.cells].forEach((c, i) => { if (!c.dataset.l && h[i]) c.dataset.l = h[i]; }); };
// Every time and day is shown in Japan time, wherever the manager's computer is.
const TZ = "Asia/Tokyo", JST = 9 * 36e5;
const jstHour = (d = new Date()) => ((d.getTime() + JST) / 36e5) % 24;
const addDays = (s, n) => localDay(new Date(Date.parse(s + "T12:00:00+09:00") + n * 864e5));
const hm = iso => iso ? new Date(iso).toLocaleTimeString("ja-JP", { timeZone: TZ, hour: "2-digit", minute: "2-digit" }) : "—";
// MapLibre's own button and screen-reader labels, in Japanese
const MAP_JA = { "Map.Title": "地図", "NavigationControl.ZoomIn": "拡大", "NavigationControl.ZoomOut": "縮小", "NavigationControl.ResetBearing": "北を上にする",
  "AttributionControl.ToggleAttribution": "地図の出典", "AttributionControl.MapFeedback": "地図の誤りを報告", "Popup.Close": "閉じる", "Marker.Title": "地図上の印",
  "CooperativeGesturesHandler.MobileHelpText": "2本指で地図を動かします", "CooperativeGesturesHandler.MacHelpText": "⌘を押しながらスクロールで拡大・縮小", "CooperativeGesturesHandler.WindowsHelpText": "Ctrlを押しながらスクロールで拡大・縮小" };
const localDay = (d = new Date()) => new Date(d.getTime() + JST).toISOString().slice(0, 10);
let day = localDay(), depot = D.depot, comp = [];
let WIN = 30; // 確認までの目安（分）: the company setting from check_rule()
const isToday = () => day === localDay();
const vanNo = n => parseInt(String(n).replace(/\D/g, ""), 10) || 1e9;
const byVan = (a, b) => vanNo(a.name ?? a.vehicle) - vanNo(b.name ?? b.vehicle);
// Every CSV the dashboard writes goes through this: text that Excel would run as a formula
// (= + - @ tab CR at the start) gets a leading ' ; plain numbers stay numbers.
const csvCell = v => { let s = String(v ?? ""); if (/^[=+\-@\t\r]/.test(s) && !/^-?\d+(\.\d+)?$/.test(s)) s = "'" + s; return `"${s.replace(/"/g, '""')}"`; };
const daysTo = s => Math.round((new Date(s + "T00:00:00+09:00") - new Date(localDay() + "T00:00:00+09:00")) / 864e5);

// ---------- data ----------
// The API returns at most its "Max rows" per call (1000 by default), and a 50-van month is ~2,200 checks.
// So the 記録簿 is read in pages until the server's own count is reached; a shortfall is reported, never hidden.
// A check that arrives mid-read (an offline phone catching up) can shift the pages, so rows are kept once by id
// and the month is read again once if it still comes up short.
async function readBook(sb, month) {
  if (window.KF_DEMO_CLIENT) { const { data, error } = await sb.rpc("record_book", { p_month: month + "-01" }); if (error) throw error; return Object.assign(data || [], { total: (data || []).length }); }
  const once = async () => {
    const seen = new Map(); let total = null;
    for (let from = 0; from < 100000; ) {
      const { data, error, count } = await sb.rpc("record_book", { p_month: month + "-01" }, from === 0 ? { count: "exact" } : undefined).order("checked_at").order("id").range(from, from + 999);
      if (error) throw error;
      if (from === 0) total = count ?? null;
      for (const r of data || []) seen.set(r.id, r);
      from += (data || []).length;
      if (!data || !data.length || (total !== null && from >= total)) break;
    }
    const all = [...seen.values()].sort((a, b) => a.checked_at < b.checked_at ? -1 : a.checked_at > b.checked_at ? 1 : a.id < b.id ? -1 : 1);
    return Object.assign(all, { total: total ?? all.length });
  };
  const r = await once();
  return r.length < r.total ? once() : r;
}
const api0 = {
  async me() {
    if (!live) return { name: D.me, office: D.office, invite: D.invite };
    const { data: { user } } = await sb.auth.getUser();
    const { data: m } = await sb.from("members").select("display_name, role, company_id, offices(name)").eq("user_id", user.id).maybeSingle();
    if (!m) return null;   // signed in, but not in any company yet (see start)
    const { data: c } = await sb.from("companies").select("invite_code").single();
    return { name: m.display_name, office: m.offices?.name || "", invite: c?.invite_code, role: m.role };
  },
  async board() { const { data, error } = await sb.rpc("day_board", { p_day: day }); if (error) throw error; return (data || []).sort(byVan); },
  async depot() { if (!live) return D.depot; const { data } = await sb.rpc("my_depot"); return Array.isArray(data) ? data : D.depot; },
  async approve(id) { if (!live) return; const { error } = await sb.rpc("approve_report", { report_id: id }); if (error) throw error; },
  // Null when the server doesn't have it yet (0034 not run): 今日 then simply shows no 日報 row.
  async reportInbox() { if (!live) return null; const { data, error } = await sb.rpc("report_inbox", { p_days: 14 }); if (error) throw error; return data || []; },
  async approveMany(ids) { const { data, error } = await sb.rpc("approve_reports", { p_ids: ids }); if (error) throw error; return data; },
  async siteRow(id) { const { data, error } = await sb.from("locations").select("id, name, external_id, kind, customer, address, phone, open_hours, access_note, inspect_months").eq("id", id).single(); if (error) throw error; return data; },
  async saveSite(id, v) { const { data, error } = await sb.from("locations").update(v).eq("id", id).select("id"); if (error) throw error; if (!data?.length) throw new Error("保存できませんでした。"); },
  // One customer typed in by hand goes through the same door as the CSV, so the same rules apply.
  async addSite(r) { const { data, error } = await sb.rpc("import_sites", { p_rows: [r] }); if (error) throw error; if (!data?.new) throw new Error(data?.skipped?.[0]?.reason || "登録できませんでした。"); },
  async saveEquipment(id, v) {
    if (id) { const { data, error } = await sb.from("equipment").update(v).eq("id", id).select("id"); if (error) throw error; if (!data?.length) throw new Error("保存できませんでした。"); return; }
    const { data: me } = await sb.from("members").select("company_id").eq("user_id", (await sb.auth.getUser()).data.user.id).single();
    const { error } = await sb.from("equipment").insert({ ...v, company_id: me.company_id }); if (error) throw error; },
  async stats(from, to) { if (!live) return []; const { data, error } = await sb.rpc("van_stats", { p_from: from, p_to: to }); if (error) throw error; return data || []; },
  async alerts() { if (!live) return D.alerts.filter(a => !a.done); const { data, error } = await sb.from("alerts").select("*").is("resolved_at", null).order("created_at", { ascending: false }); if (error) throw error; return data || []; },
  async tracks() {
    if (!live) return D.tracks.map(t => ({ ...t, points: t.points.map(p => [p.t, p.lon, p.lat, p.v]) }));
    const { data, error } = await sb.rpc("day_tracks", { p_day: day }); if (error) throw error; return (data || []).map(t => ({ ...t, points: t.points || [] }));
  },
  async speed() { if (!live) return D.speed_events; const { data, error } = await sb.rpc("day_speed_events", { p_day: day }); if (error) throw error; return data || []; },
  async vehicles() { const { data, error } = await sb.from("vehicles").select("*"); if (error) throw error; return (data || []).sort(byVan); },
  async vanDays(from, to) { const { data, error } = await sb.rpc("van_days", { p_from: from, p_to: to }); if (error) throw error; return data || []; },
  async spots(from, to) { const { data, error } = await sb.rpc("park_spots", { p_from: from, p_to: to }); if (error) throw error; return data || []; },
  async plans(from, to) { const { data, error } = await sb.rpc("route_plans_list", { p_from: from, p_to: to }); if (error) throw error; return data || []; },
  async plan(v, d) { const { data, error } = await sb.rpc("route_plan_detail", { p_vehicle: v, p_day: d }); if (error) throw error; return data; },
  async compliance() { const { data, error } = await sb.rpc("compliance_due"); if (error) throw error; return data || []; },
  async pending(from, to) { const { data, error } = await sb.rpc("pending_checks", { p_from: from, p_to: to }); if (error) throw error; return data || []; },
  async confirmMany(ids, method) { const { data, error } = await sb.rpc("confirm_checks", { ids, p_method: method }); if (error) throw error; return data; },
  async missing(from, to) { await sb.rpc("raise_missing_post_alerts"); const { data, error } = await sb.rpc("missing_post_checks", { p_from: from, p_to: to }); if (error) throw error; return data || []; },
  async book(month) { return readBook(sb, month); },
  async correct(id, field, value, reason) { const { error } = await sb.rpc("correct_check", { p_check: id, p_field: field, p_value: value, p_reason: reason }); if (error) throw error; },
  async detectors() { const { data, error } = await sb.from("detectors").select("*").is("retired_on", null); if (error) throw error; return (data || []).sort((a, b) => (a.kind === "office" ? 0 : 1) - (b.kind === "office" ? 0 : 1) || vanNo(a.name) - vanNo(b.name) || a.name.localeCompare(b.name, "ja")); },
  async detectorUses(id) { const { data, error } = await sb.rpc("detector_uses", { p_detector: id }); if (error) throw error; return data || 0; },
  async addDetector(d) { const { data: me } = await sb.from("members").select("company_id, office_id").eq("user_id", (await sb.auth.getUser()).data.user.id).single(); const { error } = await sb.from("detectors").insert({ ...d, company_id: me.company_id, office_id: me.office_id }); if (error) throw error; },
  async detectorChecked(id) { const { error } = await sb.from("detectors").update({ checked_on: localDay() }).eq("id", id); if (error) throw error; },
  async managers() { const { data, error } = await sb.from("safety_managers").select("*").is("ended_on", null).order("appointed_on"); if (error) throw error; return (data || []).sort((a, b) => (a.role === "manager" ? 0 : 1) - (b.role === "manager" ? 0 : 1)); },
  async addManager(m) { const { data: me } = await sb.from("members").select("company_id, office_id").eq("user_id", (await sb.auth.getUser()).data.user.id).single(); const { error } = await sb.from("safety_managers").insert({ ...m, company_id: me.company_id, office_id: me.office_id }); if (error) throw error; },
  async endManager(id) { const { error } = await sb.from("safety_managers").update({ ended_on: localDay() }).eq("id", id); if (error) throw error; },
  async setMyName(n) { const { error } = await sb.rpc("set_my_name", { p_name: n }); if (error) throw error; },
  async setActive(u, on) { const { error } = await sb.rpc("set_member_active", { p_user: u, p_active: on }); if (error) throw error; },
  async createInvites(names) { const { data, error } = await sb.rpc("create_invites", { p_names: names }); if (error) throw error; return data || []; },
  async holidays() { const { data, error } = await sb.from("company_holidays").select("day, name").gte("day", localDay()).order("day").limit(40); if (error) throw error; return data || []; },
  async addHoliday(day, name) { const { data: me } = await sb.from("members").select("company_id").eq("user_id", (await sb.auth.getUser()).data.user.id).single(); const { error } = await sb.from("company_holidays").insert({ company_id: me.company_id, day, name }); if (error) throw error; },
  async delHoliday(day) { const { error } = await sb.from("company_holidays").delete().eq("day", day); if (error) throw error; },
  async checkRule() { const { data, error } = await sb.rpc("check_rule"); if (error) throw error; return data; },
  async setCheckRule(r) { const { data, error } = await sb.rpc("set_check_rule", { p_minutes: r.win, p_remind: r.remind, p_escalate: r.esc, p_post_by: r.post, p_keep_days: r.keep }); if (error) throw error; return data; },
  async licences() { const { data, error } = await sb.rpc("team_licences"); if (error) throw error; return data || []; },
  async setLicence(u, l) { const { error } = await sb.rpc("set_licence", { p_user: u, p_number: l.number || null, p_class: l.cls, p_expires: l.expires, p_checked: l.checked || null }); if (error) throw error; },
  async dayStatus(d) { const { data, error } = await sb.rpc("driver_day_status", { p_day: d }); if (error) throw error; return data || []; },
  async sendInstruction(text, targets) { const { data, error } = await sb.rpc("send_instruction", { p_text: text, p_targets: targets }); if (error) throw error; return data; },
  async instructions(days) { const { data, error } = await sb.rpc("instruction_list", { p_days: days }); if (error) throw error; return data || []; },
  async speedRule() { const { data, error } = await sb.rpc("speed_rule"); if (error) throw error; return data || { margin_kmh: 10, min_seconds: 10 }; },
  async setSpeedRule(m, sec) { const { data, error } = await sb.rpc("set_speed_rule", { p_margin_kmh: m, p_min_seconds: sec }); if (error) throw error; return data; },
  async addJpHolidays() { const { data, error } = await sb.rpc("add_japan_holidays"); if (error) throw error; return data; },
  async incidents(from, to) { const { data, error } = await sb.rpc("incident_list", { p_from: from, p_to: to }); if (error) throw error; return data || []; },
  async reviewIncident(id, note) { const { error } = await sb.rpc("review_incident", { p_id: id, p_note: note }); if (error) throw error; },
  async team() { if (!live) return D.members; const { data, error } = await sb.from("members").select("user_id, display_name, role, active, left_on, location_status, location_consent_at").order("display_name"); if (error) throw error; const R = { admin: 0, manager: 1, driver: 2 }; return (data || []).sort((a, b) => (a.active === false) - (b.active === false) || (R[a.role] ?? 3) - (R[b.role] ?? 3)); },
  async setRole(uid, role) { if (!live) { D.members.find(m => m.user_id === uid).role = role; return; } const { error } = await sb.from("members").update({ role }).eq("user_id", uid); if (error) throw error; },
  async addVehicle(v) {
    const inks = ["#2F6FD6", "#E07A2C", "#2E9A5E", "#3F7F7F", "#0EA5B7", "#D946A6", "#C9A227", "#5B6B7F", "#84A31A", "#9A5B2E", "#E8608A", "#1E3A8A"];
    if (!live) { D.vehicles.push({ id: "v" + Date.now(), ink: inks[D.vehicles.length % inks.length], ...v }); return; }
    const { data: me } = await sb.from("members").select("company_id, office_id").eq("user_id", (await sb.auth.getUser()).data.user.id).single();
    const { count } = await sb.from("vehicles").select("id", { count: "exact", head: true });
    const { error } = await sb.from("vehicles").insert({ ...v, company_id: me.company_id, office_id: me.office_id, ink: inks[(count || 0) % inks.length] }); if (error) throw error;
  },
  async updateVehicle(id, v) {
    if (!live) { Object.assign(D.vehicles.find(x => x.id === id), v); return; }
    const { data, error } = await sb.from("vehicles").update(v).eq("id", id).select("id"); if (error) throw error;
    if (!data?.length) throw new Error("車両を更新できませんでした");
  },
  async resolve(alert, note, unlock, method, coach) {
    if (!live) { alert.done = true; if (unlock) { const b = D.board.find(b => b.vehicle_id === alert.vehicle_id); if (b) b.locked_reason = null; } return; }
    if (alert.kind === "incident") { await api.reviewIncident(alert.ref_id, note); return; }
    if (CHECKISH.has(alert.kind)) { const { error } = await sb.rpc("confirm_check", { check_id: alert.ref_id, instruction_text: note, p_method: method, unlock }); if (error) throw error; }
    else {
      // coach_alert writes the 指導記録 (once per alert), closes the alert and puts the note on the speeding event.
      if (coach) { const { data: tid, error } = await sb.rpc("coach_alert", { p_alert: alert.id, p_note: note }); if (error) throw error;
        // Someone else coached on this alert first: their record was kept, so say that this note was not saved.
        const { data: all } = await sb.rpc("training_list"), had = (all || []).find(t => t.id === tid);
        if (had && (had.note || "").trim() !== note) throw new Error(`すでに${had.created_name ? had.created_name + "さんの" : ""}指導記録があります。`);
        return; }
      const { error } = await sb.rpc("resolve_alert", { alert_id: alert.id, note }); if (error) throw error; }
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
// Apple Maps when a MapKit token is set (map type switch: 地図 / 地図＋写真 / 写真); OpenFreeMap otherwise.
let amap = null;
function makeMap() {
  if (window.AppleMap?.available()) {
    AppleMap.create($("map"), { center: depot, dark }).then(a => { amap = a; mapReady = true; drawMap(); fit(); })
      .catch(() => makeLibreMap());
    return;
  }
  makeLibreMap();
}
function makeLibreMap() {
  if (!window.maplibregl) return;
  try {
    map = new maplibregl.Map({
      container: "map", center: depot, zoom: 13.4, attributionControl: { compact: true },
      style: { version: 8, glyphs: "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf", sources: {},
        layers: [{ id: "bg", type: "background", paint: { "background-color": paper } }] },
      localIdeographFontFamily: "'Hiragino Sans', 'Hiragino Kaku Gothic ProN', 'BIZ UDPGothic', 'Yu Gothic UI', 'Meiryo', sans-serif", locale: MAP_JA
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
          layout: { "symbol-placement": "line", "text-field": JA, "text-font": font, "text-size": 12 },
          paint: { "text-color": M.minor, ...halo } });
        over({ id: "areas", type: "symbol", source: "omt", "source-layer": "place",
          filter: ["in", ["get", "class"], ["literal", ["city", "town", "suburb", "quarter", "neighbourhood"]]],
          layout: { "text-field": JA, "text-font": fontB, "text-size": ["match", ["get", "class"], ["city", "town"], 14, "suburb", 13, 11.5], "text-padding": 6 },
          paint: { "text-color": M.label, ...halo } });
        over({ id: "stations", type: "symbol", source: "omt", "source-layer": "poi", minzoom: 12,
          filter: ["==", ["get", "class"], "railway"],
          layout: { "text-field": JA, "text-font": font, "text-size": 12, "icon-optional": true, "text-anchor": "top", "text-offset": [0, 0.3] },
          paint: { "text-color": M.label, ...halo } });
        over({ id: "stationdots", type: "circle", source: "omt", "source-layer": "poi", minzoom: 12, filter: ["==", ["get", "class"], "railway"],
          paint: { "circle-radius": 3, "circle-color": M.halo, "circle-stroke-color": M.label, "circle-stroke-width": 1.5 } });
        over({ id: "landmarks", type: "symbol", source: "omt", "source-layer": "poi", minzoom: 15,
          filter: ["all", ["!=", ["get", "class"], "railway"], ["<=", ["get", "rank"], 3]],
          layout: { "text-field": JA, "text-font": font, "text-size": 12.5 },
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
  if (amap) {
    const on = t => !sel || sel === t.vehicle_id, upto = t => t.points.filter(p => p[0] <= cut);
    const lines = speed.filter(s => (!sel || s.vehicle_id === sel) && new Date(s.started_at).getTime() <= cut && s.path)
      .map(s => ({ coords: s.path, color: "#b4570f", width: 12, opacity: 0.3 }))
      .concat(tracks.map(t => ({ coords: upto(t).map(p => [p[1], p[2]]), color: t.ink, width: 4, opacity: on(t) ? 1 : 0.2 })));
    const dots = tracks.map(t => { const p = upto(t).at(-1); return p && { coord: [p[1], p[2]], color: t.ink, stroke: "#fff", opacity: on(t) ? 1 : 0.25 }; }).filter(Boolean)
      .concat([{ coord: depot, fill: "#000", stroke: "#fff", ring: 2.5, size: 13, label: "営業所" }]);
    amap.draw({ lines, dots });
    return;
  }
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
  if (!map && !amap) return;
  const pts = tracks.filter(t => !sel || t.vehicle_id === sel).flatMap(t => t.points.map(p => [p[1], p[2]]));
  if (pts.length < 2) return;
  if (amap) return amap.fit(pts, !matchMedia("(prefers-reduced-motion: reduce)").matches);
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
  // One toolbar, one tab stop: arrow keys move between vans (roving tabindex), Enter/Space picks.
  $("chips").innerHTML = all + board.map(b => `<button class="chip${sel === b.vehicle_id ? " on" : ""}${b.locked_reason ? " lock" : ""}" data-v="${esc(b.vehicle_id)}"><i style="background:${esc(b.ink)}"></i>${esc(b.vehicle)}</button>`).join("");
  $("chips").querySelectorAll(".chip").forEach(c => { c.tabIndex = c.classList.contains("on") ? 0 : -1; c.setAttribute("aria-pressed", c.classList.contains("on")); });
}
$("chips").setAttribute("role", "toolbar"); $("chips").setAttribute("aria-label", "表示する車両");
$("chips").addEventListener("keydown", e => {
  const list = [...$("chips").querySelectorAll(".chip")], i = list.indexOf(document.activeElement); if (i < 0) return;
  const j = { ArrowRight: i + 1, ArrowDown: i + 1, ArrowLeft: i - 1, ArrowUp: i - 1, Home: 0, End: list.length - 1 }[e.key]; if (j === undefined) return;
  e.preventDefault(); const t = list[(j + list.length) % list.length]; list.forEach(c => c.tabIndex = c === t ? 0 : -1); t.focus(); t.scrollIntoView({ block: "nearest", inline: "nearest" });
});
$("chips").addEventListener("click", e => {
  const c = e.target.closest(".chip"); if (!c) return;
  sel = c.dataset.v || null; stop(); $("scrub").value = 1000; cut = Infinity;
  $("replay").hidden = !sel; if (sel) setCut(1000);
  chips(); renderToday(); drawMap(); fit();
  if (e.detail === 0) $("chips").querySelector(".chip.on")?.focus();   // keyboard pick: focus stays in the toolbar
});
let alertsBad = false;   // the alert list could not be read: never say "all clear" then
let alerts = [], vans = [], todayJobs = [];
// Alerts lead with the person, then the van: the manager calls a person, and the same person
// may be in a different van tomorrow. "7号車 海岸通り…" becomes "伊藤 大輔（7号車）海岸通り…".
function personTitle(a) {
  const row = a.driver_id && (board || []).find(r => r.driver_id === a.driver_id);
  const name = row?.driver; if (!name) return a.title;
  const m = /^(\S+号車)\s*(.*)$/.exec(a.title || ""); if (!m) return a.title.includes(name) ? a.title : `${name} ${a.title}`;
  return `${name}（${m[1]}）${m[2].replace(name, "").trim()}`;
}
const md = d => new Date(d + "T00:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, month: "long", day: "numeric" });
function dueList() {
  const kinds = [["shaken_due", "車検", "Shaken"], ["periodic_inspection_due", "定期点検", "12-month"], ["insurance_due", "保険", "Insurance"]];
  return vans.flatMap(v => kinds.filter(k => v[k[0]] && daysTo(v[k[0]]) <= 30).map(k => ({ v, label: k[1], en: k[2], date: v[k[0]], n: daysTo(v[k[0]]) })))
    .concat(comp.filter(c => !c.due || daysTo(c.due) <= 30).map(c => ({ v: { name: c.name, ink: "var(--muted)" }, label: c.note, date: c.due, n: c.due ? daysTo(c.due) : 0, href: c.kind === "届出" || c.kind === "免許" ? "#team" : c.kind === "検知器" ? "#settings" : "#vehicles" })))
    // 記録簿の控え: last week (Mon-Sun) not saved yet. A company habit, shown until someone saves it.
    .concat(vans.length && exp?.v && !exp.v.last_week_done ? [{ v: { name: "記録簿の控え", ink: "var(--muted)" }, label: exp.v.last_week_saved ? "先週分に後から届いた記録・訂正があります" : `先週分（${md(exp.v.last_week_from)}〜${md(exp.v.last_week_to)}）を保存`, date: addDays(exp.v.last_week_to, 7), n: daysTo(addDays(exp.v.last_week_to, 7)), href: "#records" }] : [])
    .sort((a, b) => a.n - b.n);
}
const pos = iso => Math.max(0, Math.min(100, (jstHour(new Date(iso)) - 6) / 16 * 100));
function strip(b) {
  const t = tracks.find(t => t.vehicle_id === b.vehicle_id), p = t?.points || [];
  const run = p.length > 1 ? `<i class="run" style="left:${pos(new Date(p[0][0]).toISOString())}%;width:${Math.max(1, pos(new Date(p[p.length - 1][0]).toISOString()) - pos(new Date(p[0][0]).toISOString()))}%;background:${esc(b.ink)}"></i>` : "";
  const tk = (iso, bad) => iso ? `<i class="tk${bad ? " bad" : ""}" style="left:calc(${pos(iso)}% - 1px)"></i>` : "";
  return `<span class="strip" title="運転前 ${hm(b.pre_at)}・運転後 ${hm(b.post_at)}">${run}${tk(b.pre_at, b.pre_alcohol > 0)}${tk(b.post_at, b.post_alcohol > 0)}${isToday() ? `<i class="now" style="left:${pos(new Date().toISOString())}%"></i>` : ""}</span>`;
}
let inbox = null, inboxBad = false, allAlerts = false;   // 日報 to confirm or chase, any day; the whole alert list or the first few
function renderToday() {
  const working = board.filter(b => !b.rest), n = working.length, checked = working.filter(b => b.pre_at).length, resting = board.length - n;
  const dues = dueList();
  // Alcohol first, then the newest: an alert from last month must not hide this morning's.
  const needs = alerts.filter(a => a.kind !== "due_date").sort((a, b) => (b.kind === "alcohol") - (a.kind === "alcohol") || (a.created_at < b.created_at ? 1 : -1));
  const repS = (inbox || []).filter(r => r.status === "waiting"), repW = repS[0]?.waiting_total ?? repS.length, repM = (inbox || []).length - repS.length;
  const km = board.reduce((s, b) => s + (b.distance_m_today || 0), 0) / 1000, driving = board.filter(b => b.distance_m_today > 0).length;
  const kp = (ja, en, val, unit, cap, warn) => `<div class="${warn ? "w" : ""}"><dl><dt>${ja}</dt><dd>${val}${unit ? `<small>${unit}</small>` : ""}</dd></dl><p>${cap}</p></div>`;
  const jOpenN = todayJobs.filter(j => j.status === "open").length;
  $("kpis").innerHTML =
    kp("運転前チェック", "", `${checked}`, `/ ${n}台`, board.length ? `未実施 ${n - checked}台${resting ? `・休み ${resting}台` : ""}` : "車両なし", n && checked < n && isToday()) +
    kp("要確認", "", `${needs.length + rollN + jOpenN + repW}`, "件", [jOpenN && `未手配 ${jOpenN}件`, rollN && `点呼 ${rollN}件`, repW && `日報 ${repW}件`, needs.length && `アラート ${needs.length}件`].filter(Boolean).join("・") || "アルコール・点検・速度・手配", needs.length + rollN + jOpenN + repW > 0) +
    kp("走行距離", "", km.toFixed(1), "km", `${board.length}台中 ${driving}台が稼働`) +
    kp("期限が近い", "", `${dues.length}`, "件", "30日以内・車検・点検・保険・検知器", dues.length > 0);
  // The one finding, under the title
  const alc = needs.find(a => a.kind === "alcohol"), late = working.filter(b => !b.pre_at);
  $("todo").hidden = board.length > 0;
  $("daytitle").textContent = isToday() ? "今日の運行" : `${md(day)}の運行`;
  $("finding").innerHTML = !board.length ? "まだ車両が登録されていません。車両を追加すると、地図と点検表が表示されます。"
    : alertsBad ? "<b>アラートを読み込めませんでした。</b>"
    : alc ? `<b>${esc(alc.title)}</b>`
    : todayJobs.some(j => j.status === "open" && j.kind === "emergency") ? `<b>緊急修理の手配が必要です。</b>　${esc(todayJobs.find(j => j.status === "open" && j.kind === "emergency").site)}`
    : needs.length ? `<b>${needs.length}件の確認待ち</b>　${esc(needs[0].title)}`
    : !isToday() ? `稼働 ${n}台・休み ${resting}台・走行 ${km.toFixed(1)} km`
    : late.length && jstHour() >= 9 ? `<b>運転前チェック未実施: ${late.map(b => esc(b.vehicle)).join("、")}</b>`
    : late.length ? `運転前チェック ${checked} / ${n}台`
    : !n ? "本日は全車両が休みです。"
    : `本日のチェックはすべて異常ありません。${resting ? `休み ${resting}台。` : ""}`;
  const rollRow = rollN ? `<div><div><b>点呼の確認待ち ${rollN}件</b><p>運転前・運転後のアルコールチェックに、安全運転管理者の確認が必要です。</p></div><a class="btn" href="#roll">確認する</a></div>` : "";
  const repRow = inboxBad ? `<div><div><b>日報を読み込めませんでした</b><p>ページを再読み込みしてください。</p></div></div>` : inbox?.length ? `<div><div><b>${[repW && `日報の確認待ち ${repW}件`, repM && `未提出 ${repM}件`].filter(Boolean).join("・")}</b><p>${repW ? "過去の日の分もまとめて確認できます。" : "走行の記録があるのに、日報が提出されていません（過去14日）。"}</p></div><button class="btn${repW ? "" : " ghost"}" type="button" data-inbox>${repW ? "確認する" : "見る"}</button></div>` : "";
  // Service: visits with no van, and visits about to miss their window
  const jOpen = todayJobs.filter(j => j.status === "open"), jt = jobTrouble(todayJobs), jRisk = [...jt.over, ...jt.risk];
  const em = jOpen.find(j => j.kind === "emergency");
  const jobRow = (jOpen.length ? `<div><div><b>${em ? `緊急修理が未手配：${esc(em.site)}` : `手配が必要な作業 ${jOpen.length}件`}</b><p>${em ? `${hm(em.created_at)} 受付・${esc(em.title)}${jOpen.length > 1 ? `・ほか${jOpen.length - 1}件` : ""}` : jOpen.slice(0, 2).map(j => esc(j.site)).join("、")}</p></div><a class="btn" href="#jobs">手配する</a></div>` : "")
    + (jRisk.length ? `<div><div><b>${lateText(jt)}</b><p>${jRisk.slice(0, 2).map(j => `${esc(j.vehicle || "")} ${esc(j.site)}（${hm(j.window_end || j.due_at)}まで）`).join("、")}</p></div><a class="btn ghost" href="#jobs">詳細</a></div>` : "");
  const top = allAlerts ? needs : needs.slice(0, 6);
  $("alerts").innerHTML = jobRow + rollRow + repRow + (needs.length ? top.map(a => `<div><div><b>${esc(personTitle(a))}</b><p>${localDay(new Date(a.created_at)) === localDay() ? "" : `${md(localDay(new Date(a.created_at)))}　`}${esc(a.body)}</p></div><button class="btn${a.kind === "alcohol" ? "" : " ghost"}" data-i="${alerts.indexOf(a)}">確認する</button></div>`).join("") + (needs.length > top.length ? `<div><p class="mut">ほか${needs.length - top.length}件のアラート</p><button class="btn ghost sm" type="button" data-allalerts>すべて表示</button></div>` : "")
    : alertsBad ? `<p class="empty">アラートを読み込めませんでした。ページを再読み込みしてください。</p>` : rollN || jobRow || repRow ? "" : `<p class="empty">確認待ちはありません。</p>`);
  $("dues").innerHTML = dues.length ? dues.slice(0, 5).map(d => `<div><div><b><span class="van" style="background:${esc(d.v.ink)}"></span>${esc(d.v.name)}　${d.label}</b><p>${d.date ? (d.n < 0 ? `${md(d.date)}・${-d.n}日超過` : `${md(d.date)}まで・あと${d.n}日`) : "使用上限が近づいています"}</p></div><a class="go" href="${d.href || "#vehicles"}" aria-label="${d.href === "#team" ? "メンバー" : d.href === "#settings" ? "設定" : d.href === "#records" ? "記録簿" : "車両"}で開く">›</a></div>`).join("")
    : `<p class="empty">${n ? "30日以内に期限を迎えるものはありません。" : "車両を追加すると、車検・点検・保険の期限がここに表示されます。"}</p>`;
  $("boardcount").textContent = board.length ? `${board.length}台` : "";
  const mg = (v, at) => at ? `<span class="${v > 0 ? "wa" : ""}">${Number(v).toFixed(2)}</span>` : "";
  const rep = b => b.rest ? "" : b.approved_at ? `<span class="ok">確認済み</span>` : b.submitted_at ? `<button class="btn ghost sm" data-r="${esc(b.report_id)}">確認する</button>` : b.locked_reason && !b.post_at ? `<span class="mut">運転不可</span>` : b.pre_at && !b.post_at && isToday() ? `<span class="mut">運行中</span>` : !b.pre_at ? "" : `<span class="pill">未提出</span>`;
  $("board").tBodies[0].innerHTML = board.length ? board.map(b => `<tr class="click${sel === b.vehicle_id ? " sel" : ""}" data-v="${esc(b.vehicle_id)}">
    <td class="vn"><span class="van" style="background:${esc(b.ink)}"></span>${esc(b.vehicle)}${b.locked_reason ? ` <span class="pill" title="アルコール検知のため運転禁止">ロック</span>` : ""}</td>
    <td class="dr">${b.driver ? esc(b.driver) : `<span class="mut">—</span>`}</td>
    <td class="num" data-l="運転前">${b.pre_at && !b.inspection_ok ? `<span class="pill" title="日常点検で要確認">点検</span> ` : ""}${b.pre_at ? mg(b.pre_alcohol, b.pre_at) : b.rest ? `<span class="pill n">${esc(b.holiday || "休み")}</span>` : `<span class="pill">未実施</span>`}${b.holiday_work ? ` <span class="pill hol">休日出勤</span>` : ""}</td>
    <td class="num" data-l="運転後">${b.post_at ? mg(b.post_alcohol, b.post_at) : `<span class="mut">—</span>`}</td>
    <td class="st">${strip(b)}</td>
    <td class="num" data-l="走行">${b.rest && !b.distance_m_today ? `<span class="mut">—</span>` : `${(b.distance_m_today / 1000).toFixed(1)}<small> km</small>`}</td>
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
const COACHABLE = new Set(["speeding", "missing_check"]);
function openConfirm(c, instr) {
  current = c;
  $("ctitle").textContent = c.title; $("cbody").textContent = c.body || "";
  $("cinstr").value = instr;
  $("cunlock").parentElement.hidden = c.kind !== "alcohol"; $("cunlock").checked = false;
  const m = CHECKISH.has(c.kind); $("cmethod").parentElement.hidden = !m; $("cmethod").required = m; $("cmethod").value = "";
  // A coaching record is only written when the manager says they talked to the person, in the manager's own words.
  const co = COACHABLE.has(c.kind) && !!c.driver_id; $("ccoach").parentElement.hidden = !co; $("ccoach").checked = false; $("cinstr").dataset.pre = instr; $("cinstr").placeholder = "";
  $("cok").disabled = false;
  $("clate").hidden = !(c.age_min > WIN); $("clate").textContent = c.age_min > WIN ? `チェックから${c.age_min >= 120 ? Math.floor(c.age_min / 60) + "時間" : c.age_min + "分"}経過しています。記録簿には「事後確認」と記載されます。` : "";
  $("confirm").showModal();
}
$("alerts").addEventListener("click", e => {
  if (e.target.closest("[data-allalerts]")) { allAlerts = true; renderToday(); return; }
  if (e.target.closest("[data-inbox]")) { openInbox(); return; }
  const b = e.target.closest("button[data-i]"); if (!b) return;
  const a = alerts[+b.dataset.i];
  openConfirm(a, a.kind === "alcohol" ? "本日の運転禁止。帰宅を指示。" : "確認済み。");
});
$("ccoach").addEventListener("change", () => { const on = $("ccoach").checked, t = $("cinstr");
  t.placeholder = on ? "本人に伝えた内容（例：海岸通りは50 km/hまで。遅れるときは事務所へ電話する）" : "";
  if (on && t.value === t.dataset.pre) { t.value = ""; t.focus(); } else if (!on && !t.value.trim()) t.value = t.dataset.pre; });
$("ccancel").addEventListener("click", () => $("confirm").close());
$("cform").addEventListener("submit", async e => {
  e.preventDefault();
  if (!$("cinstr").value.trim()) { $("cinstr").value = ""; $("cinstr").reportValidity(); return; }
  $("cok").disabled = true;   // a second press would write a second record
  try { await api.resolve(current, $("cinstr").value.trim(), $("cunlock").checked, $("cmethod").value || null, $("ccoach").checked); $("confirm").close(); await (location.hash === "#roll" ? loadRoll() : loadToday()); }
  catch (err) { $("cok").disabled = false; $("cbody").textContent = "保存できませんでした：" + err.message; }
});

// ---------- 日報の確認: every report still waiting, and the days nobody sent one ----------
const kmOf = m => (m / 1000).toLocaleString("ja-JP", { minimumFractionDigits: 1, maximumFractionDigits: 1 });
const askText = r => `${md(r.day)}の日報（${r.vehicle}）がまだ提出されていません。アプリの「日報」から提出してください。`;
function openInbox() {
  $("rpmsg").textContent = ""; drawInbox(); $("rpdlg").showModal();
  // Already asked (here or by another manager): say so instead of asking the driver twice.
  if (inbox.some(r => r.status === "missing")) api.instructions(14).then(is => {
    for (const r of inbox) if (r.status === "missing") r.asked ||= is.some(i => i.body === askText(r) && [...(i.acks || []), ...(i.waiting || [])].some(u => u.user_id === r.driver_id));
    drawInbox();
  }, () => {});
}
const oddMeter = r => r.odometer_km != null && r.prev_odometer_km != null && +r.odometer_km < +r.prev_odometer_km;
const canAskLate = demo || window.KAIDO_FLEET?.lateReports === true;
function drawInbox() {
  const w = (inbox || []).filter(r => r.status === "waiting"), m = (inbox || []).filter(r => r.status === "missing"), nd = r => new Date(r.day + "T12:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, month: "numeric", day: "numeric", weekday: "short" });
  const van = r => `<span class="van" style="background:${esc(r.ink)}"></span>${esc(r.vehicle)}`;
  const odd = oddMeter, plain = w.filter(r => !odd(r)).length, total = w[0]?.waiting_total ?? w.length;
  $("rpwait").innerHTML = w.length ? `<table class="stack rp"><thead><tr><th>日付</th><th>ドライバー</th><th>車両</th><th>出発–帰着</th><th class="num">走行</th><th>メーター・メモ</th><th></th></tr></thead><tbody>${w.map(r => `<tr><td>${nd(r)}</td><td>${esc(r.driver || "—")}</td><td>${van(r)}</td><td>${r.out_at ? `${hm(r.out_at)}–${r.back_at ? hm(r.back_at) : ""}` : "—"}</td><td class="num">${r.distance_m == null ? "—" : `${kmOf(+r.distance_m)}<small> km</small>`}</td><td class="wrap">${r.odometer_km != null ? `${(+r.odometer_km).toLocaleString("ja-JP")} km${odd(r) ? ` <span class="pill" title="前回の日報は ${(+r.prev_odometer_km).toLocaleString("ja-JP")} km です">前回より少ない</span>` : ""}` : `<span class="mut">メーターなし</span>`}${r.note ? `<p class="mut">${esc(r.note)}</p>` : ""}</td><td><button class="btn ghost sm" type="button" data-ap="${esc(r.report_id)}" aria-label="${esc(`${nd(r)} ${r.driver || ""}の日報を確認する`)}">確認する</button></td></tr>`).join("")}</tbody></table>` : `<p class="empty">確認待ちの日報はありません。</p>`;
  $("rpmiss").innerHTML = m.length ? `<table class="stack rp"><thead><tr><th>日付</th><th>ドライバー</th><th>車両</th><th class="num">走行</th><th></th></tr></thead><tbody>${m.map((r, i) => `<tr><td>${nd(r)}</td><td>${esc(r.driver || "—")}</td><td>${van(r)}</td><td class="num">${kmOf(+r.distance_m)}<small> km</small></td><td>${r.active === false ? `<span class="mut">退職・停止中</span>` : canAskLate ? `<button class="btn ghost sm" type="button" data-rm="${i}"${r.asked ? " disabled" : ""}>${r.asked ? "連絡しました" : "提出を依頼"}</button>` : ""}</td></tr>`).join("")}</tbody></table>` : `<p class="empty">過去14日の未提出はありません。</p>`;
  for (const t of $("rpdlg").querySelectorAll("table")) labelCells(t);
  $("rpwn").textContent = w.length ? `${total}件${total > w.length ? `（新しい${w.length}件を表示）` : ""}` : ""; $("rpmn").textContent = m.length ? `${m.length}件` : "";
  // A meter below the last one needs a look, so the bulk button leaves those for one-by-one.
  $("rpall").hidden = plain < 2; $("rpall").disabled = false; $("rpall").textContent = plain < w.length ? `メーター要確認を除く${plain}件をまとめて確認` : `${plain}件をまとめて確認`;
}
async function approveInbox(ids, b) {
  b.disabled = true; $("rpmsg").textContent = "";
  try { const n = await api.approveMany(ids); { const was = inbox; inbox = (await api.reportInbox()).map(r => ({ ...r, asked: was.some(o => o.asked && o.day === r.day && o.driver_id === r.driver_id && o.vehicle_id === r.vehicle_id) })); } drawInbox(); $("rpmsg").textContent = `${n}件を確認済みにしました。`; refreshToday(); }
  catch (err) { b.disabled = false; $("rpmsg").textContent = "保存できませんでした：" + err.message; }
}
$("rpall").addEventListener("click", e => approveInbox(inbox.filter(r => r.status === "waiting" && !oddMeter(r)).map(r => r.report_id), e.currentTarget));
$("rpwait").addEventListener("click", e => { const b = e.target.closest("button[data-ap]"); if (b) approveInbox([b.dataset.ap], b); });
// A message to that one driver, in their app and as a notification. What it says is shown in 点呼 > 一斉指示, like any other.
$("rpmiss").addEventListener("click", async e => {
  const b = e.target.closest("button[data-rm]"); if (!b) return; const r = inbox.filter(x => x.status === "missing")[+b.dataset.rm];
  b.disabled = true; $("rpmsg").textContent = "";
  try { await api.sendInstruction(askText(r), [r.driver_id]); r.asked = true; b.textContent = "連絡しました"; }
  catch (err) { b.disabled = false; $("rpmsg").textContent = "送れませんでした：" + err.message; }
});

const dayLabel = () => { $("daytext").textContent = new Date(day + "T12:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, month: "long", day: "numeric", weekday: "short" }); };
function setDay(d) { day = d > localDay() ? localDay() : d; $("day").value = day; dayLabel(); sel = null; $("replay").hidden = true; cut = Infinity; refreshToday().then(() => setTimeout(fit, 50)); }
$("day").addEventListener("change", e => e.target.value && setDay(e.target.value));
$("dtoday").addEventListener("click", () => setDay(localDay()));
const shift = n => setDay(addDays(day, n));
$("dprev").addEventListener("click", () => shift(-1)); $("dnext").addEventListener("click", () => shift(1));
async function loadToday() {
  if (day > localDay()) { day = localDay(); $("day").value = day; dayLabel(); }   // 作業 can be on a coming day
  [board, alerts, tracks, speed, vans, comp, todayJobs, inbox] = await Promise.all([api.board(), api.alerts().then(x => { alertsBad = false; return x; }, () => { alertsBad = true; return []; }), api.tracks(), api.speed(), api.vehicles(), api.compliance(), api.dayJobs(day).catch(() => []), api.reportInbox().then(x => { inboxBad = false; return x; }, () => { inboxBad = true; return null; })]);
  vans = vans.filter(v => !v.retired_on);
  rollBadge();
  if (isToday()) jobBadge(todayJobs);
  chips(); renderToday(); drawMap(); setupCard().catch(() => {});
  if (!exp && vans.length) getExp().then(renderToday, () => {});   // the weekly-copy reminder, read at most every 10 min
  $("fresh").textContent = isToday() ? `${hm(new Date().toISOString())} 更新` : "";
  $("dnext").disabled = isToday(); $("dtoday").hidden = isToday();
}

// はじめの準備: a brand-new company sees the five things to set up, in order, each one a link to where it is
// done. Steps tick off from real data; the card goes away when all are done (or on 「あとで」 for this browser).
async function setupCard() {
  const box = $("setup");
  const later = +localStorage.getItem("kf.setupLater") || 0;   // 「あとで」 = 7 days
  if (setupCard.done || (demo && !/[?&]setup/.test(location.search)) || !live || Date.now() - later < 7 * 864e5) { box.hidden = true; return; }
  // Only on opening 今日, not on the 1-minute refresh: the check costs a few calls.
  if (setupCard.at && Date.now() - setupCard.at < 10 * 6e4) return;
  setupCard.at = Date.now();
  const F = Symbol("failed"), get = p => p.catch(() => F);
  const [team, dets, mgrs, sites, pin] = await Promise.all([get(api.team()), get(api.detectors()), get(api.managers()), get(api.sites()), get(api.pinState())]);
  if ([team, dets, mgrs].includes(F)) { box.hidden = true; return; }   // never show steps as undone because a call failed
  const office = (dets || []).some(d => !d.retired_on && d.kind === "office");
  // [done, title, link, note, optional]
  const steps = [
    [vans.length > 0, "車両を登録する", "#vehicles", "1台ずつ追加するか、CSVでまとめて取り込めます。"],
    [(mgrs || []).some(m => !m.ended_on), "安全運転管理者を登録する", "#team", "選任したら15日以内に、警察署を通じて公安委員会へ届け出ます（選任届・e-Govでも可）。"],
    [(dets || []).some(d => !d.retired_on), "アルコール検知器を登録する", "#settings", "事務所の据置型と、携帯型を登録します。"],
    [(team || []).some(m => m.role === "driver"), "ドライバーを招待する", "#team", "招待コードをドライバーに渡すと、iPhoneのアプリで始められます。"],
    ...(office ? [[pin !== F && pin.state !== "none", "事務所の端末の暗証番号を決める", "#settings", "タブレットでチェックするとき、立ち会った管理者が入れます。", true]] : []),
    [sites !== F && (sites || []).length > 0, "顧客と機器を登録する", "#sites", "作業の手配を使う場合。1件ずつ追加するか、CSVでまとめて取り込めます。", true]];
  const need = steps.filter(s => !s[4]), left = need.filter(s => !s[0]).length;
  box.hidden = !left;
  if (!left) { setupCard.done = true; return; }
  box.innerHTML = `<div class="ch"><h2>はじめの準備</h2><span class="row"><span class="mut">${steps.filter(s => s[0]).length} / ${steps.length} 完了</span><button class="btn ghost sm" id="setuplater" title="7日間かくします">あとで</button></span></div>
    <ol>${steps.map(([ok, t, href, sub, opt]) => `<li class="${ok ? "ok" : ""}"><i></i>${ok ? `<span>${t}</span>` : `<a href="${href}">${t}</a>`}<small>${ok ? "完了" : (opt ? "任意・" : "") + sub}</small></li>`).join("")}</ol>`;
  $("setuplater").onclick = () => { localStorage.setItem("kf.setupLater", String(Date.now())); box.hidden = true; };
}

// ---------- other views ----------
async function loadSettings() { await Promise.all([loadDetectors(), loadHolidays(), loadSpeedRule(), loadCheckRule()]); }
// 点呼の目安: a company's own rule of thumb, never worded as the law.
function checkRuleText(w, r, x, p) {
  return `運転前・運転後のチェックは <b>${w}分以内</b> に確認するのを目安にします。チェックがないまま運転が始まったら、<b>${r}分後</b> に本人へ通知し、さらに <b>${x}分後</b> に管理者へ知らせます。運転後のチェックは <b>${p}</b> までを目安にします。`;
}
async function loadCheckRule() {
  try {
    const r = await api.checkRule(); WIN = r.confirm_window_min ?? 30;
    $("cwin").value = WIN; $("cremind").value = r.remind_after_min ?? 30; $("cesc").value = r.escalate_after_min ?? 30;
    $("cpost").value = (r.post_check_by || "22:00").slice(0, 5); $("ckeep").value = r.location_keep_days ?? 365;
    $("crule").innerHTML = checkRuleText(WIN, $("cremind").value, $("cesc").value, $("cpost").value);
  } catch { $("crule").textContent = "目安を読み込めませんでした。"; }
}
for (const id of ["cwin", "cremind", "cesc", "cpost"]) $(id).addEventListener("input", () => { $("crule").innerHTML = checkRuleText($("cwin").value, $("cremind").value, $("cesc").value, $("cpost").value); });
$("crform").addEventListener("submit", async e => {
  e.preventDefault(); const b = e.target.querySelector("button"); b.disabled = true;
  try { const r = await api.setCheckRule({ win: +$("cwin").value, remind: +$("cremind").value, esc: +$("cesc").value, post: $("cpost").value, keep: +$("ckeep").value }); WIN = r?.confirm_window_min ?? +$("cwin").value; b.textContent = "保存しました"; setTimeout(() => { b.textContent = "保存"; }, 1600); }
  catch (err) { alertErr(err); } finally { b.disabled = false; }
});
let allVans = [], editVan = null;
async function loadVehicles() {
  const all = await api.vehicles(), vs = all.filter(v => !v.retired_on);
  allVans = all;
  $("dvan").innerHTML = vs.map(v => `<option value="${esc(v.id)}">${esc(v.name)}</option>`).join("");
  const due = s => { if (!s) return `<span class="mut">—</span>`; const n = daysTo(s); return n <= 30 ? `<span class="pill">${md(s)}・${n < 0 ? `${-n}日超過` : `あと${n}日`}</span>` : md(s); };
  $("vtable").tBodies[0].innerHTML = (all.map(v => `<tr><td data-l="車両"><span class="van" style="background:${esc(v.ink)}"></span>${esc(v.name)}</td><td data-l="ナンバー">${esc(v.plate || "")}</td><td data-l="車検">${v.retired_on ? "" : due(v.shaken_due)}</td><td data-l="定期点検">${v.retired_on ? "" : due(v.periodic_inspection_due)}</td><td data-l="保険">${v.retired_on ? "" : due(v.insurance_due)}</td><td data-l="状態">${v.retired_on ? `<span class="mut">使用終了 ${md(v.retired_on)}</span>` : v.locked_reason ? `<span class="pill">ロック中</span>` : ""}</td><td><button class="btn ghost sm" type="button" data-v="${esc(v.id)}" aria-label="${esc(v.name)}を編集">編集</button></td></tr>`).join("") || `<tr><td colspan="7"><p class="empty">まだ車両が登録されていません。「車両を追加」から登録してください。</p></td></tr>`);
}
let recs = [];
const KIND = { pre: "運転前", post: "運転後" }, METH = { in_person: "対面", remote_video: "ビデオ通話", remote_phone: "電話" };
const FIELD = { note: "点検・その他", instruction: "指示事項", method: "確認方法", vehicle: "車両", alcohol_mg_per_l: "結果 mg/L", kind: "種別" };
const when = iso => new Date(iso).toLocaleString("ja-JP", { timeZone: TZ, month: "numeric", day: "numeric", hour: "2-digit", minute: "2-digit" });
async function loadRecords() {
  const m = $("month").value; $("print").href = `book.html?m=${m}${demo ? "&demo" : ""}`;
  recs = await api.book(m); loadIncidents();
  if (recs.total > recs.length) alertErr(new Error(`記録簿を${recs.total}件中${recs.length}件しか読み込めませんでした。ページを読み込み直してください`));
  renderRecords(); showLastExport(); loadTrainings();
}
const dayOf = iso => new Date(iso).toLocaleDateString("ja-JP", { timeZone: TZ, month: "long", day: "numeric", weekday: "short" });
function renderRecords() {
  const by = $("rgroup").value, key = r => by === "person" ? r.driver : dayOf(r.checked_at);
  const rows = recs.map((r, i) => ({ r, i })).sort((a, b) => by === "person" ? a.r.driver.localeCompare(b.r.driver, "ja") || a.r.checked_at.localeCompare(b.r.checked_at) : a.r.checked_at.localeCompare(b.r.checked_at));
  let last = null;
  $("rtable").tBodies[0].innerHTML = rows.map(({ r, i }) => { const k = key(r), head = k !== last ? (last = k, (() => { const g = recs.filter(x => key(x) === k); return `<tr class="grp"><th colspan="10">${esc(k)}<small>${g.length}件・${g.some(x => !x.confirmed_at) ? `未確認 ${g.filter(x => !x.confirmed_at).length}件` : "すべて確認済み"}</small></th></tr>`; })()) : ""; return head + `<tr><td>${by === "day" ? hm(r.checked_at) : esc(when(r.checked_at))}</td><td>${KIND[r.kind]}</td><td>${esc(r.driver)}</td><td>${esc(r.vehicle)}</td><td>${METH[r.method] || esc(r.method)}</td><td>${esc(r.detector || "—")}</td><td class="num ${r.alcohol_mg_per_l > 0 ? "wa" : ""}">${Number(r.alcohol_mg_per_l).toFixed(2)}</td>
    <td>${r.confirmed_at ? `${esc(r.confirmed_name || "")}<small> ${esc(r.confirmed_role || "")}・${METH[r.confirm_method] || ""}</small>${r.late_confirm ? `<span class="pill">事後確認</span>` : ""}` : `<span class="pill">未確認</span>`}</td>
    <td>${esc(r.instruction || "")}${(r.corrections || []).map(c => `<span class="fix">訂正 ${esc(FIELD[c.field] || c.field)}: ${esc(c.new)}（${esc(c.reason)}・${esc(c.by)}）</span>`).join("")}</td>
    <td class="rowmenu"><details><summary aria-label="${esc(when(r.checked_at))} ${esc(r.driver)}の記録の操作">…</summary><button data-x="${i}">訂正する</button></details></td></tr>`; }).join("") || `<tr><td colspan="10" class="empty">この月の記録はありません。</td></tr>`;
}
$("rgroup").addEventListener("change", renderRecords);
$("month").addEventListener("change", loadRecords);
// A signed-in person with nothing to manage here: say why, offer to sign out. Never a half-loaded dashboard.
function noCompany(msg, canCreate) {
  $("login").open && $("login").close();
  document.querySelector("main").innerHTML = `<section class="view"><div class="card" style="max-width:560px;margin:48px auto;padding:24px"><h2>Kaidō Fleet</h2><p>${esc(msg)}</p>
    ${canCreate ? `<form id="ncform" class="form"><label>会社名<input id="ncco" maxlength="100" required></label><label>お名前<input id="ncname" maxlength="100" required></label><p class="err" id="ncerr"></p><button class="btn">会社を登録する</button></form>` : ""}
    <p><button class="btn ghost" id="nocout">ログアウト</button></p></div></section>`;
  $("nocout").onclick = async () => { await sb.auth.signOut(); location.reload(); };
  if (canCreate) $("ncform").onsubmit = async e => { e.preventDefault();
    const { error } = await sb.rpc("create_company", { company_name: $("ncco").value.trim(), admin_name: $("ncname").value.trim() });
    if (error) { $("ncerr").textContent = error.message; return; } location.reload(); };
}
// A real file with a UTF-8 BOM and CRLF line ends, so Excel on Windows opens the Japanese text correctly.
function saveCsv(csv, name) {
  const url = URL.createObjectURL(new Blob(["\uFEFF" + csv.replace(/\r?\n/g, "\r\n")], { type: "text/csv;charset=utf-8" }));
  const a = Object.assign(document.createElement("a"), { href: url, download: name });
  document.body.append(a); a.click(); setTimeout(() => { a.remove(); URL.revokeObjectURL(url); }, 1000);
}
// One CSV for any list of records: the month on screen, or the whole year kept by law (下の「1年分」).
function saveRecordsCsv(list, name) {
  const head = ["日時", "種別", "運転者", "車両", "ナンバー", "確認方法", "検知器", "アルコール(mg/L)", "体調", "日常点検", "確認者", "確認者の役職", "確認の方法", "確認日時", "確認までの分", "事後確認", "指示事項", "訂正"];
  const q = csvCell;
  const csv = [head.map(q).join(",")].concat(list.map(r => [new Date(r.checked_at).toLocaleString("ja-JP", { timeZone: TZ }), KIND[r.kind], r.driver, r.vehicle, r.plate, METH[r.method], r.detector, Number(r.alcohol_mg_per_l).toFixed(2), r.feeling_ok ? "良" : "不良", r.inspection_ok ? "良" : "要確認", r.confirmed_name, r.confirmed_role, METH[r.confirm_method] || "", r.confirmed_at ? new Date(r.confirmed_at).toLocaleString("ja-JP", { timeZone: TZ }) : "", r.confirm_delay_min ?? "", r.late_confirm ? "事後確認" : "", r.instruction, (r.corrections || []).map(c => `${FIELD[c.field] || c.field}: ${c.new}（${c.reason}・${c.by}）`).join(" / ")].map(q).join(","))).join("\n");
  saveCsv(csv, name);
}
$("csv").addEventListener("click", () => { const m = $("month").value; saveRecordsCsv(recs, `alcohol-check-records_${m}.csv`);
  if (recs.total <= recs.length) logSaved(m + "-01", addDays(addDays(`${m}-28`, 4).slice(0, 7) + "-01", -1), recs.length); $("copied").textContent = recs.total > recs.length ? `${recs.length}件を保存しました。サーバーには${recs.total}件あります。読み込み直してください` : `${recs.length}件を保存しました（サーバーの件数 ${recs.total ?? recs.length}件と一致）`; });
// 1年分: the records the law says to keep for a year, in one file, oldest first. A copy the company holds
// itself, whatever happens to this service.
$("csvyear").addEventListener("click", async () => {
  const b = $("csvyear"); b.disabled = true;
  try {
    const months = [...$("month").options].map(o => o.value).reverse(), all = []; let total = 0;
    for (const [i, m] of months.entries()) { $("copied").textContent = `読み込んでいます… ${i + 1} / ${months.length}か月`; const r = await api.book(m); all.push(...r); total += r.total ?? r.length; }
    all.sort((x, y) => x.checked_at < y.checked_at ? -1 : 1);
    saveRecordsCsv(all, `alcohol-check-records_${months[0]}_${months[months.length - 1]}.csv`);
    $("copied").textContent = total > all.length ? `${all.length}件を保存しました。サーバーには${total}件あります。もう一度お試しください` : `${months.length}か月分・${all.length}件を保存しました（サーバーの件数と一致）`;
    if (total <= all.length) await logSaved(months[0] + "-01", localDay(), all.length);
  } catch (err) { alertErr(err); } finally { b.disabled = false; }
});
// 先週分: Monday to Sunday before this week (Japan time), as the company's own weekly copy.
function lastWeek() { const t = localDay(), dow = (new Date(t + "T00:00:00Z").getUTCDay() + 6) % 7, mon = addDays(t, -dow); return [addDays(mon, -7), addDays(mon, -1)]; }
let expCache = null;
function demoExp() { const [f, t] = lastWeek(); return expCache ||= { covered_to: addDays(f, -1), last_week_from: f, last_week_to: t, last_week_saved: false, last_week_done: false, recent: [{ period_from: addDays(f, -7), period_to: addDays(f, -1), rows: 118, server_rows: 118, by_name: "佐藤 一郎", created_at: addDays(f, 0) + "T00:30:00Z" }] }; }
const jstDate = iso => localDay(new Date(iso));
async function logSaved(f, t, n) {
  try { await api.logExport(f, t, n); } catch { $("copied").textContent += "（保存の記録は残せませんでした）"; }
  exp = null; showLastExport();
}
let exp = null;   // last_export(), read at most every 10 minutes
async function getExp() { if (exp && Date.now() - exp.at < 10 * 6e4) return exp.v; const v = await api.lastExport(); exp = { v, at: Date.now() }; return v; }
async function showLastExport() {
  try {
    const v = await getExp(), r = v?.recent?.[0];
    const srv = r && r.server_rows != null && r.server_rows !== r.rows ? `（サーバー ${r.server_rows}件）` : "";
    $("lastexp").innerHTML = r ? `最後の控え：${md(r.period_from)}〜${md(r.period_to)}（${r.rows}件${srv}）を ${esc(r.by_name || "")} が ${esc(when(r.created_at))} に保存${v.last_week_done ? "" : v.last_week_saved ? `・<b>先週分に後から届いた記録・訂正があります。保存し直してください</b>` : `・<b>先週分はまだです</b>`}` : "まだ控えを保存していません。週に1回、先週分を保存しておくと安心です。";
  } catch { $("lastexp").textContent = ""; }
}
$("csvweek").addEventListener("click", async () => {
  const b = $("csvweek"); b.disabled = true;
  try {
    const [f, t] = lastWeek(), months = [...new Set([f.slice(0, 7), t.slice(0, 7)])], all = []; let short = false;
    for (const m of months) { const r = await api.book(m); short ||= (r.total ?? r.length) > r.length; all.push(...r.filter(x => { const d = jstDate(x.checked_at); return d >= f && d <= t; })); }
    all.sort((x, y) => x.checked_at < y.checked_at ? -1 : 1);
    saveRecordsCsv(all, `alcohol-check-records_week_${f}.csv`);
    if (short) { $("copied").textContent = `${all.length}件を保存しましたが、読み込めなかった記録があります。もう一度お試しください`; return; }
    $("copied").textContent = `${md(f)}〜${md(t)}の${all.length}件を保存しました`;
    await logSaved(f, t, all.length);
  } catch (err) { alertErr(err); } finally { b.disabled = false; }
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
  catch (err) { $("fbody").textContent = "保存できませんでした：" + err.message; }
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
  $("flagged").innerHTML = flagged.map((r, i) => `<div><div><b><span class="van" style="background:${esc(r.ink)}"></span>${esc(r.driver)}（${esc(r.vehicle)}）　${KIND[r.kind]}</b><p>${esc(when(r.checked_at))}・${r.alcohol_mg_per_l > 0 ? `アルコール ${Number(r.alcohol_mg_per_l).toFixed(2)} mg/L` : !r.feeling_ok ? "体調不良の申告" : `点検: ${esc(r.note || "要確認")}`}</p></div>${r.own ? `<span class="mut">自分のチェックは別の管理者が確認</span>` : `<button class="btn" data-f="${i}">確認する</button>`}</div>`).join("") || `<p class="empty">異常のあるチェックはありません。</p>`;
  $("flagged").onclick = e => { const b = e.target.closest("button[data-f]"); if (!b) return; const r = flagged[+b.dataset.f];
    const kind = r.alcohol_mg_per_l > 0 ? "alcohol" : "inspection";
    openConfirm({ kind, ref_id: r.id, age_min: r.age_min, title: `${r.vehicle} ${r.driver} ${KIND[r.kind]}`, body: when(r.checked_at) }, kind === "alcohol" ? "本日の運転禁止。帰宅を指示。" : "整備担当者が確認済み。運行可。"); };
  const fresh = pend.filter(r => !r.own && r.age_min <= WIN).length;
  $("pendcount").textContent = pend.length ? `${pend.length}件・すべて 0.00 mg/L、体調・点検とも異常なし${fresh < pend.length ? `。${WIN}分を過ぎたものは1件ずつ確認してください` : ""}` : "";
  $("ptable").tBodies[0].innerHTML = pend.map((r, i) => `<tr><td class="pk">${!r.own && r.age_min <= WIN ? `<input type="checkbox" data-p="${i}" checked aria-label="選ぶ">` : ""}</td><td class="pt">${esc(when(r.checked_at))}</td><td class="pkind">${KIND[r.kind]}</td><td class="pd">${esc(r.driver)}</td><td class="pv"><span class="van" style="background:${esc(r.ink)}"></span>${esc(r.vehicle)}</td><td class="pm">${METH[r.method]}</td><td class="num pr">${Number(r.alcohol_mg_per_l).toFixed(2)}<small class="ph"> mg/L</small></td>
    <td class="pa">${r.own ? `<span class="mut">自分のチェック</span>` : r.age_min > WIN ? `<button class="link" data-one="${i}">確認する</button>` : `<span class="mut">${r.age_min}分前</span><button class="btn ghost ph" data-one="${i}">確認する</button>`}</td></tr>`).join("") || `<tr><td colspan="8"><p class="empty">確認待ちはありません。</p></td></tr>`;
  $("pall").checked = true; $("pall").hidden = !fresh; $("pmethod").parentElement.hidden = $("confirmall").hidden = !fresh; syncConfirm();
  $("missing").innerHTML = miss.map(m => `<div><div><b>${esc(m.driver)}（${esc(m.vehicle)}）</b><p>${md(m.day)}・運転前 ${hm(m.pre_at)}、運転後のチェックなし</p></div><span class="pill">未実施</span></div>`).join("") || `<p class="empty">ありません。</p>`;
  loadLate(); loadInstructions();
}
// 今日のチェック漏れ: who drove without a 運転前 check, or finished without a 運転後 check, and whether they were told.
async function loadLate() {
  let rows = [];
  try { rows = (await api.dayStatus(localDay())).filter(r => r.missing); } catch { rows = []; }
  const MISS = { pre: "運転前", post: "運転後" }, ago = m => m >= 120 ? `${Math.floor(m / 60)}時間${m % 60 ? `${m % 60}分` : ""}` : `${m}分`;
  $("lateinfo").textContent = rows.length ? `${rows.length}人` : "";
  $("ltable").tBodies[0].innerHTML = rows.map(r => `<tr><td><b>${esc(r.driver)}</b></td><td>${esc(r.vehicle || "—")}</td><td><span class="pill">${MISS[r.missing]}</span></td>
    <td class="num">${r.late_min != null ? ago(r.late_min) : "—"}</td>
    <td>${r.escalated_at ? `管理者へ連絡済み（${hm(r.escalated_at)}）` : r.reminded_at ? `本人へ通知済み（${hm(r.reminded_at)}）` : `<span class="mut">まだ</span>`}</td></tr>`).join("")
    || `<tr><td colspan="5"><p class="empty">ありません。</p></td></tr>`;
  labelCells($("ltable"));
}
// 一斉指示: one message to every driver (or one person); each driver taps 確認しました in the app.
let ilist = [];
async function loadInstructions() {
  if ($("itarget").options.length <= 1) {
    const t = await api.team().catch(() => []);
    $("itarget").innerHTML = `<option value="">全員</option>` + t.filter(m => m.active !== false && m.role === "driver").map(m => `<option value="${esc(m.user_id)}">${esc(m.display_name)}</option>`).join("");
  }
  try { ilist = await api.instructions(30); } catch { ilist = []; }
  $("ilog").innerHTML = ilist.map(x => `<div><div><b>${esc(x.body)}</b><p>${when(x.created_at)}・${esc(x.created_name || "")}・確認 ${x.acked}/${x.total}人${(x.waiting || []).length ? `　未確認：${x.waiting.slice(0, 6).map(w => esc(w.name)).join("、")}${x.waiting.length > 6 ? ` ほか${x.waiting.length - 6}人` : ""}` : ""}</p></div>${x.acked < x.total ? `<span class="pill">未確認 ${x.total - x.acked}</span>` : `<span class="pill ok">全員確認</span>`}</div>`).join("")
    || `<p class="empty">まだ送っていません。</p>`;
}
$("iform2").addEventListener("submit", async e => {
  e.preventDefault(); const b = e.target.querySelector("button"), t = $("itarget").value;
  const who = t ? $("itarget").selectedOptions[0].textContent : "全員";
  if (!confirm(`${who}に送信します。よろしいですか？`)) return;
  b.disabled = true;
  try { await api.sendInstruction($("itext").value.trim(), t ? [t] : null); $("itext").value = ""; await loadInstructions(); }
  catch (err) { alertErr(err); } finally { b.disabled = false; }
});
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
    return `<tr><td data-l="検知器">${esc(d.name)}</td><td data-l="種類">${d.kind === "portable" ? "携帯型" : "事務所"}</td><td data-l="型式・番号">${esc([d.model, d.serial].filter(Boolean).join("・"))}</td><td data-l="最終点検">${d.checked_on ? (late ? `<span class="pill">${md(d.checked_on)}</span>` : md(d.checked_on)) : `<span class="pill">未記録</span>`}</td><td data-l="センサー交換">${d.sensor_due ? (soon ? `<span class="pill">${md(d.sensor_due)}・あと${daysTo(d.sensor_due)}日</span>` : md(d.sensor_due)) : "—"}</td><td class="num" data-l="使用回数">${uses[i]}${d.max_uses ? ` / ${d.max_uses}` : ""}</td><td><button class="btn ghost" data-d="${esc(d.id)}">本日点検済みにする</button></td></tr>`; }).join("")
    || `<tr><td colspan="7"><p class="empty">検知器が登録されていません。直行直帰する車両には携帯型を登録してください。</p></td></tr>`;
}
$("dtable").addEventListener("click", async e => { const b = e.target.closest("button[data-d]"); if (!b) return; try { await api.detectorChecked(b.dataset.d); loadDetectors(); } catch (err) { alertErr(err); } });
$("dform").addEventListener("submit", async e => {
  e.preventDefault();
  const port = $("dkind").value === "portable";
  try { await api.addDetector({ name: $("dname").value.trim(), model: $("dmodel").value.trim() || null, serial: $("dserial").value.trim() || null, sensor_due: $("ddue").value || null, checked_on: localDay(), kind: port ? "portable" : "office", vehicle_id: port ? $("dvan").value || null : null }); e.target.reset(); $("dvan").parentElement.hidden = true; jdates(); e.target.closest("dialog").close(); loadDetectors(); }
  catch (err) { alertErr(err); }
});
async function loadManagers(team) {
  const ms = await api.managers(), role = { manager: "安全運転管理者", deputy: "副安全運転管理者" };
  $("suser").innerHTML = team.filter(m => m.role !== "driver").map(m => `<option value="${esc(m.user_id)}">${esc(m.display_name)}</option>`).join("");
  $("mgrtable").tBodies[0].innerHTML = ms.map(m => `<tr><td data-l="名前">${esc(m.name)}</td><td data-l="役職">${role[m.role]}</td><td data-l="選任日">${md(m.appointed_on)}</td><td data-l="届出日">${m.notified_on ? md(m.notified_on) : `<span class="pill">未届出・${md(m.appointed_on)}から15日以内</span>`}</td><td><button class="btn ghost" data-s="${esc(m.id)}">解任</button></td></tr>`).join("")
    || `<tr><td colspan="5"><p class="empty">登録がありません。乗車定員11人以上の車を1台以上、またはその他の車を5台以上使用する事業所では選任が必要です。</p></td></tr>`;
}
$("mgrtable").addEventListener("click", async e => { const b = e.target.closest("button[data-s]"); if (!b) return; if (!confirm("本日付で解任し、一覧から外しますか？")) return; try { await api.endManager(b.dataset.s); loadTeam(); } catch (err) { alertErr(err); } });
$("mform").addEventListener("submit", async e => {
  e.preventDefault(); const sel = $("suser").selectedOptions[0];
  try { await api.addManager({ user_id: sel.value, name: sel.textContent, role: $("srole").value, appointed_on: $("sfrom").value, notified_on: $("snote").value || null }); e.target.reset(); e.target.closest("dialog").close(); loadTeam(); }
  catch (err) { alertErr(err); }
});
async function loadTeam() {
  const [t, lic] = await Promise.all([api.team(), api.licences().catch(() => [])]);
  const L = new Map(lic.map(l => [l.user_id, l]));
  const licCell = m => { const l = L.get(m.user_id); if (!l || m.active === false) return `<span class="mut">—</span>`;
    const d = l.expires_on ? new Date(l.expires_on + "T00:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, year: "numeric", month: "long", day: "numeric" }) : "";
    const tag = l.status === "expired" ? `<span class="pill">期限切れ</span>` : l.status === "soon" ? `<span class="pill">あと${l.days_left}日</span>` : l.status === "missing" ? `<span class="pill">未登録</span>` : "";
    return `${l.class ? esc(l.class) + " " : ""}${d}${tag ? " " + tag : ""}${l.check_old && l.status !== "missing" ? `<small class="mut"> 確認から1年以上</small>` : ""}`; };
  const role = { driver: "ドライバー", manager: "管理者", admin: "管理者（オーナー）" };
  loadManagers(t);
  const myId = live ? (await sb.auth.getUser()).data.user?.id : null;
  const loc = { when_in_use: "位置情報「使用中のみ」", denied: "位置情報オフ", off: "位置情報オフ" };
  $("ttable").tBodies[0].innerHTML = t.map(m => `<tr class="${m.active === false ? "off" : ""}"><td>${esc(m.display_name)}</td><td>${role[m.role] || esc(m.role)}</td>
    <td>${m.active === false ? `<span class="mut">無効（${m.left_on ? md(m.left_on) : ""}）</span>` : loc[m.location_status] ? `<span class="pill">${loc[m.location_status]}</span>` : ""}</td>
    <td>${m.role !== "driver" ? `<span class="mut">—</span>` : m.location_consent_at ? `${md(m.location_consent_at.slice(0, 10))} 同意` : `<span class="pill">未同意</span>`}</td>
    <td>${licCell(m)}${L.has(m.user_id) && m.active !== false ? ` <button class="link" data-lic="${esc(m.user_id)}">編集</button>` : ""}</td>
    <td class="rowmenu">${(() => { const items = (m.active !== false && m.role === "driver" ? `<button data-u="${esc(m.user_id)}" data-r="manager">管理者にする</button>` : "") + (m.active !== false && m.role === "manager" && m.user_id !== myId ? `<button data-u="${esc(m.user_id)}" data-r="driver">ドライバーにする</button>` : "") + (m.role !== "admin" && m.user_id !== myId ? `<button class="${m.active === false ? "" : "danger"}" data-act="${esc(m.user_id)}" data-on="${m.active === false ? 1 : 0}">${m.active === false ? "有効に戻す" : "無効にする（退職）"}</button>` : ""); return items ? `<details><summary aria-label="${esc(m.display_name)}の操作">…</summary><div class="menu">${items}</div></details>` : ""; })()}</td></tr>`).join("");
  labelCells($("ttable"));
}
$("ttable").addEventListener("click", async e => {
  const lb = e.target.closest("button[data-lic]"); if (lb) { openLicence(lb.dataset.lic); return; }
  const a = e.target.closest("button[data-act]");
  if (a) { const on = a.dataset.on === "1"; if (!on && !confirm("このメンバーはアプリとダッシュボードを利用できなくなります（記録は残ります）。無効にしますか？")) return; try { await api.setActive(a.dataset.act, on); loadTeam(); } catch (err) { alertErr(err); } return; }
  const b = e.target.closest("button[data-u]"); if (!b) return; try { await api.setRole(b.dataset.u, b.dataset.r); loadTeam(); } catch (err) { alertErr(err); } });
let licUser = null;
async function openLicence(uid) {
  const l = (await api.licences().catch(() => [])).find(x => x.user_id === uid) || {};
  licUser = uid; $("ltitle").textContent = `運転免許　${l.name || ""}`;
  $("lnum").value = ""; $("lnum").placeholder = l.number_last4 ? `登録済み（下4桁 ${l.number_last4}）` : "1234";
  $("lclass").value = l.class || "普通"; $("lexp").value = l.expires_on || ""; $("lchk").value = l.checked_on || localDay();
  $("licdlg").showModal();
}
$("lcancel").addEventListener("click", () => $("licdlg").close());
$("licform").addEventListener("submit", async e => { e.preventDefault();
  const num = $("lnum").value.replace(/\D/g, "");
  try { await api.setLicence(licUser, { number: num || null, cls: $("lclass").value, expires: $("lexp").value, checked: $("lchk").value }); $("licdlg").close(); loadTeam(); } catch (err) { alertErr(err); } });
$("vform").addEventListener("submit", async e => {
  e.preventDefault();
  const dlg = e.target.closest("dialog"), name = $("vname").value.trim();
  $("verr").textContent = "";
  if (allVans.some(x => x.id !== editVan && !x.retired_on && x.name === name)) { $("verr").textContent = `「${name}」はすでに登録されています。`; return; }
  const v = { name, plate: $("vplate").value.trim() || null, shaken_due: $("vshaken").value || null, periodic_inspection_due: $("vperiodic").value || null, insurance_due: $("vins").value || null };
  try { await (editVan ? api.updateVehicle(editVan, v) : api.addVehicle(v)); e.target.reset(); dlg.close(); await loadVehicles(); } catch (err) { $("verr").textContent = "保存できませんでした。" + err.message; }
});
function openVan(v) {
  editVan = v?.id || null;
  $("vform").reset(); $("verr").textContent = "";
  $("vdlgt").textContent = v ? `${v.name}を編集` : "車両を追加"; $("vsave").textContent = v ? "保存" : "追加";
  $("vname").value = v?.name || ""; $("vplate").value = v?.plate || "";
  $("vshaken").value = v?.shaken_due || ""; $("vperiodic").value = v?.periodic_inspection_due || ""; $("vins").value = v?.insurance_due || "";
  $("vretire").hidden = !v; $("vretire").textContent = v?.retired_on ? "使用を再開" : "使用終了にする";
  $("vdlg").showModal();
}
$("vadd").addEventListener("click", () => openVan(null));
$("vtable").addEventListener("click", e => { const b = e.target.closest("button[data-v]"); if (b) openVan(allVans.find(v => v.id === b.dataset.v)); });
$("vretire").addEventListener("click", async () => {
  const v = allVans.find(x => x.id === editVan); if (!v) return;
  if (!v.retired_on && !confirm(`${v.name}を使用終了にしますか？ドライバーのアプリと今日の運行に表示されなくなります（記録は残ります）。`)) return;
  try { await api.updateVehicle(v.id, { retired_on: v.retired_on ? null : localDay() }); $("vdlg").close(); await loadVehicles(); } catch (err) { $("verr").textContent = "保存できませんでした。" + err.message; }
});
// ---------- invites, 氏名, holidays, incidents ----------
let icodes = [];
const inviteText = x => `${x.name}さん\nKaidō Fleetアプリの招待コード：${x.code}\n1回のみ有効、有効期限は7日です。`;
$("iform").addEventListener("reset", () => { icodes = []; $("icodes").hidden = true; $("icodes").innerHTML = ""; $("ierr").textContent = ""; });
$("iform").addEventListener("submit", async e => {
  e.preventDefault(); $("ierr").textContent = "";
  const names = $("iname").value.split(/\r?\n/).map(x => x.trim()).filter(Boolean), b = e.submitter;
  const twice = names.find((n, i) => names.indexOf(n) !== i);
  if (twice) { $("ierr").textContent = `「${twice}」が2回入っています。`; return; }
  if (b) b.disabled = true;
  try {
    icodes = [...icodes, ...await api.createInvites(names)]; $("iname").value = "";
    $("icodes").innerHTML = `<table class="codes"><thead><tr><th>氏名</th><th>招待コード</th><th></th></tr></thead><tbody>${icodes.map((x, i) => `<tr><td>${esc(x.name)}</td><td><b class="mono">${esc(x.code)}</b></td><td class="act"><button class="btn ghost sm" type="button" data-ic="${i}">案内文をコピー</button></td></tr>`).join("")}</tbody></table>
      ${icodes.length > 1 ? `<button class="btn ghost sm" type="button" data-ic="all">全員分をコピー</button>` : ""}`;
    $("icodes").hidden = false;
  } catch (err) { $("ierr").textContent = err.message; }
  if (b) b.disabled = false;
});
$("icodes").addEventListener("click", async e => {
  const b = e.target.closest("[data-ic]"); if (!b) return;
  try { await navigator.clipboard.writeText(b.dataset.ic === "all" ? icodes.map(x => `${x.name}\t${x.code}`).join("\n") : inviteText(icodes[+b.dataset.ic])); b.textContent = "コピーしました"; }
  catch { $("ierr").textContent = "コピーできませんでした。コードを選択してコピーしてください。"; }
});
$("rename").addEventListener("click", () => { $("nname").value = $("user").textContent; $("namedlg").showModal(); });
$("ncancel").addEventListener("click", () => $("namedlg").close());
$("nform").addEventListener("submit", async e => { e.preventDefault();
  try { await api.setMyName($("nname").value.trim()); $("user").textContent = $("nname").value.trim(); $("avatar").textContent = $("nname").value.trim().slice(0, 1); $("namedlg").close(); if (location.hash === "#team") loadTeam(); } catch (err) { alertErr(err); } });
// 速度超過のルール: how far over the limit, and for how long, counts as speeding for this company.
function speedRuleText(m, sec) {
  return `制限速度を <b>${m} km/h</b> 以上超えた状態が <b>${sec} 秒</b> 以上続いたら、速度超過として記録します。` +
    `<br>例：制限 50 km/h の道なら、${50 + m} km/h 以上で ${sec} 秒走ると記録されます。`;
}
async function loadSpeedRule() {
  try {
    const r = await api.speedRule();
    $("smargin").value = r.margin_kmh; $("ssec").value = r.min_seconds;
    $("srule").innerHTML = speedRuleText(r.margin_kmh, r.min_seconds);
  } catch (err) { $("srule").textContent = "ルールを読み込めませんでした。"; }
}
for (const id of ["smargin", "ssec"]) $(id).addEventListener("input", () => {
  const m = +$("smargin").value, sec = +$("ssec").value;
  if (Number.isFinite(m) && Number.isFinite(sec)) $("srule").innerHTML = speedRuleText(m, sec);
});
$("sform").addEventListener("submit", async e => {
  e.preventDefault();
  const b = e.target.querySelector("button"); b.disabled = true;
  try { await api.setSpeedRule(+$("smargin").value, +$("ssec").value); b.textContent = "保存しました"; setTimeout(() => { b.textContent = "保存"; }, 1600); }
  catch (err) { alertErr(err); } finally { b.disabled = false; }
});

const JPH = /元日|成人|建国|天皇誕生|春分|昭和|憲法|みどり|こども|海の日|山の日|敬老|秋分|スポーツ|文化|勤労|振替|国民の休日/;
async function loadHolidays() {
  const hs = await api.holidays();
  // One line instead of a year of dates; the list opens on demand.
  const ny = h => /年末|年始|正月|大晦日|三が日/.test(h.name), jp = h => !ny(h) && JPH.test(h.name);
  const c = [["祝日", hs.filter(jp).length], ["年末年始", hs.filter(ny).length], ["会社の休み", hs.filter(h => !ny(h) && !jp(h)).length]].filter(x => x[1]);
  $("hsum").textContent = c.length ? c.map(([k, n]) => `${k} ${n}日`).join("・") + " 登録済み" : "休日は登録されていません";
  $("hlist").innerHTML = hs.map(h => `<div><div><b>${esc(h.name)}</b><p>${esc(new Date(h.day + "T12:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, year: "numeric", month: "long", day: "numeric", weekday: "short" }))}</p></div><button class="btn ghost" data-h="${esc(h.day)}">削除</button></div>`).join("")
    || `<p class="empty">休日が登録されていません。「祝日・年末年始を入れる」で今年と来年の祝日を登録できます。</p>`;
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
    ${r.reviewed_at ? `<span class="ok">確認済み</span>` : `<button class="btn" data-inc="${i}">確認する</button>`}</div>`).join("") || `<p class="empty">過去90日間の報告はありません。</p>`;
}
$("ilist").addEventListener("click", e => { const b = e.target.closest("button[data-inc]"); if (!b) return; const r = incs[+b.dataset.inc];
  openConfirm({ kind: "incident", ref_id: r.id, title: `${r.vehicle || ""} ${r.driver || ""}`, body: r.description }, "内容を確認し、再発防止を指導。"); });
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
  if (window.AppleMap?.available()) return AppleMap.compat($(id), { center: depot });
  if (!window.maplibregl) return null;
  const m = new maplibregl.Map({ container: id, center: depot, zoom: 12.6, attributionControl: { compact: true },
    style: { version: 8, glyphs: "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf", sources: {}, layers: [{ id: "bg", type: "background", paint: { "background-color": paper } }] },
    localIdeographFontFamily: "'Hiragino Sans', 'Hiragino Kaku Gothic ProN', 'BIZ UDPGothic', 'Yu Gothic UI', 'Meiryo', sans-serif" , locale: MAP_JA });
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
const fitTo = (m, coords, pad = 40) => { if (coords.length < 2) return; if (m._apple) return m.fit(coords); const b = coords.reduce((b, p) => b.extend(p), new maplibregl.LngLatBounds(coords[0], coords[0])); m.fitBounds(b, { padding: pad, duration: 0, maxZoom: 15 }); };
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
  $("plegend").innerHTML = `<span><i class="dash"></i>実際 ${(p.actual_m / 1000).toFixed(1)} km</span><span><i style="background:${esc(p.ink)}"></i>提案 ${(p.best_m / 1000).toFixed(1)} km</span><span class="mut">番号は順番が変わる訪問先（提案順）</span>`
    + (moved.length ? `<ul class="moves">${moved.slice(0, 3).map(x => `<li><b>${esc(x.q[2] || "訪問先")}</b>　${x.was}番目 → <b>${x.now}番目</b></li>`).join("")}${moved.length > 3 ? `<li class="mut">ほか ${moved.length - 3}件の順番が変わります</li>` : ""}</ul>` : "");
  whenReady(pmap, () => {
    // Suggested route underneath (wide, soft), the driven route on top as a thin dashed line
    put(pmap, "best", fc(best), { type: "line", paint: { "line-color": p.ink, "line-width": 4, "line-opacity": 0.6 }, layout: { "line-cap": "round", "line-join": "round" } });
    put(pmap, "actual", fc(actual), { type: "line", paint: { "line-color": dark ? "#d0d0d4" : "#3a3c3e", "line-width": 2, "line-dasharray": [2, 1.6] }, layout: { "line-join": "round" } });
    put(pmap, "pdepot", fc([{ type: "Feature", properties: {}, geometry: { type: "Point", coordinates: depot } }]), { type: "circle", paint: { "circle-radius": 6, "circle-color": M.halo, "circle-stroke-color": M.depot, "circle-stroke-width": 2.5 } });
    put(pmap, "pstops", fc(pts), { type: "circle", paint: { "circle-radius": ["case", ["==", ["get", "m"], 1], 9, 4], "circle-color": ["case", ["==", ["get", "m"], 1], p.ink, M.halo], "circle-stroke-color": p.ink, "circle-stroke-width": 1.5 } });
    // Numbers get their own source, so the dots still draw if the label font can't load
    if (!pmap.getSource("pnums")) pmap.addSource("pnums", { type: "geojson", data: fc(pts) }); else pmap.getSource("pnums").setData(fc(pts));
    if (!pmap.getLayer("pnums")) pmap.addLayer({ id: "pnums", type: "symbol", source: "pnums", filter: ["==", ["get", "m"], 1], layout: { "text-field": ["get", "n"], "text-font": ["Noto Sans Bold"], "text-size": 12, "text-allow-overlap": true },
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
  if (!days.length) { $("kmchart").innerHTML = `<p class="empty">運行記録がまだありません。</p>`; return; }
  const tot = days.map(d => rows.filter(r => r.day === d).reduce((s, r) => s + +r.km, 0)), max = Math.max(...tot) || 1;
  const W = Math.max(320, Math.round($("kmchart").clientWidth) || 1000), H = 220, L = 8, R = 56, B = 22, T = 10, bw = (W - L - R) / days.length;
  let g = "";
  for (const f of [1 / 3, 2 / 3, 1]) { const y = H - B - f * (H - B - T); g += `<line x1="${L}" x2="${W - R + 6}" y1="${y.toFixed(1)}" y2="${y.toFixed(1)}" class="grid"/><text x="${W - 2}" y="${(y + 4).toFixed(1)}" text-anchor="end" class="gl">${Math.round(max * f)} km</text>`; }
  days.forEach((d, i) => {
    // One bar per day in one ink; today (still running) is the one highlight. The split by van is in the tooltip.
    const part = d === localDay(), h = (tot[i] / max) * (H - B - T), y = H - B - h;
    const by = rows.filter(r => r.day === d && +r.km > 0).sort((a, b) => b.km - a.km).map(r => `${r.vehicle} ${(+r.km).toFixed(1)} km`).join("\n");
    g += `<rect x="${(L + i * bw + 2).toFixed(1)}" y="${y.toFixed(1)}" width="${(bw - 4).toFixed(1)}" height="${h.toFixed(1)}" class="${part ? "kb now" : "kb"}"><title>${md(d)} 合計 ${tot[i].toFixed(1)} km${part ? "（途中）" : ""}\n${esc(by)}</title></rect>`;
    if (part) g += `<text x="${(L + i * bw + bw / 2).toFixed(1)}" y="${(y - 4).toFixed(1)}" text-anchor="middle" class="gl">途中</text>`;
    if (i % 7 === 0 || i === days.length - 1) g += `<text x="${(L + i * bw + bw / 2).toFixed(1)}" y="${H - 6}" text-anchor="middle">${new Date(d + "T12:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, month: "numeric", day: "numeric" })}</text>`;
  });
  $("kmchart").innerHTML = `<svg viewBox="0 0 ${W} ${H}" role="img" aria-label="日ごとの走行距離">${g}</svg>`;
}
async function loadInsights() {
  const T = localDay(), F = addDays(T, -30);
  const [st0, vd, sp, pl, sv, rt] = await Promise.all([api.stats(F, T), api.vanDays(F, T), api.spots(F, T), api.plans(F, T), api.svcStats(F, T).catch(() => ({})), api.ratings(F, T).catch(() => null)]);
  // お客様の評価: the share in one line, then every 不満 visit so the manager can call back.
  $("ratebox").hidden = !rt || !rt.n;
  if (rt && rt.n) {
    const pc = n => Math.round(100 * n / rt.n);
    $("rates").innerHTML = `<p class="rsum"><b>満足 ${pc(rt.good)}%</b>　ふつう ${pc(rt.ok)}%・不満 ${pc(rt.bad)}%　<span class="mut">回答 ${rt.n}件${rt.asked ? `（リンクを送った完了 ${rt.asked}件のうち）` : ""}${rt.quick ? `・完了から2分以内の回答 ${rt.quick}件` : ""}${rt.changed ? `・管理者の訂正 ${rt.changed}件` : ""}</span></p>`
      + (rt.low || []).map(l => `<div><div><b>${esc(l.site)}</b><p>${md(l.at.slice(0, 10))}・${esc(l.kind)}・${esc(l.tech || "")}${l.note ? `・${esc(l.note)}` : ""}</p></div><span class="pill">不満</span></div>`).join("");
  }
  const kp = (ja, val, unit, cap) => `<div><dl><dt>${ja}</dt><dd>${val ?? "—"}${val != null && unit ? `<small>${unit}</small>` : ""}</dd></dl><p>${cap}</p></div>`;
  $("skpis").hidden = !sv.jobs;
  // Service visits have time windows and urgent repairs, so a shortest-distance reorder is the wrong advice there.
  // With nothing recorded yet there is nothing to draw either: no empty maps.
  $("routesugg").hidden = !!sv.jobs || !pl.length; $("spotsbox").hidden = !!sv.jobs || !sp.length;
  if (!sv.jobs) {
    $("svtable").tBodies[0].innerHTML = `<tr><td colspan="7"><p class="empty">完了した作業がまだありません。作業が終わると、技術者ごとの件数や到着率がここに表示されます。</p></td></tr>`;
    $("repeat").innerHTML = `<p class="empty">故障を繰り返している現場はありません。</p>`;
  }
  if (sv.jobs) {
    $("skpis").innerHTML = kp("作業", sv.jobs, "件", Object.entries(sv.by_kind || {}).sort((a, b) => b[1] - a[1]).slice(0, 3).map(([k, n]) => `${k} ${n}`).join("・"))
      + kp("時間内到着率", sv.on_time_pct, "%", `訪問 ${sv.jobs}件のうち`)
      + kp("初回完了率", sv.ftf_pct, "%", (sv.by_kind || {})["修理"] ? `修理 ${sv.by_kind["修理"]}件のうち` : "修理のうち")
      + kp("緊急時の到着時間", sv.em_median_min, "分", `中央値・2時間以内 ${sv.em_within_2h_pct ?? "—"}%（${sv.emergencies}件）`);
    // By person: technicians move between vans, and the company manages people, not vans.
    const bp = (sv.by_person || []).slice().sort((a, b) => b.jobs - a.jobs), mxh = Math.max(...bp.map(v => +v.site_h + +v.drive_h), 1);
    $("svtable").tBodies[0].innerHTML = bp.map(v => `<tr><td><b>${esc(v.name)}</b>${v.vans ? `<br><small>${esc(v.vans)}</small>` : ""}</td><td class="num">${v.jobs}</td>
      <td><span class="tbar" title="作業 ${v.site_h}時間・移動 ${v.drive_h}時間"><i style="width:${Math.round(100 * v.site_h / mxh)}px"></i><i class="mv" style="width:${Math.round(100 * v.drive_h / mxh)}px"></i><span>${Math.round(v.site_h)}h / ${Math.round(v.drive_h)}h</span></span></td>
      <td class="num">${v.avg_site_min ?? "—"}<small>分</small></td>
      <td class="num${v.ftf_pct != null && v.ftf_pct < 80 ? " wa" : ""}">${v.ftf_pct ?? "—"}<small>${v.ftf_pct != null ? "%" : ""}</small></td>
      <td class="num${v.on_time_pct < 90 ? " wa" : ""}">${v.on_time_pct}<small>%</small></td>
      <td class="num${v.speeding >= 5 ? " wa" : ""}">${v.speeding}<small>回</small></td></tr>`).join("");
    labelCells($("svtable"));
    $("repeat").innerHTML = (sv.repeat_sites || []).map(r => `<a class="spot" href="#sites" data-site="${esc(r.location_id)}"><b>${esc(r.site)}</b><span>修理 ${r.repairs}回</span></a>`).join("") || `<p class="empty">故障を繰り返している現場はありません。</p>`;
  }
  const st = st0.filter(v => v.days > 0).sort(byVan), max = Math.max(...st.map(v => +v.km_per_stop || 0), 0.01);
  // One suggestion per van (its biggest), most to gain first
  const seen = new Set(); plans = pl.filter(p => !seen.has(p.vehicle_id) && seen.add(p.vehicle_id)).slice(0, 6);
  const total = pl.reduce((s, p) => s + +p.saving_m, 0) / 1000;
  $("sugg").innerHTML = plans.length ? `<p class="mut" style="padding:0 16px 10px;margin:0">30日で合計 ${total.toFixed(0)} km 短縮できる計算です（${pl.length}件）。距離だけで順番を並べ替えた計算で、渋滞や時間指定は考慮していません。</p>` + plans.map((p, i) => `<button data-i="${i}"><span><b><span class="van" style="background:${esc(p.ink)}"></span>${md(p.day)} ${esc(p.vehicle)}</b><p>同じ訪問先で ${(p.actual_m / 1000).toFixed(1)} → ${(p.best_m / 1000).toFixed(1)} km</p></span><span class="save">−${(p.saving_m / 1000).toFixed(1)} km</span></button>`).join("")
    : `<p class="empty">運行記録が蓄積されると、ここに提案が表示されます。</p>`;
  if (!$("routesugg").hidden) { if (!pmap) pmap = miniMap("pmap"); else pmap.resize(); }
  if (plans.length && !$("routesugg").hidden) showPlan(0);
  kmChart(vd);
  const top = sp.slice(0, 8), mx = Math.max(...sp.map(s => s.total_min), 1);
  $("spots").innerHTML = top.map(s => `<div class="spot"><b>${esc(s.name.replace(/^S-\d+\s*/, ""))}</b><span>${Math.floor(s.total_min / 60)}時間${s.total_min % 60}分・${s.visits}回</span></div>`).join("") || `<p class="empty">まだ記録がありません。</p>`;
  if (!$("spotsbox").hidden) { if (!smap) smap = miniMap("smap"); else smap.resize(); }
  if (smap) whenReady(smap, () => {
    put(smap, "spots", fc(sp.map(s => ({ type: "Feature", properties: { r: 4 + 14 * s.total_min / mx, n: s.name }, geometry: { type: "Point", coordinates: [s.lon, s.lat] } }))),
      { type: "circle", paint: { "circle-radius": ["get", "r"], "circle-color": dark ? "#F0924A" : "#E07A2C", "circle-opacity": 0.55, "circle-stroke-color": dark ? "#F0924A" : "#E07A2C", "circle-stroke-width": 1 } });
    fitTo(smap, sp.map(s => [s.lon, s.lat]));
  });
  $("itable").tBodies[0].innerHTML = st.map(v => `<tr><td><span class="van" style="background:${esc(v.ink)}"></span>${esc(v.vehicle)}</td><td class="num">${v.days}<small> 日</small></td><td class="num">${Math.round(v.km)}<small> km</small></td><td class="num">${(+v.drive_h).toFixed(1)}<small> 時間</small></td><td class="num">${v.stops}</td><td class="num">${Math.round(+v.dwell_min)}<small> 分</small></td><td><span class="kps"><i class="${+v.km_per_stop === max ? "hi" : ""}" style="width:${Math.round(110 * v.km_per_stop / max)}px"></i><span>${(+v.km_per_stop).toFixed(2)} km</span></span></td><td class="num ${v.speeding >= 5 ? "wa" : ""}">${v.speeding}</td></tr>`).join("") || `<tr><td colspan="8"><p class="empty">運行記録がまだありません。</p></td></tr>`;
  labelCells($("itable"));
  loadHours();
}
$("repeat").addEventListener("click", e => { const a = e.target.closest("[data-site]"); if (a) siteSel = a.dataset.site; });
$("sugg").addEventListener("click", e => { const b = e.target.closest("button[data-i]"); if (b) showPlan(+b.dataset.i); });
// ---------- jobs and dispatch (作業) ----------
// One row per van from 8時 to 20時: each visit is a block inside its appointment window.
// Emergencies and late-looking jobs come first; a job with no van gets the nearest vans, ranked by arrival time.
let jobs = [], jsel = null, jmap = null, near = [];
const JH0 = 8, JH1 = 20;
const jpos = iso => Math.max(0, Math.min(100, (jstHour(new Date(iso)) - JH0) / (JH1 - JH0) * 100));
const mins = (a, b) => Math.round((new Date(b) - new Date(a)) / 6e4);
const dur = m => m >= 60 ? `${Math.floor(m / 60)}時間${m % 60 ? (m % 60) + "分" : ""}` : `${m}分`;
const SLA = { breach: "期限切れ", risk: "遅れそう", late: "遅れて到着", ok: "" };
const STATUS = { open: "未手配", assigned: "予定", on_site: "作業中", done: "完了", parts: "部品待ち", cancelled: "取消" };
Object.assign(api0, {
  async dayJobs(d) { const { data, error } = await sb.rpc("day_jobs", { p_day: d }); if (error) throw error; return data || []; },
  async nearby(id) { const { data, error } = await sb.rpc("nearby_vans", { p_job: id }); if (error) throw error; return data || []; },
  // 記録簿の控え (0027): who saved which period. The demo keeps it on the page only.
  async lastExport() { if (demo) return demoExp(); const { data, error } = await sb.rpc("last_export"); if (error) throw error; return data; },
  async logExport(f, t, n) { if (demo) { demoExp().recent.unshift({ period_from: f, period_to: t, rows: n, by_name: "佐藤 一郎", created_at: new Date().toISOString() }); demoExp().recent[0].server_rows = n; if (f <= demoExp().last_week_from && t >= demoExp().last_week_to) demoExp().last_week_saved = demoExp().last_week_done = true; return; }
    const { error } = await sb.rpc("log_export", { p_from: f, p_to: t, p_rows: n }); if (error) throw error; },
  async pinState() { if (demo) return { state: "none" }; const { data } = await sb.rpc("my_pin_state"); return data || { state: "none" }; },
  async setPin(p, old) { const { data, error } = await sb.rpc("set_my_pin", { p_pin: p, p_old: old || null }); if (error) throw error; return data; },
  async ratings(f, t) { if (demo) return { n: 52, good: 46, ok: 5, bad: 1, asked: 61, low: [{ site: "らーめん 銀杏", at: "2026-12-16T05:20:00Z", kind: "修理", tech: "加藤 さくら", note: "部品取り寄せのため再訪問" }] };
    const { data, error } = await sb.rpc("rating_stats", { p_from: f, p_to: t }); if (error) throw error; return data; },
  async jobReport(id) {
    if (demo) return { photos: [{ when: "before" }, { when: "before" }, { when: "after" }, { when: "after" }], signature_path: "demo", signed_by: "料理長 森", report_path: "demo", rating: 3 };
    const { data, error } = await sb.from("jobs").select("photos, signature_path, signed_by, report_path, rating").eq("id", id).single(); if (error) throw error; return data; },
  async signed(paths) {
    if (!paths.length) return {};
    const { data } = await sb.storage.from("fleet-photos").createSignedUrls(paths, 600);
    return Object.fromEntries((data || []).filter(x => x.signedUrl).map(x => [x.path, x.signedUrl])); },
  async shareJob(id) { const { data, error } = await sb.rpc("share_job", { p_job: id }); if (error) throw error; return data; },
  async assign(id, v) { const { data, error } = await sb.rpc("assign_job", { p_job: id, p_vehicle: v }); if (error) throw error; return data; },
  async cancelJob(id) { if (!live) return; const { error } = await sb.rpc("cancel_job", { p_job: id }); if (error) throw error; },
  async assignDay(d, save, expect = null) { const { data, error } = await sb.rpc("assign_day", { p_day: d, p_save: save, p_expect: expect }); if (error) throw error; return data; },
  async vansForJob(id) { const { data, error } = await sb.rpc("vans_for_job", { p_job: id }); if (error) throw error; return data || []; },
  async jobDays(from) { const { data, error } = await sb.rpc("job_days", { p_from: from, p_days: 7 }); if (error) throw error; return data || []; },
  async planInspections(a) { const { data, error } = await sb.rpc("plan_inspections", a); if (error) throw error; return data; },
  async sitePos() { if (demo) return (await sb.from("locations").select("id, position")).data || [];
    return allRows("locations", "id, position", q => q.not("kind", "is", null)); },
  async updateJob(a) { const { data, error } = await sb.rpc("update_job", a); if (error) throw error; return data; },
  async jobSeen(id) { const { data, error } = await sb.rpc("job_seen", { p_job: id }); if (error) throw error; return data; },
  async createJob(a) { const { data, error } = await sb.rpc("create_job", a); if (error) throw error; return data; },
  async sites() { const { data, error } = await sb.rpc("site_list"); if (error) throw error; return data || []; },
  async site(id) { const { data, error } = await sb.rpc("site_detail", { p_location: id }); if (error) throw error; return data; },
  async svcStats(from, to) { const { data, error } = await sb.rpc("service_stats", { p_from: from, p_to: to }); if (error) throw error; return data || {}; }
});
const median = a => { const s = [...a].sort((x, y) => x - y), m = s.length >> 1; return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2; };
// One count for 今日, 作業 and the badge: no van yet, past its time, or likely to be late. Each job is in one group only.
function jobTrouble(list) {
  const as = list.filter(j => j.status === "assigned");
  return { open: list.filter(j => j.status === "open").sort((a, b) => (b.kind === "emergency") - (a.kind === "emergency")), over: as.filter(j => j.sla === "breach"), risk: as.filter(j => j.sla === "risk") };
}
const lateText = t => [t.over.length && `時間を過ぎた訪問 ${t.over.length}件`, t.risk.length && `遅れそうな訪問 ${t.risk.length}件`].filter(Boolean).join("・");
function jobBadge(list) { const t = jobTrouble(list), n = t.open.length + t.over.length + t.risk.length, b = $("jobbadge"); b.hidden = !n; b.textContent = n; }
const urgent = j => j.status === "open" || ((j.sla === "breach" || j.sla === "risk") && !["done", "parts", "cancelled"].includes(j.status));
function jobKpis() {
  const live = jobs.filter(j => j.status !== "cancelled"), done = live.filter(j => ["done", "parts"].includes(j.status));
  const arrived = live.filter(j => j.arrived_at), ontime = arrived.filter(j => j.sla === "ok").length;
  const tr = jobTrouble(live), open = tr.open, risk = [...tr.over, ...tr.risk];
  const em = live.filter(j => j.kind === "emergency" && j.arrived_at).map(j => mins(j.created_at, j.arrived_at));
  const kp = (ja, val, unit, cap, warn) => `<div class="${warn ? "w" : ""}"><dl><dt>${ja}</dt><dd>${val}${unit ? `<small>${unit}</small>` : ""}</dd></dl><p>${cap}</p></div>`;
  $("jkpis").innerHTML =
    kp("作業", `${done.length}`, `/ ${live.length}件`, `作業中 ${live.filter(j => j.status === "on_site").length}件・部品待ち ${live.filter(j => j.status === "parts").length}件`) +
    kp("未手配", `${open.length}`, "件", open.length ? `${esc(open[0].site)}${open.length > 1 ? ` ほか${open.length - 1}件` : ""}` : jobs.length ? "すべて手配済みです" : "作業はありません", open.length > 0) +
    kp("時間内到着率", arrived.length ? `${Math.round(100 * ontime / arrived.length)}` : "—", arrived.length ? "%" : "", arrived.length - ontime ? `到着 ${arrived.length}件のうち${arrived.length - ontime}件が枠の後` : `到着 ${arrived.length}件・${lateText(tr) || "遅れなし"}`, arrived.length && ontime / arrived.length < 0.9) +
    kp("緊急時の到着時間", em.length ? `${Math.round(median(em))}` : `<span class="none">${open.some(j => j.kind === "emergency") ? "まだ到着していません" : "本日の緊急対応はありません"}</span>`, em.length ? "分" : "", em.length ? `緊急 ${em.length}件・受付から到着の中央値` : open.some(j => j.kind === "emergency") ? "緊急 1件が手配待ち" : "");
  const first = open[0] || risk[0];
  $("jfinding").innerHTML = !live.length ? "この日の作業はありません。「作業を追加」から登録できます。"
    : first ? `<b>${first.status === "open" ? "手配が必要" : SLA[first.sla]}: ${esc(first.site)}</b>　${esc(first.title)}`
    : `${live.length}件の作業のうち${done.length}件完了。遅れはありません。`;
  if (day === localDay()) jobBadge(jobs);
}
function gantt() {
  const rows = new Map();
  rows.set("", { name: "未手配", ink: "var(--warn)", list: [] });
  [...board].sort(byVan).forEach(b => { if (!b.rest || jobs.some(j => j.vehicle_id === b.vehicle_id)) rows.set(b.vehicle_id, { name: b.vehicle, ink: b.ink, driver: b.driver, list: [] }); });
  jobs.filter(j => j.status !== "cancelled").forEach(j => { const k = j.vehicle_id || ""; if (!rows.has(k)) rows.set(k, { name: j.vehicle, ink: j.ink, driver: j.driver, list: [] }); rows.get(k).list.push(j); });
  if (!rows.get("").list.length) rows.delete("");
  const hours = [...Array(JH1 - JH0 + 1)].map((_, i) => JH0 + i);
  const head = `<div class="g-row g-head"><span></span><span class="g-track">${hours.map(h => `<i style="left:${(h - JH0) / (JH1 - JH0) * 100}%">${h}</i>`).join("")}</span></div>`;
  const nowAt = day === localDay() ? `<i class="g-now" style="left:${jpos(new Date().toISOString())}%"></i>` : "";
  // Not there yet but the window has opened: draw it from now, where it can still happen
  // Visits not reached yet are laid out one after another from now (with ~15 min to drive between), inside their windows.
  const plan = new Map();
  for (const [k, r] of rows) {
    let cur = Date.now();
    r.list.filter(j => j.arrived_at).forEach(j => { cur = Math.max(cur, j.finished_at ? new Date(j.finished_at).getTime() : new Date(j.arrived_at).getTime() + j.est_min * 6e4); });
    r.list.filter(j => !j.arrived_at).sort((a, b) => (a.kind === "emergency" ? 0 : 1) - (b.kind === "emergency" ? 0 : 1) || new Date(a.window_start || a.created_at) - new Date(b.window_start || b.created_at)).forEach(j => {
      const ws = Math.max(new Date(j.window_start || j.created_at).getTime(), carried(j) ? Date.now() : 0);
      const st = k === "" || day !== localDay() ? ws : Math.max(ws, cur + 15 * 6e4);
      plan.set(j.id, st); if (k !== "") cur = st + j.est_min * 6e4;
    });
  }
  const startOf = j => j.arrived_at || new Date(plan.get(j.id) ?? new Date(j.window_start || j.created_at).getTime()).toISOString();
  const endOf = j => j.finished_at || new Date(Math.max(j.arrived_at ? Date.now() : 0, new Date(startOf(j)).getTime() + j.est_min * 6e4)).toISOString();
  const lanes = list => { const ends = []; list.sort((a, b) => new Date(startOf(a)) - new Date(startOf(b))).forEach(j => {
    let k = ends.findIndex(e => e <= new Date(startOf(j)).getTime()); if (k < 0) k = ends.length; ends[k] = new Date(endOf(j)).getTime(); j._lane = k; }); return Math.max(1, ends.length); };
  const blk = j => {
    const s = startOf(j);
    const e = endOf(j);
    const w = Math.max(1.6, jpos(e) - jpos(s));
    const cls = ["g-job", j.status, j.kind === "emergency" ? "em" : "", (j.sla === "breach" || j.sla === "risk") && !["cancelled", "done"].includes(j.status) ? "late" : "", jsel === j.id ? "sel" : ""].join(" ");
    const win = j.window_start && j.window_end && j.kind !== "emergency" ? `<i class="g-win" style="left:${jpos(j.window_start)}%;width:${jpos(j.window_end) - jpos(j.window_start)}%"></i>` : "";
    return `${jsel === j.id ? win : ""}<button class="${cls}" data-j="${esc(j.id)}" style="top:${4 + j._lane * 28}px;left:${jpos(s)}%;width:${w}%;--ink:${esc(j.ink || "var(--warn)")}" data-code="${({ "定期点検": "点", "修理": "修", "設置": "設", "部品納品": "納", "洗浄": "洗" })[j.kind_ja] || ""}" title="${esc(`${hm(s)} ${j.site}・${j.kind_ja} ${j.title}（${STATUS[j.status]}${SLA[j.sla] ? "・" + SLA[j.sla] : ""}）`)}"><span>${esc(j.site)}</span></button>`;
  };
  if (!rows.size) $("gantt").innerHTML = `<p class="empty">車両を登録すると、担当者ごとの予定がここに表示されます。</p>`;
  else $("gantt").innerHTML = head + [...rows.entries()].map(([k, r]) => `<div class="g-row${k === "" ? " g-open" : ""}"><span class="g-van"><span class="van" style="background:${esc(r.ink)}"></span>${k === "" ? `${esc(r.name)}<small>${r.list.length}件</small>` : `${esc(r.driver || r.name)}<small>${r.driver ? esc(r.name) : ""}</small>`}</span><span class="g-track" style="height:${lanes(r.list) * 28 + 2}px">${hours.map(h => `<i class="g-h" style="left:${(h - JH0) / (JH1 - JH0) * 100}%"></i>`).join("")}${r.list.map(blk).join("")}${nowAt}</span></div>`).join("");
  tinyBlocks();
  // Phones: the chart is too narrow to tap short visits, so the same day is also a plain list, in time order.
  const all = [...rows.values()].flatMap(r => r.list).sort((a, b) => new Date(startOf(a)) - new Date(startOf(b)));
  $("jlist").innerHTML = all.map(j => `<button class="jl${jsel === j.id ? " sel" : ""}" data-j="${esc(j.id)}"><span class="t">${carried(j) ? md(localDay(new Date(j.window_start || j.created_at))) : hm(startOf(j))}</span><span><b>${esc(j.site)}</b><small>${esc(j.title || "")}${j.vehicle ? `・${esc(j.driver || j.vehicle)}` : ""}</small></span>${(() => { const late = (j.sla === "breach" || j.sla === "risk") && !["done", "cancelled"].includes(j.status); return `<span class="pill${j.status === "open" || late ? "" : j.status === "done" ? " ok" : " n"}">${j.status === "open" ? "未手配" : late ? SLA[j.sla] : STATUS[j.status] || ""}</span>`; })()}</button>`).join("") || `<p class="empty">この日の作業はありません。</p>`;
}
// A block narrower than its text shows the kind's one-letter code (点 修 設 納 洗); the name is in the tooltip.
function tinyBlocks() { document.querySelectorAll("#gantt .g-job").forEach(b => { b.classList.toggle("tiny", b.offsetWidth < 70); b.classList.toggle("dot", b.offsetWidth < 18); }); }
addEventListener("resize", tinyBlocks);
function jobMap(j) {
  if (!jmap) jmap = miniMap("jmap"); else jmap.resize();
  if (!jmap || !j) return;
  whenReady(jmap, () => {
    const vansF = near.map(n => ({ type: "Feature", properties: { ink: n.ink, n: n.vehicle }, geometry: { type: "Point", coordinates: [n.lon, n.lat] } }));
    put(jmap, "nv", fc(vansF), { type: "circle", paint: { "circle-radius": 7, "circle-color": ["get", "ink"], "circle-stroke-color": M.halo, "circle-stroke-width": 2 } });
    put(jmap, "nvl", fc(vansF), { type: "symbol", layout: { "text-field": ["get", "n"], "text-font": ["Noto Sans Bold"], "text-size": 12, "text-offset": [0, 1.2], "text-anchor": "top" }, paint: { "text-color": M.label, "text-halo-color": M.halo, "text-halo-width": 1.6 } });
    put(jmap, "site", fc([{ type: "Feature", properties: {}, geometry: { type: "Point", coordinates: [j.lon, j.lat] } }]),
      { type: "circle", paint: { "circle-radius": 9, "circle-color": M.depot, "circle-stroke-color": M.halo, "circle-stroke-width": 3 } });
    const pts = [[j.lon, j.lat], ...near.slice(0, 4).map(n => [n.lon, n.lat])];
    if (pts.length > 1) fitTo(jmap, pts, 50); else jmap.jumpTo({ center: [j.lon, j.lat], zoom: 14.5 });
  });
}
// A date in front of a time when it is not the day on screen, and visits left over from an earlier day.
const dayPre = t => t && localDay(new Date(t)) !== day ? `${md(localDay(new Date(t)))} ` : "";
const carried = j => day === localDay() && !j.arrived_at && ["open", "assigned"].includes(j.status) && localDay(new Date(j.window_start || j.created_at)) < day;
// Did the driver see it? Today's changes go to the phone; later days appear in the app that morning.
const seenText = (x, j) => x?.seen_at ? `${hm(x.seen_at)} 本人が確認` : x ? `<span class="wa">未確認</span>（${hm(x.sent_at)} 送信）` : day > localDay() ? "当日、アプリに表示されます" : "アプリに表示（通知なし）";
async function showJob(id) {
  jsel = id; gantt();
  const j = jobs.find(x => x.id === id); if (!j) return;
  near = [];
  const canAssign = ["open", "assigned"].includes(j.status) && day >= localDay(), later = day > localDay();
  const t = (a, b) => a ? `<dt>${a}</dt><dd>${b}</dd>` : "";
  const box = $("jdetail");
  const render = () => {
    box.innerHTML = `<div class="ch"><h2>${esc(j.kind_ja)}<span class="pill ${j.status}">${STATUS[j.status]}</span>${SLA[j.sla] && !["done", "parts"].includes(j.status) ? `<span class="pill late">${SLA[j.sla]}</span>` : ""}</h2><span class="row">${["open", "assigned", "on_site"].includes(j.status) && day === localDay() ? `<button class="btn ghost sm" data-share title="お客様がログインなしで開ける、到着予定のページのリンクをコピーします">到着予定を送る</button>` : ""}${["open", "assigned"].includes(j.status) ? `<button class="btn ghost sm" data-jedit>変更</button><button class="btn ghost sm" data-cancel>作業を取り消す</button>` : ""}<a class="btn ghost sm" href="#sites" data-site="${esc(j.location_id)}">詳細</a></span></div>
      <p class="jt"><b>${esc(j.site)}</b>　${esc(j.title)}</p>
      <dl class="jd">${t("住所", esc(j.address || "—"))}${t("機器", esc(j.model || j.equipment || "—"))}
        ${t(j.kind === "emergency" ? "受付" : "訪問枠", j.kind === "emergency" ? `${dayPre(j.created_at)}${hm(j.created_at)}　4時間以内（${hm(j.due_at)}まで）` : j.window_start ? `${dayPre(j.window_start)}${hm(j.window_start)}–${hm(j.window_end)}` : `${dayPre(j.window_end || j.due_at)}${hm(j.window_end || j.due_at)}まで`)}${carried(j) ? t("持ち越し", `${md(localDay(new Date(j.window_start || j.created_at)))}の作業がまだ終わっていません`) : ""}
        ${t("担当", j.vehicle ? `<span class="van" style="background:${esc(j.ink)}"></span>${esc(j.vehicle)}　${esc(j.driver || "")}` : `<span class="wa">未手配</span>`)}
        ${j.status === "assigned" && j.driver ? `<dt>連絡</dt><dd id="jseen" class="mut">…</dd>` : ""}
        ${j.arrived_at ? t("到着", `${hm(j.arrived_at)}${j.kind === "emergency" ? `（受付から${dur(mins(j.created_at, j.arrived_at))}）` : ""}${j.finished_at ? `　完了 ${hm(j.finished_at)}・作業 ${dur(mins(j.arrived_at, j.finished_at))}` : ""}`) : ""}
        ${j.result_note ? t("報告", esc(j.result_note)) : ""}${j.parts ? t("部品", esc(j.parts)) : ""}
        ${j.access_note ? t("現場メモ", esc(j.access_note)) : ""}</dl>
      <div id="jlast"></div><div id="jrep"></div>
      ${canAssign ? `<h3 class="railh">${later ? "この日の車両" : "近い車両"}</h3><div id="near" class="near"><p class="mut">検索中…</p></div>` : ""}`;
  };
  render(); jobMap(j);
  if (["on_site", "done", "parts"].includes(j.status)) jobReport(j); else jobLast(j);
  if ($("jseen")) api.jobSeen(id).then(x => { if (jsel === id && $("jseen")) $("jseen").innerHTML = seenText(x, j); }).catch(() => { if (jsel === id && $("jseen")) $("jseen").textContent = "確認できませんでした"; });
  if (!canAssign) return;
  if (later) { laterVans(j); return; }
  try { near = (await api.nearby(j.id)).sort((a, b) => (a.km == null) - (b.km == null)); } catch (err) { $("near").innerHTML = `<p class="mut">検索できませんでした：${esc(err.message)}</p>`; return; }
  if (jsel !== id) return;
  // A plain table, person first: who, what they are doing now, how long until they could be there, what is left today.
  // Sorted by arrival, so the first row is the quickest; no badge needed to say so.
  $("near").innerHTML = near.length ? `<table class="neart stack"><thead><tr><th>担当者</th><th>現在の状況</th><th class="num">到着まで</th><th class="num">本日残り</th><th></th></tr></thead><tbody>${near.slice(0, 5).map((n, i) => `<tr>
      <td><b>${esc(n.driver || "—")}</b><small><span class="van" style="background:${esc(n.ink)}"></span>${esc(n.vehicle)}</small></td>
      <td>${n.state === "作業中" ? `作業中（${hm(n.free_at)}終了予定）<small>${esc(n.busy_site)}</small>` : n.state === "営業所" ? "営業所で待機" : "移動中"}</td>
      <td class="num">${n.km == null ? `<span class="mut">位置情報なし</span>` : `<b>${n.eta_min}分</b><small>${n.km} km</small>`}</td>
      <td class="num">${n.left_today ? `${n.left_today}件<small>${n.next_at ? `次 ${hm(n.next_at)}` : ""}</small>` : `<span class="mut">なし</span>`}</td>
      <td class="act">${j.vehicle_id === n.vehicle_id ? `<span class="mut">担当中</span>` : `<button class="btn${i === 0 ? "" : " ghost"} sm" data-a="${esc(n.vehicle_id)}">手配する</button>`}</td></tr>`).join("")}</tbody></table>`
    : `<p class="mut">本日稼働中の車両はありません。</p>`;
  if (near.length) labelCells($("near").querySelector("table"));
  jobMap(j);
}
// A coming day: nobody is on the road yet, so what matters is how full each van's day is and whether it is nearby anyway.
async function laterVans(j) {
  let vs; try { vs = await api.vansForJob(j.id); } catch (err) { if (jsel === j.id) $("near").innerHTML = `<p class="mut">読み込めませんでした：${esc(err.message)}</p>`; return; }
  if (jsel !== j.id || !$("near")) return;
  const row = (v, i) => `<tr><td><b>${esc(v.driver || "—")}</b><small><span class="van" style="background:${esc(v.ink)}"></span>${esc(v.vehicle)}</small></td>
      <td>${v.n ? `${v.n}件${v.first ? `<small>${hm(v.first)}–${hm(v.last)}</small>` : ""}` : `<span class="mut">予定なし</span>`}</td>
      <td class="num">${v.km == null ? `<span class="mut">—</span>` : `${v.km} km`}</td>
      <td>${v.off ? `<span class="wa">休みの日</span>` : v.clash ? `<span class="wa">時間が足りない</span><small>${esc(v.clash)}</small>` : ""}</td>
      <td class="act">${j.vehicle_id === v.vehicle_id ? `<span class="mut">担当中</span>` : `<button class="btn${i === 0 && !v.clash && !v.off && !j.vehicle_id ? "" : " ghost"} sm" data-a="${esc(v.vehicle_id)}">手配する</button>`}</td></tr>`;
  const draw = all => { $("near").innerHTML = vs.length ? `<table class="neart stack"><thead><tr><th>担当者</th><th>この日の予定</th><th class="num">近い訪問先まで</th><th>注意</th><th></th></tr></thead><tbody>${(all ? vs : vs.slice(0, 6)).map(row).join("")}</tbody></table>${!all && vs.length > 6 ? `<button class="link" type="button" data-allvans>ほかの車両も見る（${vs.length - 6}台）</button>` : ""}` : `<p class="mut">使える車両がありません。</p>`;
    if (vs.length) labelCells($("near").querySelector("table")); $("near").querySelector("[data-allvans]")?.addEventListener("click", () => draw(true)); };
  draw(false);
}
// 前回の作業: before sending someone, what was done to this kind of machine here the last two times.
async function jobLast(j) {
  if (!j.equipment) return;
  const s = await api.site(j.location_id).catch(() => null); if (!s || jsel !== j.id) return;
  const past = s.visits.filter(v => v.id !== j.id && v.equipment === j.equipment && ["done", "parts"].includes(v.status)).slice(0, 2);
  $("jlast").innerHTML = `<h3 class="railh">この現場の${esc(j.equipment)}の前回の作業</h3>` + (past.length ? `<ol class="visits">${past.map(v => `<li><span class="when">${v.at ? md(localDay(new Date(v.at))) : "—"}</span><div><b>${esc(v.kind_ja)}　${esc(v.title)}</b>${v.status === "parts" ? ` <span class="pill">部品待ち</span>` : ""}<p>${[v.driver, v.note, v.parts && `部品：${v.parts}`].filter(Boolean).map(esc).join("・")}</p></div></li>`).join("")}</ol>` : `<p class="mut cap">記録はありません。</p>`);
}
// 作業報告: the technician's before/after photos, the customer's signature and the PDF, straight from the van.
// The office no longer waits for paper (「報告書のために事務所へ戻らなくていい」).
async function jobReport(j) {
  let r;
  try { r = await api.jobReport(j.id); } catch { return; }
  if (jsel !== j.id || !r) return;
  const ph = r.photos || [];
  if (!ph.length && !r.signature_path && !r.report_path && !r.rating) return;
  const urls = !demo ? await api.signed([...ph.map(p => p.path), r.signature_path, r.report_path].filter(Boolean)) : {};
  const tile = (p, label) => urls[p.path] ? `<a href="${esc(urls[p.path])}" target="_blank" rel="noopener"><img src="${esc(urls[p.path])}" alt="${label}" loading="lazy"></a>` : `<span class="ph">${label}</span>`;
  const group = (when, label) => { const g = ph.filter(p => p.when === when); return g.length ? `<div><small>${label} ${g.length}枚</small><div class="phs">${g.map(p => tile(p, label)).join("")}</div></div>` : ""; };
  $("jrep").innerHTML = `<h3 class="railh">作業報告</h3><div class="jrep">${group("before", "作業前")}${group("after", "作業後")}
    ${r.rating ? `<div><small>お客様の評価</small><b class="${r.rating === 1 ? "wa" : ""}">${["", "不満", "ふつう", "満足"][r.rating]}</b></div>` : ""}
    ${r.signature_path ? `<div><small>確認のサイン${r.signed_by ? `・${esc(r.signed_by)}様` : ""}</small><div class="phs">${urls[r.signature_path] ? `<img class="sig" src="${esc(urls[r.signature_path])}" alt="サイン">` : `<span class="ph sig">サイン</span>`}</div></div>` : ""}</div>
    ${r.report_path ? `<p>${urls[r.report_path] ? `<a class="btn ghost sm" href="${esc(urls[r.report_path])}" target="_blank" rel="noopener">作業報告書（PDF）を開く</a>` : `<span class="btn ghost sm" aria-disabled="true">作業報告書（PDF）</span>`}</p>` : ""}`;
}
$("gantt").addEventListener("click", e => { const b = e.target.closest("[data-j]"); if (b) showJob(b.dataset.j); });
$("jlist").addEventListener("click", e => { const b = e.target.closest("[data-j]"); if (b) { showJob(b.dataset.j); $("jdetail").scrollIntoView({ block: "start" }); } });
$("jdetail").addEventListener("click", async e => {
  const s = e.target.closest("[data-site]"); if (s) { siteSel = s.dataset.site; return; }
  // 到着予定リンク: one link per job; the customer sees status and a rough time, never the map.
  if (e.target.closest("[data-jedit]")) { openJobEdit(jobs.find(x => x.id === jsel)); return; }
  if (e.target.closest("[data-cancel]")) {
    const j = jobs.find(x => x.id === jsel); if (!j || !confirm(`${j.site}の作業を取り消しますか？元に戻せません。`)) return;
    try { await api.cancelJob(j.id); jsel = null; await loadJobs(); $("jfinding").innerHTML = `<b class="okb">${esc(j.site)}の作業を取り消しました。</b>`; } catch (err) { alertErr(err); }
    return;
  }
  if (e.target.closest("[data-share]")) {
    try { const tok = await api.shareJob(jsel), url = new URL(tok === "demo" ? "eta.html?demo" : `eta.html#${tok}`, location.href).href;
      await navigator.clipboard.writeText(url).catch(() => {});
      $("jfinding").innerHTML = `<b class="okb">到着予定のリンクをコピーしました。</b>　メールやSMSでお客様に送ってください。<a href="${esc(url)}" target="_blank" rel="noopener">開いて確認</a>`; }
    catch (err) { alertErr(err); }
    return;
  }
  const a = e.target.closest("button[data-a]"); if (!a) return;
  a.disabled = true; a.textContent = "手配中…";
  try { const r = await api.assign(jsel, a.dataset.a); const id = jsel; await loadJobs(); showJob(id);
        $("jfinding").innerHTML = `<b class="okb">${esc(r.vehicle)}に手配しました。</b>　${r.driver ? (day === localDay() ? `${esc(r.driver)}さんのアプリに連絡しました。` : `当日、${esc(r.driver)}さんのアプリに表示されます。`) : "担当者が決まっていません。この車両で点呼した人のアプリに表示されます。"}`; }
  catch (err) { a.disabled = false; a.textContent = "手配する"; alertErr(err); }
});
// 作業を変更: the customer calls to move a visit. Same visit, same van; the driver hears if it is today.
let jedit = null;
const jstTime = t => t ? new Date(t).toLocaleTimeString("en-GB", { timeZone: TZ, hour: "2-digit", minute: "2-digit" }) : "";
async function openJobEdit(j) {
  if (!j) return;
  jedit = j; $("jeform").reset(); $("jeerr").textContent = "";
  $("jesite").textContent = `${j.site}・${j.kind_ja}`; $("jetext").value = j.title || "";
  const em = j.kind === "emergency"; $("jewhen").hidden = em;
  for (const x of ["jeday", "jefrom", "jeto"]) { $(x).required = !em; $(x).disabled = em; }
  $("jeday").min = em ? "" : localDay(); $("jeday").value = localDay(new Date(j.window_start || j.due_at || Date.now()));
  if ($("jeday").value < localDay()) $("jeday").min = $("jeday").value;
  $("jefrom").value = jstTime(j.window_start) || "09:00"; $("jeto").value = jstTime(j.window_end) || "17:00";
  jedit = { ...j, was: [$("jeday").value, $("jefrom").value, $("jeto").value].join() }; j = jedit;
  $("jenote").textContent = em ? "緊急修理の期限（受付から4時間）は変わりません。" : j.vehicle ? `担当は${j.vehicle}のままです。当日の変更は${j.driver ? `${j.driver}さん` : "担当者"}のアプリに連絡します。` : "";
  $("jeeq").innerHTML = `<option value="">—</option>`; $("jeeq").disabled = true;
  $("jedlg").showModal();
  try {
    const d = await api.site(j.location_id); if (jedit !== j) return;
    $("jeeq").innerHTML += (d?.equipment || []).map(e => `<option value="${esc(e.id)}">${esc(e.model || e.kind)}</option>`).join("");
    const cur = (d?.equipment || []).find(e => e.kind === j.equipment && (e.model || null) === (j.model || null));
    $("jeeq").value = cur?.id || ""; $("jeeq").disabled = false;
  } catch { if (jedit === j) $("jeerr").textContent = "機器を読み込めませんでした。閉じてもう一度開いてください。"; }
}
$("jeform").addEventListener("submit", async e => {
  e.preventDefault(); const j = jedit, b = e.submitter; if (!j) return;
  if ($("jeeq").disabled) { $("jeerr").textContent = "機器を読み込んでいます。少し待ってから保存してください。"; return; }
  const em = j.kind === "emergency", at = t => new Date(`${$("jeday").value}T${t}:00+09:00`).toISOString();
  // Times left as they were are not sent: a visit with only a deadline must not get a made-up slot.
  const keep = em || [$("jeday").value, $("jefrom").value, $("jeto").value].join() === j.was;
  if (!keep && $("jeto").value <= $("jefrom").value) { $("jeerr").textContent = "終了は開始より後にしてください。"; return; }
  if (b) b.disabled = true; $("jeerr").textContent = "";
  try {
    const r = await api.updateJob({ p_job: j.id, p_title: $("jetext").value.trim(), p_window_start: keep ? null : at($("jefrom").value), p_window_end: keep ? null : at($("jeto").value), p_equipment: $("jeeq").value || null });
    $("jedlg").close(); day = r.day || day; jsel = j.id; await loadJobs();
    $("jfinding").innerHTML = r.clash?.length ? `<b class="wa">変更しました。同じ車両の${r.clash.map(c => `${esc(c.site)}（${hm(c.start)}）`).join("、")}と時間が重なっています。</b>` : `<b class="okb">${esc(j.site)}の作業を変更しました。</b>`;
  } catch (err) { $("jeerr").textContent = err.message; }
  if (b) b.disabled = false;
});
const jdayLabel = () => { $("jdaytext").textContent = new Date(day + "T12:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, month: "long", day: "numeric", weekday: "short" }); $("jtitle").textContent = day === localDay() ? "今日の作業と手配" : `${md(day)}の作業`; };
$("jprev").addEventListener("click", () => { day = addDays(day, -1); jsel = null; loadJobs(); });
$("jnext").addEventListener("click", () => { day = addDays(day, 1); jsel = null; loadJobs(); });
// まとめて手配: the proposal for every visit without a van that day; nothing changes until it is accepted.
let adDay = null, adPlan = null;
async function adDraw() {
  const r = await api.assignDay(adDay, false), by = new Map(), names = l => l.map(v => `${esc(v.site)}${v.start ? `（${hm(v.start)}）` : ""}`).join("、");
  for (const v of r.assigned) { if (!by.has(v.vehicle)) by.set(v.vehicle, []); by.get(v.vehicle).push(v); }
  for (const l of by.values()) l.sort((a, b) => (a.start || "") < (b.start || "") ? -1 : 1);
  const full = r.left.filter(v => v.why !== "nobody"), nobody = r.left.filter(v => v.why === "nobody");
  adPlan = r.assigned.map(v => ({ id: v.id, vehicle_id: v.vehicle_id, start: v.start })); $("adgo").hidden = !r.assigned.length;
  $("adbody").innerHTML = `<p><b>${md(r.day)}・${r.assigned.length}件</b>　移動と作業の時間を見込んで間に合う車両のうち、訪問先が近い車両を選んでいます。</p>
    ${r.holiday ? `<p class="wa">この日は会社の休日に登録されています。</p>` : ""}
    ${by.size ? `<div class="scroll"><table class="pl"><thead><tr><th>担当者</th><th>訪問</th></tr></thead><tbody>${[...by].map(([van, l]) => `<tr><td><b>${esc(l[0].driver || "—")}</b><small><span class="van" style="background:${esc(l[0].ink)}"></span>${esc(van)}</small></td><td>${l.map(v => `<div>${v.start ? hm(v.start) + (v.end ? `–${hm(v.end)}` : "") : "時刻なし"}　${esc(v.site)}<span class="mut">・${esc(v.title || "")}</span></div>`).join("")}</td></tr>`).join("")}</tbody></table></div>` : ""}
    ${full.length ? `<p class="wa">どの車両も時間が足りないため、${full.length}件は手配できません：${names(full)}</p>` : ""}
    ${nobody.length ? `<p class="wa">この日に動ける担当者がいないため、${nobody.length}件は手配できません：${names(nobody)}</p>` : ""}
    <p class="mut cap">休みの車両と、まだ誰も乗っていない車両は含みません。手配したあとも、「作業」で1件ずつ変更できます。</p>`;
}
$("adb").addEventListener("click", async e => {
  const b = e.currentTarget; b.disabled = true; adDay = day; $("aderr").textContent = "";
  try { await adDraw(); $("addlg").showModal(); } catch (err) { alertErr(err); }
  b.disabled = false;
});
$("adgo").addEventListener("click", async e => {
  const b = e.currentTarget; b.disabled = true; $("aderr").textContent = "";
  try { const r = await api.assignDay(adDay, true, adPlan); $("addlg").close(); if (day === adDay) { jsel = null; await loadJobs(); }
        $("jfinding").innerHTML = `<b class="okb">${md(r.day)}の${r.assigned.length}件を手配しました。</b>${r.left.length ? `　未手配が${r.left.length}件残っています。` : ""}`; }
  catch (err) { if (err.code === "KF002") await adDraw().catch(() => {}); $("aderr").textContent = err.message; }
  b.disabled = false;
});
// The week at a glance: today and the next six days (or the week around a day further off), with the visits still without a van.
async function jobWeek() {
  const from = day >= localDay() && day <= addDays(localDay(), 6) ? localDay() : addDays(day, -3);
  let ds; try { ds = await api.jobDays(from); } catch { $("jweek").hidden = true; return; }
  $("jweek").hidden = !ds.length;
  $("jweek").innerHTML = ds.map(d => { const x = new Date(d.day + "T12:00:00+09:00"), l = d.day === localDay() ? "今日" : x.toLocaleDateString("ja-JP", { timeZone: TZ, month: "numeric", day: "numeric", weekday: "short" });
    return `<button type="button" data-day="${esc(d.day)}"${d.day === day ? ' aria-current="date"' : ""}><span>${l}</span><b>${d.n}件</b><small class="${d.open ? "wa" : "mut"}">${d.open ? `未手配 ${d.open}` : d.n ? "手配済み" : "　"}</small></button>`; }).join("");
}
$("jweek").addEventListener("click", e => { const b = e.target.closest("[data-day]"); if (b) { day = b.dataset.day; jsel = null; loadJobs(); } });
async function loadJobs() {
  jdayLabel(); jobWeek();
  [jobs, board] = await Promise.all([api.dayJobs(day), api.board()]);
  jobKpis(); gantt();
  const un = day > localDay() ? jobs.filter(j => j.status === "open").length : 0;
  $("adb").hidden = un < 2; $("adb").textContent = `未手配${un}件をまとめて手配`;
  const first = jsel && jobs.find(j => j.id === jsel) ? jsel : (jobs.find(j => j.status === "open" && j.kind === "emergency") || jobs.find(j => j.status === "open") || jobs.find(urgent))?.id;
  if (first) showJob(first); else { $("jdetail").innerHTML = `<p class="empty">予定をクリックすると、詳細と手配がここに表示されます。</p>`; jobMap(null); }
}
// New job: a call comes in, pick the site, say what is wrong, then go straight to the nearest vans.
let siteList = [], siteSel = null;
$("jnew").addEventListener("click", async () => {
  if (!siteList.length) siteList = await api.sites();
  jobSites(); $("jerr").textContent = ""; $("jform").reset(); $("jeq").innerHTML = `<option value="">—</option>`; $("jwinl").hidden = true; $("jobdlg").showModal();
});
// Two branches can share a name; those show their address in the name, so the right one is picked.
let jobSite = new Map();
function jobSites() {
  const n = new Map(); siteList.forEach(s => n.set(s.name, (n.get(s.name) || 0) + 1));
  jobSite = new Map(siteList.map(s => [n.get(s.name) > 1 ? `${s.name}（${s.address || s.code || s.id.slice(0, 4)}）` : s.name, s]));
  $("jsites").innerHTML = [...jobSite].map(([k, s]) => `<option value="${esc(k)}">${esc(s.address || "")}</option>`).join("");
}
$("jnewsite").addEventListener("click", () => siteForm(null, { name: jobSite.has($("jsite").value) ? "" : $("jsite").value.trim() }, s => {
  jobSites(); $("jsite").value = [...jobSite].find(([, x]) => x.id === s.id)?.[0] || ""; $("jsite").dispatchEvent(new Event("change")); $("jerr").textContent = ""; $("jdesc").focus();
}));
$("jsite").addEventListener("change", async () => {
  const s = jobSite.get($("jsite").value); if (!s) { $("jeq").innerHTML = `<option value="">—</option>`; return; }
  const d = await api.site(s.id).catch(() => null);
  $("jeq").innerHTML = `<option value="">—</option>` + (d?.equipment || []).map(e => `<option value="${esc(e.id)}">${esc(e.model || e.kind)}</option>`).join("");
});
$("jprio").addEventListener("change", e => { $("jwinl").hidden = e.target.value !== "scheduled"; $("jwin").required = e.target.value === "scheduled"; });
$("jkind").addEventListener("change", e => { $("jprio").value = e.target.value === "emergency" ? "emergency" : e.target.value === "repair" ? "next_day" : "scheduled"; $("jprio").dispatchEvent(new Event("change")); });
$("jcancel").addEventListener("click", () => $("jobdlg").close());
$("jform").addEventListener("submit", async e => {
  e.preventDefault();
  const s = jobSite.get($("jsite").value); if (!s) { $("jerr").textContent = "一覧から現場を選択してください。はじめてのお客様は、先に登録してください。"; return; }
  const prio = $("jprio").value, ws = prio === "scheduled" ? new Date($("jwin").value + ":00+09:00") : null;
  $("jgo").disabled = true; $("jerr").textContent = "";
  try {
    const id = await api.createJob({ p_location: s.id, p_kind: $("jkind").value, p_title: $("jdesc").value.trim(), p_priority: prio,
      p_window_start: ws?.toISOString() ?? null, p_window_end: ws ? new Date(ws.getTime() + 2 * 36e5).toISOString() : null, p_equipment: $("jeq").value || null });
    $("jobdlg").close(); day = ws ? localDay(ws) : localDay(); jsel = id; await loadJobs();
  } catch (err) { $("jerr").textContent = err.message; }
  $("jgo").disabled = false;
});

// ---------- customers (顧客) ----------
let shown = 50;
const eqText = new Map();   // location id -> its machines' names, models and serials, folded for search
// Full-width letters and digits, case, spaces and dashes don't matter: 「ａ－３１８６０」 finds A31860.
const fold = x => String(x ?? "").normalize("NFKC").toLowerCase().replace(/[\s\-‐‑–—−ー]/g, "");
async function loadSites() {
  siteList = await api.sites();
  const draw = () => {
    const q = $("sq").value.trim();
    // Sites that keep breaking come first: they need a look (and maybe a new machine)
    const nq = fold(q), rows = siteList.filter(s => !nq || [s.name, s.address, s.customer, s.kind, s.code].some(x => fold(x).includes(nq)) || (eqText.get(s.id) || "").includes(nq))
      .sort((a, b) => (b.repairs_90d >= 3) - (a.repairs_90d >= 3) || b.repairs_90d - a.repairs_90d || a.name.localeCompare(b.name, "ja"));
    $("scount").textContent = `${rows.length}件`;
    $("smore").hidden = rows.length <= shown; $("smore").textContent = `さらに表示（残り${rows.length - shown}件）`;
    $("stable").tBodies[0].innerHTML = rows.slice(0, shown).map(s => `<tr class="click${siteSel === s.id ? " sel" : ""}" data-s="${esc(s.id)}"><td data-l="現場"><b>${esc(s.name)}</b><small class="mut"> ${esc(s.address || "")}</small></td><td data-l="種類">${esc(s.kind || "")}</td><td class="num" data-l="訪問">${s.visits}</td><td data-l="前回">${s.last ? md(localDay(new Date(s.last))) : "—"}</td><td data-l="次回点検"${s.next && daysTo(localDay(new Date(s.next))) < 0 ? ' class="wa"' : ""}>${s.next ? md(localDay(new Date(s.next))) + (s.next_booked ? "・予約済" : daysTo(localDay(new Date(s.next))) < 0 ? "・期限切れ" : "") : "—"}</td><td class="num${s.repairs_90d >= 3 ? " wa" : ""}" data-l="修理">${s.repairs_90d}</td></tr>`).join("") || `<tr><td colspan="6"><p class="empty">${siteList.length ? "見つかりません。" : "まだ顧客がありません。「顧客を追加」で1件ずつ、または「CSVから取り込む」でまとめて登録できます。"}</p></td></tr>`;
  };
  $("smore").onclick = () => { shown += 50; draw(); };
  $("sq").oninput = () => { shown = 50; draw(); }; draw();
  // Machines are searched too (型式・製造番号), read once; until they arrive the list still searches by name and address.
  if (!eqText.size) api.equipment().then(es => { for (const e of es) eqText.set(e.location_id, `${eqText.get(e.location_id) || ""} ${fold(e.kind)} ${fold(e.model)} ${fold(e.serial)}`); if ($("sq").value.trim()) draw(); }).catch(() => {});
  const dueN = plDue().length; $("planb").textContent = dueN ? `点検の予定を組む（${dueN}件）` : "点検の予定を組む"; $("planb").disabled = !dueN;
  const heavy = siteList.filter(s => s.repairs_90d >= 3).length;
  $("sfinding").innerHTML = `${siteList.length}か所の現場。${heavy ? `<b>90日で修理3回以上: ${heavy}か所</b>` : ""}`;
  if (siteSel) showSite(siteSel);
}
async function showSite(id) {
  siteSel = id; document.querySelectorAll("#stable tr[data-s]").forEach(r => r.classList.toggle("sel", r.dataset.s === id));
  const s = await api.site(id); if (!s || siteSel !== id) return;
  siteNow = s;
  const old = e => e.installed_on && (new Date().getFullYear() - +e.installed_on.slice(0, 4)) >= 10;
  $("sdetail").innerHTML = `<div class="ch"><h2>${esc(s.name)}</h2><span class="row"><span class="mut">${esc(s.code || "")}</span><button class="btn ghost sm nop" type="button" data-sedit>編集</button><button class="btn ghost sm" data-print title="機器台帳と訪問の履歴を、お客様に渡せる1枚にして印刷します">印刷</button></span></div>
    <p class="ponly">${esc($("office").textContent)}　${new Date().toLocaleDateString("ja-JP", { timeZone: TZ, year: "numeric", month: "long", day: "numeric" })}現在</p>
    <dl class="jd"><dt>住所</dt><dd>${esc(s.address || "—")}</dd><dt>電話</dt><dd>${esc(s.phone || "—")}</dd><dt>営業時間</dt><dd>${esc(s.open_hours || "—")}</dd>${s.access_note ? `<dt class="nop">現場メモ</dt><dd class="nop">${esc(s.access_note)}</dd>` : ""}</dl>
    <h3 class="railh rowh">機器台帳<button class="btn ghost sm nop" type="button" data-eqedit="">機器を追加</button></h3>
    <table class="eq"><thead><tr><th>機器</th><th>設置</th><th>前回</th><th class="num">修理</th></tr></thead><tbody>${s.equipment.map(e => `<tr><td><button class="link" data-eq="${esc(e.id)}" aria-expanded="false">${esc(e.model || e.kind)}</button>${old(e) && e.repairs_90d >= 2 ? ` <span class="pill late">入れ替え提案</span>` : ""}<small class="mut" style="display:block">製造番号 ${esc(e.serial || "—")}</small></td><td class="${old(e) ? "wa" : ""}">${e.installed_on ? e.installed_on.slice(0, 7).replace("-", "年") + "月" : "—"}</td><td>${e.last ? md(localDay(new Date(e.last))) : "—"}</td><td class="num${e.repairs_90d >= 2 ? " wa" : ""}">${e.repairs_90d}</td></tr>`).join("") || `<tr><td colspan="4"><p class="mut">機器はまだ登録されていません。</p></td></tr>`}</tbody></table>
    <h3 class="railh">訪問の履歴　<small class="mut nop">GPSの到着・出発から自動記録</small></h3>
    <ol class="visits">${s.visits.map(v => `<li><span class="when">${v.at ? when(v.at) : "—"}</span><div><b>${esc(v.kind_ja)}　${esc(v.title)}</b>${v.status === "parts" ? ` <span class="pill">部品待ち</span>` : v.status === "assigned" || v.status === "open" ? ` <span class="pill n">予定</span>` : ""}${v.on_time === false ? ` <span class="pill late nop">枠の後</span>` : ""}
      <p>${v.vehicle ? `<span class="van" style="background:${esc(v.ink)}"></span>${esc(v.vehicle)} <span class="nop">${esc(v.driver || "")}</span><span class="pin2">${esc((v.driver || "").split(/[ 　]/)[0])}</span>` : ""}${v.minutes ? `・作業 ${dur(v.minutes)}` : ""}${v.equipment ? `・${esc(v.equipment)}` : ""}${v.note ? `<span class="nop"><br>${esc(v.note)}</span>` : ""}</p></div></li>`).join("") || `<li><p class="mut">訪問履歴はありません。</p></li>`}</ol>`;
}
// 点検の予定を組む: sites whose inspection is due within 30 days and not booked. Pick up to 15, see the order, book the day.
const plDue = () => siteList.filter(s => s.next && !s.next_booked && Date.parse(s.next) < Date.now() + 30 * 864e5).sort((a, b) => a.next < b.next ? -1 : 1);
const PL_MAX = 15;
let plSel = new Set(), plPos = null, plReady = null;
function plDraw() {
  const nq = fold($("plq").value.trim()), all = plDue(), rows = all.filter(s => plSel.has(s.id) || !nq || [s.name, s.address, s.customer].some(x => fold(x).includes(nq)));
  rows.sort((a, b) => plSel.has(b.id) - plSel.has(a.id));   // chosen ones on top, so what 近くの現場 added can be seen
  $("pltable").tBodies[0].innerHTML = rows.slice(0, 200).map(s => { const od = Date.parse(s.next) < Date.now();
    return `<tr><td><input type="checkbox" id="pl-${esc(s.id)}" value="${esc(s.id)}"${plSel.has(s.id) ? " checked" : ""}></td><td><label for="pl-${esc(s.id)}"><b>${esc(s.name)}</b><small>${esc(s.address || "")}</small></label></td><td>${s.last ? md(localDay(new Date(s.last))) : "—"}</td><td>${od ? `<span class="wa">${md(localDay(new Date(s.next)))} 超過</span>` : md(localDay(new Date(s.next)))}</td></tr>`; }).join("") || `<tr><td colspan="4"><p class="empty">該当する現場はありません。</p></td></tr>`;
  $("plcount").textContent = `${plSel.size}件を選択（最大${PL_MAX}件）`;
  $("plnear").disabled = !plSel.size || plSel.size >= PL_MAX;
}
function plStep(show) {
  $("plhelp").hidden = show; $("plpick").hidden = show; $("plshow").hidden = !show; $("plback").hidden = !show; $("plgo").textContent = show ? "この予定で登録" : "順番と時間を見る";
  if (!show) plReady = null;
}
$("planb").addEventListener("click", async () => {
  plSel = new Set(); $("plform").reset(); $("plerr").textContent = ""; plStep(false);
  $("plhelp").textContent = "30日以内に点検の期限が来る現場と、期限を過ぎた現場です。予定が入っている現場は含みません。";
  $("plday").min = addDays(localDay(), 1); $("plday").max = addDays(localDay(), 366); $("plday").value = addDays(localDay(), 1); jdates();
  $("plvan").innerHTML = `<option value="">あとで決める</option>`; plDraw(); $("pldlg").showModal();
  const vs = await api.vehicles().catch(() => []);
  $("plvan").innerHTML += vs.filter(v => !v.retired_on && !v.locked_reason).map(v => `<option value="${esc(v.id)}">${esc(v.name)}</option>`).join("");
});
$("plq").addEventListener("input", plDraw);
$("pltable").addEventListener("change", e => {
  const c = e.target.closest("input[type=checkbox]"); if (!c) return;
  $("plerr").textContent = "";
  if (c.checked && plSel.size >= PL_MAX) { c.checked = false; $("plerr").textContent = `1日に組めるのは${PL_MAX}か所までです。`; return; }
  c.checked ? plSel.add(c.value) : plSel.delete(c.value);
  $("plcount").textContent = `${plSel.size}件を選択（最大${PL_MAX}件）`; $("plnear").disabled = !plSel.size || plSel.size >= PL_MAX;
});
// Fill the day up to six sites, always taking the due site nearest to one already chosen.
$("plnear").addEventListener("click", async e => {
  const b = e.currentTarget; b.disabled = true; $("plerr").textContent = "";
  try { plPos ||= new Map((await api.sitePos()).filter(l => l.position).map(l => [l.id, lonLat(l.position)])); }
  catch { $("plerr").textContent = "位置を読み込めませんでした。もう一度お試しください。"; b.disabled = false; return; }
  const far = (a, c) => { const p = plPos.get(a), q = plPos.get(c); return p && q ? Math.hypot((p[0] - q[0]) * Math.cos(p[1] * Math.PI / 180), p[1] - q[1]) * 111 : Infinity; };
  const want = Math.min(PL_MAX, Math.max(6, plSel.size + 1)); let added = 0;
  while (plSel.size < want) {
    let best = null, bd = 15;   // never more than 15 km away
    for (const s of plDue()) if (!plSel.has(s.id)) for (const c of plSel) { const d = far(s.id, c); if (d < bd) { bd = d; best = s.id; } }
    if (!best) break; plSel.add(best); added++;
  }
  if (!added) $("plerr").textContent = "15 km以内に、期限の近い現場はほかにありません。";
  plDraw();
});
$("plback").addEventListener("click", () => { $("plerr").textContent = ""; plStep(false); });
$("plform").addEventListener("submit", async e => {
  e.preventDefault(); const b = $("plgo"); $("plerr").textContent = "";
  if (!plReady && !plSel.size) { $("plerr").textContent = "現場を選択してください。"; return; }
  b.disabled = true;
  try {
    if (!plReady) {
      const a = { p_sites: [...plSel], p_day: $("plday").value, p_start: $("plfrom").value, p_vehicle: $("plvan").value || null }, r = await api.planInspections({ ...a, p_save: false });
      plStep(true); plReady = a;
      const late = r.visits.filter(v => v.late).length, km = r.visits.reduce((n, v) => n + (+v.km || 0), 0), van = $("plvan").selectedOptions[0];
      $("plshow").innerHTML = `<p><b>${new Date(r.day + "T12:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, month: "long", day: "numeric", weekday: "short" })}・${r.visits.length}件</b>　${a.p_vehicle ? esc(van.textContent) : "車両はあとで決める"}${km ? `・直線で約${Math.round(km)} km` : ""}</p>
        ${r.holiday ? `<p class="wa">この日は会社の休日に登録されています。</p>` : ""}${r.off ? `<p class="wa">この車両は、この曜日が休みに設定されています。</p>` : ""}${late ? `<p class="wa">${late}件が18時を過ぎます。現場を減らすか、開始時刻を早めてください。</p>` : ""}
        ${r.untimed ? `<p class="wa">この車両には、時刻の決まっていない作業がこの日に${r.untimed}件あります。</p>` : ""}
        <div class="scroll"><table class="pl"><thead><tr><th>到着の枠</th><th>現場</th><th>営業時間</th></tr></thead><tbody>${r.visits.map(v => `<tr><td>${v.late ? `<span class="wa">${hm(v.start)}–${hm(v.end)}</span>` : `${hm(v.start)}–${hm(v.end)}`}</td><td><b>${esc(v.site)}</b><small>${esc(v.address || "")}</small>${v.was ? `<small class="wa">未完了の${md(v.was)}の予定を移します${v.unassigned ? "。担当はいったん外れます" : ""}</small>` : ""}</td><td>${esc(v.open_hours || "—")}</td></tr>`).join("")}</tbody></table></div>
        <p class="mut cap">営業所を出て、近い現場から順に回る予定です。昼の時間は空けています。移動時間はおおよその距離で計算しています。登録後に「作業」で1件ずつ変更できます。お客様への連絡は別に必要です。</p>`;
    } else {
      const r = await api.planInspections({ ...plReady, p_save: true });
      $("pldlg").close(); await loadSites();
      $("sfinding").innerHTML = `<b class="okb">${md(r.day)}に点検を${r.visits.length}件登録しました。</b>　<a href="#jobs" data-planned="${esc(r.day)}">作業で見る</a>`;
    }
  } catch (err) { $("plerr").textContent = err.message; }
  b.disabled = false;
});
$("sfinding").addEventListener("click", e => { const a = e.target.closest("[data-planned]"); if (a) { day = a.dataset.planned; jsel = null; } });
$("stable").addEventListener("click", e => { const r = e.target.closest("tr[data-s]"); if (r) showSite(r.dataset.s); });
// 機器の履歴: what was done to this one machine, with the notes and parts, under its row.
$("sdetail").addEventListener("click", async e => {
  const b = e.target.closest("button[data-eq]"); if (!b) return;
  const tr = b.closest("tr"), open = tr.nextElementSibling?.classList.contains("eqh");
  if (open) { tr.nextElementSibling.remove(); b.setAttribute("aria-expanded", "false"); return; }
  b.setAttribute("aria-expanded", "true");
  const row = document.createElement("tr"); row.className = "eqh nop"; row.innerHTML = `<td colspan="4"><p class="mut">読み込んでいます…</p></td>`; tr.after(row);
  try {
    const h = await api.eqHistory(b.dataset.eq), js = h?.jobs || [];
    row.firstChild.innerHTML = `<p><button class="btn ghost sm" type="button" data-eqedit="${esc(b.dataset.eq)}">機器を編集</button></p>` + (js.length ? `<ol class="visits">${js.map(j => `<li><span class="when">${j.at ? new Date(j.at).toLocaleDateString("ja-JP", { timeZone: TZ, year: "numeric", month: "numeric", day: "numeric" }) : "—"}</span><div><b>${esc(j.kind_ja)}　${esc(j.title)}</b>${j.status === "parts" ? ` <span class="pill">部品待ち</span>` : ""}
      <p>${[j.driver, j.note, j.parts && `部品：${j.parts}`].filter(Boolean).map(esc).join("・")}</p></div></li>`).join("")}</ol>` : `<p class="mut">この機器の作業はまだありません。</p>`);
  } catch (err) { row.firstChild.innerHTML = `<p class="mut">読み込めませんでした：${esc(err.message)}</p>`; }
});
// 現場と機器の編集. A new address is looked up again, because arrivals are recorded from the map position.
let siteNow = null, eqNow = null;
const nz = id => $(id).value.trim() || null;
// The same form edits a customer (id) and adds one (no id); then = what to do with the new one.
let siteThen = null;
function siteForm(id, l, then = null) {
  const f = $("seform"); f.reset(); $("seerr").textContent = ""; delete f.dataset.miss; f.dataset.turn = +(f.dataset.turn || 0) + 1; siteThen = then;
  for (const [i, k] of [["sename", "name"], ["secode", "external_id"], ["sekind", "kind"], ["secust", "customer"], ["seaddr", "address"], ["sephone", "phone"], ["sehours", "open_hours"], ["senote", "access_note"], ["semonths", "inspect_months"]]) $(i).value = l[k] ?? "";
  if (!id) $("semonths").value = 3;
  $("setitle").textContent = id ? "現場を編集" : "顧客を追加"; $("sesave").textContent = id ? "保存" : "登録"; $("seaddr").required = !id;
  f.dataset.id = id || ""; f.dataset.addr = l.address || ""; $("sekinds").innerHTML = [...new Set(siteList.map(s => s.kind).filter(Boolean))].map(k => `<option value="${esc(k)}">`).join("");
  $("sedlg").showModal();
}
$("snew").addEventListener("click", () => siteForm(null, {}, s => {
  siteSel = s.id; showSite(s.id); $("sfinding").innerHTML = `<b class="okb">${esc(s.name)}を登録しました。</b>　続けて機器を追加できます。`;
}));
$("sdetail").addEventListener("click", async e => {
  if (e.target.closest("[data-sedit]")) {
    const id = siteNow.id; let l; try { l = await api.siteRow(id); } catch (err) { return alertErr(err); }
    if (siteSel !== id) return;
    siteForm(id, l); return;
  }
  const b = e.target.closest("[data-eqedit]"); if (!b) return;
  eqNow = siteNow.equipment.find(x => x.id === b.dataset.eqedit) || null;
  $("eqform").reset(); $("eqerr").textContent = ""; $("eqtitle").textContent = eqNow ? "機器を編集" : "機器を追加"; $("eqsave").textContent = eqNow ? "保存" : "追加"; $("eqform").dataset.site = siteNow.id;
  if (eqNow) { $("eqkind").value = eqNow.kind || ""; $("eqmodel").value = eqNow.model || ""; $("eqserial").value = eqNow.serial || ""; $("eqinst").value = eqNow.installed_on || ""; }
  jdates(); $("eqdlg").showModal();
});
$("seform").addEventListener("submit", async e => {
  e.preventDefault(); const f = e.target, b = $("sesave"), id = f.dataset.id, addr = nz("seaddr"), v = { name: nz("sename"), external_id: nz("secode"), kind: nz("sekind") || "その他", customer: nz("secust"), address: addr, phone: nz("sephone"), open_hours: nz("sehours"), access_note: nz("senote"), inspect_months: +$("semonths").value || 3 };
  if (!v.name) { $("sename").value = ""; $("sename").reportValidity(); return; }
  const same = siteList.find(s => s.id !== id && v.external_id && s.code === v.external_id);
  if (same) { $("seerr").textContent = `顧客コード ${v.external_id} は「${same.name}」で使われています。`; return; }
  if (!id && siteList.some(s => fold(s.name) === fold(v.name) && fold(s.address) === fold(addr))) { $("seerr").textContent = "同じ名前と住所の顧客が、もう登録されています。"; return; }
  b.disabled = true; $("seerr").textContent = "";
  const turn = f.dataset.turn, gone = () => !$("sedlg").open || f.dataset.turn !== turn;   // closed, or opened again for another site
  try {
    let note = "", at = null;
    if (addr && addr !== f.dataset.addr && !demo) {
      $("seerr").textContent = "住所から地図上の位置を調べています…";
      const g = await gsi(addr).catch(() => null);
      if (gone()) return;
      if (!g && !id) { $("seerr").textContent = "この住所の位置が見つかりませんでした。都道府県から番地までご確認ください。"; return; }
      // Not found: keep nothing half-changed. The manager fixes the address or saves it knowing the pin stays.
      if (!g && f.dataset.miss !== addr) { f.dataset.miss = addr; $("seerr").textContent = "この住所の位置が見つかりませんでした。住所を直すか、もう一度「保存」を押すと、地図上の位置は元のまま住所だけ保存します。"; return; }
      if (g) { at = g.at; v.position = `SRID=4326;POINT(${g.at[0]} ${g.at[1]})`; if (g.rough) note = "番地まで見つからなかったため、地図上の位置は町名までです。"; }
    }
    if (!id) {
      await api.addSite({ row: 1, name: v.name, code: v.external_id, kind: v.kind, customer: v.customer, address: addr, phone: v.phone, hours: v.open_hours, note: v.access_note, months: String(v.inspect_months), lat: at?.[1], lng: at?.[0] });
      const had = new Set(siteList.map(s => s.id)); $("sedlg").close(); $("sq").value = ""; await loadSites();
      const s = siteList.find(x => !had.has(x.id) && x.name === v.name); if (s) siteThen?.(s);
      if (note) $("sfinding").append("　" + note); return;
    }
    await api.saveSite(id, v); $("sedlg").close(); await loadSites();
    if (note) $("sfinding").textContent = `${v.name}を保存しました。${note}`;
  } catch (err) { $("seerr").textContent = "保存できませんでした：" + err.message; } finally { b.disabled = false; }
});
$("eqform").addEventListener("submit", async e => {
  e.preventDefault(); const b = e.submitter, v = { kind: nz("eqkind"), model: nz("eqmodel"), serial: nz("eqserial"), installed_on: $("eqinst").value || null };
  if (!v.kind) { $("eqkind").value = ""; $("eqkind").reportValidity(); return; }
  if (v.serial && siteNow.equipment.some(x => x.id !== eqNow?.id && x.serial === v.serial)) { $("eqerr").textContent = "同じ製造番号の機器が、この現場にもうあります。"; return; }
  b.disabled = true; $("eqerr").textContent = "";
  try { await api.saveEquipment(eqNow?.id, eqNow ? v : { ...v, location_id: e.target.dataset.site }); $("eqdlg").close(); eqText.clear(); await loadSites(); }
  catch (err) { $("eqerr").textContent = "保存できませんでした：" + err.message; } finally { b.disabled = false; }
});
// 現場の印刷: only this card goes on paper (機器台帳 + 訪問の履歴), for the customer's own file.
$("sdetail").addEventListener("click", e => { if (!e.target.closest("[data-print]")) return; document.body.classList.add("psite"); print(); });
addEventListener("afterprint", () => document.body.classList.remove("psite"));
// ---------- 指導記録, 勤務時間, データの書き出し ----------
// Every row of a table, 1,000 at a time (the server's limit per call), in id order so pages never overlap.
async function allRows(table, cols, filter = q => q) {
  const out = [];
  for (;;) {
    const { data, error } = await filter(sb.from(table).select(cols)).order("id").range(out.length, out.length + 999);
    if (error) throw error;
    if (!data.length) return out;   // an empty page is the end; a short one may only mean a lower server limit
    out.push(...data);
  }
}
const demoSites = async () => { const l = await api.sites(); return Promise.all(l.map(s => api.site(s.id))); };
Object.assign(api0, {
  async trainings() { const { data, error } = await sb.rpc("training_list", { p_from: null, p_to: null }); if (error) throw error; return data || []; },
  async addTraining(d, topic, note, who) { const { error } = await sb.rpc("add_training", { p_held: d, p_topic: topic, p_note: note || null, p_attendees: who }); if (error) throw error; },
  async hours(m) { const { data, error } = await sb.rpc("hours_month", { p_month: m + "-01" }); if (error) throw error; return data || []; },
  async eqHistory(id) { const { data, error } = await sb.rpc("equipment_history", { p_equipment: id, p_limit: 30 }); if (error) throw error; return data; },
  async equipment() { if (demo) return (await demoSites()).flatMap(s => s.equipment.map(e => ({ ...e, location_id: s.id }))); return allRows("equipment", "id, location_id, kind, model, serial, installed_on"); },
  async locations() {
    if (demo) return (await demoSites()).map(s => ({ ...s, external_id: s.code, position: { coordinates: [s.lon, s.lat] } }));
    return allRows("locations", "id, name, external_id, kind, customer, address, phone, open_hours, access_note, inspect_months, position", q => q.not("kind", "is", null)); },
  // A month of jobs by the day they belong to: the visit window, else the arrival, else when the call came in (job_day on the server).
  async jobsOf(m) {
    const f = m + "-01", t = addDays(addDays(`${m}-28`, 4).slice(0, 7) + "-01", -1);
    if (demo) { const o = []; for (let d = f; d <= t && d <= localDay(); d = addDays(d, 1)) o.push(...await api.dayJobs(d)); return o; }
    const a = `${f}T00:00:00+09:00`, z = `${addDays(t, 1)}T00:00:00+09:00`, cols = "id, location_id, equipment_id, vehicle_id, driver_id, kind, title, status, created_at, window_start, window_end, arrived_at, finished_at, result_note, parts";
    const [w, ar, cr, ls, es, vs, ms] = await Promise.all([
      allRows("jobs", cols, q => q.gte("window_start", a).lt("window_start", z)),
      allRows("jobs", cols, q => q.is("window_start", null).gte("arrived_at", a).lt("arrived_at", z)),
      allRows("jobs", cols, q => q.is("window_start", null).is("arrived_at", null).gte("created_at", a).lt("created_at", z)),
      allRows("locations", "id, name, address"), allRows("equipment", "id, kind, model, serial"), allRows("vehicles", "id, name"), api.team()]);
    const L = new Map(ls.map(x => [x.id, x])), E = new Map(es.map(x => [x.id, x])), V = new Map(vs.map(x => [x.id, x.name])), P = new Map(ms.map(x => [x.user_id, x.display_name]));
    return [...w, ...ar, ...cr].map(j => ({ ...j, site: L.get(j.location_id)?.name, address: L.get(j.location_id)?.address, equipment: E.get(j.equipment_id)?.kind, model: E.get(j.equipment_id)?.model, serial: E.get(j.equipment_id)?.serial, vehicle: V.get(j.vehicle_id), driver: P.get(j.driver_id) }));
  }
});
const JKIND = { inspection: "定期点検", repair: "修理", delivery: "部品納品", install: "設置", cleaning: "洗浄", emergency: "緊急修理" };
const ymd = d => new Date(d + "T12:00:00+09:00").toLocaleDateString("ja-JP", { timeZone: TZ, year: "numeric", month: "long", day: "numeric" });
let trTeam = [];
async function loadTrainings() {
  let rows;
  try { [rows, trTeam] = await Promise.all([api.trainings(), api.team()]); }
  catch { $("trgap").textContent = "指導記録を読み込めませんでした。"; return; }
  // Who has had no coaching or class in the last 12 months: the gap a manager needs to see, not a score.
  const drv = trTeam.filter(m => m.active !== false && m.role === "driver"), since = addDays(localDay(), -365);
  const seen = new Set(rows.filter(r => r.held_on >= since).flatMap(r => (r.attendees || []).map(a => a.user_id))), gap = drv.filter(m => !seen.has(m.user_id));
  $("trgap").innerHTML = !drv.length ? "" : gap.length ? `過去1年に指導の記録がないドライバー：<b>${gap.length}人</b>（${gap.slice(0, 6).map(m => esc(m.display_name)).join("、")}${gap.length > 6 ? ` ほか${gap.length - 6}人` : ""}）` : `ドライバー${drv.length}人全員に、過去1年の指導の記録があります。`;
  $("trtable").tBodies[0].innerHTML = rows.map(r => { const n = (r.attendees || []).map(a => a.name);
    return `<tr><td>${ymd(r.held_on)}</td><td class="wrap"><b>${esc(r.topic)}</b>${r.note ? `<p class="mut">${esc(r.note)}</p>` : ""}</td><td class="wrap">${n.length > 4 ? `<details class="names"><summary>${n.length}人</summary>${n.map(esc).join("、")}</details>` : n.map(esc).join("、") || `<span class="mut">—</span>`}</td><td>${esc(r.created_name || "")}</td></tr>`; }).join("")
    || `<tr><td colspan="4"><p class="empty">まだ記録がありません。朝礼での注意や講習も、「指導を記録」から残せます。</p></td></tr>`;
  labelCells($("trtable"));
}
$("tradd").addEventListener("click", () => {
  $("trform").reset(); $("trday").value = localDay(); $("trday").max = localDay(); jdates(); $("trerr").textContent = "";
  $("trwho").innerHTML = trTeam.filter(m => m.active !== false).map(m => `<label class="chk"><input type="checkbox" value="${esc(m.user_id)}"> ${esc(m.display_name)}</label>`).join("");
  $("trdlg").showModal();
});
$("trall").addEventListener("click", () => { const c = [...$("trwho").querySelectorAll("input")], on = !c.every(x => x.checked); c.forEach(x => { x.checked = on; }); $("trerr").textContent = ""; });
$("trwho").addEventListener("change", () => { $("trerr").textContent = ""; });
$("trform").addEventListener("submit", async e => {
  e.preventDefault();
  const who = [...$("trwho").querySelectorAll("input:checked")].map(x => x.value), b = e.submitter;
  if (!who.length) { $("trerr").textContent = "参加者を選んでください。"; return; }
  b.disabled = true;
  try { await api.addTraining($("trday").value, $("trtopic").value.trim(), $("trnote").value.trim(), who); $("trdlg").close(); await loadTrainings(); }
  catch (err) { $("trerr").textContent = "保存できませんでした：" + err.message; } finally { b.disabled = false; }
});
// 勤務時間の目安: from checks, drives and visits. A guide for spotting long months, never the pay record.
let hrs = [];
async function loadHours() {
  const m = $("hmonth").value;
  try { hrs = await api.hours(m); } catch { hrs = []; $("hnote").textContent = "勤務時間を読み込めませんでした。"; $("htable").tBodies[0].innerHTML = ""; $("hcsv").disabled = true; return; }
  if ($("hmonth").value !== m) return;   // another month was picked meanwhile
  hrs = hrs.filter(h => h.days > 0 || h.days_left_out > 0); $("hcsv").disabled = !hrs.length;
  // Until 0030 has run, the server counts the lunch break as work: show only the plain span then, no overtime.
  const br = hrs.every(h => h.break_h != null), c = [...$("htable").tHead.rows[0].cells];
  c.slice(3).forEach(x => { x.hidden = !br; });
  $("hnote").textContent = `アルコールチェック・運転・訪問の記録から計算した目安です。給与の計算には使えません。拘束時間は、その日の最初の記録から最後の記録までです。${br ? "休憩は法律の最低限（6時間超で45分、8時間超で1時間）を引いています。週40時間超と休日の労働は別に数えていません。" : "休憩を含みます。"}`;
  const H = v => `${(+v).toFixed(1)}<small>時間</small>`;
  $("htable").tBodies[0].innerHTML = hrs.map(h => `<tr><td><b>${esc(h.name)}</b></td><td class="num">${h.days}<small>日</small></td><td class="num">${H(h.span_h ?? h.work_h)}</td>${br ? `<td class="num">${H(h.break_h)}</td><td class="num">${H(h.work_h)}</td><td class="num${h.over_h >= 36 ? " wa" : ""}">${H(h.over_h)}</td><td class="num${h.over_year_h >= 360 ? " wa" : ""}">${H(h.over_year_h)}</td><td class="wrap">${h.warn ? `<span class="pill">${esc(h.warn.replace("（目安）", ""))}</span>` : ""}${h.days_left_out ? `<small class="mut">記録の終わりが不明な日：${h.days_left_out}日（計算に入れていません）</small>` : ""}</td>` : ""}</tr>`).join("")
    || `<tr><td colspan="8"><p class="empty">この月の記録はありません。</p></td></tr>`;
  labelCells($("htable"));
}
$("hmonth").addEventListener("change", loadHours);
const toCsv = rows => rows.map(r => r.map(csvCell).join(",")).join("\n");
$("hcsv").addEventListener("click", () => {
  const br = hrs.every(h => h.break_h != null);
  saveCsv(toCsv([["氏名", "勤務日数", "拘束時間(時間)", ...(br ? ["休憩の目安(時間)", "労働時間の目安(時間)", "8時間超の合計(時間)", "1月からの累計(時間)", "注意", "計算に入れていない日数"] : [])],
    ...hrs.map(h => [h.name, h.days, h.span_h ?? h.work_h, ...(br ? [h.break_h, h.work_h, h.over_h, h.over_year_h, h.warn, h.days_left_out ?? 0] : [])])]), `work-hours_${$("hmonth").value}.csv`);
});
// データの書き出し: 車両 and 顧客 use the importer's own headings, so the file can be edited in Excel and loaded back.
// position comes from the API as GeoJSON or as PostGIS hex (byte order, type, SRID, x, y).
// The public address service (国土地理院). Only the address is sent. A hit whose title stops before the house number is marked rough (町名まで).
async function gsi(a) {
  const r = await fetch("https://msearch.gsi.go.jp/address-search/AddressSearch?q=" + encodeURIComponent(a)); if (!r.ok) throw new Error("住所の検索に失敗しました"); const j = await r.json();
  return j && j[0] ? { at: j[0].geometry.coordinates, rough: !/\d/.test(String(j[0].properties?.title || "").replace(/^.*?[都道府県]/, "").replace(/[0-9０-９一二三四五六七八九十]+丁目/, "")) } : null;
}
function lonLat(p) {
  if (p?.coordinates) return p.coordinates;
  if (typeof p !== "string" || !/^[0-9a-f]{42,}$/i.test(p)) return ["", ""];
  const v = new DataView(Uint8Array.from(p.match(/../g), h => parseInt(h, 16)).buffer), le = v.getUint8(0) === 1, o = v.getUint32(1, le) & 0x20000000 ? 9 : 5;
  return [v.getFloat64(o, le), v.getFloat64(o + 8, le)].map(n => +n.toFixed(6));
}
const stamp = iso => iso ? new Date(iso).toLocaleString("ja-JP", { timeZone: TZ, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit" }) : "";
const EXPORTS = {
  async vehicles() { const vs = await api.vehicles();
    return [`vehicles_${localDay()}.csv`, vs.length, "台", [["車両名", "ナンバー", "車種", "車検満了日", "定期点検", "保険満期"], ...vs.map(v => [v.name, v.plate, v.model, v.shaken_due, v.periodic_inspection_due, v.insurance_due])]]; },
  async sites() {
    const [ls, es] = await Promise.all([api.locations(), api.equipment()]), by = new Map();
    for (const e of es) by.has(e.location_id) ? by.get(e.location_id).push(e) : by.set(e.location_id, [e]);
    return [`customers_${localDay()}.csv`, ls.length, "か所", [["顧客コード", "店名", "業種", "会社名", "住所", "電話", "営業時間", "現場メモ", "点検間隔", "緯度", "経度", "機器", "型式", "製造番号", "設置日"],
      ...ls.flatMap(l => { const [x, y] = lonLat(l.position); return (by.get(l.id) || [{}]).map(e => [l.external_id, l.name, l.kind, l.customer, l.address, l.phone, l.open_hours, l.access_note, l.inspect_months, y, x, e.kind, e.model, e.serial, e.installed_on]); })]]; },
  async jobs() { const m = $("expmonth").value, js = (await api.jobsOf(m)).sort((a, b) => (a.window_start || a.arrived_at || a.created_at) < (b.window_start || b.arrived_at || b.created_at) ? -1 : 1);
    return [`jobs_${m}.csv`, js.length, "件", [["受付", "種類", "現場", "住所", "機器", "型式", "製造番号", "内容", "訪問枠の始まり", "訪問枠の終わり", "車両", "担当者", "到着", "完了", "作業時間(分)", "状況", "報告", "部品"],
      ...js.map(j => [stamp(j.created_at), JKIND[j.kind] || j.kind, j.site, j.address, j.equipment, j.model, j.serial, j.title, stamp(j.window_start), stamp(j.window_end), j.vehicle, j.driver, stamp(j.arrived_at), stamp(j.finished_at), j.arrived_at && j.finished_at ? mins(j.arrived_at, j.finished_at) : "", STATUS[j.status] || j.status, j.result_note, j.parts])]]; },
  async trainings() { const r = await api.trainings();
    return [`safety-coaching_${localDay()}.csv`, r.length, "件", [["実施日", "内容", "メモ", "参加者", "記録者"], ...r.map(t => [t.held_on, t.topic, t.note, (t.attendees || []).map(a => a.name).join("、"), t.created_name])]]; }
};
$("exportcard").addEventListener("click", async e => {
  const b = e.target.closest("button[data-exp]"); if (!b) return;
  b.disabled = true; $("expmsg").textContent = "読み込んでいます…";
  try { const [name, n, unit, rows] = await EXPORTS[b.dataset.exp]();
    if (n) saveCsv(toCsv(rows), name); $("expmsg").textContent = n ? `${n}${unit}を保存しました（${name}）` : "書き出すデータがありません。"; }
  catch (err) { $("expmsg").textContent = "書き出せませんでした：" + err.message; } finally { b.disabled = false; }
});

const views = { today: loadToday, jobs: loadJobs, sites: loadSites, roll: loadRoll, vehicles: loadVehicles, settings: loadSettings, insights: loadInsights, records: loadRecords, team: loadTeam };
function route() {
  const v = views[location.hash.slice(1)] ? location.hash.slice(1) : "today";
  document.querySelectorAll(".view").forEach(s => s.hidden = s.id !== "v-" + v);
  document.querySelectorAll("#tabs a").forEach(a => a.classList.toggle("on", a.dataset.v === v));
  // A new page starts at its top, so the scroll never carries over from a longer page.
  if (route.last !== v) { scrollTo(0, 0); route.last = v; }
  // On a phone the tabs scroll sideways: bring the current one into view.
  { const t = $("tabs"), a = t.querySelector("a.on"), box = [t, t.parentElement].find(x => x.scrollWidth > x.clientWidth + 1); if (a && box) box.scrollLeft += a.getBoundingClientRect().left + a.offsetWidth / 2 - box.getBoundingClientRect().left - box.clientWidth / 2; }
  // Loading: a thin bar under the top bar. Error: a line in the view with a retry, never a blank page.
  const sec = $("v-" + v); sec.querySelector(".loaderr")?.remove();
  document.body.classList.add("busy");
  views[v]().catch(err => loadFailed(sec, err)).finally(() => document.body.classList.remove("busy"));
  if (v === "today" && map) setTimeout(() => map.resize(), 0);
  if (v === "jobs" && jmap) setTimeout(() => jmap.resize(), 0);
}
function loadFailed(sec, err) {
    console.error(err);
    if (sec.querySelector(".loaderr")) return;
    const p = document.createElement("p"); p.className = "loaderr";
    p.innerHTML = `読み込めませんでした。通信状況やログイン状態をご確認ください。<button class="btn ghost">もう一度</button>`;
    p.querySelector("button").onclick = route;
    sec.prepend(p);
}
// 今日 refreshed by the clock, a new alert or another day: a failure shows the same line, a success clears it.
const refreshToday = () => loadToday().then(() => $("v-today").querySelector(".loaderr")?.remove(), err => loadFailed($("v-today"), err));
// Opening 今日 (or coming back to it after a step) checks the setup steps again (registered before route).
addEventListener("hashchange", () => { if (!location.hash || location.hash === "#today") setupCard.at = 0; });
addEventListener("hashchange", route);
// 「メインへ移動」: focus the page body without touching the hash (the hash picks the tab).
// ⓘ buttons say which heading they explain (「今日の運行の説明」), not 13 times 「説明」.
document.querySelectorAll(".tip>summary").forEach(t => { const h = t.closest("div")?.querySelector("h1,h2,h3"); if (h) t.setAttribute("aria-label", `${h.textContent.trim()}の説明`); });
// Wide tables: the scroll box takes keyboard focus only while it really scrolls sideways, and is named by its card's heading.
const scrollRO = new ResizeObserver(es => es.forEach(({ target }) => { const b = target.closest(".scroll") || target; if (!b.matches(".scroll:not(.chips)")) return;
  if (b.scrollWidth > b.clientWidth + 1) { const h = b.closest(".card,section")?.querySelector("h1,h2"); b.tabIndex = 0; b.setAttribute("role", "region"); if (h) b.setAttribute("aria-label", `${h.textContent.trim()}（横にスクロールできます）`); }
  else { b.removeAttribute("tabindex"); b.removeAttribute("role"); b.removeAttribute("aria-label"); } }));
const watchScroll = () => document.querySelectorAll(".scroll:not(.chips)").forEach(b => { if (b._ro) return; b._ro = 1; scrollRO.observe(b); b.firstElementChild && scrollRO.observe(b.firstElementChild); });
watchScroll(); new MutationObserver(watchScroll).observe(document.body, { childList: true, subtree: true });
document.querySelector(".skip")?.addEventListener("click", e => { e.preventDefault(); $("main").focus(); });

function tick() { $("clock").textContent = new Date().toLocaleString("ja-JP", { timeZone: TZ, month: "long", day: "numeric", weekday: "short", hour: "2-digit", minute: "2-digit" }); }
$("copyinv").addEventListener("click", async () => { try { await navigator.clipboard.writeText($("invite").textContent); $("copyinv").textContent = "コピーしました"; } catch {} });

async function start() {
  let me = await api.me();
  // New sign-up whose mail had to be confirmed first: the company name and person's name travel with the
  // account itself (user_metadata), so the company is made at their first sign-in on any device.
  if (!me && !demo) {
    const { data: { user } } = await sb.auth.getUser(), md = user?.user_metadata || {};
    if (md.kf_company && md.kf_name) {
      const { error } = await sb.rpc("create_company", { company_name: md.kf_company, admin_name: md.kf_name });
      me = await api.me();   // also covers a second tab that made it first
      if (!me && error) alertErr(error);
    }
  }
  if (!me) return noCompany("このアカウントはまだ会社に登録されていません。ドライバーの方は、iPhoneの「Kaidō Fleet」アプリで招待コードを入れてください。会社として始める方は、下で会社を登録してください。", true);
  if (me.role === "driver") return noCompany("この画面は管理者用です。ドライバーの方は、iPhoneの「Kaidō Fleet」アプリをお使いください。");
  $("office").textContent = me.office; $("user").textContent = me.name; $("avatar").textContent = (me.name || "?").trim().slice(0, 1); $("invite").textContent = me.invite || "—";
  // Records are kept a year: the last 13 months, labelled in Japanese
  $("month").innerHTML = $("hmonth").innerHTML = $("expmonth").innerHTML = [...Array(13)].map((_, i) => { const [y, m] = localDay().split("-").map(Number), k = y * 12 + (m - 1) - i, Y = Math.floor(k / 12), M = k % 12 + 1; return `<option value="${Y}-${String(M).padStart(2, "0")}">${Y}年${M}月</option>`; }).join("");
  $("day").value = day; $("day").max = localDay(); dayLabel();
  depot = await api.depot().catch(() => D.depot);
  api.checkRule().then(r => { if (r?.confirm_window_min) WIN = r.confirm_window_min; }).catch(() => {});
  makeMap(); route(); setTimeout(fit, 400);
  tick(); setInterval(tick, 30000);
  setInterval(() => { if ((!location.hash || location.hash === "#today") && isToday()) refreshToday(); }, 60000);
  if (live) sb.channel("alerts").on("postgres_changes", { event: "INSERT", schema: "public", table: "alerts" }, () => refreshToday()).subscribe();
}

if (!live) { $("demo-note").hidden = false; $("demo-note").textContent = "config.js にサーバーの設定がありません。"; }
else if (demo) {
  // A banner that says what this is, and a way out. Writes come back with 体験モードのため保存されません。
  document.body.classList.add("demo-on");
  $("demo-note").hidden = false;
  $("demo-note").innerHTML = `<b>体験モード</b>サンプル会社のデータです。自由に操作できますが、変更は保存されません。<button class="link" id="demoend">体験を終える</button>`;
  $("demoend").onclick = () => { sessionStorage.removeItem("kfDemo"); location.href = location.pathname; };
  $("signout").hidden = false; $("signout").textContent = "体験を終える";
  document.querySelectorAll('a[href="check.html"]').forEach(a => { a.href = "check.html?demo"; });
  $("signout").addEventListener("click", () => $("demoend").click());
  start();
}
else {
  $("signout").hidden = false;
  $("signout").addEventListener("click", async () => { await sb.auth.signOut(); location.reload(); });
  sb.auth.getSession().then(({ data }) => data.session ? start() : $("login").showModal());
  $("ldemo").addEventListener("click", () => { sessionStorage.setItem("kfDemo", "1"); location.reload(); });
  // パスワードを忘れた方: Supabase mails a link back to this page; opening it lets the person set a new one.
  $("lforgot").addEventListener("click", async () => {
    const email = $("lemail").value.trim();
    if (!email) { $("lerr").textContent = "メールアドレスを入れてから押してください。"; $("lemail").focus(); return; }
    const { error } = await sb.auth.resetPasswordForEmail(email, { redirectTo: location.origin + location.pathname });
    $("lerr").textContent = error ? error.message : "パスワードを決め直すためのメールを送りました。メールのリンクを開いてください。";
  });
  sb.auth.onAuthStateChange(ev => { if (ev === "PASSWORD_RECOVERY") { $("login").open && $("login").close(); $("pwdlg").showModal(); } });
  $("pwform").addEventListener("submit", async e => {
    e.preventDefault();
    const { error } = await sb.auth.updateUser({ password: $("pwnew").value });
    if (error) { $("pwerr").textContent = error.message; return; }
    $("pwdlg").close(); location.replace(location.pathname);
  });
  $("lnew").addEventListener("change", e => { $("lnewf").hidden = !e.target.checked; });
  $("lform").addEventListener("submit", async e => {
    e.preventDefault();
    const email = $("lemail").value, password = $("lpass").value;
    if ($("lnew").checked) {
      if (!$("lco").value.trim() || !$("lname").value.trim()) { $("lerr").textContent = "会社名とお名前を入れてください。"; return; }
      if (password.length < 8) { $("lerr").textContent = "パスワードは8文字以上にしてください。"; return; }
      const { data: su, error } = await sb.auth.signUp({ email, password, options: { emailRedirectTo: location.origin + location.pathname,
        data: { kf_company: $("lco").value.trim().slice(0, 100), kf_name: $("lname").value.trim().slice(0, 100) } } });
      if (error) { $("lerr").textContent = error.message; return; }
      if (!su.session) {
        // Mail confirmation is on: the company is made at the first sign-in after confirming (start reads user_metadata).
        $("lerr").textContent = "確認のメールを送りました。メールのリンクを開いてから、ここでログインしてください。会社はそのときに作られます。";
        return;
      }
    }
    const { error } = await sb.auth.signInWithPassword({ email, password });
    if (error) { $("lerr").textContent = /confirm/i.test(error.message) ? "メールアドレスの確認がまだです。届いたメールのリンクを開いてください。" : /invalid/i.test(error.message) ? "メールアドレスかパスワードが違います。" : error.message; return; }
    if ($("lnew").checked) {
      const { error: e2 } = await sb.rpc("create_company", { company_name: $("lco").value.trim(), admin_name: $("lname").value.trim() });
      if (e2) { $("lerr").textContent = e2.message; return; }
    }
    $("login").close(); start();
  });
}
// LINE WORKSに通知: the room URL is stored server-side and only its last 4 characters come back.
{
  const el = id => document.getElementById(id);
  const say = h => {
    const on = !!(h && h.on); el("lwnames").checked = !!(h && h.names);
    const last = !on || !h.last_at ? "" : h.last >= 200 && h.last < 300 ? "　前回の送信：成功" : h.last ? `　前回の送信：失敗（${h.last}）。URLを確認してください` : h.last_err ? `　前回の送信：失敗（${h.last_err}）` : `　最後の送信：${new Date(h.last_at).toLocaleString("ja-JP", { timeZone: TZ, month: "numeric", day: "numeric", hour: "2-digit", minute: "2-digit" })}（結果は確認できません）`;
    el("lwrule").textContent = !on ? "まだ設定されていません。" : `送信先：…${h.tail}　新しいお知らせはこのトークルームにも届きます（期限のお知らせは除く・10分に10件まで）。${h.names ? "名前と測定値も送ります。" : "号車と内容だけを送ります。"}${last}`;
    el("lwtest").disabled = el("lwoff").disabled = !on; };
  const load = async () => { if (demo) return say({ on: false }); const { data } = await sb.rpc("lineworks_hook"); say(data); };
  const save = async url => { if (demo) { el("lwrule").textContent = "体験モードでは保存されません。"; return; } const { data, error } = await sb.rpc("set_lineworks_hook", { p_url: url, p_names: el("lwnames").checked }); if (error) throw error; el("lwurl").value = ""; say(data); };
  addEventListener("hashchange", () => { if (location.hash === "#settings") load(); });
  if (location.hash === "#settings") load();
  // An empty URL box with 保存 only changes the names setting (null keeps the stored URL).
  el("lwform").addEventListener("submit", async e => { e.preventDefault(); try { await save(el("lwurl").value.trim() || null); } catch (err) { el("lwrule").textContent = err.message; } });
  el("lwoff").onclick = async () => { try { await save(""); } catch (err) { el("lwrule").textContent = err.message; } };
  el("lwtest").onclick = async () => { const { error } = await sb.rpc("lineworks_test"); el("lwrule").textContent = error ? error.message : "テストを送りました。トークルームに届いたか確認してください（数秒かかります）。"; };
}
// 事務所の端末: each manager's own 4-digit PIN for confirming on the office tablet.
{
  const show = async () => {
    const st = await api.pinState().catch(() => ({ state: "none" })), has = st.state !== "none";
    document.getElementById("pinoldl").hidden = !has;
    document.getElementById("pinrule").textContent = st.state === "locked"
      ? (st.until ? `まちがいが続いたため、${new Date(st.until).toLocaleTimeString("ja-JP", { timeZone: TZ, hour: "2-digit", minute: "2-digit" })}までロックされています。` : "まちがいが20回になったためロックされています。ログアウトしてパスワードでログインし直し、新しい番号を設定してください。")
      : has ? "登録済みです。変更するときは今の番号と新しい番号を入れてください。忘れたときは、パスワードでログインし直してから10分以内なら今の番号なしで設定できます。" : "まだ登録されていません。登録すると、事務所の端末が使えるようになります。"; };
  addEventListener("hashchange", () => { if (location.hash === "#settings") show(); });
  if (location.hash === "#settings") show();
  document.getElementById("pinform").addEventListener("submit", async e => { e.preventDefault();
    try { const r = await api.setPin(document.getElementById("pin").value, document.getElementById("pinold").value);
      if (r && r !== "ok") { document.getElementById("pinrule").textContent = r === "locked" ? "ロック中のため変更できません。パスワードでログインし直してから設定してください。" : "今の暗証番号が違います。"; return; }
      e.target.reset(); show(); } catch (err) { document.getElementById("pinrule").textContent = err.message; } });
}

// 乗り換え: vans, or customer sites with their machines, from a CSV (Excel or the old service's export).
// Headers can be in any order and use common names; Shift_JIS files from Excel work too. Sites are placed
// on the map from their address with the 国土地理院 address search (free, no key). Running the same file
// twice updates rows instead of adding copies.
{
  const IM = {
    vehicles: { title: "車両をCSVから取り込む", rpc: "import_vehicles",
      help: "1行に1台。「車両名」は必須です。同じ車両名があれば、空でない項目だけ上書きします。",
      cols: { name: ["車両名", "車両", "号車", "車番", "名称"], plate: ["ナンバー", "登録番号", "車両番号"], model: ["車種", "型式"],
              shaken: ["車検", "車検満了日", "車検期限", "車検有効期限"], periodic: ["定期点検", "12か月点検", "法定点検", "点検期限"], insurance: ["保険", "保険満期", "保険期限", "任意保険満期"] },
      sample: [["車両名", "ナンバー", "車種", "車検満了日", "定期点検", "保険満期"], ["12号車", "品川 480 あ 12-34", "ハイエース", "2027/03/31", "2026/09/30", "2027/04/01"]],
      dates: ["shaken", "periodic", "insurance"], need: ["name"] },
    sites: { title: "顧客と機器をCSVから取り込む", rpc: "import_sites",
      help: "1行に機器1台（機器がない現場は1行）。「店名」と「住所」は必須です。住所から地図上の位置を調べます。同じ顧客コード（なければ店名と住所）の現場は上書きします。",
      cols: { code: ["顧客コード", "コード", "現場コード", "得意先コード"], name: ["店名", "現場名", "顧客名称", "施設名", "得意先名", "名称"], kind: ["業種", "種類"],
              customer: ["会社名", "顧客", "法人名", "チェーン"], address: ["住所", "所在地", "設置場所住所"], phone: ["電話", "電話番号", "TEL"],
              hours: ["営業時間"], note: ["現場メモ", "備考", "メモ"], months: ["点検間隔", "点検周期", "点検間隔（月）"],
              lat: ["緯度", "lat"], lng: ["経度", "lng", "lon"], eq_kind: ["機器", "機種", "機器名", "品名"], model: ["型式", "型番", "モデル"],
              serial: ["製造番号", "シリアル", "機番", "S/N"], installed: ["設置日", "設置年月", "納入日"] },
      sample: [["顧客コード", "店名", "業種", "住所", "電話", "営業時間", "現場メモ", "点検間隔", "機器", "型式", "製造番号", "設置日"],
               ["C-0001", "らーめん 銀杏", "飲食店", "東京都品川区東大井5-18-11", "03-0000-0000", "11:00-22:00", "搬入口は裏手", "3", "製氷機", "IM-45", "A31860", "2019/06/01"]],
      dates: ["installed"], need: ["name", "address"] } };
  let mode = null, rows = [];
  const el = id => document.getElementById(id);
  const norm = h => String(h).replace(/^\uFEFF/, "").replace(/[\s　]/g, "").toLowerCase();
  // CSV with quotes, commas and line breaks inside quotes.
  function parse(t) {
    const out = []; let row = [], f = "", q = false;
    for (let i = 0; i < t.length; i++) { const c = t[i];
      if (q) { if (c === '"') { if (t[i + 1] === '"') { f += '"'; i++; } else q = false; } else f += c; }
      else if (c === '"') q = true; else if (c === ",") { row.push(f); f = ""; }
      else if (c === "\n" || c === "\r") { if (c === "\r" && t[i + 1] === "\n") i++; row.push(f); out.push(row); row = []; f = ""; }
      else f += c; }
    if (f !== "" || row.length) { row.push(f); out.push(row); }
    return out.filter(r => r.some(c => c.trim() !== ""));
  }
  // 2027/3/31, 2027-03-31, 2027年3月31日, 2027/3 (first day), 令和9年3月31日 / R9.3.31
  function date(s) {
    s = String(s || "").trim().replace(/[０-９]/g, d => String.fromCharCode(d.charCodeAt(0) - 0xFEE0)); if (!s) return "";
    let m = /^(令和|R)\s*(\d+|元)[年.\/-](\d+)(?:[月.\/-](\d+))?/i.exec(s);
    if (m) return iso(2018 + (m[2] === "元" ? 1 : +m[2]), +m[3], +(m[4] || 1));
    m = /^(\d{4})[年.\/-](\d{1,2})(?:[月.\/-](\d{1,2}))?/.exec(s);
    return m ? iso(+m[1], +m[2], +(m[3] || 1)) : null;
  }
  const iso = (y, mo, d) => { const t = new Date(Date.UTC(y, mo - 1, d)); return t.getUTCMonth() === mo - 1 ? t.toISOString().slice(0, 10) : null; };
  async function read(file) {
    const buf = await file.arrayBuffer();
    try { return new TextDecoder("utf-8", { fatal: true }).decode(buf); } catch { return new TextDecoder("shift_jis").decode(buf); }
  }
  const cache = {};   // kept while the page is open, so choosing the file again doesn't look addresses up twice
  let busy = false;
  async function geocode(list, done) {
    let n = 0; busy = true; list = list.filter(a => !(a in cache));
    // One request at a time, about 10 a second, to be polite to the free public service. Only the address is sent.
    for (const a of list) {
      try { cache[a] = await gsi(a); } catch { /* not cached: tried again next time */ }
      done(++n, list.length); await new Promise(r => setTimeout(r, 100));
    }
    busy = false;
    return cache;
  }
  const show = (html, msg) => { el("imprev").innerHTML = html; el("immsg").textContent = msg || ""; };
  document.addEventListener("click", e => {
    const b = e.target.closest("[data-im]"); if (!b) return;
    mode = b.dataset.im; rows = []; el("imform").reset(); el("imgo").disabled = true; show("");
    el("imtitle").textContent = IM[mode].title; el("imhelp").textContent = IM[mode].help; el("imdlg").showModal();
  });
  // Closing mid-lookup would throw away minutes of work: ask first (Esc and 閉じる both come here).
  el("imdlg").addEventListener("cancel", e => { if (busy && !confirm("住所の位置を調べている途中です。閉じますか？（調べ終えた住所は覚えています）")) e.preventDefault(); });
  el("imdlg").querySelector("[data-close]").addEventListener("click", e => { if (busy && !confirm("住所の位置を調べている途中です。閉じますか？（調べ終えた住所は覚えています）")) e.stopImmediatePropagation(); }, true);
  el("imtpl").onclick = () => {
    const url = URL.createObjectURL(new Blob(["\uFEFF" + IM[mode].sample.map(r => r.map(csvCell).join(",")).join("\r\n")], { type: "text/csv;charset=utf-8" }));
    Object.assign(document.createElement("a"), { href: url, download: mode === "sites" ? "import-sites-sample.csv" : "import-vehicles-sample.csv" }).click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  };
  el("imfile").onchange = async () => {
    const f = el("imfile").files[0]; rows = []; el("imgo").disabled = true; if (!f) return show("");
    if (f.size > 5e6) return show("", "ファイルが大きすぎます（5MBまで）。何回かに分けて取り込んでください。");
    const cfgI = IM[mode], t = parse(await read(f));
    if (t.length < 2) return show("", "見出しの行と、1行以上のデータが必要です。");
    const head = t[0].map(norm), idx = {};
    for (const [k, names] of Object.entries(cfgI.cols)) { const i = head.findIndex(h => names.some(n => norm(n) === h)); if (i >= 0) idx[k] = i; }
    const miss = cfgI.need.filter(k => !(k in idx) && !(k === "address" && "lat" in idx));
    if (miss.length) return show("", `見出しに「${miss.map(k => cfgI.cols[k][0]).join("」「")}」が見つかりません。見本のCSVと同じ見出しにしてください。`);
    const bad = [];
    rows = t.slice(1).map((r, n) => { const o = { row: n + 2 }; for (const k in idx) o[k] = (r[idx[k]] || "").trim().replace(/^'(?=[=+\-@])/, "");   // the guard csvCell adds
      for (const k of cfgI.dates) if (o[k] !== undefined) { const d = date(o[k]); if (d === null) { bad.push(`${n + 2}行目の${cfgI.cols[k][0]}「${o[k]}」`); o[k] = ""; } else o[k] = d; }
      if (o.lat) { o.lat = Number(o.lat); o.lng = Number(o.lng); if (!o.lng || !isFinite(o.lat) || !isFinite(o.lng)) { delete o.lat; delete o.lng; } }
      else { delete o.lat; delete o.lng; }   // empty cells: look the address up
      const cap = { name: 100, address: 200, note: 500 }; for (const k in cap) if (o[k]) o[k] = o[k].slice(0, cap[k]);
      if (o.months) { const m = parseInt(o.months, 10); o.months = m >= 1 ? String(Math.min(m, 24)) : ""; }
      return o; }).filter(o => o.name);
    let lost = [];
    if (mode === "sites") {
      // Our own export carries the map position. If only the address was corrected, the old position no longer fits it: look it up again.
      if (rows.some(o => o.lat != null && o.code)) {
        const saved = new Map((await api.locations().catch(() => [])).filter(l => l.external_id).map(l => [l.external_id, l]));
        rows.forEach(o => { const l = saved.get(o.code); if (!l || o.lat == null || !o.address || o.address === l.address) return;
          const [x, y] = lonLat(l.position); if (Math.abs(x - o.lng) < 1e-5 && Math.abs(y - o.lat) < 1e-5) { delete o.lat; delete o.lng; o.moved = true; } });
      }
      const need = [...new Set(rows.filter(o => o.lat == null && o.address).map(o => o.address))];
      if (need.length && !demo) {
        el("immsg").textContent = `住所から地図上の位置を調べています… 0 / ${need.length}`;
        const pos = await geocode(need, (i, n) => { el("immsg").textContent = `住所から地図上の位置を調べています… ${i} / ${n}`; });
        rows.forEach(o => { const g = pos[o.address]; if (o.lat == null && g) { o.lng = g.at[0]; o.lat = g.at[1]; o.rough = g.rough; } });
      }
      if (demo) rows.forEach(o => { if (o.lat == null) { o.lat = 35.6; o.lng = 139.7; } });
      lost = rows.filter(o => o.lat == null); rows = rows.filter(o => o.lat != null);
    }
    const sites = mode === "sites" ? new Set(rows.map(o => o.code || o.name + "|" + o.address)).size : 0;
    const keys = Object.keys(idx).filter(k => !["lat", "lng"].includes(k)).slice(0, 6);
    show(`<p><b>${mode === "sites" ? `${sites}か所・${rows.length}行` : `${rows.length}台`}</b>を取り込みます。</p>
      <div class="scroll"><table class="imt"><thead><tr>${keys.map(k => `<th>${esc(cfgI.cols[k][0])}</th>`).join("")}</tr></thead><tbody>${rows.slice(0, 5).map(o => `<tr>${keys.map(k => `<td>${esc(o[k] ?? "")}</td>`).join("")}</tr>`).join("")}</tbody></table></div>
      ${rows.length > 5 ? `<p class="mut">ほか${rows.length - 5}行</p>` : ""}
      ${lost.length ? `<p class="wa">住所から位置が見つからなかった${lost.length}行は取り込みません：${lost.slice(0, 3).map(o => esc(o.name)).join("、")}${lost.length > 3 ? " ほか" : ""}。住所を直すか「緯度」「経度」の列を足してください。</p>` : ""}
      ${rows.some(o => o.rough) ? `<p class="mut">${new Set(rows.filter(o => o.rough).map(o => o.name)).size}か所は番地まで見つからず、位置は町名までです（${esc(rows.find(o => o.rough).name)} など）。到着の記録がずれるときは、取り込んだあとに位置を直してください。</p>` : ""}
      ${rows.some(o => o.moved) ? `<p class="mut">住所が変わった${new Set(rows.filter(o => o.moved).map(o => o.code)).size}か所は、新しい住所から位置を調べ直しました。</p>` : ""}
      ${bad.length ? `<p class="wa">読めない日付は空欄にします：${esc(bad.slice(0, 3).join("、"))}${bad.length > 3 ? " ほか" : ""}</p>` : ""}`);
    el("imgo").disabled = !rows.length;
  };
  el("imform").addEventListener("submit", async e => {
    e.preventDefault(); if (!rows.length) return;
    el("imgo").disabled = true; el("immsg").textContent = "取り込んでいます…";
    try {
      const r = demo ? { new: mode === "sites" ? new Set(rows.map(o => o.code || o.name + "|" + o.address)).size : rows.length, updated: 0, equipment: mode === "sites" ? rows.filter(o => o.eq_kind).length : 0 } : await (async () => {
        // 250 rows per call, so a long list never runs into the server's time limit; counts are added up.
        // About 250 rows per call, cut only where the site changes, so one site's machines never straddle two
        // calls (it would count as both new and updated).
        const key = o => o.code || o.name + "|" + o.address, chunks = [];
        for (const o of [...rows].sort((a, b) => key(a) < key(b) ? -1 : key(a) > key(b) ? 1 : a.row - b.row)) {
          const c = chunks[chunks.length - 1];
          if (!c || (c.length >= 250 && (mode !== "sites" || key(c[c.length - 1]) !== key(o)))) chunks.push([o]); else c.push(o);
        }
        const tot = { new: 0, updated: 0, equipment: 0, skipped: [] }; let done = 0;
        for (const c of chunks) {
          el("immsg").textContent = `取り込んでいます… ${done} / ${rows.length}行`;
          const { data, error } = await sb.rpc(IM[mode].rpc, { p_rows: c });
          if (error) { error.partial = done > 0; throw error; }
          tot.new += data.new || 0; tot.updated += data.updated || 0; tot.equipment += data.equipment || 0; tot.skipped.push(...(data.skipped || []));
          done += c.length;
        }
        return tot; })();
      const sk = r.skipped || [];
      el("immsg").textContent = `${mode === "sites" ? `新しい現場 ${r.new}か所・更新 ${r.updated}か所・機器 ${r.equipment}台` : `新しい車両 ${r.new}台・更新 ${r.updated}台`}を取り込みました。${demo ? "（体験モードでは保存されません）" : ""}${sk.length ? `　取り込めなかった行 ${sk.length}行：${sk.slice(0, 3).map(x => `${x.row}行目（${x.reason}）`).join("、")}${sk.length > 3 ? " ほか" : ""}` : ""}`;
      rows = []; siteList = []; eqText.clear(); if (!demo) route();
    } catch (err) {
      el("immsg").textContent = err.partial ? `途中まで取り込みました（${err.message}）。同じファイルをもう一度選ぶと、続きから取り込めます（取り込み済みの行は上書きされるだけです）。` : "取り込めませんでした：" + err.message;
      el("imgo").disabled = false; }
  });
}
}

// Add forms live in dialogs opened from the page header (one primary button per area).
document.addEventListener("click", e => {
  const o = e.target.closest("[data-open]"); if (o) { const d = document.getElementById(o.dataset.open); d.querySelector("form")?.reset(); const c = d.querySelector(".code"); if (c) c.hidden = true; d.showModal(); return; }
  const c = e.target.closest("[data-close]"); if (c) c.closest("dialog").close();
});

