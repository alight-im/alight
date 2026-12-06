import DocKit

/// Specification audit for §32, Limits. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 34038–34236.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§32 Limits — Partial", path: "tarwin/spec-audit/systems/32-limits")
enum Section32LimitsAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 34038–34236. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "34038-34236")
            .docAttribute("audit-source-sha256", "31a40e1567dd7cccc0c8116e6580bc0613920faf6cf9e8fb1f09e0d041b7c18b")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 15432 (the change of 15402; read, not run). Massive-scale
          host evidence now covers 65,536 in-flight transferred handles across a
          full channel queue, the full 1,048,576-mapping population, hundreds of
          thousands of live object headers under churn, 1,048,576 accounted
          processes across a wide job tree and the full 65,536-thread per-process
          population under fairness (`conformance/scale/tests/ScaleConformanceTests/*Scale.swift`).
          These are population tests over production primitives but remain host
          component evidence; composed-kernel behavior at those populations is
          still unproven. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "34040-34048")

        DocMarkdown(#"""
        Folded at 15319 (the change of 15265, AC-048; read, not run). The new
          massive-scale package sustains §32 populations rather than only testing
          admission boundaries: full 65,536 and 1,048,576 handle tables, full
          channel/port/timer populations, 8,192 resident threads, 4,096 mappings,
          2,000 live connections and large ring wraparound, all over production
          `TarwinObject`, `TarwinIPC`, `TarwinSched`, `TarwinTime`, `TarwinMM` and
          task-core primitives (`conformance/scale/README.md:1` to `:29`). The
          cases are behavioral population evidence, but they are host component
          tests by the package's own statement; they do not show the composed
          kernel sustaining those populations or the §32 interaction of limits
          with real object lifetime, memory and scheduling. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "34050-34060")

        DocMarkdown(#"""
        Enforced in source: handles (`tarwin-object/Sources/TarwinObject/Handle.swift:2`),
          channel queue, ring entries, CPUs in the scheduler and the allocator
          (see §14), probe budget. Threads per process: default and policy ceiling
          `tarwin-object/Sources/TarwinObject/JobTree.swift` (`ThreadLayout`), applied
          to a job that states no width at
          `tarwin-syscall/providers/Sources/TarwinObjectCalls/JobControlCalls.swift`
          (`JobPolicyWire.limits`, EX-130), enforced at thread admission
          `tarwin-object/Sources/TarwinObject/ProcessExecution.swift` (`join`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "34063-34070")

        DocMarkdown(#"""
        Row by row at 2464. CPUs:
          `tarwin-sched/Sources/TarwinSched/SMPCoordinator.swift:182`,
          `PlacementBoard.swift:42`. Physical memory:
          `tarwin-mm/Sources/TarwinMM/PhysicalMemoryMap.swift:62`. Processes,
          threads and handles as job policy ceilings:
          `tarwin-object/Sources/TarwinObject/JobTree.swift:41`. Channel message:
          `tarwin-ipc/Sources/TarwinIPC/ServiceCall.swift:106`. Channel queue:
          `tarwin-ipc/Sources/TarwinIPCChannels/ChannelQueue.swift:45`, `:46`.
          Port pending packets: `tarwin-ipc/Sources/TarwinIPC/CompletionPort.swift:110`,
          `PortCredits.swift:11`. Ring entries:
          `tarwin-ipc/Sources/TarwinIPC/Ring.swift:21`. Memory object size:
          `tarwin-mm/Sources/TarwinMM/MemoryObject.swift:28`. Timers:
          `tarwin-time/Sources/TarwinTime/OneShotTimers.swift:148` (a bound on
          one queue's storage; that a process has one such queue is the
          composition's to establish). Virtual machines and virtual CPUs:
          `tarwin-hv/Sources/TarwinHV/Guest.swift:84`, `:246`. Probe budget and
          map capacity: `tarwin-probe/Sources/TarwinProbe/Profile.swift:6`, `:8`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "34071-34087")

        DocMarkdown(#"""
        "Mappings per process | 1,048,576": closed at 2635 (MM-195).
          `maximumMappingsPerProcess`
          (`tarwin-mm/Sources/TarwinMM/AddressSpace.swift:158`) bounds the
          mapping-record storage an address space is given; `UserAddressSpace.init`
          refuses more (`:177`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "34088-34092")

        DocMarkdown(#"""
        **Gaps:** "NUMA nodes | 64": no NUMA code in any kernel package (only the
          conformance catalogue key, the host-suite registry entry and the guest's
          limit table, `conformance/guest/Sources/GuestCases/Limits.swift`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "34093-34095")

        DocMarkdown(#"""
        Folded at 4484 (AC-037, the change of 4482; read, not run):
          `limits.mappings` has a guest case
          (`conformance/guest/Sources/GuestCases/Limits.swift`,
          `conformance/check-limits-guest.sh`) that finds the most mapping
          records `TarwinMM` accepts for an address space, maps single pages
          until the kernel refuses, alone and from every processor, and shows
          in a second, eight-record address space that the refused mapping is
          admitted once a record is released. It drives the package on the
          machine directly; no kernel image with a process is involved. NUMA
          nodes remain the one row without a case.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "34096-34105")

        DocMarkdown(#"""
        Re-read row by row, caller by caller, at 8320 (read, nothing run).
          "Caller" is a source outside tests, benchmarks and the conformance
          guest. The linked kernel (`tessera/build/tarwin-kernel`) composes one
          processor (`Sources/TarwinKernel/MemoryStage.swift:61`,
          `composedProcessorCount`) and no process, so it exercises no row;
          the hosted kernel (`tessera/build/tarwin-hosted`) is the one
          composition with processes.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "34107-34113")

        DocMarkdown(#"""
        "CPUs | 4,096": present. `SchedulerSMPCoordinator.maximumCPUs`
            (`tarwin-sched/Sources/TarwinSched/SMPCoordinator.swift:181`,
            enforced at `:283`), `SchedulerPlacementBoard`
            (`PlacementBoard.swift:42`, `:51`), the topology
            (`CoreTopology.swift:101`), the kernel scheduler's storage
            (`tarwin-sched/sched-kernel/Sources/TarwinSchedKernel/KernelScheduler.swift:76`)
            and the allocator (`tarwin-mm/Sources/TarwinMM/AllocatorStructure.swift:42`,
            `BuddySet.swift:58`, `KernelHeap.swift:37`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "34114-34121")

        DocMarkdown(#"""
        "Physical memory | 2^52 bytes": present.
            `physicalMemoryAddressLimit`
            (`tarwin-mm/Sources/TarwinMM/PhysicalMemoryMap.swift:62`) is checked
            for every entry of a map (`:66`, `validPhysicalMemoryMap` `:76`) and
            for the direct map's blocks (`KernelAddressSpace.swift:382`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "34122-34126")

        DocMarkdown(#"""
        "Processes (system) | 1,048,576": present as the ceiling of a job
            policy, in two places that agree:
            `tarwin-object/Sources/TarwinObject/JobTree.swift:41` with
            `tarwin-syscall/providers/Sources/TarwinObjectCalls/JobControlCalls.swift:67`,
            and `tarwin-task/Sources/TarwinTaskCore/JobContract.swift:39`
            (counted at `:391`, `addProcess` `:438`). The system's count is the
            root job's; no source keeps a count apart from the job tree.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "34127-34133")

        DocMarkdown(#"""
        "Threads per process": present. `ThreadLayout`
            (`JobTree.swift:63`, `:64`; the default applied at `:75`), enforced
            at `tarwin-object/Sources/TarwinObject/ProcessExecution.swift:548`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "34134-34136")

        DocMarkdown(#"""
        "Handles per process": present. `HandleLayout`
            (`tarwin-object/Sources/TarwinObject/Handle.swift:2`, `:3`; the
            default applied at `JobTree.swift:80`), the table's storage bound
            at `HandleTable.swift:187`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "34137-34140")

        DocMarkdown(#"""
        "Channel message | 65,536 bytes and 64 handles": present.
            `channelMessageFits`
            (`tarwin-ipc/Sources/TarwinIPC/ServiceCall.swift:105`), called by
            the queue (`TarwinIPCChannels/ChannelQueue.swift:112`, `:148`,
            `:220`) and by ring submissions (`PortSubmissions.swift:243`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "34141-34145")

        DocMarkdown(#"""
        "Channel queue | 1,024 messages by default, 65,536 by option":
            the upper bound is present (`ChannelQueue.maxMessages`,
            `ChannelQueue.swift:46`, enforced at `:79` and at
            `tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelChannelSpace.swift:144`).
            **Gap, stands** (section 16's entry, "default 1,024 messages"):
            `ChannelQueue.defaultMessages` (`:45`) is read by the conformance
            guest (`conformance/guest/Sources/GuestCases/Limits.swift:273`) and
            by tests only. A `KernelChannelSpace` gives every channel the one
            depth its composition chose (`messages`, `:131`); no source gives a
            channel 1,024 messages because its creator stated nothing, and no
            create call carries the option that selects a deeper queue.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "34146-34156")

        DocMarkdown(#"""
        "Port pending user packets | 65,536": present
            (`tarwin-ipc/Sources/TarwinIPC/CompletionPort.swift:161`,
            `PortCredits.swift:11`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "34157-34159")

        DocMarkdown(#"""
        "Ring entries | 64 to 65,536, powers of two": present
            (`tarwin-ipc/Sources/TarwinIPC/Ring.swift:21`; the port call at
            `TarwinIPCObservers/PortCalls.swift:249`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "34160-34162")

        DocMarkdown(#"""
        "Mappings per process" and "Memory object size | 2^46 bytes":
            present (`tarwin-mm/Sources/TarwinMM/AddressSpace.swift:157`,
            `:180`; `MemoryObject.swift:35`, `:405`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "34163-34165")

        DocMarkdown(#"""
        **Gap, new: "Timers per process | 65,536".** No source counts the
            timers of a process. The bound the entry cited,
            `tarwin-time/Sources/TarwinTime/OneShotTimers.swift:148`, is the
            storage bound of one deadline queue, and the queue's one
            construction in a kernel package is one for each processor, for
            its sleeping threads
            (`tarwin-sched/sched-kernel/Sources/TarwinSchedKernel/KernelScheduler.swift:165`,
            identity `cpu + 1`); the hosted kernel constructs one for the
            system (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:105`,
            64 slots). Neither is a process's. The timer objects of §17.2,
            which the system calls create, are in a pool the whole system
            shares: `KernelTimerSpace`
            (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelTimerSpace.swift:117`)
            is sized by its composition, `create` (`:368`) takes a job and a
            processor and no process, and `TimerTable`
            (`tarwin-ipc/Sources/TarwinIPCObservers/TimerObjects.swift:93`)
            refuses a timer only when its storage is spent (`:428`, `:477`).
            So one process can hold every timer of the system, and with a pool
            larger than 65,536 a process is refused at no count. The guest
            case `limits.timers`
            (`conformance/guest/Sources/GuestCases/Limits.swift:515`, "The
            largest per-process timer queue the kernel constructs") measures
            `OneShotTimers`' storage bound and passes; it does not show the
            row. Beside it: `KernelScheduler.storageBytes` admits up to 2^20
            timer slots a processor (`KernelScheduler.swift:76`) where the
            queue it then constructs refuses more than 65,536, so `compose`
            fails for a count `storageBytes` sized. What the row counts is
            open question 40.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "34166-34193")

        DocMarkdown(#"""
        **Gap, new: "Virtual machines per process | 64".** No source
            counts the machines of a process. `admitGuest`
            (`tarwin-hv/Sources/TarwinHV/Guest.swift:78`, the limit at `:84`)
            refuses at a count its caller passes, and its callers are tests
            and the guest case (`Limits.swift:563`), which passes the count
            it is measuring. `VirtualMachineCallContext`
            (`tarwin-hv/Sources/TarwinHVCalls/MachineCalls.swift:29`), behind
            which a kernel would keep the count, has no conformer outside
            tests and the fuzzer (section 23's entry). The stand-in tvmm runs
            on, `KvmGate.createMachine`
            (`tvmm/Sources/TVMMLinux/KvmGate.swift:252`), counts nothing and
            answers `limit` only when KVM itself refuses.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "34194-34205")

        DocMarkdown(#"""
        "Virtual CPUs per machine | 512": the constant is present and
            `admitVcpu` (`Guest.swift:247`) has the same callers as
            `admitGuest`: tests and the guest case (`Limits.swift:572`). The
            in-kernel interrupt controller is sized for 512
            (`tarwin-hv/Sources/TarwinHV/GICv3.swift:219`), and the stand-in
            refuses index 512 itself (`KvmGate.swift:429`). Mechanism without
            a kernel caller, as section 23 records.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "34206-34212")

        DocMarkdown(#"""
        "Probe worst-case instructions" and "Probe map capacity": present
            (`tarwin-probe/Sources/TarwinProbe/Profile.swift:6`, `:8`; checked
            at `Artifact.swift:119`, `:191`, `HookPoint.swift:111`, `:174`,
            `Runtime.swift:62`, `Hash.swift:32`, `Profile.swift:66`, and by
            the probe compiler, `compiler/Sources/ProbeAnalysis/Analyze.swift:199`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "34213-34217")

        DocMarkdown(#"""
        "NUMA nodes | 64": **Gap, narrowed at 8396 and standing in the
            kernel** (AH-063, the changes of 8347 and 8370; read).
            The hosted machine can now state nodes:
            `HostedMemoryNodeTopology`
            (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/MemoryNodes.swift:29`)
            admits 1 to 64 (`maximumNodeCount`, `:31`), each CPU in exactly
            one node and no memory in two, with a distance for every ordered
            pair; `installMemoryNodes` (`:152`) gives them to a machine,
            `touchMemory(at:)` (`:210`) charges the calling CPU the distance,
            and the firmware states them, the tree as `numa-node-id` and
            `numa-distance-map-v1` (`FirmwareTree.swift:397`, `:414`, `:443`)
            and ACPI as an SRAT and a SLIT (`FirmwareACPI.swift:614` to
            `:644`). That is the machine a kernel would be tested on. No
            kernel package reads it: outside `tarwin-arch-hosted` and tests,
            no source names a NUMA node, an SRAT, a SLIT or `numa-node-id`
            (searched in every package's sources at 8396), so nothing
            discovers nodes, places memory or threads by them, or refuses a
            sixty-fifth. The row still has no guest case
            (`Limits.swift:17`), and AC-028 stands for it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "34218-34236")

    }
}
