"""Compare completed conduction_flow benchmarks at matching physical times."""

import argparse
import csv
import json
from pathlib import Path

import numpy as np

from hardware_flow_report import analyze_frame
from native_field_io import read_native_fields


def read_json(path):
    return json.loads(path.read_text())


def read_rows(path):
    with path.open(newline="") as stream:
        return list(csv.DictReader(stream))


def assess(run, exit_z):
    status = read_json(run / "run-status.json")
    step = status["accepted_steps"]
    if status["status"] != "complete" or step <= 0 or step != status["requested_steps"]:
        raise ValueError(f"{run} has an incomplete run")
    costs = read_rows(run / "iteration-costs.csv")
    current = read_rows(run / "current-diagnostics.csv")
    for rows in (costs, current):
        if [int(row["step"]) for row in rows] != list(range(1, step + 1)):
            raise ValueError(f"{run} has missing or unordered timesteps")
    stage_seconds = {
        key: sum(float(row[key]) for row in costs) * 0.001
        for key in costs[0] if key.endswith("_ms")
    }
    frame = run / f"frame-{step:08d}" / "metadata.json"
    meta = read_json(frame)
    if meta["step"] != step or not np.isclose(meta["time_s"], status["time_s"], rtol=1e-12, atol=0):
        raise ValueError(f"{frame} disagrees with terminal status")
    observables, _, _ = analyze_frame(frame, meta, exit_z)
    work = status["lagged_electrical_work_J"]
    heat = status["joule_generated_J"]
    mechanical = status["lagged_mechanical_work_J"]
    result = {
        "steps": step,
        "time_s": meta["time_s"],
        "stepping_s": stage_seconds["charge_wall_ms"] + stage_seconds["fluid_wall_ms"],
        "stage_seconds": {k.removesuffix("_ms"): v for k, v in stage_seconds.items()},
        "terminal_checks": status["charge_boundary_criteria"],
        "electrical_work_J": work,
        "joule_heat_J": heat,
        "lagged_mechanical_work_J": mechanical,
        "electrical_balance_defect_J": work - heat - mechanical,
        "peak_port_voltage_V": max(abs(float(row["voltage_V"])) for row in current),
        "below_tip_nL": observables["below_tip_nl"],
        "outlet_mean_uz_m_s": observables["exit_plane_mean_uz_m_s"],
        "front_z_mm": observables["front_z_mm_alpha_half"],
        "detached_regions": {
            t: len(regions) for t, regions in observables["connectivity_thresholds"].items()
        },
    }
    return result, status, current, meta, frame


def field_difference(ref_path, candidate_path, dims):
    shape = (*reversed(dims), 16)
    ref = read_native_fields(ref_path.parent / "fluid.bin", shape)
    candidate = read_native_fields(candidate_path.parent / "fluid.bin", shape)
    numerator = np.zeros(5)
    denom = np.zeros(5)
    max_fraction = 0.0
    masks_match = True
    for ref_plane, candidate_plane in zip(ref, candidate, strict=True):
        a = ref_plane.astype(np.float64)
        b = candidate_plane.astype(np.float64)
        du = np.sum((a[..., :3] - b[..., :3]) ** 2, axis=-1)
        uu = np.sum(a[..., :3] ** 2, axis=-1)
        alpha = a[..., 14]
        for i, weight in enumerate((1, alpha, (1-alpha)*a[..., 12])):
            numerator[i] += np.sum(weight * du)
            denom[i] += np.sum(weight * uu)
        for i, lane in enumerate((4, 14), start=3):
            numerator[i] += np.sum((a[..., lane] - b[..., lane]) ** 2)
            denom[i] += np.sum(a[..., lane] ** 2)
        max_fraction = max(max_fraction, float(abs(alpha - b[..., 14]).max()))
        masks_match &= np.array_equal(a[..., 12], b[..., 12])
    names = ("velocity", "liquid_velocity", "gas_velocity", "pressure", "liquid_fraction")
    return {
        "relative_L2": {
            name: float(np.sqrt(n/d)) if d > 0 else None
            for name, n, d in zip(names, numerator, denom, strict=True)
        },
        "max_absolute_fraction_difference": max_fraction,
        "fluid_masks_identical": bool(masks_match),
    }


def compare(reference, candidate, exit_z):
    a, b = [assess(path, exit_z) for path in (reference, candidate)]
    for key in ("grid", "project", "accepted_steps", "timestep_s", "tail_timestep_s",
                "charge_requested_relative_tolerance", "contact_resistivity_ohm_m2",
                "cu_ss_contact_resistivity_ohm_m2"):
        if a[1][key] != b[1][key]:
            raise ValueError(f"Different run setting {key}: {a[1][key]} vs {b[1][key]}")
    for key in ("dims", "origin_m", "cell_m", "time_s", "materials", "bodies"):
        if a[3][key] != b[3][key]:
            raise ValueError(f"Different final frame {key}")
    for u, v in zip(a[2], b[2], strict=True):
        if any(float(u[k]) != float(v[k]) for k in ("time_s", "timestep_s", "command_A")):
            raise ValueError(f"Different drive or timestep at step {u['step']}")
    return {
        "reference": a[0],
        "candidate": b[0],
        "coupled_step_speedup": a[0]["stepping_s"]/b[0]["stepping_s"],
        "final_fields": field_difference(a[4], b[4], a[3]["dims"]),
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--exit-z-mm", required=True, type=float)
    args = parser.parse_args()
    print(json.dumps(compare(args.reference, args.candidate, args.exit_z_mm * 1e-3),
                     indent=2, allow_nan=False))
