#include <algorithm>
#include <string>
#include <unistd.h>
// Research process: resident multigrid preconditioner on the initial component
// reachable from the terminals. The caller retains the fine operator and gates.
#include <amgx_c.h>
#include <array>
#include <bit>
#include <cuda_runtime_api.h>

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <stdexcept>
#include <vector>
using U = uint32_t;
struct Cell {
  float sigma, tag;
};
static float flag(Cell c) {
  return std::bit_cast<float>(std::bit_cast<U>(c.tag) & 0xffff0000u);
}
static U group(Cell c) { return std::bit_cast<U>(c.tag) & 65535u; }
template <class T> void get(T *p, size_t n) {
  if (fread(p, sizeof(T), n, stdin) != n)
    throw std::runtime_error("input truncated");
}
static FILE *reply;
template <class T> void send(const T *p, size_t n) {
  if (fwrite(p, sizeof(T), n, reply) != n || fflush(reply) != 0)
    throw std::runtime_error("output truncated");
}
static void ck(AMGX_RC rc) {
  if (rc != AMGX_RC_OK)
    throw std::runtime_error("AMGX error " + std::to_string(rc));
}
static void loglib(const char *s, int n) { fwrite(s, 1, n, stderr); }
int main(int argc, char **argv) {
  try {
    reply = fdopen(dup(STDOUT_FILENO), "wb");
    if (!reply || dup2(STDERR_FILENO, STDOUT_FILENO) < 0)
      throw std::runtime_error("log redirect");
    if (argc != 2)
      throw std::runtime_error("predictor needs a solver config");
    std::array<U, 4> d;
    std::array<float, 8> cfg;
    get(d.data(), 4);
    get(cfg.data(), 8);
    size_t n = d[3];
    if (size_t(d[0]) * d[1] * d[2] != n)
      throw std::runtime_error("bad dimensions");
    std::vector<Cell> cells(n);
    get(cells.data(), n);
    std::vector<int> rowid(n, -1), vertices;
    vertices.reserve(n);
    auto neighbors = [&](U i, auto &&visit) {
      U x = i % d[0], y = i / d[0] % d[1], z = i / (d[0] * d[1]),
        plane = d[0] * d[1];
      if (x)
        visit(i - 1);
      if (x + 1 < d[0])
        visit(i + 1);
      if (y)
        visit(i - d[0]);
      if (y + 1 < d[1])
        visit(i + d[0]);
      if (z)
        visit(i - plane);
      if (z + 1 < d[2])
        visit(i + plane);
    };
    // Reserve neighbouring air cells for motion of the interface on the fine
    // grid.
    std::vector<unsigned char> support(n);
    for (U i = 0; i < n; i++)
      support[i] = cells[i].sigma > 0;
    for (int ring = 0; ring < 2; ring++) {
      auto prev = support;
      for (U i = 0; i < n; i++)
        if (!prev[i] && flag(cells[i]) == 3)
          neighbors(i, [&](U j) {
            if (prev[j] && flag(cells[j]) == 3)
              support[i] = 1;
          });
    }
    auto append = [&](U i) {
      if (support[i] && flag(cells[i]) > 1 && rowid[i] < 0) {
        rowid[i] = 0;
        vertices.push_back(i);
      }
    };
    for (U i = 0; i < n; i++)
      if (cells[i].sigma > 0 && flag(cells[i]) <= 1)
        neighbors(i, append);
    for (size_t k = 0; k < vertices.size(); k++)
      neighbors(vertices[k], append);
    std::sort(vertices.begin(), vertices.end());
    int rows = vertices.size();
    for (int k = 0; k < rows; k++)
      rowid[vertices[k]] = k;
    std::vector<int> row(rows + 1), col;
    std::vector<float> val;
    col.reserve(size_t(rows) * 7);
    val.reserve(size_t(rows) * 7);
    std::vector<int> changing;
    auto fillrow = [&](int k, bool build) {
      U i = vertices[k];
      auto a = cells[i];
      int pos = build ? int(col.size()) : row[k];
      float diag = 0;
      bool dynamic = flag(a) == 3;
      auto set = [&](int j, float value) {
        if (build) {
          col.push_back(j);
          val.push_back(value);
        } else {
          val[pos++] = value;
        }
      };
      neighbors(i, [&](U j) {
        auto b = cells[j];
        if (!support[j])
          return;
        dynamic = dynamic || flag(b) == 3;
        float contact = ((flag(a) == 3) != (flag(b) == 3)) ? cfg[3] : 0;
        if (cfg[7] != 0 && ((group(a) == U(cfg[4]) && group(b) == U(cfg[5])) ||
                            (group(b) == U(cfg[4]) && group(a) == U(cfg[5]))))
          contact += cfg[6];
        float c = a.sigma > 0 && b.sigma > 0
                      ? 2 * a.sigma * b.sigma /
                            (a.sigma + b.sigma +
                             2 * contact * 1e6f / cfg[0] * a.sigma * b.sigma)
                      : 0.f;
        diag += c;
        if (rowid[j] >= 0)
          set(rowid[j], -c);
      });
      set(k, diag > 0 ? diag : 1.f);
      if (build && dynamic)
        changing.push_back(k);
    };
    for (int k = 0; k < rows; k++) {
      row[k] = col.size();
      fillrow(k, true);
    }
    row[rows] = val.size();
    // The optional lagged hierarchy only supplies a preconditioner. Both the
    // fine operator and change of variables track the current wetting state.
    const bool lagged = std::getenv("MHD_AMGX_LAGGED_HIERARCHY") != nullptr;
    std::vector<float> inv_sqrt, scaled;
    std::vector<int> adjacent_rows;
    auto scale_diagonal = [&](int k) {
      inv_sqrt[k] = 1.f / std::sqrt(val[row[k + 1] - 1]);
    };
    auto scale_row = [&](int k) {
      for (int p = row[k]; p < row[k + 1]; ++p)
        scaled[p] = (val[p] * inv_sqrt[k]) * inv_sqrt[col[p]];
    };
    if (lagged) {
      inv_sqrt.resize(rows);
      scaled.resize(val.size());
      std::vector<unsigned char> affected(rows);
      for (int k : changing)
        for (int p = row[k]; p < row[k + 1]; ++p)
          affected[col[p]] = 1; // includes the row's diagonal
      for (int k = 0; k < rows; ++k) {
        scale_diagonal(k);
        if (affected[k])
          adjacent_rows.push_back(k);
      }
      for (int k = 0; k < rows; ++k)
        scale_row(k);
    }
    auto &coefficients = lagged ? scaled : val;
    ck(AMGX_initialize());
    ck(AMGX_register_print_callback(loglib));
    AMGX_config_handle conf;
    AMGX_resources_handle res;
    AMGX_matrix_handle mat;
    AMGX_vector_handle b, x;
    AMGX_solver_handle solver;
    ck(AMGX_config_create_from_file(&conf, argv[1]));
    ck(AMGX_resources_create_simple(&res, conf));
    ck(AMGX_matrix_create(&mat, res, AMGX_mode_dFFI));
    ck(AMGX_vector_create(&b, res, AMGX_mode_dFFI));
    ck(AMGX_vector_create(&x, res, AMGX_mode_dFFI));
    ck(AMGX_solver_create(&solver, res, AMGX_mode_dFFI, conf));
    ck(AMGX_matrix_upload_all(mat, rows, row[rows], 1, 1, row.data(),
                              col.data(), coefficients.data(), nullptr));
    ck(AMGX_solver_setup(solver, mat));
    ck(AMGX_vector_bind(b, mat));
    ck(AMGX_vector_bind(x, mat));
    size_t free = 0, total = 0;
    cudaMemGetInfo(&free, &total);
    fprintf(stderr, "AMGX ready: %d rows, %.0f MiB device free\n", rows,
            free / 1048576.);
    U ready = 1;
    const U protocol = 0x4d484401;
    send(&protocol, 1);
    std::vector<float> packet(n), active(rows);
    U op;
    while (fread(&op, sizeof(U), 1, stdin) == 1) {
      if (op == 3) {
        U count;
        get(&count, 1);
        std::vector<std::array<U, 2>> delta(count);
        get(delta.data(), count);
        bool expand = false;
        for (const auto &entry : delta) {
          auto [i, bits] = entry;
          if (i >= n)
            throw std::runtime_error("invalid cell");
          cells[i].sigma = std::bit_cast<float>(bits);
          expand |= !support[i] && cells[i].sigma > 0;
        }
        if (expand) {
          U refresh = 2;
          send(&refresh, 1);
          break;
        }
        for (int k : changing)
          fillrow(k, false);
        if (lagged) {
          for (int k : changing)
            scale_diagonal(k);
          for (int k : adjacent_rows)
            scale_row(k);
        }
        ck(AMGX_matrix_replace_coefficients(mat, rows, row[rows],
                                            coefficients.data(), nullptr));
        if (!lagged)
          ck(AMGX_solver_resetup(solver, mat));
        send(&ready, 1);
        continue;
      }
      if (op != 1)
        throw std::runtime_error("bad predictor operation");
      get(packet.data(), n);
      for (int k = 0; k < rows; k++)
        active[k] = packet[vertices[k]];
      if (lagged)
        for (int k = 0; k < rows; ++k)
          active[k] *= inv_sqrt[k];
      ck(AMGX_vector_upload(b, rows, 1, active.data()));
      ck(AMGX_vector_set_zero(x, rows, 1));
      ck(AMGX_solver_solve_with_0_initial_guess(solver, b, x));
      AMGX_SOLVE_STATUS st;
      ck(AMGX_solver_get_status(solver, &st));
      if (st != AMGX_SOLVE_SUCCESS)
        throw std::runtime_error("unconverged external predictor");
      ck(AMGX_vector_download(x, active.data()));
      if (lagged)
        for (int k = 0; k < rows; ++k)
          active[k] *= inv_sqrt[k];
      std::fill(packet.begin(), packet.end(), 0.f);
      for (int k = 0; k < rows; k++)
        packet[vertices[k]] = active[k];
      int iterations;
      ck(AMGX_solver_get_iterations_number(solver, &iterations));
      if (iterations < 0)
        throw std::runtime_error("invalid iteration count");
      U work = iterations;
      send(&work, 1);
      send(packet.data(), packet.size());
    }
    ck(AMGX_solver_destroy(solver));
    ck(AMGX_vector_destroy(b));
    ck(AMGX_vector_destroy(x));
    ck(AMGX_matrix_destroy(mat));
    ck(AMGX_resources_destroy(res));
    ck(AMGX_config_destroy(conf));
    ck(AMGX_finalize());
    return 0;
  } catch (const std::exception &e) {
    fprintf(stderr, "AMGX predictor: %s\n", e.what());
    return 1;
  }
}
