// The viscosity cache writes pressure.yzw; stabilized RKC also writes velocity
// and force. All other result fields remain accepted until commit_fields.
struct Cell {velocity:vec4<f32>, pressure:vec4<f32>, force:vec4<f32>, reserved:vec4<f32>}
@group(0) @binding(0) var<storage,read_write> field:array<Cell>;
@group(0) @binding(1) var<storage,read_write> saved:array<vec4<f32>>;
fn flat(g:vec3<u32>)->u32{return g.x+g.y*65536u;}
@compute @workgroup_size(256)
fn save_pressure(@builtin(global_invocation_id) g:vec3<u32>){
    let i=flat(g);if i<arrayLength(&field){saved[i]=field[i].pressure;}
}
@compute @workgroup_size(256)
fn restore_pressure(@builtin(global_invocation_id) g:vec3<u32>){
    let i=flat(g);if i<arrayLength(&field){field[i].pressure=saved[i];}
}
@compute @workgroup_size(256)
fn save_stages(@builtin(global_invocation_id) g:vec3<u32>){
    let i=flat(g);if i<arrayLength(&field){
        saved[2u*i]=field[i].velocity;saved[2u*i+1u]=field[i].force;
    }
}
@compute @workgroup_size(256)
fn restore_stages(@builtin(global_invocation_id) g:vec3<u32>){
    let i=flat(g);if i<arrayLength(&field){
        field[i].velocity=saved[2u*i];field[i].force=saved[2u*i+1u];
    }
}
