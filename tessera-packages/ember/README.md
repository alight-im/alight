# Ember

The client side of Ember 1, Tessera's graphics and accelerator API
(`tessera/roadmap/Ember.md`), and its backend for the paravirtual GPU.

## What is here

- `Ember`: contexts and epochs (section 4), textures with drain-gated
  destruction (sections 3 and 9), shared events as timelines that advance
  only on exact completion or failure (sections 11 and 12), and serial
  presentation queues with work-interval deadlines and separate GPU
  completion and compositor release (sections 13, 14 and 21). API-visible
  state is validated before anything is encoded (section 5). The target has
  no dependencies, allocates nothing after setup and compiles for Embedded
  Swift.
- `EmberTvGpu`: the `tessera.tvgpu` family backend. It encodes MosaicDisplay
  version 1 commands over the user-mode queue pair of section 29.4 through
  the guest driver's transport in `tarwin/drivers/tvgpu`.

Buffers, command buffers, pipelines, compute, video sessions and capture
are not implemented here.

## Evidence

`Tests/EmberTests` runs an Ember client against the paravirtual GPU's
device model with the shared queue pair as the only connection, and checks
the pixels the host compositor path produces. It also composes Tarwin's
fence timeline and device-recovery epochs from `tarwin/tarwin-gpu`. This is
a hosted test: the guest and device sides run in one process, without a
booted Tessera guest, a virtual machine, doorbell MMIO or interrupts. The
conformance exit of Ember.md section 30 needs the same path in a guest.

```sh
nice -n 10 swift test -j 2 --filter EmberTests
sh check-embedded.sh
```

## Exported shared events

A queue's shared event can be exported as a Tarwin fence (Ember.md sections 11 and 12, decision GP-061). Wrap the family backend in `EmberExportedPresentation(base:fence:value:)` and make the queue with `EmberPresentationQueue(context:exporting:)`: the event starts at the value the fence holds, and each time it advances, for the completion or the failure of exactly the work that was given that point, the queue calls the backend's `eventAdvanced(to:)` and the wrapper signals the fence. Submitting, a full ring, an empty poll and the compositor's release do not. A fence that refuses a signal is not signaled again (`fenceLost`).

`ember-tarwin/` is the package `EmberTarwin`: `EmberTarwinFence` makes the fence with `Fence.create` over a word of memory the driver shares with its device, signals it with `Fence.signal`, and exports it with reduced rights through `Handle.duplicate`. Run `nice -n 10 swift test -j 2 --filter EmberExportedEventTests` here, `--filter EmberTarwinFenceTests` in `ember-tarwin/`, and `--filter ExportedEventTests` in `tarwin/tarwin-gpu/gpu-kernel/` for the same queue against the kernel's fence space.
