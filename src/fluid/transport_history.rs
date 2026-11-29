//! Previous accepted pressure increment from the momentum-transport projection.
//! Separate storage keeps the guess independent of the physical display fields.
use super::*;

pub(super) struct TransportHistory {
    load: wgpu::ComputePipeline,
    save: wgpu::ComputePipeline,
    bind: wgpu::BindGroup,
    pub(super) ready: bool,
}

impl TransportHistory {
    pub(super) fn new(ctx: &GpuContext, work: &wgpu::Buffer, history: &wgpu::Buffer) -> Self {
        let module = ctx
            .device
            .create_shader_module(wgpu::ShaderModuleDescriptor {
                label: Some("Transport pressure predictor"),
                source: wgpu::ShaderSource::Wgsl(include_str!("transport_history.wgsl").into()),
            });
        let layout = ctx
            .device
            .create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                label: Some("Transport pressure storage"),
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
        let pl = ctx
            .device
            .create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: None,
                bind_group_layouts: &[&layout],
                push_constant_ranges: &[],
            });
        let pipe = |entry| {
            ctx.device
                .create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
                    label: Some(entry),
                    layout: Some(&pl),
                    module: &module,
                    entry_point: Some(entry),
                    compilation_options: Default::default(),
                    cache: None,
                })
        };
        let bind = ctx.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("Transport pressure predictor"),
            layout: &layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: work.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: history.as_entire_binding(),
                },
            ],
        });
        Self {
            load: pipe("load_pressure"),
            save: pipe("save_pressure"),
            bind,
            ready: false,
        }
    }

    pub(super) fn transfer(&self, ctx: &GpuContext, n: u32, save: bool) {
        let mut enc = ctx.device.create_command_encoder(&Default::default());
        {
            let mut pass = ctx.compute_pass(&mut enc, Some("Transport pressure predictor"));
            pass.set_pipeline(if save { &self.save } else { &self.load });
            pass.set_bind_group(0, &self.bind, &[]);
            let g = groups(n);
            pass.dispatch_workgroups(g[0], g[1], g[2]);
        }
        ctx.queue.submit(Some(enc.finish()));
    }
}
