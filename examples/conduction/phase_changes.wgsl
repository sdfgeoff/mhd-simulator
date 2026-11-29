// During phase refresh the previous step's force output is no longer live.
struct Params { dims:vec4<u32>,physical:vec4<f32>,control:vec4<u32>,extra:vec4<f32>,pair_contact:vec4<f32> }
struct Field { b:vec4<f32>,j:vec4<f32>,force_heat:vec4<f32>,applied:vec4<f32> }
@group(0) @binding(0) var<uniform> cfg:Params;
@group(0) @binding(1) var<storage,read_write> cells:array<vec2<f32>>;
@group(0) @binding(6) var<storage,read_write> changes:array<atomic<u32>>;
@group(0) @binding(7) var<storage,read> flow:array<Field>;
@compute @workgroup_size(1) fn clear_changes(){atomicStore(&changes[0],0u);}
@compute @workgroup_size(256)
fn update_changed_phase(@builtin(global_invocation_id) gid:vec3<u32>){
 let i=gid.x+gid.y*DISPATCH_ROW_WIDTH*256u;
 if i>=cfg.dims.w || cfg.control.y==0u {return;}
 let old=cells[i];
 if (bitcast<u32>(old.y)&0xffff0000u)!=bitcast<u32>(3.0) {return;}
 let sigma=clamp(flow[i].applied.z,0.,1.)*cfg.extra.x;
 if sigma!=old.x {
   cells[i].x=sigma;
   let k=atomicAdd(&changes[0],1u);
   atomicStore(&changes[1u+2u*k],i);
   atomicStore(&changes[2u+2u*k],bitcast<u32>(sigma));
 }
}
