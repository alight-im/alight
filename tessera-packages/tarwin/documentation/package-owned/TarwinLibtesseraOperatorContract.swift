import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/libtessera/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "LibTessera on Tarwin", path: "tarwin/libtessera/operator-contract")
enum TarwinLibtesseraOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The user-facing API surface of the Tarwin kernel (Tarwin.md section 31):
        every call of LibTessera's 134-call index as a typed Swift method, the
        records those calls exchange, and the parts of LibTessera that run without
        entering the kernel.

        Module `LibTesseraNative`. It is Embedded Swift with allocation forbidden:
        no heap, no existentials, typed throws (`TesseraError`). Records the kernel
        fills or reads live in the caller's stack frame. `Tests/check-embedded.sh`
        holds the library to that profile on the three kernel targets.
        """#)

        DocText("Shape").docHeading(1).tocID("shape")

        DocMarkdown(#"""
        `LibTessera<Gate>` owns the gate that traps (`NativeGate` from
        `libtessera/app/Backend/Tarwin`). Each method marshals its arguments in the
        kernel's word order (section 10.2; more than the register count goes through
        the A.3 argument block), enters once, and decodes the result.

        | File | Domain (section 31 row) |
        | --- | --- |
        | `Types.swift` | Handle, Rights, Signals, object types, errors, Buffer, wire helpers |
        | `Kernel.swift` | `LibTessera<Gate>`, register and argument-block calls |
        | `Objects.swift` | Handles, `Object.*`, Event, EventPair |
        | `Ports.swift`, `PortRings.swift` | Ports and completions; waiting through the mapped rings |
        | `Submissions.swift` | Writing operations to a port's submission ring (section 10.5): waits, timers, channel operations, the complete namespace and file operation banks, endpoint operations (LT-036), device and stream operations with caller-pinned wire storage, process launch with its canonical startup record, grants/picker/authorization/settings with their token and wide-call tails, wake locks and scheduled wakes, and every other asynchronous call by its number |
        | `Memory.swift` | Memory objects, mappings and the strict fixed `MemoryInfo` object record |
        | `Threads.swift` | Threads, wait-on-address, the owner lock (priority inheritance, exact 31-bit owner identities and wake chaining) |
        | `ThreadCreation.swift` | Thread creation composed here (section 11.3): guarded stack, static TLS layout, control block, reclaiming exited threads; the trace-aware spawn also creates and initializes each thread's separate ring Memory object and returns its service association |
        | `Time.swift` | Clocks, the time page (`Time.read` of its three clocks never enters the kernel, LT-049), timers |
        | `ClockService.swift` | The time service's train-private `Clock.step`, `Clock.slew` and `Clock.leap` (sections 9.4 and 17.1, LT-041): UTC set, corrected and smeared through the `Clock` resource |
        | `Counter.swift`, `Sources/LibTesseraCounter` | The machine's counter under the time page (section 17.1, LT-032): one ordered instruction in assembly, per instruction set |
        | `WireFormat.swift`, `Channels.swift` | Channel wire format v1, channel calls in both forms (completion on a port, or blocking with the direct switch of section 16.4), the request-reply transport, serving synchronous calls (`serviceReceive`, `serviceReply`, and `serviceReplyAndReceive`, the reply that waits for the next call in the same kernel entry, LT-043) |
        | `Processes.swift`, `Startup.swift`, `RuntimeStartup.swift` | Processes, jobs, the startup message and its readback from the bootstrap channel, the allocation-free `runtimeStartup` composition and strict direct `StartupTable`, `processArguments` and entitlement-set readback through startup or replacement Memory objects, `launchInfoCreate` and typed-URL `launchInfoCreateURL`, the strict zero-copy `LaunchInfo` reader, and strict entitlement pages (LT-063 through LT-066, LT-068) |
        | `Launcher.swift` | The Launcher's train-private `Process.create` and `Process.start` (section 11.2, LT-029), and its `Launch.next`/`Launch.complete` service calls with the strict zero-copy `LaunchRequest` view (section 11.3, LT-058) |
        | `SystemChannel.swift` | The `tessera.system` protocol: service discovery, event attachment, lifecycle acknowledgement and events, with strict UTF-8 String fields (LT-067); canonical producers for every defined event, strict byte-and-handle event validation, the ownership-safe `systemReadEvent` composition, fixed PowerInfo and RealtimeDetails records and raw network summaries |
        | `Namespace.swift`, `Files.swift` | Nodes, watches, files, typed Node/File object-info records and caller-owned canonical wire storage for namespace ring records; the positional data calls have their contract names `fileReadAt` and `fileWriteAt` (LT-059) |
        | `Grants.swift` | Grants, picker, authorization, settings; exact picker text/right shape validation, `GrantRecord` and its strict borrowing vector walk (LT-062) |
        | `Network.swift` | Endpoints, the strict fixed `EndpointInfo` object record and a datagram's transmit time (section 21.5, LT-024) |
        | `Streams.swift` | Devices and streams; `SensorKind`, typed canonical packed stream-format views, the variable `DeviceInfo` record and its strict borrowing vector walk (LT-061), and caller-owned canonical wire storage for stream ring records |
        | `Hypervisor.swift` | The hypervisor domain (sections 23.3 and 33 rule 5): virtual machines, guest memory, dirty log, interrupts, virtual CPUs, register sets, typed exits (LT-025 to LT-028) |
        | `StreamDevice.swift` | The device end of a stream (LT-033): the five train-private calls the Devices service or a driver's runtime makes to create a stream, take its events, return slots, report a gap and answer a reconfiguration; strict fixed `StreamInfo` object records; the slot and packet of a stream completion |
        | `DeviceKit.swift` | The kernel side of DeviceKit (sections 19 and 22, LT-030): the train-private device calls for slots, register ranges, DMA buffers, interrupt completion, fences and the DeviceRoot registry; fixed DeviceRoot node and event records range-check every scalar before narrowing it while reserved filler remains ignored for version-1 compatibility |
        | `Power.swift` | Power record, the power page (`Power.read` from it never enters the kernel, LT-048), wake locks and their fixed typed `Object.info` records |
        | `PowerService.swift` | The power service's nineteen train-private calls (sections 9.4 and 26): wake-lock inspection, thermal zones, polling-CPU policy, frequency ceilings, wake sources, process-energy accounts, machine shutdown and sleep, and PowerInfo baseline publication, through the `Power` resource |
        | `WorkIntervals.swift` | The five train-private work-interval calls (section 12.4): create, join, leave, begin and complete, by which the owner of a periodic production group tells the scheduler which threads work to one deadline |
        | `Random.swift` | `Random.fill` as `ThreadRandom.randomFill` (LT-060): per-thread generators with reseed on a generation change |
        | `GenerationPage.swift` | The generation page those generators are checked against before each draw (section 10.4, TW-042, LT-031) |
        | `Performance.swift` | Performance sessions (section 28.3, LT-034): create for a thread or process of the caller or, with the `Debug` resource, the whole machine; paired creation returns the sampling session and its ring Memory handle in the kernel's first/second result order (OB-140); start with a `CounterSelection`, read, stop; `PerformanceSample`, the sample record read in place; and `PerformanceSampleRingReader`, the no-trap consuming end of a sampling session's canonical `TPSR` byte ring (OB-136) |
        | `Probes.swift` | `Probe.attach` (section 27.4, LT-035, LT-042) for the services holding the `Probe` resource: the image with its detached signature, and one Memory object per declared map; and `ProbeRingReader`, the no-trap reading end of a probe's ring map, over that Memory object |
        | `TraceRing.swift` | A thread's trace ring (section 28.2, LT-037): `ThreadTraceRing` initializes the ring's canonical shared-memory region (`UserTraceRingLayout`, the `TUTR` version-1 form the trace service validates) and writes the six `Trace` operations as records into it with no kernel entry, counting events it cannot record in the shared header's dropped count where the service reads it; `TraceEnableMap` is the shared bitmap that says whether a category is recorded, `TraceCategory` a category with its bit |
        | `Diagnostics.swift`, `Exceptions.swift`, `CrashReports.swift`, `SystemInfoPage.swift` | Log, trace, crash reporter, debug, the train-private exception-lane control calls and strict borrowing `ExceptionReport` and `CrashReport` decoders (EX-223, EX-226), including the exact-width aarch64, x64 and rv64 register snapshot layouts of LibTessera section 20.2, `System.info` (its device record is `DeviceInfoTopic`, LT-061); the shared read-only page `System.info` is read from with no kernel entry (LT-047) |
        | `KernelLogText.swift` | `Log.kernelText` as the logger service's bounded no-trap composition over the canonical kernel log ring: newest complete lines in dmesg form, exact byte suffixes, malformed-ring refusal and no consumer-tail movement |
        | `Attestation.swift` | Canonical `TAS1` attestation evidence and the application-facing `tessera.security` request protocol (section 25.6): `attestationRequest` sends a bounded fresh challenge over the service channel and returns a strict borrowing statement view of exactly the reply's envelope, with exact allocation-free transcript reconstruction, the borrowing binary-search measurement catalog and the allocation-free policy/transcript validation boundary |

        A second library product, `LibTesseraServiceTransport`, joins that core to
        the production transport-independent service machinery without putting the
        kernel's boot-service composition in every user program:
        `Sources/LibTesseraServiceTransport` implements
        `TarwinIPCServices.ServiceLoopChannel` over `Service.receive` and the fused
        waiting `Service.reply`, and `ServiceEventChannel` over one direct
        `Channel.write`. Both adapters convert between the service machinery's raw
        handle words and typed LibTessera handles in fixed 64-handle scratch, so a
        request, reply or event never allocates. Services that do not use the
        production loop or event writer can link `LibTesseraNative` alone.
        | `KernelLogText.swift` | `Log.kernelText` as the logger service's bounded no-trap composition over the canonical kernel log ring: newest complete lines in dmesg form, exact byte suffixes, malformed-ring refusal and no consumer-tail movement |

        Module `LibTesseraServiceTransport` is the fixed-storage user-space edge of
        the production service machinery. It adapts typed channel operations to
        `TarwinIPCServices` without reimplementing their wire rules: the server's
        receive and fused reply/receive, the blocking service client's transactioned
        `Channel.call`, undispatched-handle cleanup, one-way event publication and
        receipt on a dedicated event endpoint. It is a separate product so programs
        that do not implement or call synchronous services do not link that service
        composition.
        """#)

        DocText("Tests").docHeading(1).tocID("tests")

        DocMarkdown(#"""
        `Tests/LibTesseraNativeTests` runs the surface against the kernel's own
        entry dispatcher (`TarwinSyscall.dispatchCall`) and call providers
        (`TarwinKernelCalls`, `TarwinObjectCalls`, `TarwinIPCObservers`) on all three instruction sets, so each call's words
        are decoded by kernel code; the remaining tests cover the no-trap paths.
        `ObjectKernelTests` goes further for handles, events, `Object.info`, `Object.wait` and
        wait-on-address: the handle table, event pool and wait tables are the
        kernel's (`TarwinCallKernel`), with host threads standing in for the
        scheduler, so a contended `OwnerLock` really sleeps and is really woken.
        `PresenceKernelTests` drives the grant calls through `PresenceCalls`, including local reserved-right/text/save-name and exact authorization transport-bound refusals that never enter the kernel.
        `ChannelKernelTests` sends wire-format messages and handles through the
        kernel's channel pair and its write, read and peek handlers
        (`TarwinChannelCalls`), and reads the kernel-built startup message from a
        bootstrap channel. `ServiceTransportTests` runs the production
        `LibTesseraServiceTransport` adapters through the kernel's service-call
        context and scheduler-backed direct switch: two handle-carrying echo calls
        prove the fused reply-and-receive edge and its final fallback receive, and a
        published service event is read back from the kernel channel and decoded by
        the production event parser. `MemoryKernelTests` creates, reads, writes, slices,
        resizes, locks, maps, protects, queries, reserves and unmaps memory through
        the memory manager's object space, address space and call handlers
        (`TarwinMM`). File handles go through the same public `memoryMap` entry:
        the test's stable pager backing proves shared and private file mappings,
        exact query identity and offset, rounded file occupancy, and the different
        write-authority rules of shared and copy-on-write views. The file then
        composes `processArguments` and the entitlement-set
        reader over the generic `Object.info` memory size and `Memory.read`.
        `RuntimeStartupTests` proves the whole startup composition over a scripted
        bootstrap channel: direct table lookup, duplicate-tag and zero-handle
        refusal, future-tag visibility, copying and decoding the launch and
        entitlement Memory objects, and rejection of Presence authority in a child.
        `NetworkKernelTests` creates, binds, listens, connects, accepts
        and sets options on endpoints through the kernel's endpoint calls and its
        network worker on a loopback interface (`TarwinNet`), and transfers a
        stream, a datagram with its source address, a timed datagram and a batch.
        It also writes each endpoint operation to a port's submission ring and has
        the kernel's ring reader, interpreter and carrier for endpoint operations
        (`TarwinNet.EndpointRingCalls`) run them: accept, connect, send and receive
        on a stream, `sendTo` and `receiveFrom`, a batch each way, and a refusal
        that arrives as the operation's completion, with no gate entry for any of
        them. The test holds the ring port's queue and drains it, since no kernel
        composition links the carrier into a port (LT-036).
        `HypervisorKernelTests` drives the eleven hypervisor calls through the
        kernel's providers for them (`TarwinHVCalls`) over its handle table, exit
        wire, register banks, exit completion and idle-aware run (`TarwinHV`); the
        guest and stage-two hardware are a script of exits and a set of dirty pages
        (`HypervisorKernel.swift`).
        `PerformanceSessionKernelTests` runs the four session calls through the
        kernel's own provider for them (`PerformanceSessionCalls` over
        `KernelCounterContext` and `KernelCounterSpace`,
        `tarwin-trace/counters/session-kernel`; LT-040) with its handle calls, object
        space, task space and sealed resource directory (`SessionKernel.swift`): a
        process's and a thread's counts, a stop that collects two CPUs, the Debug
        resource for the whole machine, paired sampling creation whose ring backing is
        made by the test memory composition and initialized by the counter space, ring
        handles that outlive counting and repeated pair reclamation, the right each
        call needs, a session refused in a process it was sent to, the
        counter freed by the last close, and a full session pool. Each CPU's counter unit advances when a test says so, and the
        test is the context switch and the timer tick.
        `ProbeKernelTests` runs `Probe.attach` into the kernel's own provider for
        the call (`TarwinProbeKernel`, LT-042): its Probe objects, hook points,
        image parser, manifest matching and map binding, over the kernel's handle
        table and resource directory. A probe attaches with the Memory objects it
        names as maps, the records a hit emits are read back through
        `ProbeRingReader` over the same Memory object, a store to an array map
        shows in its memory, and the probe stays attached until its last handle is
        closed. Every refusal the kernel defines is reached through the library.
        What stands in for a machine is in `ProbeKernel.swift`: the memory behind a
        Memory object, the sealing of image text, and a device-key check that
        accepts the images a test signed. `PerformanceSample` is compared
        with the kernel's sample writer and parser, and `ProbeRingReader` with the
        kernel's ring map and its own consumer.
        `PerformanceSampleRingTests` drains the trace package's kernel-side
        performance-sample producer through `PerformanceSampleRingReader`: canonical
        header and geometry parity, record-for-record parity with the kernel service
        drain, tightly packed records across the circular boundary, exact validation
        of damaged shared bytes, full-ring loss and recovery, backpressure that
        retries identical evidence, a replacement owner resuming at the released tail,
        and thousands of records over wrapped history at the largest capacity.
        `TraceRingTests` writes each trace operation through `ThreadTraceRing` and
        reads the record with the trace package's parser (`parseUserTraceRecord`),
        compares it byte for byte with its encoder, refuses the events its shape
        rule refuses and the rings its producer would not make, fills and drains a
        ring over many laps and from a second thread, and shows a disabled category
        read neither the clock nor the ring. The initialized region is read through
        the trace package's own service end (`UserTraceRingView`): the canonical
        header bytes, the capacity it validates, the head and tail it publishes and
        the shared dropped count it reads are the same words LibTessera writes.
        `ThreadAndServiceTests` proves the spawning composition: the ring is a
        separate Memory mapping, its header is initialized before the thread starts,
        the control block's reserved words stay zero while its runtime record carries
        the thread's discovery addresses, and the returned association pairs the
        thread's immutable kernel object identifier with the ring Memory handle. The
        trace-ring tests also prove that attaching to that initialized region keeps
        the shared publication position rather than reinitializing it.
        `DeviceKernelTests` drives the fifteen device calls through the kernel's
        providers for them (`TarwinDevice`, `TarwinGPU.FenceCalls`). Register ranges
        are listed and mapped over the kernel's job tree, handle table and hardware
        registry; configuration access, power, reset and interrupt completion run
        over its handle table, write filter and power and reset controllers. For
        interrupt inventory, vector allocation, the IOMMU domain, doorbell grants,
        DMA buffers and firmware calls the provider decodes the words and the test
        answers its locked query, whose type is opaque outside `TarwinDevice`.
        `StreamKernelTests` runs both ends of a stream through the kernel's Stream
        objects and its providers for the client's and the device end's calls
        (`TarwinStreamKernel`): a slot's way from the client to the device and
        back, an output packet, each end's authority and each slot's owner, a
        reported gap and `overrun`, a restarted driver's slots, a refused and an
        accepted reconfiguration, the ring `Stream.create` accepts, and what each
        end learns when the other closes. The test answers for the Memory owner
        (whether a buffer is long enough for a slot) and holds the completion
        port's queue, since no kernel composition links the stream space.
        `DeviceInfoWireTests` decodes the variable `Vector<DeviceInfo>` of
        `Device.list` against an independent section 10.3 encoder: every field, an
        empty vector, truncation at every byte, malformed enumerants and UTF-8,
        lying counts, trailing bytes and a sensor subtype a newer train could add.

        The Namespace row is run against the kernel's own Node, File and Watch
        objects in a package of its own, `namespace-tests/`
        (`nice -n 10 swift test -j 2 --filter LibTesseraNamespaceTests` from that
        folder): `NamespaceKernelTests` formats a TRFS volume in host memory, mounts
        it in the kernel's file space (`TRFSKernel`) and sends every namespace and
        file method through the dispatcher on all three ISAs. It covers creating,
        finding and describing nodes, rights that a lookup never widens, scatter and
        gather reads and writes, appends, bytes moved to and from a Memory object,
        paged listings, watches (their events, the rename pair, the overrun reported
        once), a lock that waits for an unlock or is cancelled by a close, sync,
        resize, allocate, clone, delete, a refused attribute change, shared
        containers, display paths, and that closed handles give their objects back.
        It is a separate package because the kernel's file objects live in a folder
        named `kernel`, as the IPC kernel package the other tests use does, and one
        SwiftPM graph holds one package per folder name (LT-038).
        `PortKernelTests` creates plain and ring-backed ports in the kernel's port
        pool (`TarwinIPCKernel`), posts to them, waits and sleeps on them, and
        submits operations through the rings in a Memory object: completions of
        what a thread submitted and of what another posted are read from the ring
        without a kernel entry. The test owns the Memory object's pages and the one
        asynchronous call it submits, since no kernel composition carries the
        operation owners yet; timers written to a ring are armed by the kernel's
        `KernelRingTimers`.
        `TimerKernelTests` creates, arms, re-arms and cancels timers in the
        kernel's timer pool (`TarwinIPCKernel.KernelTimerSpace`) through
        `TimerCalls`, with the test as the clock and as each CPU's timer interrupt:
        a one-shot timer completes once at its deadline with the instant it fired,
        a periodic one counts every period into its `MORE` completions, a replaced
        or cancelled arming, one reached by `Port.cancel` and one whose timer is
        closed each end as `Cancelled`, a wake source needs its entitlement at each
        arming, a firing timer wakes a thread asleep in `Port.wait`, and a timer
        written to a submission ring fires into the completion ring with no further
        entry. `Timer.setPeriodic`'s seven words reach the kernel through the
        argument block on x64.
        `LaunchKernelTests` runs the Launch resource's train-private calls through
        the kernel's own `LaunchServiceCalls` decoder on all three ISAs: a request's
        identity, parent, flags, stack, name, entry order, rights and handle transfer,
        successful completion into the parent's port, failure completion, fail-all,
        stale identifiers and malformed local requests that never enter the kernel.
        `PowerServiceKernelTests` runs the nineteen train-private power-service
        calls through the kernel's own `PowerServiceCalls` decoder on all three ISAs:
        wake-lock and wake-source listing records, thermal-zone registration, samples,
        removal and the packed thermal state, polling grants and their detail-carrying
        refusals, frequency ceilings, network wake patterns encoded and decoded through
        the fixed 288-byte wire record, source selection and enablement, unregistration,
        process-energy accounts, shutdown outcomes, every synchronous sleep outcome and
        the packed PowerInfo baseline publication, including malformed local baselines
        that never enter the kernel.
        The test context writes exactly
        one kernel wire record into each caller-owned buffer and records the words the
        production decoder understood.
        `UserSideTests.wakeLockInfoDecodesItsCanonicalObjectRecordOnEveryISA` runs the
        typed WakeLock `Object.info` composition through the same five-word entry
        contract on all three ISAs: state, kind, owner, deadline and inline reasons up
        to the 64-byte boundary decode without allocation, bytes beyond the reason
        length remain unused capacity, and unknown enumerants, impossible lengths or a
        short producer answer are never partially decoded.
        `UserSideTests.streamInfoRequiresTheCompleteObjectRecordOnEveryISA` proves the
        same fixed-record rule at the Stream boundary: every accounting and geometry
        field decodes from one complete 64-byte answer on all three ISAs, while a short
        producer answer is `BadState` rather than a zero-padded partial snapshot.
        `ObjectKernelTests.workIntervalCallsReachTheKernelObjectOwner` runs the five
        work-interval calls (section 12.4, EX-188, LT-056) through the kernel's own
        `WorkIntervalCalls` provider and `KernelWorkIntervalSpace` on all three ISAs:
        a WorkInterval object is created with the expected type and rights, membership
        is Manage-checked and duplicate membership refuses, an invalid deadline is
        refused before a window begins, the returned epoch and the active state gate
        completion and re-begin, a departing member reaches the test's scheduler
        boundary, and closing the last name retires the interval through the object
        owner's settle/reclaim path.
        `ClockKernelTests` runs the Time row over the kernel's clocks
        (`TarwinTimeKernel`: `KernelClockSpace`, `KernelTimeContext`) and its
        `TimeCalls`, `TimeDetailsCalls` and `ClockCalls`, with the `Clock` resource
        proved against the sealed resource directory of the task space. An
        application reads the page the kernel's clocks write, through `TimePage`,
        over a counter the test advances for both: Realtime is refused until the
        time service steps it and is then read with no kernel entry, a slew never
        jumps and ends at exactly its correction, a leap second is smeared over a
        day and only one at a time, a suspended page sends each read to the kernel,
        which refuses it, Boottime counts the sleep, CPU clocks come from the
        scheduler's accounts through the kernel, and the page and the kernel agree
        on every reading while the service moves the clock. A handle that is not
        the registered `Clock` resource changes nothing. One test reads the page
        from a second thread while the service republishes it.
        `TaskKernelTests` creates, tightens, freezes, thaws and kills jobs,
        suspends, resumes and kills processes, and creates, starts, reclasses,
        kills and exits threads over the kernel's job tree, process and thread
        pools (`TarwinCallKernel`'s task space), observing TERMINATED through
        `Object.wait`. As the Launcher it creates a process around an executable's
        node and a bootstrap channel with `processCreate`, starts it once with
        `processStart`, and is refused without the `Launch` resource, a job held
        with `Manage`, an executable node or a transferable channel, through the
        kernel's `ProcessCreationCalls`; the test stands in for the scheduler and
        for the memory manager's and loader's half of process creation. A job that
        is killed while already empty signals TERMINATED at once. The same task
        composition serves `Object.info`: typed Job, Process and Thread records are
        strictly decoded through the production object-property provider and task-space record
        writer on all three ISAs, live scheduler and footprint accounting changes
        later answers, and short buffers, wrong topics, future versions and missing
        Inspect rights keep their exact refusals.
        `TaskServicesKernelTests` runs `Thread.spawn` in its kernel-stack form,
        `Crash.setReporter` and `System.info` on the same kernel task context
        (`ThreadSpawnCalls`, `CrashReporterCalls` and `SystemInfoCalls`; LT-044). A
        spawned thread gets the stack, guard and name the caller asked for, starts
        once and is handed back with a handle the caller can wait on, or with none
        when detached; a refused spawn (no address room, no memory, a job at its
        thread limit, a process that is ending) leaves no thread, handle or
        reservation behind. A fatal fault raised in the kernel is written to the
        channel the process registered before the crash is recorded, a later
        registration replaces the earlier one, and a channel without `write`, a
        handle that is no channel and a process without the entitlement are
        refused. Every topic of `System.info` is read back from the page the kernel
        published at boot, the session topic is the calling process's own, and a
        short buffer is answered with the size it needs. The test stands in for the
        memory manager's reservation and for the writer of the crash report.
        `Debug.isAttached` and `Debug.break` run there too, through `DebugCalls`
        (LT-045): a debugger is the handler of the calling thread's exception lane or
        of its process's, never its job's handler or its crash reporter; a break is
        a breakpoint carrying the caller's saved state, offered to the thread's
        debugger and then the process's and to nothing outside the process, so a
        break no debugger takes does nothing; and a debugger that answers
        "terminate" ends that thread alone. The same file also runs the three
        train-private exception-control calls through the kernel's
        `ExceptionControlCalls` and `KernelExceptionSpace` (EX-223): binding,
        replacement and unbinding are observed in the lane set, authority and right
        refusals preserve it, and `debugAnswerException` consumes a live exchange
        raised by the kernel router, on all three ISAs. `ExceptionWireTests` compares
        the strict borrowing `ExceptionReport` decoder against the kernel's canonical
        exception-offer encoder across every cause and lane, including the exact
        largest channel message, and refuses damaged headers, malformed cause/TIR
        combinations, absent faulting-object identities, lane-subject disagreement,
        lying vector counts, truncation, trailing bytes and handle-carrying messages.
        `CrashReportWireTests` compares the strict borrowing `CrashReport` decoder
        against the kernel's canonical crash-report encoder and parser across every
        exception cause and memory termination, proves the exact largest channel
        message and refuses damaged headers, impossible reason combinations,
        fractional or lying vector counts, truncation, trailing bytes and
        handle-carrying reports.

        `SubmissionRingTests` writes operations with `SubmissionRing` and has the
        kernel's reader (`TarwinIPC.PortSubmissions`) and interpreter
        (`TarwinIPCObservers.CorePortRingWork`) take them from the same memory. Its
        wide-call coverage includes the exact namespace and stream tails plus process
        launch, grant request and authorization request operand order, canonical
        caller-pinned launch/picker/token storage, and local malformed-shape refusals
        that publish nothing.
        `ServiceKernelTests` runs the synchronous calls of section 16.4 between a
        client process and a server process on the kernel's own service context
        (`TarwinIPCKernel.KernelServiceContext` over its channel pool, service space
        and message areas; `ServiceKernel.swift`, LT-043): the blocking
        `Channel.call`, `Service.receive`, `Service.reply` and the reply that waits,
        through the entry dispatcher on the three ISAs into `BlockingChannelCalls`,
        `ServiceReceiveCalls`, `ServiceReplyCalls` and `HandleCalls`. Kernel threads
        are host threads that execute only while the production scheduler state
        (`TarwinSched.BootstrapCPU`) of their CPU runs them, so a call's direct switch
        to a parked server, the reply's switch back, the class a server inherits from
        a waiting caller, deadlines and a closed peer are the kernel's.
        `BlockingCallTests` keeps a scripted channel only for what a test cannot bring
        about on the kernel at will: a reply left queued for a second call with more
        room, and a reply that is not the response to its request.
        `ServiceTransportTests` runs `LibTesseraServiceTransport` on the same kernel
        service machine. The production `ServiceLoop` serves callers through the
        server adapter's receive and fused reply/receive edges, with capabilities
        moving in both directions; the production `ServiceClient` reaches that loop
        through the blocking-client adapter, proving transaction minting, canonical
        padding and handle conversion on the wire; and the production event writer
        and reader compose through the event adapters, including exact closure of a
        delivered event capability. Each composition runs on all three ISAs rather
        than against a reimplementation of the channel.
        `RandomKernelTests` runs the Random row on the kernel's generator (LT-046):
        a `ThreadRandom` over the generation page is seeded through the dispatcher
        by `RandomCalls` from a `KernelRandom` (`tarwin-security/random`). What a
        thread draws is the stream of the seed the kernel gave it and nothing else,
        each thread gets its own seed and asks once, a restored machine gives
        nothing until the kernel has a fresh entropy sample and then seeds anew, two
        copies of one snapshot that drew the same bytes share none afterwards, a
        seed of another generation than the page shows is dropped, the kernel seeds
        no more threads than one sample covers, and a seed the kernel cannot write
        to the process seeds nothing. The test hands the kernel its boot seed and
        samples, reports the machine's generation and writes the page.
        `KernelLogTextTests` writes entries through the production `KernelLog` ring
        writer and reads them through `KernelLogTextReader`: exact dmesg-form lines,
        an exact newest-byte suffix that ends at a complete line, newest-only history
        after twenty thousand unattended writes, malformed shared evidence with no
        partial answer, output geometry refusals, and proof that neither the ring's
        head nor consumer tail moves and no kernel entry is made.
        `SharedPageTests` reads the host's own counter through `ArchitecturalCounter`
        under a time page the kernel's writer calibrated, reads every `System.info`
        topic from the page the kernel's `PublishedSystemInfo` writes with no kernel
        entry, and draws from per-thread generators against a generation page a
        second thread replaces.

            nice -n 10 swift test -j 2 --filter LibTesseraNativeTests
        """#)

        DocText("On a target").docHeading(1).tocID("on-a-target")

        DocMarkdown(#"""
            Tests/check-embedded.sh [aarch64|x64|rv64 ...]

        compiles every method of the surface to machine code for the gate a native
        image has (`NativeHardwareGate`), as Embedded Swift with `-no-allocations`.
        It also assembles the counter routine for each target, requires exactly one
        counter instruction in it and links it with the library.

            Tests/TargetProbe/run.sh [aarch64|x64|rv64 ...]

        boots a kernel half and a separately linked process under QEMU. The process
        runs in the unprivileged mode and holds a `LibTessera` over a gate that
        counts its entries and forwards to `NativeHardwareGate`; its system-call
        instruction is LibTessera's generated gate, the only code inside the image's
        registered library range (section 10.1). Its first handle is the bootstrap
        channel: the kernel half builds the channel, publishes launch and
        entitlement Memory objects through the memory composition, moves the
        executable node and both Memory objects into one kernel-authority startup
        write before the process runs, and the process performs the strict
        `runtimeStartup` composition: bootstrap message to direct startup table,
        launch Memory to two decoded arguments and entitlement Memory to a sorted
        binary-search set, over generic `Object.info` and `Memory.read`. It then reads handle information,
        duplicates, replaces and closes handles, reads `System.info`, and writes
        log records (seven words, so through the argument block). It reads
        Monotonic and Boottime two thousand times through the time page (section
        10.4) with the machine's counter, which the kernel half let the
        unprivileged mode read and calibrated the page at (LT-039): the readings
        never go back, they advance, the kernel is not entered for any of them, and
        what the kernel answers for the same clock lies between the page readings
        taken around the call. Realtime, which nobody set, is the page's
        unavailable state answered without a trap; a CPU clock is not on the page
        and falls through to the kernel. The process then reads the virtual-machine
        generation a thousand times from the generation page that follows the time
        page, with no kernel entry. It then draws twice from one `ThreadRandom` and
        once from another: each generator is seeded through the kernel exactly once,
        the second draw of a seeded generator enters nothing, and the kernel's final
        account names exactly the two generators. It then reads Version, Machine,
        Backend and Session from the system-information page with no kernel entry;
        the Session identifiers are the object identifiers of the process and job
        handles the kernel itself supplied. It
        then creates an event and an event pair, signals and waits on them, waits
        through a wait-only duplicate that may not signal, names the event and
        reads the name back with `Object.info`, sees a peer close, and runs
        `Sync.wait32`, `Sync.wake`, `Sync.requeue` and the `OwnerLock` on a word of
        its stack, checking each typed result and error and that a locally refused
        call or an uncontended lock never enters the kernel. It creates a
        channel, writes a wire format message that carries an event's handle, peeks
        it, reads it into too small a buffer and then a large enough one, decodes
        it and finds the same event under a new name, sees a payload it cannot read
        refused with its handle consumed, and closes one end to see the other read
        `PEER_CLOSED` with an unread message still queued. It creates a plain
        port, posts packets until the queue is full, takes them back in order as
        user completions stamped by the kernel, finds an empty port by poll and by
        a deadline that has passed, sees a completion kept when its destination
        cannot be written, and posts and waits through duplicates that hold only
        the right for one of the two. Over a ring-backed port it reads posted
        packets and signal completions out of the completion ring with no kernel
        entry, and a ring channel write and read are parked in the submission turn,
        carried out after its locks drop and completed as Io ring records with the
        event handle moved across the channel. A ring timer submission arms a
        one-shot timer without a kernel entry and reads back its Timer completion
        through the same ring. It creates memory over the kernel's memory
        manager, reads and writes it across pages, resizes it, takes shared and
        copy-on-write slices, locks and unlocks it, narrows a duplicate's rights,
        reads exact `MemoryInfo` records for the parent and slice through generic
        `Object.info`, and sees contiguous memory and cache-policy changes refused
        without the driver entitlement. With that entitlement the kernel accepts
        write-combining ordinary memory, keeps uncached and device policies behind
        its object-kind judgment, and moves a device-backed object through uncached
        and device translation attributes. Locally impossible memory wire shapes
        are refused before the gate while writable-executable policy still enters
        the kernel. It then maps the objects into its own
        address space (Tarwin section 13): a fixed mapping lands exactly at its
        address, `Memory.query` answers the mapping's base, length, protection,
        object identity, offset and committed count (the same count the object's
        own `MemoryInfo` reports), a mid-mapping address answers the mapping's base
        and the first byte past it is a hole, protection moves between read-write
        and read and a writable-executable request is the kernel's policy refusal
        in both `Memory.protect` and `Memory.map` with the mapping unchanged, a
        second fixed mapping over the first is already occupied, unmapping one page
        splits the mapping so the tail keeps its base with the object offset moved,
        a mapping and a reservation the process gives only a floor for land exactly
        at it, the first gap of the ordinary region of Appendix A.2 at or above the
        floor being empty (section 13.9), a private fixed mapping queries as the
        original object rather than the copy-on-write clone the kernel owns, a
        reservation's query record is
        base and length with no object and no protection until its unmap releases
        it, and commit and decommit move the query record's committed count exactly
        (nothing of a fresh object, 8192 after two pages commit, 4096 after one
        decommits, a commit into a hole refused as not found). It reads the handle to its own job that it
        was started with, makes a job beneath it, sees a looser policy refused at
        creation and afterwards, a tighter one taken once, a job call refused
        without `Manage` or on a process, `Process.current` name the process the
        same way each time, and a job freeze, thaw and be killed, after which it
        admits nothing. No wait of the probe
        sleeps: each is satisfied or past its deadline, and the kernel half fails
        the run if one would park.

        The kernel half answers with the kernel's trap decoder, `dispatchCall` and
        the providers over the kernel's own object space (`TarwinCallKernel`: handle
        table, event pool, object and address wait tables), the channel providers
        over the kernel's channel space and the port, observer and timer providers
        over its port and timer spaces (all `TarwinIPCKernel`), the job and
        current-process providers over its
        task space (`KernelTaskSpace`) plus the log, time and system-information
        providers, and the memory providers over the kernel's object space,
        address space and composition (`TarwinMM`). A message crosses between the
        process and the kernel through a kernel copy moved with the unprivileged
        accessors. At the end it compares its own record with
        the process's verdict: the log digest, the clock reads, the handle table
        holding only the process's borrowed name for itself, every event, channel,
        port, memory object and job the process made reclaimed, and the number of kernel entries
        equal to the number the process's gate counted. The run passes on
        `LIBTESSERA-PROBE-PASSED`.
        The machine bring-up (boot code, page tables, trap entry) is the one of
        `tarwin-syscall/tests/UserTrapProbe`, and the kernel half reaches the
        process's memory only through the architecture packages' unprivileged copy
        routines (`TarwinUserCopy`, section 10.3).

        Both need `swiftc`, `clang`, `ld.lld`, `llvm-objcopy`, `llvm-objdump` and
        `llvm-nm` on `PATH` (or `SWIFTC`, `CLANG`, `LLD`, `OBJCOPY`, `OBJDUMP`,
        `NM`); the probe also needs the three `qemu-system-*` emulators.
        """#)

        DocText("Benchmark").docHeading(1).tocID("benchmark")

        DocMarkdown(#"""
            nice -n 10 swift run -c release -j 2 libtessera-bench

        prints the user-side cost per operation (marshalling, wire format, the
        `DeviceInfo` and `GrantRecord` vector walks and System service-list decoding at 16 and 1024 records, path
        check, launch-info creation and strict decoding at 0, 64 and 512 arguments and typed-URL creation,
        entitlement-page parsing, replacement-Memory composition and lookup,
        uncontended lock, shared-page reads, the
        machine's counter and a clock read through the time page, a `System.info`
        record from its shared page, a generation check and a random draw, serving a
        call and a server loop round (reply and next receive in one call), TLS layout, a whole thread spawn with its reclaim, a virtual CPU's
        exit decode, a dirty log per page from 16 MiB to 64 GiB of guest memory,
        the device calls, with an interrupt inventory and a vector allocation
        from one handle to 2048, endpoint u32 option set/get marshalling and a
        picker-present record marshal, a ring submission of a file read, a timer,
        an endpoint `sendTo`, a process launch with its startup record and an
        authorization request with its wide-call tail, the device end of a stream, with a ring of
        two slots and of thirty-two, the time service's three clock calls, Memory.map validation and marshalling, typed Process, Thread, Job, WakeLock, Stream, Memory, Endpoint, Node and File `Object.info` record decoding, a PowerInfo baseline publication, a performance session read, start and
        paired sampling creation, a sample record of 2 and of 256 addresses, a probe
        attachment with no maps
        and with 64, a probe ring record read from a ring of 64 slots and of
        65,536, a performance-sample ring record read from a byte ring of 4,096 and
        of 65,536 bytes, a trace event of a disabled category and one written
        to a ring of 64 slots and of 65,536, and kernel-log text reads of 256 and
        4,096 bytes after 20,000 records of ring history).

        Choices made where the specification is silent are LT-001 to LT-069 in
        `../docs/decisions.md`.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
