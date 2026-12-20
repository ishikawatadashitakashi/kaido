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
  const snap = fetch(dir + "demo.json").then(r => r.json());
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
      const n = (s.rpc[key("nearby_vans", { p_job: args.p_job })] || []).find(x => x.vehicle_id === args.p_vehicle);
      const list = Object.keys(s.rpc).filter(x => x.startsWith("day_jobs|")).map(x => s.rpc[x]).find(l => (l || []).some(j => j.id === args.p_job));
      const j = list && list.find(j => j.id === args.p_job);
      if (!n || !j) return { data: null, error: NO };
      Object.assign(j, { vehicle_id: n.vehicle_id, vehicle: n.vehicle, ink: n.ink, driver: n.driver, status: "assigned", assigned_at: new Date().toISOString() });
      if (j.kind === "emergency") j.window_start = n.eta;
      return { data: { vehicle: n.vehicle, driver: n.driver }, error: null };
    }
    // 速度超過のルール can be changed in the demo too (kept until the page reloads)
    if (name === "speed_rule") return { data: { ...(s.speedRule ||= { margin_kmh: 10, min_seconds: 10 }) }, error: null };
    if (name === "set_speed_rule") { s.speedRule = { margin_kmh: args.p_margin_kmh, min_seconds: args.p_min_seconds }; return { data: { ...s.speedRule }, error: null }; }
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
