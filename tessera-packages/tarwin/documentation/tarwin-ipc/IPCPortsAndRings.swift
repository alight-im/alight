import DocKit

/// Conceptual documentation of Tarwin's completion ports and port rings:
/// the ring wire protocol of section 10.5, submission execution and its
/// asynchronous-call table, parked channel work, dedicated polling CPUs and
/// the memory-manager pinning that gives a ring its bytes.
///
/// Converted from the port and ring sections of
/// `tessera-packages/tarwin/tarwin-ipc/README.md` and
/// `tarwin-ipc/ring-memory/README.md` with the ring decisions of
/// `docs/decisions.md`; the markdown originals remain canonical until the
/// DocKit pipeline renders this tree end-to-end.
@DocPage(title: "Tarwin IPC ports and rings", path: "tarwin/ipc/ports-and-rings")
enum IPCPortsAndRings {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A port is a completion queue: any thread may wait on it, waiting threads form a work pool woken one per completion, and every asynchronous operation of the object model — signal waits, timers, channel write, read and call, and every other asynchronous system call — delivers exactly one completion there. A port may additionally be created with rings (section 10.5): a submission ring of 64-byte operation records and a completion ring of 64-byte completion records in a Memory object shared between the process and the kernel.
        """#)

        DocText("The port without rings").docHeading(1).tocID("port")

        DocText(#"""
        `Port.wait` dequeues up to the count the caller names; waiting threads are woken one per completion, the longest waiting first. `Port.wait` with a maximum of zero is `InvalidArgument`, because the operation cannot satisfy "dequeues up to max" while blocking for at least one completion and returning zero would be indistinguishable from timeout. A thread sleeping in `Port.wait` is cancelled when the name it waits through is closed. The kernel port wait on a port with a bound completion ring returns `Busy`: the shared ring is the sole completion-record consumption path for that port, and the public `Port.wait` on a ring port first drains that ring in user space, entering the private `Port.enter` kernel call only when it must consume submissions or sleep.
        """#)

        DocText(#"""
        Completions are written in completion order per object. A completion reserves its slot in the port's bounded capacity when its operation is taken on, not when it fires: reserving at submission is what lets every taken-on operation promise exactly one completion whatever happens later, and exhausting the port's reservations refuses the operation at submission rather than losing its completion. A full completion ring holds completions in the kernel, bounded by the port's capacity, until space is available; nothing is lost.
        """#)

        DocText(#"""
        Closing a port is not backend cancellation. It discards completions not yet consumed and reports only the signal observers their backends still own, so those backends can detach the operations from the object being observed. The port keeps an intrusive chain of live signal operations — pending and cancelling, never other asynchronous operations, completed slots or spare capacity — and close walks exactly that chain. The operation therefore stays constant-time as unrelated pending work, reserved capacity and completed history grow, which the close scale benchmark checks by comparing small and large slabs with different populations of live non-signal operations after the same amount of completed work.
        """#)

        DocText("Waiting threads lend their class").docHeading(1).tocID("completion-lending")

        DocText(#"""
        A thread blocked on a port lends its scheduling class to the thread producing work that will complete on that port (section 12.2 rule 3; decision IP-051). Because a port wait names no single operation, `PortCompletionWaits` pairs each blocked thread with exactly one recorded operation: one nobody lends to, or else the oldest. Lenders move when work arrives, completes or loses its worker so no operation is left unraised beside an operation with two lenders. Work still queued with no known server thread is not recorded and lends nothing; a thread paired with its own operation lends nothing; a deadline-class waiter lends `UserInteractive`.
        """#)

        DocText(#"""
        `PortCompletionLending` is the composition boundary for that rule. It wraps the port's sleep scheduler: enrollment records the calling thread in the pinned lending table before arming the base sleep ticket, both under the port lock, and rolls the record back if the base ticket cannot be installed. A terminal park removes the record for wake, timeout and cancellation alike; passing a wake changes nothing because the passing thread has already stopped waiting. The work half is explicit at the asynchronous-operation boundary: begin it when a known server thread dequeues work whose completion will be posted to the port, end it when that completion is posted, cancelled or failed, and release the owner before that thread leaves the scheduler. Every mutation runs under the scheduler's propagation lock, so no second lock is introduced beneath the port lock, and table storage remains fixed and caller-pinned.
        """#)

        DocText(#"""
        In the native kernel composition the shared table travels on `KernelCallRouting`. `KernelServiceContext` begins work when a server thread dequeues an asynchronous `Channel.call` transaction, using the caller-end KOID and transaction as the stable key; reply routing, expiration, peer close and cancellation end exactly that key. Parked ring reads and writes instead use the exact triple of completion port, source object and generation-checked port serial: the thread that takes the deferred work becomes its owner when execution starts, and the central completion and cancellation finish paths end it only after the operation and its completion publication are finished. `KernelPortWaiter` enrolls terminal port waiters in the same table and rolls them back when sleep-ticket enrollment fails, while joining a ring port context copies the routing table into its port context. The kernel composition's thread-exit path must release the exiting owner through `KernelCallRouting.releaseCompletionOwner`, preventing a dead server thread from retaining lenders. The portable transaction table exposes the activation-checked completion identity without consuming the response match, so dequeue and terminal paths agree without scanning or allocation.
        """#)

        DocText("The submission ring").docHeading(1).tocID("submission-ring")

        DocText(#"""
        Ring sizes are powers of two from 64 to 65,536 entries. LibTessera writes operations to the submission ring; the kernel consumes them when a thread calls `Port.enter`, which also waits for completions, or continuously when the port belongs to a process with a dedicated polling CPU. `PortSubmission` and `PortCallSubmission` are the canonical record spellings in both directions: their constructors validate and encode a core object operation or a namespace-one system call into exactly the object and argument lanes the kernel decodes, so no userspace producer duplicates lane assignments. The core object operations occupy those lanes directly, and every other asynchronous system call travels by its train call number in opcode namespace one, with the ring's own port as the destination and the key lane the key. A call with more operands than the lanes hold puts the address of an argument block with the rest in the last lane. Numbering ring operations by the call number the train already assigns needs no second registry that could drift from the system-call table, and reusing the system call's operand order lets one decoder serve both entries. Completion consumption is symmetric: a consumer pops a record and decodes it with `PortPacket(record:)` rather than repeating word positions in each port pump.
        """#)

        DocText(#"""
        A call that has a core opcode, a number the train does not assign or a namespace no backend carries completes `Unsupported`; the first two never reach a backend. `PortRingAsyncCallTable` joins the independent owners of namespaced calls at boot: fixed caller-pinned slots route one call number to one pinned backend context through a non-capturing adapter, without allocation or a ring-turn scan of unrelated operations. The package that implements the call as a system call decodes the same operands, reserves the completion in the ring port's queue instead of resolving a port handle, and returns submitted, capacity (the record stays in the ring) or a terminal result with the call's completion kind.
        """#)

        DocText("Ring execution and parked work").docHeading(1).tocID("execution")

        DocText(#"""
        A ring turn holds the caller's handle table and the port. Operations whose other locks nest inside those two cannot be carried out in the turn, so the turn parks them: `KernelRingChannelWork` checks a channel record's handle, its type and its right, reserves the completion and parks the operands with the reservation. When the turn's locks are dropped the entering thread drains what the port has parked, one thread at a time and oldest first, so the messages of a channel are written in submission order whichever thread entered. An operation that `Port.cancel` or the close of its handle name reached first is not carried out and completes as Cancelled.
        """#)

        DocText(#"""
        The same discipline governs lock ordering the other way: an observer list or a timer shard is locked before a port everywhere else, so a ring turn takes them only without waiting. When a delivery or a fire holds the lock the backend answers busy, nothing is completed, the record stays in the submission ring and a later turn carries it out. A port holds at most its capacity of parked operations; further records stay in the submission ring until completions are read. A caller that may not sleep takes its turn again after draining, so its own operations are reported by the `Port.enter` that consumed them.
        """#)

        DocText(#"""
        A read submitted through a ring narrows its output capacities to one maximum legal message before pinning, exactly as the system-call form does: bytes past those limits are never accessed, so a wide capacity cannot make the pin's cost or refusal depend on transport width the kernel can never write. A write's counts are input dimensions instead, and an oversized write remains malformed rather than being truncated. Completions carry what the calls return: byte and handle counts in the result words, and for `BufferTooSmall` the bytes the message needs in the detail word.
        """#)

        DocText("A CPU dedicated to a service's rings").docHeading(1).tocID("polling")

        DocText(#"""
        Section 10.5 rule 2 lets a system service have a CPU that consumes its rings continuously, so the service never enters the kernel to submit. Dedicated ring polling is three pieces (decision IP-053). `RingPollDirectory` records every ring port under its owner process and which CPU, if any, is dedicated to that process: one CPU serves one process, one process holds one CPU, and a grant that arrives after the ports exist covers them. Admission asks the `Power` resource's policy. The polling pass is the body of the CPU's loop: a bounded number of turns round robin over the process's ports, reporting quiet once a whole round consumed nothing so the loop can relax the CPU without ever waiting for a notification.
        """#)

        DocText(#"""
        A polled ring is in the busy state of the ring protocol: the kernel side neither declares itself idle on the request ring nor arms a notification on the completion ring, so the process never has to enter the kernel to be heard. Revoking a grant does not free the CPU at once; its passes first give each polled ring one ordinary turn, which declares idle and rechecks the producer cursor, and only then is the CPU released. Without the busy state an empty polled turn would raise the idle flag, the process would call `Port.enter` for every burst and the dedicated CPU would save nothing; handing rings back through an ordinary turn closes the window in which a submission published during polling would have no consumer and no notification.
        """#)

        DocText("Where a ring's bytes come from").docHeading(1).tocID("ring-memory")

        DocText(#"""
        The rings live in a Memory object shared between the process and the kernel. `TarwinIPCMemory` (decision IP-083) is the memory manager's side of the pin: `PortRingPins` pins a range of a memory object — every page committed, private to the object and unmovable — and maps its frames, in order, at consecutive pages of a window of kernel addresses, so the port has its rings as one run of bytes wherever the frames lie. Pin and drain run in the memory worker; release runs in any context and only marks the pin, and drain takes released ranges out of the window on every processor before unpinning a frame. The pin is returned when the port is destroyed, never before, so nothing reaches a ring whose memory was released.
        """#)

        DocText(#"""
        A composing kernel supplies pinned storage for the slots, the window (a range of kernel addresses nothing else uses; a pin takes its pages rounded up to a power of two, so the largest rings take 8,192 pages of 4 KiB), the frame memory's physical base and the three architecture mapping operations. `PortRingPinBenchmarkTests` times one pin, release and drain beside few and beside thousands of standing pins; the cost must not grow with either.
        """#)

        DocText("Validation").docHeading(1).tocID("validation")

        DocText(#"""
        `PortSpaceBenchmarkTests` measures a port's whole life (create, post, wait, close) and a post and wait on a standing port with 16 and with 16,384 other ports open. `PortRingBenchmarkTests` does the same for one operation through a port's rings and for creating and closing a ring-backed port. `KernelRingPollingBenchmarkTests` measures one polled operation and one grant and revoke with 16 and with 4,096 other ring ports enrolled, and `PortDeferredWorkTests` measures parking and taking work with few and with many other operations pending. `OperationScaleBenchmarkTests` additionally measures close after identical completed histories in 256- and 4,096-slot ports. `PortCompletionWaitBenchmarkTests` measures work begin/end and wait block/unblock beside small and large paired lending populations. Each fails when the larger scale costs more:
        """#)

        DocCode(#"""
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.PortSpaceTests'
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.PortRingTests'
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.KernelRingPolling'
        """#, language: "sh")
    }
}
