import DocKit

/// Specification audit for §28, Observability and debugging. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 30596–31492.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§28 Observability and debugging — Partial", path: "tarwin/spec-audit/systems/28-observability-and-debugging")
enum Section28ObservabilityAndDebuggingAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 30596–31492. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "30596-31492")
            .docAttribute("audit-source-sha256", "2550a4ec8c6085564a496c01e9eac17a31a85514be1519b99fbcfaeb0323a33b")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16180; read, not run), §28.5. The debug
          network device boundary is a fixed-scratch polled Ethernet device, with a
          version-1 virtio-net implementation over MMIO or PCI: exact feature and
          generation-stable configuration validation, fixed receive/transmit pages,
          suppressed interrupts, receive slots reposted only after copying, bounded
          transmit completion and permanent failure on contradictory device evidence
          (OB-107). This gives the stopped-machine debugger a device mechanism; it is
          not yet a live cross-machine debug acceptance. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "30598-30605")

        DocMarkdown(#"""
        Folded at 16161 (the change of 15996; read, not run), §28.4 and §28.5. The
          central decision log now records OB-092, OB-093 and OB-101 through OB-106:
          service-owned Perfetto track UUID allocation, the per-CPU probe instruction
          meter, exact polled Ethernet/IPv4/TCP wire forms, one-connection
          stop-and-wait debugger transport, network and serial composition boundaries,
          exact control-C ownership and canonical kernel trace/log ring consumption.
          These are centralizations of decisions for mechanism already implemented
          elsewhere in the tree, not new target evidence in this sequence. The missing
          production debug-service composition and live target debugging evidence
          stand. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "30607-30616")

        DocMarkdown(#"""
        Folded at 15710 (the change of 15629; read, not run), §28.1. The
          kernel log and trace rings gain composed consumers: output
          backpressure is handled before the shared consumer tail moves, with
          malformed-record behavior defined
          (`tarwin-trace/Sources/TarwinTrace/KernelLog.swift:263`,
          `LogMemory.swift`, `RingMemory.swift`,
          `tests/TarwinTraceTests/ServiceRings.swift`). Host tests only. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "30618-30625")

        DocMarkdown(#"""
        Folded at 15526 (the change of 15499; read, not run), §28.3. The
          debug image composes a serial GDB remote transport beside the network
          endpoint: polled and machine-stopped 16550 serial transports with an
          output buffer
          (`tarwin-trace/debug-image/Sources/TarwinDebugImage/SerialTransport.swift:43`,
          `:123`). Host-tested composition; the standing hook-site gap is
          unchanged. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "30627-30633")

        DocMarkdown(#"""
        Folded at 15225 (the change of 15136; read, not run), §28.5. The
          polled TCP debug transport now propagates a protocol interrupt byte as
          an explicit result while keeping endpoint, byte pump, packet scratch and
          output scratch as separate pinned composition values
          (`tarwin-trace/debug-image/Sources/TarwinDebugImage/NetworkTransport.swift:25`
          to `:35`, `:66` to `:109`). Stopping the polling processor remains
          architecture composition, and the all-CPU stop is still a separate
          publication step; no linked debug image or release-image exclusion
          evidence changed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "30635-30643")

        DocMarkdown(#"""
        Folded at 14948 (the change of 14946; read, not run): the debug
          network endpoint now resets overflowed asynchronous debug output rather
          than jamming the byte stream
          (`tarwin-trace/debug-image/Sources/TarwinDebugImage/NetworkEndpoint.swift`),
          continuing OB-102's discard-and-reset discipline on the output side.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "30645-30650")

        DocMarkdown(#"""
        Folded at 14905 (the change of 14880, OB-102; read, not run): the
          debug network transport is now one fixed-port, one-connection,
          stop-and-wait TCP endpoint over OB-101's wire forms
          (`tarwin-trace/debug-image/Sources/TarwinDebugImage/NetworkEndpoint.swift`),
          every emitted frame padded to the 60-byte medium minimum. One
          sequence-consuming frame is kept in fixed storage and retransmitted
          unchanged at most eight times; further silence discards undelivered
          output and resets rather than leaving a half-usable byte stream. TCP
          input is accepted only exactly at the next sequence number, duplicates
          and out-of-order segments are acknowledged without redelivery, and the
          peer's SYN MSS is honored up to 1,460 bytes with the TCP default of 536
          otherwise. This is §28.5's network transport as polled fixed-storage
          mechanism the panic and debugger paths can drive; it is composed into no
          linked kernel or debug-image boot yet. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "30652-30665")

        DocMarkdown(#"""
        Folded at 14593 (the changes of 14565 and 14572, OB-101 and AR-072;
          host wire tests run here, the rv64 QEMU probe read but not run), §28.5.
          `tarwin-trace/debug-image` gains the first wire layer of a polled
          network debug transport: canonical Ethernet II, fixed-shape ARP,
          unfragmented IPv4 and TCP readers/writers with checksums validated
          before use and emitted on output (`Sources/TarwinDebugImage/NetworkWire.swift`).
          VLAN encapsulation, fragments and unnegotiated TCP options are refused
          rather than interpreted. The four host wire tests passed here in two
          filtered runs; the frame-scale test printed 40.3 ns/payload byte on a
          small frame and 18.0 on a large one on this shared host, scale evidence
          for a one-pass parser rather than a stopped-machine requirement. This is
          bounded host wire-codec evidence, not
          a completed polled TCP endpoint or debugger composition. Separately,
          `tarwin-arch-rv64/tests/KernelDebugSMPProbe/run.sh` starts a second
          hart through SBI HSM into the production secondary entry and runs both
          architectural environment-break encodings on each hart, with
          classification, exact resumption and debugger frame mutation attributed
          to the trapping hart. Because rv64 machine mode owns trigger state,
          this is per-hart exception-machinery evidence rather than replicated
          debug-register evidence. No debugger stub composition uses either piece.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "30668-30688")

        DocMarkdown(#"""
        Folded at 14096 (the change of 14050, OB-097; read, not run): the same
          `HostedObservation` composition owns page-aligned per-CPU kernel trace
          rings and exposes their regions for later trace-service Memory objects.
          Its behavioral test reads back an exact context-switch record through
          the service-side ring view, checks independent mappable CPU rings and
          unattended-ring operation, and shows registration of the six kernel
          hook points plus one bounded startup point. This is useful hosted
          composition evidence for §28.2's ring geometry; it is not a booted
          kernel trace service, no kernel path reports through the composed
          observer, and no production composition consumes the ring regions. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "30690-30700")

        DocMarkdown(#"""
        Folded at 13693 (the change of 13672, OB-092; `CounterTrack` tests run
          here, 2 passed): Perfetto export track UUIDs now come from one
          service-owned allocator shared by kernel-CPU, user-thread and interned
          user-counter tracks. A validated `(category, name)` counter is interned
          once, receives the `category/name` label and a descriptor only on first
          use, never supplies its own track identity, and a full service-supplied
          table interns nothing rather than growing without bound. This closes a
          real export identity collision class in the Perfetto mechanism; no trace
          service composition yet uses it with kernel or user rings. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "30702-30711")

        DocMarkdown(#"""
        Folded at 13659 (the changes of 13598 and 13621, AR-069 with the OB-091
          revision; read, not run): rv64 stopped trap frames now have debugger
          writes for x1 through x31, a 16-byte-aligned canonical stack pointer and
          a two-byte-aligned canonical program counter, with x0 and noncanonical or
          misaligned values refused and no invented program-state flags. Separately,
          the user-trace drain now copies each fixed 256-byte record once after
          acquiring the head, validates and gives the sink that stable snapshot, and
          releases the shared tail only after acceptance, so writable user memory
          cannot change evidence between validation and output
          (`tarwin-trace/Sources/TarwinTrace/UserTraceRing.swift:205`). No debugger
          stub or trace service composition uses either mechanism yet. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "30713-30724")

        DocMarkdown(#"""
        Folded at 13568 (the changes of 13488, 13530 and 13568; read, not run):
          kernel log lists have a canonical train-private binary `TKLL` wire form
          with whole-list refusal of malformed input (OB-090); per-thread user trace
          rings have a canonical page-aligned `TUTR`
          form with release-published head, consumer tail, dropped count and
          validated service-side consumption (OB-091); and the x64 architecture
          package owns the four shared debug-address registers, exact DR6/DR7
          status decoding, kernel-only breakpoint/watchpoint programming and
          debugger writes of the trap frame (AX-069). **Gaps:** no logger or trace
          service composes the new wire formats with a kernel, and no debugger stub
          uses the x64 debug set. The kernel's fallback per-CPU attributed rings and
          the new per-thread ring are distinct association contexts; the audit found
          no evidence that one is mistaken for the other. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "30726-30738")

        DocMarkdown(#"""
        §28.1: `tarwin-trace/Sources/TarwinTrace/KernelLog.swift:3`. §28.2: rings
          `Rings.swift`, user records `UserTrace.swift`, Perfetto export
          `tarwin-trace/export/Sources/PerfettoExport/Perfetto.swift`. §28.3:
          `PerformanceSample.swift:9`. §28.4 rule 2: 1 MiB record `Panic.swift:7`,
          `PanicCapture.swift`. §28.4 rule 3:
          `tarwin-trace/debug-image/Sources/TarwinDebugImage/KernelDump.swift`.
          §28.5: `tarwin-trace/debug-image/Sources/TarwinDebugImage/RemoteProtocol.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "30740-30746")

        DocMarkdown(#"""
        §28.2 shared rings: `tarwin-trace/Sources/TarwinTrace/RingMemory.swift`
          (`KernelTraceRingLayout`, kernel side `KernelTraceRingMemory`, service side
          `KernelTraceRingView`, all CPUs behind one gate `KernelTraceRings`; OB-037,
          OB-038). Every §28.2 kernel event has an emit function on `KernelObserver`
          (`tarwin-trace/observe/Sources/TarwinObserve/Observer.swift`); scheduler,
          block and power events are adapted from their packages' own event types
          (`TarwinObserveSites/Sites.swift`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "30747-30753")

        DocMarkdown(#"""
        §28.1 shared ring and writer: `tarwin-trace/Sources/TarwinTrace/LogMemory.swift`
          (`KernelLogRingLayout`, service side `KernelLogRingView`, any-CPU writer
          `KernelLog` with the one-compare disabled site, counted losses and the
          panic log tail; OB-044, OB-045).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "30754-30757")

        DocMarkdown(#"""
        §28.4 rule 2 tails: `tarwin-trace/Sources/TarwinTrace/PanicTails.swift`
          (`KernelTraceRings.tail`, `KernelLog.tailBytes`, and the readers
          `panicTraceTailItem` and `panicLogTailEntry`; OB-047). The panic side
          reads them through `tarwin-panic/record` (`StoppedMachineSnapshots`,
          `writePanicRecord`; PN-038, PN-039), on real rings in the live probe and
          the hosted kernel. **Gap:** the linked kernel does not call it yet.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "30758-30763")

        DocMarkdown(#"""
        **Gap:** no booted kernel image constructs the observer and maps the ring
          regions into a trace service; the interrupt, page-fault, network and
          fence adapters (OB-060, OB-061) are therefore called by no kernel path
          yet.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "30764-30767")

        DocMarkdown(#"""
        **Gaps, read at 2449:**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "30768-30768")

        DocMarkdown(#"""
        §28.1: the seventeen categories are `KernelCategory`
            (`Rings.swift:1`) and the one-compare filter is `KernelLogFilter`
            (`KernelLog.swift:73`), but no source outside
            `tarwin-trace` and tests imports `TarwinTrace`, so no kernel package
            writes a log entry under any category, and `LogCallContext` has
            conformers only in host tests
            (`tarwin-syscall/providers/Tests/TarwinProviderTests/ProviderTests.swift:1038`,
            `libtessera/Tests/LibTesseraNativeTests/Support.swift:90`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "30769-30776")

        DocMarkdown(#"""
        §28.3: the `PerformanceSession` object and its owner and `Debug`
            scope rule are in `Native.swift:7` and `ObjectAuthority.swift:6`; the
            sample record and its sources (frame pointers, shadow stack, SPE, PEBS,
            IBS) in `PerformanceSample.swift`; the frame-chain walk checked against
            the shadow stack in `Sample.swift` (`sampleChain`). The counters are in
            `tarwin-trace/counters` (OB-050 to OB-052): the machine-wide session
            table `Sources/TarwinCounters/Sessions.swift`, per-CPU scheduling at
            the context switch, tick and overflow `CpuCounters.swift`, and the
            units `ArmPmu.swift` (PMUv3), `X64Pmu.swift` (Intel architectural
            monitoring, AMD core counters and PerfMonV2) and `RvPmu.swift` (SBI
            PMU, Sscofpmf), over the register accessors in
            `Sources/TarwinCountersAsm`. Evidence: host tests against a model of
            each unit's registers (`counters/tests/TarwinCountersTests`), the
            scale benchmarks `ScaleBenchmarks.swift`, and on a QEMU aarch64 CPU
            `counters/tests/Aarch64CounterProbe/run.sh` (cycles and instructions
            per session, the privilege filter, one sample a period). Still open:
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "30777-30792")

        DocMarkdown(#"""
        nothing constructs it: the session calls are bound to the counters
              in `counters/Sources/TarwinCounterCalls/Calls.swift`
              (`performanceSessionCall`, `performanceSessionDestroyed`; OB-053,
              tests `counters/tests/TarwinCounterCallsTests`), but no composition
              gives `CounterSessions` its memory or a CPU its `CpuCounters`, no
              scheduler calls `switched` or `reap`, no system-call provider calls
              `performanceSessionCall`, and the kernel image build
              (`tessera/build/tarwin-kernel/build-kernel.sh`) does not list the
              package; `TarwinCounterCalls` has been compiled for the host only
              (this entry, written at 2637, was removed by the push that landed as
              2643 and restored at 2645, when both functions still had no caller
              outside their tests);
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "30793-30804")

        DocMarkdown(#"""
        no architecture package routes a unit's overflow interrupt (the PMU
              PPI, the local APIC performance vector, the rv64 counter-overflow
              interrupt) to `CpuCounters.overflow`; the aarch64 probe polls the
              overflow flags with interrupts masked;
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "30805-30808")

        DocMarkdown(#"""
        the x64 and rv64 units have run only against their register models:
              QEMU's TCG x86 CPU has no counters and the rv64 probes boot without
              SBI firmware;
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "30809-30811")

        DocMarkdown(#"""
        the statistical profiling extensions are programmed in the units
              (OB-054 to OB-058): Arm SPE in `ArmProfiling.swift` (the profiling
              buffer and its packet decoder), Intel PEBS (the debug store area,
              record formats 2 to 5) and AMD IBS operation sampling in
              `X64Profiling.swift`; `CpuCounters.overflow` hands each sample they
              record to its session as a `PreciseSample`, and
              `performanceSampleSource` (`TarwinCounterCalls`) turns it into the
              record's backend and leading instruction. Evidence: host tests
              against models of the extensions' registers and buffers
              (`counters/tests/TarwinCountersTests/ArmProfiling.swift`,
              `X64Profiling.swift`), the benchmark
              `preciseSampleCostIsFlatInSessionsAndInSamplesTaken`, and the QEMU
              aarch64 probe, whose CPU has no SPE, checking that the unit then
              touches none of its registers. Still open: none has run on a CPU
              that has the extension (QEMU's TCG CPUs emulate none of the three);
              no composition calls `useProfiling` with a buffer page, and no
              architecture package routes the SPE buffer interrupt (PMBIRQ) or the
              IBS local vector to `CpuCounters.overflow`; a session whose event
              the extension does not sample (anything but instructions on SPE,
              but cycles on IBS, a non-branch event on PEBS before the baseline)
              and a second sampling session on the same CPU are sampled by the
              counter's interrupt.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "30812-30833")

        DocMarkdown(#"""
        At 2750 (AH-041, landed at 2742): the hosted machine has a
              performance monitoring unit as registers
              (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/PerformanceUnit.swift`,
              `installPerformanceUnit`, `HostedPerformanceUnit`): up to eight
              counters of stated widths and events, overflow status and interrupt,
              and an optional statistical profiling extension with a bounded
              record buffer, with the members of `CounterHardware` by name; tests
              `Tests/TarwinArchHostedMachineTests/PerformanceUnitTests.swift`.
              **Gap:** AH-041 says "the conformance in tarwin-trace is a wrapper";
              that wrapper does not exist. `HostedPerformanceUnit` is named by no
              source outside `tarwin-arch-hosted`, and
              `tarwin-trace/counters/Package.swift` does not depend on the hosted
              package, so `CpuCounters`' multiplexing, wrap handling and precise
              sampling have not run over it and the hosted kernel has no
              performance session; the open items above are unchanged.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "30834-30848")

        DocMarkdown(#"""
        At 3629 (OB-062): the wrapper exists, the nested package
              `tarwin-trace/counters/hosted` (`TarwinCountersHosted`).
              `HostedCounterUnit` (`Sources/TarwinCountersHosted/Unit.swift`) is
              `HostedPerformanceUnit` as `CounterHardware`, and `HostedCounters`
              (`Counters.swift`) gives `CounterSessions` its memory and each CPU
              of a hosted machine its `CpuCounters`, with the context switch, the
              tick, the profiling interrupt and the session calls as entries run
              on the calling CPU. `CpuCounters`' multiplexing, wrap folding,
              period sampling and precise sampling now run over registers that
              wrap, interrupt and record by themselves, and a system session
              stopped on one CPU is collected from the others by remote call
              (`tests/TarwinCountersHostedTests/HostedCounters.swift`, with the
              switch-cost benchmark at 16 and 40,000 sessions). Running them
              there found that `CpuCounters.scheduleIn` took the first counter a
              unit offered and gave up when it was too narrow for a unit without
              an overflow interrupt, although a 64-bit counter stood free; it now
              asks the unit again with that counter excluded. **Gap that
              stands:** the hosted kernel (`tessera/build/tarwin-hosted`) does not
              depend on the package, so its scheduler calls neither `switched`
              nor `tick`, its interrupt handler does not route `.performance` to
              `interrupt`, and it still has no performance session.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "30849-30869")

        DocMarkdown(#"""
        §28.4 rule 2 ("and to the firmware's persistent error store where one
            exists"): the store is ACPI's Error Record Serialization
            Table: a bounded instruction interpreter, the panic record framed as a
            CPER section, and collection and clearing at the next boot
            (`tarwin-trace/Sources/TarwinTrace/FirmwareErrorStore.swift`, OB-048),
            tested against a simulated store. No composition supplies an
            `ErstPlatform` (the table, register and physical-memory access), so no
            booted image writes a firmware store, and nothing has run against real
            firmware.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "30870-30878")

        DocMarkdown(#"""
        §28.5 ("Release images contain no kernel debugger"): the image build
            has one kind of image and lists `TarwinDebugImage` among its modules
            (`tessera/build/tarwin-kernel/build-kernel.sh:101`). Nothing in the
            composition calls the stub and the link drops unreached sections
            (`--gc-sections`, line 186), so today's image carries none, but no
            release or debug switch enforces the rule, and no transport (network
            or serial) is bound to `DebugTransport`
            (`tarwin-trace/debug-image/Sources/TarwinDebugImage/Transport.swift:5`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "30879-30886")

        DocMarkdown(#"""
        `KernelObserverPlatform`, `CrashSnapshot` and `TraceCallContext` have
            conformers only in host tests; `PanicSnapshots` only there and in
            `tarwin-panic/tests/LivePanicProbe`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "30887-30889")

        DocMarkdown(#"""
        Re-read clause by clause at 2645. The gaps of 2449 stand, with these
          changes of fact:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "30890-30891")

        DocMarkdown(#"""
        §28.1: `TarwinTrace` is now imported outside its package by
            `tarwin-panic/record/Sources/TarwinPanicRecord/PanicRecord.swift`
            (whose `StoppedMachineSnapshots`, `:83`, is the one `PanicSnapshots`
            in non-test sources) and by the conformance guest. Still no kernel
            package writes a log entry under any of the seventeen categories.
            `LogCallContext` has a third conformer,
            `libtessera/Tests/TargetProbe/Kernel.swift:202` (`ServiceContext`),
            which runs on QEMU but digests each record into the probe's state
            instead of writing `KernelLog`'s ring; the other two are at
            `tarwin-syscall/providers/Tests/TarwinProviderTests/ProviderTests.swift:1062`
            and `libtessera/Tests/LibTesseraNativeTests/Support.swift:90`. "Kernel
            log entries reach the logger service through a ring": no logger
            service and no mapping of the ring into one exist.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "30892-30904")

        DocMarkdown(#"""
        §28.2 ("The trace service exports traces in the Perfetto trace
            format"): the exporter is a host library
            (`tarwin-trace/export/Sources/PerfettoExport/Perfetto.swift`); there is
            no trace service process to run it. "user trace events written by
            LibTessera's `Trace` calls into per-thread rings without system
            calls": `TraceCallContext` still has conformers only in host tests
            (`ProviderTests.swift:1190`, `Support.swift:90`), so no kernel gives a
            thread its ring.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "30905-30912")

        DocMarkdown(#"""
        §28.4 rule 2: `ErstPlatform` has a second test conformer over the
            hosted machine,
            `tarwin-panic/tests/HostedPanic/Tests/HostedPanicTests/HostedErrorStore.swift:8`;
            none in non-test sources.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "30913-30916")

        DocMarkdown(#"""
        §28.5: `TarwinDebugImage` is at `build-kernel.sh:116` and
            `--gc-sections` at `:211`; the build still has no release or debug
            switch.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "30917-30919")

        DocMarkdown(#"""
        §28.5 at 4581 ("over the network or a serial line"): the hosted
            machine now models the serial line (AH-048, section 5); nothing
            joins `TarwinDebugImage`'s remote protocol to it or to any UART.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "30920-30922")

        DocMarkdown(#"""
        Evidence on a target, new at 2629 (AC-033): six Trace cases of the
            conformance guest run `TarwinTrace` on the aarch64, x64 and rv64 QEMU
            machines (`conformance/guest/Sources/GuestCases/Trace.swift:1690`:
            `trace.log-filter-ring`, `trace.counters-ownership`,
            `trace.per-cpu-events`, `trace.user-ring`, `trace.monotonic`,
            `trace.counter-callchains`; `conformance/check-trace-guest.sh`). The
            rings are written by every CPU of the guest and read back through the
            service-side views. What they do not show, by AC-033's own statement:
            the counter unit a session programs and the stack a sample walks are
            memory the case builds, not a PMU and not a live thread, and no trace
            or logger service runs.
            Not run to a result here: a run of `check-trace-guest.sh` begun at
            2645 had built the aarch64 guest only after some fifteen minutes on
            the shared machine and was stopped when the tree moved to 2679 under
            it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "30923-30937")

        DocMarkdown(#"""
        §28.1 at 2868 (PW-069 to PW-071, folded at 2904): the power and
          thermal paths have log sites, the nested package `tarwin-power/log`
          (`TarwinPowerLog`): a `PowerLogEvent` for a state change, a refused
          sleep, a pending recovery, the end of a shutdown, a wake lock that
          expired or was revoked and an unanswered device under category
          `power`, and for a change of the thermal state in force under
          `thermal` (`tarwin-power/log/Sources/TarwinPowerLog/PowerLog.swift:49`,
          `:299`, `:315`); the thermal poll logs a change, not every poll
          (`ThermalLogState`, `:272`). It is the third importer of `TarwinTrace`
          outside that package, after `tarwin-panic/record` and the conformance
          guest. **Gap that stands:** no source imports `TarwinPowerLog` (the
          host-suite registry names its tests,
          `conformance/Sources/HostSuites/Registry.swift:582`), so the sites are
          called by their tests. Of the seventeen categories three now have a
          site (`power`, `thermal`, and `panic` through `tarwin-panic/record`),
          and no kernel path writes an entry under any.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "30939-30954")

        DocMarkdown(#"""
        §28.3 at 3633: the entry "At 3629 (OB-062)" above was written by the
          change's author (the change of 3639). Read here against the sources
          and it stands: `HostedCounterUnit`
          (`tarwin-trace/counters/hosted/Sources/TarwinCountersHosted/Unit.swift:10`),
          `HostedCounters` (`Counters.swift:28`), ten tests, run here and
          passed; and no source outside the package imports
          `TarwinCountersHosted`, so the gap it states stands as well.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "30956-30962")

        DocMarkdown(#"""
        §28.4 rule 3 at 4399 (OB-063 to OB-066, folded at 4400; read, tests
          not run). "Debug images include a polled storage writer for the boot
          device that writes full kernel memory dumps to a dump partition":
          `tarwin-trace/debug-image` now has the writers. `writeKernelDump`
          (`Sources/TarwinDebugImage/KernelDump.swift:237`) plans every extent
          before the first write, clears the header block, writes the extent
          table and the payload and commits the header last (block format,
          version 2; `readKernelDumpHeader` `:357` and `verifyKernelDump` `:415`
          read it back). It writes through `PolledBlockDevice`
          (`PolledStorage.swift:105`), which `PolledNvme` (`PolledNvme.swift:49`:
          controller reset, one admin and one I/O queue pair, no interrupt) and
          `PolledVirtioBlock` (`PolledVirtioBlock.swift:91`: version 1 devices
          over MMIO or PCI, one split queue) implement over a work area
          reserved at boot (`PolledWorkArea`, `:30`) and registers reached
          through `PolledDeviceAccess` (`:17`); memory is copied through the
          work area and the device is never given the address of dumped
          memory. **Gaps that remain:**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "30964-30980")

        DocMarkdown(#"""
        No source outside the tests conforms to `PolledDeviceAccess`,
            constructs a `PolledWorkArea`, a `DumpPartition` or either device,
            or calls `writeKernelDump` (searched in every package and
            `tessera/build`). The linked kernel's hook answers false
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Panic.swift:314`
            to `:316`, "this image has none"), so `PanicCoordinator`
            (`tarwin-panic/Sources/TarwinPanic/PanicCoordinator.swift:353`)
            records no dump on any image, debug or release; nothing reserves
            the work area at boot or finds the dump partition.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "30981-30989")

        DocMarkdown(#"""
        "the boot device": the two writers cover NVMe and virtio-blk.
            `drivers/` also has UFS and USB storage drivers, and there is no
            polled writer for either, so an image that boots from one of them
            has no dump writer.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "30990-30993")

        DocMarkdown(#"""
        §28.4 rule 3 at 4873 (OB-067, folded at 4943; read, tests not run).
          The second gap of the 4399 entry above ("there is no polled writer"
          for UFS or USB storage) is closed for UFS: `PolledUfs`
          (`tarwin-trace/debug-image/Sources/TarwinDebugImage/PolledUfs.swift:100`)
          is a `PolledBlockDevice` over the standard host controller interface:
          it resets the controller, starts the link and raises it from the
          low-speed mode a reset leaves (`PolledUfsLink`, `:28`, by default
          gear 3), then issues one request at a time in slot 0 with no
          interrupt, completion read from the doorbell. Tests
          `debug-image/tests/TarwinDebugImageTests/KernelDump.swift` and
          `PolledUfsModel.swift` (a model written from the standards);
          benchmark in `DumpScaleBenchmarks.swift`. **Gaps that stand:** the
          first of the 4399 entry (no source outside the tests conforms to
          `PolledDeviceAccess` or constructs a device: `PolledUfs(` is named
          only by `KernelDump.swift:134` of the tests, and the linked kernel's
          dump hook still answers false,
          `tessera/build/tarwin-kernel/Sources/TarwinKernel/Panic.swift:315`);
          USB storage has no polled writer; the decision states that
          controllers "whose link needs vendor register or PHY programming
          after a reset are not served" and that the writer is "Not yet run
          against a controller or QEMU's `ufs` device". OB-067 is recorded in
          `tarwin-trace/decisions.md`, not in `docs/decisions.md`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "30995-31016")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 5719 (last re-read at
          2645). Importers of the section's modules outside `tarwin-trace`, in
          sources that are not tests, searched in every package and in
          `tessera/build`: `TarwinTrace` by the linked kernel
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Panic.swift`),
          `tarwin-panic/record`, `tarwin-panic/recovery`
          (`BootDiagnostics.swift`), `tarwin-power/log` and the conformance
          guest; `TarwinDebugImage` by the conformance guest alone;
          `TarwinObserve`, `TarwinObserveSites`, `TarwinCounters`,
          `TarwinCounterCalls`, `TarwinCountersHosted` and `PerfettoExport` by
          nothing. The hosted kernel (`tessera/build/tarwin-hosted`) depends on
          none of them.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "31018-31029")

        DocMarkdown(#"""
        §28.1 ("The kernel logs through the system logging framework under
            subsystem `tessera.kernel`"): unchanged in the linked kernel, which
            constructs no `KernelLog` and no `KernelLogFilter`; outside
            `tarwin-trace` and tests they are constructed by the conformance
            guest (`conformance/guest/Sources/GuestCases/Trace.swift:959`) and,
            the filter alone, by `tarwin-panic/record`
            (`PanicRecord.swift:53`). The seven levels are those of LibTessera's
            `LogLevel` in the same order (`KernelLog.swift:33`,
            `libtessera/Sources/LibTesseraNative/Diagnostics.swift:6`), and a
            log list is compiled into the 119 outcomes when it is installed
            (`KernelLogFilter.init?(subsystemByteCount:…)`, `KernelLog.swift:116`);
            **gap:** no call, service message or boot option reaches that
            initializer, so nothing can set "what is recorded per category" on
            a kernel. `LogCallContext` has a fourth conformer and the first in
            a kernel: the hosted kernel's `CallContext`
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/DiagnosticsIntegration.swift:28`),
            reached from its dispatch (`Calls.swift:615`). It appends to
            `KernelLogRing` (`DiagnosticsIntegration.swift:137`), an array of
            256 records of Swift strings kept by that kernel, and prints each
            to the host console; it is not `KernelLog`'s ring, no filter is
            applied, and nothing reads it ("the ring never leaves the kernel in
            the hosted harness", its own comment). The target probe's conformer
            is now at `libtessera/Tests/TargetProbe/Kernel.swift:413`. "Kernel
            log entries reach the logger service through a ring": still no
            logger service on any kernel.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "31030-31054")

        DocMarkdown(#"""
        §28.2 ("Per-CPU trace rings shared with the trace service carry
            kernel trace events"): the nine kinds of the sentence are the first
            nine of `TraceKind` (`Rings.swift:5`). `KernelTraceRings` is
            constructed by the conformance guest alone (`Trace.swift:227`,
            `:478`) and `KernelObserverPlatform` is still conformed to only by
            tests, so no kernel path emits one event; the gap of the first
            entries stands as written. ("user trace events written by
            LibTessera's `Trace` calls into per-thread rings without system
            calls"): **gap, and open question 36.** What exists is the
            opposite path: the call table has six trace calls
            (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:130` to
            `:135`), `TraceCalls`
            (`tarwin-syscall/providers/Sources/TarwinKernelCalls/TraceCalls.swift:26`)
            is their provider, and LibTessera enters the kernel for each of
            them, the enabled check included
            (`libtessera/Sources/LibTesseraNative/Diagnostics.swift:87`: "a
            disabled category then costs one call"). The ring a thread would
            write without a call is `UserTraceProducer`
            (`tarwin-trace/Sources/TarwinTrace/UserTrace.swift`), constructed by
            the guest case alone (`Trace.swift:600`); no source maps one into a
            process and no startup field names one. `TraceCallContext` still
            has no conformer outside tests; the hosted kernel's dispatch lists
            `LogCalls` and not `TraceCalls`. ("The trace service exports traces
            in the Perfetto trace format"): no source imports `PerfettoExport`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "31055-31078")

        DocMarkdown(#"""
        §28.3: unchanged since the entries of 3629 and 3633.
            `performanceSessionCall`
            (`tarwin-trace/counters/Sources/TarwinCounterCalls/Calls.swift:31`)
            has no caller outside its tests, although the call table has the
            four session calls (`CallNumbers.swift:141` to `:144`); `sampleChain`
            is called outside `tarwin-trace` by the guest case alone
            (`Trace.swift:1493`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "31079-31085")

        DocMarkdown(#"""
        §28.4 rule 1 ("User-space crashes produce reports (section 11.4)
            for the crash handler service"): `captureCrashReport`
            (`CrashReport.swift:125`) and `CrashReportWriter` (`:34`) are named
            by no source outside `tarwin-trace`, and `CrashSnapshot` is
            conformed to by one test fixture. The decision that a report is due
            exists (`tarwin-task/Sources/TarwinTaskCore/ExceptionRouting.swift:103`,
            `.processTerminated(recordCrashReport: true)`); nothing acts on it,
            and no crash handler service exists.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "31086-31093")

        DocMarkdown(#"""
        §28.4 rule 2: the second entry's "**Gap:** the linked kernel does
            not call it yet" is superseded. The linked kernel finds the
            panic-record extent in the memory map of the boot information block
            (`Panic.swift:74`, `establishPanicPath`, bounded by
            `PanicLayout.maxBytes`, the 1 MiB of the rule) and its panic path
            writes the record there with `capturePanic` (`:303`). What the
            record holds against the rule's list: "registers of every CPU,
            backtraces": of the one processor the composition starts (`:255`);
            "the tail of the kernel log": the bytes of the panic cause
            (`logBytes`, `:278`), since the kernel keeps no log; "and trace":
            nothing (`traceBytes` is 0, `:279`). It does not go through
            `tarwin-panic/record` (`StoppedMachineSnapshots`), which reads real
            rings and is still used only by the live probe and tests. "and to
            the firmware's persistent error store where one exists": the
            persist and mirror closures are empty (`:306`), `ErstStore` is
            constructed by no source outside tests, and `ErstPlatform` has no
            conformer outside tests. "the logger service collects it at the
            next boot": `collectPanic` (`Recovery.swift:6`) has no caller
            outside its tests. At its next boot the linked kernel reads the
            cause of the record the previous kernel left and publishes its
            twelve code bytes in the boot record page (`Panic.swift:112` to
            `:122`); the record "stays where it is until a panic of this kernel
            replaces it" (its comment), so nothing archives or clears it. The
            other reader is `BootDiagnosticSource` of the recovery module
            (section 30), which no boot set holds.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "31094-31118")

        DocMarkdown(#"""
        §28.4 rule 3 at 5684 (OB-068; read): the first gap of the 4399
            entry is narrowed and OB-067's "Not yet run against a controller or
            QEMU's `ufs` device" is superseded. The conformance guest case
            `trace.debug-dump`
            (`conformance/guest/Sources/GuestCases/TraceDump.swift:330`) is a
            composition of the writers on a machine: it conforms to
            `PolledDeviceAccess` over the guest's register accessors (`:27`),
            finds QEMU's NVMe controller, virtio block device and UFS host
            controller on the PCI root bus, reserves the work area between
            guard pages and has each write a dump of three ranges of seeded
            memory to a dump partition; a partition too small is refused whole
            and a release image writes nothing (`:186`). The host half
            (`tarwin-trace/debug-image/tests/TarwinDebugImageTests/GuestDumpEvidence.swift`,
            `guestDumpsOnQemuDevicesHoldTheMemoryTheGuestDumped`) reads the
            three disk images, verifies each dump, compares every payload byte
            with the regenerated memory and requires every byte outside the
            dump to be the filler. Running it found that `PolledUfs` treated
            the unit attention every unit raises after a reset as fatal; it now
            reads the outcome from the SCSI status. **Not run here:**
            `conformance/check-dump-guest.sh` requires QEMU 8.2 or later for
            the UFS device (`:27`) and this machine's QEMU is 6.2; the host
            test, run here without a capture, is skipped by its own condition.
            **Gaps that stand:** the composition is the guest's, not a
            kernel's: the linked kernel's dump hook still answers false
            (`Panic.swift:316`) and its image kind is the constant `.release`
            (`:132`), so no kernel reserves a work area, finds a dump partition
            or writes a dump; USB storage has no polled writer; on QEMU's UFS
            model the link stays in the low-speed mode (OB-068's own
            statement); bus address equals physical address on these machines,
            so the writers have not run behind an IOMMU. OB-068 is in
            `tarwin-trace/decisions.md`, not in `docs/decisions.md`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "31119-31149")

        DocMarkdown(#"""
        §28.5 ("Debug images include a kernel debugger stub … Release
            images contain no kernel debugger"): `handleDebugPacket`
            (`tarwin-trace/debug-image/Sources/TarwinDebugImage/RemoteProtocol.swift:151`)
            and `DebugTransport` (`Transport.swift:5`, whose `connect` takes the
            stop of every CPU and refuses an image that is not a verified debug
            image, `:15`) are named by no source outside `tarwin-trace`.
            `TarwinDebugImage` is now at `build-kernel.sh:144` and
            `--gc-sections` at `:258`; the build still has one kind of image,
            and since the kernel's image kind is a constant there is no debug
            image to hold a stub. The catalogue names `trace.stop-all` and
            `trace.release-no-debugger`
            (`conformance/Sources/Acceptance/Catalog.swift:66`); the guest has
            no case of either name, so both rest on the host suite
            `trace.debug-image` (`conformance/Sources/HostSuites/Registry.swift:469`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "31150-31163")

        DocMarkdown(#"""
        Status stays Partial. Of the section's sentences a kernel performs
            two in part: the linked kernel writes a panic record to the
            reserved RAM region (rule 2, without the log, the trace or the
            firmware store), and the hosted kernel accepts `Log.write`. No
            kernel logs under a category, fills a trace ring, has a
            performance session, produces a crash report, writes a dump or
            holds a debugger stub.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "31164-31170")

        DocMarkdown(#"""
        Folded at 6700 (AH-057, the change of 6618; read, tests not run),
          §28.4 rule 2 ("and to the firmware's persistent error store where
          one exists"). The hosted machine now has such a store:
          `HostedFirmwareErrorStore`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/FirmwareErrorStore.swift:50`),
          an ACPI ERST on the reset domain (`installErrorStore`, `:488`) whose
          operations take time, are lost with a reset that arrives before they
          finish, and survive a soft reboot; `HostedErrorStoreAccess` (`:509`)
          reaches it in the member shapes of `ErstPlatform` (table bytes,
          registers, the address range as physical memory, a delay). **Gap
          that stands:** nothing joins the two. `HostedErrorStoreAccess` does
          not conform to `ErstPlatform` (`tarwin-arch-hosted` does not depend
          on `tarwin-trace`), and its tests drive the store with an
          interpreter of their own
          (`tarwin-arch-hosted/Tests/TarwinArchHostedMachineTests/FirmwareErrorStoreTests.swift:10`,
          `ErrorStoreKernel`), not with `ErstStore`
          (`tarwin-trace/Sources/TarwinTrace/FirmwareErrorStore.swift:320`).
          The conformers of `ErstPlatform` are still the three of tests
          (`tarwin-trace/tests/TarwinTraceTests/FirmwareErrorStore.swift:41`,
          `:506`; `tarwin-panic/tests/HostedPanic/Tests/HostedPanicTests/HostedErrorStore.swift:8`,
          which models a store of its own rather than using the new one), no
          kernel composition constructs `ErstStore`, and the linked kernel's
          persist closure is still empty, so no panic record reaches a
          firmware store on any machine. What changed is that the store a
          hosted kernel would write to now exists.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "31172-31196")

        DocMarkdown(#"""
        Folded at 7912 (OB-069 to OB-072, the change of 7877; read, tests
          run), §28.5 ("a kernel debugger stub speaking the GDB remote
          protocol (used by LLDB) over the network or a serial line; it stops
          all CPUs while connected"). Until this change the stub had a
          protocol and a transport and nothing that stopped a processor or
          drove a line.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "31198-31203")

        DocMarkdown(#"""
        "it stops all CPUs while connected": `DebugStopBoard`
            (`tarwin-trace/debug-image/Sources/TarwinDebugImage/StopAll.swift:14`,
            OB-070) is a generation word, a count of parked processors and,
            for each processor, a state word and its saved registers, in
            memory the composition reserves. `stopAll` signals every other
            processor once and waits, bounded, until each has parked; when
            one does not the stop is withdrawn and the connection refused.
            The stub shows processors as threads (OB-069) and serves a
            target description for the three architectures
            (`TargetDescription.swift:5`, `DebugTargetArchitecture`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "31204-31213")

        DocMarkdown(#"""
        "a serial line": `PolledSerial16550` (`Serial16550.swift:13`,
            OB-071), polled with interrupts off, over register access the
            composition gives (`DebugSerialRegisters`, `:8`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "31214-31216")

        DocMarkdown(#"""
        On a target (OB-072): the conformance guest's case
            `trace.stop-all`
            (`conformance/guest/Sources/GuestCases/TraceStopAll.swift:370`)
            composes the transport, the board, the serial port (a PCI serial
            function) and the description on the aarch64, x64 and rv64 QEMU
            machines, and `conformance/check-stop-guest.sh` attaches LLDB
            from the host and holds what LLDB printed to what the guest
            stopped. This supersedes "the guest has no case of either name"
            in the entry above for `trace.stop-all`; the guest still has no
            `trace.release-no-debugger`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "31217-31226")

        DocMarkdown(#"""
        Run here: the stop, remote and transport tests of
            `tarwin-trace/debug-image` (26 passed).
            `conformance/check-stop-guest.sh` was not run to a result here: a run
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "31227-31229")

        DocMarkdown(#"""
        of the aarch64 machine with two processors built the image and was
        refused by the case itself, which requires three to 64 processors
        (`TraceStopAll.swift:282`), and the run with the script's default of
        four was not repeated, so the on-target evidence is the change's own
        statement.
        """#)
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "31230-31234")

        DocMarkdown(#"""
        Not in the specification, chosen by OB-069 to OB-072 and recorded
            here: processors as GDB threads, refusing a partial stop, the
            16550 as the line, and, in the guest, refusing continue, step and
            writes to the stub's own processor. OB-072 states that kernel
            threads that are not running are not listed. No contradiction
            with §28.5 was found. The four rows are in
            `tarwin-trace/decisions.md` only.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "31235-31241")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside `tarwin-trace` and the
            conformance guest names `DebugStopBoard`, `PolledSerial16550` or
            `DebugTargetArchitecture`: the linked kernel
            (`tessera/build/tarwin-kernel`) composes no stub and its build
            still has one kind of image, so "Debug images include" and
            "Release images contain no kernel debugger" are still held by no
            image. The guest's stub cannot resume and stop again (continue
            and step are refused), "over the network" has no transport on a
            target, and the guest is the kernel packages on a bare machine,
            not a kernel with a system-call boundary. The status stays
            Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "31242-31252")

        DocMarkdown(#"""
        Folded at 8572 (OB-073, the change of 8424; read, its tests run
          here, 11 passed), §28.4 rule 2 ("the tail of the kernel log and
          trace"). A ring that refuses a new record when it is full keeps the
          oldest records, which is not a tail when no service reads it. Now a
          ring is attended or unattended: `KernelLog.setUnattended(_:cpu:)`
          (`tarwin-trace/Sources/TarwinTrace/LogMemory.swift:371`) and
          `KernelTraceRings.setUnattended(_:)` (`RingMemory.swift:287`) have
          the kernel take the oldest record itself when the ring is full, so
          the ring holds the newest; rings start attended, where a full ring
          loses the new record and counts it as before, so nothing changes for a
          ring with a reader.
          `panicRecordTails(_:_:)` (`PanicTails.swift:131`) finds the two
          tail sections of a committed record for whoever collects it, and
          answers nothing for a record that fails its checksum.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "31254-31267")

        DocMarkdown(#"""
        **Gaps that stand.** `setUnattended` and `panicRecordTails` are
            called by no source outside `tarwin-trace`'s tests. The linked
            kernel's panic path is as read above: its log tail is the bytes
            of the panic cause and its trace tail is empty, since it
            constructs no rings. OB-073 is a row of
            `tarwin-trace/decisions.md` only. It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "31268-31273")

        DocMarkdown(#"""
        Folded at 9032 (the change of 8618, which wrote no decision row in
          `docs/decisions.md`; read, not built or booted here), §28.1, §28.2 and §28.4 rule 2. **The linked kernel has a
          log ring and a trace ring, and its panic record carries their
          tails.** The "Gaps that stand" of the OB-073 entry above
          (`setUnattended` and `panicRecordTails` called by no source outside
          tests; the log tail being the bytes of the panic cause and the trace
          tail empty) are of before 8618.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "31275-31281")

        DocMarkdown(#"""
        `startObservation` (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Observation.swift:67`, called by the
            scheduler stage at `Scheduler.swift:339` once its clock exists)
            constructs `KernelLog` and `KernelTraceRings` on whole pages from
            the page allocator, reached through the direct map, and sets both
            unattended (`:84`), since no logger or trace service is composed.
            Timestamps are Monotonic (§28.1).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "31282-31287")

        DocMarkdown(#"""
        Sites: the stages log (`kernelLog`, `:98`; `Scheduler.swift:340`,
            `:360`, `:375`), a section 35 diagnostic is logged under its own
            category (`:105`; the panic path logs its cause at
            `Panic.swift:312`), every reschedule emits a context-switch event
            (`Scheduler.swift:229`) and the timer interrupt its entry and exit
            (`:267`, `:271`). §28.2 names no cost for a disabled class (§28.1 has "a
            disabled entry costs one compare" for the log): every class starts
            off, and only the
            observation-probe build (`TARWIN_KERNEL_OBSERVE_PROBE`) turns the
            two classes on, standing in for the trace service.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "31288-31297")

        DocMarkdown(#"""
        §28.4 rule 2: `ObservationTails` (`:131`) gives the capture the
            log and trace tails of the stopped machine
            (`Panic.swift:316`), and the kernel that boots after the reset
            parses the previous record's tails with `panicRecordTails` and
            publishes what they hold (`publishPreviousPanicTails`, `:160`;
            called at `Panic.swift:122`). `boot-check.sh <arch> <dir> -
            observe` passes when that kernel finds a log tail whose newest
            entry is the diagnostic the record names and a trace tail holding
            the run's context switches and timer interrupts.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "31298-31306")

        DocMarkdown(#"""
        **Gaps that stand.** The rings are written for the boot processor
            only (`cpu: 0` at every site). No logger service or trace service
            reads them, so §28.1's "Kernel log
            entries reach the logger service through a ring" and §28.2's "The
            trace service exports traces in the Perfetto trace format" have no
            reader on a target; `LogCallContext` still has no
            conformer in the image. Only two of §28.2's kernel trace events have a
            site (context switches and interrupts): "wake-ups", "system calls,
            page faults, block and network I/O, fence signals, power state
            changes" have none in the image. No firmware error store or dump target is composed,
            so the record is in RAM only (the README says so). The status
            stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "31307-31318")

        DocMarkdown(#"""
        Folded at 9032 (OB-075 to OB-077, the change of 8898; read), §28.3
          ("`PerformanceSession` objects give access to CPU performance
          counters: per thread or process for its owner, system-wide with the
          `Debug` resource"). The object and its four calls now exist over
          the native call context: `PerformanceSessionCalls`
          (`tarwin-trace/counters/session-kernel/Sources/TarwinCounterKernel/PerformanceSessionCalls.swift:31`)
          and `KernelCounterSpace` (`KernelCounterSpace.swift:57`), a fixed
          pool of pinned records. A thread session needs a Thread handle with
          `Inspect`, a process session a Process handle with `Manage`, a
          system session a handle with `Inspect` to the object registered as
          the `Debug` resource; `start`, `stop` and `read` answer only the
          creating process. A destroyed session is only queued by `destroy`
          and stopped by `settle` with no lock held.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "31320-31332")

        DocMarkdown(#"""
        Not in the specification, chosen by OB-075 and OB-076: which
            handle and right prove "its owner" (the specification names none),
            the rights of the session handle, the error set, and that a second
            call on a session being worked on is refused as `busy` rather than
            made to wait. No contradiction was found; no text was changed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "31333-31337")

        DocMarkdown(#"""
        **Gaps that stand.** `TarwinCounterKernel` is imported by no
            source outside its own package (searched every package and
            `tessera/build`), and `CounterCallMachine` has no conformer but
            the tests' host, so no kernel dispatches the four calls. OB-075 to
            OB-077 are rows of `tarwin-trace/decisions.md` only; §1.4 rule 1
            names `docs/decisions.md`. The section's sampling half (§28.3
            "Sampling records call chains from frame pointers and shadow
            stacks") is unchanged. The
            status stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "31338-31346")

        DocMarkdown(#"""
        Folded at 9247 (LT-040, the change of 9205; read), §28.3. The gap of
          the OB-075 entry above, "`TarwinCounterKernel` is imported by no
          source outside its own package", is closed for tests:
          `libtessera/Package.swift:28` takes the package and
          `libtessera/Tests/LibTesseraNativeTests/SessionKernel.swift` runs
          LibTessera's four `PerformanceSession` methods through `dispatchCall`
          into `PerformanceSessionCalls` over `KernelCounterSpace`, with the
          kernel's handle calls, object space, task space and sealed resource
          directory (`PerformanceSessionKernelTests.swift`, 13 tests). So the
          words LT-034 chose and the words the provider decodes are shown to
          be the same by a run, not by reading. **What stands:** the importer
          is a test target; `CounterCallMachine` still has no conformer in a
          kernel, each CPU's counter unit and the timer tick are the test's,
          and no kernel dispatches the four calls. The status stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "71")
            .docAttribute("audit-node-source-lines", "31347-31360")

        DocMarkdown(#"""
        Folded at 9598 (OB-078 to OB-082, the change of 9513; read,
          `TarwinDebugImageTests` run), §28.5 ("a kernel debugger stub speaking the GDB remote
          protocol"). The stub gained what a debugger needs beyond stopping:
          software breakpoints (`Z0` and `z0`, `DebugBreakpointTable`,
          `tarwin-trace/debug-image/Sources/TarwinDebugImage/Breakpoints.swift:11`;
          hardware breakpoints and watchpoints are answered as unsupported,
          OB-078); a memory view in which reads show the kernel's own bytes
          under a breakpoint and writes change the saved bytes (OB-079);
          a step of one processor while the others stay held
          (`DebugStopBoard.step`, `stepped` and `withdraw`,
          `StopAll.swift:194`, `:207`, `:218`; OB-080); the step itself by
          the trap flag on x64, by `PSTATE.SS` with `MDSCR_EL1.SS` on aarch64
          and by a temporary break at the computed successor on rv64, where
          `ebreak`, `sret` and `mret` are not stepped (`armStep`,
          `Step.swift:60`; OB-081); and the interrupt byte 0x03, which the
          transport reports as `interrupted` (`RemoteProtocol.swift:10`;
          OB-082). Section 28.5 names the protocol and not which of its
          packets a stub answers, so the rows are where that is chosen.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "72")
            .docAttribute("audit-node-source-lines", "31361-31378")

        DocMarkdown(#"""
        **What stands:** `DebugBreakpointTable` and `armStep` are named
            only by `tarwin-trace/debug-image` and its tests (`Breakpoints`,
            `Step` and `Transport`, 25 tests): no kernel composition and no
            case of the conformance guest sets a breakpoint or steps, so the
            evidence is the host's. The five rows are in
            `tarwin-trace/decisions.md` only; §1.4 rule 1 names
            `docs/decisions.md`. The status stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "73")
            .docAttribute("audit-node-source-lines", "31379-31385")

        DocMarkdown(#"""
        Folded at 11219 (OB-083 to OB-086, the change of 11157; read,
          the guest run not made here), §28.5. The mechanisms of the OB-078
          entry above now have target evidence in the same `trace.stop-all`
          case: on the aarch64, x64 and rv64 QEMU machines, with LLDB attached
          over a PCI serial port, a processor that executes a breakpoint stops
          the machine and owns the stub, one processor can be stepped while
          the others stay held, and the remote protocol's interrupt byte stops
          the machine while it runs (`conformance/check-stop-guest.sh`;
          `conformance/guest/Sources/GuestPlatform/DebugStop.swift`;
          `tarwin-trace/debug-image/Sources/TarwinDebugImage/StopAll.swift`,
          `Step.swift`). OB-085 records the target-specific parts: stepping at
          the kernel's exception level on aarch64, and instruction-cache or
          fence synchronization on the writing processor and the other harts.
          **What stands:** this is still the conformance guest's own
          composition over processors that count, not the linked kernel or its
          scheduler; the first processor polls the line and is not stepped;
          the stop interrupt is maskable on aarch64 and rv64; there is no
          network transport; and release-image exclusion is unproven. OB-083
          to OB-086 are rows of `tarwin-trace/decisions.md` only, while §1.4
          rule 1 names `docs/decisions.md`. The status stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "74")
            .docAttribute("audit-node-source-lines", "31387-31406")

        DocMarkdown(#"""
        Folded at 11264 (AA-066, the change of 11253; read, the probe not
          run here), §28.5. The aarch64 architecture package now has the
          register half the stub needs (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/KernelDebug.swift`):
          EL2-only kernel breakpoints and watchpoints within the machine's
          debug-register counts, monitor control with kernel debug exceptions
          enabled and user access to the debug channel refused, per-CPU
          application and reset, classification of a kernel debug trap beside
          the release image's panic disposition, and debugger writes to a
          stopped frame limited to x0–x30, an aligned stack pointer and
          program counter, NZCV, the step bit and, for a kernel frame, DAIF.
          `tarwin-arch-aarch64/tests/KernelDebugProbe/run.sh` is its target
          probe. **Gaps that stand:** nothing composes it with
          `tarwin-trace/debug-image` in the linked kernel, the probe is not in
          the host-suite registry entry set read here, and there is still no
          network transport or release-image exclusion evidence. The status
          stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "75")
            .docAttribute("audit-node-source-lines", "31408-31423")

        DocMarkdown(#"""
        Folded at 11387 (OB-087 of 11337 and AA-067 of 11377; read, probes
          not run), §28.2 and §28.5. The linked kernel image now emits wake-up
          trace records where its run queue accepts a wake
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Scheduler.swift:260`
          to `:308`): a same-processor wake names the running thread, while a
          cross-processor wake whose origin is not recorded and a timer expiry
          name no waker; `Observation.swift` enables the class in the observation
          probe and stores the wake count in the record tails. On aarch64,
          `ArmDebugProcessorSetFeatures.sessionFeatures`
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/KernelDebug.swift:98`)
          intersects breakpoint count, watchpoint count and the backward-compatible
          debug baseline across CPUs, failing closed for an empty machine or a CPU
          below the architecture baseline; the probe now uses that machine-wide
          value. **Gaps:** neither probe was run here, the wake counter is
          harness evidence rather than a debugger/client surface, and
          `sessionFeatures` has no user outside the architecture package's tests
          and probe, so no composed machine-wide debug session yet exists. The
          rest of §28's external trace, debugger and panic-wire gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "76")
            .docAttribute("audit-node-source-lines", "31425-31442")

        DocMarkdown(#"""
        Folded at 12129 (OB-088, the change of 12062; `userTraceEnable` tests
          run here, 3 passed), §28.2 and open
          question 36. `UserTraceEnableBitmap`
          (`tarwin-trace/Sources/TarwinTrace/UserTraceEnable.swift:41` to
          `:117`) is now the trace service's writing end of the shared
          category-enable bitmap: 8 to 16,384 power-of-two bytes, atomic 64-bit
          word publication, the canonical folded FNV-1a category hash, and a
          fixed `UInt16` reference count per bit so colliding categories remain
          enabled until the last disable. **Gaps:** no mechanism yet maps the
          bitmap into processes, no LibTessera reader uses it, and the
          per-thread/per-process ring ownership question of open question 36 is
          unanswered; the six trace system calls remain the only composed
          user-trace path. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "77")
            .docAttribute("audit-node-source-lines", "31444-31456")

        DocMarkdown(#"""
        Folded at 12654 (AA-067, the change of 12645; read, the probe not
          run), §28.5 with §5.1. `tarwin-arch-aarch64/tests/KernelDebugSMPProbe`
          now starts a second QEMU CPU through the production secondary entry,
          intersects the two processors' debug-feature decodes and runs one
          breakpoint and one watchpoint from a single replicated debug set on
          each CPU; `platform-tests.sh` wires it beside the one-CPU kernel-debug
          probe. This is real target-probe machinery for §28.5's replicated
          kernel-debug state rather than only per-CPU host mechanism. **Gaps:**
          it was not run here, it remains two QEMU CPUs rather than physical or
          larger SMP evidence, and no linked kernel debug image composes the
          support. The section's live-debug composition gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "78")
            .docAttribute("audit-node-source-lines", "31458-31468")

        DocMarkdown(#"""
        Folded at 12645 (request #13357; `KernelDebugSMPProbe` run here),
          §28.5. `tarwin-arch-aarch64/tests/KernelDebugSMPProbe/run.sh` starts a
          second QEMU CPU through `tarwin_aarch64_secondary_entry`, intersects the
          two CPUs' ID_AA64DFR0 evidence with
          `ArmDebugProcessorSetFeatures.sessionFeatures`, and runs one hardware
          breakpoint and one store watchpoint from a single replicated
          `ArmKernelDebugSet` first on CPU 1 and then on the boot CPU. Each trap
          arrives through that CPU's vectors and trap frame, the breakpoint report
          precedes its instruction and the watchpoint report precedes its store,
          and the matched instruction or access is stepped over; CPU 1 then goes
          through architectural CPU_OFF. **Gaps:** this is an architecture-package
          probe, not `tarwin-trace/debug-image` composed in the linked kernel;
          `KernelDebugSMPProbe` is not in the host-suite registry entry set read
          here; and network transport, release-image exclusion and physical-CPU
          evidence still stand. The status stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "79")
            .docAttribute("audit-node-source-lines", "31470-31484")

        DocMarkdown(#"""
        Folded at 15123 (the decision-only change of 14633; read), §28.4's
          evidence record rather than new implementation. OB-067 no longer says
          the UFS polled dump writer is untested against QEMU's `ufs` device; it
          now points at OB-068's target evidence, with controllers needing
          vendor link setup still unserved. The OB-068 implementation evidence
          itself was already folded at 5684 and stands; nothing in source or
          target behavior changed here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "80")
            .docAttribute("audit-node-source-lines", "31486-31492")

    }
}
