// Mean-free CG residuals on the selected connected Neumann pressure block.
// The independent physical residual retains its original, unprojected norm.
@compute @workgroup_size(256)
fn pressure_residual_mean(@builtin(local_invocation_index) l:u32,@builtin(workgroup_id) group:vec3<u32>){
 // Group zero uses the dense reduction for the largest chamber. Additional
 // groups own disjoint cell lists, so their reductions require no atomics.
 if group.x>0u {
   let descriptor=bitcast<vec4<u32>>(scalars[4u+group.x]);
   let offset=descriptor.x;
   let count=descriptor.y;
   var sum=0.;
   for(var k=l;k<count;k+=256u){
     let slot=offset+k;
     let i=bitcast<u32>(scalars[slot/4u][slot%4u]);
     sum+=work[i].y;
   }
   reduce[l]=vec4<f32>(sum,0.,0.,0.);
   let mean=sum_group(l).x/f32(count);
   for(var k=l;k<count;k+=256u){
     let slot=offset+k;
     let i=bitcast<u32>(scalars[slot/4u][slot%4u]);
     work[i].y-=mean;
   }
   return;
 }
 let total=pressure_total(l);if l==0u{scalars[2].y=total.w*p.initial.w;}
}
fn project_pressure_residual(gid:vec3<u32>,l:u32,group:vec3<u32>,initial:bool){
 if group_id(group)>=count_groups(){return;}
 let i=flat_id(gid);var value=vec4<f32>(0.);
 if i<p.dims.w&&mask[i]!=0u&&(initial||scalars[1].z<0.5){
  let r=work[i].y-select(0.,scalars[2].y,(mask[i]>>2u)==p.gauge.x);let d=cached_diagonal(i);work[i].y=r;
  if initial{work[i].z=r/d;}
  // The floating component retains every equation. Only the pinned
  // components need a bound for their omitted physical row.
  value=vec4<f32>(r*r/d,r*r,select(r*r,0.,floating_cell(i)),0.);
 }
 reduce[l]=value;let total=sum_group(l);if l==0u{
  let old=partials[group_id(group)];
  partials[group_id(group)]=vec4<f32>(total.x,select(total.y,old.y,initial),select(total.z,old.z,initial),0.);
 }
}
@compute @workgroup_size(256)
fn pressure_initial_subspace(@builtin(global_invocation_id) gid:vec3<u32>,@builtin(local_invocation_index) l:u32,@builtin(workgroup_id) group:vec3<u32>){project_pressure_residual(gid,l,group,true);}
@compute @workgroup_size(256)
fn pressure_residual_subspace(@builtin(global_invocation_id) gid:vec3<u32>,@builtin(local_invocation_index) l:u32,@builtin(workgroup_id) group:vec3<u32>){project_pressure_residual(gid,l,group,false);}
