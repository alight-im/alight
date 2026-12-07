import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/tarwin-device/restart/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "TarwinDeviceRestart", path: "tarwin/device/restart/operator-contract")
enum TarwinDeviceRestartOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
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
        - `DriverRestartRuntime`, the serialized composition a DeviceKit manager
          shell can put behind one lock or actor. It feeds process, watchdog, IOMMU,
          containment, removal and replacement events to the center, owns the timer
          queue those events imply, consumes only live due timer tokens, keeps early
          or stale deliveries inert, drains bounded timer batches in deadline order,
          and closes the shell-side timer hole on removal even though the kernel's
          removal effect names only the group. It still returns ordered effects rather
          than executing process, kernel, memory or launch capabilities itself.
        - `DriverRestartTimerQueue`, the shell's exact ownership of replacement
          backoff timers. A node has at most one live timer, rearming retires every
          older token, due timers fire once in deadline order, bounded draining leaves
          the rest live, and superseded heap entries are compacted rather than
          accumulating with restart history. `applyRestartEffects` arms and disarms
          those timers directly from the orchestrator's effects, including the
          implicit cancellation when launch begins or the binding fails.
        - `RestartEffectSequencer` and `DriverRestartShellRuntime`, the shell-facing
          execution boundary. They keep every ordinary effect in causal order while
          making the restart-state handoff explicit under asynchronous memory
          operations: kernel containment is invoked under an exact group/epoch token,
          an uncertain invocation answer retries the same idempotent teardown rather
          than overlapping or forgetting it, zeroing is a tokened operation whose
          replacement start is held until the exact token completes, an uncertain
          answer retries the idempotent erasure under a fresh token rather than
          releasing the start early, and removal retires both kinds of token so a
          late completion can never launch a driver for a device that is gone.
          Independent replacements in a shared-process
          fan-out remain independent, and malformed zero/start pairing is rejected
          fail-closed instead of being paired by guesswork (DV-148).
        - `RestartShellCapabilities` and `DriverRestartShellExecutor`, the concrete
          invocation adapter a DeviceKit manager shell implements. The executor keeps
          the runtime pure: every process, watchdog, IOMMU, containment, zeroing,
          timer, launch, start and removal answer first enters the serialized
          decision machine, and only the resulting batch reaches capabilities. The
          adapter distinguishes invocation from completion, forwards kernel-failure,
          termination, withdrawal, containment, erasure, replacement, failure,
          removal and restoration effects in causal order, arms or disarms exact
          replacement timer tokens, and feeds asynchronous answers back through the
          same serialized edge. Raw declarative containment and zeroing effects are
          never invoked twice: only their exact tokened shell steps reach the
          capability. Batch timer fan-out is indexed by node so execution remains
          linear rather than rescanning scheduled timers for every step.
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
        """#)

        // tarwin-operator-conversion-source-end
    }
}
