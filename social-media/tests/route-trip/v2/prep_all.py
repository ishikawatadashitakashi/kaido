#!/usr/bin/env python3
"""Build route + map data for the 5 route-trip variants. Usage: prep_all.py <variant|all> <outdir>"""
import json, heapq, math, sys, random
D = '/tmp/map/data/'
def load(f): return json.load(open(D + f))

def hav(a, b):
    R = 3958.8; r = math.pi / 180
    la1, la2 = a[1] * r, b[1] * r; dl = (b[0] - a[0]) * r
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin(dl / 2) ** 2
    return 2 * R * math.asin(min(1, math.sqrt(h)))

def dp(pts, tol):
    if len(pts) < 4 or tol <= 0: return pts
    keep = [False] * len(pts); keep[0] = keep[-1] = True
    st = [(0, len(pts) - 1)]
    while st:
        i, j = st.pop()
        ax, ay = pts[i]; bx, by = pts[j]; dx, dy = bx - ax, by - ay; L = dx * dx + dy * dy
        best, bi = -1, -1
        for k in range(i + 1, j):
            px, py = pts[k]
            if L == 0: d = (px - ax) ** 2 + (py - ay) ** 2
            else:
                t = max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / L))
                d = (px - ax - t * dx) ** 2 + (py - ay - t * dy) ** 2
            if d > best: best, bi = d, k
        if best > tol * tol:
            keep[bi] = True; st += [(i, bi), (bi, j)]
    return [p for p, k in zip(pts, keep) if k]

# ---------- road graph (built once, world) ----------
_G = None
def graph():
    global _G
    if _G: return _G
    G = {}
    key = lambda p: (round(p[0], 3), round(p[1], 3))
    for f in load('ne_10m_roads.geojson')['features']:
        g = f['geometry']
        if not g or f['properties'].get('featurecla') == 'Ferry': continue
        cs = g['coordinates'] if g['type'] == 'MultiLineString' else [g['coordinates']]
        for c in cs:
            for a, b in zip(c, c[1:]):
                ka, kb = key(a), key(b); w = hav(a, b)
                G.setdefault(ka, []).append((kb, w)); G.setdefault(kb, []).append((ka, w))
    grid = {}
    for k in G: grid.setdefault((int(k[0] * 20), int(k[1] * 20)), []).append(k)
    for k in list(G):
        if len(G[k]) > 1: continue
        gx, gy = int(k[0] * 20), int(k[1] * 20)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for o in grid.get((gx + dx, gy + dy), []):
                    if o != k:
                        w = hav(k, o)
                        if w < 4: G[k].append((o, w)); G[o].append((k, w))
    _G = (G, grid)
    return _G

def nearest(p):
    G, grid = graph(); gx, gy = int(p[0] * 20), int(p[1] * 20)
    for rad in range(1, 60):
        c = [k for dx in range(-rad, rad + 1) for dy in range(-rad, rad + 1) for k in grid.get((gx + dx, gy + dy), [])]
        if c: return min(c, key=lambda k: (k[0] - p[0]) ** 2 + (k[1] - p[1]) ** 2)
    return None

def shortest(a, b):
    G, _ = graph(); s, t = nearest(a), nearest(b)
    if s is None or t is None: return None
    dist = {s: 0}; prev = {}; pq = [(0, s)]
    crow = hav(a, b)
    while pq:
        dd, u = heapq.heappop(pq)
        if u == t: break
        if dd > dist[u] or dd > crow * 3 + 300: continue
        for v, w in G[u]:
            nd = dd + w
            if nd < dist.get(v, 1e18): dist[v] = nd; prev[v] = u; heapq.heappush(pq, (nd, v))
    if t not in dist: return None
    path = [t]
    while path[-1] != s: path.append(prev[path[-1]])
    path = path[::-1]
    if dist[t] > crow * 2.2 + 60: return None
    return [list(p) for p in path]

random.seed(4)
def straight(a, b, wob=True):
    L = hav(a, b); n = max(8, int(L / 6))
    dx, dy = b[0] - a[0], b[1] - a[1]; ln = math.hypot(dx, dy) or 1; px, py = -dy / ln, dx / ln
    amp = 0 if not wob else min(0.5, L / 400)
    ph = [random.uniform(0, 6.28) for _ in range(3)]
    out = []
    for i in range(n + 1):
        u = i / n; env = math.sin(math.pi * u)
        o = amp * env * (0.6 * math.sin(u * 12.57 + ph[0]) + 0.3 * math.sin(u * 31.4 + ph[1]) + 0.12 * math.sin(u * 81.7 + ph[2]))
        out.append([a[0] + dx * u + px * o, a[1] + dy * u + py * o])
    return out

def build_route(stops, flip=False):
    """stops: list of (lon,lat) or ('w',(lon,lat)) water / ('x',(lon,lat)) off-road. Returns points + list of off-road mile ranges."""
    route = []; gaps = []
    def addseg(seg, kind):
        nonlocal route
        start = len(route) - 1 if route else 0
        route += seg if not route else seg[1:]
        if kind not in ('r', 'a'): gaps.append((start, len(route) - 1, kind))
    prev = None
    for s in stops:
        kind, p = (s[0], s[1]) if isinstance(s[0], str) else ('r', s)
        if prev is None: prev = p; route = [list(p)]; continue
        if kind == 'r':
            seg = shortest(prev, p)
            if seg is None:
                print('  no road', prev, p, file=sys.stderr); seg = straight(prev, p); kind = 'a'
            else: seg = [list(prev)] + seg + [list(p)]
        else:
            seg = straight(prev, p, wob=(kind == 'x'))
        addseg(seg, kind); prev = p
    if flip: route = [[q[0] - 360 if q[0] > 0 else q[0], q[1]] for q in route]
    return route, gaps

# ---------- map layers ----------
def rings(g):
    t = g['type']
    if t == 'Polygon': return [g['coordinates']]
    if t == 'MultiPolygon': return g['coordinates']
    if t == 'LineString': return [[g['coordinates']]]
    if t == 'MultiLineString': return [[c] for c in g['coordinates']]
    return []

def fix(c, flip):
    if flip and max(p[0] for p in c) > 60: return [[p[0] - 360 if p[0] > -30 else p[0], p[1]] for p in c]
    return [list(p[:2]) for p in c]

def inb(c, bb):
    xs = [p[0] for p in c]; ys = [p[1] for p in c]
    return max(xs) > bb[0] and min(xs) < bb[2] and max(ys) > bb[1] and min(ys) < bb[3]

def q(c): return [[round(p[0], 3), round(p[1], 3)] for p in c]

def polys(fn, bb, flip, tol, props=False, filt=None):
    out = []
    for f in load(fn)['features']:
        if not f['geometry'] or (filt and not filt(f['properties'])): continue
        for poly in rings(f['geometry']):
            fl = flip and max(p[0] for p in poly[0]) > 60
            pr = [q(dp([[p[0] - 360 if (fl and p[0] > -30) else p[0], p[1]] for p in r], tol)) for r in poly]
            pr = [r for r in pr if len(r) >= 3]
            if pr and inb(pr[0], bb): out.append([f['properties'], pr] if props else pr)
    return out

def lines(fn, bb, flip, tol, filt=lambda p: True):
    out = []
    for f in load(fn)['features']:
        if not f['geometry'] or not filt(f['properties']): continue
        for poly in rings(f['geometry']):
            c = fix(poly[0], flip)
            if inb(c, bb): out.append(q(dp(c, tol)))
    return out

def cities(bb, flip, maxrank, fn='ne_50m_populated_places_simple.geojson'):
    out = []
    for f in load(fn)['features']:
        p = f['properties']; lon, lat = f['geometry']['coordinates'][:2]
        if flip and lon > 60: lon -= 360
        if p['scalerank'] <= maxrank and bb[0] < lon < bb[2] and bb[1] < lat < bb[3]:
            out.append([p['name'], round(lon, 3), round(lat, 3), p['scalerank']])
    return out

# ---------- variants ----------
V = {}
V['pan-am'] = dict(bb=(-175, -60, -30, 75), flip=False, tol=0.01, roadrank=7, cityrank=4, stops=[
    (-148.4, 70.2), (-147.72, 64.84), (-135.06, 60.72), (-122.75, 53.92), (-122.33, 47.61), (-118.24, 34.05),
    (-110.95, 29.07), (-103.35, 20.67), (-99.13, 19.43), (-90.51, 14.63), (-87.21, 14.07), (-86.25, 12.13), (-84.08, 9.93),
    (-79.52, 8.98), (-77.69, 8.16), ('x', (-76.73, 8.09)), (-75.58, 6.24), (-76.53, 3.45), (-78.47, -0.18), (-79.0, -2.9),
    (-79.03, -8.11), (-77.04, -12.05), (-71.54, -16.41), (-70.32, -18.48), (-70.4, -23.65), (-70.67, -33.45),
    (-72.94, -41.47), (-71.31, -41.13), (-69.2, -45.86), (-69.22, -51.62), (-68.3, -54.8)])
STATES = [(-122.33, 47.61), (-122.68, 45.52), (-121.49, 38.58), (-119.81, 39.53), (-116.2, 43.62), (-112.03, 46.59),
    (-104.82, 41.14), (-111.89, 40.76), (-112.07, 33.45), (-106.65, 35.08), (-104.99, 39.74), (-100.35, 44.37),
    (-100.78, 46.81), (-93.27, 44.98), (-93.61, 41.59), (-96.7, 40.81), (-95.68, 39.05), (-97.52, 35.47), (-96.8, 32.78),
    (-92.29, 34.75), (-91.19, 30.45), (-90.18, 32.3), (-86.3, 32.37), (-84.28, 30.44), (-84.39, 33.75), (-81.03, 34.0),
    (-78.64, 35.78), (-86.78, 36.16), (-85.76, 38.25), (-92.17, 38.58), (-89.65, 39.78), (-87.91, 43.04), (-83.05, 42.33),
    (-86.16, 39.77), (-83.0, 39.96), (-81.63, 38.35), (-77.44, 37.54), (-76.61, 39.29), (-75.52, 39.16), (-75.17, 39.95),
    (-74.76, 40.22), (-73.76, 42.65), (-72.68, 41.76), (-71.41, 41.82), (-71.06, 42.36), (-72.58, 44.26), (-71.54, 43.21),
    (-69.78, 44.31)]
V['48-states'] = dict(bb=(-128, 23, -64, 51), flip=False, tol=0.01, roadrank=6, cityrank=3, stops=STATES, states=True)
V['route-66'] = dict(bb=(-120, 31, -85, 44), flip=False, tol=0.004, roadrank=8, cityrank=6, stops=[
    (-87.62, 41.88), (-88.08, 41.52), (-89.65, 39.78), (-90.2, 38.63), (-92.17, 37.95), (-93.29, 37.21), (-94.51, 37.08),
    (-95.99, 36.15), (-97.52, 35.47), (-99.2, 35.53), (-101.83, 35.22), (-103.72, 35.17), (-105.94, 35.69)  ,(-106.65, 35.08),
    (-108.74, 35.53), (-110.7, 35.02), (-111.65, 35.2), (-112.19, 35.25), (-114.05, 35.19), (-117.02, 34.9),
    (-117.29, 34.11), (-118.49, 34.01)], places='ne_10m_populated_places_simple.geojson')
V['tokyo-london'] = dict(bb=(-12, 30, 150, 66), flip=False, tol=0.01, roadrank=6, cityrank=3, stops=[
    (139.69, 35.68), (138.38, 34.98), (135.5, 34.69), (133.23, 35.54), ('w', (131.89, 43.12)), (135.08, 48.48),
    (127.53, 50.26), (113.5, 52.03), (104.3, 52.29), (92.87, 56.01), (82.92, 55.03), (73.37, 54.99), (65.53, 57.15),
    (60.6, 56.84), (49.11, 55.79), (37.62, 55.76), (27.56, 53.9), (21.01, 52.23), (13.4, 52.52), (4.9, 52.37),
    (4.35, 50.85), (1.85, 50.95), ('w', (1.3, 51.1)), (-0.13, 51.51)], countries=True)
V['200k'] = dict(bb=(-128, 23, -64, 51), flip=False, tol=0.02, roadrank=5, cityrank=2, stops=[(-118.24, 34.05), (-74.0, 40.71)], pingpong=73)

def make(name, out):
    v = V[name]; bb = v['bb']; flip = v['flip']; tol = v['tol']
    print(name, file=sys.stderr)
    route, gaps = build_route(v['stops'], flip)
    if v.get('pingpong'):
        one = route; route = list(one)
        for i in range(1, v['pingpong']): route += (one[::-1] if i % 2 else one)[1:]
    cum = [0]
    for a, b in zip(route, route[1:]): cum.append(cum[-1] + hav(a, b))
    gm = [[round(cum[i]), round(cum[j]), k] for i, j, k in gaps]
    print('  miles', round(cum[-1]), 'pts', len(route), 'gaps', gm, file=sys.stderr)
    # trim pingpong route storage: keep it, it's ~72x but simplify one leg first
    data = dict(
        land=polys('ne_10m_land.geojson', bb, flip, tol),
        lakes=polys('ne_10m_lakes.geojson', bb, flip, tol),
        borders=lines('ne_10m_admin_0_boundary_lines_land.geojson', bb, flip, tol),
        states=lines('ne_50m_admin_1_states_provinces_lines.geojson', bb, flip, tol),
        roads=lines('ne_10m_roads.geojson', bb, flip, tol, lambda p: p['scalerank'] <= v['roadrank'] and p.get('featurecla') != 'Ferry'),
        cities=cities(bb, flip, v['cityrank'], v.get('places', 'ne_50m_populated_places_simple.geojson')),
        route=[[round(p[0], 4), round(p[1], 4)] for p in route], gaps=gm)
    if v.get('states'):
        data['statePolys'] = [[p['name'], r] for p, r in polys('ne_50m_admin_1_states_provinces.geojson', bb, flip, 0.01, props=True,
                              filt=lambda p: p.get('iso_a2') == 'US' and p['name'] not in ('Alaska', 'Hawaii', 'District of Columbia'))]
    if v.get('countries'):
        data['countryPolys'] = [[p['NAME'], r] for p, r in polys('ne_50m_admin_0_countries.geojson', bb, flip, 0.01, props=True)]
    if v.get('pingpong'): data['legMiles'] = round(cum[-1] / v['pingpong'], 1); data['legs'] = v['pingpong']
    js = 'window.MAPDATA=' + json.dumps(data, separators=(',', ':')) + ';'
    open(f'{out}/data-{name}.js', 'w').write(js)
    print('  ', len(js) // 1024, 'KB', file=sys.stderr)

if __name__ == '__main__':
    which, out = sys.argv[1], sys.argv[2]
    for n in (V if which == 'all' else [which]): make(n, out)
