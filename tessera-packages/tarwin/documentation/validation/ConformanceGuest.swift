import DocKit

/// Conformance guest build, execution and evidence contract.
///
/// Converted from `tessera-packages/tarwin/conformance/guest/README.md`. The conversion preserves the source prose, tables, links
/// and command blocks as DocKit markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "Conformance guest", path: "tarwin/validation/conformance-guest")
enum ConformanceGuest {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The image the QEMU-suite executor (`tarwin-qemu-suite-adapter`) boots with
        `-kernel`. It is Embedded Swift linked with the kernel packages themselves, for
        aarch64, x64 and rv64, and it implements the guest half of the
        `tarwin-qemu-suite` contract described in the [conformance README](../README.md):
        it reads the collection, plan and definitions from firmware configuration,
        runs the planned cases it implements in plan order, writes the framed
        transcript to the first serial port and powers the machine off. Finite behavior
        cases write their strict health prefix before raw observations; the trace
        suite in particular records completion of its ring, monotonicity, counter,
        call-chain, dump and debugger-stop sequences in `tarwin-trace-health` rows,
        so raw evidence can never be mistaken for the machine-readable outcome.

        ```sh
        sh conformance/guest/build.sh <build> <image-directory> [aarch64|x64|rv64 ...]
        sh conformance/check-limits-guest.sh
        sh conformance/check-objects-ipc-guest.sh
        sh conformance/check-scheduling-guest.sh
        sh conformance/check-preemption-guest.sh
        sh conformance/check-allocator-guest.sh
        sh conformance/check-memory-guest.sh
        sh conformance/check-probes-guest.sh
        sh conformance/check-loader-guest.sh
        sh conformance/check-trace-guest.sh
        sh conformance/check-dump-guest.sh
        sh conformance/check-stop-guest.sh
        sh conformance/check-gpu-guest.sh
        sh conformance/check-power-guest.sh
        sh conformance/check-devices-guest.sh
        sh conformance/check-device-restart-guest.sh
        sh conformance/check-boot-guest.sh
        sh conformance/check-syscalls-guest.sh
        sh conformance/check-storage-suite-guest.sh
        ```

        `build.sh` writes `<image-directory>/<build>.<arch>.elf`. It needs `swiftc`
        with the Embedded standard libraries, `clang`, `ld.lld` and `nice` on `PATH`
        (`SWIFTC`, `CLANG`, `LLD` override the lookups). Compiling the kernel modules
        takes a few minutes per architecture; set `TARWIN_GUEST_CACHE` to a directory
        to keep them between builds.

        Each kernel module is compiled without implicit allocation, as the
        freestanding compile gate (`check-embedded.sh`) requires. A module that does
        not compile that way is reported, compiled over the guest's heap instead, and
        named again on the build's last line (`NOT allocation-free`), so the other
        packages' cases still run on target while the compile gate fails for it.
        """#)

        DocText("Layout").docHeading(1).tocID("layout")

        DocMarkdown(#"""
        | Path | Holds |
        | --- | --- |
        | `boot/<arch>.S`, `boot/<arch>.ld` | Reset entry, trap entry, secondary-processor entry, the idle and wake-timer instructions, and the link map. The only assembly. |
        | `Sources/GuestRuntime` | The heap and the C routines Embedded Swift expects. `Heap.swift` is also built for the host and tested in `GuestEvidenceTests`. |
        | `Sources/GuestPlatform` | Serial port, firmware configuration, power-off and processor start for the three QEMU machines. `Idle.swift` holds the Boot clock, the wake alarm, the low-power wait, processor parking and the wake-capable alarm device the power cases use. |
        | `Sources/GuestSuite` | The transcript writer, SHA-256 of the inputs, the case runner and trap reporting. |
        | `Sources/GuestCases` | The cases. `LimitEngine.swift` drives solitary and simultaneous measurement; `../Sources/LimitSearch` holds the exact solitary boundary search shared with host behavioral tests; `Limits.swift` names the kernel mechanism behind each §32 limit; `ObjectsAndIPC.swift` holds the Objects and IPC cases `Scheduling.swift` the Scheduling cases, `Allocator.swift` the Allocator cases, `Memory.swift` the Memory cases, `Probes.swift` the Probes cases, `Loader.swift` the Loader and code signing cases, `Security.swift` the Security cases and `Trace.swift` the Trace cases. `Gpu.swift` holds the §22 GPU cases and KMetal on the paravirtual GPU. `Power.swift` runs the suspend-resume cycles of the §34.1 Power suite. |
        | `run-plan.sh` | Builds the image, boots it on the three QEMU machines with a plan of the named cases and scores the serial logs; the `check-*-guest.sh` scripts call it. `TARWIN_GUEST_KEEP` names a directory to copy the serial logs to. |
        | `Sources/GuestMain` | Entry from the boot stub. |
        """#)

        DocText("What a case proves").docHeading(1).tocID("what-a-case-proves")

        DocMarkdown(#"""
        A case passes only when every observation it made on the machine held. A
        planned key with no case gets no frame and the run ends `incomplete`, so the
        controller reports it NOT VERIFIED. A trap inside a case ends that case as
        `fail` with the trap registers as its capture.

        The limit cases hold no expected numbers. For each limit the engine drives the
        kernel mechanism that enforces it until the kernel refuses, closes the remaining
        admission interval exactly rather than accepting a geometric-growth approximation,
        records the last accepted and first refused counts, checks that the refusal changed nothing,
        releases everything, and then repeats the exercise from every processor of the
        machine at once. In the simultaneous half every actor first fills the shared
        mechanism until its own one-granule admission is refused; only after all actors
        have stopped admitting does each probe one beyond the shared total, and only
        after every probe has finished do the actors release what they own. Those
        happens-before edges keep an unfinished admission from masquerading as
        overcommit. The controller's sealed definitions decide whether the
        measured boundary is the specified one.

        The GPU cases run `TarwinGPU`, the `tessera.tvgpu` guest transport and the
        KMetal driver contract (`TarwinKMetal`, decision GP-062) as they are linked into the image. Where the specified behaviour involves two
        parties, they are two processors: fence waiters park on processors of their
        own while another signals, cancels and disconnects; the queue pair has its
        client on one processor and its device on another, sharing only the rings and
        the doorbell and interrupt edges, and the device must refuse a producer
        position rewritten behind its back; a client of that contract presents frames whose device model
        and compositor path run on a second processor, and every composed pixel is
        compared.

        `gpu.doorbell-revocation` has three parties at three privilege levels and
        exists on all three architectures (decisions GP-046, GP-057, GP-058). The image is the
        hosting machine: its second-stage translation maps the world's few pages and
        leaves the doorbell page unbacked, and every fault of that translation on the
        page is decoded and given to the paravirtual GPU's doorbell model, which
        completes the store or has the machine deliver a fault to the world's kernel.
        The kernel owns the client's page tables, built with the architecture port's
        leaf encodings (the build links `TarwinArchAarch64`, `TarwinArchRv64` or
        `TarwinArchX64`), and
        grants and revokes the page through `DoorbellEnforcement`, `grantDoorbell` and
        the device registry's `DoorbellMappings`. The client stores to, loads from
        and jumps to the page; what the kernel saw is read from the kernel's trap
        registers.

        | | aarch64 | rv64 | x64 |
        |---|---|---|---|
        | hosting machine | EL2, `ArmStageTwo` | HS-mode, Sv48x4 `GuestRadixTables` | SVM host, nested-paging `GuestRadixTables` |
        | kernel, client | EL1, EL0 | VS-mode, VU-mode | CPL 0, CPL 3 of the guest |
        | access decoded from | the syndrome (`ArmMMIOAccess`) | the instruction, read from the client's code page | the exit's direction and the instruction, read from the client's code page |
        | the device's refusal | synchronous external abort | access fault | general-protection exception, error code zero |
        | the client's own translation refusing | translation or permission fault | page fault | page fault |

        `boot/aarch64.S`, `boot/rv64.S` and `boot/x64.S` hold the world switch, the
        kernel's vector page and the client's routines. The rv64 hart needs the
        hypervisor extension and the x64 processor SVM with nested paging: the case
        fails where they are missing, and `check-gpu-guest.sh` turns them on for
        this key (`TARWIN_QEMU_HARDWARE="-cpu rv64,h=true"`, `x-h` before QEMU 7.0;
        on x64 the TCG accelerator with `-cpu max,vendor=AuthenticAMD,svm=on,npt=on`).
        Set `TARWIN_GUEST_ARCHS` to run a plan on some machines only.

        `limits.mappings` measures the §32 mappings per process on `TarwinMM`'s
        process address space, whose mapping records are storage the caller hands it.
        The case takes the widest block of records the guest heap gives, searches for
        the most records the kernel lays an address space over (wider storage is
        refused before the kernel touches it), builds an address space over exactly
        that many and maps one page of one anonymous object at successive addresses
        until the kernel refuses, alone and then from every processor. The kernel's
        own count of active mappings is the population. On a small address space it
        also shows that the mapping refused when the records are used up is admitted
        as soon as one is released. The machine needs memory for that many records
        beside the guest's heap; `run-plan.sh`'s default is enough.

        NUMA nodes have no case yet: no kernel package holds a mechanism that
        enforces them.

        The Hypervisor mechanism frames now cover the generic lifecycle, register,
        interrupt-routing, translation-shootdown and exit-decoding population that
        can execute without a virtual-machine boot. Besides MMIO, hypercall,
        system-register, wait and shutdown/reset decoding, `hv.exit.port-io` drives
        the VMX qualification and SVM EXITINFO decoders, `hv.timer-offset` exercises
        guest-clock scaling and level-triggered comparator retries,
        `hv.guest.pv-clock` and `hv.guest.steal-time` exercise the guest-visible
        clock and steal-time records, `hv.guest.detect` and `hv.guest.spin-yield`
        exercise hypervisor detection and paravirtual contention hints, and
        `hv.tsc-offset-scale` exercises exact fixed-point ratios, offsets and
        deadline rounding, while
        `hv.exit.exception` and `hv.exit.debug` drive the production SVM exception
        classifier and fixed exit wire: #DE and #PF carry their architectural exception data, #DB/#BP alone
        become debug exits, machine check remains a host event, unclassifiable
        aarch64/rv64 synchronous traps stay in the architecture exception path, and
        neither exception nor debug evidence may mint target-register, port or
        hypercall metadata. These frames prove the production state machines in the
        freestanding image; they are not guest OS execution or physical-reference
        acceptance.

        `boot.ab-fallback` runs the §6.5 slot rules of `TarwinBoot` on the machine:
        the selection tarboot makes before every boot, the confirmation init gives
        once the services are up, the update service's arming of the inactive slot
        and the charge for a boot set refused after selection, over the 16-byte
        protected variable in its on-media encoding. The variable is guest memory
        that is replaced whole or not at all and can lose power at any write, with
        the write lost or stored but unacknowledged. The case arms slot B on a
        machine whose A is confirmed and boots a B that never comes up until the
        selection falls back to A: each boot of B finds its counter already one lower
        in the variable, B is booted exactly as often as arming gave it tries, A
        keeps its confirmation, and later boots select A and write nothing. A B that
        comes up is confirmed and then booted without spending a try. With both
        slots unconfirmed and failing, the machine reaches recovery after exactly the
        tries of both and stays there. A confirmed slot whose boot set keeps being
        refused is left for the other slot. The fallback run is repeated with power
        lost at every one of its writes, both ways: the boot that lost power enters
        no slot, the failing slot never gets more boots than it had tries, and the
        run ends where the uncut run did. A variable that is absent or damaged in any
        one bit selects recovery and is left as found. No firmware variable, TPM
        index or secure element holds the variable, no boot set is loaded or entered
        and no reset happens between the boots, so this is evidence for the slot
        state machine on the three instruction sets, not for a device falling back.

        The Objects and IPC cases run the kernel's object and IPC packages on the
        machine:

        | Key | What the machine does |
        | --- | --- |
        | `objects.types-rights-signals` | Asks the kernel to create an object of every type code, checks each generic right is admitted alone and refused when absent, and checks an observer armed for each signal receives exactly it. Writes the `tarwin-object-coverage` prefix the controller scores. |
        | `objects.handle-lifetime` | Install, lookup, duplicate (never with more rights), replace, close, slot reuse with a stale name, an operation outliving its handle, table exhaustion and drain. |
        | `ipc.channel` | Order and message boundaries, a full queue, both directions, handle transfer between two tables (refused without Transfer, refused twice in one message, all-or-nothing), a full receiver table, and peer closure. |
        | `ipc.port` | User packets up to the port's depth in order, packet kinds, delivery through a completion ring that fills and drains, and close. |
        | `ipc.ring` | Exact capacity over several laps of the cursors, order and content of every record, endpoint direction, a dishonest peer cursor, and refused geometry. |
        | `ipc.call` | A call to a server thread waiting in `Service.receive` switches to it at once on the caller's scheduling context, with the request in the server's message area and nothing in the channel queue; the reply switches back and lands in the caller's area, handles moving both ways. A call of the largest register size goes the same way, one byte more goes through the channel queue and wakes the server, and a call with no waiting server is queued. Replies to an unknown transaction, replies shaped as requests and second replies deliver nothing. |
        | `ipc.cancel` | A call's deadline expiring returns the processor and the scheduling context to the caller exactly once; the server's later reply is discarded and its handle stays with the server. A reply at the deadline is too late, a call submitted at its deadline never starts, and a server thread's death cancels the call it was serving. Asynchronous calls time out, are cancelled by port and key, and a stale cancellation token does not reach the slot's next call. |
        | `ipc.peer-death` | Closing either end asserts `PEER_CLOSED` on the other and fails the call in progress exactly once, returning the caller's scheduling context; a message queued before the close is still read; later calls fail with `PeerClosed`; a server thread parked in `Service.receive` is released and cannot park again; every pending asynchronous call fails once. |

        They call the packages directly: processes and the system-call boundary are
        not part of the image. The three synchronous-call cases run on the kernel's
        own run queue for one processor (`BootstrapCPU`), with a handle table for
        each of the two processes and the per-thread message areas as plain memory;
        the switch they observe is the run queue's choice of thread and of the
        scheduling context it charges, not a register switch between address spaces.
        Each behavior case also checks that it left the heap as it found it.

        `objects.handle-lifetime`, the channel, port and ring cases, and the three
        synchronous-call cases write the controller's `tarwin-object-ipc-health`
        capture. The health prefix, binding rows, one `object-ipc-behavior` row and
        the exact terminator are written before the raw observations. The behavior
        row is `completed-passed` only when the case reached the explicit end of its
        finite observation sequence with every observation passing; an early return
        is `incomplete` (or `failed-incomplete` when a failure was already observed),
        never a pass.

        The Scheduling cases run the kernel's scheduler on the machine. Each gives a
        processor's run queue a clock the case advances and a machine boundary that
        records every frame save and restore, idle entry and accounting edge the
        scheduler asks for, then dispatches at each instant the run queue names as
        its next timer event:

        | Key | What the machine does |
        | --- | --- |
        | `sched.fairness` | Equal threads of one class receive equal service with no idle time; service rises with relative priority and every thread still runs; a shorter slice goes first without changing the share; priorities and slices out of range are refused. |
        | `sched.precedence-starvation` | Each higher class takes the processor at wake; with all four classes always runnable, service follows precedence and Default, Utility and Background never wait past their §12.2 bounds, receiving one quantum each time. |
        | `sched.deadline-admission-budget` | Reservations are refused without the entitlement, above the job's cap and past 90% of the cluster, and released by removal; a deadline thread gets its budget every period ahead of user-interactive work and no more; the earlier deadline runs first. |
        | `sched.inheritance-donation` | A synchronous call runs a background server at once, in the caller's class and on the caller's account, unpreempted by a default thread, until one reply returns the processor; each kind of wait raises its owner, through a chain, until the wait ends; the run queue acts on a raise and its end at once. |
        | `sched.work-interval` | Owner-only membership, start and completion; work charged to the active interval only; the group is boosted once the remaining time no longer covers the expected work and until that work is done; the run queue acts on the boost. |
        | `sched.heterogeneous-placement` | On two performance and two efficiency cores: background stays on efficiency cores, utility uses a performance core only when idle with thermal headroom, foreground work goes to the cheapest core meeting its demand, and never to a core missing a required ISA feature. |
        | `sched.kernel-floating-point` | Brackets nest to the frame limit and unwind last-in first-out; inside one, a preempting wake does not switch and the thread cannot block; the deferred switch happens when the outermost bracket closes. |
        | `sched.lazy-extended-vector` | Each extended-vector unit traps on a thread's first use only; the switch mask holds exactly the units used; migration to another processor's run queue preserves it. |

        Time in these cases is the case's clock, not the machine's, so they prove the
        scheduler's decisions on each instruction set, not latency: the §12.11 targets
        need a running kernel on a reference device and have no case. These eight
        finite cases write the same strict completion-health shape under
        `tarwin-scheduling-health`, each with one sealed `scheduling-behavior` row;
        only an explicitly completed, fully passing sequence is `completed-passed`.

        `sched.preemption-critical-section` (`PreemptionBound.swift`,
        `check-preemption-guest.sh`) is the one Scheduling case on the machine's own
        clock. Each processor composes a 1,024-thread run queue and a 1,024-slot
        timer queue behind kcore's interrupt-masking ticket locks, built over the
        scheduler's `PreemptionAccountedMask`, and drives creation, wake-up,
        dispatch, block, reclassification, the next-slice query, per-CPU sections
        (the utilization sample, a kernel floating-point bracket with a lock hold
        nested inside), timer arming, batched expiry and exit. With more than one
        processor they also contend for one shared run queue, so spinning for a held
        lock with preemption already off is inside the window. The scheduler's
        `PreemptionBudgetMonitor` judges every window as it closes; the capture is
        the `tarwin-trace-bound-health` block followed by the raw trace (per-processor
        totals, a histogram of window lengths, the first windows and each new
        longest one, in nanoseconds).

        The check script runs it with one processor and QEMU's instruction counter
        as the clock (`-icount shift=0`, one nanosecond per instruction), because an
        emulator's wall clock measures the host's scheduler: a host thread descheduled
        mid-window is not a kernel critical section. The result is therefore a
        deterministic ceiling on the path length of every window (the longest is
        about 4,000 to 7,500 instructions, depending on the instruction set), not a
        timing of a reference device, and with one processor no lock is contended.
        `TARWIN_PREEMPTION_REAL_TIME=1` runs every processor on the host's clock
        instead, which is meaningful only on a quiet host with a core per processor.

        The Allocator cases run the kernel's small-object arena over storage the case
        fills with a non-zero pattern first:

        | Key | What the machine does |
        | --- | --- |
        | `allocator.type-isolation` | Zones for two types of one size and one type of two sizes: a type or size with no zone is refused, objects of different zones never overlap, a full zone never borrows, and freed memory is reused by its own type only. Interior and repeated frees are refused. |
        | `allocator.zero-tag-quarantine` | Allocations over dirty storage are zero-filled and freed memory is cleared at once. Without tags, freed memory is not reused until its quarantine interval ends, one interval at a time. With tags, each allocation draws a tag, a pointer with another tag is refused, free retags, and the memory is reusable at once under a tag the stale pointer does not carry. |
        | `allocator.failure` | A zone yields exactly its provisioned objects and then fails without waiting, disturbing no live object, no other zone and no quarantine; malformed requests and zones fail; above 64 KiB the layout is its own mapping with a guard page on each side. |

        Tags here are the arena's logical pointer tags: none of the three QEMU
        machines enforces memory tags, so a tagged pointer is never dereferenced and
        the hardware tag fault itself has no case.

        `power.10000-cycles` runs `TarwinPower`'s own cycle runner, admission and
        suspend path over a `SuspendPlatform` made of the machine. Every processor
        waits in the state `CPUIdleStateSet.suspendState` names in the machine's idle
        table. The table is what the firmware answers: its retention state where it
        has one (PSCI `CPU_SUSPEND` standby on aarch64; SBI `hart_suspend` on rv64
        when the firmware implements SBI 0.3 or later), the processor's own wait
        otherwise (x64, and rv64 under older firmware such as the OpenSBI of QEMU
        6.2, which implements SBI 0.2). The capture's `idle-states` and
        `suspend-idle-state` lines say which it was. The other processors park there
        and are resumed by an inter-processor interrupt, the boot processor idles
        there with each stay recorded in an `IdleResidencyBook`, and a cycle counts
        only when the machine's wake timer interrupt (the EL2 physical timer through
        the GICv3, the SBI timer, the local APIC timer) ended the idle no earlier than
        the alarm. The capture starts with the runner's `tarwin-power-cycles` record
        and continues with what the machine observed: idle entries, returns the wake
        timer did not cause, and the Boot time spent parking, idling and resuming. An
        emulated machine has no memory controller to put into self-refresh, no device
        power states beyond the serial port and no drain to measure, so the case says
        nothing about those.

        `power.connected-standby` runs 200 cycles through the same machine platform
        with connected standby admitted (§26.1). Each self-wake is a periodic
        maintenance wake: the power-state trace must show the machine staying in
        connected standby across the maintenance phase, entering deep idle again for
        the next cycle, and leaving standby exactly once at the end. The capture is a
        strict `tarwin-power-health` record for the `connected-standby` behavior,
        followed by the same processor, idle-state, latency and residency
        observations; `standby-idle-ns` must cover every planned interval and every
        wake must be counted as maintenance. The run is 200 cycles because it proves
        the standby transition and accounting, not the endurance that
        `power.10000-cycles` already proves.

        `power.wake` puts the same machine to sleep seven times through
        `SystemSleep`, with its wake sources registered in a `WakeSourceRegistry` and
        armed for each sleep, and checks what ended every idle (§26.2, §17). A timer
        flagged as a wake source wakes the machine while an unflagged one with an
        earlier deadline is deferred to the resume. A wake-capable device's interrupt
        wakes it: the machine's alarm device (the PL031 through a GICv3 shared
        interrupt, the Goldfish RTC through the PLIC, HPET comparator 1 through the
        I/O APIC) raises a level-sensitive line that is enabled at the interrupt
        controller only while its registration is armed, also when the line was
        already raised before the sleep was asked for. A disabled registration and
        one whose process exited leave the line off, and the machine sleeps through
        the device's alarm. A held WakeLock blocks the sleep and is listed with its
        process, kind and reason; an overdue one is expired at admission and its
        holder reported. A network pattern matches the packets it describes and no
        others, and because no device on these machines can hold a pattern while the
        machine sleeps, arming it refuses the sleep with every line armed before it
        disarmed again. No packet wakes anything here.

        `power.thermal` runs the thermal policy of §26.4: zones with thresholds from
        a firmware trip table and from a sensor driver take samples stamped with the
        machine's Boot clock, the worst zone decides the state, and each state is
        followed to where it is enforced. The cluster's programmed frequency ceiling
        bounds what the scheduler's frequency selection picks; a `SchedulerHeart`
        under the state's throttle policy shows Fair restricting no class, Serious
        restricting Background and Utility only, Critical also capping UserInitiated,
        and UserInteractive and Deadline keeping the whole processor throughout. A
        skin zone counts on handheld hardware only; zones with no sample, a missing
        skin zone, samples older than their freshness window (the case waits the
        window out on the machine's clock) and a frequency actuator that refuses all
        fail closed. The machines have no temperature sensor and no frequency
        actuator: the temperatures are the case's, the actuator records what it was
        told and the scheduler runs on the case's clock, so the case shows the policy
        and nothing about a device's heat.

        `net.packetdrill` runs packetdrill-shaped TCP scripts against the kernel's
        Embedded Swift `TarwinTCP` transport. Abstract peer sequence zero maps to the
        fixture peer's initial sequence and local zero to the fixture's; inbound
        segments are written onto the wire byte for byte, including MSS, SACK and
        timestamp options, and the connection's own timer deadlines drive loss
        recovery. Active and passive opens complete their handshakes, data and FIN
        sequence space close in order, an out-of-order arrival produces the exact
        SACK block and reassembles byte-for-byte, a synchronized segment without ACK
        is dropped, an unacknowledged flight is retransmitted at the transport's own
        deadline, and negotiated timestamps echo exactly. Every outbound transmit
        request is consumed in emission order: a missing, extra, reordered or
        mis-shaped segment fails the case. This is the transport core of the
        packetdrill suite; the machines have no network device, so interface,
        offload, filter and tunnel cases remain outside this image.

        The Memory cases run the kernel's memory-object space, compressor, swap
        ledger, pressure policy, address space and shared-virtual-addressing table
        over frames the case fills with a non-zero pattern first:

        | Key | What the machine does |
        | --- | --- |
        | `memory.cow` | A never-written page reads as zero. A clone reads its parent's bytes without copying a page; a write through either side, or through a clone of the clone, is invisible to the others and copies only the written page. Destroying a clone leaves the parent intact. |
        | `memory.file` | A file object without its pager binding is refused. A read fault takes one read lease on the cache page; a private mapping's write goes to its own copy and never reaches the cache; a shared write upgrades the lease and lands in the cache page; destruction returns every lease, the written one as dirty. |
        | `memory.compression-swap` | The reclaim codec and the compactor codec each shrink a page with its tag bytes and restore it exactly; a truncated block and the other codec's frame are refused. The swap cipher restores bytes only under the same key and nonce. A page goes resident → compressed → swap → resident with its bytes intact, a clone sharing the block follows it, the swap image does not hold the compressed block in the clear, and another boot's key does not recover the page. Phones, tablets, consoles and home devices never swap. |
        | `memory.purge-jetsam` | A purge discards only an unpinned volatile object's pages, frees their frames, and the loss is reported when the object leaves the volatile state. Reclaim is purge, then compression, then swap. The victim is the lowest band, largest footprint, never a system-critical process; with no victim at the critical threshold the kernel panics. A footprint past its limit terminates that process and records a jetsam event; with no room for the event nothing is terminated. |
        | `memory.large-pages` | For each large-page form of the running architecture: an aligned, fully populated, uniform extent inside the mapping is promoted, and a partial, misaligned, mixed-permission or outside extent is not. Another architecture's forms do not exist. |
        | `memory.tags` | Per-granule tags read back, a granule outside the page is refused, and tags travel with the page through compression, swap and a clone; retagging the clone leaves the original. Tag-check mode is synchronous for system processes, drivers and development builds, asymmetric for applications. |
        | `memory.sva` | A device bound to a process by PASID is served a page request with exactly the CPU mapping's permissions: a write to a read-only mapping, an execute on data, an unmapped address, another process, PASID or device are refused. A failed device invalidation keeps the binding; a successful unbind invalidates exactly that device and PASID. |

        No process, page table or pager service is part of the image: a fault in
        these cases is the kernel's fault resolution over frames the case owns, not a
        CPU exception; the file pager is the case's own page cache, the swap device
        is a buffer, and no IOMMU is programmed. The §34.2 fault-latency budgets have
        no case.

        Each capture starts with the controller's `tarwin-memory-health` prefix. Its
        one behavior row records `completed-passed` only when both independent finite
        sequences of the case — the object-level exercise and the fault-entry
        exercise — reached their ends and every observation of those sequences held.
        An early exit is `incomplete`, or `failed-incomplete` once a failure has been
        observed; the raw observations follow the terminator.

        The native Time cases use the controller's `tarwin-time-health` prefix in the
        same way. The case writes its observations into a raw capture first; the
        wrapper then emits the binding rows and one behavior row before the
        terminator and places those raw observations after it. `completed-passed`
        means the finite clock-page or timer-deadline sequence reached its end and
        every observation held.

        The Probes cases run the kernel's side of probe verification and hook
        dispatch:

        | Key | What the machine does |
        | --- | --- |
        | `probes.verifier-positive` | Sequences, branches and bounded loops are costed conservatively and admitted up to exactly the kernel's instruction bound, alone and nested. A probe at the bound attaches; its image and each declared map are pinned before the hook is published and released only after the hook has drained. Maps of every kind that exactly fit the quota are valid. |
        | `probes.verifier-negative` | One instruction past the bound, an overflowing cost, or a refused part inside any sequence, branch or loop is refused. Attach is refused without the Probe resource, past the bound, with no cost, for another hook, with a map that differs from the declaration, the same object twice, or past the quota, when verification or publication fails, and over a live probe; every refusal leaves nothing pinned. |
        | `probes.hooks` | Observing hooks write maps and rings and return no verdict; a packet filter must answer pass, drop, redirect to a resolved endpoint or mark; an endpoint filter pass or drop. The runtime completes a probe at exactly its verified cost and rejects one instruction more, a backwards meter and a verdict its hook may not give. A hook point is claimed by one image, armed within the bound, entered with the site's context, counts rejected hits, drops the packet on any of them, and is not released while a hit is inside. |

        Every Probes case writes the controller's strict `tarwin-probe-health`
        capture through the shared behavior-health wrapper: the machine-readable
        prefix, the binding rows, one `probe-behavior` row naming the case's behavior
        and the exact terminator come first, with the raw observations and, for
        `probes.overhead`, the measured figures after it. The row is
        `completed-passed` only when the case itself reached the explicit end of its
        finite observation sequence with every observation passing.

        The compiler's verifier, which reads probe source and proves loop bounds, is
        not part of the image: in those three cases the probe entry is a closure of
        the case and the instruction meter is the case's counter.

        The remaining Probes cases (`ProbesNative.swift`) enter compiled probes.
        `build.sh` builds the probe compiler for the host and has it compile, verify
        and link the sources under `probes/` for the machine's architecture
        (`tarwin-probe-build`); the image carries each text, its entry offset and its
        verified cost (`boot/probe-fixture.S`). A case copies a text below a helper
        vector page the way an architecture port maps it, and the kernel's dispatcher
        (`TarwinProbeEntries`) enters it through the entry trampoline with the hook's
        context; the helpers the text calls act on real maps. The image answers
        `tarwin_probe_current_frame` from the running case's dispatcher.

        | Key | What the machine does |
        | --- | --- |
        | `probes.maps-and-rings` | A map of each kind is created only over storage of exactly its planned size, inside its quota. A compiled scheduler probe run over thousands of events leaves the array, each CPU's copy of the per-CPU array, the hash table and the ring holding what its source says; an insert into the full table and a record into the full ring are refused, counted and reported to the probe, never overwriting. The session reads every published record once, in order, across the ring's wrap, a record it refuses stays, and a head beyond the capacity is refused. With every processor of the machine storing at once, each sees its own per-CPU element, the hash table keeps each key's last accepted value and the ring delivers each accepted record once, in each producer's order. |
        | `probes.helper-isolation` | The helper vector holds the helpers' entries and nothing else. A compiled packet filter's verdict follows its context lanes and the packet bytes it reads, through the packet owner's bounded reads only; a read past the packet's end gives zero. An image is not entered with another hook family's context or on a CPU without a slot. A packet read from a hook without a packet, a map or ring write from a filter hook, a map the attachment does not bind or binds as another kind, and an element past the bound map's capacity each fail the hit and write nothing, inside or outside the maps. A helper entry reached with no hit running does nothing. |
        | `probes.hook.tracepoint`, `.function`, `.scheduler`, `.syscall`, `.block-file`, `.audit` | A compiled observing probe, verified for that hook, is armed at a hook point of the family with its verified cost. For each context of the site (every record length, argument count, event kind, request and completion) the probe sees exactly the hook's lanes, writes them to its array and sends one record to the session, with no verdict. Another family's context, and a site with no representable context, are counted failed hits that write nothing. Once the point is drained a hit builds no context and runs nothing. |
        | `probes.hook.packet` | A compiled packet filter armed at a packet point answers pass, drop, redirect and mark as its source says for each combination of its lanes. A redirect to an endpoint that does not resolve, or to none, and a hit that cannot run drop the packet and are counted. Detached, the packet passes. |
        | `probes.hook.endpoint` | A compiled endpoint filter armed at an endpoint point delivers exactly the packets its source passes, from its lanes and the packet. A hit that cannot run, and a redirect verdict from a filter text armed at an endpoint point, withhold the packet and are counted. Detached, the packet is delivered. |

        Native hits are entered on the boot processor, acting as each kernel CPU in
        turn; the concurrent part of `probes.maps-and-rings` runs the helper frames on
        every processor. The instruction meter is still the case's counter, no hook
        site of a running kernel calls the point, and no trap is taken inside an
        image (trap recovery runs in `tarwin-probe/tests/NativeHitProbe`). No signed
        artifact is loaded: `probes.signed-native` and `probes.resource` have no
        case.

        Each key then runs a second set of checks (`MemoryFaultEntry.swift`) through
        what a running kernel goes through: mappings in an address space,
        `UserAddressSpace.handlePageFault` deciding what each fault publishes, the
        reclamation step choosing what to reclaim, and the device page-request path,
        at the page size of the machine's instruction set (16 KiB on aarch64, 4 KiB
        on x64 and rv64):

        | Key | What the fault entry does |
        | --- | --- |
        | `memory.cow` | A read fault on a shared page publishes it read-only without a copy; a write fault publishes a private copy of that one page; destroying everything returns every frame. |
        | `memory.file` | A file fault without a pager is an exception, never a zero page. A read fault publishes the pager's page under one lease and takes no frame; a write fault upgrades to the write lease; the last page holds the file's tail followed by zeros. |
        | `memory.compression-swap` | A fault on a compressed or swapped page restores it; a swap frame changed in the store fails its fault with a backing-failure exception. Reclamation leaves a recently used page alone, compresses a cold one, stops there on a phone and swaps on a laptop. |
        | `memory.purge-jetsam` | Reclamation purges volatile memory before it compresses. While reclamation still has a mechanism nothing is terminated; then the largest process of the lowest band is, and the termination is recorded. The memory-pressure thread's step signals each level lowest band first, reclaims before it terminates, wakes a waiting allocation and terminates one process at the critical level. |
        | `memory.large-pages` | In a frame pool another object fragmented and keeps allocating from, faults that fill a 2 MiB extent publish it as one large page on the fault that completes it and not before, over physically contiguous frames; a hole punched and refilled publishes it again. |
        | `memory.tags` | A kernel copy or user-copy check that touches a granule with another tag copies nothing; a tag-check fault is its own exception; a tagged page is not compressed without its tags; frames handed to a new object carry no tags. |
        | `memory.sva` | A device's page request takes the bound process's fault path (zero fill, decompression) with its rights; after unbinding the device reaches nothing. |

        None of the three QEMU machines enforces memory tags and the image runs
        without translation, so these checks observe the publication the fault entry
        returns and the bytes and tags of the frames behind it.

        The Loader and code signing cases run the kernel's loader (`TarwinLoader`)
        over a signed native image of the machine the guest runs on. On aarch64 that
        is the signed initial process of the loader's interoperability boot set
        (`tarwin-loader/w0/Tests/TarwinW0Tests/InteropW1/TEST-ONLY.TIR`); on x64 and
        rv64 it is the machine's signed probe fixture, written at guest-build time by
        `tarwin-loader`'s `probe-fixture` host tool only after the kernel loader
        admits it under its pinned root. `build.sh` links the selected image and the
        root certificate of its chain into the guest (`boot/loader-fixture.S`). The
        cases pin that certificate as their only trust anchor.

        | Key | What the machine does |
        | --- | --- |
        | `loader.relocations` | A loader-record directory with a nonempty RELR table and a nonempty authenticated table is applied to memory. The relative pass adds the image base to the anchor and each slot the bitmap selects and to nothing else, and refuses a slot that would wrap before writing anything. The authenticated pass validates each type tag and, on aarch64, stores each target signed by the PACIA instruction under the slot's address and tag (the case authenticates it back with AUTIA and checks another slot's modifier does not); on x64 and rv64 it stores the rebased target. An untagged record is refused with nothing written. The capture is the relocation coverage record the controller scores. |
        | `loader.image-integrity` | The image is admitted under the pinned root. One changed bit in the executable segment, at the entry instruction, in either signature, in the build identifier, in the train note or at any of 24 positions spread over the file is refused, as is a truncated image, a chain under another root and a signer class the profile does not accept. |
        | `loader.page-integrity` | Every page of the executable segment verifies at page-in against the signed page index and is refused as `CodeSignatureInvalid` with one changed bit. A page under another page's proof, a truncated proof and changed padding are refused; bytes past the file extent are zeroed; after one invalid page the image stays invalid. |
        | `loader.expiry-revocation` | The image is refused past its delivery unit's expiry train, outside its certificates' validity, and when its build identifier is on the revocation list; a revocation of another identifier does not refuse it. |
        | `loader.train-target` | The image is refused on an earlier train than it was built for, on a CPU missing one or all of its target's features, and as an image of another instruction set; a tampered image is refused for its signature whatever else is wrong. |
        | `loader.trust-state` | The kernel's trust state (`KernelImageTrust`) judges the image: refused with no root enrolled, by the class its root is enrolled as and developer mode, admitted under a release root, and refused once a revocation list naming its build identifier is installed; a list that forgets a revocation is not installed and a certified installation enrolls no user platform key. Loads through the image catalog judge the image once per epoch: enrolling or withdrawing a root, developer mode, a revocation list and another day each make the next load judge again, and a change that changes nothing does not. A judgement takes its workspace in one block and returns it, and without memory says nothing of the image. |

        Every machine therefore proves admission of an image of its own instruction
        set, and `loader.relocations` uses the machine's own relocation form. No
        process is created and no page table is written: a page-in is the loader's
        check of a frame the case owns. On aarch64 the instruction key is installed
        and enabled only around each PACIA or AUTIA, so the rest of the image runs
        unsigned.


        The Security cases run `TarwinSecurity` (§25) on the machine.
        `security.capability-only` proves that every ambient-authority form is denied
        before the object check, that a live handle of the required family with the
        required rights is admitted, and that a malformed request, missing or
        unresolved capability, rights escape, wrong object family or missing right is
        refused. `security.cpu-admission` admits exactly the complete aarch64, x64 and
        rv64 feature inventories, including x64's either-of-VMX/SVM rule, and refuses
        every missing mandatory feature, a CPU inventory of another architecture, an
        empty machine and one unsupported CPU in an SMP machine.
        `security.speculation-cpu-model` uses the train-versioned CPU mitigation table:
        known QEMU/reference models on all three architectures are admitted only with
        their required active mitigations, unknown or wrong-architecture models, a
        stale train table, an empty machine, missing index masking, a threaded core
        without core scheduling and one incomplete CPU in a machine are refused, while
        process predictor barriers and sibling placement follow the model's exact
        hazard rules. `security.key-isolation` runs the kernel key object's lifecycle:
        sealed boot keys unseal only against the complete measurement state plus the
        backend's proof for the opaque reference, user keys unlock and relock only
        through proofs for their exact reference, operations never run while sealed,
        locked or retired, malformed key objects do not exist, and retirement erases
        or retires through the backend exactly once even when destruction is uncertain.
         Its capture carries the controller's `tarwin-security-health` prefix: the
        binding rows and one `security-behavior` row before the terminator, then the
        raw observations. `completed-passed` means the finite admission sequence
        reached its end and every observation held; an early exit is `incomplete`,
        or `failed-incomplete` once a failure has been observed.

        The Trace cases run `TarwinTrace` (§28) on the machine. Every ring lies
        between two guard pages the kernel is never told about, is written through
        the kernel's emit and log sites and is read back through the mapped region
        with the views and parsers the trace and logger services use.

        | Key | What the machine does |
        | --- | --- |
        | `trace.log-filter-ring` | An entry the log list disables reads no clock and evaluates no message. A level threshold, an ordered list (first matching entry decides, unlisted is off, a list for another subsystem is refused), a sampled entry and a replaced list each decide what reaches the logger. A long message is cut and marked. The logger's cursor keeps an entry it could not deliver and stops at a head or record the kernel could not have published. A full ring loses and counts the new entry. Every processor logs at once while one drains: each processor's entries arrive whole and in order, and the lost count equals the writes that were refused. |
        | `trace.counters-ownership` | A thread's or process's counters are open to its owner only, with or without the Debug resource; system-wide counters take the Debug resource. A session obeys its creator alone: another caller programs, reads and releases nothing. Runs accumulate and saturate; destroying a session releases its counter exactly once. |
        | `trace.per-cpu-events` | Each processor has its own ring. A class nobody traces evaluates nothing. Each of the nine kernel event classes is published and decoded back to the event emitted. An event of another class, an unencodable event and an unknown processor record nothing; an emission that interrupts another on the same ring is counted lost. Every processor writes its ring while another processor reads it: complete, in order, losses counted exactly. A full ring and an impossible tail lose the new event and overwrite nothing. |
        | `trace.user-ring` | A disabled category evaluates nothing; a thread cannot write another thread's ring. Begin, counter, flow, instant and end events are read back with their fields; a shape no trace operation produces takes no slot. A full ring drops and counts; a reused slot carries nothing of its previous record. Threads on different processors each fill their own ring. |
        | `trace.monotonic` | With the machine's clock: on every processor's ring the instants of successive events never go backwards and lie between the readings around them; an event whose reading is older than the ring's newest record is recorded at that record's instant; events emitted one after another on different processors carry instants in that order; a ring producer refuses an older record. |
        | `trace.counter-callchains` | A frame-pointer chain is sampled caller by caller while the shadow stack agrees and ends at a return address that is not code, a mismatch, or a frame that points backwards, off the stack or at no frame. A sample is written only through a counting session, by its owner, for a thread in its scope, from the statistical extension where the processor has one; the record holds both chains exactly, and a deeper chain is cut at the record's bound. |
        | `trace.debug-dump` | (`check-dump-guest.sh`, QEMU 8.2 or later) The debug image's polled writers (§28.4 rule 3) find QEMU's NVMe controller, virtio block device and UFS host controller on the PCI root bus, take each over and write a kernel memory dump of three ranges of seeded memory to a dump partition on its disk. A partition too small for the dump is refused whole, a release image writes nothing, and no controller writes outside the work area it was given. The script then reads the three disk images on the host: each holds a committed dump where the capture says, every dumped byte equals the regenerated memory, and every byte outside the dump is the filler the disk started with. |
        | `trace.stop-all` | (`check-stop-guest.sh`, with LLDB) The debug image's debugger stub (§28.5) is served by polling on a PCI 16550 serial port whose far end is a socket, and LLDB connects to it from the host. On the connection's first byte every other processor is interrupted where it is counting (a software-generated interrupt on aarch64, the supervisor software interrupt on rv64, a non-maskable interrupt on x64) and held with its registers; a second stop of the stopped machine is refused. LLDB lists one thread per processor, reads each one's program counter and the image's memory and writes memory. It then sets a breakpoint on the counting loop's store and continues: the processor that executes the break instruction stops the machine from its trap and serves LLDB from there, the first processor holding itself. LLDB steps that processor by one instruction (the trap flag on x64, the software step exception at EL2 on aarch64, a temporary break instruction on rv64), continues to the breakpoint again, deletes it, continues and sends the interrupt byte, which the first processor is polling for. Last it writes one processor's register and detaches. No processor counted while the machine was stopped, each step changed the stepped processor's count by its step and no other's, every stop was reported, the loop's code is as it was after the detach, all processors count again afterwards except the one whose step register LLDB zeroed, and the memory LLDB wrote changed. The script then holds LLDB's output to the capture: the threads, each program counter (the counting processors inside the counting loop by LLDB's symbols), the memory before and after, the breakpoint stops at the store's address, the step at the instruction after it, and the stop by interrupt (OB-083 to OB-086). |

        There is no trace service, logger service or user thread in the image, and
        no PMU: the reader is the case, the counter unit a session programs and the
        stack a sample walks are memory the case builds (decision AC-033).

        The Devices, GPU and Power policy cases write the same strict
        completion-health shape as the other finite behavior suites: one behavior row
        under `tarwin-device-health`, `tarwin-gpu-health` or `tarwin-power-health`,
        written before the raw observations the case buffered while it ran. The row
        is `completed-passed` only when the body itself reached the explicit end of
        its finite observation sequence with every observation passing.
        `power.10000-cycles` keeps its own strict cycle record.

        `device.dma-isolation` (aarch64 only, `check-devices-guest.sh`) runs the
        kernel's DMA path of §19.4 against a machine with a translation unit and
        bus-mastering devices: the machine is started with an SMMUv3 in front of its
        PCI host bridge and two `edu` test devices, which copy between memory and a
        buffer of their own at whatever bus address their registers name. The bridge,
        its memory window, the unit and the requester-to-stream map are read from the
        device tree; the bridge is enumerated with the kernel's ECAM walk. The unit is
        fenced (`Smmuv3Unit.abortUntranslated`) and started by the kernel's SMMUv3
        backend, each device's stream is bound to its own domain during
        `HardwareRegistry.assign`, and every mapping is made by `dma_buffer_create`
        arriving through the system-call dispatcher and retired by closing the
        DmaBuffer handle. The stream tables, context descriptors, translation tables,
        commands and event records are the ones the backend writes and QEMU's unit
        walks. The case shows that a requester no domain is bound to reaches nothing
        and is reported; that a mapped range is reachable byte for byte at an address
        the kernel chose; that outside it a read returns no memory contents, a write
        changes nothing and the event names the stream, address and direction; that
        a device-read mapping refuses device writes and a direction the Memory handle
        lacks is denied (including the device-write mapping this unit could only make
        device-readable); that the second device reaches nothing of the first's
        domain at the same bus addresses and the reverse; that an address stops
        translating before the close of its DmaBuffer returns; and that a retired
        stream is aborted again while the other keeps working. It needs QEMU 8.0 or
        later (the unit's global bypass register). The Memory objects are the case's
        own pages, no driver process runs, and the x64 (VT-d, AMD-Vi) and rv64
        backends have no case: `device.virtio`, `device.network-ring` and
        `device.block-ring` are not run on target.

        `device.hotplug-removal` (aarch64 only, `check-device-hotplug-guest.sh`) runs
        §19.1's hot-plug and §19.6 step 5 against QEMU's PCI Express root port, an
        empty hot-plug slot behind the SMMUv3. A virtio-blk card is put in, asked out
        by the slot's attention button, put back, torn out while a client holds it at
        queue depth, put back again and ejected by software. The slot is driven by
        the kernel's controller (`PciHotPlugSlot`), polled; an arrived card's BARs
        are placed by `assignHotPluggedBars`; arrival and departure go through
        `HardwareRegistry`'s staged reconciliation with `RestartTeardown`,
        `KernelDeviceRestarts` and `DeviceDataPaths`, in the order
        `KernelDeviceSpace.commit(restarts:teardown:hardware:)` gives them. The case
        shows that each arrival is a new node with the slot's stable identity and a
        lease under a new epoch; that a requested removal waits for the driver and
        fails no operation; that at a removal the lease, the DMA domain and the
        register mappings go, the data path ends with no replacement awaited, every
        pending operation completes with an error exactly once and the queue takes
        nothing more; and that every acknowledged write is on the disk when the card
        returns. The script is the machine's operator on QEMU's monitor: the image
        asks it for a card or for the button through the root port's Interrupt Line
        register. QEMU cannot tear a powered card out, so the surprise is the slot's
        power cut by a register write the controller knows nothing of; presence and
        the link then drop unasked, as they do when a card is pulled. The driver
        instance is an object of the image, as in the restart case.

        `device.restart-under-load` (aarch64 only, `check-device-restart-guest.sh`)
        runs §19.6 against a real block device: QEMU's virtio-blk function, modern
        interface only, below a PCI Express root port and behind the SMMUv3, over a
        scratch disk image the script makes. The image first does firmware's part
        (the port's bus numbers and memory window, the function's BARs). A client
        then keeps the block layer's `PortBlockQueue` at its depth with writes of
        generated blocks and reads it checks against its own model of the disk,
        while the instance of the virtio block driver library (`drivers/virtio`)
        serving the queue through an A.4 ring pair is made to fail ten times, at
        points a fixed generator picks, in five ways: with requests published and
        not yet taken, with requests in the device, with requests the device
        finished and the driver had not reported, hung (`DriverFailure.hung`), and
        with a descriptor pointing outside its domain, which the SMMUv3 reports
        (`DriverFailure.dmaFault`). Each time the instance is dropped with
        everything it knew, and the kernel's own path runs:
        `HardwareRegistry.revoke` through `RestartTeardown` keeps the requests
        (`KernelDeviceRestarts`, `DeviceDataPaths`), silences the interrupt pin,
        drops the register mapping, stops bus mastering and retires the stream's
        domain in the unit, and resets the function with `PciFunctionReset` (a
        function-level reset, polled: `revoke` is called again until it is done). A
        replacement gets a new lease, a new domain and a fresh ring pair, starts the
        device from nothing and is handed the kept requests under a new epoch. The
        case shows that the device is reset and cannot reach memory before reuse;
        that nothing completes or is published while no instance serves and that new
        requests are still accepted; that kept requests reach the replacement in
        acceptance order; that an answer under the dead epoch is refused; that each
        restart is reported with its cause and inside the storage budget; and that
        the client sees no error, every operation completes once and every read
        returns what the last acknowledged write stored, including a closing read
        of the whole range. The driver instance is an object of the image, not a
        process: no address space, thread or handle table dies with it, the
        interrupt is polled, and the manager's part of step 2 (launching the
        replacement) is the case's.

        `device.interrupts` (aarch64 only, `check-devices-guest.sh`) runs §18.2 rule 1
        on the same machine's GICv3. Each `edu` device's interrupt pin is routed by the
        bridge's device-tree `interrupt-map` to a level-sensitive shared peripheral
        interrupt. Two slots with one wired interrupt each are assigned to one driver
        process; the driver gets its Interrupt handles from `DeviceSlot.interrupts`
        arriving through the system-call dispatcher, the kernel binds each to one
        completion port (`BoundDriverInterrupt`), and `Interrupt.complete` arrives
        through the dispatcher too. The image polls the processor's interrupt
        interface instead of taking an exception: whatever it acknowledges is handed
        to the kernel's handler, which masks the line at the distributor and posts,
        before the interrupt is ended. The case shows that an unbound line delivers
        nothing; that a bound, asserted line is taken once, masked and posted under
        the driver's key; that a device left asserting is not taken again until
        `Interrupt.complete`, and is taken again after it; that a completion with
        nothing delivered, a second completion, a slot handle and an empty handle are
        refused; that the two lines reach their own bindings, also when asserted
        together; that a thousand rounds mask, post and unmask exactly once each;
        and that revoking one slot masks its line, ends its wait with the device
        lost and leaves the other slot working. It does not measure §18.2 rule 2:
        nothing here wakes a thread, and the times it notes are of a polled loop
        under emulation.
        """#)

        DocText("The System calls cases").docHeading(1).tocID("the-system-calls-cases")

        DocMarkdown(#"""
        `syscall.valid-index` and `syscall.invalid-index` (`check-syscalls-guest.sh`)
        enter every call of the train through the kernel's dispatcher (`dispatchCall`)
        from the system library's code range. The image composes the call layer the
        way a kernel does: the providers of `tarwin-syscall` behind one
        `CallProviderRouter` chain and `UserCopyProvider`, over the kernel call
        context (`TarwinCallKernel`) with its object space, job tree, thread space,
        a launcher process and both wait tables. Composed are the handle, event,
        object-wait, object-property (`Object.info` of a job, a process and a
        thread, `Object.setName`) and sync calls and the thread, process and job calls that need
        no image or address space to be built (`Thread.create` to `Thread.yield`,
        `Process.exit`, `kill`, `suspend` and `resume`, `Job.create`, `setPolicy`,
        `kill`, `freeze` and `thaw`), and the port, signal-observer and timer calls
        of `tarwin-ipc/kernel` over its port, observer and timer spaces
        (`Port.create`, `post`, `wait` and `cancel`, `Object.waitAsync`,
        `Timer.create`, `set`, `setPeriodic` and `cancel`), and the channel calls
        (`Channel.create`, `write`, `read` and `peek`) over its channel space
        (`KernelChannelContext`), with the handle calls over the same context so a
        close that releases a channel end is carried out before the call returns.
        The case's machine is the kernel side those spaces need: it routes
        destruction, the last handle closing, closed names and signal changes to
        them, settles them after every call, and its timer interrupt fires the shard
        at the case's clock. The spaces take their grace periods from the object
        space's one read epoch, so the case drives all of them in turn until none has
        anything left waiting on it. The image has no Memory objects, so a ring
        request finds no object to pin and `Port.enter` stays uncomposed, and a
        channel message is always copied into its queue, never moved by pages. The
        synchronous calls (`Channel.call`, `Service.receive`, `Service.reply`) need
        the service context's direct switch between threads and stay uncomposed.

        The time calls (`Time.read`, `Time.resolution`, `Time.realtimeDetails`) and
        the time service's clock calls (`Clock.step`, `slew` and `leap`) are composed
        over the kernel's clocks (`KernelTimeContext` on a `KernelClockSpace` of
        `TarwinTimeKernel`): the counter is the case's clock, the image registers and
        seals the `Clock` and `Power` resources (§9.4) as a kernel's boot does, and a
        scenario's process is given a handle to one of them the way the boot path
        gives it to the service it belongs to. The scenarios check §17.1 through the
        calls: Monotonic and Boottime follow the counter and Monotonic is the clock a
        sleep's deadline is on, Realtime is unavailable until it was set, time asleep
        counts on Boottime and Realtime and not on Monotonic, the CPU clocks are the
        scheduler's accounts of the calling thread and process, no clock moves in
        steps above its reported resolution, a slew reaches its correction without a
        jump or a step backwards, and a leap second is gained or lost over the 24
        hours after its start and not before. Only the registered `Clock` resource
        held with Inspect sets the clock: an unknown name, another object, the `Power`
        resource, a `Clock` handle without Inspect, a source or leap kind outside its
        values, a slew or a leap before UTC was set, a leap starting in the past or
        while another is pending are refused and leave UTC, the reported details and
        the timers' notification as they were.

        `System.info` and `Thread.spawn` (`SystemInfoCalls`, `ThreadSpawnCalls`) are
        composed over the same task context. The image publishes its System.info
        page once, as a kernel's boot does, with the facts of the machine it is: its
        architecture, its page size, the stack a spawned thread gets when it asks for
        none and the limits its pools were sized to. The scenarios read every topic
        back against that page, and check that what it says is what the kernel does
        (the default stack of a spawned thread is the published one, a Session
        record is the calling process's own). For `Thread.spawn` the machine
        reserves the thread's region (guard, stack, control block) first-fit from
        the part of the user block past the process's data mapping and charges the
        stack and control block to the memory the image has for stacks; the guard
        costs none. The scenarios check the region the kernel asked for (a guard no
        smaller than the minimum, page-rounded sizes, a zero-filled stack, the
        launch state on that stack), the named, running thread in the class asked
        for, a detached thread that returns no handle, the region's return when the
        thread stops, and every refusal: bad options and names, a region the
        address space or the stack memory cannot hold, the deadline class with and
        without the real-time entitlement, a class above the job's ceiling and a
        thread over the job's limit, each leaving no thread, handle or region
        behind. `Process.create` and `Process.start` need an executable Node object
        and stay uncomposed.

        `Log.write` and the six trace calls (`LogCalls`, `TraceCalls`) are composed
        over the kernel's diagnostics space (`KernelDiagnosticsContext` on a
        `KernelDiagnosticsSpace` of `TarwinDiagnosticsKernel`): one log ring and one
        trace ring for the image's one processor, in pinned regions the scenarios
        read back through the kernel's own readers (`UserLogReader`,
        `UserTraceReader`), and the shared bitmap of the categories the trace
        service records, which a scenario sets by the rule of LT-037. The scenarios
        check what LibTessera 20.1 says through the calls: a log record carries the
        level, the Monotonic stamp and the calling process and thread the kernel
        gave it, none of which the caller chooses, with empty fields and the longest
        ones (64, 64 and 4096 bytes) as records too; a full ring drops its oldest
        records and never the newest; a reader that announced it was about to sleep
        is woken by what is published after, and one that did not is not. A trace
        event of a category the service records lies in the ring whole — the
        kernel's attribution, its kind, its stamp and every byte of its fields — one
        of a category nobody records or one a process without `tessera.trace` writes
        costs its copies and writes nothing, and one without a name is counted lost;
        `Trace.enabled` answers the bitmap and the entitlement, the counter carries
        its value's sign and the flow its three phases. Every refusal — a level
        there is none of, a field longer than its cap, a buffer outside the process,
        a flow phase above two — writes nothing.

        The channel scenarios check what §16.1 says through the calls alone: a write
        wakes a thread asleep on the other end and moves its handles (the sender's
        name is gone, the receiver's names the same object with the same rights),
        messages keep their order and boundaries, a full queue refuses a write until
        a message was read, a buffer too small for a message takes nothing and is
        told the size, an empty queue makes the reader wait, and what was written
        before the writer closed is read before the reader is told the peer is gone.
        Refused calls (unknown name, wrong type, missing Read or Write right, a
        message or handle list above the limit, an address that is null, unaligned,
        outside the user range or overlapping, a handle that may not be transferred
        or is named twice) leave the queue, the buffers and every handle as they
        were. The calls are named by the kernel's generated table
        (`CallNumbers.swift`, turned into the image's table by `build.sh`), so the
        image has no list of its own.

        For each call the capture has one `tarwin-syscall-coverage` row:

        | Outcome | Meaning |
        |---|---|
        | `valid-executed` | With valid arguments the call succeeded and its effect was observed through other calls (the handle names the object, the signal is seen by a wait, the sleeper is woken, the count is one). |
        | `invalid-rejected` | Each kind of invalid argument was refused with its status and changed nothing: an unknown or stale handle, missing rights, a reserved or oversized mask, an address that is null, unaligned or outside the user range. A call that takes no argument and makes a handle is given a full handle table; a call with nothing a caller can get wrong (`Thread.yield`, `Thread.sleep`, `Thread.exit`, `Process.exit`, reading the thread pointer) is entered from outside the system library, the one way to make it wrongly, and must be refused before it has any effect. |
        | `valid-failed`, `invalid-accepted` | A composed call misbehaved. |
        | `no-scenario` | The image composes the call and has no test for it. |
        | `not-composed` | No provider of the image serves the call; the dispatcher answered NotSupported. |

        Only the first two pass, so both cases FAIL until the image serves the whole
        table: that is the suite's honest verdict, and `check-syscalls-guest.sh`
        therefore scores the captures against `conformance/syscall-boundary.tsv`, the
        recorded set of calls that reach their outcome on all three machines. The
        check fails when a recorded call no longer does, when any row is
        `valid-failed`, `invalid-accepted` or `no-scenario`, when an observation
        after the rows did not hold, or when more calls pass than are recorded;
        `check-syscalls-guest.sh --record` rewrites the record, in the same request as
        the composition that moved it. Which calls are composed is asked of the
        composition (`argumentCount(for:)`), so adding a provider to `Composition` in
        `Syscalls.swift` moves its calls out of `not-composed` and they then need a
        scenario in `validExecuted` and `invalidRejected`.

        A thread that sleeps does sleep: the process has two threads on one
        processor, a parked thread gives the processor to the other, which makes the
        call that ends the sleep (`Sync.wake`, `Sync.requeue`, `Object.signal`), and
        a sleep with a deadline ends when the case's clock reaches it through the
        wait table's expiry. After the rows the case checks the rules every call
        shares: a number outside the table is NotSupported, a call from outside the
        system library terminates the caller before anything runs, and the handle
        table, the event pool and the port, timer, observer and channel spaces are
        empty again.

        A scenario of a thread, process or job call runs in a kernel of its own
        (`scene` in `Syscalls.swift`), because what it ends (a thread, a process, a
        job) must not be missing for the next call. The scheduler's and the memory
        manager's side of the call machine is a model the case reads back: which
        thread runs on which processor slot, which processes were told to look at
        their gates, which threads were told to stop, started or exited, the policy
        the scheduler was given (it refuses a realtime reservation above half a
        processor), and a thread stack that must lie in the user block with room for
        its guard below it. A thread that was told to stop leaves when the case has
        it reach its gate, and only then do its process and its job end. Effects are
        checked in the kernel's own state: the gate of each thread, the TERMINATED
        signal of the thread, process and job objects, the counts of the pools, and
        whether the job still admits a process.

        The image runs privileged and untranslated, so the user range is a block of
        its memory and the copy primitive a range-checked access; the trap entry and
        the unprivileged accessors are `tarwin-syscall/tests/UserTrapProbe`'s subject
        (decisions AC-040, AC-041, AC-044).
        """#)

        DocText("Adding a case").docHeading(1).tocID("adding-a-case")

        DocMarkdown(#"""
        The Storage cases run the kernel's own storage path as it is linked into a
        kernel: the TRFS volume, sector encryption, the block client, the block
        scheduler and the A.4 ring pair. Behind the rings a block device with a
        volatile write cache and its driver are modelled in guest memory; the driver
        is given ring records and the DMA spans granted for the commands in flight,
        and refuses any other address.

        | Key | What the machine does |
        | --- | --- |
        | `storage.power-cut` | An encrypted TRFS volume takes a history of eight publications (format, create, write, overwrite, directory, rename, extend, create). Power is then cut at every device write of that history in turn, over a device without and with forced unit access and discard, once losing the whole write cache and once persisting an arbitrary part of it and half of the write in flight. Each time the kernel sees the device removed with no grant left and its plaintext page erased, and after a reboot the volume mounts as the last acknowledged publication or the one in flight, reads as exactly that publication and takes another. |
        | `storage.encryption` | The cipher reproduces the whole-block NIST CAVP XTS-AES-256 vectors in both directions, portable and on the CPU's AES instructions where the processor has them (the two write identical media). With the kernel's cipher the driver is handed ciphertext only, is granted neither key bytes, schedules nor the plaintext page, and the media show neither a private name nor private contents; the same volume in the clear shows both. The volume mounts after a reboot, not under another key, and a binding for another partition, key object or geometry is refused. With a hardware-held key the controller is programmed with the key's object reference and writes the same media; a controller that does not take the wrapped key is not used. |
        | `storage.qos` | Queued UserInteractive and UserInitiated requests are issued before earlier Utility and Background requests, without reordering overlapping commands. Over one to four hardware queues, depths 1 to 32 and random lower-class backlogs, a UserInteractive 4 KiB read waits for at most one in-flight lower-class request on its queue. Background work is unthrottled on an idle device, held over its share while foreground work is pending and issued when the device is idle; Utility is not throttled. Requests reach the driver carrying the class of the work they serve. |

        Each Storage case buffers those raw observations and prefixes them with the
        controller's `tarwin-storage-health` capture: the binding rows and one
        `storage-behavior` row before the terminator, then the raw observations.
        `completed-passed` means the finite power-cut, encryption or QoS sequence
        reached its end and every observation held; an early exit is `incomplete`,
        or `failed-incomplete` once a failure has been observed.

        `check-storage-suite-guest.sh` gives the rv64 machine the scalar AES
        extensions (`TARWIN_QEMU_RV64_CPU`) when the installed QEMU models them; the
        guest reads them from the device tree's `riscv,isa`. On a QEMU without them
        (6.2 has none) the rv64 guest runs the same cases on the portable cipher, and
        its transcript notes `cpu-aes absent`.
        The device model is not hardware: media that survive a real power loss, a
        controller's keyslot and device latency are measured on hardware targets.

        Add a `GuestCase("<catalog key>") { context in ... }` to the list
        `guestCases()` returns, import the kernel module it exercises (add the module
        to `kernel_modules` in `build.sh` if it is not there), and write the capture
        in the format the controller's checker for that key expects.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
