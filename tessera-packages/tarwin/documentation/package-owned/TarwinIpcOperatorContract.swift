import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/tarwin-ipc/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "tarwin-ipc", path: "tarwin/ipc/operator-contract")
enum TarwinIpcOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Tarwin's inter-process communication: channels, ports and port rings,
        synchronous calls with direct switch and scheduling-context donation, and the
        signal and timer observers that complete on a port. It implements sections
        10.5 and 16 of `tessera/roadmap/Tarwin.md`; the choices the specification
        leaves open are the `IP-` rows of `../docs/decisions.md`.

        Everything here is Embedded Swift with no heap allocation. Each table works
        in storage its owner supplies and charges for, finds entries through hash
        chains kept in the slots themselves, and never scans its slots.
        """#)

        DocText("Targets").docHeading(1).tocID("targets")

        DocMarkdown(#"""
        | Target | Holds |
        | --- | --- |
        | `TarwinIPC` | Port ring layout and parsing, the completion port, submissions, the service-call state machine, service transactions, the `Channel.call` table, the directory of ring ports a dedicated CPU polls. Depends on no scheduler. |
        | `TarwinIPCChannels` | The channel queue and channel pair, copy-on-write transfers, and the synchronous call path: receivers parked in `Service.receive`, the direct switch, active calls with their deadlines, queued calls and port waits that lend their class. |
        | `TarwinIPCObservers` | The system-call layer over both: `Port.*` calls and ring execution, the dedicated polling CPU's pass, signal observers, timer objects, `Service.*` calls, asynchronous `Object.wait`, the `Channel.call` system call in its asynchronous and blocking forms. |
        | `TarwinIPCRoundTrip` | The section 34.2 IPC round-trip workload: the client and server loops a user process runs over `Channel.call`, `Service.receive` and `Service.reply`, and the trial's value. On no kernel table; depends on nothing. |

        A port's submission ring carries the core object operations (signal waits,
        timers, channel write, read and call) and every other asynchronous system
        call by its call number. The second kind goes to
        `PortRingAsyncCallBackend` in `Sources/TarwinIPCObservers/RingExecution.swift`,
        which the package that owns the call implements; the record layout is
        `PortCallSubmission` in `Sources/TarwinIPC/PortSubmissions.swift`.
        `PortRingAsyncCallTable` (`RingAsyncCalls.swift`) joins those independent
        owners at boot: fixed caller-pinned slots route one call number to one pinned
        backend context through a non-capturing C adapter, without allocation or a
        ring-turn scan of unrelated operations.

        `Channel.call` is one system call with two forms (`ChannelCalls` in
        `Sources/TarwinIPCObservers/BlockingChannelCalls.swift`). With a completion
        port it is asynchronous (`AsyncChannelCalls`). With a zero port word it
        blocks: `BlockingChannelCall` in `Sources/TarwinIPCChannels` switches
        directly onto a server parked on the caller's CPU, or queues the request and
        records the caller as blocked, and then finds the reply in the caller's
        response output or at the head of its end of the channel. A kernel implements
        `BlockingChannelCallCaller` by running `BlockingChannelCall.start` and
        `.collect` under its service lock; `tests/TarwinIPCTests/BlockingChannelCallTests.swift`
        has a complete one. `Service.reply` for a transaction the direct table does
        not hold goes through `BlockingChannelCall.replyQueued`.

        The call's operand validation is one rule in both forms and in the ring
        parameter block (section 10.5 carries the same system call):
        `ChannelCallParameters.operandsAreIndexable` (`PortSubmissions.swift`)
        bounds the response capacities to what kernel storage indexes and requires
        a nonempty handle array's address to be eight-aligned, because the kernel
        reads and writes handle arrays as words. An empty array performs no access,
        so its address is never examined. A misaligned array is malformed input:
        the system call refuses it with `InvalidArgument` before any user memory is
        captured and a ring record completes with it; nothing is sent and no
        completion is owed.

        The scheduler is reached only through the three protocols in
        `Sources/TarwinIPCChannels/DirectSwitch.swift`. `SchedulerBridge.swift`
        conforms `TarwinSched.BootstrapCPU` to them; the tests also run the same code
        on `DirectSwitchHarness`, which checks only the ordering rules of the
        boundary.
        """#)

        DocText("The kernel's channels").docHeading(1).tocID("the-kernel-s-channels")

        DocMarkdown(#"""
        `kernel/` is a package of its own, `TarwinIPCKernel`: the owner of channel
        objects in the native kernel. It is separate because the kernel call context
        it joins (`tarwin-syscall/providers`, `tarwin-syscall/channel-calls`) depends
        on this package.

        `KernelChannelSpace` is a fixed pool of channels in storage the composition
        supplies at boot. An end is found from its header address by arithmetic and
        from its koid through a chained index, so no operation's cost grows with the
        number of channels. Closing is deferred: the `CallMachine` hooks only queue
        an end, and `settle` shuts its queues, drops unread handles and tells the
        peer outside the releasing path's locks, so channels sent through channels
        are torn down without recursion. A destroyed channel's slot returns to the
        pool after the object space's read epoch.

        `KernelChannelContext` is the context of one thread's channel calls. The
        channel and handle providers compose over it directly; it settles pending
        closes before a call returns, so the peer of a closed end sees `PEER_CLOSED`
        at once. A kernel also calls `settle` and `reclaim` from its timer tick while
        `pendingCount` or `retiredCount` is nonzero.

        ```sh
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.ChannelSpaceTests'
        sh check-embedded.sh
        ```

        `ChannelSpaceBenchmarkTests` measures a channel's whole life (create, write,
        read, both closes) through the calls with 16 and with 16,384 other channels
        open, and fails when the second costs more.
        """#)

        DocText("Whose memory a queued message is").docHeading(2).tocID("whose-memory-a-queued-message-is")

        DocMarkdown(#"""
        A process's footprint includes the kernel memory charged to it, IPC buffers
        among them (sections 13.13 and 14.5). `ChannelBufferAccounts`
        (`TarwinIPCChannels`) keeps one account per process slot: the bytes that
        process has written into channel queues and that have not left them. A
        message is charged to its writer when it is copied in and given back when it
        is read, discarded, or destroyed with the receiving end. A message moved as
        copy-on-write pages is not charged here, because those pages are the memory
        manager's.

        A composition that wants the figure gives `KernelChannelSpace` an account
        table and one word of storage per queued message (`queueOwners`), opens an
        account when a process is created (`accounts.open(slot)`) and closes it when
        the process is gone (`accounts.close(stamp)`), and sets the stamp as
        `buffers` on that process's `KernelChannelContext` and
        `KernelServiceContext`. `accounts.bytes(stamp)` is then part of the
        `kernelBytes` the memory manager's footprint takes. Without a table nothing
        changes. The stamp carries a generation, so a message that outlives its
        writer is never taken from the next process to use the slot.

        Charging and releasing each touch one account. `ChannelBufferAccountBenchmarkTests`
        measures a charged write and read with 16 and with 16,384 accounts open, and
        `ChannelBufferBenchmarkTests` (in `kernel/`) through the calls with 16 and
        with 16,384 other channels holding charged messages.
        """#)

        DocText("The kernel's ports").docHeading(1).tocID("the-kernel-s-ports")

        DocMarkdown(#"""
        `KernelPortSpace` and `KernelPortContext`, in the same package, do for
        completion ports what the two types above do for channels: a fixed pool, a
        port found by header address or koid, deferred close, slots reused after the
        read epoch. `PortCalls` and `PortWaitCalls` compose over the context, with
        `waiter()` as the wait scheduler. A thread sleeping in `Port.wait` is
        cancelled when the name it waits through is closed, and each completion
        wakes one sleeper, the longest waiting. The kernel's machine conforms to
        `PortCallMachine`, which is how the owners of the operations that complete
        on ports are reached.

        A port with rings (`Port.create` with a ring descriptor) is created through
        the same context, and `PortEnterCalls` composes over it for `Port.enter`.
        The machine supplies what other packages own: `pinPortRing` and
        `unpinPortRing` (the Memory object owner commits, pins and maps the range
        for the port's whole life) and `ringBackend` (the operations a submission
        ring carries). The pin is returned when the port is destroyed, never
        before, so nothing reaches a ring whose memory was released.

        ```sh
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.PortSpaceTests'
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.PortRingTests'
        ```

        `PortSpaceBenchmarkTests` measures a port's whole life (create, post, wait,
        close) and a post and wait on a standing port with 16 and with 16,384 other
        ports open, and fails when the second costs more.
        `PortRingBenchmarkTests` does the same for one operation through a port's
        rings (submit, `Port.enter`, read the completion) and for creating and
        closing a ring-backed port.
        """#)

        DocText("A CPU dedicated to a service's rings").docHeading(2).tocID("a-cpu-dedicated-to-a-service-s-rings")

        DocMarkdown(#"""
        Section 10.5 rule 2 lets a system service have a CPU that consumes its rings
        continuously, so the service never enters the kernel to submit.
        `KernelPollSpace` (`kernel/Sources/TarwinIPCKernel/KernelRingPolling.swift`)
        is the kernel's record of it: a `RingPollDirectory` in storage the
        composition pins at boot, behind one lock that is never held across a ring
        turn. A kernel that has one gives it to every `KernelPortContext`
        (`polling:`); `createRingPort` then enrolls each ring port under its owner,
        and the port space's settling withdraws a port when it shuts it.

        - `grant(process:cpu:policy:machine:)` asks the `Power` resource's policy
          (`RingPollingPolicy`) and, when it allows, dedicates the CPU and keeps one
          reference to the process object, so the handle table a turn locks cannot
          be recycled under the CPU.
        - `revoke(process:machine:)` and `revoke(cpu:machine:)` take the grant back.
          Rings in the polled state are handed back to notifications by the CPU's
          next passes before the CPU is free; the reference goes when it is. A
          kernel calls `revoke(process:)` from `CallMachine.terminated`.
        - `KernelRingPoller` is the dedicated CPU's loop body. `pass(budget:)` takes
          up to `budget` turns, round robin over the service's rings, each under the
          service's handle-table lock and then the port's, exactly as `Port.enter`
          takes one for a thread of the service, then carries out the port closes
          left pending. `.unassigned` sends the CPU back to the scheduler.

        - `KernelRingChannelPoller` is the loop body in a kernel whose rings carry
          channel operations. Its turns park `Channel.write`, `Channel.read` and
          joined `Channel.call` records as a `Port.enter` turn does, and after each
          turn, with no lock held, it carries out what is parked on the port
          (`KernelRingPortContext.drain`): the operations just consumed and the
          replies of earlier calls. `KernelRingChannelComposition` is the production
          `RingPollChannels` adapter; its composition supplies the channel space,
          transfers, call routing and buffer-account stamp the service's own threads
          have, plus user memory that reaches the service's address space from a
          thread that runs in none. Ring writes are therefore charged to the
          service's footprint exactly as writes entered by its threads are.

        `KernelRingPoller`'s turns use `CorePortRingWork` over the machine's ring
        backend alone; it is for a kernel that composes `Port.enter` over
        `KernelPortContext`.

        ```sh
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.KernelRingPolling'
        ```

        `KernelRingPollingBenchmarkTests` measures one polled operation (submit, one
        pass, read the completion) and one grant and revoke with 16 and with 4,096
        other ring ports enrolled, and fails when the second costs more.
        `KernelRingChannelPollingBenchmarkTests` does the same for a polled channel
        message (a write and a read submitted, one pass).
        """#)

        DocText("The machine's object-lifecycle routing").docHeading(1).tocID("the-machine-s-object-lifecycle-routing")

        DocMarkdown(#"""
        Every kernel machine performs the same fan-out from its `CallMachine` and
        `PortCallMachine` hooks to the IPC object spaces: `destroy` to the channel,
        port and timer spaces, `invalidated` to the port space's cancellation index,
        `signalsChanged` to the observer space, a port's `rearm` event to the
        observer that is evaluated again, `cancelOperation` to both the observer
        and timer spaces (each answers only its own operation kind, so exactly one
        acts), `disarmOperation` to the observer space, and `terminated` to the
        polling space's revocation. `KernelObjectLifecycle`
        (`kernel/Sources/TarwinIPCKernel/KernelObjectLifecycle.swift`) is that
        routing as production composition, like `KernelObjectRingBackend` is for
        the ring backend: a kernel machine constructs it once over its pinned
        spaces and forwards each hook to it, so a composition cannot wire half the
        rules or wire them differently. It introduces no lock ordering of its own,
        taking only the locks the space already takes for the same hook, and keeps
        no table, so it has no scale benchmark of its own; the spaces
        it fans out to carry those. Asynchronous channel calls are deliberately not
        routed through `cancelOperation`: their cancellation is parked on the port
        as work a thread of the caller carries out.

        The kernel test suite's host machine routes through it
        (`kernel/Tests/TarwinIPCKernelTests/Host.swift`), so every behavioral test
        of the spaces is also a test of the routing. `LifecycleRoutingTests` pins
        what the suites do not isolate: a foreign object is refused by `destroy`,
        `Port.cancel` reaches exactly the operation's owner when observers and
        timers share a port, and termination revokes a dead service's polling grant
        (nothing in a kernel without polling).
        """#)

        DocText("The kernel's signal observers").docHeading(1).tocID("the-kernel-s-signal-observers")

        DocMarkdown(#"""
        `KernelObserverSpace` and `KernelObserverContext`, in the same package, own
        the asynchronous observers of section 9.6. An object that has observers has
        one list of up to eight, taken from a fixed pool and found from the object's
        koid; `WaitAsyncCalls` composes over the context for `Object.waitAsync`.
        While a list has an observer it holds a reference to its object.

        The kernel's machine tells the space what it is told: `signalsChanged` goes
        to `signalsChanged(koid:)`, a port's `rearm` event to `consumed`,
        `cancelOperation` to `cancelled` and `disarmOperation` to `portClosed`.
        Each only sets a flag, whatever lock it is called under. `settle` then
        delivers, in arming order, to the ports the observers name; a completion
        raises `READABLE` on the port and wakes one `Port.wait` sleeper, as a post
        does. The context settles before `Object.waitAsync` returns; a kernel calls
        `settle` on its way out of every other call and from its timer tick while
        `pendingCount` is nonzero. Exhausting either the fixed observer storage or
        the destination port's completion reservations refuses `Object.waitAsync`
        with OutOfMemory; it is never TooManyHandles, which names handle-namespace
        capacity. A signal wait submitted through a port ring is the same operation
        and its refusal completion carries the same error.

        ```sh
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.ObserverSpaceTests'
        ```

        `ObserverSpaceBenchmarkTests` measures arming, firing and taking a one-shot
        observer, a signal change on an unobserved object and one report of a
        repeating observer with 16 and with 16,384 other objects observed, and
        fails when the second costs more.
        """#)

        DocText("Closing a handle name").docHeading(2).tocID("closing-a-handle-name")

        DocMarkdown(#"""
        Closing, replacing or transferring a handle name cancels the asynchronous
        operations started through it (Tarwin §9.1): signal observers, timer
        armings and every other operation that reserved its completion with that
        name as its owner. An operation started through a duplicate, or through
        another process's name of the same number, is untouched.

        The kernel's machine passes `CallMachine.invalidated(process:name:)` to
        `KernelPortSpace.invalidated(process:name:)`. The port space keeps an index
        from (process, name) to the completion slots reserved through that name, in
        `portOwners` storage the kernel hands to its initializer: one
        `PortOwnerEntry` per completion slot of the pool, so the index cannot run
        out. Every reservation made while a port's lock is held is entered before
        the lock is released, whichever backend made it. An entry whose operation
        ended stays until its slot is reserved again or its port is destroyed; it
        costs a later close of that name one look at a port that answers "nothing
        pending".

        `invalidated` runs under the closing process's handle-table lock and only
        queues the name's entries. `settle` then asks each entry's port to cancel
        what the name still has pending there and tells the machine
        (`cancelOperation`), which routes it to the backend as `Port.cancel` does;
        the backend's own `settle` posts the Cancelled completion. A space made
        without `portOwners` keeps no index and cancels nothing.

        `NameCloseBenchmarkTests` measures duplicate + arm + close + take of the
        Cancelled completion, and the close of a name nothing was armed through,
        with 16 and with 16,384 operations armed through other names, and fails
        when the larger costs more.

        ```sh
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.NameCloseTests'
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.NameCloseBenchmarkTests'
        ```
        """#)

        DocText("The kernel's synchronous calls").docHeading(1).tocID("the-kernel-s-synchronous-calls")

        DocMarkdown(#"""
        `KernelServiceSpace`, in the same package, owns the state of section 16.4
        for every CPU: the Service bound to a channel end (on the first
        `Service.receive` or the first blocking `Channel.call`), the receivers
        parked on each CPU and the calls running on a donated scheduling context.
        Its operations are the steps a kernel context composes: `receive`,
        `startCall`, `reply`, `endCall`, `expire`, `threadExited` and
        `endpointClosed`. Each runs with preemption off on the CPU whose scheduler
        state it is given, under the channel's lock.

        What one CPU holds only that CPU can undo. When an end closes (the `closed`
        callback of `KernelChannelSpace.settle`), `endpointClosed` does the closing
        CPU's share and names the next CPU that holds a receiver or a donation of
        that service; the kernel sends it the service notification and its handler
        calls `runWork`, which passes the teardown on until the last CPU unbinds.
        The same notification wakes a receiver parked on another CPU for a queued
        request. A kernel calls `expire` from its timer while `nextDeadline(on:)`
        is due.

        `KernelServiceContext` runs the three system calls over that space:
        blocking `Channel.call`, `Service.receive` and `Service.reply`. A kernel
        with synchronous calls gives this one context to the channel and handle
        providers too, so that an end closed by any call tears down what is bound
        to it. Each thread slot has a message area of 128 bytes and 4 handles in
        `KernelServiceAreas`; a direct delivery lands there and the thread copies
        it out when it runs. A system call holds only its own process's handle
        table, so the handles of a direct message leave the sender's table at the
        switch and wait in the receiving thread's area in transit; that thread
        installs them in its own table when it runs (IP-080). A message of up to
        128 bytes and 4 handles therefore switches directly, with no copy through
        a channel's kernel buffers; a larger one goes through the channel. In the
        copy-on-write size range the sleeping capture of a blocking call's request
        is prepared before the CPU, handle-table, service and channel commit work;
        the commit consumes that one preparation, and a refusal before the commit
        releases it unused. A large `Service.reply` response follows the same rule
        in both its plain and reply-and-receive forms: the capture is prepared
        before the service operation, consumed once by the reply's channel commit,
        and released unused when validation refuses the response first.

        When the table of the thread that runs has no room for the handles, a
        `Channel.call` fails with `TooManyHandles` and the reply's handles are
        closed, as on the channel path. A `Service.receive` fails with
        `TooManyHandles` and the request stays in the thread's area: it is that
        thread's next request, returned by its next `Service.receive` on the same
        end once there is room (a receive on another end, or a `Channel.call`,
        fails with `BadState` until then). When the call the request came with
        ends first (its deadline passes or an end closes), the request is dropped
        and its handles closed at that thread's next call. A kernel calls
        `KernelServiceAreas.discard(slot:retire:)` when a thread ends, which
        closes handles it never ran to take. The kernel supplies `ServiceCallMachine`:
        the thread's identity, `onCPU` (run a step on the caller's CPU, switch,
        come back when the thread runs again), the scheduler's propagation lock
        and the service notification. `KernelDirectSchedulerBridge` states that the
        production scheduler's `KernelDirectCPU` is the IPC boundary's
        `DirectSwitchCPU`; its fused reply-and-wait outcome is converted at that one
        composition edge, so a kernel uses the audited direct switch rather than a
        parallel implementation (IP-088). `KernelScheduler.serviceOnCPU` is the
        matching `ServiceCallMachine.onCPU` adapter: it enters the scheduler's
        direct operation, translates IPC's no-deadline word and reports the
        scheduler's reason for resuming as IPC's `ServiceResume` (IP-089).

        ```sh
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.ServiceSpaceTests'
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.ServiceContext'
        ```

        `ServiceSpaceBenchmarkTests` measures a round trip (receive, call, reply)
        and a close that crosses CPUs with 16 and with 16,384 other services bound
        with callers blocked on them, and fails when the second costs more.
        `ServiceContextBenchmarkTests` measures the round trip through the three
        system calls, without handles and carrying a handle each way, with 16 and
        with 8,192 other services bound.
        """#)

        DocText("Timer objects and system sleep").docHeading(1).tocID("timer-objects-and-system-sleep")

        DocMarkdown(#"""
        A timer object is on the clock `Timer.create` names (section 17.1). The kernel
        drives `TimerTable` with Monotonic instants: it programs the CPU timer for
        `nextDeadline` and calls `fireDue` then. On resume from a system sleep it
        calls `systemSlept(for:)` with the time slept before its next `fireDue`, which
        makes every Boot timer whose deadline passed during the sleep due. Before a
        sleep it sets the wake alarm to `nextWakeBoot` (a Boot instant; nil when no
        timer needs the system woken) and refuses the sleep while
        `monotonicWakeSources` is nonzero (decisions IP-071, TS-088).

        `Port.cancel` on the key of an armed timer reaches the table through
        `cancelled(_:at:ports:)`, which withdraws the arming and completes it as
        Cancelled at once rather than at its deadline. A periodic timer whose port is
        gone stops at its next turn.
        """#)

        DocText("The kernel's timer objects").docHeading(1).tocID("the-kernel-s-timer-objects")

        DocMarkdown(#"""
        `KernelTimerSpace` and `KernelTimerContext`, in the kernel package, own the
        native kernel's timer objects (section 17.2). Timer objects come from a fixed
        pool. Their deadlines are kept in shards, each one `TimerTable` behind its
        own lock; a kernel makes one shard per CPU. A timer joins the shard of the
        CPU that created it (the next one with room when that shard is full) and
        stays there. `TimerCalls` composes over the context for `Timer.create`,
        `Timer.set`, `Timer.setPeriodic` and `Timer.cancel`; the context finds a
        timer's shard from the handle name.

        Section 32's 65,536 timers per process are counted as the live objects the
        process created, not as handle names: duplicating or sending a handle makes
        no timer, while the object stays charged to its creator until destruction.
        The space keeps one fixed account for each process member slot in
        caller-pinned storage. The account is keyed by the member's generation-bearing
        `ProcessKey`, so a reused member slot starts empty and a timer that outlived
        its creator can never consume the next process's count. A creation at the
        limit is refused with QuotaExceeded before it consumes an object slot.
        Exhaustion of the fixed object pool is OutOfMemory, as it is for the object
        space's other boot-storage pools; it is never TooManyHandles, which names
        handle-namespace capacity. Charging and release are one indexed update under
        the space's gate, independent of the number of timers or processes. Arming a
        timer reserves its completion in the destination port; exhaustion of that
        fixed kernel storage also refuses `Timer.set` or `Timer.setPeriodic` with
        OutOfMemory, synchronously or in the completion of a ring submission, and is
        never TooManyHandles.

        Each CPU programs its architectural timer for `nextDeadline(shard:)` of its
        own shard, which is one atomic load, and calls `fire(shard:)` when it is
        reached. When a call leaves a shard owing a fire sooner than before, the
        machine's `timerDeadlineChanged(shard:deadline:)` is called after the locks
        are dropped so the kernel has that CPU program its timer again. The machine
        (`TimerCallMachine`) also answers `wakeEntitled`: whether the calling process
        holds `tessera.power.wake`.

        The kernel's machine routes `destroy` of a timer's header to
        `KernelTimerSpace.destroy` and `cancelOperation` to `cancelled`. Both only
        queue the timer, whatever lock they are called under. `settle` then completes
        a cancelled arming, and for a destroyed timer withdraws its arming (which
        completes as Cancelled), removes the object and retires its slot; `reclaim`
        returns retired slots to the pool after the object space's read epoch. The
        context settles on the way out of every timer call; a kernel calls `settle`
        and `reclaim` from its timer tick while `pendingCount` or `retiredCount` is
        nonzero. `systemSlept(for:)`, `nextWakeBoot` and `monotonicWakeSources` cover
        every shard for suspend and resume.
        """#)

        DocText("Waits and timers through a port's ring").docHeading(2).tocID("waits-and-timers-through-a-port-s-ring")

        DocMarkdown(#"""
        `KernelRingSignals` and `KernelRingTimers` are the `waitSignal` and
        `setTimer` halves of a machine's `PortRingBackend`: its ring backend calls
        them with what the interpreter hands it. `KernelObjectRingBackend` is the
        production composition of those two halves: a kernel machine gives it the
        pinned observer and timer spaces once per turn and injects its channel,
        namespace-one asynchronous-call and notification owners, so the native
        signal/timer behavior is not duplicated behind every machine. A wait or
        timer armed this way is an observer of the observer space or an arming of
        the timer space like one armed by `Object.waitAsync` or `Timer.set`,
        completing in the ring's own port, and is delivered, rearmed, cancelled and
        dropped with its port through the same reports.

        A ring turn holds the caller's handle table and the port, and an observer
        list or a timer shard is locked before a port everywhere else. So the turn
        takes them only without waiting. When a delivery or a fire holds the lock
        the backend answers `busy`: `CorePortRingWork` completes nothing, leaves the
        record in the submission ring and reports `scheduleTurn` for the port, and a
        later turn carries the same record out. A timer that is armed on another
        port is busy as well: that arming is owed its Cancelled completion on a port
        the turn cannot lock, so the turn hands it to `KernelTimerSpace.superseded`,
        the next `settle` withdraws and completes it, and the turn after that arms
        the timer. `timerDeadlineChanged` is called from a turn with the handle
        table and the port locked.

        ```sh
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.RingObjectTests'
        ```

        `RingObjectBenchmarkTests` measures a ring wait through to its completion, a
        ring timer through to its completion and the replacement of an arming on
        another port, with 16 and with 16,384 other objects observed and timers
        armed, and fails when the second costs more.

        ```sh
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.TimerSpaceTests'
        ```

        `TimerSpaceBenchmarkTests` measures a timer's whole life (create, set, fire,
        wait, close), set, fire and wait on a standing timer, and set, cancel and
        wait on it, with 16 and with 16,384 other timers armed in the same shard, and
        fails when the second costs more.
        """#)

        DocText("Channel messages through a port's ring").docHeading(2).tocID("channel-messages-through-a-port-s-ring")

        DocMarkdown(#"""
        `KernelRingPortContext` is the `Port.enter` context of a kernel with
        channels: `KernelPortContext` plus the channel context, user memory,
        retirement and page transfers the kernel gives `Channel.write` and
        `Channel.read`.

        ```swift
        PortEnterCalls(context: KernelRingPortContext(
          ports: ports, space: channels, memory: memory,
          lifecycle: channels.retirement(), transfers: transfers))
        ```

        A `Channel.write` or `Channel.read` record pins user memory, which may
        sleep, and locks a channel pair, which is locked after a handle table and
        before a port. A ring turn holds the table and the port, so it does not
        carry the record out. `KernelRingChannelWork` checks the handle, its type
        and its right, reserves the completion and parks the operands with the
        reservation (`CompletionPort.deferWork`); a record whose handle fails the
        check completes in the turn. When the turn's locks are dropped the entering
        thread drains what the port has parked, one thread at a time and oldest
        first, so the messages of a channel are written in submission order
        whichever thread entered. Each operation is carried out and finished under
        the table, the pair and the port; one that `Port.cancel` or the close of
        its handle name reached first is not carried out and completes as
        Cancelled. A write that publishes a message is routed through the joined
        asynchronous-call table before its pair is unlocked, so a service response
        written through the ring completes the caller's `Channel.call` exactly as a
        response written by the system call does; the write surface does not strand
        a matched reply as ordinary queued input. Completions carry what the calls
        return: byte and handle counts in the two result words, and for
        BufferTooSmall the bytes the message needs in the detail word and its
        handles in the second result word.

        A read's byte and handle counts are output capacities, not input dimensions:
        the drain narrows them to one maximum legal message (65,536 bytes and 64
        handles) before pinning, exactly as the system-call form does. Bytes past
        those limits are never accessed, so a wide capacity cannot make the pin's
        cost or refusal depend on transport width the kernel can never write. A
        write's counts are input dimensions instead; an oversized write remains
        malformed rather than being truncated.

        A copy-on-write payload follows the same operation boundary as a synchronous
        large message. The drain prepares its capture before pinning and entering the
        channel pair, the channel commit consumes that capture exactly once, and the
        operation finish releases the preparation state even when the write was
        cancelled or the queue refused it. `ChannelPageTransfers` therefore has an
        operation-scoped preparation boundary as well as its token operations; owners
        whose captures cannot sleep use the empty default.

        The memory manager composition for this boundary lives in `large/`:
        `SerializedLargeMessagePrecapturingTransfers` carries the memory serialization
        inside the transfer owner, `SerializedLargePortEnterCaller` runs a whole
        `Port.enter` (including its channel drain) under that serialization while
        leaving the caller's park outside it, and `SerializedLargeRingPollMachine`
        does the same for one dedicated polling CPU's turn and drain. A serialization
        refusal is internal failure and never falls back to locking memory below the
        IPC locks.

        A port holds at most its capacity of parked operations; further records
        stay in the submission ring until completions are read. A caller that may
        not sleep takes its turn again after draining, so its own operations are
        reported by the `Port.enter` that consumed them. Every other record goes to
        the machine's ring backend as with `KernelPortContext`.

        ```sh
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.RingChannelTests'
        ```

        `RingChannelBenchmarkTests` measures one message written and read through
        the ring with 16 and with 16,384 other channels and ports open, and
        `PortDeferredWorkTests` (engine) measures parking and taking work with 16
        and with 16,384 other operations pending; each fails when the second costs
        more.
        """#)

        DocText("The calls outstanding on a channel end").docHeading(2).tocID("the-calls-outstanding-on-a-channel-end")

        DocMarkdown(#"""
        `KernelCallSpace` keeps the asynchronous `Channel.call` transactions of the
        kernel's channel ends (§16.4 rule 2, §16.5): which calls are outstanding on
        an end, where each reply goes, and which call expires next. An end holds a
        `ChannelCallTable` from a fixed pool only while it has calls in flight, so
        the pool is sized by the ends calling at once, not by the channels that
        exist. The table is found from the end's index (`KernelChannelSpace.end(of:)`),
        never searched for.

        Every operation on an end (`begin`, `activate`, `abandon`, `match`,
        `cancel`, `takeExpired`, `takeClosed`) runs under the lock of that end's
        pair, which the caller holds. That one lock makes a reply, a deadline, a
        cancellation and a close exclusive, so a call ends exactly once. The kernel
        arms a timer for `nextDeadline` (one load) and calls `expire`, which locks
        one pair at a time and hands over each call that is due.
        """#)

        DocText("Asynchronous calls joined to the kernel").docHeading(2).tocID("asynchronous-calls-joined-to-the-kernel")

        DocMarkdown(#"""
        `KernelCallRouting` joins the space to the ports (decision IP-078). A kernel
        builds one over its call space and its port space and gives it to every
        context that touches channels or ports:

        - `KernelChannelContext.routing` and `KernelServiceContext.routing`, so
          that every operation on a pair looks, before it lets go of the pair's
          lock, for a reply at the head of an end with calls outstanding and for an
          end that was shut;
        - `KernelRingPortContext.join(_:)` (the machine is a `ChannelCallMachine`),
          which makes the context carry out the calls. `PortCalls`, `PortWaitCalls`
          and `PortEnterCalls` are composed over that context, so `Port.wait`,
          `Port.cancel` and `Port.enter` all finish the calls of their port.

        `KernelRingPortContext.callChannel(words:)` is `Channel.call` with a
        completion port; `KernelChannelCalls` is the provider of the system call,
        sending a call without a port to `BlockingChannelCalls`. A `channelCall`
        record of a submission ring is the same call. In a large-message composition
        both forms prepare an eligible request's copy-on-write capture before the
        transaction, port and channel commit locks; the commit consumes that one
        prepared token, and a request refused before the commit releases it unused.
        The blocking form's start is never wrapped in the memory manager's sleeping
        serialization because it may direct-switch; `KernelServiceContext` performs
        that preparation itself before the boundary, while
        `PrecapturedLargeBlockingChannelCallCaller` is the adapter for another
        blocking context. Reply collection and call cleanup are serialized memory
        work, and the caller's park is never serialized. `KernelChannelCalls` and
        `LargeIPCCalls` also copy the call's Appendix A.3 argument tail through the
        caller's immutable-input boundary before invocation, so the twelve-word
        system-call form reaches the provider exactly rather than failing at the
        register/tail split.

        What ends a call is found under a pair's lock, where the caller's memory
        cannot be written. It is parked on the call's port as work (the port reads
        READABLE while work is owed and one sleeper is woken), and a thread of the
        calling process that enters the port carries it out: it copies the reply
        into the buffers the call named, or completes the call as `PeerClosed`,
        `Timeout` or `Cancelled`, discarding a reply that came for a call already
        ended. A thread of another process waiting on the same port leaves the work
        where it is.

        The machine is told the earliest deadline when a call brings it forward
        (`callDeadlineChanged`); its timer calls `expireCalls(limit:)`.

        ```sh
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.AsyncCallTests'
        ```

        `AsyncCallBenchmarkTests` measures a call made, answered and collected with
        16 and with 16,384 other channels and ports open, each of those channels
        with a call outstanding, and fails when the second costs more.

        ```sh
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.CallSpaceTests'
        ```

        `CallSpaceBenchmarkTests` measures a call begun and then answered, cancelled
        or expired with 16 and with 16,384 other ends holding calls, and fails when
        the second costs more.
        """#)

        DocText("Kernel-started services").docHeading(1).tocID("kernel-started-services")

        DocMarkdown(#"""
        `services/` (`TarwinIPCServices`) is the boot-time service machinery: the
        fixed registry of the services the kernel starts before init, the ordering
        and death attribution of their wiring, and the privileged write of the one
        Startup message a bootstrap channel ever carries. The wiring speaks in
        kernel object identifiers because registration, discovery and death
        attribution are object-identity operations. A channel write instead moves
        handle names out of a source table, whose salted names cannot be chosen to
        equal those identifiers. `BootStartupObjectDirectory` is the explicit
        boundary: the composition registers each object pointer with the narrowed
        rights its wiring may pass, and `BootStartupChannelWrite` mints one fresh
        staging-table capability for every entry while reserving the write. The
        channel consumes those ephemeral staging names exactly once; withdrawal
        closes them all, so a refused batch moves nothing and a repeated object
        identifier correctly arrives as two independent capabilities to the same
        object. Directory registration, lookup and withdrawal walk one hash chain
        and are scale-benchmarked with 16 and 16,384 unrelated objects.

        The same package carries the production service endpoint runtimes. On the
        server, `ServiceLoop` validates the wire header, dispatches only the body
        and handles to generated service code, owns the response header and exact
        error body, and uses the fused reply-and-receive operation whenever the
        transport has it. On the client, `ServiceClient` is the fixed-storage
        runtime generated RIDL clients use over blocking `Channel.call`: it writes the
        request header apart from the transaction LibTessera owns, supplies canonical
        padding, enters the transport once, matches the response transaction and
        ordinal against the transaction actually sent, validates exact error replies
        and closes handles attached to a response too malformed to dispatch.
        `ServiceAsyncClient` owns the same identity rules for asynchronous
        `Channel.call`: submission validates the request before one kernel entry and
        returns the transaction the transport actually wrote, while completion
        validates the terminal Service packet, separates kernel transport errors
        from copied service errors and uses the same response-and-handle containment
        rules before generated result decoding. `ServiceAsyncClientCallTable` is the
        fixed production routing half for concurrent calls: caller-pinned slots mint
        generation-checked completion keys, completion indexes one slot directly and
        no operation scans unrelated live or completed calls. Cancellation uses the
        same live-key routing to `Port.cancel` without releasing the operation's slot
        or pinned response storage; only the exactly-once terminal completion ends it.
        The
        wire format's low flag bits (RESPONSE, ERROR, EVENT) are transport routing
        owned by these runtimes alone: a request, reply, error or event may carry
        protocol-defined bits only above them, a generated answer that sets a low
        bit is replaced by the exact Unsupported error rather than published, and
        replies and events expose their high bits to generated decoders with the
        proved routing bits removed. Method
        argument and result coding remains generated; the runtime owns the transport
        identity and ownership rules no generated method may reinterpret.
        `ServiceEventWriter` and `ServiceEventReader` give one-way service events the
        same fixed-storage treatment: generated code codes only the event body while
        the runtime writes or validates the exact transport header, preserves the
        all-or-nothing handle ownership rule, closes undispatched handles and drains
        a pump activation under an explicit positive message limit rather than
        looping unboundedly behind a refilled channel. `ServiceClientBenchmarkTests`,
        `ServiceAsyncClientBenchmarkTests` and `ServiceEventBenchmarkTests` measure
        repeated calls, asynchronous submission/completion, publication, receipt and
        bounded draining at small and large completed-operation history and fail when
        their cost grows.

        ```sh
        cd services
        swiftq run swift test -j 2 --filter 'TarwinIPCServicesTests\.BootStartupObject'
        sh check-embedded.sh
        ```
        """#)

        DocText("Checking a change").docHeading(1).tocID("checking-a-change")

        DocMarkdown(#"""
        Run the tests of what you changed, with capped parallelism:

        ```sh
        nice -n 10 swift test -j 2 --filter 'TarwinIPCTests\.ServiceWaiterTests'
        ```

        `check-embedded.sh` compiles the package and the kernel modules it depends on
        as freestanding Embedded Swift with allocation disabled, for AArch64, x86-64
        and RV64. A change that type-checks on the host but cannot enter the kernel
        image fails there. `large/check-embedded.sh` does the same for
        `TarwinIPCLarge` and the memory-manager kernel modules it joins, so the
        copy-on-write composition is held to the freestanding boundary as well.
        `kernel/check-embedded.sh` compiles `TarwinIPCKernel` and every kernel
        module it joins for the three targets and additionally holds
        `TarwinIPCKernel` itself to the section 8.1 kernel profile: strict memory
        safety with no unmarked unsafe construct, `tarwin-kernel-check` over the
        module's SIL for each target (TARWIN-K0001 context discipline, TARWIN-K0003
        unsafe invariants, the floating-point rule and the recursion bound), no
        unwind tables and no floating-point or vector registers in the aarch64
        object. The portable modules' own profile gate is
        `tests/check-kernel-profile.sh`.
        """#)

        DocText("Benchmarks").docHeading(1).tocID("benchmarks")

        DocMarkdown(#"""
        Every table has a scale benchmark beside its tests: it runs equal batches of
        the operation with unrelated entries loaded and fails when late batches cost
        more than early ones (`tests/TarwinIPCTests/BenchmarkTiming.swift`).

        `DirectSwitchBenchmarkTests` measures the round trip section 16.4.4 bounds: a
        64-byte call that switches onto a parked server and a 64-byte reply that
        switches back. It prints two figures. "direct-switch round trip" goes through
        the production scheduler; "direct-switch IPC state machine" uses a CPU that
        does nothing but track who runs, so it is this package's own share.

        The tables are generic over the CPU type. The kernel image is Embedded Swift,
        which always specializes them. A host release build specializes them only with
        cross-module optimization, and without it the figures are several times
        higher and say nothing about the kernel:

        ```sh
        nice -n 10 swift test -c release -j 2 \
          -Xswiftc -enable-testing -Xswiftc -cross-module-optimization \
          --filter 'TarwinIPCTests\.DirectSwitchBenchmarkTests'
        ```
        """#)

        DocText("The section 34.2 round trip").docHeading(1).tocID("the-section-34-2-round-trip")

        DocMarkdown(#"""
        Section 34.2 gates the IPC round trip against Linux's pipe, Unix-socket and
        futex ping-pong (budgets `ipc.pipe`, `ipc.unix-socket` and `ipc.futex` in
        `conformance/Sources/Acceptance/Catalog.swift`). Both sides of that
        comparison are here, measuring the same thing: a client sends 64 bytes, a
        server changes every byte of the body and answers with 64, the client checks
        the answer; both are pinned to one CPU; a warm-up is not timed; the value is
        the timed span divided by the rounds, in microseconds to the picosecond,
        rounded down. A trial with any failed round has no value. The raw capture
        is the same tab-separated `tarwin-ipc-round-trip` version-1 log on both
        systems, so a comparator difference cannot be hidden in evidence syntax.

        - Tarwin: `Sources/TarwinIPCRoundTrip/RoundTrip.swift`. `RoundTripServer.serve`
          and `RoundTripClient.run` are the two processes; `RoundTripKernel` is the
          three system calls and the clock, which the process running the workload
          supplies from LibTessera. `RoundTripCapture.write` serializes the trial's
          canonical evidence into caller-supplied storage without allocation and
          without a partial write: metadata tokens, the CPU, warm-up count, rounds,
          interval and failure count are validated and sized before the first byte,
          and the microsecond value is rendered exactly as the Linux comparator does.
          Tarwin's value is the same for the three budgets: the `Channel.call` round
          trip of section 16.4 is its answer to all three.
        - Linux: `linux/ping-pong.c`, run by `linux/run.sh <output directory>`, which
          writes `<output directory>/ipc.<workload>/linux-<trial>.log` for 10 trials
          of each workload (`TRIALS` changes the count; options after the directory
          go to `ping-pong`).

        Figures from a development host are not gate results: section 34.2 measures
        on the reference devices.

        `kernel/Tests/TarwinIPCKernelTests/RoundTripWorkloadTests.swift` runs the
        workload through the kernel's service context. The workload's server answers
        and waits in one system call: `Service.reply` in its waiting form (decision
        IP-082; `ServiceReplyWait` in `Sources/TarwinIPCObservers/ServiceCalls.swift`
        builds its words), which replies, then returns the next request in the buffers
        the reply left from.

        Below the call, `DirectSwitchCPU.replyAndWaitResult`
        (`Sources/TarwinIPCChannels/DirectSwitch.swift`) is the scheduler operation
        that publishes the reply, switches to the caller and leaves the server parked
        as a receiver in one step; `ServiceWaiters.adopt` then registers it, so the
        next call switches straight to a server that never ran in between (two
        switches a round trip, whatever the two threads' classes).
        `tests/TarwinIPCTests/ServiceWaiterTests.swift` shows that over the test
        scheduler and over `TarwinSched.BootstrapCPU`. The production scheduler's
        native fused operation is `BootstrapCPU.replyAndWait`, returning the
        scheduler's own result type because `tarwin-sched` does not depend on IPC.
        `SchedulerBridge` converts it into the IPC boundary's
        `DirectSwitchCPU.replyAndWaitResult`: a server that replies in the waiting
        form is parked again before its caller runs, the registry adopts that
        receiver, and the next call switches straight to it although the server never
        ran in between. A scheduler without the operation can still use the
        boundary's default, which replies and leaves the server schedulable; there
        the one system call saves a kernel entry per request but not the server's
        extra run.
        """#)

        DocText("Rings over the memory manager").docHeading(1).tocID("rings-over-the-memory-manager")

        DocMarkdown(#"""
        `ring-memory/` (`TarwinIPCMemory`, decision IP-083) is the memory manager's
        side of `PortCallMachine.pinPortRing` and `unpinPortRing`: `PortRingPins`
        pins a range of a `TarwinMM` Memory object and maps its frames as one run of
        kernel bytes; `MemoryPortRings` is what a kernel's machine forwards the two
        functions to. See `ring-memory/README.md`.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
