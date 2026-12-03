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
