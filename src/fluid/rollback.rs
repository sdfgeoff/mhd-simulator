//! Transactional display-field publication with scratch sized for the viscosity
//! method actually used. The accepted face velocities have a separate backup.
use super::*;
pub(super) struct CompactRollback {
    layout: wgpu::BindGroupLayout,
    pipes: [wgpu::ComputePipeline; 4],
    pressure: wgpu::BindGroup,
    stress: Option<wgpu::BindGroup>,
    stress_live: bool,
}
fn bind(
    context: &GpuContext,
    layout: &wgpu::BindGroupLayout,
    field: &wgpu::Buffer,
    saved: &wgpu::Buffer,
) -> wgpu::BindGroup {
    context
        .device
        .create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("Fluid rollback lanes"),
            layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: field.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: saved.as_entire_binding(),
                },
            ],
        })
}
impl CompactRollback {
    pub(super) fn new(
        context: &GpuContext,
        field: &wgpu::Buffer,
        checkpoint: &wgpu::Buffer,
    ) -> Self {
        let shader = context
            .device
            .create_shader_module(wgpu::ShaderModuleDescriptor {
                label: Some("Fluid rollback lanes"),
                source: wgpu::ShaderSource::Wgsl(include_str!("rollback.wgsl").into()),
            });
        let layout = context
            .device
            .create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                label: Some("Fluid rollback storage"),
                entries: &[0, 1].map(|binding| wgpu::BindGroupLayoutEntry {
                    binding,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Storage { read_only: false },
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                }),
            });
        let pl = context
            .device
            .create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: None,
                bind_group_layouts: &[&layout],
                push_constant_ranges: &[],
            });
        let pipes = [
            "save_pressure",
            "restore_pressure",
            "save_stages",
            "restore_stages",
        ]
        .map(|stage| {
            context
                .device
                .create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
                    label: Some(stage),
                    layout: Some(&pl),
                    module: &shader,
                    entry_point: Some(stage),
                    compilation_options: Default::default(),
                    cache: None,
                })
        });
        let pressure = bind(context, &layout, field, checkpoint);
        Self {
            layout,
            pipes,
            pressure,
            stress: None,
            stress_live: false,
        }
    }
    pub(super) fn save_pressure(
        &mut self,
        ctx: &GpuContext,
        enc: &mut wgpu::CommandEncoder,
        n: u32,
    ) {
        self.stress_live = false;
        self.encode(ctx, enc, n, 0, &self.pressure);
    }
    pub(super) fn save_stages(
        &mut self,
        ctx: &GpuContext,
        enc: &mut wgpu::CommandEncoder,
        field: &wgpu::Buffer,
        n: u32,
    ) -> Result<u64, String> {
        let mut added = 0;
        if self.stress.is_none() {
            added = u64::from(n) * 32;
            ctx.ensure_memory(added, "Stabilized viscosity rollback")?;
            let buffer = ctx.device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("Stabilized viscosity rollback"),
                size: added,
                usage: wgpu::BufferUsages::STORAGE,
                mapped_at_creation: false,
            });
            self.stress = Some(bind(ctx, &self.layout, field, &buffer));
        }
        self.encode(ctx, enc, n, 2, self.stress.as_ref().unwrap());
        self.stress_live = true;
        Ok(added)
    }
    pub(super) fn restore(&self, ctx: &GpuContext, enc: &mut wgpu::CommandEncoder, n: u32) {
        self.encode(ctx, enc, n, 1, &self.pressure);
        if self.stress_live {
            self.encode(ctx, enc, n, 3, self.stress.as_ref().unwrap());
        }
    }
    fn encode(
        &self,
        ctx: &GpuContext,
        enc: &mut wgpu::CommandEncoder,
        n: u32,
        stage: usize,
        bind: &wgpu::BindGroup,
    ) {
        let mut pass = ctx.compute_pass(enc, None);
        pass.set_bind_group(0, bind, &[]);
        pass.set_pipeline(&self.pipes[stage]);
        let g = groups(n);
        pass.dispatch_workgroups(g[0], g[1], g[2]);
    }
}
