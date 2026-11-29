@compute @workgroup_size(256)
fn pack_residual(@builtin(global_invocation_id) g: vec3<u32>) {
    let packet = flat_id(g);
    if packet * 4u >= cfg.dims.w { return; }
    var values = vec4<f32>(0);
    var previous_low = vec4<f32>(0);
    for (var lane = 0u; lane < 4u; lane++) {
        let i = 4u * packet + lane;
        if i < cfg.dims.w && unknown(i) { values[lane] = work[i].y; previous_low[lane] = correction(i); }
    }
    output[packet] = values;
    output[(cfg.dims.w + 3u) / 4u + packet] = previous_low;
}
@compute @workgroup_size(256)
fn apply_guess(@builtin(global_invocation_id) g: vec3<u32>) {
    let i = flat_id(g);
    if i >= cfg.dims.w || !unknown(i) { return; }
    let old = work[i].x;
    work[i].w = old;
    let increment = output[i / 4u][i % 4u] + correction(i);
    let high = bitcast<f32>(bitcast<u32>(old + increment) & 0xfffffff8u);
    unit_potential[i][cfg.control.x + 2u] = (old - high) + increment;
    work[i].x = high;
}
@compute @workgroup_size(256)
fn restore_guess(@builtin(global_invocation_id) g: vec3<u32>) {
    let i = flat_id(g);
    if i >= cfg.dims.w || !unknown(i) { return; }
    work[i].x = work[i].w;
    unit_potential[i][cfg.control.x + 2u] = output[(cfg.dims.w + 3u) / 4u + i / 4u][i % 4u];
}
