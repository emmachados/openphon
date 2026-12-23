"""Jitter on the span that the closure reference and every method share.

A source's span is the union of its usable periods: those of 0.1 to 20 ms for
closures and Praat, all of them for a voice_report pulse train. The matched
span is the intersection of all spans, and each source's jitter is taken over
its own periods inside it, by its own definition. This leaves out the edges of
voicing, which are the most perturbed and differ between sources.
"""
import numpy as np

FLOOR = 1e-4
CEILING = 0.02
FACTOR = 1.3
EPS = 1e-9


def points_span(times):
    """Intervals covered by a point sequence's usable periods."""
    t = np.asarray(times, dtype=float)
    p = np.diff(t)
    usable = (p >= FLOOR) & (p <= CEILING)
    out = []
    for i in np.flatnonzero(usable):
        a, b = t[i], t[i + 1]
        if out and a <= out[-1][1] + EPS:
            out[-1] = (out[-1][0], max(out[-1][1], b))
        else:
            out.append((a, b))
    return out


def trains_span(trains):
    """Intervals covered by pulse trains: first to last pulse of each."""
    return sorted((float(t[0]), float(t[-1])) for t in trains if len(t) >= 2)


def intersect(a, b):
    """Intersection of two lists of intervals."""
    out, i, j = [], 0, 0
    a, b = sorted(a), sorted(b)
    while i < len(a) and j < len(b):
        lo, hi = max(a[i][0], b[j][0]), min(a[i][1], b[j][1])
        if hi > lo:
            out.append((lo, hi))
        if a[i][1] < b[j][1]:
            i += 1
        else:
            j += 1
    return out


def matched(*spans):
    """Intersection of any number of spans."""
    out = spans[0]
    for s in spans[1:]:
        out = intersect(out, s)
    return out


def inside(starts, ends, span):
    """Whether each period [start, end] lies wholly inside one interval."""
    starts, ends = np.asarray(starts, dtype=float), np.asarray(ends, dtype=float)
    if not span:
        return np.zeros(len(starts), bool)
    lo = np.array([s[0] for s in span])
    hi = np.array([s[1] for s in span])
    k = np.searchsorted(lo, starts + EPS, side="right") - 1
    kk = np.clip(k, 0, len(lo) - 1)
    return (k >= 0) & (starts >= lo[kk] - EPS) & (ends <= hi[kk] + EPS)


def _pairs(p, ok):
    """Pairs of consecutive periods that both pass ok, within the factor."""
    if len(p) < 2:
        return np.zeros(0, bool)
    return ok[:-1] & ok[1:] & (np.maximum(p[:-1] / p[1:], p[1:] / p[:-1]) <= FACTOR)


def reference_jitter(times, span=None):
    """egg_check.jitter_from_times, on the periods in span (all if None)."""
    t = np.asarray(times, dtype=float)
    p = np.diff(t)
    if not len(p):
        return None
    keep = (p >= FLOOR) & (p <= CEILING)
    if span is not None:
        keep &= inside(t[:-1], t[1:], span)
    pr = _pairs(p, keep)
    if not pr.any() or not keep.any():
        return None
    return float(np.mean(np.abs(np.diff(p))[pr]) / np.mean(p[keep]))


def praat_jitter(times, span=None):
    """Praat's jitter (local) on its points, on the periods in span. A usable
    period counts in the mean when on one side its neighbour is missing, or
    lies outside the span, or is within the factor."""
    t = np.asarray(times, dtype=float)
    p = np.diff(t)
    n = len(p)
    member = np.ones(n, bool) if span is None else inside(t[:-1], t[1:], span)
    usable = (p >= FLOOR) & (p <= CEILING)
    sd = nd = sp = np_ = 0
    i = 0
    while i < n:
        if not member[i]:
            i += 1
            continue
        j = i
        while j + 1 < n and member[j + 1]:
            j += 1
        q, u = p[i:j + 1], usable[i:j + 1]
        within = np.maximum(q[:-1] / q[1:], q[1:] / q[:-1]) <= FACTOR if len(q) > 1 else np.zeros(0, bool)
        pr = u[:-1] & u[1:] & within if len(q) > 1 else np.zeros(0, bool)
        sd += float(np.abs(np.diff(q))[pr].sum())
        nd += int(pr.sum())
        counted = u & (np.concatenate([[True], within]) | np.concatenate([within, [True]]))
        sp += float(q[counted].sum())
        np_ += int(counted.sum())
        i = j + 1
    if nd == 0 or np_ == 0:
        return None
    return (sd / nd) / (sp / np_)


def openphon_jitter(trains, span=None):
    """voice_report's jitter (local) on its pulse trains, on the periods in span."""
    sd = nd = sp = np_ = 0
    for t in trains:
        t = np.asarray(t, dtype=float)
        if len(t) < 2:
            continue
        p = np.diff(t)
        member = np.ones(len(p), bool) if span is None else inside(t[:-1], t[1:], span)
        pr = _pairs(p, member)
        sd += float(np.abs(np.diff(p))[pr].sum()) if len(pr) else 0.0
        nd += int(pr.sum())
        sp += float(p[member].sum())
        np_ += int(member.sum())
    if nd == 0 or np_ == 0:
        return None
    return (sd / nd) / (sp / np_)


def points_kept(times, span):
    """Usable periods of a point sequence, and how many lie in span."""
    t = np.asarray(times, dtype=float)
    p = np.diff(t)
    usable = (p >= FLOOR) & (p <= CEILING)
    return int((usable & inside(t[:-1], t[1:], span)).sum()), int(usable.sum())


def trains_kept(trains, span):
    """Periods of pulse trains, and how many lie in span."""
    k = n = 0
    for t in trains:
        t = np.asarray(t, dtype=float)
        if len(t) < 2:
            continue
        k += int(inside(t[:-1], t[1:], span).sum())
        n += len(t) - 1
    return k, n


def read_pulses(path):
    """Pulse trains from a voice_report pulses.csv (train,time_s rows)."""
    trains = {}
    with open(path) as f:
        next(f)
        for line in f:
            k, t = line.split(",")
            trains.setdefault(int(k), []).append(float(t))
    return [np.array(trains[k]) for k in sorted(trains)]


def unit(ref_times, praat_times, method_trains):
    """Figures of one unit on the matched span: the jitter of every source, the
    share of periods kept, and Praat's full-span jitter by the rule above."""
    span = matched(points_span(ref_times), points_span(praat_times),
                   *[trains_span(tr) for tr in method_trains.values()])
    out = {"span_s": float(sum(b - a for a, b in span)),
           "ref": reference_jitter(ref_times, span), "Praat": praat_jitter(praat_times, span),
           "praat_full": praat_jitter(praat_times),
           "kept": {"ref": points_kept(ref_times, span), "Praat": points_kept(praat_times, span)}}
    for name, tr in method_trains.items():
        out[name] = openphon_jitter(tr, span)
        out["kept"][name] = trains_kept(tr, span)
    return out
