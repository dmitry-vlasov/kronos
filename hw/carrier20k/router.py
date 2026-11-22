#!/usr/bin/env python3
"""A small two-layer grid router for the carrier: Dijkstra on a 0.3175 mm grid with
rip-up and reroute.

F.Cu prefers horizontal runs, B.Cu vertical runs; vias cost extra.  Hard obstacles
are the board edge, every pad of another net (bounding circle + clearance) and the
pre-laid fixed tracks.  Tracks of routed nets are soft obstacles: a net that finds
no free path may cross them at a penalty (growing with each conflict on that cell,
PathFinder style); the nets it crossed are lifted and queued again.  Each net is
wired pad by pad to everything already connected (multi-source search).  Centre
distances keep clearance + half widths, so the result is DRC-safe by construction;
KiCad's own DRC is still run afterwards.
"""
import heapq, math
import pcbnew
from pcbnew import VECTOR2I, FromMM

G = 0.3175                                # grid pitch, mm (2.54 / 8)
WIDTHS = ('sig', 'pwr')

class Router:
    def __init__(self, board, outline, origin, clearance, edge_clr, via_d, via_drill):
        self.b = board
        self.clr, self.edge_clr, self.via_r, self.via_drill = clearance, edge_clr, via_d / 2, via_drill
        self.ox, self.oy = origin
        self.I0 = int(math.ceil(self.ox / G)) + 1
        self.J0 = int(math.ceil(self.oy / G)) + 1
        bw = max(p[0] for p in outline); bh = max(p[1] for p in outline)
        self.NI = int(math.ceil((bw - self.ox) / G)) + self.I0 + 2
        self.NJ = int(math.ceil((bh - self.oy) / G)) + self.J0 + 2
        self.outline = outline
        n = self.NI * self.NJ
        # hard maps: 0 free, n = only net n may pass, -1 nobody
        self.hard = {w: [[0] * n, [0] * n] for w in WIDTHS}
        self.viahard = [0] * n
        self.holes = bytearray(n)
        self.edge_ok = bytearray(n)
        self.edge_via_ok = bytearray(n)
        # soft maps: per cell a set of net ids whose laid tracks cover it (None = none)
        self.soft = {w: [[None] * n, [None] * n] for w in WIDTHS}
        self.viasoft = [None] * n
        self.hist = [0] * n                   # how often a cell changed hands
        self.paths = {}                       # net -> [path cells], one list per leg
        self.net_vias = {}                    # net -> [(i, j)]
        self.net_width = {}
        self.fixed_geo = []                   # (net, layer, (x1,y1), (x2,y2), width)
        self.fixed_vias = []                  # (net, (x,y))
        self.fixed_cells = {}                 # net -> set of (L,i,j)
        self.seeds = {}                       # net -> set of (L,i,j) to start from
        self.stubs = {}                       # net -> [(L, (x,y), (cx,cy), w)]
        self._offs = {}
        self._edge()

    # ---------------------------------------------------------- geometry
    def xy(self, i, j):
        return (self.ox + (i - self.I0) * G, self.oy + (j - self.J0) * G)
    def cell(self, x, y):
        return (int(round((x - self.ox) / G)) + self.I0, int(round((y - self.oy) / G)) + self.J0)
    def idx(self, i, j):
        return i * self.NJ + j
    def offsets(self, r):
        key = round(r, 4)
        if key not in self._offs:
            k = int(math.ceil(r / G))
            self._offs[key] = [(di, dj) for di in range(-k, k + 1) for dj in range(-k, k + 1)
                               if math.hypot(di, dj) * G <= r]
        return self._offs[key]

    def _edge(self):
        poly = self.outline
        def inside(x, y):
            c = False
            for k in range(len(poly)):
                x1, y1 = poly[k]; x2, y2 = poly[(k + 1) % len(poly)]
                if (y1 > y) != (y2 > y) and x < (x2 - x1) * (y - y1) / (y2 - y1) + x1:
                    c = not c
            return c
        def dist(x, y):
            d = 1e9
            for k in range(len(poly)):
                x1, y1 = poly[k]; x2, y2 = poly[(k + 1) % len(poly)]
                dx, dy = x2 - x1, y2 - y1
                t = max(0.0, min(1.0, ((x - x1) * dx + (y - y1) * dy) / (dx * dx + dy * dy)))
                d = min(d, math.hypot(x - x1 - t * dx, y - y1 - t * dy))
            return d
        for i in range(self.NI):
            for j in range(self.NJ):
                x, y = self.xy(i, j)
                if inside(x, y):
                    d = dist(x, y); k = self.idx(i, j)
                    if d >= self.edge_clr + 0.4 + 0.05: self.edge_ok[k] = 1
                    if d >= self.edge_clr + self.via_r + 0.05: self.edge_via_ok[k] = 1

    # ---------------------------------------------------------- obstacles
    def _hard_set(self, grid, k, net):
        v = grid[k]
        if net == -1 or (v != 0 and v != net): grid[k] = -1
        else: grid[k] = net

    def _hard_stamp_cell(self, grid, i, j, r, net):
        for di, dj in self.offsets(r):
            ii, jj = i + di, j + dj
            if 0 <= ii < self.NI and 0 <= jj < self.NJ: self._hard_set(grid, self.idx(ii, jj), net)

    def _hard_stamp_at(self, grid, x, y, r, net):
        i0, j0 = self.cell(x, y); k = int(math.ceil(r / G)) + 1
        for ii in range(max(0, i0 - k), min(self.NI, i0 + k + 1)):
            for jj in range(max(0, j0 - k), min(self.NJ, j0 + k + 1)):
                cx, cy = self.xy(ii, jj)
                if math.hypot(cx - x, cy - y) <= r: self._hard_set(grid, self.idx(ii, jj), net)

    def block_pad(self, x, y, r, net, layers, hole=0.0):
        """r = the pad's bounding radius; layers = (0,) F, (1,) B or (0, 1); hole = drill diameter."""
        if hole > 0:
            self._hard_stamp_at_bytes(self.holes, x, y, hole / 2 + self.via_drill / 2 + 0.30)
        for L in layers:
            self._hard_stamp_at(self.hard['sig'][L], x, y, r + self.clr + 0.15, net)
            self._hard_stamp_at(self.hard['pwr'][L], x, y, r + self.clr + 0.40, net)
        self._hard_stamp_at(self.viahard, x, y, r + self.clr + self.via_r, net)

    def _hard_stamp_at_bytes(self, arr, x, y, r):
        i0, j0 = self.cell(x, y); k = int(math.ceil(r / G)) + 1
        for ii in range(max(0, i0 - k), min(self.NI, i0 + k + 1)):
            for jj in range(max(0, j0 - k), min(self.NJ, j0 + k + 1)):
                cx, cy = self.xy(ii, jj)
                if math.hypot(cx - x, cy - y) <= r: arr[self.idx(ii, jj)] = 1

    def _track_radii(self, hw):
        return {'sig': hw + self.clr + 0.15 + 0.001, 'pwr': hw + self.clr + 0.40 + 0.001,
                'via': hw + self.clr + self.via_r + 0.001}
    def _via_radii(self):
        return {'sig': self.via_r + self.clr + 0.15 + 0.001, 'pwr': self.via_r + self.clr + 0.40 + 0.001,
                'via': 2 * self.via_r + self.clr + 0.001}

    def fixed_path(self, net, points, L, width):
        """A track laid before routing (never ripped): axis-aligned grid points."""
        cells = []
        for (xa, ya), (xb, yb) in zip(points, points[1:]):
            ia, ja = self.cell(xa, ya); ib, jb = self.cell(xb, yb)
            di = (ib > ia) - (ib < ia); dj = (jb > ja) - (jb < ja)
            i, j = ia, ja
            if not cells: cells.append((L, i, j))
            while (i, j) != (ib, jb):
                i += di; j += dj; cells.append((L, i, j))
        self.fixed_geo += self._segments(net, cells, width)
        rr = self._track_radii(width / 2)
        for (LL, i, j) in cells:
            for w in WIDTHS: self._hard_stamp_cell(self.hard[w][LL], i, j, rr[w], net)
            self._hard_stamp_cell(self.viahard, i, j, rr['via'], net)
        self.fixed_cells.setdefault(net, set()).update(cells)
        self.seeds[net] = {cells[-1]}

    def fixed_via(self, net, x, y):
        i, j = self.cell(x, y)
        self.fixed_vias.append((net, self.xy(i, j)))
        self._hard_stamp_at_bytes(self.holes, *self.xy(i, j), self.via_drill + 0.30)
        rr = self._via_radii()
        for L in (0, 1):
            for w in WIDTHS: self._hard_stamp_cell(self.hard[w][L], i, j, rr[w], net)
        self._hard_stamp_cell(self.viahard, i, j, rr['via'], net)
        self.fixed_cells.setdefault(net, set()).update({(0, i, j), (1, i, j)})
        self.seeds[net] = {(1, i, j)}

    # soft maps (routed nets)
    def _soft_add(self, grid, i, j, r, net):
        for di, dj in self.offsets(r):
            ii, jj = i + di, j + dj
            if 0 <= ii < self.NI and 0 <= jj < self.NJ:
                k = self.idx(ii, jj)
                if grid[k] is None: grid[k] = {net}
                else: grid[k].add(net)

    def _soft_stamp_net(self, net):
        hw = self.net_width[net] / 2
        rr = self._track_radii(hw); rv = self._via_radii()
        for path in self.paths.get(net, []):
            for (L, i, j) in path:
                for w in WIDTHS: self._soft_add(self.soft[w][L], i, j, rr[w], net)
                self._soft_add(self.viasoft, i, j, rr['via'], net)
        for (i, j) in self.net_vias.get(net, []):
            self._hard_stamp_at_bytes(self.holes, *self.xy(i, j), self.via_drill + 0.30)
            for L in (0, 1):
                for w in WIDTHS: self._soft_add(self.soft[w][L], i, j, rv[w], net)
            self._soft_add(self.viasoft, i, j, rv['via'], net)

    def _soft_rebuild(self):
        n = self.NI * self.NJ
        self.soft = {w: [[None] * n, [None] * n] for w in WIDTHS}
        self.viasoft = [None] * n
        for net in self.paths: self._soft_stamp_net(net)

    def rip(self, net):
        if net in self.paths:
            for path in self.paths[net]:
                for (L, i, j) in path: self.hist[self.idx(i, j)] += 1
            del self.paths[net]; self.net_vias.pop(net, None); self.stubs.pop(net, None)
            self._soft_rebuild()

    # ---------------------------------------------------------- search
    def route_net(self, net, pads, width, cls, rip=False):
        """pads = [(x, y, layers)]. Returns (ok, set of nets that must be ripped)."""
        if len(pads) < 2: return True, set()
        self.net_width[net] = width
        connected = {}
        for c in self.seeds.get(net, ()): connected[c] = True
        first = pads[0]
        ci = self.cell(first[0], first[1])
        if net not in self.fixed_cells:
            for L in first[2]: connected[(L,) + ci] = True
        todo = list(pads[1:]); paths = []; vias = []; ripped = set()
        while todo:
            best = None
            for p in todo:
                pi = self.cell(p[0], p[1])
                d = min(abs(pi[0] - c[1]) + abs(pi[1] - c[2]) for c in connected)
                if best is None or d < best[0]: best = (d, p)
            p = best[1]; todo.remove(p)
            ti = self.cell(p[0], p[1])
            targets = {(L,) + ti for L in p[2]}
            res = self._dijkstra(net, cls, connected, targets, rip)
            if res is None:
                print('  !! %s: no path to pad at (%.2f, %.2f)%s' % (net, p[0], p[1], ' even with rip-up' if rip else ''))
                if rip: self.dump(net, cls, ti, connected)
                return False, set()
            path, crossed = res
            ripped |= crossed
            paths.append(path)
            for c in path: connected[c] = True
            for L in p[2]: connected[(L,) + ti] = True
            for k in range(1, len(path)):
                if path[k][0] != path[k - 1][0]: vias.append((path[k][1], path[k][2]))
        self.paths[net] = paths; self.net_vias[net] = vias
        self._soft_stamp_net(net)
        self.stubs[net] = [(L, (x, y), self.xy(*self.cell(x, y)), width) for (x, y, layers) in pads for L in layers]
        return True, ripped

    def _dijkstra(self, net, cls, sources, targets, rip):
        NI, NJ = self.NI, self.NJ
        INF = 1 << 30
        dist = [[INF] * (NI * NJ), [INF] * (NI * NJ)]
        prev = {}
        hard = self.hard[cls]; soft = self.soft[cls]
        hist = self.hist
        h = []
        for (L, i, j) in sources:
            k = self.idx(i, j)
            if dist[L][k] > 0:
                dist[L][k] = 0; heapq.heappush(h, (0, L, i, j))
        def step_cost(L, k):
            """extra cost for entering cell k on layer L, or None if forbidden"""
            v = hard[L][k]
            if not self.edge_ok[k] or not (v == 0 or v == net): return None
            s = soft[L][k]
            if s is None: return 0
            foreign = len(s) - (1 if net in s else 0)
            if foreign == 0: return 0
            if not rip: return None
            return foreign * (60 + 25 * hist[k])
        def via_cost(k):
            v = self.viahard[k]
            if not self.edge_via_ok[k] or not (v == 0 or v == net) or self.holes[k]: return None
            s = self.viasoft[k]
            extra = 0
            if s is not None:
                foreign = len(s) - (1 if net in s else 0)
                if foreign:
                    if not rip: return None
                    extra = foreign * (60 + 25 * hist[k])
            return extra
        while h:
            d, L, i, j = heapq.heappop(h)
            if d > dist[L][self.idx(i, j)]: continue
            if (L, i, j) in targets:
                path = [(L, i, j)]
                while (L, i, j) in prev:
                    L, i, j = prev[(L, i, j)]; path.append((L, i, j))
                path = path[::-1]
                crossed = set()
                for (L, i, j) in path:
                    k = self.idx(i, j)
                    s = soft[L][k]
                    if s: crossed |= {m for m in s if m != net}
                for a, b in zip(path, path[1:]):
                    if a[0] != b[0]:
                        s = self.viasoft[self.idx(b[1], b[2])]
                        if s: crossed |= {m for m in s if m != net}
                return path, crossed
            for di, dj, c in ((1, 0, 2 if L == 0 else 5), (-1, 0, 2 if L == 0 else 5),
                              (0, 1, 2 if L == 1 else 5), (0, -1, 2 if L == 1 else 5)):
                ii, jj = i + di, j + dj
                if not (0 <= ii < NI and 0 <= jj < NJ): continue
                k = self.idx(ii, jj)
                e = step_cost(L, k)
                if e is None: continue
                nd = d + c + e
                if nd < dist[L][k]:
                    dist[L][k] = nd; prev[(L, ii, jj)] = (L, i, j); heapq.heappush(h, (nd, L, ii, jj))
            k = self.idx(i, j)
            e = via_cost(k)
            if e is not None:
                Lo = 1 - L
                eo = step_cost(Lo, k)
                if eo is not None:
                    nd = d + 20 + e + eo
                    if nd < dist[Lo][k]:
                        dist[Lo][k] = nd; prev[(Lo, i, j)] = (L, i, j); heapq.heappush(h, (nd, Lo, i, j))
        return None

    def dump(self, net, cls, ti, connected, R=14):
        """ASCII map around cell ti: '.' free, '#' hard, 's' soft (other nets), 'o' own, '*' connected, 'E' edge."""
        for L in (0, 1):
            print('   layer', 'F.Cu' if L == 0 else 'B.Cu', 'around', self.xy(*ti))
            for jj in range(ti[1] - R, ti[1] + R + 1):
                row = ''
                for ii in range(ti[0] - 2 * R, ti[0] + 2 * R + 1):
                    if not (0 <= ii < self.NI and 0 <= jj < self.NJ): row += ' '; continue
                    k = self.idx(ii, jj); v = self.hard[cls][L][k]; s = self.soft[cls][L][k]
                    if (L, ii, jj) in connected: ch = '*'
                    elif not self.edge_ok[k]: ch = 'E'
                    elif v != 0 and v != net: ch = '#'
                    elif s and any(m != net for m in s): ch = 's'
                    elif v == net: ch = 'o'
                    else: ch = '.'
                    if (ii, jj) == ti: ch = 'T'
                    row += ch
                print('   ' + row)

    # ---------------------------------------------------------- output
    def _segments(self, net, path, width):
        out = []; k = 0
        while k < len(path):
            L = path[k][0]; run = [path[k]]; k += 1
            while k < len(path) and path[k][0] == L:
                run.append(path[k]); k += 1
            pts = [self.xy(c[1], c[2]) for c in run]
            if len(pts) >= 2:
                seg = [pts[0]]
                for m in range(1, len(pts) - 1):
                    a, b, c = pts[m - 1], pts[m], pts[m + 1]
                    if not ((abs(a[0] - b[0]) < 1e-9 and abs(b[0] - c[0]) < 1e-9) or
                            (abs(a[1] - b[1]) < 1e-9 and abs(b[1] - c[1]) < 1e-9)):
                        seg.append(b)
                seg.append(pts[-1])
                for m in range(1, len(seg)): out.append((net, L, seg[m - 1], seg[m], width))
        return out

    def add_via(self, net, i, j):
        """A stitching via (ground): stamped hard so nothing else comes near it."""
        self.fixed_vias.append((net, self.xy(i, j)))
        self._hard_stamp_at_bytes(self.holes, *self.xy(i, j), self.via_drill + 0.30)
        rr = self._via_radii()
        for L in (0, 1):
            for w in WIDTHS: self._hard_stamp_cell(self.hard[w][L], i, j, rr[w], net)
        self._hard_stamp_cell(self.viahard, i, j, rr['via'], net)
        return self.xy(i, j)

    def free_via_cell(self, net, x, y, rmax=2.0):
        i0, j0 = self.cell(x, y); k = int(math.ceil(rmax / G)); best = None
        for ii in range(max(0, i0 - k), min(self.NI, i0 + k + 1)):
            for jj in range(max(0, j0 - k), min(self.NJ, j0 + k + 1)):
                idx = self.idx(ii, jj)
                v = self.viahard[idx]
                if not self.edge_via_ok[idx] or not (v == 0 or v == net) or self.holes[idx]: continue
                s = self.viasoft[idx]
                if s and any(m != net for m in s): continue
                if any(self.hard['sig'][L][idx] not in (0, net) for L in (0, 1)): continue
                if any(self.soft['sig'][L][idx] and any(m != net for m in self.soft['sig'][L][idx]) for L in (0, 1)): continue
                cx, cy = self.xy(ii, jj); dd = math.hypot(cx - x, cy - y)
                if dd <= rmax and (best is None or dd < best[0]): best = (dd, ii, jj)
        return None if best is None else (best[1], best[2])

    def commit(self, netinfo, extra_tracks=()):
        layers = (pcbnew.F_Cu, pcbnew.B_Cu)
        tracks = list(self.fixed_geo) + list(extra_tracks)
        vias = list(self.fixed_vias)
        for net, paths in self.paths.items():
            for path in paths: tracks += self._segments(net, path, self.net_width[net])
            for (i, j) in self.net_vias[net]: vias.append((net, self.xy(i, j)))
            for (L, a, c, w) in self.stubs.get(net, []):
                if abs(a[0] - c[0]) > 1e-6 or abs(a[1] - c[1]) > 1e-6: tracks.append((net, L, a, c, w))
        for net, L, a, c, w in tracks:
            t = pcbnew.PCB_TRACK(self.b)
            t.SetStart(VECTOR2I(FromMM(a[0]), FromMM(a[1]))); t.SetEnd(VECTOR2I(FromMM(c[0]), FromMM(c[1])))
            t.SetWidth(FromMM(w)); t.SetLayer(layers[L]); t.SetNet(netinfo[net]); self.b.Add(t)
        for net, (x, y) in vias:
            v = pcbnew.PCB_VIA(self.b)
            v.SetPosition(VECTOR2I(FromMM(x), FromMM(y)))
            v.SetViaType(pcbnew.VIATYPE_THROUGH); v.SetLayerPair(pcbnew.F_Cu, pcbnew.B_Cu)
            v.SetDrill(FromMM(self.via_drill)); v.SetWidth(FromMM(2 * self.via_r))
            v.SetNet(netinfo[net]); self.b.Add(v)
        print('router: %d track segments, %d vias' % (len(tracks), len(vias)))
