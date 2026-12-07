import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/tarwin-arch-hosted/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "Hosted layer zero", path: "tarwin/arch-hosted/operator-contract")
enum TarwinArchHostedOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Regular Swift 6 for Apple silicon macOS, exposing `TarwinArchHosted` without
        making the other Tarwin layers import Darwin. The manifest deploys at
        macOS 26, the hosted Tessera deployment floor per TarwinHosted.md, matching
        the floor kcore requires. No task ports are acquired from other processes.

        `HostPort` adopts exactly one right reference. A receive right can be
        constructed with its Mach message-queue limit already installed
        (`receive(queueLimit:)`, including guarded construction), so no sender can
        observe the default limit first; `queueLimit` reads the kernel state and
        `setQueueLimit` changes it for subsequent sends while messages already
        queued remain queued. Borrowed receive rights and
        file descriptors must remain valid until their event registrations are
        cancelled; registering a receive right reserves its port-set membership.
        Readiness never consumes a Mach message or bytes from an fd. Tokens are
        queue-local, cancellation is idempotent, and concurrent waiters may split
        events between themselves. A user event is the manual completion edge beneath
        hosted kernel work: signalling it wakes a waiter without carrying a message,
        signals already pending coalesce because the waiter drains every completion
        that became ready, delivery resets the edge, and a cancelled or non-user token
        is refused. macOS provides the edge through `EVFILT_USER`; Linux provides the
        same edge through an eventfd, so the portable gate surface is not macOS-only.
        Timers take absolute nanoseconds in
        `HostClock.absoluteNanos()`'s epoch (not continuous time). A nanosecond
        deadline converts to the first host tick that does not start before it, so
        no timer fires ahead of its deadline whatever fraction of a tick the
        timebase leaves. Repeating timers remain anchored to the first deadline and
        are rearmed with absolute Mach deadlines on delivery. Missed intervals are
        counted in `data`, without drift.
        Registration, cancellation and readiness dispatch look up the registration
        (or the one descriptor's registrations) directly: their cost does not grow
        with the number of registrations the queue holds.

        `HostMachTransport` is the owned message path beneath hosted gates and
        task-host command channels. Sending borrows a send right and copies it;
        a request may carry a send-once right made from a borrowed receive right.
        A received send-once right is owned by `HostSendOnceRight`: a successful
        simple or complex answer moves it into the reply, while a failed answer,
        cancellation or destruction releases it, exactly once even under concurrent
        attempts. Complex answers carry port and out-of-line-memory descriptors in
        the same order the receiver adopts them, and local validation of an answer
        never spends the right before Mach is invoked.
        `HostPortSet` owns one port set while its members remain owned by their
        callers. Mach requires each message's total size to use its four-byte user
        wire granularity and does not carry a separate inline payload length. Sends
        whose size the user ABI cannot represent therefore fail locally rather than
        being padded or truncated; representable payloads are copied exactly.
        Receiving reserves Mach's complete format-zero security trailer even when no
        audit is requested, so an empty message fits exactly rather than reporting
        `MACH_RCV_TOO_LARGE`. It copies only the payload arrived with and reads audit
        trailers at Mach's rounded message boundary, including after payloads whose
        size is not a multiple of the larger audit-trailer alignment. An audit
        trailer becomes `HostAuditIdentity` through the host audit-system extraction
        routines: its process number and version together identify one execution even
        after the number is recycled, while the user, group and session fields remain
        visible for authorization decisions. `HostAuditIdentity(task:)` reads the same
        identity independently through a task send right. Linux has no Mach ports,
        so the same interface fails closed there rather than imitating kernel
        rights with file descriptors.

        The complex-message path carries port descriptors beside inline
        payloads. Its sender-side forms are non-destructive: copy a send right
        (including a `HostMemory` memory-entry right), or make a send or send-once
        right from a borrowed receive right. Received rights are owned by
        `HostMachReceivedPort` in descriptor order. Dropping or closing that owner
        releases the right exactly once; `adoptPort` moves it into `HostPort`, and
        `adoptMemoryEntry` moves a send right into `HostMemory` after validating the
        byte count and maximum access the message's own protocol supplied. Mach does
        not distinguish memory entries from other send rights at this boundary, so
        that metadata is part of the higher-level protocol. Out-of-line memory
        descriptors are also transferred exactly: senders lend a non-empty range for
        the duration of a non-destructive physical or virtual copy, receivers adopt
        the kernel-provided range in one owner, and `close` or final release
        deallocates it exactly once. Ordered descriptors are exposed as such, while
        unsupported flavors are still destroyed as invalid rather than exposing bytes
        or rights without their ownership.

        Guarded receive rights use Mach's guarded port descriptor rather than an
        ordinary port descriptor. `HostPort.guardedReceive` constructs a receive
        right whose context is required for destruction or transfer; strict creation
        hides that context from context queries and immovable creation forbids moving
        it away. `sendMovingReceive` is the deliberately destructive move form: local
        validation happens first; once `mach_msg` is invoked the caller has lost the
        right whether Mach queues the message or the send fails, because Mach consumes
        moved rights atomically. A guarded right may move only into an immovable
        guarded receive right in the receiver; an unguarded right proves that it was
        unguarded before moving, whether or not the receiver becomes immovable.
        Receivers must opt in with `acceptGuardedPortDescriptors`,
        receive the right in descriptor order with its opaque context and flags, and
        then adopt or close it exactly once. Adoption carries an immovable right's
        context into `HostPort`, so its destruction uses the guarded destruction
        call rather than raising a guard exception.

        Mach port lifecycle notifications are primitive owned messages rather than
        side-channel polling. `requestNotification` arms no-senders for a receive
        right, or dead-name and send-possible for a send or send-once right, moving a
        fresh send-once notification right into Mach and releasing any replaced
        request exactly once. Mach keeps dead-name and send-possible in one request
        slot per send right, so arming one replaces the other;
        `cancelSendRightNotification` cancels either form while
        `cancelNoSendersNotification` cancels the receive-right request. Releasing a
        replaced or cancelled send-once right can itself queue Mach's automatic
        send-once notification; callers must drain it rather than treating every
        notification-port message as the armed event. Received
        messages decode `HostMachPortNotification` exactly: no-senders carries the
        make-send count, send-possible, dead-name and port-deleted carry the port
        name, port-destroyed carries its receive right as the message's owned port
        descriptor, and an unused reply right's automatic send-once notification is
        `.sendOnce` with an empty payload. A send-possible request armed with
        `armWhenPossible: false` is completed by a send whose
        `armSendPossibleNotification` passes Mach's send-notify option when the
        destination queue is full. Message identifiers remain user-owned elsewhere in
        Mach: ordinary traffic whose identifier happens to equal a notification
        identifier is delivered as a message unless its payload has the exact
        kernel-notification shape.

        `HostMemory` adopts exactly one Mach memory-entry send reference. Anonymous
        entries are page-rounded and carry a maximum access; with `purgeable` they
        are XNU purgeable objects. Entries captured from an existing mapping either
        share its pages or hold a copy-on-write snapshot. `clone` adds an owned send
        reference rather than aliasing ownership. A subentry shares a page-aligned
        subrange of its parent with no greater maximum access; it is a restriction,
        never a copy. Access rejects unknown bits and never combines write with
        execute. Mapping is in whole pages, anywhere or at a fixed address with
        explicit overwrite, and copy mappings are copy-on-write. Capture and
        fixed-mapping ranges whose end would wrap the host address space are refused
        before the kernel call. A
        `HostMemoryMapping` deallocates its range exactly once, can change its
        current protection within the entry's maximum (including none), and can
        replace itself with inaccessible reserved address space for a later fixed
        overwriting map. A mapping of a purgeable object reads the object's state
        through XNU and, with the access needed to change the object, sets it:
        setting volatile reports the previous state, setting empty discards the
        contents at once, and a previous or queried empty state is the memory-loss
        report section 13.8 requires when the object is marked non-volatile again.
        Purge control of an object XNU did not create purgeable fails. Linux has no
        Mach memory entries, so the same interface fails closed
        there rather than imitating kernel authority.

        `HostMemory.sealedImage(contents:)` is the executable-image path for an
        image whose memory size is its contents; `sealedImage(bytes:contents:)`
        states a larger memory size for zero-filled image data. It copies non-empty
        verified bytes into a `MAP_JIT` allocation, rounds the object to whole host
        pages with zero padding, invalidates the instruction cache for those bytes
        and seals the allocation read-execute before capturing it as a shared memory
        entry and unmapping the original range. The entry's maximum is read plus
        execute, so neither its owner nor a receiver can map it writable or restore
        write access to one of its mappings. Creation is supported on the Apple
        silicon hosted execution target and fails closed anywhere else.

        Workers set a background pthread QoS baseline and use owned pthread QoS
        overrides for remote class changes, releasing overrides on change and exit.
        On Linux the CPU counts are the calling thread's affinity mask (falling back
        to the online count only when the kernel refuses that read), never the whole
        machine's count when a container or cpuset admits fewer processors.
        Initial policy is applied before the body runs. A realtime policy carries
        Tarwin's three independent nanosecond values through XNU's time-constraint
        policy: computation, constraint and period remain distinct rather than the
        constraint collapsing to the period; `currentTimeConstraint()` reads the
        policy XNU holds, converted back to nanoseconds, and leaving realtime resets
        the thread to standard scheduling. Failed time constraints throw rather than
        silently claiming realtime service. `waitUntilFinished()` must not be called
        on the worker itself. Memory-pressure callbacks run on a private Dispatch
        queue; cancellation does not interrupt a callback in flight.

        `HostWorkInterval` is the hosted layer's XNU interval workgroup (HS-010). It
        owns one `os_workgroup_interval_t` in the Mach absolute-time clock, converts
        Tarwin nanosecond start and deadline values with the same no-early rounding
        as host timers, and does not make its creator a member implicitly. Membership
        is scoped per thread through `withMembership`: joining and leaving are exact
        even when the body throws, so a thread cannot exit with a live join token.
        Where XNU permits nested workgroups, scoped bodies naturally leave in reverse
        order. An interval start timestamp is when that instance
        began, normally now or the recent past rather than a future period boundary.
        `start`, `update` and `finish` are member-only operations: the owner tracks
        its scoped memberships per thread and rejects a non-member before entering
        XNU's invalid-call state, then calls XNU directly and surfaces its ordering
        refusals. A second start before finish, an update or finish outside the
        current instance, a malformed interval and work after cancellation all fail
        rather than being hidden by the wrapper. Intervals are
        repeatable, cancellation is permanent and destruction cancels before the last
        object reference is released. Linux has no kernel work interval object, so
        construction fails closed there rather than pretending a thread attribute is
        one.

        `HostProcess` is the exact child-process launch beneath hosted tasks. It uses
        `posix_spawn` with no inherited file descriptors, an empty environment, and a
        clean signal mask and dispositions (so the spawning worker's signal state
        cannot make the launch unresumable), starts the child suspended by default,
        and requires a borrowed send right to install as the child's
        bootstrap special port; omitting that right would silently expose the parent's
        ambient bootstrap namespace. A launch given `exceptionPort:` installs that
        borrowed send right in the same spawn, in the
        `EXCEPTION_DEFAULT | MACH_EXCEPTION_CODES`/`ARM_THREAD_STATE64` form
        `HostExceptionPort` serves, so the first user instruction cannot fault before
        its handler exists. The same ordering lets the owner register the
        process-exit edge before user code resumes; the edge does not reap the child.
        `reap` is nonblocking, uses `wait4` so the wait status and final `rusage`
        belong to the same reap, caches both once, decodes either an exit code or
        terminating signal, and exposes user CPU time, system CPU time and the peak
        resident set in exact nanosecond and byte units. It refuses external reaping
        rather than accepting a recycled process number, and a process-exit
        registration after the owner's reap is refused for the same reason.
        `terminate` sends SIGKILL without hiding the later exit status, and
        destroying an unreaped owner kills and reaps its child so neither a running
        task nor a zombie escapes Tarwin process ownership.

        Exceptions use `EXCEPTION_DEFAULT | MACH_EXCEPTION_CODES`, retrieving
        `ARM_THREAD_STATE64` from the supplied faulting thread right. This avoids
        depending on protected-identity exception APIs for this stage. Sinks run on
        the receive worker; they must not wait for the faulting thread or for a
        thread that is releasing the service. Resume edits PC, SP and x0–x28 and
        preserves the remaining register state. Termination resolves the faulting
        task's process identity and sends SIGKILL; Mach task termination rejects
        ordinary user tasks. Installing captures the previous exception ports,
        including heterogeneous per-exception port, behavior and flavor triples, and
        holds the target right until restoration. `uninstall` restores them exactly
        once; releasing the service with an installation still active first restores
        the captured handlers so new faults rejoin the prior handler chain, then
        wakes its receive worker through an independent control port and waits while
        the worker drains requests already accepted by the service. If a sink itself
        drops the last reference, that same drain continues as the callback unwinds
        because a thread cannot synchronously join itself. Installing on a task is
        intended for the cooperating task host's own task port.

        The C bridge supplies the MIG-checked exception server and pthread/Mach
        interfaces that are awkward to express through Swift's imported unions.
        Regenerate its checked-in server with the macOS SDK:

        ```sh
        cd Sources/CHostDarwin
        xcrun mig -arch arm64 -isysroot "$(xcrun --show-sdk-path)" \
          -header /dev/null -user /dev/null -sheader hosted_excServer.h \
          -server hosted_excServer.c HostedException.defs
        ```

        Run `swift build` and `swift test`. The exception tests run an isolated helper
        process with a thread-level exception port, deliberately fault at address
        0x1000, check decoded registers/address, then test both resumption and task
        termination. No fault is deliberately raised in the XCTest process.
        `HostEventQueueBenchmarks` prints the cost of timer, user-event and Mach port
        registration and cancellation, user-event signal and delivery, descriptor
        readiness dispatch, and one gate-shape combined send and receive at a small
        and a large size: the first three are the
        evidence that registration, cancellation and dispatch do not follow the
        number of registrations the queue holds, and the round trip is the hosted
        evidence for the gate budget of TarwinHosted.md section 6 beside unrelated
        queued traffic. `HostWorkIntervalBenchmarks` prints start, update and finish
        progress reporting beside unrelated live workgroups, the evidence that XNU's
        work interval path does not scan the process's other workgroups.
        `HostProcessBenchmarks` prints exact child launch cost, including launch with
        its exception port installed, and final reap cost beside unrelated live
        processes, the evidence that process supervision does not scan the tasks
        already launched.
        """#)

        DocText("The hosted architecture port").docHeading(1).tocID("the-hosted-architecture-port")

        DocMarkdown(#"""
        `TarwinArchHostedMachine` is what the hardware ports (`tarwin-arch-aarch64`
        and its siblings) are to a kernel package, for a run on the host. It depends
        only on `kcore`, builds on macOS and Linux, and lets a kernel package run
        the code it would run on hardware in its host tests:

        - `HostedMachine`: a fixed set of virtual CPUs, each executed by one host
          thread at a time (`enter`/`leave`, `run(cpu:)`, `start(cpu:)`), with a
          per-CPU base (section 8.4), an interrupt mask, an invariant counter
          (host clock or manual) and a one-shot deadline comparator per CPU.
        - Message-signalled vectors (section 18.2 item 3): `allocateMessageVectors`
          gives a device slot vectors routed to a CPU, `routeMessageVector` moves one
          when the driver's thread moves, and `signalMessage` delivers only from the
          slot that holds the vector, counting anything else as blocked, as
          interrupt remapping does. They are delivered and completed like lines.
        - Interrupts (section 18): device lines with edge or level trigger, an
          ordinary and a non-maskable class, acknowledge-and-mask on delivery and
          `completeLine` to unmask; reschedule, remote-call and stop
          inter-processor interrupts. Interrupts are delivered on the receiving
          CPU's thread when it unmasks, polls or waits for an interrupt, never
          asynchronously.
        - `HostedInterruptMask` (kcore's `KernelInterruptMask`) and
          `HostedSleepBackend` (kcore's `KernelSleepLockBackend` and
          `KernelRwLockBackend`), so kcore's locks work unchanged.
        - `HostedKernelStack` (guard page below, measured depth) and
          `HostedMachineContext` with `switchContext(to:)` (section 8.3).
        - Exception stacks (section 8.3, `ExceptionStacks.swift`, decision AH-073):
          `installExceptionStacks` gives every CPU a stack of its own, with a guard
          page below and a shadow stack beside it, while all CPUs are offline. The
          interrupt handler and the exception handler then run on the stack of the
          CPU that takes the entry (`exceptionStack(ofCPU:)`, whose measured depth
          is held to the stack rule), and what nests stays on it
          (`isOnExceptionStack`). The thread moves its own stack pointer
          (`CHostedStack`, arm64 and x86-64), so it stays the same host thread.
          Nothing switches threads up there: `switchContext(to:)` is refused. A
          handler calls `requestThreadWork()` instead, and when the CPU's outermost
          entry returns to user code or to kernel code that had interrupts
          unmasked, the function given to `setThreadWorkHandler` runs on the
          interrupted thread's own stack with interrupts masked, takes the request
          (`takeThreadWork()`) and may sleep or switch; the thread may come back on
          another CPU. Kernel code interrupted with interrupts masked gets none and
          the request stays set, as the hardware ports have it (AA-046, AX-049,
          AR-053). A machine without exception stacks handles where it was
          interrupted, as before.
        - `HostedSchedulerMachine`: the scheduler's machine boundary (sections
          11.3 and 12.10). Each thread has a frame with its floating-point and
          vector registers, saved eagerly at every switch; SVE, SME and AMX state
          is lazy per thread (`useExtendedUnit` traps once, the switch mask follows
          the thread across CPUs); kernel floating-point brackets nest in per-CPU
          frames; accounting runs are charged in counter ticks. A thread may
          continue on a `HostedMachineContext` of its own: `restore` selects it and
          `completeSwitch()` changes the stack once the scheduler is done.
          `releaseExtendedVectors(thread:)` is the permanent-removal hook of
          section 12.10 rule 3: taken exactly once per removal and never on
          migration (`extendedUnitReleaseCount`), it drops the thread's used-unit
          mask and saved unit state, the storage a pinned implementation recycles;
          releasing a thread still loaded on a CPU is a contract violation counted
          as a frame fault that recycles nothing.
        - Panic support (section 30): `requestStop(excluding:)` and `forceStop(_:)`
          halt the other CPUs without waiting, first maskably, then non-maskably;
          `HostedWatchdog` is the platform watchdog, counting against the machine
          counter and recording a reset when it is not serviced in time.
        - Reset (sections 28.4 and 30.1): `reset(_:)` puts the machine in reset
          for good and halts the other CPUs; a `HostedResetDomain` holds what
          outlives it, a reserved memory region that a warm reset keeps and a cold
          one zeroes, and the reset indication the next boot (a new machine on the
          same domain) reads once. A watchdog expiry is such a reset.
          `HostedPanicHardware` is the hardware half of `PanicPlatform`.
        - Bringing up CPUs (sections 6.6 and 6.7, `CPUStart.swift`): a machine
          given start firmware (`installStartFirmware`) holds its other CPUs the
          way PSCI, SBI HSM and the wakeup mailbox do. The kernel declares the
          code a CPU can be sent to (`declareSecondaryEntry(at:)`) and asks for a
          CPU from one that runs (`startCPU(_:entry:context:)`); the answer is a
          `HostedCPUStartStatus` and the call does not wait. An accepted CPU is
          `onPending` (`cpuPowerState`) for the firmware's start latency on the
          machine counter, then executes at the entry with the context word, on a
          host thread of its own, in the state `enter(cpu:)` gives: ordinary
          interrupts masked, no per-CPU base and no execution control, so
          enabling them is the first thing its entry does. A CPU that returns
          from its entry is off and can be started again. `setCPUStartFault` is
          the platform refusing a CPU, failing, or accepting a start that never
          arrives, which a kernel finds only by giving up waiting. A start still
          on its way refuses the jump into the next kernel, and one overtaken by
          a reset never runs (`cpuStartFailureCount`). `start(cpu:)` and
          `enter(cpu:)` remain the way a test puts a CPU online without firmware;
          `joinStartedCPUs` is the test's teardown.
        - Soft reboot (section 29.3 step 3, `SoftReboot.swift`):
          `enterKernel(blockAddress:quiesceStarted:)` jumps into the next kernel
          without a reset. It is refused, with the reason, unless ordinary
          interrupts are masked on the calling CPU and every other CPU is parked,
          stopped or offline. The machine is then over, but nothing went through
          firmware: memory is untouched, no reset is indicated, the counter is not
          reset and an armed watchdog goes on counting. The next kernel is a new
          machine on the same `HostedResetDomain`, which reads the
          `HostedKernelEntry` once (`takeKernelEntry`) and starts the held CPUs
          itself. `HostedSoftRebootHardware` is the hardware half of
          `SoftRebootPlatform` in tarwin-update.
        - System suspend (sections 26.1 and 26.2): `parkSecondaryCPUs` parks
          every other running CPU in its deepest idle state, where it executes
          nothing and takes no interrupt until `resumeSecondaryCPUs`;
          `enterMemorySelfRefresh` is refused unless every other CPU is parked and
          keeps any CPU from coming online while it lasts. `waitForWake` is the
          suspending CPU's idle: only a wake source ends it, which is a line or
          message vector marked with `setWakeCapable`, the machine's wake alarm
          (`armWakeAlarm`), an inter-processor or non-maskable interrupt, a
          `kickWake` left by another CPU, or a reset. `HostedSuspendHardware` is
          the hardware half of `SuspendPlatform` in tarwin-power.
        - Speculative execution (section 25.8): each CPU has a modelled branch
          predictor that user code trains (`runUserBranches`).
          `admitSpeculation` resolves what the CPU's `HostedProcessorModel` needs
          from what the hardware reports and `HostedSpeculationModelTable`, or
          finds the CPU unsupported; `takeException` from user mode then clears
          the history before the handler runs, and `crossProcessBoundary` takes
          the prediction barrier unless both threads belong to one job.
          A guest trains the same predictor and leaves what it handled in the
          CPU's buffers (`leaveDataInBuffers`, the guest instructions
          `sampleBuffers` and `samplePredictor`); once the CPU is admitted, every
          `HostedVirtualizationUnit.enter` applies the model's
          `HostedGuestSpeculationControl` on the way in and on the way out, and a
          model whose buffers hold stale data it cannot clear is unsupported.
          `installCores` gives the hardware threads their cores;
          `core(ofCPU:)` and `vulnerableToSiblingLeak(cpu:)` are what a scheduler's
          core description takes, `setCoreOccupant(job:)` says what a CPU runs and
          `coreSharingViolationCount` counts two jobs found on one leaking core
          (`siblingDataSampled` is what such a sibling reads).
        - Shadow stacks (sections 8.3 and 11.3): a `HostedShadowStack` beside a
          kernel stack, with a guard page below and above, held by one context at
          a time (`HostedMachineContext(stack:shadowStack:)`,
          `selectShadowStack`). `shadowCall` records a return address and
          `shadowReturn` refuses any other; running off either end is the fault at
          the guard page. A user shadow stack is pages mapped `.shadowStack`,
          which no ordinary user store or kernel copy can write: `userShadowCall`,
          `userShadowReturn` and restore tokens (`userShadowSaveToken`,
          `userShadowRestore`, consumed once) are the only writers besides the
          kernel's `storeUserShadowWord`. `takeShadowStackFault` takes the
          exception a fault raises.
        - Execution protection (sections 6.7, 7.4, 10.3 and 25.2,
          `ExecutionProtection.swift`): pages carry `.execute`, and user code runs
          only from such a page (`userFetch`). A CPU comes online with no controls
          and enables its own with `setExecutionControls`: `.neverExecuteUser` and
          `.neverAccessUser` make a kernel fetch or a direct kernel access of user
          memory a fault (`kernelFetch`, `kernelDirectLoad`, `kernelDirectStore`;
          the user copies are the one way through), `.branchTargets` makes a
          kernel indirect branch fault unless it reaches a landing pad
          (`HostedBranchTarget`) in code declared with `declareKernelCode`, and
          `.pointerSigning` turns `signPointer` and `authenticatePointer` on, under
          the per-thread keys of `installPointerKeys`. User branch tracking is per
          thread (`setUserBranchTracking`, `userIndirectBranch`). With a control
          off the hardware lets the access through and counts it
          (`kernelUserExecutionCount`, `kernelUserAccessCount`,
          `untrackedKernelBranchCount`), and `writableExecutablePageCount` on an
          address space or a translation table is how many pages are mapped both
          writable and executable. `HostedTranslationUnit` has the same checks for
          kernel-maintained tables. `takeExecutionFault` takes the exception.
        - Debug registers (sections 11.4, 18.4 and 28.5, `DebugHardware.swift`):
          each CPU has breakpoint and watchpoint registers and single-step, each
          for user code, kernel code or both (`setBreakpoint`, `setWatchpoint`,
          `setSingleStep`). `debugFetch` and `debugAccess` are an instruction and
          a load or store about to happen; an event means it did not. A thread's
          registers are one value (`HostedDebugRegisters`) the kernel saves and
          loads with it (`debugRegisters`, `installDebugRegisters`).
          `takeDebugEvent` delivers a user event as the breakpoint exception and
          enters the kernel debugger (`setDebugHandler`) for a kernel one; with
          no debugger installed, as in a release image, a kernel event is a kernel
          fault.
        - Protected data (sections 25.2 and 25.2.1): `HostedProtectedMemory` is
          pages the kernel only ever sees read-only. The calling CPU's writable
          alias (`openAlias(containing:)`, `store`, `closeAlias()`) is one page
          wide, needs ordinary interrupts masked, and is the only way to change
          them: with the machine's interrupt mask these are the architecture's
          pieces of `GatedWriter.write` in tarwin-security.
        - Protection keys (sections 25.2 and 25.2.1, `ProtectionKeys.swift`): a
          machine given keys with `installProtectionKeys` has the other way to
          open protected data, the supervisor protection keys of x64 and the
          permission overlay of AArch64. A `HostedKeyedMemory` is pages mapped
          once under a key, and each CPU has a register (`HostedKeyRegister`,
          `protectionKeyRegister`, `loadProtectionKeyRegister`) that says what it
          may do with each key. A store reaches the pages only on a CPU whose
          register has the key open for writes; anywhere else, another CPU
          included, it is a fault (`takeProtectionKeyFault`,
          `protectionKeyFaultCount`). A CPU comes online, and comes back from an
          idle state that loses context, with every key open, so the kernel loads
          the register at bring-up and on resume. `HostedProtectionKey` is one
          key with the members of `ProtectionKeyHardware` in tarwin-security
          (`openWrites`, `closeWrites`). A machine never given keys has none and
          uses the alias.
        - `HostedAddressSpace` and `HostedUserCopy`: user pages over host memory,
          checked access that fails instead of faulting, per-CPU translation
          caches tagged by space, invalidation by inter-processor interrupt.
          `loadUserBytes` and `storeUserBytes` are the boundary's bulk copies
          (section 10.3), one pass a page at a time; a refused bulk store has
          written the pages before the one it stopped at, as a hardware copy
          routine has, and `copyOut` is the store that writes nothing then.
        - Exceptions (section 18.4): `takeException` with a `HostedTrapFrame` and a
          cause saves the interrupted mask, masks, runs the kernel's handler with
          the disposition (system call, user fault, machine check, kernel panic)
          and restores on return; nesting is bounded per stack.
        - The thread pointer (section 11.3 rule 4): `createThreadFrame` takes the
          address of the thread control block, which `userThreadPointer` (the
          register user code reads and writes) holds when the thread first runs.
          A switch saves it with the outgoing thread and loads the incoming one's;
          an exception puts it in the frame, and a value the handler stores there
          is the register of the interrupted thread when it resumes, even when
          the handler took that thread off the CPU.
        - The system-call instruction (sections 10.1 and 10.2,
          `SystemCallEntry.swift`): `HostedSystemCallConvention` is the hosted row
          of section 10.2's table (call number in register 16, arguments in 0 to
          7, status, detail and two values in 0 to 3) and gives the address of
          the instruction a frame was entered from, which section 10.1 compares
          with LibTessera's range. `executeSystemCall` is user code executing the
          instruction: it takes the exception and, when the kernel returns,
          reports the results and every piece of state rule 3 has preserved that
          came back different: general registers, stack pointer, flags, thread
          pointer, floating-point and vector registers (on the CPU the thread
          resumed on, when the call slept), and whether the thread continues
          after the instruction.
        - Memory errors (section 18.5): `injectMemoryError` is the hardware
          reporting a corrected or uncorrected error in a host page (error
          interrupt or non-maskable machine check, records in a fixed bank). An
          uncorrected error poisons the page for checked user access at once.
          `resolveMemoryError` says what the section requires (count, retire,
          terminate the mappers, panic) from who holds the page;
          `retirePage` unmaps it everywhere for good.
        - Device memory (section 19.3): `mapDeviceMemory` puts a device model
          (`HostedDeviceRegisters`) behind a range of kernel address space with
          device or write-combining attributes; `mmioLoad` and `mmioStore` are
          single accesses of 1, 2, 4 or 8 bytes that reach the model once, in
          order, or are refused; `mmioOrder` is the barrier that drains
          write-combined stores; `unmapDeviceMemory` ends the mapping for good.
          A model with work due in machine time (`HostedClockedDeviceRegisters`)
          is advanced at interrupt delivery points when its deadline passes, so
          completions and their interrupts do not wait for a later register poll;
          their deadlines share one machine heap whose cost does not follow the
          number of devices.
        - Device memory in a user address space (sections 19.3 and 22.3,
          `UserDeviceMemory.swift`): `HostedAddressSpace.mapDevice` maps pages of
          a device model's registers into a process, from a device offset, with
          `.read`, `.write` or both and device or write-combining attributes: what
          `MmioRange.map` gives a driver and, with `.write` alone, a doorbell
          grant. `userDeviceLoad` and `userDeviceStore` are a user instruction's
          single access on the calling CPU, which reaches the model once at its
          width or is a fault (`takeExecutionFault`). A device page is data for
          user instructions only: nothing is fetched from it, the kernel's user
          copies refuse it like an unmapped address, `protect` does not change
          it, and it never shares an address with a memory page. `unmap` takes
          device pages with the rest; no access made after it returns reaches the
          device, on any CPU. `offersWriteOnlyUserMappings` is whether the
          translation hardware can refuse loads from a page mapped for stores
          only, the fact the kernel reads before it grants a doorbell; on a
          machine told it cannot (`setWriteOnlyUserMappings`), such a load
          reaches the device and is counted (`writeOnlyDeviceLoadCount`).
        - Performance counters (section 28.3): each CPU has a fixed set;
          `programPerformanceCounter` starts one counting an event in user
          execution, kernel execution or both, `execute` is the CPU executing a
          stated amount of work, and a counter with a period raises the
          non-maskable `.performance` interrupt each time it passes it
          (`takePerformanceOverflow` says which counter and where it ran).
        - The performance monitoring unit as registers (section 28.3,
          `PerformanceUnit.swift`): `installPerformanceUnit` says what a CPU's unit
          is (counters of 8 to 64 bits, what each can count, whether overflow
          interrupts, a statistical profiling extension or none), and
          `HostedPerformanceUnit` drives the calling CPU's with the members of
          `CounterHardware` in tarwin-trace: `claim` a counter outside a busy set,
          `start` it from a loaded value, `stop`, `read`, `release`, and
          `overflowed` for the counters that wrapped. `detachSampling` hands a
          session's sampling to the extension, which records where each sampled
          instruction was (`sampled`, `takeSample`, `HostedPreciseSample`) in a
          buffer that drops, and counts, what it cannot hold.
        - CPU idle states (sections 12.7 and 26.1): `installIdleStates` gives CPUs
          a table of states with tarwin-power's fields (entry and wake latency,
          minimum residency, whether the local timer stops, whether context is
          lost). `enterIdleState` stays in one until an interrupt, the wake alarm,
          a reset or, unless the state stops it, the CPU's comparator; the CPU
          runs again one exit latency later. A state that loses context keeps the
          saved registers, empties the translation cache and branch predictor, and
          is refused while interrupts are unmasked, floating-point state is live
          or a protected alias is open. `enterSelectedIdleState` enters the state
          the scheduler chose through `enterIdle(state:)`; `idleResidency` reads
          the machine's own per-state counts. `HostedIdleCapabilities` states what
          the machine can do for a CPU whose state takes something away, in the
          shape of tarwin-power's `IdleCapabilities`: the wake alarm and the other
          CPUs' interrupts wake a CPU whose timer stopped, and the port keeps the
          kernel's register context around a power-down state.
        - Entering an idle state (sections 12.7 and 26.1, `IdleEntry.swift`): a
          kernel enters a state the way its firmware tables say, not by its place
          in a table. `idleEntry(cpu:index:)` is that statement (the wait, or the
          firmware call with the power state the tree and `_LPI` give), and
          `enterIdle(by:)` makes the call on the calling CPU: stayed (with or
          without its context), woken at once, refused this once, or rejected. A
          power state is one state on every CPU and for the machine's life. The
          firmware rejects a parameter that is not a state of the calling CPU,
          can be made not to take a state its tables describe
          (`setIdleFirmwareRejects`) or to deny calls (`denyIdleFirmwareCalls`),
          and counts its calls (`idleFirmwareCalls`). MONITOR/MWAIT and port
          reads are not the hosted machine's. `HostedIdleEntryPort` is
          tarwin-power's `IdleEntryPort` over these types.
        - CPU frequency (sections 12.6, 12.7 and 26.4): `installClusters` groups
          CPUs into clusters with the operating points firmware describes
          (frequency, capacity, power: the fields of tarwin-sched's
          `FrequencyPoint` and tarwin-power's `CPUEnergyPoint`).
          `requestFrequency` takes one of the cluster's own points and takes
          effect one transition latency later; `imposeFrequencyLimit` is the
          hardware holding a cluster below what was asked for, at once, raising a
          line when that changes what it runs at. `clusterFrequency` and
          `frequency(ofCPU:)` read what is really delivered, and
          `operatingPointResidency` is the hardware's count of the time at each
          point, which a kernel's run-time-per-frequency book is checked against.
        - Performance requests (sections 12.7 and 26.4, `PerformanceRequests.swift`):
          `installPerformanceControls` gives clusters the request registers a CPU
          really writes, with a control value for each operating point (the
          `control` of tarwin-power's `FrequencyControlPoint`) and a coordination.
          `writePerformanceRequest` writes the calling CPU's and
          `readPerformanceRequest` reads it. With `anyCPU` the cluster has one
          register and any of its CPUs changes it; with `everyCPU` each CPU has
          its own and the cluster runs at the highest request among the CPUs that
          execute, so one CPU the kernel did not write holds the whole cluster up.
          A CPU's own register is back at the boot point's value when the CPU
          comes online and after an idle state that loses context.
          `setPerformanceRequestsRefused` is firmware that answers with an error;
          a refused write changes nothing. `performanceRequest(ofCPU:)` and
          `performanceRequestWriteCount(cpu:)` are what a test checks the kernel
          left behind. `HostedPerformanceRequestHardware` has the members of
          `PerformanceRequestPort` in tarwin-power, and refuses a request for a
          CPU other than the caller.
        - Heat and energy (sections 26.4 and 26.5): a CPU draws its cluster's
          delivered operating point's power while it executes, and nothing while
          it is offline, stopped, parked for suspend, waiting for an interrupt or
          in an idle state. `clusterPower` is what a cluster draws now and
          `clusterEnergyMicrojoules` is the platform's meter of what it has drawn,
          which a kernel's energy estimate (power at each point times run time at
          it) is checked against. `installThermalZones` places zones over the
          clusters (role, trips and polling interval: the fields of tarwin-power's
          `ThermalZone` description); `temperature(zone:)` is the sensor, which
          follows the power of the zone's clusters after the zone's time constant
          and so falls when the kernel caps frequency or idles CPUs, and
          `settledTemperature` is where it is heading. A zone that reaches its
          shutdown temperature takes the power away: a cold reset with cause
          `.thermal`, counted by `thermalShutdownCount`. Zones are polled; a
          reading depends only on the machine's history, never on when it was
          read before.
        - Kernel-maintained translation (section 18.3): a `HostedTranslationUnit`
          is the translation hardware under a kernel that does its own
          invalidation. The kernel edits `HostedTranslationTable`s (`map`,
          `unmap`, `protect`), each CPU runs one under an address-space identifier
          (`install(_:identifier:flushLocal:)`, the fields of kcore's
          `ContextIDAssignment`) and caches what it reads by identifier and page.
          Nothing is dropped until `invalidateLocal`, `invalidateBroadcast` (absent
          on a unit made without it, where the kernel sends the local one by
          inter-processor interrupt) or a flushing install, so a missed shootdown
          or an identifier reused without a flush reaches the old page;
          `staleTranslationCount` is what a test asserts on before a page is
          reused. `HostedAddressSpace` remains the space that invalidates itself.
        - Access and dirty marks (sections 13.6 to 13.8 and 13.10): a walk that
          a CPU caches marks the entry accessed, and a store marks it dirty; a
          store through a translation cached before the page was dirty walks
          again. A cached translation is used without a look at the tables, so
          marks the kernel takes back (`collectMarks` with `clear`, into a bitmap;
          `clearMarksLarge`) are not set again by a CPU that still caches the
          page: clearing without invalidating loses later accesses and stores.
          `marks(at:)`, `accessedPageCount` and `dirtyPageCount` read them, a
          large page has one set that a split hands to its pieces and a merge
          gathers, and a device that shares the address space marks as a CPU
          does. A unit made with `hardwareMarks: false` marks nothing: an access
          that needs a mark the entry lacks is refused (`markFaultCount`) until
          the kernel has set it (`setMarks`, `setMarksLarge`).
        - Large pages (section 13.2): a unit made with `largePageOrders` has them
          (`largePageOrders(forPageBytes:)` gives the section's sizes). A table
          holds one as a single entry (`mapLarge`, `unmapLarge`, `protectLarge`),
          aligned in user and host memory, and never changes part of it: `split`
          turns it into pages or smaller large pages, `merge` turns a whole,
          contiguous, uniform block into one. A CPU caches a large page as one
          translation, which an invalidation of any page inside it drops; after a
          split it still has the whole of it, and after a merge a CPU holding both
          sizes for an address refuses the access (`translationConflictCount`)
          until the kernel has invalidated.
        - The IOMMU (sections 5.2 and 19.4): a `HostedIOMMU` holds domains
          (`createDomain`, `map`, `unmap`) and the devices attached to them. A
          device model does its DMA through `deviceRead` and `deviceWrite`, which
          reach only what the device's own domain maps, in the mapped direction;
          anything else is blocked and recorded (`takeFault`, an optional fault
          line). The unit caches translations per domain, and a device attached
          with `translationCache` keeps its own: an unmapped page stays reachable
          until `invalidate` and `invalidateDevice` have dropped them, and
          `staleTranslationCount` says whether any is left, which is what the
          kernel must have brought to zero before it reuses a page.
        - Shared virtual addressing (sections 13.12 and 19.4): once
          `enableSharedAddressing` has given a device PASIDs, `bind` binds a
          `HostedTranslationTable` to one, and `deviceRead` and `deviceWrite` with
          a `pasid:` reach what those tables map with the process's permissions.
          A page the device cannot reach is a `HostedPageRequest`
          (`takePageRequest`, `respond(to:_:)`, and `takePageResponse` on the
          device's side) when the device may ask, a recorded fault otherwise.
          Translations stay cached by PASID after an unmap or `unbind` until
          `invalidateShared` and then `invalidateDeviceShared` drop them;
          `staleSharedTranslationCount` says whether any is left.
        - Peer-to-peer DMA (section 19.4): `addAperture` is a device's memory
          aperture at a bus address, `mapAperture` maps pages of it into another
          device's domain, and `removeAperture` is the device no longer decoding
          it, after which every transfer to it is refused. `connect` puts
          devices below a switch: one that does not redirect delivers a request
          for a peer's aperture to the peer without the unit seeing it, whatever
          the domains map, and `reachesDirectly` is that fact for the kernel to
          read before it treats two devices as isolated.
        - Device assignment (section 23.5): `assign(device:to:)` gives a device
          to a virtual machine, after which the addresses of its DMA are guest
          physical addresses translated by the machine's `HostedGuestSpace` with
          the access it gives the guest, and its stores reach the dirty log.
          `bindGuestStage` adds the guest's own tables (`HostedGuestDMAEntry`,
          laid out by `guestStageLevels` and `guestStageIndex`) as a first stage,
          which the unit reads through stage two as it walks them. A device is
          attached to a domain or assigned, never both; `detach` ends either.
          Nested translations stay cached after the guest edits its tables or the
          kernel unmaps, protects or clears the dirty marks of guest pages, until
          `invalidateGuestStage` and `invalidateStageTwo` drop them;
          `staleAssignedTranslationCount` says whether any is left.
        - Memory tagging (sections 13.11 and 14.3): a `HostedTaggedMemory` is
          host pages with a four-bit allocation tag for every 16 bytes, which the
          kernel manages by offset (`setTags`, `tag(at:)`, `pointer(at:)`) and
          keeps with a compressed or swapped page (`saveTags`, `restoreTags`, four
          bits a granule). User pages mapped `.tagged` onto it are checked while
          the CPU's `setUserTagChecking` mode is not `.disabled`: `userAccess` is
          a user instruction's load or store, which faults on a mismatch or, for
          an asymmetric write, goes ahead and is reported by
          `takeAsynchronousTagFault`; `HostedUserCopy` refuses a mismatching
          pointer like any bad address. `HostedTaggedMemory` can also adopt
          caller-owned memory, which is how validation direct maps carry tags;
          overlapping registrations are refused. Kernel-managed
          `HostedTranslationTable` copies resolve tagged pointers without their
          top byte and apply the same matching, synchronous and asymmetric rules.
          `userStoreTags` and `userLoadTag` are the user's tag instructions,
          `randomTag` the generator. `kernelAccess` checks the kernel's own tagged
          pointers once `setKernelTagChecking` is on; `takeTagFault` says what
          failed.
        - Virtualization (section 23): a `HostedVirtualizationUnit` runs guests.
          A `HostedGuestSpace` is a virtual machine's stage-two tables (`map`,
          `unmap`, `protect`) with the hardware's dirty marks (`collectDirty`).
          Guest code is `HostedGuestInstruction`s in guest memory
          (`assemble`), and `enter(_:space:identifier:)` runs a `HostedGuestCPU`
          through stage two until a `HostedGuestExit`: a stage-two fault with
          the access decoded (which the kernel repairs and retries, or completes
          as MMIO with `setRegister` and `skipInstruction`), a hypercall, a
          system-register access, port I/O with its direction, width and data
          where the unit is made with x64's port space (`portIO: true`), a wait
          with nothing pending, a pending physical interrupt (which is also how
          another CPU kicks it out), and the rest of section 23.3's list.
          `HostedGuestCPU.requestExit` is section 23.3's cancellation: a latch
          any thread may set, which ends the run or the next one as `.canceled`
          without making a physical interrupt. The kernel's interrupt controller
          hands interrupts over in list registers (`setListRegister`), and the
          guest's counter is the machine counter through the CPU's fixed-point
          scaling (`setCounterScaling`, for the TSC scaling of x64) less the
          virtual offset of `setCounterOffset` (section 23.4); a unit can be
          made without scaling where the architecture has none. Each CPU caches
          stage-two translations by identifier:
          an unmapped page stays reachable, and a store after a dirty-log clear
          unseen, until `invalidateLocal` or `invalidateBroadcast`;
          `staleTranslationCount` says whether any is left.
        - Direct injection (sections 5.1, 18.2 and 23.4, `DirectInjection.swift`):
          a unit made with it gives each guest CPU a `HostedGuestInterruptFile`
          (`makeInterruptFile`, `HostedGuestCPU.setInterruptFile`), which the
          hardware reads itself. `post` from any thread, or a device's message
          vector remapped with `routeMessageVector(slot:_:toGuest:interrupt:)`,
          reaches the guest without an exit and without a host interrupt; the
          guest acknowledges it after its list registers, lowest number first.
          While the guest CPU is not in the guest the file raises its doorbell
          line (`setDoorbell`) for what arrives, and `hasDeliverable` is what the
          kernel reads before it blocks the guest CPU. `setMasked`, `withdraw`
          and `nextPending` are the kernel's for its emulated controller and for
          saving a guest. A unit without direct injection has list registers
          only.
        - Confidential guests (section 23.6 item 2, `ConfidentialGuests.swift`):
          `makeConfidentialGuest` is a guest whose memory and CPU state the
          kernel cannot read or change. Guest physical addresses below
          `privateLimit` are private: `populate` gives a page by frame, which the
          hardware clears and holds, with contents only before `activate`;
          `reclaim` returns the frame cleared and, on an active guest, leaves the
          address unusable. Addresses from `privateLimit` up are shared: the
          ordinary `HostedGuestSpace` passed to `enter`. A CPU from `makeCPU`
          discloses registers only as its last exit allows (the first seven over
          a hypercall, the one a shared load or a system register read fills or
          a write sends), never its program counter, and is skipped only past
          an instruction the guest left to the host. A private fault names the
          page and the kind of access alone. `measurement` is what the guest was
          built from; the guest's `attest` instruction gets it, with a challenge,
          in a `HostedAttestationReport` that `verifyAttestationReport` checks.
        - Nested virtualization (section 23.6 item 1): `setNestedVirtualization`
          gives a guest CPU a register page in guest memory. The guest's
          accesses to system registers `HostedGuestCPU.nestedRegisterBase` onward
          then go to that page without leaving the guest, and its `enterGuest`
          leaves incomplete with `nestedEntry` for the kernel to run the inner
          guest; off, the registers trap and `enterGuest` is undefined.
          `HostedNestedOuterCPU`, `HostedNestedStageTwo`, `HostedNestedMemory`
          and `HostedNestedHardware` in the hypervisor port compose this real
          outer hardware with tarwin-hv's production nested engine over the same
          stage-two memory, counter, cancellation and interrupt edges;
          `hostedNestedCoordinator` derives the control architecture and hardware
          feature shape from the same capabilities create admission consumes.
        - PCI Express hierarchy (sections 19.1, 19.2 and 19.6, `PCIExpress.swift`,
          `PCIExpressMemory.swift`): `HostedPCIHostBridge` is one segment with its
          ECAM configuration space (`configuration`, mapped with `mapDeviceMemory`)
          and its memory aperture (`memoryWindow`). A test builds what is on it:
          root ports, integrated endpoints, switches and cards with base address
          registers backed by `HostedDeviceRegisters`, MSI, MSI-X and an interrupt
          pin. The kernel's side is what hardware gives it: functions answer only
          on buses the ports above them were numbered for, an absent function
          reads as all ones, base address registers are sized and placed through
          configuration space and decode only inside the windows of the ports
          above them, with memory space enabled, in D0. `HostedPCIFunction.
          signalMessage` sends an MSI or MSI-X message through the machine's
          message vectors under the function's own remapping slot (`messageSlot`),
          held as a pending bit while masked; `setInterruptPin` drives the wired
          line. Function-level reset, secondary bus reset, D3hot to D0 and a
          slot's power controller take a function's state and make it unreachable
          for the recovery time (`HostedPCITiming`, counted in
          `prematureAccessCount`). `insert`, `insertSwitch` and `remove(below:)`
          are hot-plug and surprise removal. A hot-plug slot exposes the
          attention button, power controller, indicators, physical slot number
          and command-completion/link-active capabilities its features declare;
          insertion and removal latch presence and link changes, the link trains
          over `linkTrainingTicks`, and every write to a hot-plug slot's control
          register is a command, even one that leaves its value unchanged, that
          completes after `slotCommandTicks`. Control bits change when written;
          the power controller's output changes when the command finishes, so a
          card losing power stays reachable for the command's execution and one
          gaining power starts reset recovery and link training only then.
          `pressAttentionButton` is the test's finger;
          `injectSlotPowerFault` removes power, cold-resets the card and stays
          faulted until `clearSlotPowerFault`. A removed or unpowered card
          answers nothing, decodes nothing and can send nothing.
          `HostedPCIConfigurationAccess` has the members of tarwin-device's
          `PciEnumerationAccess`; `HostedPCIResetBus` in kernel-ports lets
          tarwin-device's `PciHotPlugSlot` run that real register behavior.
        - Power domains and reset lines of board devices (sections 19.2, 19.6
          and 26.3, `PlatformPower.swift`): a `HostedPowerController` is a
          register block the kernel maps, with a request, state, reset, flags,
          parent and rise-time register per domain (layout in decision AH-072).
          A domain is up once it is requested, the domain above it is up and its
          rise time has passed on the machine's counter; domains with
          `onAtBoot` are up when the kernel is entered. `gate(_:domain:)` puts a
          device's registers behind a domain: while the domain is down or its
          reset line is held, loads read all ones and stores are dropped
          (`unansweredAccessCount`), and `onStateLost` tells the device model
          when a power cycle (`.power`, also for requested domains below) or a
          reset (`.reset`) took what it held. A board states the controller in
          `HostedFirmwareDescription.powerController` and a device's domain in
          `HostedFirmwareDevice.powerDomain`: the device tree gets a
          `tessera,hosted-power-controller` node and `power-domains`/`resets`
          properties, the ACPI namespace an operation region and `_PS0`, `_PS3`,
          `_PSC` and `_RST` methods that drive the same registers (tables are
          refused when two devices would share a domain's methods).
        - PCI Express isolation (sections 10.9, 19.2 and 19.4 item 4,
          `PCIExpressIsolation.swift`): functions have extended configuration
          space. A port states the access control services it implements
          (`HostedPCIAccessControl`, all five by default, chosen with
          `addRootPort(accessControl:)` and `insertSwitch(accessControl:)`) and
          holds only the control bits it implements, off until the kernel writes
          them and off again after a reset; a function of a multi-function device
          can state the redirect controls, and an endpoint its address
          translation service, page request and process address space
          capabilities (`translationQueueDepth`, `pageRequestCapacity`,
          `processAddressSpaceBits`), whose enables a device model reads back
          (`translationServiceEnabled`, `pageRequestsEnabled`,
          `processAddressSpacesEnabled`). `HostedPCIFunction.request` is a memory
          request of the function's own, routed hop by hop as the hierarchy
          routes it: a sibling function or a card under another port of the same
          switch takes it directly (`.peer`, counted in `directPeerRequestCount`)
          unless the kernel enabled request redirect and upstream forwarding on
          the way, in which case it arrives at the root complex under its
          requester identifier (`.upstream`) for the test to take to the IOMMU
          unit; a port told to validate the source or block translated requests
          stops them (`.blocked`, `accessControlViolationCount`). A kernel that
          did not program access control therefore sees devices reach each other
          behind the IOMMU's back, as on hardware.
        - NVMe storage (sections 5.2 and 20.1, `NVMe.swift`): a PCI NVM Express
          1.4 controller, the boot device of a machine that is not a phone.
          `HostedNVMeController` is the register block behind BAR0 of the endpoint
          `functionDescription` describes (one MSI-X vector per completion queue,
          the wired pin behind interrupt pin A when the board gives it a line);
          `attach(to:)` tells it the function it sits behind. Its queues, identify
          data, command data and PRP lists move by DMA through the machine's IOMMU
          under the function's requester identity of the moment: what no domain
          maps ends in a data-transfer-error completion and the unit's recorded
          fault. The driver side is what hardware gives it: CAP, the enable and
          ready transitions, doorbells 4 bytes apart after offset 0x1000,
          completions with the lap's phase bit, the command identifier, the
          submission head and NVMe's status field, in submission order,
          `executionTicks` after the doorbell and never before the data has moved;
          machine time writes them even while no driver register access intervenes.
          Read, write (forced unit access is the same write), flush, write zeroes
          and dataset management deallocate run against sparse backing stores of
          4 KiB blocks — an unwritten or deallocated block reads as zeros and
          costs nothing — and the optional commands the controller does not
          implement answer invalid opcode or field. With MSI-X, interrupts are one
          message per empty-to-non-empty completion-queue edge at the queue's own
          vector, masked and held pending by the MSI-X table. Pin-based and MSI
          operation keep NVMe's internal per-vector interrupt-status bits instead:
          INTMS/INTMC mask them, a vector whose interrupt-enabled completion
          queues still hold unacknowledged entries sets its bit when unmasked,
          the pin is their level, and MSI messages go on rising, unmasking and
          partial-acknowledgement edges. Format NVM erases one namespace or all
          of them in the controller's one 4 KiB no-metadata format, including its
          user-data and cryptographic erase settings; other formats and
          protection-information settings are refused without touching the
          medium. The sparse medium is non-volatile once a write completes, so
          the controller reports no volatile write cache and flush has nothing
          cached to commit. `CC.EN` falling, an NVM subsystem reset write or a
          reset of the function clears every queue and keeps the medium; NVMe's
          one register exception is honored too, so the CC.EN reset preserves
          AQA, ASQ and ACQ while the other resets clear them. `mediumByte` and
          `mediumBlocks` are the manufacturer's view a test checks against.
        - Serial port (sections 4, 6 and 28.5, `SerialPort.swift`): a 16550A
          behind eight byte-wide registers, mapped with `mapDeviceMemory` like any
          device: the UART behind a debug image's early console and behind the
          kernel debugger's serial line. `HostedSerialPort` has the divisor
          latch, both FIFOs with the receive trigger levels, the line and modem
          status, loopback and the scratch register, and drives a wired line as a
          level for received data, the character timeout, an emptied transmitter
          and a receive overrun, in the order the part reports them. The test is
          the far end of the wire: `receive` sends the kernel bytes,
          `takeTransmitted` takes what the kernel sent. Made with a
          `wireCapacity` the far end paces the transmitter, so a driver that does
          not wait for the transmitter loses bytes (`droppedTransmitCount`) as it
          does on hardware.
        - Firmware framebuffer (sections 4.2 and 6.6, Appendix A.1,
          `FirmwareFramebuffer.swift`): the display a platform's firmware leaves
          in a linear mode, which a debug image's other early console and the
          boot splash draw into. `HostedResetDomain.installFramebuffer` gives the
          platform one in a `HostedFramebufferMode` (width, height, a stride that
          may exceed the width, red or blue in the low byte);
          `framebufferDescription` is the framebuffer fields of the boot
          information block, all zero on a headless platform. `mapFramebuffer`
          maps the aperture write-combining, so stores show at `mmioOrder`. The
          test is the viewer: `pixel(x:y:)` and `countPixels(in:otherThan:)` read
          what the display shows, never the padding. What is displayed outlives a
          soft reboot and is blanked by a reset, when the firmware sets the mode
          again; once a display driver takes the display (`takeDisplay`) the
          aperture is neither shown nor described until a reset.
        - Heterogeneous cores (section 5.1, `ProcessorUnits.swift`):
          `installProcessorUnits` says which lazy vector units offline CPUs have
          and how long their vectors are. A CPU reads only its own
          (`processorUnits`); `HostedProcessorUnits.common(with:)` is what every
          core has, and `offerExtendedUnits` is the control the kernel sets to it
          on each CPU. A unit a CPU does not offer is an undefined instruction
          there (`undefinedExtendedUnitUseCount`), and a thread that has used a
          unit or a vector length a CPU does not offer cannot be restored on it
          (`HostedFrameFault.unitUnavailable`).
        - Memory nodes (sections 5.2 and 32, `MemoryNodes.swift`):
          `installMemoryNodes` gives the machine up to 64 NUMA nodes, each with
          its CPUs and its ranges of physical memory, and the distance from every
          node to every other. `memoryNode(ofCPU:)`, `memoryNode(ofAddress:)` and
          `memoryNodeDistance` are what the hardware is; `touchMemory(at:)` is
          the calling CPU's access, charged the distance and counted per CPU as
          local or remote (`memoryAccessCounts`), so a test sees where placement
          put the memory a CPU uses. The firmware tree states the nodes with
          `numa-node-id` and `/distance-map`, the ACPI tables with SRAT and SLIT;
          a machine never given nodes is one node and states none.
        - Time hardware (section 17.1, `TimeHardware.swift`): the counter always
          counts `counterFrequency`; `advertisedCounterFrequency` is what firmware
          reports for it, which `installTimeHardware` can make wrong or absent.
          `readReferenceTimer` is one read of the second reference
          (`HostedReferenceTimer`: its own frequency, a width it wraps at, an
          oscillator error and the time a read takes), which a kernel
          cross-stamps with the counter to corroborate the report. `readCounter`
          is the counter as the calling CPU reads it, ahead of the machine's on a
          machine made with a `counterSkew`. `readRealTimeClock` and
          `setRealTimeClock` are the battery-backed real-time clock, in whole
          seconds: it belongs to the `HostedResetDomain`, so it counts through
          suspend, a soft reboot and warm and cold resets, and
          `HostedResetDomain.passTime(seconds:)` is time spent switched off.
        - Root of trust (section 5.2, `RootOfTrust.swift`): every
          `HostedResetDomain` has a TPM 2.0, `rootOfTrust`, a `HostedDeviceRegisters`
          device behind the locality-zero FIFO register window that
          `mapDeviceMemory` maps like any other device. It runs real commands:
          PCR extend and read (one SHA-256 bank, with each read digest in the
          wire's algorithm-plus-value `TPMT_HA` form), hash and event sequences,
          non-volatile ordinary and counter indexes (define, read public, read,
          write, increment, write-lock), the platform and owner authorizations and
          random bytes, read-lock and undefine, with password, HMAC, policy and
          trial sessions (three at a time). Sealed storage is an index read only
          under a policy: PolicyPCR binds it to the measured boot, PolicyOR to
          either of two (an update's old and new kernel), with PolicyCommandCode,
          PolicyAuthValue, PolicyPassword and PolicyNvWritten beside them. A
          session authorizes by a code over the command, the names of its handles
          and both nonces, and the answer is signed back. A warm or cold reset
          restarts it (PCRs cleared, sessions, locks and the platform
          authorization of the boot gone);
          a soft reboot does not; its non-volatile indexes outlive every machine
          on the domain. Its answers are checked against `swtpm` when the host has
          it. `HostedTPMWindow` (`RootOfTrustWindow.swift`) is the register
          window with the members of `TPMFIFORegisters` in tarwin-boot, over the
          bus or over a device mapping, so `TPMFIFO<HostedTPMWindow>` is the
          kernel's own transport and `TpmPort` on the hosted chip.
        - Secure element (sections 4.2, 5.2, 6.4 and 6.5, `SecureElement.swift`):
          `HostedResetDomain.installSecureElement` gives a platform the SoC
          secure element implementing DICE that is the root of trust where there
          is no TPM; a platform never given one has none. `HostedSecureElement` is
          a `HostedDeviceRegisters` device behind a mailbox (a message buffer, its
          length, a control and a status register), mapped like any other;
          `HostedSecureElementMailbox` is one machine's way to it. Its commands
          (`HostedSecureElementCommand`) derive the next compound device
          identifier from a measurement and close derivation for the boot, read
          the measurement chain, attest it to a nonce, derive keys bound to what
          was measured, read, raise and increment monotonic counters that never
          go back, seal bytes in a slot to one or two measurement chains (the
          kernel that runs and the one an update replaces it with), unseal, lock
          and erase a slot, and return entropy. The device secret and the
          identifier never leave the part. A warm or cold reset starts the
          identifier over from the device secret and the firmware's measurement
          and ends the locks; a soft reboot does neither; counters and sealed
          slots outlive every machine on the domain. A command takes the part's
          time on the machine's counter, longer for a non-volatile write: the
          part is busy until then, loses every register write made meanwhile
          (`ignoredWriteCount`) and changes nothing before it is done, so a
          command the machine resets under never happened
          (`interruptedCommandCount`). The test is the manufacturer, who knows
          the device secret (`verifies(attestation:nonce:firmware:inputs:)`), and
          the rest of the world: `updateFirmware`, `setHung`,
          `setStorageFailing`, `setEntropyFailing` and `setCommandTime`.
        - Firmware error store (section 28.4 rule 2, `FirmwareErrorStore.swift`):
          `HostedResetDomain.installErrorStore` gives the platform the persistent
          error store a panic record also goes to; a platform never given one has
          none. `HostedFirmwareErrorStore` is what ACPI firmware gives a kernel: a
          published Error Record Serialization Table (`table`), the registers its
          instructions name (a `HostedDeviceRegisters` device, mapped like any
          other) and the error log address range a record is exchanged through.
          A kernel runs the table's instructions and nothing else: write, read,
          clear and dummy write, the record count and the identifier of the next
          record, on firmware that moves on after a read or each time it is asked
          (`advancesOnQuery`). An operation takes the firmware time on the
          machine's counter: the store is busy until then, loses every register
          write made meanwhile (`ignoredWriteCount`), and a write the machine
          resets under is lost whole (`interruptedOperationCount`). Records
          outlive warm and cold resets and every machine on the domain. The test
          is the rest of the world: `deposit` is a record another system left,
          `setAvailable`, `setHung` and `setOperationTime` are hardware that does
          not answer and firmware that is late or never done.
          `HostedErrorStoreAccess` has the members of tarwin-trace's
          `ErstPlatform` for one machine.
        - The entropy instruction and fill (section 5.2, `HardwareEntropy.swift`):
          `hardwareRandomSeedWord(into:)` is one attempt on the calling CPU, in
          the shape of the hardware ports' seed-word primitives: it stores a word
          or fails and leaves the word alone, and never retries.
          `installEntropySource` says what the processors have: a conditioner of
          so many words that makes one every so many counter ticks and runs dry
          under a loop (`entropyUnderflowCount`), or none; `failEntropySource` is
          its health test taking it out for the rest of the boot. A machine never
          told has a source that does not run dry. `HostedMachineEntropy` adapts
          the instruction to the same bounded word-source shape as the hardware
          ports, and `hostedFillEntropyWords` fills an inline array under a draw
          bound: busy attempts are retried within the bound, a starved or failed
          fill is zeroed whole, and `HostedEntropyHealth` fails a source for good
          when one word repeats the word before it.
        - Tarwin as a guest (section 23.7, `GuestPlatform.swift`):
          `installHypervisor` makes the machine a guest with a signature and the
          facilities it offers; without it the machine is bare metal and every
          paravirtual call reports absence. The hypervisor's side takes a CPU
          away and gives it back (`hypervisorPreempt`, `hypervisorSchedule`) and
          pauses the whole machine (`pauseGuest`, `resumeGuest`); a held CPU
          stops at its next delivery point and runs no kernel code. The guest's
          side is the steal record each CPU enables (`enableStealTime`,
          `stolenTicks`, `stolenTicks(cpu:)`, `isPreempted(cpu:)`), the paravirtual clock
          (`readParavirtualClock`, `acknowledgeGuestPause`), and the hints
          (`kick(cpu:)`, `waitForKick`, `yieldToHypervisor(toward:)`). Time is
          stolen only from a CPU that had work; a pause steals nothing and the
          paravirtual clock and the watchdog stand still over it.
        - Firmware tables (sections 5.2, 6.6 and 19.1, `FirmwareTree.swift`):
          `firmwareTree` writes the machine as a flattened device tree: its CPUs,
          the idle tables, clusters, operating points and thermal zones installed
          on it, the counter firmware advertises, and the board a
          `HostedFirmwareDescription` states (memory, reserved ranges, devices
          with their registers and lines, the console, an entropy seed). A test
          hands the bytes to the kernel's device-tree readers and then runs on
          the machine they describe. A board that cannot be stated exactly has no
          tree; writing changes nothing on the machine.
        - ACPI tables (sections 5.2 and 6.6, `FirmwareACPI.swift`): `acpiTables`
          writes the same machine and board as the tables of a UEFI system, for
          the address a test keeps them at: the root pointer, the XSDT, the FADT
          and a DSDT, the MADT (a processor per CPU, the boot CPU first), the
          GTDT, the PPTT (clusters, cores and hardware threads), the console's
          SPCR and, for the `HostedACPIConfigurationSpace`s given, the MCFG. The
          namespace holds a processor device per CPU with its idle states
          (`_LPI`) and a device per board device with its registers, interrupt
          and compatible names. A test hands `HostedACPITables` to the kernel's
          ACPI readers; `acpiInterrupt(ofLine:)`, `acpiTimerInterrupt` and
          `acpiPerformanceInterrupt` are the interrupt numbers the tables use.
          The tables lie whole in memory the board reserves; a board the tables
          cannot state exactly has none. Operating points and thermal zones are
          stated by the tree only.
        - The event timer (section 17.1, `EventTimer.swift`): `HostedEventTimer`
          is the second reference as a UEFI machine has it, a high precision event
          timer's register block with its own oscillator. `acpiTables` given a
          `HostedACPIEventTimer` names the block in an HPET table, and
          `HostedPlatformTimerBus` is what a boot calibration reads it through:
          the counter as the calling CPU reads it and the block's registers by
          their physical addresses (the machine has no I/O ports).
          `HostedACPITables.byte(at:)` is the memory the tables are read from. The
          block states its period and width, firmware may leave the main counter
          halted, a read takes the time the hardware states, and a 64-bit count
          read in halves tears when the low half wraps between them. Its
          comparators hold what they are written and offer no interrupt route.
        - UEFI runtime services (sections 4.2, 5.2 and 6.6, `RuntimeServices.swift`):
          `HostedResetDomain.installRuntimeServices` gives a platform the firmware
          a kernel reaches through the UEFI system table; a platform without it
          (a SoC boot chain) has none. `HostedRuntimeServicesAccess` is a CPU's
          way in: variables (read, write, append, delete, name the next, query
          the stores), the clock as a calendar time and its wake-up time (the
          machine's real-time clock and wake alarm), the virtual address map and
          pointer conversion, reset, and capsules. After `exitBootServices` only
          runtime-access variables are seen and only non-volatile ones written;
          volatile variables, variable locks and the address map end at a reset
          and outlive a soft reboot. The firmware is not reentrant (a second call
          while one runs is a device error, and counted) apart from a reset, a
          non-volatile write takes firmware time on the calling CPU, and a store
          can be made to fail. A capsule kept for a reset is processed by that
          kind of reset and its result left in the capsule report variables.
          Variable operations cost the same however many variables are held.
        - `HostedProcessorFeatures` and `hostedFillEntropy` (section 5): what the
          host can guarantee; host code itself runs without tag checks and without
          a shadow stack, so both are reported as not offered.

        Higher layers' boundaries (`SchedulerMachine`, `SchedulerCounterSource`,
        `UserCopyPrimitive`, `TPMFIFORegisters`, `ErstPlatform`, `PlatformWatchdog`,
        `PlatformTimerBus`, `FirmwareTableMemory`,
        `PerformanceRequestPort`, `IdleEntryPort` (over the port's own entry and stay
        enums, which the conformance converts), the hardware members of `PanicPlatform`,
        `SuspendPlatform` and `SoftRebootPlatform`) are matched member for member without importing them,
        so the conformance is an empty extension in the higher package
        (`CounterHardware` takes a wrapper that converts its selection and its
        sample, which are tarwin-trace's own types). Choices
        the specification leaves open are rows `AH-001` onward in
        `../docs/decisions.md`.

        Tests and benchmarks: `swift test --filter TarwinArchHostedMachineTests`
        (`HostedMachineBenchmarks` prints the cost of each operation at a small
        and a large size).
        """#)

        DocText("Kernel packages' ports (`kernel-ports`)").docHeading(1).tocID("kernel-packages-ports-kernel-ports")

        DocMarkdown(#"""
        `TarwinArchHostedMachine` depends on kcore alone, so its firmware models
        have the members of other kernel packages' port protocols without
        conforming to them. The nested package `kernel-ports` holds those
        conformances, one target per kernel package, so that package's own code
        runs against the hosted model (decision AH-074):

        - `TarwinArchHostedTrace`: `HostedErrorStoreAccess` as tarwin-trace's
          `ErstPlatform`, and `HostedPanicStores`, which captures a panic into the
          reset domain's reserved region and the firmware error store and collects
          it at the next boot (section 28.4 rule 2). Collection from reserved RAM
          uses tarwin-trace's strict panic-record evidence validation, including the
          kernel-log tail's terminal panic record, rather than treating reserved bytes
          as an opaque byte count.
        - `TarwinArchHostedDebug`: the hosted UART as tarwin-trace's polled
          debug-image serial registers, and the hosted NVMe controller, IOMMU and
          coherent window as the debug image's polled storage boundary (sections
          28.4 and 28.5). The serial adapter adds no shadow FIFO; the storage
          adapter routes opaque controller addresses through real MMIO and passes
          the dense DMA window to the production `PolledNvme` writer as its exact
          CPU/bus work-area pair. Manual-counter stalls advance machine time, so
          reset, admin-queue setup, writes and flushes complete through the
          controller's own command engine, while teardown blocks the requester
          before translation invalidation and memory release.
        - `TarwinArchHostedHV`: the hosted stage-two translation, invalidation,
          guest-execution, cancellation and interrupt-injection edges as tarwin-hv's
          production create admission, extent lifetime, creator-thread idle/run state,
          fixed exit ABI and aarch64 list-register injection algorithm (sections
          23.1 through 23.3). Its nested outer adapters compose real trap-and-redirect
          execution with tarwin-hv's production inner engine (section 23.6 item 1),
          sharing the outer guest's memory, stage-two dirty evidence, machine counter,
          cancellation and direct-injection edges rather than shadowing them.
          Validation executes real guest instruction bytes through the machine's
          translation cache rather than simulating exits.
        - `TarwinArchHostedTime`: `HostedACPITables` as tarwin-time's
          `FirmwareTableMemory`, `HostedPlatformTimerBus` as its `PlatformTimerBus`,
          and `HostedMachine.calibrateBootCounter(tables:bus:policy:)`, the boot
          calibration over the references firmware's tables name (section 17.1).
          The same port presents the hosted hypervisor to tarwin-time's production
          section 23.7 guest implementation: bounded x64 CPUID, SMCCC and SBI
          detection evidence, pause-aware fixed-point clock conversion, lane-bound
          steal evidence, spin policy and exact kick/yield hypercall actuation.
        - `TarwinArchHostedSecurity`: `HostedProtectionKey` as tarwin-security's
          `ProtectionKeyHardware`, `HostedKeyedProtectedData`, the kernel's
          `KernelProtectedData` over pages mapped once under a protection key
          (section 25.2), and `HostedAliasProtectedData`, the same production
          protected-data object over the primary read-only-pages/per-CPU-alias form
          of section 25.2.1. A store outside the keyed gated writer is a
          protection-key fault that changes nothing; the alias form has no writable
          representation at all outside the calling CPU's one open page alias.
        - `TarwinArchHostedSyscall`: `HostedUserCopy` as tarwin-syscall's
          fault-recoverable `UserCopyPrimitive` (section 10.3), including the bulk
          copies the system-call provider adapter uses. `dispatchHostedSystemCall`
          is the hosted machine's trap-body translation into the production
          dispatcher (sections 10.1 and 10.2), with `HostedSystemCallScratch` as
          fixed per-CPU argument storage; validation enters through
          `HostedMachine.executeSystemCall` rather than driving the dispatcher as a
          standalone model.
        - `TarwinArchHostedBoot`: `HostedTPMWindow` as tarwin-boot's
          `TPMFIFORegisters`, so `TPMFIFO<HostedTPMWindow>` runs measured-boot and
          update transports against the hosted TPM, and `HostedSecureElementMailbox`
          as its `SecureElementRegisters`, so `SecureElementMailbox<HostedSecureElementMailbox>`
          runs DICE derivation, monotonic counters and sealed storage against the
          hosted secure element (section 5.2). `HostedSerialPort` is tarwin-boot's
          `UART16550Registers`, so the production early-console driver starts,
          writes logical text and binary bytes and paces output against the hosted
          UART's real FIFO and wire state (sections 4, 6 and 28.5).
          `TPMProtectedSlotByteStore` adapts the pinned protected-slot object of
          decisions BO-012 and BO-054 to tarwin-boot's `ProtectedSlotByteStore`;
          hosted validation composes it with tarboot's production pinned public-area
          Names so slot arming, selection, try accounting and confirmation run
          through real TPM FIFO commands. The same validation runs tarwin-boot's
          production security-floor reader, bounded increment sequence and
          boot-lifetime write lock (decision BO-004) against the pinned counter on
          the hosted TPM.
          `HostedACPIPhysicalSource` and `HostedCPUStartupPort` run tarwin-boot's
          production ACPI processor discovery, PSCI CPU_ON transaction validation
          and security-first secondary startup drive over the machine's real GICC
          tables and start firmware (sections 6.6 and 6.7).
          `admitHostedFramebufferConsole` admits the exact firmware
          aperture through production early-boot composition and creates the single
          direct writer whose stores are the displayed framebuffer memory (sections
          4, 6 and 28.5). `publishHostedUEFITables` writes the checksummed UEFI system and
          runtime services tables firmware publishes, so production
          `admitUEFIRuntimeServices` validates real bytes, and
          `HostedRuntimeServiceInvoker` is the caller's `invoke` calling-convention
          transition: the interface's structures marshalled in the caller's memory
          in either direction, every answer the hosted firmware model's own, so the
          production serialized caller runs variables, the clock, the wake alarm,
          the non-volatile monotonic count, reset and capsules against it (sections
          4.2, 5.2 and 6.6).
        - `TarwinArchHostedNVMe`: the hosted NVM Express controller, IOMMU and
          machine clock as the production NVMe driver's `NVMeAccess` transport
          (sections 5.2, 19.4 and 20.1). One coherent DMA window is IOMMU-mapped in
          fixed pages, queue layouts use the production multi-queue policy, manual
          machine time proves completion timing, stray DMA is refused rather than
          redirected, and teardown quarantines device memory in the driver-owned
          order before unmapping registers.
        - `TarwinArchHostedPower`: the hosted idle firmware as tarwin-power's
          `IdleEntryPort`, so production admission, withdrawal, architectural
          fallback and residency bookkeeping run against real firmware answers
          (sections 12.7 and 26.1).
        - `TarwinArchHostedPanic`: `HostedWatchdog` as tarwin-panic's
          `PlatformWatchdog` and `HostedPanicPlatform` as its `PanicPlatform`
          composition edge (section 30). Maskable and forced stops are real hosted
          interrupt deliveries, watchdog expiry resets the machine on the machine
          counter whether or not a CPU continues running, warm reset preserves the
          reset domain's panic-record region, and capture/log/record/dump behavior
          remains in kernel-owned hooks.
        - `TarwinArchHostedSched`: `HostedSchedulerMachine` as tarwin-sched's
          `SchedulerMachine` and `HostedCounterSource` as its `SchedulerCounterSource`
          (sections 11.3, 12.10 and 17.1), so the scheduler's own heart runs over the
          machine in hosted tests. A switch moves a lazy unit's state inside
          `save(thread:)` and `restore(thread:)`; the split-out extended-vector calls
          do their real work at the kernel floating-point bracket, where
          `saveExtendedUnits` clears the user's units from the live registers and
          `restoreExtendedUnits` makes them exact again, and the first-use trap's
          `enableExtendedVector` confirms the enablement the machine modelled when
          the trap was taken, and permanent removal reaches the machine's
          `releaseExtendedVectors`, so a hosted test proves the heart releases a
          removed thread's lazy-unit resources exactly once and never on migration.
          `HostedSchedulerFrequencyHardware` is the heart's
          `SchedulerFrequencyHardware` over the machine's cluster frequency model —
          an accepted point's effective time is the machine's exact answer and a
          refusal to a cluster the machine does not have is the hardware's no — and
          `HostedInterruptMask` is the preemption measurement's
          `PreemptionMaskSource`, the CPU's complete prior mask state travelling as
          the token (section 12.9).
        - `TarwinArchHostedMM`: `HostedUserInvalidator` as tarwin-mm's
          `TranslationInvalidator` (sections 13.1 and 18.3). Exact page-aligned
          ranges use the hosted translation unit's range invalidation; malformed,
          wrapping or user-boundary-crossing ranges widen once to the whole
          address-space identifier, never to a smaller operation. On a machine
          without broadcast invalidation the port completes through the machine's
          waited remote-call interrupt instead of pretending that a local flush
          reached other CPUs. `HostedTranslationFormat` gives tarwin-mm's production
          radix `UserPageTable` the host-page profile's four-level 47-bit geometry
          in an explicit hosted encoding, and `HostedUserTableMemory` composes the
          production `DirectMapTableMemory` with a reachability mirror that turns
          those radix writes into hosted table mappings. Child-table contents are
          invisible until linked, subtree withdrawal and teardown remove what they
          cover. A complete contiguous uniform hinted group becomes one hosted large
          translation, and hosted CPU access marks flow back through table loads for
          the production aging scan, so publication, protection, promotion, split,
          removal, access aging and cache evidence all come from the same production
          table object. `HostedSharedVirtualAddressing` is the section 13.12
          composition edge between tarwin-mm's fixed shared-addressing table and the
          hosted IOMMU: process registration, two-sided atomic bind publication and
          rollback, epoch-authenticated PRI conversion, invalid answers for requests
          retired across unbind, whole-PASID invalidation before teardown, exact
          range invalidation of unit and device caches for memory revocation, and
          fixed-capacity indexed bind/unbind cost.
        - `TarwinArchHostedDevice`: `HostedPCIConfigurationAccess` as tarwin-device's
          `PciEnumerationAccess`, `HostedPCIEnumeration`, which runs tarwin-device's
          own ECAM walk, function probe and isolation-group input over the hosted PCI
          Express hierarchy (section 19.1), and `HostedPCIResetBus`,
          `HostedPCIMsiConfig` and `HostedPCIMsiXTable`, which run its reset, MSI and
          MSI-X programming sequencers against the same hierarchy (sections 18.2 and
          19.6). `HostedPCIDeviceControl` combines one function's PCI power register,
          power-controlled slot and reset sequence in the single power-plus-reset
          hardware handle the device kernel names. A slot-power transition is not
          reported complete when the control-register store has only queued the slot
          command: power-off completes when the actuated function is unreachable and
          power-on after the cold-reset recovery the machine started when power truly
          returned. `HostedPlatformDeviceControl` runs
          the same controllers against a hosted power domain for a platform device
          with no bus power substate of its own (section 19.6).
          `HostedDeviceFirmware` is tarwin-device's mediated-firmware hardware edge
          (section 19.2): stable trusted-enumeration service tables, one exact live
          lease epoch, scalar input validation and malformed-answer failure before an
          ACPI/SCMI operation's outcome reaches the kernel.

        Build and test it from `kernel-ports/` with the same capped commands, for
        example `nice -n 10 swift test -j 2 --filter PanicStoresTests`.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
