// Research DC conduction: cell-centred finite volumes, insulated exterior,
// Dirichlet terminal cells, harmonic face conductivity. No CPU field solver.
struct Params {dims:vec4<u32>,physical:vec4<f32>,control:vec4<u32>,extra:vec4<f32>,pair_contact:vec4<f32>}
struct Field {b:vec4<f32>,j:vec4<f32>,force_heat:vec4<f32>,applied:vec4<f32>}
@group(0) @binding(0) var<uniform> cfg:Params;
// x = sigma / 1e6, y = terminal voltage or 2 for an unknown potential.
@group(0) @binding(1) var<storage,read_write> cells:array<vec2<f32>>;
@group(0) @binding(2) var<storage,read_write> work:array<vec4<f32>>;
@group(0) @binding(3) var<storage,read_write> partials:array<vec4<f32>>;
@group(0) @binding(4) var<storage,read_write> scalars:array<vec4<f32>>;
@group(0) @binding(5) var<storage,read> bias:array<Field>;
@group(0) @binding(6) var<storage,read_write> output:array<Field>;
@group(0) @binding(7) var<storage,read> flow:array<Field>;
// Unit/motional high words and their low corrections. The low words also
// accumulate updates to the active solution, without adding a storage binding.
@group(0) @binding(8) var<storage,read_write> unit_potential:array<vec4<f32>>;
var<workgroup> scratch:array<vec4<f32>,256>;
const DISPATCH_ROW_WIDTH:u32=65535u;
fn flat_id(g:vec3<u32>)->u32{return g.x+g.y*DISPATCH_ROW_WIDTH*256u;}
fn flat_group(g:vec3<u32>)->u32{return g.x+g.y*DISPATCH_ROW_WIDTH;}
fn groups()->u32{return (cfg.dims.w+255u)/256u;}
fn xyz(i:u32)->vec3<i32>{return vec3<i32>(vec3<u32>(i%cfg.dims.x,(i/cfg.dims.x)%cfg.dims.y,i/(cfg.dims.x*cfg.dims.y)));}
fn index(q:vec3<i32>)->u32{return u32(q.x)+cfg.dims.x*(u32(q.y)+cfg.dims.y*u32(q.z));}
fn valid(q:vec3<i32>)->bool{return all(q>=vec3<i32>(0))&&all(q<vec3<i32>(cfg.dims.xyz));}
// Flags are discrete half/integer values; their low16 mantissa bits carry
// material group tags without adding a storage buffer or growing each cell.
fn flag(i:u32)->f32{return bitcast<f32>(bitcast<u32>(cells[i].y)&0xffff0000u);}
fn material_group(i:u32)->u32{return bitcast<u32>(cells[i].y)&0x0000ffffu;}
fn unknown(i:u32)->bool{return cells[i].x>0.0&&flag(i)>1.0;}
fn contact(i:u32,j:u32)->f32{
 var r=0.0;if (flag(i)==3.0)!=(flag(j)==3.0){r=cfg.physical.w;}
 if cfg.pair_contact.w!=0.0{let a=material_group(i);let b=material_group(j);let ca=u32(cfg.pair_contact.x);let cb=u32(cfg.pair_contact.y);
  if (a==ca&&b==cb)||(a==cb&&b==ca){r+=cfg.pair_contact.z;}
 }return r;
}
fn coefficient(i:u32,j:u32)->f32{let a=cells[i].x;let b=cells[j].x;if a<=0.0||b<=0.0{return 0.0;}return 2.0*a*b/(a+b+2.0*contact(i,j)*1e6/cfg.physical.x*a*b);}
fn terminal(i:u32)->f32{if cfg.control.x==0u{return flag(i);}return 0.0;}
fn emf(i:u32)->vec3<f32>{if cfg.control.y==0u||cfg.control.x==0u{return vec3<f32>(0.0);}return cross(flow[i].b.xyz,bias[i].b.xyz);}
fn correction(i:u32)->f32{return unit_potential[i][cfg.control.x+2u];}
fn raw_difference(i:u32,j:u32)->f32{return (work[i].x-work[j].x)+(correction(i)-correction(j));}
fn potential_difference(i:u32,j:u32)->f32{let d=raw_difference(i,j);if cfg.control.x==0u{return d*cfg.physical.y;}return d+cfg.physical.y*((unit_potential[i].x-unit_potential[j].x)+(unit_potential[i].z-unit_potential[j].z));}
@compute @workgroup_size(256)
fn update_phase(@builtin(global_invocation_id) g:vec3<u32>){let i=flat_id(g);if i<cfg.dims.w&&cfg.control.y!=0u&&flag(i)==3.0{cells[i].x=clamp(flow[i].applied.z,0.0,1.0)*cfg.extra.x;}}
@compute @workgroup_size(256)
fn initial_guess(@builtin(global_invocation_id) g:vec3<u32>){let i=flat_id(g);if i<cfg.dims.w{var x=0.0;if unknown(i)&&cfg.control.z!=0u{x=unit_potential[i][cfg.control.x];}else{unit_potential[i][cfg.control.x+2u]=0.0;if cells[i].x>0.0&&!unknown(i){x=terminal(i);}}work[i]=vec4<f32>(x,0.0,0.0,0.0);}}
@compute @workgroup_size(256)
fn clear_solution(@builtin(global_invocation_id) g:vec3<u32>){let i=flat_id(g);if i<cfg.dims.w{var x=0.0;if cells[i].x>0.0&&!unknown(i){x=terminal(i);}unit_potential[i][cfg.control.x+2u]=0.0;work[i]=vec4<f32>(x,0.0,0.0,0.0);}}
@compute @workgroup_size(256)
fn save_motion(@builtin(global_invocation_id) g:vec3<u32>){let i=flat_id(g);if i<cfg.dims.w{unit_potential[i].y=work[i].x;}}
@compute @workgroup_size(256)
fn save_unit(@builtin(global_invocation_id) g:vec3<u32>){let i=flat_id(g);if i<cfg.dims.w{unit_potential[i].x=work[i].x;}}
fn diagonal(i:u32)->f32{
 let q=xyz(i);var d=0.0;
 for(var a=0u;a<3u;a++){for(var sign=-1;sign<=1;sign+=2){var n=q;n[a]+=sign;if valid(n){d+=coefficient(i,index(n));}}}
 return max(d,1e-30);
}
fn diagonal_offset()->u32{return groups()+(groups()+255u)/256u;}
@compute @workgroup_size(256)
fn prepare_diagonal(@builtin(global_invocation_id) g:vec3<u32>){
 let packet=flat_id(g);if packet>=(cfg.dims.w+3u)/4u{return;}
 var d=vec4<f32>(1.0);
 for(var lane=0u;lane<4u;lane++){let i=4u*packet+lane;if i<cfg.dims.w && unknown(i){d[lane]=diagonal(i);}}
 partials[diagonal_offset()+packet]=d;
}
fn cached_diagonal(i:u32)->f32{return partials[diagonal_offset()+i/4u][i%4u];}
fn dense_cg_group(slot:u32)->u32{
 if cfg.control.w==0u{return slot;}
 if slot>=cfg.control.w{return groups();}
 return u32(partials[diagonal_offset()+(cfg.dims.w+3u)/4u+slot].x);
}
fn rhs(i:u32)->f32{
 if !unknown(i){return 0.0;}let q=xyz(i);var b=0.0;
 for(var a=0u;a<3u;a++){for(var sign=-1;sign<=1;sign+=2){var n=q;n[a]+=sign;if valid(n){let j=index(n);if flag(j)<=1.0{b+=coefficient(i,j)*terminal(j);}b-=cfg.physical.x*coefficient(i,j)*0.5*(emf(i)[a]+emf(j)[a])*f32(sign);}}}
 return b;
}
fn matrix_value(i:u32,component:u32)->f32{
 if !unknown(i){return 0.0;}let q=xyz(i);var result=0.0;let v=work[i][component];
 for(var a=0u;a<3u;a++){for(var sign=-1;sign<=1;sign+=2){var n=q;n[a]+=sign;if valid(n){let j=index(n);var w=0.0;if unknown(j){w=work[j][component];}result+=coefficient(i,j)*(v-w);}}}
 return result;
}
// Form the physical residual from face differences. In particular, subtract
// terminal and adjacent potentials before multiplying by a large conductance.
fn residual_value(i:u32)->f32{
 if !unknown(i){return 0.0;}let q=xyz(i);var result=0.0;
 for(var a=0u;a<3u;a++){for(var sign=-1;sign<=1;sign+=2){var n=q;n[a]+=sign;if valid(n){let j=index(n);let c=coefficient(i,j);result+=c*raw_difference(j,i);result-=cfg.physical.x*c*0.5*(emf(i)[a]+emf(j)[a])*f32(sign);}}}
 return result;
}
fn reduce(value:vec4<f32>,l:u32,group:u32){
 scratch[l]=value;workgroupBarrier();
 for(var s=128u;s>0u;s/=2u){if l<s{scratch[l]+=scratch[l+s];}workgroupBarrier();}
 if l==0u&&group<groups(){partials[group]=scratch[0];}
}
@compute @workgroup_size(256)
fn reduce_blocks(@builtin(local_invocation_index) l:u32,@builtin(workgroup_id) group:vec3<u32>){
 let block=flat_group(group);let i=block*256u+l;var v=vec4<f32>(0.);
 if i<groups(){v=partials[i];}
 scratch[l]=v;workgroupBarrier();
 for(var s=128u;s>0u;s/=2u){if l<s{scratch[l]+=scratch[l+s];}workgroupBarrier();}
 if l==0u && block<(groups()+255u)/256u{partials[groups()+block]=scratch[0];}
}
fn sum_partials(l:u32)->vec4<f32>{let large=groups()>=4096u;let n=select(groups(),(groups()+255u)/256u,large);let offset=select(0u,groups(),large);var v=vec4<f32>(0.0);for(var i=l;i<n;i+=256u){v+=partials[offset+i];}scratch[l]=v;workgroupBarrier();for(var s=128u;s>0u;s/=2u){if l<s{scratch[l]+=scratch[l+s];}workgroupBarrier();}return scratch[0];}
@compute @workgroup_size(256)
fn clear_partials(@builtin(global_invocation_id) g:vec3<u32>){
 let i=flat_id(g);if i<groups(){partials[i]=vec4<f32>(0.);}
}
fn cg_active()->bool{return scalars[0].y>cfg.extra.y*cfg.extra.y*scalars[0].z;}
@compute @workgroup_size(256)
fn initialize(@builtin(global_invocation_id) g:vec3<u32>,@builtin(local_invocation_index) l:u32,@builtin(workgroup_id) group:vec3<u32>){
 let i=flat_id(g);var v=vec4<f32>(0.0);if i<cfg.dims.w{
  if unknown(i){let b=rhs(i);let r=residual_value(i);let z=r/cached_diagonal(i);work[i].y=r;work[i].z=z;work[i].w=0.0;v=vec4<f32>(r*z,r*r,b*b,0.0);}else if cells[i].x>0.0{work[i].x=terminal(i);}
 }reduce(v,l,flat_group(group));
}
@compute @workgroup_size(256)
fn initial_reduce(@builtin(local_invocation_index) l:u32){let v=sum_partials(l);if l==0u{scalars[0]=v;}}
@compute @workgroup_size(256)
fn apply_operator(@builtin(global_invocation_id) g:vec3<u32>,@builtin(local_invocation_index) l:u32,@builtin(workgroup_id) group:vec3<u32>){
 let dense=dense_cg_group(flat_group(group));if dense>=groups(){return;}let i=dense*256u+l;var v=vec4<f32>(0.0);if i<cfg.dims.w&&unknown(i){let a=matrix_value(i,2u);work[i].w=a;v.x=work[i].z*a;}reduce(v,l,dense);
}
@compute @workgroup_size(256)
fn alpha_reduce(@builtin(local_invocation_index) l:u32){let v=sum_partials(l);if l==0u{scalars[0].w=0.0;if cg_active()&&v.x>0.0{scalars[0].w=scalars[0].x/v.x;}}}
@compute @workgroup_size(256)
fn update_residual(@builtin(global_invocation_id) g:vec3<u32>,@builtin(local_invocation_index) l:u32,@builtin(workgroup_id) group:vec3<u32>){
 let dense=dense_cg_group(flat_group(group));if dense>=groups(){return;}let i=dense*256u+l;var v=vec4<f32>(0.0);if i<cfg.dims.w&&unknown(i){
  // Keep twenty high-word mantissa bits. Clearing thirteen bits made the low
  // word too large: subtracting adjacent nearly-equal copper potentials then
  // lost the tiny face drop at high conductivity contrast. The explicit
  // three-bit split retains a small low word without requiring f64/f16.
  let old=work[i].x;let increment=scalars[0].w*work[i].z+correction(i);let high=bitcast<f32>(bitcast<u32>(old+increment)&0xfffffff8u);
  unit_potential[i][cfg.control.x+2u]=(old-high)+increment;work[i].x=high;
  work[i].y-=scalars[0].w*work[i].w;let r=work[i].y;v=vec4<f32>(r*r/cached_diagonal(i),r*r,0.0,0.0);
 }reduce(v,l,dense);
}
@compute @workgroup_size(256)
fn beta_reduce(@builtin(local_invocation_index) l:u32){let v=sum_partials(l);if l==0u{scalars[1].x=0.0;if scalars[0].x>0.0{scalars[1].x=v.x/scalars[0].x;}scalars[0].x=v.x;scalars[0].y=v.y;}}
@compute @workgroup_size(256)
fn update_search(@builtin(workgroup_id) group:vec3<u32>,@builtin(local_invocation_index) l:u32){let dense=dense_cg_group(flat_group(group));if dense>=groups(){return;}let i=dense*256u+l;if i<cfg.dims.w&&unknown(i){work[i].z=work[i].y/cached_diagonal(i)+scalars[1].x*work[i].z;}}
@compute @workgroup_size(256)
fn true_residual(@builtin(global_invocation_id) g:vec3<u32>,@builtin(local_invocation_index) l:u32,@builtin(workgroup_id) group:vec3<u32>){
 let i=flat_id(g);var v=vec4<f32>(0.0);if i<cfg.dims.w&&unknown(i){let b=rhs(i);let r=residual_value(i);let z=r/cached_diagonal(i);work[i].y=r;work[i].z=z;v=vec4<f32>(r*z,r*r,b*b,0.0);}reduce(v,l,flat_group(group));
}
@compute @workgroup_size(256)
fn terminal_flux(@builtin(global_invocation_id) g:vec3<u32>,@builtin(local_invocation_index) l:u32,@builtin(workgroup_id) group:vec3<u32>){
 let i=flat_id(g);var v=vec4<f32>(0.0);if i<cfg.dims.w&&cells[i].x>0.0&&!unknown(i){let q=xyz(i);
  for(var a=0u;a<3u;a++){for(var sign=-1;sign<=1;sign+=2){var n=q;n[a]+=sign;if valid(n){let j=index(n);let f=coefficient(i,j)*(raw_difference(i,j)+cfg.physical.x*0.5*(emf(i)[a]+emf(j)[a])*f32(sign));v.x+=f;v.y+=abs(f);}}}
 }reduce(v,l,flat_group(group));
}
@compute @workgroup_size(256)
fn terminal_flux_reduce(@builtin(local_invocation_index) l:u32){let v=sum_partials(l);if l==0u{scalars[3]=v;}}
@compute @workgroup_size(256)
fn collect_fields(@builtin(global_invocation_id) g:vec3<u32>,@builtin(local_invocation_index) l:u32,@builtin(workgroup_id) group:vec3<u32>){
 let i=flat_id(g);var stats=vec4<f32>(0.0);if i<cfg.dims.w{
  let h=cfg.physical.x;let scale=cfg.physical.y;var jvec=vec3<f32>(0.0);var power=0.0;var divergence=0.0;let q=xyz(i);
  if cells[i].x>0.0{
   for(var a=0u;a<3u;a++){for(var sign=-1;sign<=1;sign+=2){var n=q;n[a]+=sign;if valid(n){let k=index(n);let sigma=coefficient(i,k)*1e6;let diff=potential_difference(i,k);let electric=diff/h+0.5*(emf(i)[a]+emf(k)[a])*f32(sign);let outward=sigma*electric;jvec[a]+=0.5*f32(sign)*outward;divergence+=outward/h;power+=0.5*outward*outward*(h*h*h/(cells[i].x*1e6)+h*h*contact(i,k));if flag(i)==0.5{stats.x+=outward*h*h;}if flag(i)== -0.5{stats.y+=outward*h*h;}}}}
  }
  let b=bias[i].b;output[i]=Field(b,vec4<f32>(jvec,divergence),vec4<f32>(cross(jvec,b.xyz),power/(h*h*h)),bias[i].applied);stats.z=power;stats.w= -dot(jvec,emf(i))*h*h*h;
 }reduce(stats,l,flat_group(group));
}
@compute @workgroup_size(256)
fn fields_reduce(@builtin(local_invocation_index) l:u32){let v=sum_partials(l);if l==0u{scalars[2]=v;}}

// Basis port reduction: identical face flux arithmetic/reduction order, no
// full-grid J/force/heat output and no work on nonterminal cells.
@compute @workgroup_size(256)
fn collect_ports(@builtin(global_invocation_id) g:vec3<u32>,@builtin(local_invocation_index) l:u32,@builtin(workgroup_id) group:vec3<u32>){
 let i=flat_id(g);var stats=vec4<f32>(0.0);if i<cfg.dims.w&&cells[i].x>0.0&&(flag(i)==0.5||flag(i)== -0.5){
  let h=cfg.physical.x;let q=xyz(i);
  for(var a=0u;a<3u;a++){for(var sign=-1;sign<=1;sign+=2){var n=q;n[a]+=sign;if valid(n){let k=index(n);let sigma=coefficient(i,k)*1e6;let diff=potential_difference(i,k);let electric=diff/h+0.5*(emf(i)[a]+emf(k)[a])*f32(sign);let outward=sigma*electric;if flag(i)==0.5{stats.x+=outward*h*h;}if flag(i)== -0.5{stats.y+=outward*h*h;}}}}
 }reduce(stats,l,flat_group(group));
}

// Finite-volume summation by parts: terminal power minus electrical face
// work equals minus the interior sum of potential times outward current.
@compute @workgroup_size(256)
fn audit_electrical_work(@builtin(global_invocation_id) g:vec3<u32>,
                         @builtin(local_invocation_index) lane:u32,
                         @builtin(workgroup_id) group:vec3<u32>) {
    let i=flat_id(g); var sums=vec4<f32>(0.);
    if i<cfg.dims.w && cells[i].x>0. {
        let pos=xyz(i); let h=cfg.physical.x; var outward_sum=0.;
        for(var a=0u;a<3u;a++){for(var side=-1;side<=1;side+=2){
            var pos_j=pos; pos_j[a]+=side;
            if valid(pos_j) {
                let j=index(pos_j); let drop=potential_difference(i,j);
                let electric=drop/h+.5*(emf(i)[a]+emf(j)[a])*f32(side);
                let current=coefficient(i,j)*1e6*electric*(h*h);
                outward_sum+=current;
                if side>0 {sums.z+=drop*current;}
            }
        }}
        let voltage=cfg.physical.y;
        let potential=(work[i].x+unit_potential[i].w)
                    +voltage*(unit_potential[i].x+unit_potential[i].z);
        let weighted=potential*outward_sum;
        if unknown(i) {sums.x=-weighted;sums.y=abs(weighted);}
        else {sums.w=weighted;}
    }
    reduce(sums,lane,flat_group(group));
}
