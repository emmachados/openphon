"""One frame grid for every tracker.

Programs centre their frames in different ways, and the offset between two
tracks is a constant of each recording. Pairing nearest frames within a
tolerance fails when that offset is close to the tolerance: rounding decides
which frames survive, and one can count twice. Here every track is paired one
to one with a grid of the recording, by an integer lag and without
interpolation. The residual offset, at most half a hop, is reported.
"""

import numpy as np

STEP_S = 0.01


def canonical_grid(duration_s, step_s=STEP_S, origin_s=None):
    """Frame centres for a recording.

    `origin_s` is the phase of the first frame, half a hop by default;
    balanced_origin() gives one centred on the methods compared.
    """
    if origin_s is None:
        origin_s = step_s / 2.0
    n = int(np.floor((duration_s - origin_s) / step_s)) + 1
    if n <= 0:
        return np.zeros(0)
    return origin_s + step_s * np.arange(n)


def balanced_origin(first_times, step_s=STEP_S):
    """Grid phase that minimises the largest displacement of any method.

    Phases lie on a circle of circumference `step_s`; the centre is the
    midpoint of the shortest arc that holds them all.
    """
    # a repeated phase would read as an empty arc
    phases = sorted({float(t) % step_s for t in first_times})
    if not phases:
        return step_s / 2.0
    best_span, best_start = None, phases[0]
    for i, start in enumerate(phases):
        # span of the arc that begins at this phase and wraps round
        span = (phases[i - 1] - start) % step_s if len(phases) > 1 else 0.0
        if best_span is None or span < best_span:
            best_span, best_start = span, start
    return (best_start + best_span / 2.0) % step_s


def sample_onto(t_src, values, t_grid, max_offset_s=None):
    """One-to-one sample of a uniform track onto a uniform grid.

    The two are aligned by the integer lag that minimises their offset. Returns
    (sampled, present, offsets); the offset is constant and at most half a
    step. A frame is dropped only where the track does not reach.
    """
    if max_offset_s is None:
        max_offset_s = STEP_S / 2.0
    values = np.asarray(values, dtype=float)
    n = len(t_grid)
    sampled = np.zeros(n, dtype=float)
    present = np.zeros(n, dtype=bool)
    offsets = np.full(n, np.nan)
    if not len(t_src) or not n:
        return sampled, present, offsets

    t_src = np.asarray(t_src, dtype=float)
    grid_step = float(np.median(np.diff(t_grid))) if n > 1 else STEP_S
    src_step = (float(np.median(np.diff(t_src))) if len(t_src) > 1
                else grid_step)
    if not np.isclose(src_step, grid_step, rtol=1e-3):
        raise ValueError(
            f"source step {src_step:.6f}s differs from grid step "
            f"{grid_step:.6f}s; frame-for-frame alignment does not apply")

    # t_src[s] ~= t_grid[g] requires s = g + (t_grid[0] - t_src[0]) / step.
    lag = int(round((t_grid[0] - t_src[0]) / grid_step))
    g = np.arange(n)
    s = g + lag
    inside = (s >= 0) & (s < len(t_src))
    off = np.abs(t_src[s[inside]] - t_grid[g[inside]])
    ok = off <= max_offset_s + 1e-9

    gi, si = g[inside][ok], s[inside][ok]
    sampled[gi] = values[si]
    present[gi] = True
    offsets[gi] = off[ok]
    return sampled, present, offsets


def align_tracks(tracks, duration_s, step_s=STEP_S, max_offset_s=None):
    """Sample a dict of {name: (times, values)} onto one shared grid.

    Returns (t_grid, sampled, present, stats), the last with the offset of each
    track.
    """
    origin = balanced_origin(
        [t[0] for t, _ in tracks.values() if len(t)], step_s)
    t_grid = canonical_grid(duration_s, step_s, origin)
    sampled, present, stats = {}, {}, {}
    for name, (t_src, values) in tracks.items():
        s, p, off = sample_onto(t_src, values, t_grid, max_offset_s)
        sampled[name] = s
        present[name] = p
        finite = off[np.isfinite(off)]
        stats[name] = {
            "n_src": int(len(t_src)),
            "n_grid": int(len(t_grid)),
            "n_present": int(np.sum(p)),
            "median_offset_ms": round(1000.0 * float(np.median(finite)), 4)
                                if len(finite) else float("nan"),
            "max_offset_ms": round(1000.0 * float(np.max(finite)), 4)
                             if len(finite) else float("nan"),
        }
    return t_grid, sampled, present, stats
