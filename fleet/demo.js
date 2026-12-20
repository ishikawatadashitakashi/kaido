// Sample data for Kaidō Fleet when no server is connected. Everything here is made up.
window.KF_DEMO = (() => {
  const INKS = ["#2F5D8A", "#C8642B", "#4E8A5A"];
  const depot = [139.7286, 35.6197];
  let seed = 7;
  const rnd = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
  const today = new Date();
  const day = (h, m) => { const d = new Date(today); d.setHours(h, m, 0, 0); return d; };
  const plus = days => { const d = new Date(today); d.setDate(d.getDate() + days); return d.toISOString().slice(0, 10); };

  const names = ["田中 健", "鈴木 美咲", "高橋 翔", "伊藤 大輔", "渡辺 由美", "山本 拓也"];
  const members = [{ user_id: "m0", display_name: "佐藤 管理者", role: "manager" }]
    .concat(names.map((n, i) => ({ user_id: "d" + i, display_name: n, role: "driver" })));
  const vnum = [4, 7, 2, 11, 5, 9];
  const vehicles = vnum.map((n, i) => ({
    id: "v" + n, name: n + "号車", plate: `品川 480 あ ${10 + i * 7}-${30 + i * 9}`,
    ink: INKS[i % 3],
    shaken_due: plus([12, 140, 301, 45, 220, 88][i]),
    periodic_inspection_due: plus([60, 20, 160, 210, 9, 120][i]),
    insurance_due: plus([200, 90, 30, 260, 180, 320][i]),
    locked_reason: i === 1 ? "alcohol" : null
  }));

  // A van's day: leave the depot, wander the street grid, park a few minutes at each machine.
  function drive(i, start) {
    const pts = [];
    let [x, y] = depot, t = start.getTime(), heading = [0, 1, 2, 3][i % 4];
    const dirs = [[1, 0], [0, 1], [-1, 0], [0, -1]];
    const legs = i === 1 ? 0 : 26 + Math.floor(rnd() * 10);
    for (let k = 0; k < legs; k++) {
      if (rnd() < 0.45) heading = (heading + (rnd() < 0.5 ? 1 : 3)) % 4;
      const [dx, dy] = dirs[heading];
      const len = 4 + Math.floor(rnd() * 8);
      const fast = i === 0 && k === 9;
      for (let s = 0; s < len; s++) {
        const v = fast ? 70 + rnd() * 6 : 28 + rnd() * 18;
        const m = v / 3.6 * 10;
        x += dx * m / 90500 + (rnd() - .5) * 0.00003; y += dy * m / 111000 + (rnd() - .5) * 0.00003;
        t += 10000;
        pts.push({ t, lon: x, lat: y, v, over: fast });
      }
      if (k % 3 === 2) { t += (4 + rnd() * 6) * 60000; pts.push({ t, lon: x, lat: y, v: 0, stop: true }); }
      if (t > start.getTime() + 5.3 * 3600e3) break;
    }
    return pts;
  }
  const starts = [[7, 48], [7, 41], [8, 5], [7, 55], [8, 12], [7, 59]];
  const tracks = vehicles.map((v, i) => ({ vehicle_id: v.id, driver: names[i], ink: v.ink, points: drive(i, day(...starts[i])) }));

  const km = p => { let d = 0; for (let k = 1; k < p.length; k++) { const a = p[k - 1], b = p[k]; d += Math.hypot((b.lon - a.lon) * 90500, (b.lat - a.lat) * 111000); } return d; };
  const board = vehicles.map((v, i) => ({
    vehicle_id: v.id, vehicle: v.name, plate: v.plate, ink: v.ink, locked_reason: v.locked_reason,
    driver: i === 2 ? null : names[i],
    pre_at: i === 2 ? null : day(...starts[i]).toISOString(),
    pre_alcohol: i === 2 ? null : (i === 1 ? 0.08 : 0),
    inspection_ok: i !== 3,
    post_at: null, post_alcohol: null,
    distance_m_today: km(tracks[i].points)
  }));

  const sp = tracks[0].points.filter(p => p.over);
  const speed_events = sp.length ? [{ id: "s1", vehicle_id: "v4", path: sp.map(p => [p.lon, p.lat]), limit_kmh: 50, max_speed_kmh: Math.max(...sp.map(p => p.v)), started_at: new Date(sp[0].t).toISOString() }] : [];

  const alerts = [
    { id: "a1", kind: "alcohol", ref_id: "c1", vehicle_id: "v7", title: "7号車 鈴木 美咲 0.08 mg/L", body: "アルコール検知。管理者が確認し指示を記録するまで運転不可。 Alcohol detected; van locked until a manager records an instruction.", created_at: day(7, 41).toISOString() },
    { id: "a2", kind: "inspection", ref_id: "c4", vehicle_id: "v11", title: "11号車 点検で要確認", body: "左後輪 空気圧低め · Low tyre pressure, rear left", created_at: day(7, 56).toISOString() }
  ];
  if (speed_events.length) alerts.push({ id: "a3", kind: "speeding", ref_id: "s1", vehicle_id: "v4", title: `4号車 ${Math.round(speed_events[0].max_speed_kmh)} km/h（制限50）`, body: `${new Date(speed_events[0].started_at).toTimeString().slice(0, 5)}, ${sp.length * 10} s over`, created_at: speed_events[0].started_at });
  alerts.push({ id: "a4", kind: "due_date", vehicle_id: "v4", title: "4号車 車検まで12日", body: "Shaken due " + plus(12), created_at: day(6, 0).toISOString() });

  const checks = [];
  for (let d = 0; d < 20; d++) {
    vehicles.forEach((v, i) => {
      if (d === 0 && i === 2) return;
      const at = new Date(today); at.setDate(at.getDate() - d); at.setHours(7, 40 + i * 3, 0, 0);
      const pos = d === 0 && i === 1;
      checks.push({ checked_at: at.toISOString(), kind: "pre", driver: names[i], vehicle: v.name, method: i === 4 ? "remote_video" : "in_person", alcohol_mg_per_l: pos ? 0.08 : 0, confirmed: pos ? "" : "佐藤 管理者", instruction: pos ? "" : "異常なし" });
      if (d > 0) { const b = new Date(at); b.setHours(17, 5 + i * 4); checks.push({ checked_at: b.toISOString(), kind: "post", driver: names[i], vehicle: v.name, method: "in_person", alcohol_mg_per_l: 0, confirmed: "佐藤 管理者", instruction: "異常なし" }); }
    });
  }
  return { office: "品川営業所", invite: "KD7Q4M2X", me: "佐藤 管理者", members, vehicles, board, tracks, speed_events, alerts, checks, depot };
})();
