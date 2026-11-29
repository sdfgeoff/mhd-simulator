// A scalar multiple of the last accepted motional change is a candidate initial
// guess. Its scale minimizes the fine-grid residual on the current conductivity.
// The private packed magnetic vector uses xyz only. Its fourth lane alternates
// between the historical direction and the old low potential for exact rollback.
@compute @workgroup_size(256)
fn motion_history_fit(@builtin(global_invocation_id) g:vec3<u32>, @builtin(local_invocation_index) lane:u32, @builtin(workgroup_id) group:vec3<u32>) {
    let i=flat_id(g);var v=vec4<f32>(0.);
    if i<cfg.dims.w && unknown(i) {
        let q=xyz(i);let center=bias[i].w;var ad=0.;
        for(var axis=0u;axis<3u;axis++){
            for(var sign=-1;sign<=1;sign+=2){
                var pos=q;pos[axis]+=sign;
                if valid(pos){let j=index(pos);let neighbor=select(0.,bias[j].w,unknown(j));
                    ad+=coefficient(i,j)*(center-neighbor);}
            }
        }
        v=vec4<f32>(work[i].y*ad,ad*ad,0.,0.);
    }
    reduce(v,lane,flat_group(group));
}
@compute @workgroup_size(256)
fn motion_history_reduce(@builtin(local_invocation_index) lane:u32){
    let v=sum_partials(lane);
    if lane==0u {
        var a=0.;
        if v.y>0. && abs(v.x)<1e30 && v.y<1e30 {a=clamp(v.x/v.y,-4.,4.);}
        scalars[1].z=a; scalars[1].w=scalars[0].y;
    }
}
@compute @workgroup_size(256)
fn motion_history_begin(@builtin(global_invocation_id) g:vec3<u32>){
    let i=flat_id(g);if i<cfg.dims.w {bias[i].w=unit_potential[i].w;}
}
@compute @workgroup_size(256)
fn motion_history_apply(@builtin(global_invocation_id) g:vec3<u32>){
    let i=flat_id(g);if i>=cfg.dims.w{return;}
    let direction=bias[i].w;let low=unit_potential[i].w;bias[i].w=low;
    if unknown(i){
        let old=work[i].x;let dx=scalars[1].z*direction+low;
        let high=bitcast<f32>(bitcast<u32>(old+dx)&0xfffffff8u);
        work[i].x=high;unit_potential[i].w=(old-high)+dx;
    }
}
@compute @workgroup_size(256)
fn motion_history_restore(@builtin(global_invocation_id) g:vec3<u32>){
    let i=flat_id(g);
    if i<cfg.dims.w && unknown(i){work[i].x=unit_potential[i].y;unit_potential[i].w=bias[i].w;}
}
@compute @workgroup_size(256)
fn save_motion_history(@builtin(global_invocation_id) g:vec3<u32>){
    let i=flat_id(g);if i>=cfg.dims.w{return;}
    let previous=unit_potential[i].y;
    bias[i].w=select(0.,(work[i].x-previous)+(unit_potential[i].w-bias[i].w),unknown(i));
    unit_potential[i].y=work[i].x;
}
