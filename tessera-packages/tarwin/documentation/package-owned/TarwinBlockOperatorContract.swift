import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/tarwin-block/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "tarwin-block", path: "tarwin/block/operator-contract")
enum TarwinBlockOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Block scheduling, QoS bypass, barriers, replay epochs and removal. `IoQos(threadQos:ioCeiling:)` is the class a command is issued at: its thread's QoS under its job's I/O ceiling (section 20.2, decision ST-058). Hardware queue transport and timing are not verified.

        Run filtered package tests on the host. For an Embedded Swift object-only check of the real scheduler and completion-port binding without heap allocation, run `sh tests/BlockProfile/check.sh`. Host tests and cross-compiled objects do not demonstrate a booted Tarwin kernel.
        """#)

        DocText("Fixed pending-operation storage").docHeading(1).tocID("fixed-pending-operation-storage")

        DocMarkdown(#"""
        `BlockQueue` never allocates or compacts an array while the device operates.
        Registration takes an initialized caller-pinned slab of `BlockSlot` values whose
        count is the exact pending limit. One slot carries the scheduler command,
        state, replay epoch and client completion binding for the same operation, so a
        driver restart cannot disagree about which reservation belongs to a request.
        Scheduling order is the never-recycled request ID, not the slot address;
        terminal port work keeps its slot identity until DMA retirement and reservation
        release, while unbound scheduler completions clear the ID immediately.

        No scheduler operation scans the slab. The index is threaded through the slots
        (`QueueIndex.swift`): a list of empty slots, ID buckets, the scheduled
        operations in acceptance order, two range trees (reads, and operations that
        change blocks) that find the operations overlapping a range without visiting
        the rest, a count on each operation of the earlier conflicting operations it
        waits for and of the later ones waiting on it, one ready tree per hardware
        queue and ready level whose leftmost node is the oldest unblocked operation,
        the flushes in order, the pending replays in order, and terminal port work in
        release order. Accepting, issuing and
        completing an operation cost a few tree levels plus the operations whose
        blocks it overlaps; a restart and a removal visit each scheduled operation
        once. Per-queue state lives in the slab too, so a slab holds at least one slot
        per hardware queue. `PortBlockQueue` reserves each completion-port operation with the
        block operation's ID as its attachment, so `cancel` finds the slot through the
        ID index and then compares the whole token; its cost does not follow the slab
        (`testCancelCostDoesNotGrowWithTheStandingOperations`). The same benchmark
        drains each operation through `releaseTerminal`: terminal slots are already
        linked oldest-first, so the drain needs no caller-held IDs or slab scan.

        `SchedulerModelTests` holds the ordering rule written as a full rescan and
        checks, on random workloads over several queues, depths and class mixes with
        restarts and cancellations, that the scheduler issues exactly what the rule
        issues. `PortBlockModelTests` holds the port-backed lifecycle the same way:
        on random interleavings of submissions, publications, valid and forged
        replies, cancellations, in-order and out-of-order releases, restarts and
        removal, every operation drains in exactly the order it became terminal,
        produces exactly one completion packet, cancelled, successful or failed as
        the operation's own end requires, and returns its port credit, across
        driver restarts and device removal. `QueueScaleBenchmarkTests` compares one
        accept, issue and completion behind 64 and behind 32,768 standing operations.
        """#)

        DocText("Ordering rule").docHeading(1).tocID("ordering-rule")

        DocMarkdown(#"""
        An operation waits for every earlier scheduled operation whose blocks it
        overlaps, unless both are reads. On zoned media every write, FUA write,
        write-zeroes or atomic write also waits for earlier ones in the same zone,
        however disjoint their blocks are, because they share the zone's one write
        pointer; writes in different zones remain independent. A flush waits for
        everything accepted before it and holds back everything accepted after it. Among
        operations that may leave, the highest class goes first and the oldest within
        a class. One
        Utility or Background operation at most is in flight on a hardware queue.
        Background is held to its share while foreground work exists (below), with two
        exceptions that keep ordering from turning the throttle into a stall:
        Background work that a later operation waits on is not held back, and
        replays after a driver restart leave in acceptance order whatever their
        class, without QoS admission.
        """#)

        DocText("Background share (20.2, ST-064)").docHeading(1).tocID("background-share-20-2-st-064")

        DocMarkdown(#"""
        Background's share is one eighth of the blocks the device completed while
        foreground work (UserInitiated and above) and Background work competed for
        it. A completed transfer counts only if the other side had work scheduled at
        some time while it was in flight, so work done with the device to itself
        neither uses up the share nor earns credit toward it. The counted blocks live
        in a window of 64 MiB (`shareWindow`): when they reach it both sides are
        halved, so older work fades and one very large operation is forgotten after a
        bounded amount of foreground work. While no foreground work is scheduled
        Background is not throttled at all. While foreground work is scheduled,
        Background at or over its share waits, and Background under its share gets
        one lane on a hardware queue even when foreground work fills the queue depth.
        That lane (on a single-deep queue, that turn) is never taken from a
        foreground request that already had a lower-class request in flight ahead of
        it on the queue: Background takes it after the foreground requests accepted
        before the last Utility or Background request left the queue are issued, so a
        UserInteractive read waits for at most one lower-class request (ST-071).
        """#)

        DocText("Block driver channel (26.11, A.4)").docHeading(1).tocID("block-driver-channel-26-11-a-4")

        DocMarkdown(#"""
        `BlockQueue.publish` issues a request only after publication to the shared TarwinIPC ring succeeds. Completions must match the queue, driver epoch and an issued request. Protected payload grants are resolved again on replay; a restarted driver never inherits old IOVAs. The user driver imports the data-only `TarwinBlockWire` product, not the scheduler.

        Each 64-byte request is little endian. Word 0 holds version 1 (low 16), opcode and QoS (8 each); word 1 is zero. Request id, epoch, LBA, block count and vector-list IOVA are consecutive u64s at byte 8. List count, queue, zone action and zero occupy the final four u32s. An element is a u64 IOVA, u32 length and zero u32. A device must check total length, direction and current-domain grants, including the vector list. Completion word 0 holds version and status, word 1 the queue, followed by the request id and epoch. Unused words, including the tail on a 128-byte ring, are zero. The wire enums are train-private and distinct from syscall numbers.

        `BlockDeviceRegistration` is the control-plane device shape: a validated
        snapshot of `BlockLimits`, hardware queue count and per-queue depth, encoded
        in a record kind outside the data-ring operation range so it cannot decode as
        a request. Its scheduler constructors reuse exactly that shape and refuse a
        caller-pinned slab too narrow for the registered queue count, so composition
        cannot accidentally narrow features or fan out after registration. Decode is
        strict: unknown feature or enumeration bits, nonzero reserved words,
        impossible geometry and zero queue shape are all rejected rather than
        silently downgraded. The entire shape, including write-cache, zoned-model
        and inline-encryption key-slot evidence, fits inside the sixteen words a
        64-byte control record transports; nothing important is left to be zeroed
        accidentally at the ring boundary.

        `BlockControlWriter` is the driver instance's producer half of the same
        control ring. It owns the request-direction producer endpoint, publishes the
        immutable registration before health and retains at most the newest
        unpublished health report rather than building driver-side history under
        backpressure. Capacity leaves the same control record pending for bounded
        retry; a wrong endpoint or corrupted peer cursor is terminal. Its operations
        allocate nothing and are constant-time in device count and operation history.
        `BlockControlWriterScaleBenchmarkTests` drives 160,000 complete health
        submission, publication and consumer-removal turns through one real ring and
        checks that their cost does not grow with operation history.

        `BlockControlSession` consumes the driver instance's control ring in order.
        The composition binds one session to an authenticated nonzero device and
        driver-instance identity and to either the initial or replacement role. The
        first admitted record must be a registration; initial registration creates
        the directory entry, while replacement registration is admitted only when it
        preserves the published shape exactly. Later health reports pass the
        directory's current-driver and per-instance generation rules. A malformed or
        rejected record consumes only that record and is reported as evidence; a
        corrupted ring cursor is terminal endpoint evidence. Drains are bounded by
        the caller, allocate nothing and cost only the records consumed, so control
        ingestion cannot scan the registered-device set or retain unbounded history.

        `enumerateRegistered` is the control directory's bounded discovery surface
        for kernel composition. It walks a registration-order chain threaded through
        the same fixed slots and copies exact device, driver, registration and
        newest-health evidence to the caller's closure, never scanning empty slots
        or allocating a snapshot. A page cursor names the next unconsumed
        registration together with its incarnation. Removal of registrations behind
        the cursor does not invalidate it; removal or reuse of that exact
        registration does, because otherwise a caller could silently skip or repeat
        device evidence across structural mutation. Invalid cursors fail closed and
        enumeration restarts at `.start` under the composition's normal control
        serialization. Registration order is discovery order only: it is not a
        media, QoS or hardware-lane ordering rule.

        Geometry and feature limits gate flush, FUA, discard, zero, atomic-unit and whole-zone operations. Zone open/close/finish/reset actions are scheduler-owned command state and are replayed byte-exactly after driver restart; payload resolution supplies only DMA vector-list pins. Zone operations order against overlapping data or zone commands but do not act as device-wide barriers across disjoint zones. There is no downgrade from FUA/atomic to an ordinary write. The baseline virtio service currently registers scatter/gather reads and writes plus negotiated flush, single-range discard and write-zeroes. The package-local QTest in the guest driver drives this scheduler/driver exchange against a QEMU disk; it is not a Tarwin boot or a performance gate.
        """#)

        DocText("Driver-owned data rings").docHeading(1).tocID("driver-owned-data-rings")

        DocMarkdown(#"""
        `TarwinBlockDriver` is the driver half of the A.4 exchange, the counterpart of the kernel's ring fanout. A driver authorizes media work; it must never construct completion identity itself, because the request id, epoch and queue bind the completion to kernel scheduler state. The module makes that structural: the media backend returns only `BlockStatus`, and the ring owner builds the completion record from the validated request.

        `BlockDriverRingPair` is the synchronous form for host-like media whose service closure completes before the next request is consumed. It attaches to one immutable queue and epoch, consumes the request ring and produces on the completion ring. Once media work has run, exactly one completion exists: on the wire immediately, or retained privately in the pair and retried before any new request is consumed — never coalesced, rewritten or dropped for the life of the epoch instance. Malformed, stale and wrong-queue records are consumed once and counted but never completed, because their identity is not trusted evidence; consuming them keeps one hostile record from becoming permanent backpressure. Endpoint cursor corruption is terminal and latched. Every drain is caller-bounded, allocates nothing and stores no operation history beyond the one retained completion the exactly-once rule requires.

        `BlockDriverAsyncRingPair` is the asynchronous form for real storage hardware. A valid request is admitted only into a caller-pinned slot whose small lane-local token the backend is given; the slot carries the validated request's identity, so hardware completion reports the token and never a request id. A slot stays occupied from acceptance until its completion record has been transferred to the kernel ring — not merely until media finishes — which keeps the token unique and turns completion-ring backpressure into ordinary admission backpressure instead of duplicate media work or dropped completions. Malformed request records reaching the ring head are consumed even when every slot is occupied because they need no submission resource; a valid ring-head record consumed behind full slots is held as exactly one fixed private copy, is never media evidence, and is admitted before later ring records when a slot is freed (or dropped with the old epoch for scheduler replay, never completed). Retained completions publish oldest completion first, immediate backend refusals become terminal evidence without a later finish, and an unknown, duplicate or already released token is refused as backend confusion evidence. A zero request budget is a completion-only service turn and does not admit even that held copy to media.

        `BlockDriverRingSet` fans one pinned pair per hardware queue out into the device's multi-queue attachment (section 20.1, one ring pair per hardware queue). Service turns carry lane, per-lane-request and total-request budgets under a persistent round-robin cursor, so a continually busy or completion-blocked lane never starves the others and bounded service never scans operation history. `drainCompletions` is the explicit completion-only turn: it retries retained exactly-once replies under the same lane cursor without consuming a request record or starting media work, so recovery and completion-consumer wake handling can drain backpressure while admission is stopped. Endpoint corruption stops either turn with exact lane, ring-half and fault evidence. Retained-completion lane evidence is maintained incrementally, so wake/composition queries do not scan every attached hardware queue. The composition pins the pairs in hardware-queue order for the driver-instance lifetime; replacement uses fresh pairs under a fresh epoch after the kernel has drained the old backend rather than mutating live endpoint state.

        `BlockDriverSyncService` is the synchronous restart owner above that fanout. Its fanout carries the registered per-queue depth as immutable shape even though synchronous lanes do not need slot storage for it. `drainCompletions` is the explicit completion-consumer wake path: it retries retained replies without consuming a request or starting media work and without changing lifecycle state, because a zero request budget in the synchronous fanout is a hard no-lane boundary rather than a completion-only turn. `beginDrain` turns later service into completion-only drains even when caller code still supplies request budgets; because a synchronous backend has no asynchronous occupancy once its serialized service call returns, recovery reaches the drained boundary immediately in occupancy terms while still retrying retained completions opportunistically. Replacement is admitted only after that boundary, at exactly the next epoch and with unchanged queue count and depth. Removal is the other terminal end of the same admission-stop boundary: because synchronous media has no asynchronous occupancy, corrupt or full old-ring completion state cannot hold removal hostage. `isRemovalDrained` supplies the kernel scheduler's noncommitting drain proof without touching ring memory, so the driver remains retryable if kernel removal is refused; `finishRemoval` then makes the service permanently inert, later drains report the exact `.removed` stop without touching ring memory and no replacement can revive the removed driver instance. Unpublished old-epoch completions and unconsumed old-ring requests are never fabricated into driver acknowledgements: epoch advancement makes the former stale and the kernel scheduler replays the latter.

        The hosted multi-queue package exposes this ordering as `HostedBlockRestartableRingSetService`: one hosted media driver bound directly to the production synchronous restart owner. The binding derives the immutable control registration, serves real media during bounded drains, then makes drain completion-only before either installing fresh caller-pinned replacement lanes at exactly the next epoch or entering terminal removal through `finishRemoval`. It does not perform machine reset or revoke IOMMU authority itself; those remain the embedding worker's hardware-owner proof. Its loopback tests compose the kernel scheduler, real rings and the sparse image rather than a mock service boundary, so restart replay is measured against actual media bytes.

        `BlockDriverAsyncRingSet` gives asynchronous hardware the same fanout while keeping exact occupancy evidence. Its registration constructor refuses caller-pinned slot slabs whose depth differs from the registered hardware queue depth, so the control plane cannot advertise more submission resources than the driver instance actually owns. In-flight and retained-completion totals are updated only on lanes visited or hardware completions accepted; bounded service therefore remains proportional to work performed rather than to how many queues are attached. `drainCompletions` is the explicit completion-consumer wake path: unlike a zero operation budget beside a live media-start closure, admission is structurally absent, so the turn can publish retained exactly-once replies but cannot consume a request or start media. `BlockDriverAsyncService` is the driver-side restart owner above that fanout. `beginDrain` makes ordinary service consume no new media even if a caller still passes a request budget; accepted hardware work may still finish and recovery drains publish its completions. Replacement is refused until hardware in-flight occupancy is exactly zero; completion publication is retried opportunistically, but unpublished old-epoch completions become stale rather than blocking recovery. Replacement is then admitted only for the next epoch and unchanged hardware-queue geometry. Device removal uses the same exact zero-occupancy evidence but is terminal and independent of old-ring completion publication: corrupt completion endpoints remain terminal failure evidence yet cannot hold removal hostage once every hardware token has finished. `isRemovalDrained` is the noncommitting zero-occupancy proof the kernel removal operation can consume before the driver is made terminal. Once `finishRemoval` succeeds, hardware completion reports are refused, service drains report `.removed` without touching either endpoint and replacement is rejected as `.removed`. Requests never consumed by the old driver — or consumed only into the one fixed ring-head hold and never started on media — remain scheduler-owned issued work and replay into the replacement epoch rather than being completed or fabricated by the driver. `BlockDriverServiceScaleBenchmarkTests` measures the terminal removal proof, failure query, idempotent terminal transition and inert drain as flat beside a growth from 4 to 256 hardware queues.
        """#)

        DocText("Client completion ports").docHeading(1).tocID("client-completion-ports")

        DocMarkdown(#"""
        `PortBlockQueue` binds the driver scheduler to one-shot LibTessera I/O packets. Submission reserves a credit on the caller's retained port before exposing work to the driver, and can carry the submitting operation handle's owner identity into that reservation so handle teardown cancellation reaches the same block operation. Backpressure returns no request ID. Dispatch and driver reply validation use the same queue and epoch. An accepted reply ends the operation's hardware-queue occupancy and range ordering immediately; the slot then carries only terminal status, pinned-buffer retirement and the port reservation, so finished work cannot block the device while client buffers are being retired. Only a successful buffer retirement releases the credit into the port. Out-of-order driver replies stay ordered per client object on its port. Port closure discards packets, not outstanding DMA. `releaseTerminal` releases the oldest terminal operation without knowing its ID; a failed buffer retirement reports `retry` and leaves that operation, its pins and its credit intact.

        When draining a failed backend, stop publication first. Do not replay finished or cancelled operations. A failed drain or failed buffer retirement retains the pending references for retry. Remaining operations replay after an epoch change; permanent removal marks every live operation DeviceLost and `releaseTerminal` drains those terminal operations in order at the public ABI.

        `kernel-ports` (`TarwinBlockKernel`) is the kernel-side completion-port
        adapter. Its `BlockKernelRingPair` binds one hardware queue number to the
        A.4 request/completion endpoints constructed from one ring mapping and
        provides bounded publication and completion drains. A malformed, stale or
        duplicate driver completion is consumed once but retires nothing, so it
        cannot become permanent backpressure or scheduler truth; the drain's cost
        is the records transferred rather than a scan of live slots or other queues.
        Its `BlockKernelPorts` resolves only open PORT KOIDs for new
        reservations, retains the exact port object so outstanding work can finish
        or cancel against that object after close, revisits it under the real port lock
        and forwards ring events to the native port machine. Its integration tests
        compose that production provider with `BlockQosSubmission.stamped`, a real
        IPC ring and the port-backed scheduler, so the authenticated ceiling is the
        class on the published wire request and the terminal packet returns through
        the exact retained port object. The same composition carries operation-handle
        ownership into cancellation. Because the port machine reports cancellation
        beneath the port lock while scheduler state belongs to the device owner,
        `BlockKernelCancellationRouter` resolves the exact source object into fixed
        routing storage and `BlockKernelCancellationQueue` copies the whole operation
        token into per-device FIFO ingress. Admission amortizes one settlement and
        the next bounded publication turn settles ingress before exposing new work:
        teardown of one owner removes exactly its pending operation, publication
        cannot overtake the copied cancellation, and the cancellation finishes after
        buffer retirement while a different owner's stamped operation publishes
        unchanged through the shared port. A driver restart replays exactly the stamped
        command under the new epoch: the enforced class reaches the wire byte-identically,
        the operation keeps its one port credit rather than reserving again, a completion
        of the dead driver's epoch is not accepted, and the replayed operation still
        finishes through the exact retained port object.
        `BlockKernelPortDevice` is the production registered-device composition above
        that adapter. It has no unauthenticated constructor: the control directory must
        already resolve the device, the scheduler comes from the admitted registration's
        exact geometry and the ring fanout must contain one position-bound pair per
        registered hardware queue. Driver replacement is admitted at the control plane
        before data-ring exchange, requires unchanged registered geometry and exact
        old-backend drain evidence, and exchanges rings only after epoch recovery;
        removal requires that unchanged shape even when the admitted replacement
        instance is already the serving control driver, then erases control identity
        only after live work has become terminal.
        `BlockKernelPortCallMachine` supplies the production Object.wait, observer
        and Port.wait wakeup path over the kernel object space. Its
        `cancelBlockOperation` branch reports exact block ownership to a composed
        machine: routed reports stop in fixed device ingress, owned-but-refused reports
        never fall through to an unrelated backend, and only unowned sources or foreign
        kinds return `.unrouted` for the outer machine's ordinary cancellation path. Its
        retention directory is caller-pinned fixed storage sized by the composition;
        the adapter refuses fewer hash buckets than slots so a full directory cannot
        degenerate into a scan proportional to outstanding operations.
        Memory-object pinning remains the memory owner's provider boundary rather
        than block state.
        """#)

        DocText("Request and completion events").docHeading(1).tocID("request-and-completion-events")

        DocMarkdown(#"""
        Section 27.3 lets probes attach to block requests and completions. `publish`
        (on `BlockQueue` and `PortBlockQueue`), `BlockQueue.finish` and
        `PortBlockQueue.receive` take an `events` closure and call it with a
        `BlockEvent`: `request` once the record is in the driver's ring (a replay
        after a driver restart is reported again, marked as a replay), `completion`
        once a reply for an issued request of the current epoch has been accepted.
        A refused publication or a stale or forged reply reports nothing. The device
        owner forwards events to the device's probe hook point and trace ring; this
        package depends on neither, and without an observer the call is an empty
        closure (ST-046).
        """#)

        // tarwin-operator-conversion-source-end
    }
}
