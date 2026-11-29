"""Same-machine source-to-GPU-state age; never subtract different process ticks.

Shared wall-clock observations must agree with each process monotonic clock.
A displayed interpolated position is bracketed by measured host source states;
report age bounds rather than claiming a physical input-to-photon latency.
"""
from bisect import bisect_left, bisect_right
import math


def distribution(values):
    values = sorted(values)
    if not values:
        raise ValueError("empty measurement")
    return {"n": len(values), "min": values[0],
            "p50": values[math.ceil(len(values)*.5)-1],
            "p95": values[math.ceil(len(values)*.95)-1],
            "max": values[-1]}


def validate_clock(rows):
    if len(rows) < 2:
        raise ValueError("insufficient clock observations")
    offsets = []
    for row in rows:
        for key in ("us", "wall_us", "clock_span_us"):
            if not isinstance(row.get(key), (int, float)) or not math.isfinite(row[key]):
                raise ValueError("missing/nonfinite clock")
        if not 0 <= row["clock_span_us"] <= 2000:
            raise ValueError("clock observation preempted")
        offsets.append(row["wall_us"] - row["us"])
    if any(b["wall_us"] < a["wall_us"] or b["us"] <= a["us"]
           for a, b in zip(rows, rows[1:])):
        raise ValueError("clock stopped or reversed")
    if rows[-1]["wall_us"] <= rows[0]["wall_us"]:
        raise ValueError("wall clock did not advance")
    drift = max(offsets)-min(offsets)
    if drift > 3000:
        raise ValueError("wall/monotonic drift or clock jump exceeds 3ms")
    return {"wall_monotonic_offset_range_us": drift,
            "max_clock_observation_span_us": max(r["clock_span_us"] for r in rows)}


def analyze(host_rows, client_rows, arrival_rows, minimum=80):
    # Clock guard spans both cases, including the pause between them.
    clocks = {"host": validate_clock(host_rows), "client": validate_clock(client_rows)}
    if arrival_rows:
        clocks["arrivals"] = validate_clock(arrival_rows)
    output = {"clock_validation": clocks, "cases": [], "boundary":
        "Same-PC shared wall clock, source position bracket to frame_post_draw state; "
        "not cross-machine ticks, not input-to-photon latency, no epoch-as-time."}
    for case in (0, 1):
        host = [r for r in host_rows if r["case"] == case]
        client = [r for r in client_rows if r["case"] == case]
        if len(host) < minimum or len(client) < minimum:
            raise ValueError("incomplete case traces")
        xs = [r["world_x"] for r in host]
        ts = [r["wall_us"] for r in host]
        if any(not math.isfinite(x) for x in xs) or any(b <= a for a,b in zip(xs,xs[1:])):
            raise ValueError("source must be strictly moving on this isolated straight path")
        epochs = {r["epoch"]:r for r in host}
        if len(epochs) != len(host):
            raise ValueError("duplicate source epoch")
        lower=[]; upper=[]; centers=[]; widths=[]; pixel_lags=[]; receive=[]
        for row in client:
            x = row["world_x"]; t = row["wall_us"]
            if not math.isfinite(x):
                raise ValueError("nonfinite displayed position")
            # Ignore host stopping/restart edges, not steady-state outliers.
            if t < ts[0]+900000 or t > ts[-1]-200000:
                continue
            hi = bisect_left(xs,x)
            if hi == 0 or hi == len(xs):
                raise ValueError("displayed position outside measured source trajectory")
            lo = hi-1
            # +/-2ms admits bounded same-clock observation/quantization uncertainty.
            lo_age = (t-ts[hi])/1000-2.0
            hi_age = (t-ts[lo])/1000+2.0
            if hi_age < 0:
                raise ValueError("render precedes its future source")
            lower.append(lo_age);upper.append(hi_age)
            centers.append((lo_age+hi_age)/2);widths.append(hi_age-lo_age)
            latest = bisect_right(ts,t)-1
            pixel_lags.append(host[latest]["world_x"]-x)
        for row in arrival_rows:
            if row["case"] != case or row["epoch"] not in epochs:
                continue
            source = epochs[row["epoch"]]
            if not ts[0]+900000 <= row["wall_us"] <= ts[-1]-200000:
                continue
            elapsed=(row["wall_us"]-source["wall_us"])/1000
            if elapsed < -2:
                raise ValueError("arrival precedes source")
            receive.append(elapsed)
        if min(len(centers),len(receive)) < minimum:
            raise ValueError("insufficient aligned source/render/arrival observations")
        output["cases"].append({"case":case,"source_to_gpu_state_age_midpoint_ms":distribution(centers),
            "source_to_gpu_state_age_lower_ms":distribution(lower),
            "source_to_gpu_state_age_upper_ms":distribution(upper),
            "age_bracket_width_ms":distribution(widths),
            "source_to_accepted_hot_snapshot_ms":distribution(receive),
            "world_position_lag_px":distribution(pixel_lags),
            "render_delay_ms":distribution([r["delay_ms"] for r in client])})
    return output
