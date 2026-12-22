// 体験モード: shows a saved sample company without an account. Nothing is sent to the server and nothing is saved.
// Loaded before app.js. It freezes the clock at the moment the sample was taken (a Saturday evening),
// and gives app.js a read-only stand-in for the Supabase client.
(() => {
  if (new URLSearchParams(location.search).has("demo")) sessionStorage.setItem("kfDemo", "1");
  if (sessionStorage.getItem("kfDemo") !== "1") return;
  const BASE = Date.parse("2026-12-18T10:40:00+09:00"), t0 = Date.now(), Real = Date;
  class Frozen extends Real {
    constructor(...a) { if (a.length) super(...a); else super(BASE + (Real.now() - t0)); }
    static now() { return BASE + (Real.now() - t0); }
  }
  window.Date = Frozen;

  const dir = document.currentScript.src.replace(/[^/]*$/, "");
  const snap = fetch(dir + "demo.json?v=2").then(r => r.json()).then(s => {
    // Inspections coming due: 22 sites seen lately for repairs only, so 点検の予定を組む has something to plan.
    const at = new Map(), insp = new Set();
    for (const q in s.rpc) if (q.startsWith("day_jobs|")) for (const j of s.rpc[q] || []) { if (j.lat) at.set(j.location_id, [j.lon, j.lat]); if (j.kind === "inspection") insp.add(j.location_id); }
    s.pos = at; s.tables.locations = [...at].map(([id, coordinates]) => ({ id, kind: "x", position: { coordinates } }));
    (s.rpc["site_list|{}"] || []).filter(x => at.has(x.id) && !insp.has(x.id)).slice(0, 22).forEach((x, i) => { x.next = new Date(BASE + (i * 7 % 36 - 8) * 864e5).toISOString(); });
    // The coming days, partly planned: [visits, still without a van]. Each van works through sites close to each other.
    const due = new Set((s.rpc["site_list|{}"] || []).filter(x => Date.parse(x.next) < BASE + 30 * 864e5).map(x => x.id)), book = new Map((s.rpc["site_list|{}"] || []).map(x => [x.id, x]));
    let pool = [...at.keys()].filter(id => book.has(id) && !due.has(id));
    const board = (s.rpc['day_board|{"p_day":"2026-12-18"}'] || []).filter(v => !v.locked_reason && !v.rest && v.driver), W = [["inspection", "定期点検"], ["inspection", "定期点検"], ["cleaning", "フィルター洗浄"], ["inspection", "定期点検"], ["repair", "異音がする"], ["inspection", "定期点検"], ["install", "製氷機の入れ替え"], ["repair", "冷えが弱い"]];
    const JA = { inspection: "定期点検", cleaning: "洗浄", repair: "修理", install: "設置" }, SLOT = [9, 10, 11, 13, 14, 15, 16], DAY = [[9, 11, 14], [9, 10, 13, 15], [10, 13], [9, 10, 11, 14, 16], [10, 11, 14, 15], [9, 13, 16], [11, 13, 14]], far = (a, b) => Math.hypot((at.get(a)[0] - at.get(b)[0]) * 0.81, at.get(a)[1] - at.get(b)[1]);
    [["2026-12-19", 12, 3], ["2026-12-21", 37, 6], ["2026-12-22", 28, 9], ["2026-12-23", 16, 5], ["2026-12-24", 9, 4]].forEach(([d, n, open], di) => {
      const list = s.rpc["day_jobs|" + JSON.stringify({ p_day: d })] ||= [], plan = [];
      for (let k = 0; plan.length < n - open && k < board.length; k++) DAY[(k * 3 + di) % DAY.length].forEach((h, x, a) => plan.length < n - open && plan.push({ v: board[(k + di * 2) % board.length], h, first: !x, gap: (a[x + 1] || 18) - h }));
      let here = null, vi = -1;
      for (let i = 0; i < n && pool.length; i++) {
        const p = plan[i], free = !p;
        if (free || p.first) { vi++; here = pool[(vi * 37 + di * 11) % pool.length]; } else here = pool.reduce((b, x) => far(x, here) < far(b, here) ? x : b);
        pool = pool.filter(x => x !== here);
        const x = book.get(here), v = free ? null : p.v, w = W[(i * 3 + di) % W.length], [kind, title] = !free && p.gap < 2 && ["install", "repair"].includes(w[0]) ? W[0] : w, h = free ? SLOT[(i * 2 + di) % 7] : p.h, ws = new Date(Date.parse(d + "T00:00:00+09:00") + h * 36e5).toISOString(), we = new Date(Date.parse(ws) + 36e5).toISOString();
        list.push({ id: `next${di}-${i}`, kind, kind_ja: JA[kind], priority: "scheduled", title, status: v ? "assigned" : "open", window_start: ws, window_end: we, start: ws, due_at: we, created_at: "2026-12-15T01:00:00Z", est_min: 50, vehicle_id: v?.vehicle_id ?? null, vehicle: v?.vehicle ?? null, ink: v?.ink ?? null, driver: v?.driver ?? null, location_id: here, site: x.name, address: x.address, customer: x.customer, lon: at.get(here)[0], lat: at.get(here)[1], sla: "ok" });
        if (kind === "inspection") { x.next = ws; x.next_booked = true; }
      }
    });
    return s;
  });
  const NO = { message: "体験モードのため保存されません。" };
  const READS = { day_board: [], day_speed_events: [], van_stats: [], van_days: [], park_spots: [], route_plans_list: [], check_records: [],
    compliance_due: [], pending_checks: [], missing_post_checks: [], record_book: [], incident_list: [], route_plan_detail: null,
    detector_uses: 0, raise_missing_post_alerts: 0, my_depot: null };
  const key = (n, a) => n + "|" + JSON.stringify(Object.fromEntries(Object.entries(a || {}).sort()));
  const clone = v => v == null ? v : JSON.parse(JSON.stringify(v));

  async function tracks(day) {
    const r = await fetch(dir + "t/" + day + ".json"); if (!r.ok) return [];
    return (await r.json()).map(({ p, ...t }) => {
      const points = []; let tm = 0, lo = 0, la = 0;
      for (let i = 0; i < p.length; i += 4) { tm += p[i]; lo += p[i + 1]; la += p[i + 2]; points.push([tm * 1000, lo / 1e5, la / 1e5, p[i + 3]]); }
      return { ...t, points };
    });
  }
  async function rpc(name, args) {
    if (name === "day_tracks") return { data: await tracks(args.p_day), error: null };
    const s = await snap, k = key(name, args);
    // 手配 works in the demo: the van takes the job on screen (kept only until the page reloads)
    if (name === "assign_job") {
      const n = (s.rpc[key("nearby_vans", { p_job: args.p_job })] || []).find(x => x.vehicle_id === args.p_vehicle) || ((await rpc("vans_for_job", { p_job: args.p_job })).data || []).find(x => x.vehicle_id === args.p_vehicle);
      const list = Object.keys(s.rpc).filter(x => x.startsWith("day_jobs|")).map(x => s.rpc[x]).find(l => (l || []).some(j => j.id === args.p_job));
      const j = list && list.find(j => j.id === args.p_job);
      if (!n || !j) return { data: null, error: NO };
      Object.assign(j, { vehicle_id: n.vehicle_id, vehicle: n.vehicle, ink: n.ink, driver: n.driver, status: "assigned", assigned_at: new Date().toISOString() });
      if (j.kind === "emergency") j.window_start = n.eta || j.window_start;
      return { data: { vehicle: n.vehicle, driver: n.driver }, error: null };
    }
    // 速度超過のルール can be changed in the demo too (kept until the page reloads)
    if (name === "speed_rule") return { data: { ...(s.speedRule ||= { margin_kmh: 10, min_seconds: 10 }) }, error: null };
    if (name === "set_speed_rule") { s.speedRule = { margin_kmh: args.p_margin_kmh, min_seconds: args.p_min_seconds }; return { data: { ...s.speedRule }, error: null }; }
    // Round 15: 点呼の目安, licences, 一斉指示 (sample values, kept until the page reloads)
    if (name === "check_rule") return { data: { ...(s.checkRule ||= { confirm_window_min: 30, remind_after_min: 30, escalate_after_min: 30, post_check_by: "22:00", location_keep_days: 365 }) }, error: null };
    if (name === "set_check_rule") { const r = s.checkRule ||= {}; Object.assign(r, { confirm_window_min: args.p_minutes ?? r.confirm_window_min, remind_after_min: args.p_remind ?? r.remind_after_min, escalate_after_min: args.p_escalate ?? r.escalate_after_min, post_check_by: args.p_post_by ?? r.post_check_by, location_keep_days: args.p_keep_days ?? r.location_keep_days }); return { data: { ...r }, error: null }; }
    if (name === "team_licences") {
      if (!s.licences) {
        const add = (d, n) => new Date(Date.parse(d) + n * 864e5).toISOString().slice(0, 10), today = "2026-12-18";
        s.licences = (s.tables.members || []).filter(m => m.active !== false).map((m, i) => {
          const days = m.display_name === "山田 陽介" ? 21 : m.display_name === "吉田 誠" ? null : 200 + i * 97;
          return { user_id: m.user_id, name: m.display_name, role: m.role, number_last4: days == null ? null : String(1000 + i * 731).slice(-4), class: days == null ? null : m.role === "driver" ? "準中型" : "普通",
            expires_on: days == null ? null : add(today, days), days_left: days, checked_on: days == null ? null : i === 3 ? "2025-10-02" : "2026-04-01", checked_name: "佐藤 一郎",
            status: days == null ? "missing" : days < 0 ? "expired" : days <= 30 ? "soon" : "ok", check_old: i === 3 };
        });
      }
      return { data: clone(s.licences), error: null };
    }
    if (name === "set_licence") { const l = (s.licences || []).find(x => x.user_id === args.p_user); if (l) { const dl = Math.round((Date.parse(args.p_expires) - BASE) / 864e5); Object.assign(l, { class: args.p_class, expires_on: args.p_expires, checked_on: args.p_checked, days_left: dl, status: dl < 0 ? "expired" : dl <= 30 ? "soon" : "ok", check_old: false, number_last4: args.p_number ? String(args.p_number).slice(-4) : l.number_last4 }); } return { data: null, error: null }; }
    // Round 19: 到着予定リンク. The demo opens the sample customer page.
    // Round 33: 指導記録, 勤務時間, 機器の履歴
    const T = s.trainings ||= (() => { const ds = s.tables.members.filter(m => m.role === "driver"), at = f => ds.filter(f).map(m => ({ user_id: m.user_id, name: m.display_name }));
      return [{ id: "t2", held_on: "2026-12-07", topic: "冬道の運転と車間距離", note: "凍結しやすい橋と日陰、チェーンの付け方を確認。", attendees: at((_, i) => i !== 6 && i !== 10), created_name: "佐藤 一郎", alerts: 0 },
        { id: "t1", held_on: "2026-11-24", topic: "個別指導：速度超過 64 km/h（制限 50 km/h）", note: "制限速度の遵守を指導。次の訪問に遅れるときは事務所へ電話する。", attendees: at(m => m.display_name === "田中 健"), created_name: "高橋 誠", alerts: 1 }]; })();
    if (name === "training_list") return { data: clone(T), error: null };
    if (name === "add_training") { T.unshift({ id: "t" + Date.now(), held_on: args.p_held, topic: args.p_topic, note: args.p_note, attendees: s.tables.members.filter(m => args.p_attendees.includes(m.user_id)).map(m => ({ user_id: m.user_id, name: m.display_name })), created_name: "佐藤 一郎", alerts: 0 }); T.sort((a, z) => a.held_on < z.held_on ? 1 : a.held_on > z.held_on ? -1 : 0); return { data: "ok", error: null }; }
    if (name === "coach_alert" || name === "resolve_alert") {
      const a = s.tables.alerts.find(x => x.id === (args.p_alert || args.alert_id)); if (!a) return { data: null, error: NO };
      a.resolved_at = new Date().toISOString();
      if (name === "coach_alert") { const m = s.tables.members.find(x => x.user_id === a.driver_id); T.unshift({ id: "t" + Date.now(), held_on: "2026-12-18", topic: "個別指導：" + a.title, note: args.p_note, attendees: m ? [{ user_id: m.user_id, name: m.display_name }] : [], created_name: "佐藤 一郎", alerts: 1 }); }
      return { data: "ok", error: null };
    }
    if (name === "hours_month") {
      // Sample figures that follow each person's own visits and driving in the sample month.
      const p = args.p_month.slice(0, 7), n = p === "2026-12" ? 15 : p === "2026-11" ? 22 : 0;
      if (!n) return { data: [], error: null };
      const st = s.rpc[Object.keys(s.rpc).find(x => x.startsWith("service_stats|"))].by_person || [], r1 = x => Math.round(x * 10) / 10;
      return { error: null, data: st.map((v, i) => { const span = 9.1 + (+v.site_h + +v.drive_h) / 24 * .12 + (i * 7 % 5) * .17, over = n * Math.max(0, span - 9), y = over + (i * 13 % 7) * 9 + 60, id = s.tables.members.find(m => m.display_name === v.name)?.user_id;
        return { user_id: id, name: v.name, days: n, drive_h: r1(v.drive_h * n / 24), site_h: r1(v.site_h * n / 24), span_h: r1(span * n), break_h: n, days_left_out: v.name === "中村 亮" ? 1 : 0, work_h: r1((span - 1) * n), over_h: r1(over), over_year_h: r1(y), warn: over >= 45 ? "月45時間を超えています（目安）" : over >= 36 ? "月45時間に近づいています（目安）" : null }; }).sort((a, z) => z.over_h - a.over_h) };
    }
    if (name === "equipment_history") {
      for (const q in s.rpc) if (q.startsWith("site_detail|")) { const e = s.rpc[q].equipment.find(x => x.id === args.p_equipment);
        if (e) return { data: { ...e, jobs: s.rpc[q].visits.filter(v => v.equipment === e.kind && ["done", "parts"].includes(v.status)).map(v => ({ at: v.finished_at || v.at, kind_ja: v.kind_ja, title: v.title, status: v.status, note: v.note, parts: v.parts, driver: v.driver })) }, error: null }; }
      return { data: null, error: NO };
    }
    // Cycle 2: 日報の確認 (two waiting and one missing, kept until the page reloads)
    if (name === "report_inbox" || name === "approve_reports") {
      const I = s.inbox ||= (() => { const vs = s.tables.vehicles, ds = s.tables.members.filter(m => m.role === "driver"), row = (i, o) => ({ driver_id: ds[i].user_id, driver: ds[i].display_name, vehicle_id: vs[i].id, vehicle: vs[i].name, ink: vs[i].ink, ...o });
        return [row(2, { status: "waiting", report_id: "r1", day: "2026-12-17", out_at: "2026-12-16T23:12:00Z", back_at: "2026-12-17T08:41:00Z", distance_m: 48200, stop_count: 5, note: "左後ろのタイヤが減っています。次の点検で交換をお願いします。", odometer_km: 48213, prev_odometer_km: 48165, submitted_at: "2026-12-17T08:55:00Z" }),
          row(4, { status: "waiting", report_id: "r2", day: "2026-12-17", out_at: "2026-12-16T23:20:00Z", back_at: "2026-12-17T09:02:00Z", distance_m: 36900, stop_count: 4, note: null, odometer_km: 61540, prev_odometer_km: 61503, submitted_at: "2026-12-17T09:10:00Z" }),
          row(5, { status: "missing", report_id: null, day: "2026-12-16", out_at: "2026-12-15T23:15:00Z", back_at: "2026-12-16T08:30:00Z", distance_m: 41700 })]; })();
      if (name === "report_inbox") return { data: clone(I), error: null };
      const n = I.filter(r => args.p_ids.includes(r.report_id)).length; s.inbox = I.filter(r => !args.p_ids.includes(r.report_id)); return { data: n, error: null };
    }
    // Cycle 4: change a visit, has the driver seen it, invite several people
    if (name === "update_job") {
      const lists = Object.keys(s.rpc).filter(x => x.startsWith("day_jobs|")).map(x => s.rpc[x]).filter(Boolean), l = lists.find(l => l.some(j => j.id === args.p_job)), j = l?.find(j => j.id === args.p_job);
      if (!j) return { data: null, error: NO };
      let eq = null; for (const q in s.rpc) if (q.startsWith("site_detail|")) eq ||= (s.rpc[q]?.equipment || []).find(x => x.id === args.p_equipment);
      const day = t => new Date(Date.parse(t) + 9 * 36e5).toISOString().slice(0, 10), was = day(j.window_start || j.created_at);
      Object.assign(j, { title: args.p_title, equipment: eq?.kind ?? null, model: eq?.model ?? null });
      if (args.p_window_start) Object.assign(j, { window_start: args.p_window_start, window_end: args.p_window_end, start: args.p_window_start, due_at: args.p_window_end, sla: "ok" });
      const now = day(j.window_start || j.created_at);
      if (now !== was) { l.splice(l.indexOf(j), 1); const k2 = key("day_jobs", { p_day: now }); (s.rpc[k2] ||= []).push(j); }
      const clash = !j.vehicle_id ? [] : lists.flat().filter(o => o.id !== j.id && o.vehicle_id === j.vehicle_id && ["assigned", "on_site"].includes(o.status) && o.window_start < j.window_end && o.window_end > j.window_start).map(o => ({ site: o.site, start: o.window_start }));
      (s.seen ||= {})[j.id] = { sent_at: new Date().toISOString(), seen_at: null };
      return { data: { day: now, clash }, error: null };
    }
    if (name === "add_site") {
      const r = args.p, id = "new" + Date.now(); s.pos.set(id, [139.7300, 35.6197]);
      (s.rpc["site_list|{}"] ||= []).push({ id, name: r.name, code: r.code, kind: r.kind, customer: r.customer, address: r.address, equipment: 0, visits: 0, last: null, next: new Date(BASE + 91 * 864e5).toISOString(), next_booked: false, repairs_90d: 0 });
      s.rpc[key("site_detail", { p_location: id })] = { id, name: r.name, kind: r.kind, customer: r.customer, address: r.address, phone: r.phone, open_hours: r.hours, access_note: r.note, equipment: [], visits: [] };
      return { data: id, error: null };
    }
    if (name === "create_job") {
      const x = (s.rpc["site_list|{}"] || []).find(q => q.id === args.p_location), now = new Date(), H = 36e5, id = "job" + Date.now(), pos = s.pos.get(x?.id); if (!x) return { data: null, error: NO };
      const ws = args.p_window_start, today = new Date(BASE + 9 * H).toISOString().slice(0, 10), d = ws ? new Date(Date.parse(ws) + 9 * H).toISOString().slice(0, 10) : today, next = new Date(BASE + 33 * H).toISOString().slice(0, 10);
      const due = args.p_window_end || (args.p_priority === "emergency" ? new Date(+now + 4 * H).toISOString() : `${args.p_priority === "next_day" ? next : today}T17:00:00+09:00`);
      const eq = (s.rpc[key("site_detail", { p_location: x.id })]?.equipment || []).find(e => e.id === args.p_equipment);
      (s.rpc[key("day_jobs", { p_day: d })] ||= []).push({ id, kind: args.p_kind, kind_ja: { emergency: "緊急修理", repair: "修理", inspection: "定期点検", delivery: "部品納品", install: "設置", cleaning: "洗浄" }[args.p_kind], priority: args.p_priority, title: args.p_title, status: "open", window_start: ws, window_end: args.p_window_end, start: ws || now.toISOString(), due_at: due, created_at: now.toISOString(), est_min: 60, vehicle_id: null, vehicle: null, ink: null, driver: null, location_id: x.id, site: x.name, address: x.address, customer: x.customer, equipment: eq?.kind, model: eq?.model, lon: pos?.[0], lat: pos?.[1], sla: "ok" });
      // the vans of another visit today, measured again from this site
      const near = s.rpc[Object.keys(s.rpc).find(q => q.startsWith("nearby_vans|") && s.rpc[q]?.length)] || [];
      s.rpc[key("nearby_vans", { p_job: id })] = near.map(v => { const km = pos && v.lon ? Math.round(Math.hypot((v.lon - pos[0]) * 0.81, v.lat - pos[1]) * 111 * 13.5) / 10 : v.km, m = Math.max(3, Math.round(km / 18 * 60)); return { ...v, km, drive_min: m, eta_min: m + (v.wait_min || 0), eta: new Date(+now + (m + (v.wait_min || 0)) * 6e4).toISOString() }; }).sort((a, b) => a.eta_min - b.eta_min);
      return { data: id, error: null };
    }
    if (name === "assign_day") {
      const l = s.rpc[key("day_jobs", { p_day: args.p_day })] || [], assigned = [], left = [], undo = [];
      for (const j of l.filter(x => x.status === "open")) {
        const v = ((await rpc("vans_for_job", { p_job: j.id })).data || []).filter(x => !x.clash && x.driver).sort((a, b) => (a.km ?? 4) + a.n * 1.5 - (b.km ?? 4) - b.n * 1.5)[0];
        if (!v) { left.push({ id: j.id, site: j.site, start: j.window_start }); continue; }
        undo.push([j, { vehicle_id: j.vehicle_id, vehicle: j.vehicle, ink: j.ink, driver: j.driver, status: "open" }]);
        Object.assign(j, { vehicle_id: v.vehicle_id, vehicle: v.vehicle, ink: v.ink, driver: v.driver, status: "assigned" });
        assigned.push({ id: j.id, vehicle_id: v.vehicle_id, site: j.site, title: j.title, start: j.window_start, end: j.window_end, vehicle: v.vehicle, ink: v.ink, driver: v.driver });
      }
      if (!args.p_save) undo.forEach(([j, o]) => Object.assign(j, o));
      return { data: { day: args.p_day, assigned, left }, error: null };
    }
    if (name === "job_days") {
      const out = []; for (let i = 0; i < args.p_days; i++) { const d = new Date(Date.parse(args.p_from + "T00:00:00Z") + i * 864e5).toISOString().slice(0, 10), l = (s.rpc[key("day_jobs", { p_day: d })] || []).filter(j => j.status !== "cancelled"); out.push({ day: d, n: l.length, open: l.filter(j => j.status === "open").length }); }
      return { data: out, error: null };
    }
    if (name === "vans_for_job") {
      const l = Object.keys(s.rpc).filter(x => x.startsWith("day_jobs|")).map(x => s.rpc[x] || []).find(l => l.some(j => j.id === args.p_job)) || [], j = l.find(x => x.id === args.p_job), drv = new Map();
      for (const q in s.rpc) if (q.startsWith("day_jobs|")) for (const x of s.rpc[q] || []) if (x.driver && !drv.has(x.vehicle_id)) drv.set(x.vehicle_id, x.driver);
      const rows = s.tables.vehicles.filter(v => !v.locked_reason && !v.retired_on).map(v => { const o = l.filter(x => x.vehicle_id === v.id && x.id !== j.id && x.status !== "cancelled"), c = o.find(x => x.window_start < j.window_end && x.window_end > j.window_start), ks = o.filter(x => x.lat && j.lat).map(x => Math.hypot((x.lon - j.lon) * 0.81, x.lat - j.lat) * 111);
        return { vehicle_id: v.id, vehicle: v.name, ink: v.ink, driver: drv.get(v.id) || null, n: o.length, first: o.map(x => x.window_start).sort()[0] || null, last: o.map(x => x.window_end).sort().at(-1) || null, clash: c?.site || null, km: ks.length ? Math.round(Math.min(...ks) * 10) / 10 : null }; });
      return { data: rows.sort((a, b) => !!a.clash - !!b.clash || (a.km ?? 1e9) - (b.km ?? 1e9) || a.n - b.n), error: null };
    }
    if (name === "plan_inspections") {
      const left = (s.rpc["site_list|{}"] || []).filter(x => args.p_sites.includes(x.id)), ss = [], kms = [], km = (a, b) => a && b ? Math.hypot((a[0] - b[0]) * 0.81, a[1] - b[1]) * 111 : 2;
      for (let here = [139.7300, 35.6197]; left.length;) { left.sort((a, b) => km(here, s.pos.get(a.id)) - km(here, s.pos.get(b.id))); const x = left.shift(), p = s.pos.get(x.id); kms.push(Math.round(km(here, p) * 10) / 10); ss.push(x); here = p || here; }
      let t = Date.parse(`${args.p_day}T${args.p_start.slice(0, 5)}:00+09:00`); const v = s.tables.vehicles.find(x => x.id === args.p_vehicle), late = Date.parse(`${args.p_day}T18:00:00+09:00`);
      const visits = ss.map((x, i) => { const r = { id: x.id, job: `pl${t}${i}`, site: x.name, address: x.address, open_hours: null, start: new Date(t).toISOString(), end: new Date(t + 36e5).toISOString(), km: kms[i], late: t + 3e6 > late }; t += 36e5 + Math.max(0, Math.round((kms[i + 1] || 0) * 4.5 / 10) - 1) * 6e5;
        if (new Date(t + 9 * 36e5).getUTCHours() === 12) t += 36e5; return r; });
      if (args.p_save) {
        const b = (s.rpc[Object.keys(s.rpc).find(x => x.startsWith("board"))] || []).find(x => x.vehicle_id === args.p_vehicle || x.id === args.p_vehicle), l = s.rpc[key("day_jobs", { p_day: args.p_day })] ||= [];
        for (const r of visits) { const x = ss.find(q => q.id === r.id); x.next_booked = true; x.next = r.start;
          l.push({ id: r.job, kind: "inspection", kind_ja: "定期点検", priority: "scheduled", title: "定期点検", status: v ? "assigned" : "open", window_start: r.start, window_end: r.end, start: r.start, due_at: r.end, created_at: new Date().toISOString(), est_min: 50, vehicle_id: v?.id ?? null, vehicle: v?.name ?? null, ink: v?.ink ?? null, driver: b?.driver ?? ((await rpc("vans_for_job", { p_job: s.rpc["day_jobs|{\"p_day\":\"2026-12-18\"}"][0].id })).data || []).find(q => q.vehicle_id === args.p_vehicle)?.driver ?? null, location_id: x.id, site: x.name, address: x.address, lon: s.pos.get(x.id)?.[0], lat: s.pos.get(x.id)?.[1], sla: "ok" }); }
      }
      return { data: { day: args.p_day, visits, moved: 0, holiday: false }, error: null };
    }
    if (name === "job_seen") return { data: clone((s.seen ||= {})[args.p_job] ?? null), error: null };
    if (name === "create_invites") return { data: args.p_names.map((n, i) => ({ name: n, code: "DEMO" + String(i + 1).padStart(2, "0") })), error: null };
    if (name === "share_job") return { data: "demo", error: null };
    if (name === "driver_day_status") return { data: [], error: null };
    if (name === "instruction_list") return { data: clone(s.instr ||= [{ id: "i1", body: "本日は路面凍結のおそれがあります。橋の上と日陰は速度を落としてください。", created_at: "2026-12-17T22:45:00Z", created_name: "佐藤 一郎", total: 12, acked: 10, acks: [], waiting: [{ user_id: "a", name: "中村 亮" }, { user_id: "b", name: "山田 陽介" }] }]), error: null };
    if (name === "send_instruction") { (s.instr ||= []).unshift({ id: "i" + Date.now(), body: args.p_text, created_at: new Date().toISOString(), created_name: "佐藤 一郎", total: args.p_targets ? args.p_targets.length : 12, acked: 0, acks: [], waiting: [] }); return { data: "ok", error: null }; }
    if (name === "compliance_due" && !s.compDone) { s.compDone = true; (s.rpc[k] ||= []).push({ kind: "免許", name: "山田 陽介", due: "2027-01-08", note: "運転免許の更新" }); }
    if (k in s.rpc) return { data: clone(s.rpc[k]), error: null };
    if (name in READS) return { data: clone(READS[name]), error: null };
    return { data: null, error: NO };
  }
  function from(table) {
    let write = false, single = false, head = false, ord = null, lim = null; const f = [];
    const b = {
      select(_c, o) { if (o && o.head) head = true; return b; },
      insert() { write = true; return b; }, update() { write = true; return b; }, upsert() { write = true; return b; }, delete() { write = true; return b; },
      eq(c, v) { f.push(r => r[c] === v); return b; }, neq(c, v) { f.push(r => r[c] !== v); return b; },
      is(c, v) { f.push(r => (r[c] ?? null) === v); return b; }, in(c, v) { f.push(r => v.includes(r[c])); return b; },
      gte(c, v) { f.push(r => r[c] >= v); return b; }, lte(c, v) { f.push(r => r[c] <= v); return b; },
      gt(c, v) { f.push(r => r[c] > v); return b; }, lt(c, v) { f.push(r => r[c] < v); return b; },
      order(c, o) { ord = [c, !o || o.ascending !== false]; return b; }, limit(n) { lim = n; return b; },
      single() { single = true; return b; }, maybeSingle() { single = true; return b; },
      async run() {
        if (write) return { data: null, error: NO };
        let rows = clone((await snap).tables[table] || []).filter(r => f.every(t => t(r)));
        if (ord) rows.sort((a, z) => (a[ord[0]] > z[ord[0]] ? 1 : a[ord[0]] < z[ord[0]] ? -1 : 0) * (ord[1] ? 1 : -1));
        if (lim != null) rows = rows.slice(0, lim);
        if (head) return { data: null, count: rows.length, error: null };
        return single ? { data: rows[0] ?? null, error: rows.length ? null : { message: "not found" } } : { data: rows, error: null };
      },
      then(ok, bad) { return b.run().then(ok, bad); }
    };
    return b;
  }
  const user = async () => ({ id: (await snap).uid });
  window.KF_DEMO_CLIENT = {
    rpc, from,
    auth: {
      getSession: async () => ({ data: { session: { user: await user() } } }),
      getUser: async () => ({ data: { user: await user() } }),
      signOut: async () => { sessionStorage.removeItem("kfDemo"); },
      onAuthStateChange: () => ({ data: { subscription: { unsubscribe() {} } } })
    },
    channel: () => ({ on() { return this; }, subscribe() { return this; } }),
    storage: { from: () => ({ createSignedUrl: async () => ({ data: null, error: NO }), upload: async () => ({ error: NO }) }) }
  };
})();
