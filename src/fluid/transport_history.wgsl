@group(0) @binding(0) var<storage,read_write> work:array<vec4<f32>>;
@group(0) @binding(1) var<storage,read_write> history:array<f32>;
@compute @workgroup_size(256)
fn load_pressure(@builtin(global_invocation_id) gid:vec3<u32>){
    let i=gid.x+gid.y*65536u;
    if i<arrayLength(&history){work[i].x=history[i];}
}
@compute @workgroup_size(256)
fn save_pressure(@builtin(global_invocation_id) gid:vec3<u32>){
    let i=gid.x+gid.y*65536u;
    if i<arrayLength(&history){history[i]=work[i].x;}
}
