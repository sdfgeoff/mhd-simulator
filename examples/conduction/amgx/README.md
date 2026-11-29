# Electrical multigrid predictor

The compact conduction example can use NVIDIA AMGX to predict corrections for the unit-voltage and motional potentials on its uniform finite-volume grid. Vulkan recomputes the physical face residual and terminal currents after each correction. If the predictor increases the residual, Vulkan restores the preceding split-precision potential and continues with native CG. An unavailable helper also falls back to native CG.

## Build and run

Build with a C++20 compiler, AMGX and the CUDA runtime. Set `AMGX_ROOT` and `CUDA_ROOT` to their installation prefixes. The executable and the Vulkan process must use the same physical GPU for the benchmark below. On a multi-GPU system, select the corresponding CUDA device and Vulkan adapter.

```sh
mkdir -p target/research
c++ -O3 -std=c++20 examples/conduction/amgx/predictor.cpp \
  -isystem "$AMGX_ROOT/include" -isystem "$CUDA_ROOT/include" \
  -L"$AMGX_ROOT/lib" -Wl,-rpath,"$AMGX_ROOT/lib" -L"$CUDA_ROOT/lib64" \
  -lamgxsh -lcudart -o target/research/charge-predictor
export MHD_CHARGE_PREDICTOR="$PWD/target/research/charge-predictor"
export MHD_CHARGE_CONFIG="$PWD/examples/conduction/amgx/classical.json"
cargo test --example conduction_probe predictor_matches_series_resistance_as_liquid_conductivity_changes -- --ignored
```

Run the existing `conduction_flow` command with these environment variables. Unset them to select native CG. The example reports native fine-grid CG work in `charge_iterations` and AMGX iterations in `charge_predictor_iterations`. Step wall time includes both.

## What the helper retains

1. The initial handshake sends grid dimensions, physical and contact parameters, and conductivity and material flags. The helper builds a sparse symmetric operator on the conducting region reachable from either terminal. A two-cell halo around the moving liquid reserves initially dry rows.
2. Vulkan sends each changed liquid conductivity as a cell index and a float. The helper updates the affected material region and recomputes hierarchy coefficients. Wetting outside the halo causes a rebuild from current properties.
3. Each correction transfers one float per voxel in each direction. The compact force buffer holds the packet while force is dead. Two nonoverlapping sections hold the correction and the saved low potential word. The preceding high word is saved in the PCG work vector. Neither backup requires a new full-grid allocation.
4. The helper releases its CUDA hierarchy before the last field export or an export with under 64 MiB of reported Vulkan headroom. It can recreate the hierarchy on the next solve.

## Measured scope

A prototype of this approach on the RTX 3060 Laptop GPU advanced the first 12 steps of the 120 A case in 57.92 s of coupled stepping. The matched baseline at commit `5d34435` took 144.38 s. These timings include the pressure and viscosity changes on the research branch. Charge alone took 21.20 s and 88.44 s respectively. At 36 µs the liquid-weighted relative velocity difference was 0.0162%, the maximum absolute liquid-fraction difference was 0.00000284, and the fluid masks matched. Initial CAD setup and final export are excluded. This short comparison covers the start of the forward pulse.

The 200-step comparison covered the complete 400 µs forward pulse, the reverse pulse, and the first 0.6 ms of fluid motion. The reference took 1,866.40 s and the candidate took 1,415.09 s (1.32×). At step 79, AMGX exhausted device memory updating the hierarchy on the 6 GiB laptop GPU. Native CG completed the remaining steps. The two runs had 179.855 and 179.795 nL below the exit, with mean downward outlet velocities of 1.07498 and 1.07466 m/s. Liquid-weighted velocity differed by 0.0305% in relative L2 norm. Both columns were attached at the saved endpoint. The electrical energy-balance defects were −4.00 and −1.33 µJ respectively, comparable to the approximately 3.06 µJ of mechanical work.

### Retaining the coarse hierarchy

Set `MHD_AMGX_LAGGED_HIERARCHY=1` to symmetrically scale the fine operator
by its current diagonal and reuse the coarse preconditioner across coefficient
updates. The right-hand side and returned correction use the matching change
of variables. Rows adjacent to changed diagonal entries also receive updated
scaling. Wetting outside the reserved support still triggers a new hierarchy.

With this policy and `MHD_COMPACT_FLUID_ROLLBACK=1`, the same RTX 3060 Laptop
GPU advanced the 200-step benchmark in 977.09 s versus 1,866.40 s on
`5d34435` (1.91×). The physical fine-grid residual and terminal tests accepted
every step. The helper supplied corrections on all 200 steps and rebuilt its
support six times. Charge took 361.17 s and the coupled fluid step took
615.91 s, including 548.20 s for the two pressure projections. The 0.6 ms
candidate and reference liquid-weighted velocities differed by 0.0483% in
relative L2 norm. The original and candidate summed absolute per-step
electrical work-balance errors were 4.1665 and 0.00150 µJ respectively.
