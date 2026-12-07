import DocKit

/// Conceptual documentation of Tarwin's synchronous IPC: Service binding,
/// the direct same-CPU switch with exact scheduling-context donation, the
/// blocking and asynchronous forms of `Channel.call`, deadlines and
/// cancellation, and the lending of scheduling class through the
/// wait-propagation graph.
///
/// Converted from the synchronous-call sections of
/// `tessera-packages/tarwin/tarwin-ipc/README.md` with decisions IP-003,
/// IP-008, IP-048 through IP-056, IP-080, IP-082 and IP-088 through IP-090
/// of `docs/decisions.md`; the markdown originals remain canonical until the
/// DocKit pipeline renders this tree end-to-end.
@DocPage(title: "Tarwin synchronous IPC", path: "tarwin/ipc/synchronous-calls")
enum IPCSynchronousCalls {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 16.4 is the fast path of the whole system: a `Service` object bound to the server end of a channel, server threads waiting in `Service.receive`, and `Channel.call` sending a message and waiting for the reply. When a server thread is waiting, the kernel switches directly from the caller to the server on the same CPU without going through the run queue and runs the server on the caller's scheduling context; `Service.reply` switches directly back. Messages of up to 128 bytes and 4 handles travel in registers and a per-thread message area with no copy through kernel buffers. The round trip of a 64-byte call and reply between two processes on one CPU is bounded at 0.6 microseconds on reference devices.
        """#)

        DocText("The scheduler boundary").docHeading(1).tocID("boundary")

        DocText(#"""
        Direct switching is a small scheduler boundary inside the IPC package (decision IP-003): opaque receiver and donation tokens, atomic message delivery callbacks, withdrawal before use, reply and revocation. IPC state and message code are generic over that boundary; one composition-edge file binds the production scheduler's tokens to it, and `KernelDirectSchedulerBridge` states that the production scheduler's direct CPU is the IPC boundary's CPU. Opaque tokens let the scheduler reject stale withdrawal, double reply and late cancellation without exposing its thread state; keeping the state machine generic tests IPC independently of scheduler policy, while the single downward bridge prevents a parallel scheduler model or a lower-layer dependency on IPC.
        """#)

        DocText(#"""
        The fused reply-and-wait operation is what makes a server's loop two switches a round trip whatever the two threads' classes: `DirectSwitchCPU.replyAndWaitResult` publishes the reply, switches to the caller and leaves the server parked as a receiver in one step, the waiter registry adopts that receiver, and the next call switches straight to a server that never ran in between. A scheduler without the fused operation can still use the boundary's default, which replies and leaves the server schedulable; there the one system call saves a kernel entry per request but not the server's extra run. The production scheduler's native operation returns the scheduler's own result type because the scheduler does not depend on IPC, and the bridge converts it at that one composition edge (decisions IP-082, IP-088, IP-089).
        """#)

        DocText("The per-thread message area").docHeading(1).tocID("message-area")

        DocText(#"""
        The synchronous message area of a thread is bytes 64 through 223 of the zeroed thread-control-block page that the fused thread spawn already gives it: 128 payload bytes at offset 64 followed by four handle names at offset 192 (decision IP-090). A system call holds only its own process's handle table, so the handles of a direct message leave the sender's table at the switch and wait in the receiving thread's area in transit; that thread installs them in its own table when it runs (decision IP-080). A direct reply is delivered into the first 128 bytes and four handle slots of the caller's own response output, so a register-path reply is not copied again.
        """#)

        DocText(#"""
        When the table of the thread that runs has no room for the handles, a `Channel.call` fails with `TooManyHandles` and the reply's handles are closed, as on the channel path. A `Service.receive` fails with `TooManyHandles` and the request stays in the thread's area: it is that thread's next request, returned by its next `Service.receive` on the same end once there is room, and a receive on another end or a `Channel.call` fails with `BadState` until then. When the call the request came with ends first, the request is dropped and its handles closed at that thread's next call. The kernel discards a thread's area when the thread ends, closing handles it never ran to take.
        """#)

        DocText("One call, two forms").docHeading(1).tocID("two-forms")

        DocText(#"""
        `Channel.call` is one public call with two forms chosen by its port word (decision IP-056). A handle name is never zero, so a zero port word selects the blocking form and anything else the asynchronous form. Selecting by an operand that cannot be a valid handle keeps one call number and one wire shape and needs no flag word. The operand validation is one rule in both forms and in the ring parameter block: response capacities are bounded to what kernel storage indexes, and a nonempty handle array's address must be eight-aligned.
        """#)

        DocText(#"""
        The asynchronous form returns the submission's result only — for a bad handle, a missing right, a malformed operand, a request whose header is not a call request, a transaction already outstanding on that end, or no room to take the call on — and then delivers exactly one completion: a reply, a request the channel could not accept, `PeerClosed` or `Timeout`, including a deadline that had already passed at submission, which sends nothing and completes at once. A full endpoint call table or no free completion slot on the port is `ShouldWait` with nothing owed, because a system call has nowhere to leave the request the way a ring leaves the record in the ring (decision IP-054).
        """#)

        DocText(#"""
        The blocking form returns the reply's byte and handle counts, with `BufferTooSmall` carrying the reply's byte count as its detail. It first tries the direct switch; otherwise the request is queued and the caller is recorded as its blocked waiter, with room for that record checked before anything is sent. Every reply that is not direct travels as an ordered message on the caller's end of the channel, and the caller takes its reply only from the head of its end: a message there that is not its reply stays queued, in order and with its handles, and the caller waits behind it. Section 16.1 makes a channel an ordered queue, so taking a reply from the middle of it, or dropping what is ahead of it, would reorder or lose messages another reader of the end is entitled to. A reply that does not fit the response output or the caller's handle table ends the call with `BufferTooSmall` or `TooManyHandles` and stays queued for a channel read. The reply is looked for before the wait's end is acted on, so a reply that arrived together with the deadline or a cancellation is the result.
        """#)

        DocText("Deadlines, cancellation and peer death").docHeading(1).tocID("endings")

        DocText(#"""
        Closing a channel end asserts `PEER_CLOSED` on the other end and fails pending calls with `PeerClosed`. A caller's deadline expiring cancels its call; the server's reply to a cancelled call is discarded. The asynchronous call table matches only nonzero response transaction ids, rejects duplicate live ids, uses generation-checked cancellation tokens and returns timeout, port-key cancellation and peer-close victims one at a time. Every operation on an end runs under the lock of that end's pair, which makes a reply, a deadline, a cancellation and a close exclusive, so a call ends exactly once.
        """#)

        DocText(#"""
        What ends a call is found under a pair's lock, where the caller's memory cannot be written. It is parked on the call's port as work — the port reads `READABLE` while work is owed and one sleeper is woken — and a thread of the calling process that enters the port carries it out: it copies the reply into the buffers the call named, or completes the call as `PeerClosed`, `Timeout` or `Cancelled`, discarding a reply that came for a call already ended. A thread of another process waiting on the same port leaves the work where it is.
        """#)

        DocText(#"""
        The write surface does not change that routing. A response written by the `Channel.write` system call and one consumed from a submission ring are the same ordered channel mutation: after the write's own completion is finished, the joined asynchronous-call table is consulted before the channel pair is unlocked. Thus a service may answer with either transport surface and the caller still receives exactly one Service completion through the port its `Channel.call` named, rather than the ring form leaving a reply stranded as ordinary queued input.
        """#)

        DocText(#"""
        An exact error reply is not a successful byte copy. When the reply is the 24-byte wire header plus exactly the 16-byte structured `Error`, the Service completion copies that error's code, subsystem, classification flags and detail, and both result words are zero. This completion does not depend on either response capacity: even a zero-capacity response byte or handle area is enough because there are no result objects to copy. The kernel therefore recognizes and consumes the strict error shape before pinning or validating writable response output; only an ordinary payload reply needs those buffers. Handles have no place in that result contract: if a malformed service nevertheless attaches them to the error reply, the channel transport consumes and closes them rather than making them caller-owned result objects or requiring response-handle capacity for them. The rule is independent of the call's submission surface: a system-call `Channel.call` and a `Channel.call` record taken from a submission ring produce the same completion classification. A message that merely resembles an error — wrong length, contradictory transport bits, transaction zero, or an inexact structured error — remains ordinary payload and completes by its copied byte and handle counts.
        """#)

        DocText("Lending the waiter's class").docHeading(1).tocID("lending")

        DocText(#"""
        Section 12.2 rule 3 requires a thread waiting on work done by another through IPC to raise that work to its own class until the wait ends. A blocking `Channel.call` whose request went through the channel queue lends its class through the scheduler's wait-propagation graph, not through a donated scheduling context (decision IP-050): the edge from caller to server begins when a server thread dequeues the request in `Service.receive` and ends when the caller's wait ends or the server thread exits. A deadline-class caller lends `UserInteractive`, and a deadline thread in the chain passes on what it receives. An asynchronous call lends nothing by itself. A server thread that exits detaches from its calls without ending them, because the request is still answerable by another thread of the service, by the deadline or by channel close.
        """#)

        DocText(#"""
        A thread blocked on a port lends its class to work that will complete on that port through the same graph (decision IP-051). The graph gives a waiter one edge, so each blocked thread is paired with exactly one recorded operation of its port: one nobody lends to, or else the oldest; when a lender leaves or an operation gains a worker, a lender moves over from an operation that has two or more, so no operation is unraised beside a doubly served one. Each table operation costs only the pairings that change, through hash indexes over fixed slots, so it can sit on the port sleep and wake paths.
        """#)

        DocText("Across CPUs").docHeading(1).tocID("across-cpus")

        DocText(#"""
        What one CPU holds only that CPU can undo. Receivers parked in `Service.receive` are recorded in one machine-wide parking directory keyed by service and CPU, so a caller tries the direct switch only against a receiver parked on its own CPU. When an end closes, the closing CPU does its own share and names the next CPU that holds a receiver or a donation of that service; the kernel sends it the service notification and its handler passes the teardown on until the last CPU unbinds. The same notification wakes a receiver parked on another CPU for a queued request. The kernel's timer expires calls whose deadlines are due, one pair locked at a time.
        """#)

        DocText("Validation").docHeading(1).tocID("validation")

        DocText(#"""
        `DirectSwitchBenchmarkTests` measures the round trip section 16.4 bounds through the production scheduler boundary and, separately, through a CPU that keeps only the boundary's ordering facts, so the IPC state machine's share of the 0.6 microsecond budget is recorded apart from the scheduler's. `ServiceSpaceBenchmarkTests` measures a round trip and a close that crosses CPUs with 16 and with 16,384 other services bound with callers blocked on them; `ServiceContextBenchmarkTests` measures the round trip through the three system calls, without handles and carrying a handle each way:
        """#)

        DocCode(#"""
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.ServiceSpaceTests'
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.ServiceContext'
        """#, language: "sh")
    }
}
