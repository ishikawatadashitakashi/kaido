// Kaidō Fleet manager dashboard. Uses the Supabase server when config.js is filled in, otherwise sample data.
{
const cfg = window.KAIDO_FLEET || {};
const live = !!(cfg.supabaseUrl && cfg.supabaseAnonKey && window.supabase);
const sb = live ? window.supabase.createClient(cfg.supabaseUrl, cfg.supabaseAnonKey) : null;
const D = window.KF_DEMO;
const $ = id => document.getElementById(id);
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const hm = iso => iso ? new Date(iso).toLocaleTimeString("ja-JP", { hour: "2-digit", minute: "2-digit" }) : "—";
const localDay = (d = new Date()) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const daysTo = s => Math.round((new Date(s + "T00:00:00") - new Date(localDay() + "T00:00:00")) / 864e5);

// ---------- data ----------
const api = {
  async me() {
    if (!live) return { name: D.me, office: D.office, invite: D.invite };
    const { data: { user } } = await sb.auth.getUser();
    const { data: m } = await sb.from("members").select("display_name, role, company_id, offices(name)").eq("user_id", user.id).single();
    const { data: c } = await sb.from("companies").select("invite_code").single();
    return { name: m.display_name, office: m.offices?.name || "", invite: c?.invite_code, role: m.role };
  },
  async board() { if (!live) return D.board; const { data, error } = await sb.from("today_board").select("*").order("vehicle"); if (error) throw error; return data; },
  async alerts() { if (!live) return D.alerts.filter(a => !a.done); const { data } = await sb.from("alerts").select("*").is("resolved_at", null).order("created_at", { ascending: false }); return data || []; },
  async tracks() {
    if (!live) return D.tracks.map(t => ({ ...t, points: t.points.map(p => [p.t, p.lon, p.lat, p.v]) }));
    const { data } = await sb.rpc("day_tracks", { p_day: localDay() }); return data || [];
  },
  async speed() { if (!live) return D.speed_events; const { data } = await sb.rpc("day_speed_events", { p_day: localDay() }); return data || []; },
  async vehicles() { if (!live) return D.vehicles; const { data } = await sb.from("vehicles").select("*").order("name"); return data || []; },
  async records(from, to) {
    if (!live) return D.checks.filter(c => { const d = localDay(new Date(c.checked_at)); return d >= from && d <= to; });
    const { data } = await sb.rpc("check_records", { p_from: from, p_to: to }); return data || [];
  },
  async team() { if (!live) return D.members; const { data } = await sb.from("members").select("user_id, display_name, role").order("role"); return data || []; },
  async setRole(uid, role) { if (!live) { D.members.find(m => m.user_id === uid).role = role; return; } const { error } = await sb.from("members").update({ role }).eq("user_id", uid); if (error) throw error; },
  async addVehicle(v) {
    const inks = ["#2F5D8A", "#C8642B", "#4E8A5A"];
    if (!live) { D.vehicles.push({ id: "v" + Date.now(), ink: inks[D.vehicles.length % 3], ...v }); return; }
    const { data: me } = await sb.from("members").select("company_id, office_id").single();
    const { count } = await sb.from("vehicles").select("id", { count: "exact", head: true });
    const { error } = await sb.from("vehicles").insert({ ...v, company_id: me.company_id, office_id: me.office_id, ink: inks[(count || 0) % 3] }); if (error) throw error;
  },
  async resolve(alert, note, unlock) {
    if (!live) { alert.done = true; if (unlock) { const b = D.board.find(b => b.vehicle_id === alert.vehicle_id); if (b) b.locked_reason = null; } return; }
    if (alert.kind === "alcohol" || alert.kind === "inspection") { const { error } = await sb.rpc("confirm_check", { check_id: alert.ref_id, instruction_text: note, unlock }); if (error) throw error; }
    else { const { error } = await sb.rpc("resolve_alert", { alert_id: alert.id, note }); if (error) throw error; }
  }
};

// ---------- map ----------
let map, tracks = [], speed = [], sel = null, board = [];
const paper = "#ebe8e0";
function makeMap() {
  if (!window.maplibregl) return;
  try {
    map = new maplibregl.Map({
      container: "map", center: D.depot, zoom: 13.4, attributionControl: { compact: true },
      style: { version: 8, sources: {}, layers: [{ id: "bg", type: "background", paint: { "background-color": paper } }] }
    });
    map.on("error", () => {}); // street tiles may be unreachable; the ink layers still draw
    map.on("load", () => {
      mapReady = true; drawMap();
      // Street context under the ink, from OpenFreeMap (free, OpenStreetMap data)
      try {
        map.addSource("omt", { type: "vector", url: "https://tiles.openfreemap.org/planet", attribution: "© OpenStreetMap · OpenFreeMap" });
        map.addLayer({ id: "water", type: "fill", source: "omt", "source-layer": "water", paint: { "fill-color": "#dcd9d0" } }, "speed");
        map.addLayer({ id: "roads", type: "line", source: "omt", "source-layer": "transportation", paint: { "line-color": "#d3cfc4", "line-width": ["interpolate", ["linear"], ["zoom"], 11, 0.5, 16, 3] } }, "speed");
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
  upsert("speed", fc(sp), { type: "line", paint: { "line-color": "#C8642B", "line-width": 12, "line-opacity": 0.28 }, layout: { "line-cap": "round" } });
  upsert("routes", fc(lines), { type: "line", paint: { "line-color": ["get", "ink"], "line-width": 3, "line-opacity": ["case", ["==", ["get", "on"], 1], 1, 0.12] }, layout: { "line-cap": "round", "line-join": "round" } });
  upsert("heads", fc(heads), { type: "circle", paint: { "circle-radius": 6, "circle-color": ["get", "ink"], "circle-stroke-color": "#F7F5F0", "circle-stroke-width": 2, "circle-opacity": ["case", ["==", ["get", "on"], 1], 1, 0.2], "circle-stroke-opacity": ["case", ["==", ["get", "on"], 1], 1, 0.2] } });
  upsert("depot", fc([{ type: "Feature", properties: {}, geometry: { type: "Point", coordinates: D.depot } }]), { type: "circle", paint: { "circle-radius": 7, "circle-color": "#F7F5F0", "circle-stroke-color": "#1A1918", "circle-stroke-width": 2.5 } });
}
function fit() {
  if (!map) return;
  const pts = tracks.filter(t => !sel || t.vehicle_id === sel).flatMap(t => t.points.map(p => [p[1], p[2]]));
  if (pts.length < 2) return;
  const b = pts.reduce((b, p) => b.extend(p), new maplibregl.LngLatBounds(pts[0], pts[0]));
  map.fitBounds(b, { padding: { top: 70, bottom: 80, left: 40, right: 40 }, duration: matchMedia("(prefers-reduced-motion: reduce)").matches ? 0 : 600, maxZoom: 15.5 });
}

// ---------- replay ----------
let playing = null;
function range() { const t = tracks.filter(t => t.vehicle_id === sel)[0]; return t && t.points.length ? [t.points[0][0], t.points[t.points.length - 1][0]] : null; }
function setCut(v) {
  const r = range(); if (!r) { cut = Infinity; return; }
  cut = v >= 1000 ? Infinity : r[0] + (r[1] - r[0]) * v / 1000;
  $("rtime").textContent = hm(new Date(cut === Infinity ? r[1] : cut).toISOString());
  drawMap();
}
$("scrub").addEventListener("input", e => { stop(); setCut(+e.target.value); });
function stop() { if (playing) { cancelAnimationFrame(playing); playing = null; $("play").textContent = "▶"; } }
$("play").addEventListener("click", () => {
  if (playing) return stop();
  const s = $("scrub"); if (+s.value >= 1000) s.value = 0;
  $("play").textContent = "❚❚";
  let last = performance.now();
  const step = now => { s.value = Math.min(1000, +s.value + (now - last) / 12); last = now; setCut(+s.value); if (+s.value < 1000) playing = requestAnimationFrame(step); else stop(); };
  playing = requestAnimationFrame(step);
});

// ---------- today ----------
function chips() {
  const all = `<button class="chip${sel ? "" : " on"}" data-v="">全車 All ${board.length}</button>`;
  $("chips").innerHTML = all + board.map(b => `<button class="chip${sel === b.vehicle_id ? " on" : ""}${b.locked_reason ? " lock" : ""}" data-v="${esc(b.vehicle_id)}"><i style="background:${esc(b.ink)}"></i>${esc(b.vehicle)}</button>`).join("");
}
$("chips").addEventListener("click", e => {
  const c = e.target.closest(".chip"); if (!c) return;
  sel = c.dataset.v || null; stop(); $("scrub").value = 1000; cut = Infinity;
  $("replay").hidden = !sel; if (sel) setCut(1000);
  chips(); drawMap(); fit();
});
let alerts = [];
function renderToday() {
  const checked = board.filter(b => b.pre_at).length;
  const need = alerts.filter(a => a.kind === "alcohol" || a.kind === "inspection" || a.kind === "speeding").length;
  const due = alerts.filter(a => a.kind === "due_date").length;
  $("kpis").innerHTML = [[checked, "点検済", "Checked"], [board.length - checked, "未実施", "Not yet"], [need, "要確認", "Needs you", need ? "wa" : ""], [due, "期限", "Due soon"]]
    .map(k => `<div><b class="${k[3] || ""}">${k[0]}</b>${k[1]}<br>${k[2]}</div>`).join("");
  const dot = { alcohol: "var(--c2)", speeding: "var(--c2)", inspection: "var(--c2)", missing_check: "var(--ink)", due_date: "var(--ink)" };
  $("alerts").innerHTML = alerts.length ? alerts.map((a, i) => `<div class="al"><div><b><span class="dot" style="background:${dot[a.kind]}"></span>${esc(a.title)}</b><p>${esc(a.body)}</p></div><button class="ghost" data-i="${i}">${a.kind === "alcohol" ? "指示を記録" : "確認"}</button></div>`).join("") : `<p class="empty">ありません · Nothing needs you.</p>`;
  $("board").tBodies[0].innerHTML = board.map(b => `<tr class="click" data-v="${esc(b.vehicle_id)}">
    <td><span class="dot" style="display:inline-block;width:9px;height:9px;border-radius:50%;background:${esc(b.ink)};margin-right:6px"></span>${esc(b.vehicle)}</td>
    <td>${esc(b.driver || "—")}</td>
    <td>${b.pre_at ? `<span class="${b.pre_alcohol > 0 ? "wa" : "ok"}">${Number(b.pre_alcohol).toFixed(2)}</span> ${hm(b.pre_at)}` : `<span class="wa">未実施</span>`}</td>
    <td>${b.pre_at ? (b.inspection_ok ? `<span class="ok">✓</span>` : `<span class="wa">要確認</span>`) : "—"}</td>
    <td>${b.post_at ? `<span class="${b.post_alcohol > 0 ? "wa" : "ok"}">${Number(b.post_alcohol).toFixed(2)}</span>` : "—"}</td>
    <td>${(b.distance_m_today / 1000).toFixed(1)} km${b.locked_reason ? ` <span class="wa">ロック中</span>` : ""}</td></tr>`).join("");
}
$("board").addEventListener("click", e => { const r = e.target.closest("tr[data-v]"); if (r) $("chips").querySelector(`[data-v="${CSS.escape(r.dataset.v)}"]`)?.click(); });

let current = null;
$("alerts").addEventListener("click", e => {
  const b = e.target.closest("button[data-i]"); if (!b) return;
  current = alerts[+b.dataset.i];
  $("ctitle").textContent = current.title; $("cbody").textContent = current.body || "";
  $("cinstr").value = current.kind === "alcohol" ? "本日の運転禁止。帰宅を指示。" : current.kind === "speeding" ? "制限速度を守るよう指導。" : "確認済み。";
  $("cunlock").parentElement.hidden = current.kind !== "alcohol"; $("cunlock").checked = false;
  $("confirm").showModal();
});
$("ccancel").addEventListener("click", () => $("confirm").close());
$("cform").addEventListener("submit", async e => {
  e.preventDefault();
  try { await api.resolve(current, $("cinstr").value.trim(), $("cunlock").checked); $("confirm").close(); await loadToday(); }
  catch (err) { $("cbody").textContent = "保存できませんでした · Couldn't save: " + err.message; }
});

async function loadToday() {
  [board, alerts, tracks, speed] = await Promise.all([api.board(), api.alerts(), api.tracks(), api.speed()]);
  chips(); renderToday(); drawMap();
}

// ---------- other views ----------
async function loadVehicles() {
  const vs = await api.vehicles();
  const due = s => { if (!s) return "—"; const n = daysTo(s); return `<span class="${n <= 30 ? "wa" : ""}">${esc(s)}${n <= 30 ? ` · あと${n}日` : ""}</span>`; };
  $("vtable").tBodies[0].innerHTML = vs.map(v => `<tr><td><span style="display:inline-block;width:9px;height:9px;border-radius:50%;background:${esc(v.ink)};margin-right:6px"></span>${esc(v.name)}</td><td>${esc(v.plate)}</td><td>${due(v.shaken_due)}</td><td>${due(v.periodic_inspection_due)}</td><td>${due(v.insurance_due)}</td><td>${v.locked_reason ? `<span class="wa">ロック中 Locked</span>` : "運行可 OK"}</td></tr>`).join("");
}
let recs = [];
async function loadRecords() {
  recs = await api.records($("from").value, $("to").value);
  const kind = { pre: "乗車前", post: "乗車後" }, meth = { in_person: "対面", remote_video: "ビデオ", remote_phone: "電話" };
  $("rtable").tBodies[0].innerHTML = recs.map(r => `<tr><td>${esc(new Date(r.checked_at).toLocaleString("ja-JP", { month: "numeric", day: "numeric", hour: "2-digit", minute: "2-digit" }))}</td><td>${kind[r.kind]}</td><td>${esc(r.driver)}</td><td>${esc(r.vehicle)}</td><td>${meth[r.method] || esc(r.method)}</td><td class="${r.alcohol_mg_per_l > 0 ? "wa" : ""}">${Number(r.alcohol_mg_per_l).toFixed(2)}</td><td>${esc(r.confirmed || "")}</td><td>${esc(r.instruction || "")}</td></tr>`).join("") || `<tr><td colspan="8" class="empty">記録なし · No records in this range.</td></tr>`;
}
$("from").addEventListener("change", loadRecords); $("to").addEventListener("change", loadRecords);
$("csv").addEventListener("click", async () => {
  const head = ["日時", "種別", "ドライバー", "車両", "確認方法", "アルコール(mg/L)", "確認者", "指示事項"];
  const q = v => `"${String(v ?? "").replace(/"/g, '""')}"`;
  const csv = [head.map(q).join(",")].concat(recs.map(r => [new Date(r.checked_at).toLocaleString("ja-JP"), r.kind === "pre" ? "乗車前" : "乗車後", r.driver, r.vehicle, r.method, Number(r.alcohol_mg_per_l).toFixed(2), r.confirmed, r.instruction].map(q).join(","))).join("\n");
  try { await navigator.clipboard.writeText(csv); $("copied").textContent = `${recs.length}件をコピーしました · Copied`; }
  catch { $("copied").textContent = "コピーできませんでした · Copy blocked"; }
});
async function loadTeam() {
  const t = await api.team();
  const role = { driver: "ドライバー", manager: "管理者", admin: "管理者（オーナー）" };
  $("ttable").tBodies[0].innerHTML = t.map(m => `<tr><td>${esc(m.display_name)}</td><td>${role[m.role] || esc(m.role)}</td><td>${m.role === "driver" ? `<button class="ghost" data-u="${esc(m.user_id)}" data-r="manager">管理者にする · Make manager</button>` : m.role === "manager" ? `<button class="ghost" data-u="${esc(m.user_id)}" data-r="driver">ドライバーにする · Make driver</button>` : ""}</td></tr>`).join("");
}
$("ttable").addEventListener("click", async e => { const b = e.target.closest("button[data-u]"); if (!b) return; try { await api.setRole(b.dataset.u, b.dataset.r); loadTeam(); } catch (err) { alertErr(err); } });
$("vform").addEventListener("submit", async e => {
  e.preventDefault();
  const v = { name: $("vname").value.trim(), plate: $("vplate").value.trim() || null, shaken_due: $("vshaken").value || null, periodic_inspection_due: $("vperiodic").value || null };
  try { await api.addVehicle(v); e.target.reset(); loadVehicles(); } catch (err) { alertErr(err); }
});
function alertErr(err) { $("demo-note").hidden = false; $("demo-note").textContent = "エラー · Error: " + err.message; }

// ---------- routing ----------
const views = { today: loadToday, vehicles: loadVehicles, records: loadRecords, team: loadTeam };
function route() {
  const v = views[location.hash.slice(1)] ? location.hash.slice(1) : "today";
  document.querySelectorAll(".view").forEach(s => s.hidden = s.id !== "v-" + v);
  document.querySelectorAll("#tabs a").forEach(a => a.classList.toggle("on", a.dataset.v === v));
  views[v]().catch(err => console.error(err));
  if (v === "today" && map) setTimeout(() => map.resize(), 0);
}
addEventListener("hashchange", route);

function tick() { $("clock").textContent = new Date().toLocaleString("ja-JP", { month: "numeric", day: "numeric", weekday: "short", hour: "2-digit", minute: "2-digit" }); }

async function start() {
  const me = await api.me();
  $("office").textContent = me.office; $("user").textContent = me.name; $("invite").textContent = me.invite || "—";
  const to = new Date(), from = new Date(); from.setDate(from.getDate() - 30);
  $("from").value = localDay(from); $("to").value = localDay(to);
  makeMap(); route(); setTimeout(fit, 400);
  tick(); setInterval(tick, 30000);
  setInterval(() => { if (!location.hash || location.hash === "#today") loadToday(); }, 60000);
  if (live) sb.channel("alerts").on("postgres_changes", { event: "INSERT", schema: "public", table: "alerts" }, () => loadToday()).subscribe();
}

if (!live) { $("demo-note").hidden = false; start(); }
else {
  $("signout").hidden = false;
  $("signout").addEventListener("click", async () => { await sb.auth.signOut(); location.reload(); });
  sb.auth.getSession().then(({ data }) => data.session ? start() : $("login").showModal());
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
