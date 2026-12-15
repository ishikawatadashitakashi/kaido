import json, heapq, math, sys
d=json.load(open('/tmp/map/data/ne_10m_roads.geojson'))
def inbox(lon,lat): return lat>25 and lat<75 and (lon<-100 or lon>100)
def hav(a,b):
    R=3958.8;la1,lo1=math.radians(a[1]),math.radians(a[0]);la2,lo2=math.radians(b[1]),math.radians(b[0])
    h=math.sin((la2-la1)/2)**2+math.cos(la1)*math.cos(la2)*math.sin((lo2-lo1)/2)**2
    return 2*R*math.asin(math.sqrt(h))
G={}; lines=[]
def key(p): return (round(p[0],3),round(p[1],3))
for f in d['features']:
    g=f['geometry']
    if not g: continue
    cs=g['coordinates'] if g['type']=='MultiLineString' else [g['coordinates']]
    for c in cs:
        if not any(inbox(*p) for p in c): continue
        lines.append((f['properties']['scalerank'],[[round(p[0],3),round(p[1],3)] for p in c]))
        for a,b in zip(c,c[1:]):
            ka,kb=key(a),key(b); w=hav(a,b)
            G.setdefault(ka,[]).append((kb,w)); G.setdefault(kb,[]).append((ka,w))
# snap endpoints: grid join nodes within ~3km
grid={}
for k in G: grid.setdefault((int(k[0]*20),int(k[1]*20)),[]).append(k)
for k in list(G):
    if len(G[k])>1: continue
    gx,gy=int(k[0]*20),int(k[1]*20)
    for dx in(-1,0,1):
        for dy in(-1,0,1):
            for o in grid.get((gx+dx,gy+dy),[]):
                if o!=k:
                    w=hav(k,o)
                    if w<4: G[k].append((o,w)); G[o].append((k,w))
nodes=list(G)
def nearest(p):
    return min(nodes,key=lambda k:(k[0]-p[0])**2+(k[1]-p[1])**2)
def sp(a,b):
    s,t=nearest(a),nearest(b)
    dist={s:0};prev={};pq=[(0,s)]
    while pq:
        dd,u=heapq.heappop(pq)
        if u==t: break
        if dd>dist[u]: continue
        for v,w in G[u]:
            nd=dd+w
            if nd<dist.get(v,1e18): dist[v]=nd;prev[v]=u;heapq.heappush(pq,(nd,v))
    if t not in dist: print('NO PATH',a,b,file=sys.stderr); return straight(a,b)
    path=[t]
    while path[-1]!=s: path.append(prev[path[-1]])
    path=path[::-1]
    print('seg',a,b,'road mi',round(dist[t]),'crow',round(hav(a,b)),file=sys.stderr)
    return [list(p) for p in path]
def uw(p): return [p[0]-360 if p[0]>0 else p[0],p[1]]
import random
random.seed(4)
def straight(a,b,n=None,wob=True):
    a,b=uw(a),uw(b)
    L=hav(a,b); n=n or max(8,int(L/6))
    dx,dy=b[0]-a[0],b[1]-a[1]; ln=math.hypot(dx,dy) or 1; px,py=-dy/ln,dx/ln
    amp=0 if not wob else min(0.5,L/400)
    ph=[random.uniform(0,6.28) for _ in range(3)]
    out=[]
    for i in range(n+1):
        u=i/n; env=math.sin(math.pi*u)
        o=amp*env*(0.6*math.sin(u*6.28*2+ph[0])+0.3*math.sin(u*6.28*5+ph[1])+0.12*math.sin(u*6.28*13+ph[2]))
        out.append([a[0]+dx*u+px*o, a[1]+dy*u+py*o])
    return out
W={'LA':(-118.243,34.052),'SEA':(-122.33,47.61),'PG':(-122.75,53.92),'WHI':(-135.06,60.72),'FAI':(-147.72,64.84),
'NOME':(-165.41,64.50),'WALES':(-168.09,65.61),'UEL':(-169.81,66.16),'ANA':(177.51,64.73),'MAG':(150.80,59.56),
'SUS':(148.15,62.78),'UNE':(143.24,64.57),'KHD':(135.56,62.66),'YAK':(129.73,62.03),'ALD':(125.4,58.6),'TYN':(124.72,55.15),'SKO':(123.94,53.99),'BEL':(128.47,50.92),'BIR':(132.92,48.79),'KHA':(135.08,48.48),'VAN':(140.25,49.09),'KHO':(142.05,47.05),'KOR':(142.75,46.64),'WAK':(141.67,45.41),'SAP':(141.35,43.06),'TOK':(139.69,35.68)}
plan=[('r','LA','SEA'),('r','SEA','PG'),('r','PG','WHI'),('r','WHI','FAI'),('s','FAI',(-152.0,64.9)),('s',(-152.0,64.9),(-158.0,64.7)),('s',(-158.0,64.7),'NOME'),('s','NOME','WALES'),('s','WALES','UEL'),('s','UEL','ANA'),('s','ANA','MAG'),('s','MAG','SUS'),('s','SUS','UNE'),('s','UNE','KHD'),('s','KHD','YAK'),('s','YAK','ALD'),('s','ALD','TYN'),('s','TYN','SKO'),('s','SKO','BEL'),('s','BEL','BIR'),('s','BIR','KHA'),('r','KHA','VAN'),('s','VAN','KHO'),('r','KHO','KOR'),('s','KOR','WAK'),('r','WAK','SAP'),('r','SAP','TOK')]
route=[]
for kind,a,b in plan:
    A=W[a] if isinstance(a,str) else a; B=W[b] if isinstance(b,str) else b
    water=(a,b) in [('WALES','UEL'),('VAN','KHO'),('KOR','WAK'),('NOME','WALES')]
    seg=sp(A,B) if kind=='r' else straight(A,B,wob=not water)
    if kind=='r': seg=[list(A)]+seg+[list(B)]
    route+=seg if not route else seg[1:]
# unwrap longitudes: east -> negative
route=[[p[0]-360 if p[0]>0 else p[0],p[1]] for p in route]
tot=sum(hav(a,b) for a,b in zip(route,route[1:]))
print('total',round(tot),'pts',len(route),file=sys.stderr)
json.dump(route,open('/tmp/map/site/route.json','w'))
# roads for drawing
json.dump([[r,c] for r,c in lines],open('/tmp/map/site/roads_raw.json','w'))
