import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/tarwin-block/kernel-ports/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "tarwin-block/kernel-ports — TarwinBlockKernel", path: "tarwin/block/kernel-ports/operator-contract")
enum TarwinBlockKernelPortsOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Kernel-side completion-port provider of the block layer (Tarwin sections
        20.1 and 20.2): the join between the block scheduler's `IoPorts` boundary
        and the native kernel's real port objects, so port-backed block work runs
        against the same port machinery every other kernel client uses rather than
        a block-private imitation of it. It is a package of its own because the
        port-object owner depends on the call and scheduler packages, while the
        block scheduler itself remains independent of them. Tarwin section 8.1
        rule 1: compiled with strict memory safety.
        """#)

        DocText("What the integration guarantees").docHeading(1).tocID("what-the-integration-guarantees")

        DocMarkdown(#"""
        - `BlockKernelPorts` is the production `IoPorts`. A new reservation resolves
          only a live, still-open PORT KOID (`withOpenPort` runs beneath the port
          lock) and retains the exact port object behind it, so work already
          outstanding finishes or cancels against that object after the last
          closeable handle has closed the port, while close still refuses new work.
          Retention lives in a caller-pinned fixed hash directory: one slot per
          simultaneous unresolved operation port, buckets at least as many as slots
          so a full directory cannot collapse into lookups proportional to
          outstanding operations, and construction refuses a narrower table. A
          capacity refusal fails closed and leaves sticky `didOverflow` evidence that
          later slot reuse cannot erase. The adapter allocates nothing and stores no
          ring or packet data of its own.
        - `withLockedPort` revisits only a retained object. Ports whose reservation
          was never made, or whose last reference has already gone, are absent
          rather than silently resolved by KOID again: close must not resurrect
          them for an old operation. The final reference drop removes the directory
          entry before releasing the object reference, so no later lookup can race
          into a dying object, and the port space's destruction hook runs when that
          was the object's last reference.
        - `BlockKernelRingPair` is the kernel side of one hardware queue's A.4
          request/completion pair. Constructing both endpoints from one
          `IoRingMapping` binds that pair to its hardware queue number before the
          driver runs: bounded request publication cannot send that queue's work
          down another lane's endpoint, and bounded completion interpretation cannot
          retire another lane's completions. A malformed, stale, forged or duplicate
          completion is consumed exactly once but retires nothing, so hostile driver
          data cannot become permanent backpressure or scheduler truth. Each drain
          is an explicit budgeted turn and costs the records it transfers, never a
          scan of queues or operation history.
        - `BlockKernelControlRing` binds an authenticated `BlockControlSession` to
          the consumer endpoint constructed from the same control mapping. Initial
          versus replacement registration, health ordering and bounded hostile-record
          consumption remain the portable session's semantics; the kernel binding
          removes the wrong-endpoint call-site failure and carries polling mode and
          cursor-fatal evidence with the driver instance whose connection it is.
        - `BlockKernelRingSet` is the fixed multi-queue attachment over one pinned
          pair per hardware queue. It validates hardware-position bindings at
          construction, keeps persistent round-robin lane cursors and gives every
          publication or completion turn explicit lane, per-lane-record and
          total-record budgets. A full, idle or payload-blocked lane does not starve
          the others; endpoint corruption reports the exact lane and stops because
          the shared memory of that driver instance is no longer interpretable. The
          set copies no endpoint, stores no operation history and never scans the
          scheduler slab.
        - `BlockKernelPortDevice` is the production data-plane composition above
          that fanout. It can be constructed only from a live authenticated control
          registration, builds its `PortBlockQueue` from exactly that registration
          rather than transcribed geometry, submits client work only through
          `BlockQosSubmission.stamped`, and keeps terminal release separate from
          completion acceptance. Driver replacement is one ordered operation:
          control-plane admission of a different instance with the unchanged shape,
          validation of fresh position-bound replacement rings, publication stop,
          exact old-backend drain evidence, epoch recovery and only then exchange of
          the ring attachment. Removal uses the same drain-first rule, proves the
          control entry still carries this attachment's unchanged shape — the serving
          driver may already be the admitted replacement — and erases the control
          identity only after the scheduler has made its live work terminal.
        - `BlockKernelPortSpace` is the object-space boundary. `KernelPortSpace`
          satisfies it with the production lookups: open-port resolution under the
          port lock, retained-port revisits running the completion queue beneath
          `PortObject`'s ring and readiness machinery, and the object owner's
          destruction hook. None of these operations allocates or scans the object
          table.
        - `BlockKernelPortCallMachine` is the production event and wake provider
          over the native call kernel. Readiness wakes `Object.wait` sleepers and
          publishes observer work exactly as the IPC port context does, ring
          traffic goes to the port machine's event hook, and port completions wake
          the FIFO `Port.wait` sleepers by the same object-wait key — the port KOID
          at offset zero — that `KernelPortNotifications` uses. Event callbacks run
          beneath the port lock, so the machine only queues or publishes there and
          never reenters the port or the block queue; the scheduler change runs
          beneath the wait-table bucket lock while the actual switch or donation
          remains the call machine's work.
        """#)

        DocText("Composition evidence").docHeading(1).tocID("composition-evidence")

        DocMarkdown(#"""
        Run filtered package tests on the host. `PortSpaceTests` covers the
        retention directory against a real object header and completion port:
        rejection of a bucket table narrower than the slot count, outstanding work
        surviving port close while new work is refused, capacity failing closed with
        sticky overflow evidence and reuse never dropping the wrong reference,
        exact-object completion and wake routing, and close finishing without a
        packet while releasing the exact object. The integration tests compose the
        production provider with
        `BlockQosSubmission.stamped`, a real IPC ring and the port-backed
        scheduler: the authenticated ceiling is the class on the published wire
        request, owner cancellation selects exactly the mediated operation whose
        reservation carries that owner, a driver restart replays the stamped
        command byte-identically under the new epoch without reserving a second
        credit, a completion of the dead driver's epoch is refused, and the
        terminal packet returns through the exact retained port object.
        `RingPairTests` composes the pair with real ring memory and both scheduler
        forms: a one-record publication budget leaves the second operation pending
        rather than dropping it, wire requests carry the same operation IDs the
        scheduler accepted, malformed and stale driver completions are consumed and
        rejected before a valid completion retires exactly its operation, duplicate
        completion evidence retires nothing, port-backed completion acceptance still
        leaves buffer retirement and the port packet to terminal release, and
        completion-drain cost per record does not grow when the live-operation slab
        grows from 256 to 1,024 slots. `RingFanoutTests` composes two real ring
        mappings as one two-queue attachment: a one-lane publication budget visits
        the persistent round-robin lane rather than every endpoint, a one-record
        per-lane bound stops a busy lane from taking a whole multi-queue turn, an
        unresolved payload on one lane still lets the other publish, completion
        fanout consumes hostile wrong-operation evidence without retiring it before
        the exact record, and a pair bound to the wrong hardware position cannot
        construct the attachment. `PortDeviceTests` composes the production device
        attachment with authenticated control state, two real ring pairs, QoS
        stamping and the port-backed scheduler: construction before registration is
        impossible, a ceiling-capped client request reaches the registered lane with
        its enforced class, recovery is refused before replacement control admission
        and on failed drain evidence, successful recovery replays the same stamped
        operation byte-exactly under the new epoch on fresh rings with payload
        resolution re-entered, stale-epoch completion evidence is consumed without
        retiring work, terminal release returns the one port credit, removal erases
        control identity only after drain-backed terminal transition, a control entry
        after replacement control admission still removes the old data plane, a
        re-registered shape is not stolen by the stale attachment, and recovery at a
        full control directory and pending slab still replays every live operation
        exactly once across both hardware lanes.
        `ControlRingTests` composes the authenticated
        control binding with real ring memory and the fixed control directory:
        registration then health is admitted in order through the bound consumer,
        a one-record budget preserves the second record for the next turn, polling
        mode follows the endpoint, and a producer cursor outside A.4 bounds is
        terminal evidence without admitting registration state. `CallMachineTests`
        composes `BlockKernelPortCallMachine` with a real kernel object space, a
        real object wait table and real object headers: a readiness publication
        readies exactly
        the `Object.wait` sleepers whose armed mask intersects the object's signal
        word and hands the exact object to observer delivery, ring traffic reaches
        the port machine's event hook without waking or signalling, and
        `wakeBlockPort` readies `Port.wait` sleepers by the port wait key in arming
        order bounded by the completion count — never a sleeper of another port's
        key, never a degenerate count. These are host compositions over the native
        objects; they do not boot a Tarwin kernel.

        `check-embedded.sh` compiles this module together with
        `TarwinBlockQosKernel`, the lifecycle-worker fanout `TarwinBlockQosLifecycle`
        and the kernel modules they join as allocation-free freestanding Embedded Swift
        objects for the three kernel targets. Every compiler invocation is admitted
        through `swiftq`, and `TARGETS` can narrow the target list for a focused check.
        It is an object-only profile check; it does not link or boot a kernel.
        """#)

        DocText("Boundary").docHeading(1).tocID("boundary")

        DocMarkdown(#"""
        The package depends on the block scheduler and QoS enforcement for the
        operations it binds, on `tarwin-device` for the A.4 ring-mapping owner, on
        `tarwin-ipc` and its kernel object space for the ring and port machinery,
        on `tarwin-object` for object lifetimes and on the syscall providers for
        the call-machine contract. Memory-object pinning remains the
        memory owner's provider boundary rather than block state. The composition
        chooses where its lock order permits block submission to enter the
        scheduler; serialization is the device owner's existing serialization of
        one `PortBlockQueue` and its `IoPorts`, with port locks providing the
        object-side ordering.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
