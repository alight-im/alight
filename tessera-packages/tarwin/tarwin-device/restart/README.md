# TarwinDeviceRestart

`TarwinDeviceRestart` is the DeviceKit-manager-side half of transparent driver
restart (Tarwin §19.6, DeviceKit §8.5). It complements, and does not replace,
the kernel sequencer in `tarwin-device/kernel` and the block/network data-path
bridges in `tarwin-device/restart-paths`.

The package contains these pieces:

- `IsolationLeaseTable`, the manager's indexed inventory of IOMMU-group
  membership and live `GroupLease` values. At most one live lease may exist for
  an inseparable group; replacement epochs strictly increase; removal of any
  member invalidates the group's lease; stale or foreign leases are rejected
  without scanning unrelated devices.
- Reset escalation and containment types. Function-level reset is preferred,
  then bus reset, then platform reset. An uncertain reset is retried, never
  optimistically treated as complete; a device with no reset mechanism cannot
  complete containment and therefore cannot be handed to a replacement.
- `DriverRestartOrchestrator`, the serialized per-binding restart machine. A
  crash, watchdog hang or IOMMU fault terminates the old instance and starts
  kernel containment immediately; a replacement is still gated on both process
  end and the containment completion for the exact old epoch. Restart backoff
  and exhaustion follow DeviceKit §8.5.4, replacement start failures consume
  the same budget, and removal is the only path that completes pending work as
  `DeviceRemoved`. `DriverRestartOrchestratorTable` indexes orchestrators by
  node, group and process so manager events do not scan unrelated devices.
- `DriverRestartCenter`, the composition of the isolation inventory and the
  orchestrator table. It is the manager decision point that retires lease
  authority when containment is ordered, admits a replacement lease only when
  both sides accept the same node/group/process/epoch, retires exhausted
  candidates for the next matching driver, and forgets terminal removed
  bindings rather than letting hot-plug history grow without bound.
- `DriverRestartTimerQueue`, the shell's exact ownership of replacement
  backoff timers. A node has at most one live timer, rearming retires every
  older token, due timers fire once in deadline order, bounded draining leaves
  the rest live, and superseded heap entries are compacted rather than
  accumulating with restart history. `applyRestartEffects` arms and disarms
  those timers directly from the orchestrator's effects, including the
  implicit cancellation when launch begins or the binding fails.
- `RestartStateStore`, the crash-safe typed binary format inside the driver
  restart-state Memory object of DeviceKit §8.5.2, together with
  `RestartStateHandoffController`, the manager-side decision of whether the
  region is preserved or zeroed for a replacement. The store is double-slot:
  payload and metadata are written to the inactive slot first, a flush boundary
  follows, and the paired sequence words are the commit. The metadata is bound
  to the same sequence, so an interrupted overwrite cannot reappear as the
  older state it replaced. State is not authenticated; it is private
  to the driver, which is already the trust boundary for its own recovery
  state. The format detects tearing and accidental corruption rather than
  protecting the manager from the driver.

The restart-state object is at most 1 MiB, as specified. Nothing in this
package uses JSON or allocates in the kernel. The orchestrator is regular
manager-side Swift; the kernel's allocation-free machinery remains in the
kernel packages.
