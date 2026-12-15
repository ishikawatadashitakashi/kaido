import json
D='/tmp/map/data/'
def fixline(c):
    if max(p[0] for p in c)>60: return [[round((p[0]-360 if p[0]>-30 else p[0]),3),round(p[1],3)] for p in c]
    return [[round(p[0],3),round(p[1],3)] for p in c]
def keep(c):
    xs=[p[0] for p in c];ys=[p[1] for p in c]
    return max(xs)>-275 and min(xs)<-95 and max(ys)>22 and min(ys)<78
def rings(g):
    if g['type']=='Polygon': return [g['coordinates']]
    if g['type']=='MultiPolygon': return g['coordinates']
    if g['type']=='LineString': return [[g['coordinates']]]
    if g['type']=='MultiLineString': return [[c] for c in g['coordinates']]
    return []
def polys(fn):
    out=[]
    for f in json.load(open(D+fn))['features']:
        if not f['geometry']: continue
        for poly in rings(f['geometry']):
            # decide unwrap per polygon from outer ring
            outer=poly[0]
            flip=max(p[0] for p in outer)>60
            pr=[]
            for r in poly:
                rr=[[round((p[0]-360 if (flip and p[0]>-30) else p[0]),3),round(p[1],3)] for p in r]
                pr.append(rr)
            if keep(pr[0]): out.append(pr)
    return out
def lines(fn,filt=lambda p:True):
    out=[]
    for f in json.load(open(D+fn))['features']:
        if not f['geometry'] or not filt(f['properties']): continue
        for poly in rings(f['geometry']):
            c=fixline(poly[0])
            if keep(c): out.append(c)
    return out
land=polys('ne_10m_land.geojson')
lakes=polys('ne_10m_lakes.geojson')
borders=lines('ne_10m_admin_0_boundary_lines_land.geojson')
states=lines('ne_50m_admin_1_states_provinces_lines.geojson')
roads=lines('ne_10m_roads.geojson',lambda p:p['scalerank']<=7 and p.get('featurecla')!='Ferry')
cities=[]
for f in json.load(open(D+'ne_50m_populated_places_simple.geojson'))['features']:
    p=f['properties'];lon,lat=f['geometry']['coordinates']
    if lon>60: lon-=360
    if p['scalerank']<=5 and -275<lon<-95 and 22<lat<78: cities.append([p['name'],round(lon,3),round(lat,3),p['scalerank']])
route=json.load(open('/tmp/map/site/route.json'))
js='window.MAPDATA='+json.dumps(dict(land=land,lakes=lakes,borders=borders,states=states,roads=roads,cities=cities,route=route),separators=(',',':'))+';'
open('/tmp/map/site/data.js','w').write(js)
print(len(js)//1024,'KB',len(land),len(lakes),len(borders),len(states),len(roads),len(cities))
