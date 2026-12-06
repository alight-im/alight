import DocKit

/// Specification audit for §16, Inter-process communication. Status: Mechanism.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 20021–20985.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§16 Inter-process communication — Mechanism", path: "tarwin/spec-audit/foundation/16-inter-process-communication")
enum SpecAudit16InterProcessCommunication {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Mechanism")
            .docAttribute("audit-status", "mechanism")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 20021–20985. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "20021-20985")
            .docAttribute("audit-source-sha256", "566a2971814f66a16fa2c2ac71f8dbeb957da730568aa32573a7e7ab32da7239")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16185; read, not run), §16.4. Large
          copy-on-write ring writes now follow the synchronous large-message capture
          boundary: preparation happens before pinning and entering the channel pair,
          commit consumes the capture exactly once, and operation finish releases it
          even after cancellation or refusal. The memory-manager composition carries
          memory serialization inside the transfer owner and around a whole
          `Port.enter` or polling-CPU drain while keeping the caller's park outside;
          serialization failure is internal failure rather than locking memory below
          IPC locks. Host composition evidence only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "20023-20031")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15913, 15927, 15935, 15985, 15997, 15998 and
          16125; read, not run), §16. Startup endpoint consumption is atomic in the
          boot service table, asynchronous ring calls route through a fixed table
          rather than ad hoc provider lookup, and large-message capture preparation is
          moved outside object locks and channel operations. Blocking IPC is proven to
          park outside memory serialization, persistent large-message precapture
          ownership is tested, and boot wiring now proves registry capacity and
          object-identity admission before startup writes. This narrows ordering and
          capture hazards in the mechanism. No booted channel population or
          cross-service throughput gate changed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "20033-20042")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15744; read, not run), §16.1 and
          §34.1. The hosted channel-message case now publishes the exact
          acceptance key `ipc.channel` rather than supplemental development
          evidence. It drives `TarwinIPCChannels`' production pair and queue
          over hosted memory: FIFO and byte backpressure, exact handle motion,
          admission validation, peer-close draining, signals and large-message
          behavior (`tarwin-arch-hosted/conformance/Sources/HostedConformance/ChannelMessageSuite.swift`).
          This is stronger mechanism evidence, but it remains hosted execution,
          not a target conformance pass. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "20044-20052")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15765, IP-100; read, not run),
          §16.1 and §16.4. A synchronous IPC operation that may park or donate
          its scheduling context now prepares its eligible outbound
          copy-on-write capture through `largeMessageWithPrecapture` before the
          operation. The prepared token is operation-scoped, is consumed exactly
          once by the first matching capture and is released after the operation
          if no send consumed it, so capture's memory-manager work does not run
          while the caller is parked or direct-switching
          (`tarwin-ipc/large/Sources/TarwinIPCLarge/Precapture.swift`). Host
          tests only; no linked-kernel IPC composition. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "20054-20063")

        DocMarkdown(#"""
        Folded at 15710 (the changes of 15636, 15666 and 15692; read, not
          run), §16.1 and §16.4. The large-message package gains the complete
          channel-call surface — `Channel.write`, `Channel.read`,
          `Channel.peek` and both forms of `Channel.call`, the write side
          deciding between the kernel-copy and copy-on-write paths, with
          capture geometry planning and capture teardown
          (`tarwin-ipc/large/Sources/TarwinIPCLarge/LargeIPCCalls.swift`,
          `CaptureGeometry.swift`). The boot-service name validator is now
          parity-covered against the wire contract
          (`tarwin-ipc/services/Tests/TarwinIPCServicesTests/BootNameParityTests.swift`),
          and the hosted conformance adds IPC and time cases (the §34 entry).
          Host evidence only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "20066-20077")

        DocMarkdown(#"""
        Folded at 15604 (the changes of 15582 and 15595; read, not run),
          §16.1 and §16.4. The hosted conformance registry gains the
          channel-message case: it drives `TarwinIPCChannels`' production pair
          and queue over hosted memory — FIFO and byte backpressure, exact
          handle motion, admission validation, peer-close draining, signals and
          the large-message copy-on-write boundary with a memory-manager-shaped
          snapshot owner
          (`tarwin-arch-hosted/conformance/Sources/HostedConformance/ChannelMessageSuite.swift`).
          In the boot-service package the strict memory safety markers of
          Swift's `-strict-memory-safety` checking now annotate the unsafe
          buffer uses of `BootWiring`, `EarlyServiceBoot` and `StartupWrite`,
          and `BootServiceNames` requires both end bytes of a service name to
          differ from `0x2E` in one condition
          (`tarwin-ipc/services/Sources/TarwinIPCServices/BootServiceNames.swift:36`).
          Host evidence only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "20079-20093")

        DocMarkdown(#"""
        Folded at 15557 (the change of 15547; read, not run), §16. Early
          service boot gains its chain driver: ordered startup outcomes and
          failures as closed enumerations
          (`tarwin-ipc/services/Sources/TarwinIPCServices/BootChain.swift:8` to
          `:48`), death attribution of a boot service
          (`BootServiceDeath.swift`) and cycle-exact wiring validation.
          Host-tested composition only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "20095-20101")

        DocMarkdown(#"""
        Folded at 15526 (the changes of 15425, 15451 and 15503; read, not
          run), §16.1. The new `tarwin-ipc/large` package composes the complete
          nonblocking channel byte path — `Channel.write`, `Channel.read` and
          `Channel.peek` with the write side's copy-on-write capture owner and
          the transfer-aware receive side sharing the memory serialization edge
          (`tarwin-ipc/large/Sources/TarwinIPCLarge/LargeChannelCalls.swift`) —
          deliberately separate from the blocking call path, so the memory
          mutex surrounds whole nonblocking invocations and never a park.
          15451 and 15503 make the direct-switch and scale benchmarks
          noise-robust in their batching and batch counts; that is §34
          measurement evidence, not new mechanism. Host tests only. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "20103-20114")

        DocMarkdown(#"""
        Folded at 15365 (the change of 15284, IP-095 to IP-097; read, not
          run), §16.4's bootstrap-service use. The boot-service package uses
          bounded fixed storage, generation-checked registration tokens, exact-name
          and reverse endpoint/process lookup without scans, wiring validation and
          one startup write carrying kernel-minted boot authority
          (`tarwin-ipc/services/Sources/TarwinIPCServices/BootServiceTable.swift:4`
          to `:68`; `EarlyServiceBoot.swift:100` to `:126`). It is strict boot IPC
          mechanism with benchmarks, but nothing in the linked kernel creates the
          table or boots services through it. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "20116-20124")

        DocMarkdown(#"""
        Folded at 15225 (the change of 15176; read, not run). The portable IPC
          modules are now held to strict memory safety under the kernel-profile
          gate described in §8: raw-pointer uses are explicit `unsafe` at their
          invariants, while types such as `ChannelPair` are marked `@safe`
          (`tarwin-ipc/Sources/TarwinIPCChannels/ChannelPair.swift:10`) and ring
          submission memory is bounded to nonescaping validated buffers
          (`tarwin-ipc/Sources/TarwinIPCObservers/RingChannels.swift:28` to
          `:43`). This improves the implementation discipline of §16 but adds no
          new IPC semantics and no composition beyond the existing host/kernel
          providers. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "20127-20136")

        DocMarkdown(#"""
        Folded at 14593 (the change of 14579; the focused ring-object test run
          here, 1 passed), §16.2 with §10.5 rule 2. `RingObjectTests` now drives
          event-pair waits submitted through a port ring: a user signal written
          on one end and `PEER_CLOSED` produced by that end's close complete in
          the ring through the other end, without a system call rearming either
          wait (`tarwin-ipc/kernel/Tests/TarwinIPCKernelTests/RingObjectTests.swift:128`
          to `:151`). This is stronger host evidence for the native ring object
          path only; the change is a test, and no linked-kernel port or event-pair
          composition changed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "20139-20147")

        DocMarkdown(#"""
        Folded at 14096 (the changes of 14006 and 14096; the observer storage
          read, `ChannelWireFuzzTests` run here, 3 passed): the observer-list
          storage conversion described in section 8 does not change the queueing,
          donation or cancellation semantics of §16.3 to §16.5. The new
          `channel-wire` malformed-input target (FZ-042) drives one production
          `ChannelQueue` with hostile writes, reads, validators, handle batches,
          copy-on-write captures and closures. Its independent oracle requires the
          §16.1 transport shape: an oversized batch moves nothing, a valid batch
          is all-or-nothing and moved handles are destroyed when the write fails,
          a short or rejected read consumes nothing, quotas and counts agree after
          every step, and every capture is released exactly once. This is strong
          host-package negative evidence, not a continuous three-architecture run
          and not a composed-kernel channel. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "20149-20161")

        DocMarkdown(#"""
        Folded at 13693 (the changes of 13671 and 13677; read, not run):
          `QueuedServiceWaits` and `PortCompletionWaits` join the memory-safe
          storage conversion of the IPC wait paths. The change does not alter the
          donation, queueing or completion semantics of §16.3/§16.4 and supplies no
          linked-kernel composition evidence. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "20163-20167")

        DocMarkdown(#"""
        Folded at 13568 (the changes of 13442, 13469, 13499, 13524 and 13552;
          read, not run): completion-port slots, ring-poll directory entries,
          service transactions, channel-call records and active service calls in
          `tarwin-ipc` now use pinned or explicitly memory-safe owner storage rather
          than unmanaged object lifetime. These changes remove a kernel-profile
          safety hazard in the mechanisms of §16.3 and §16.4; they add no composed
          port, service or direct-switch path to either kernel. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "20169-20175")

        DocMarkdown(#"""
        Folded at 13072 (the change of 13036; read, not run), §16.4 rule 3's
          per-thread message areas. `KernelServiceAreas.init`
          (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceContext.swift:145`)
          now proves the complete final byte and handle-name area at the caller's
          strides and enough transit storage before accepting the pinned buffers
          (`:150` to `:154`); strides smaller than one area are refused.
          `ServiceAreaTests` covers truncated final areas, overlapping byte and
          name areas, insufficient grants and exact coverage. This is memory-safety
          evidence for the no-copy layout IP-090 describes, not a new measured
          round trip and not proof that the composed kernel's control pages are
          already wired end to end.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "20177-20187")

        DocMarkdown(#"""
        §16.1: queue limit `tarwin-ipc/Sources/TarwinIPCChannels/ChannelQueue.swift:46`;
          copy-on-write transfer from 16 KiB `ChannelTransfers.swift:51`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "20188-20189")

        DocMarkdown(#"""
        §16.2: `tarwin-object/Sources/TarwinObject/EventEndpoints.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "20190-20190")

        DocMarkdown(#"""
        §16.3: `tarwin-ipc/Sources/TarwinIPCObservers/PortCalls.swift:9`.
          A thread blocked on a port raises the threads working on that port's
          asynchronous calls to its class (§12.2 rule 3) through
          `tarwin-ipc/Sources/TarwinIPCChannels/PortCompletionWaits.swift` (IP-051).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "20191-20194")

        DocMarkdown(#"""
        §16.4: 128 bytes and 4 handles in registers `DirectServiceCall.swift:19`.
          A request queued from a CPU other than the parked server's wakes it through
          `tarwin-ipc/Sources/TarwinIPCChannels/ServiceParking.swift` (IP-049).
          A queued blocking call raises the server that received it to the caller's
          class (§12.2 rule 3) through
          `tarwin-ipc/Sources/TarwinIPCChannels/QueuedServiceWaits.swift` (IP-050).
          §16.4.4 round trip: `tarwin-ipc/tests/TarwinIPCTests/DirectSwitchBenchmarkTests.swift`
          times it on the host through the production scheduler boundary and, apart
          from that, the IPC state machine alone (IP-052). Gap: no measurement on a
          reference device. The conformance guest's `ipc.call` case
          (`conformance/guest/Sources/GuestCases/SynchronousIPC.swift`) runs the
          direct switch, the donation and both size boundaries on QEMU machines.
          The asynchronous `Channel.call` system call is
          `tarwin-ipc/Sources/TarwinIPCObservers/AsyncChannelCalls.swift`, over the
          submission path ring records use (IP-054). The blocking form of the same
          call is `tarwin-ipc/Sources/TarwinIPCObservers/BlockingChannelCalls.swift`
          (a zero port word selects it; `ChannelCalls` registers both forms), over
          `tarwin-ipc/Sources/TarwinIPCChannels/BlockingChannelCall.swift`, which
          composes `ActiveServiceCalls.submitTracked`, `QueuedServiceWaits` and the
          reply's two ways back (IP-056). The native kernel's state for this path is
          `KernelServiceSpace` (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceSpace.swift`,
          IP-061 to IP-064): bindings made on the first receive or call, receive,
          call start, reply, deadlines, thread exit, and the teardown of a closed
          end across CPUs, over the production `BootstrapCPU`
          (`kernel/Tests/TarwinIPCKernelTests/ServiceSpaceTests.swift`). The kernel
          context of the three calls is `KernelServiceContext`
          (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceContext.swift`,
          IP-065 to IP-069): it conforms to `BlockingChannelCallCaller`,
          `ServiceReceiveContext` and `ServiceReplyContext`, and to the contexts of
          the channel and handle providers so that a close by any call tears down
          the bound services. A system call holds only its own process's handle
          table (process locks are one class,
          `tarwin-syscall/providers/Sources/TarwinCallKernel/LockClasses.swift:10`),
          so a message without handles switches directly and a message with
          handles takes the channel path (IP-065; superseded at 8221 by IP-080,
          see "Folded at 8240" at the end of this section: up to four handles
          now travel with the direct switch).
          `kernel/Tests/TarwinIPCKernelTests/ServiceContextTests.swift` runs the
          providers over it on the production `BootstrapCPU`: direct round trip on
          the caller's context, queued call with class inheritance, handles, large
          messages, a call inside one process, a receiver on another CPU, both
          closes and both deadlines; `ServiceContextBenchmarkTests.swift` measures
          the round trip with 16 and 8,192 other services bound. Gap: nothing in
          the kernel image implements `ServiceCallMachine` (IP-067: the context
          switch, the service notification interrupt, the timer's `expire`) or
          registers these providers, so the calls still do not run in a booted
          kernel, and the 0.6 µs figure of rule 4 is unmeasured on reference
          devices. LibTessera's wrapper is the `channelCall` overload
          without a port and `channelRequest` on top of it
          (`libtessera/Sources/LibTesseraNative/Channels.swift`, LT-021), run
          against `BlockingChannelCalls` in
          `libtessera/Tests/LibTesseraNativeTests/BlockingCallTests.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "20195-20246")

        DocMarkdown(#"""
        §16.5: `tarwin-ipc/Sources/TarwinIPC/ChannelCallTable.swift:32`; the
          guest's `ipc.cancel` and `ipc.peer-death` cases run it on QEMU machines.
          Since 2525 `tarwin-ipc/tests/TarwinIPCTests/ChannelCallTableModelTests.swift`
          runs random histories of replies, deadlines, cancellations and closes
          against a direct statement of "ends exactly once" (host evidence).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "20247-20251")

        DocMarkdown(#"""
        Re-read clause by clause at 2557. Present: §16.1 the 64 KiB and
          64-handle limits (`tarwin-ipc/Sources/TarwinIPC/ServiceCall.swift:106`,
          64 grant slots a message `ChannelQueue.swift:69`), `ShouldWait` on a full
          queue (`ChannelQueue.swift:136`), `WRITABLE` in the end's signal word
          (`ChannelPair.swift:372`); §16.2 `PEER_CLOSED` on the surviving end of an
          event pair (`tarwin-object/Sources/TarwinObject/EventEndpoints.swift:176`);
          §16.4 rule 2: the scheduler side of the direct switch is `BootstrapCPU`
          of `tarwin-sched`
          (`tarwin-ipc/Sources/TarwinIPCChannels/SchedulerBridge.swift:9`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "20252-20260")

        DocMarkdown(#"""
        **Gap, §16.1 ("for messages of 16 KiB or more whose buffers are
          page-aligned, transfers the pages copy-on-write"):** the queue side is
          there (`channelCopyOnWriteEligible` `ChannelTransfers.swift:50`,
          `ChannelPair.sendCopyOnWrite` `ChannelPair.swift:244`), and it captures
          and releases pages through `ChannelPageTransfers`
          (`ChannelTransfers.swift:21`). Every conformer in the sources refuses:
          `NoChannelPageTransfers` (`ChannelQueue.swift:7`),
          `NoServicePageTransfers` (`ServiceQueued.swift:7`) and
          `ChannelWriteNoPageTransfers`
          (`tarwin-syscall/channel-calls/Sources/TarwinChannelCalls/Write.swift:23`,
          whose comment says it "is not a conforming production transfer owner").
          `tarwin-mm` has no capture of a user range for a channel. So every
          message is copied; the conformers that capture are in tests.
          Narrowed at 2656 (MM-196, MM-197): `tarwin-mm/calls` has the capture
          (`Sources/TarwinMMCalls/MessageCapture.swift`, `MemoryMessageCaptures`;
          a copy-on-write slice where the message lies in one readable mapping of
          an anonymous object, a copy otherwise) and a `ChannelPageTransfers`
          conformer over it
          (`Sources/TarwinMMChannelTransfers/MemoryChannelTransfers.swift`), and a
          snapshot is taken only after `revokeWritableTranslations`
          (`MemoryCalls.swift:89`, called at `:377`, `:708` and
          `MessageCapture.swift:68`). **Gap that stands:** no source outside
          `tarwin-mm/calls` and its tests names `MemoryChannelTransfers` or
          `MemoryMessageCaptures`; the only transfer owner a source hands the
          channel write call is `ChannelWriteNoPageTransfers`
          (`tarwin-syscall/tests/ExecutionProbe/Probe.swift:188`), so every
          message is still copied. The
          only conformer of `revokeWritableTranslations` outside tests is the
          protocol's default, which revokes nothing.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "20261-20289")

        DocMarkdown(#"""
        **Gap, §16.1 ("default 1,024 messages"):** `ChannelQueue.defaultMessages`
          (`ChannelQueue.swift:45`) is read by the conformance guest and by tests
          only. The queue's depth is whatever storage its creator passes, and the
          one creator outside tests and the guest is the hosted kernel, with 8
          messages and 64 KiB a direction
          (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Calls.swift:150`). No
          kernel composition creates a channel (`ChannelCreateContext`, §10).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "20290-20296")

        DocMarkdown(#"""
        At 2593 (IP-057, landed at 2582): `tarwin-ipc/kernel` holds the native
          kernel's channel objects, a fixed pool in storage its creator supplies
          (`Sources/TarwinIPCKernel/KernelChannelSpace.swift`), joined to the
          call context by `KernelChannelContext` (`KernelChannelContext.swift:34`).
          The two gaps above stand as written: the pool's queue depth is still a
          parameter of its creator (`KernelChannelSpace.swift:135`, any count up
          to `ChannelQueue.maxMessages`), the context is generic over the page
          transfers, and both are constructed only in the package's tests, there
          with `ChannelWriteNoPageTransfers`
          (`kernel/Tests/TarwinIPCKernelTests/ChannelSpaceTests.swift:16`).
          Appendix A.4: indices wrap as TW-033 defines (IP-059, which withdraws
          IP-044; see §37).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "20297-20308")

        DocMarkdown(#"""
        At 2642 (IP-058, landed at 2597; lines of 2642), §16.3: `tarwin-ipc/kernel` now also
          holds the native kernel's completion ports, a fixed pool in storage its
          creator supplies (`Sources/TarwinIPCKernel/KernelPortSpace.swift:69`),
          joined to the port call providers by `KernelPortContext`
          (`KernelPortContext.swift:135`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "20309-20313")

        DocMarkdown(#"""
        "Any thread may wait on a port; waiting threads form a work pool,
            woken one per completion": a sleeper in `Port.wait` is queued under
            the port's koid (`KernelPortWaiter`, `KernelPortContext.swift:399`),
            each completion wakes exactly one (`wakeOne`, `:109`), and a
            woken thread that takes nothing passes its wake on (`passWake`,
            `:447`, called from
            `tarwin-ipc/Sources/TarwinIPCObservers/PortWaitCalls.swift`).
            Tests: `testEachCompletionWakesOneSleeper`,
            `testASleepingWaitReturnsThePostedCompletion`,
            `testThreadsShareAPortConcurrently`
            (`kernel/Tests/TarwinIPCKernelTests/PortSpaceTests.swift:178`, `:160`,
            `:282`); the cost per port does not grow with the number open
            (`PortSpaceBenchmarkTests.swift:63`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "20314-20326")

        DocMarkdown(#"""
        "optionally with rings (section 10.5)": at 2604 the context had no
            `createRingPort` and a ring-backed port answered `Unsupported`
            (IP-058). Closed at 2631 (IP-060): `KernelPortContext.createRingPort`
            (`KernelPortContext.swift:255`); see §10.5 for what remains.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "20327-20330")

        DocMarkdown(#"""
        **Gap (composition):** the port space, context and waiter are
            constructed only in the package's tests
            (`kernel/Tests/TarwinIPCKernelTests/Host.swift`); nothing under
            `tessera/build/tarwin-kernel` names them, so no kernel has a port.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "20331-20334")

        DocMarkdown(#"""
        `KernelPortContext.swift:392`'s comment and IP-058's rationale cite
            "§16.2" for ports; §16.2 is "Events" and ports are §16.3. The
            citation is in files this audit does not own.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "20335-20337")

        DocMarkdown(#"""
        Folded at 3525 (IP-070 with the revised IP-063, the change of 3064;
          read, tests not run). §16.1 with §32 ("CPUs | 4,096"): the directory
          of parked receivers and of donated calls
          (`tarwin-ipc/Sources/TarwinIPCChannels/ServiceParking.swift`) and the
          per-CPU registry (`ServiceWaiters.swift`) keep one leader a service
          with its other CPUs and receivers on peer links, and a teardown is
          passed from one holding CPU to the next
          (`ServiceParking.holder(service:except:)`, `:116`) instead of being
          addressed by a 64-bit mask of CPUs. `KernelServiceSpace`
          (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceSpace.swift:137`)
          now takes any count of CPUs its storage is sized for, so the
          synchronous call path no longer stops at 64 CPUs, and a service
          served on many CPUs no longer lengthens the bucket chain its
          neighbours search. The composition gap above stands: the service
          space is constructed only in the package's tests.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "20338-20352")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 4400 (last at 2557).
          The citations above moved: the queue's default and largest depth are
          `ChannelQueue.swift:45` and `:46`, `ShouldWait` `:137` and `:206`,
          `WRITABLE` in the end's signal word `ChannelPair.swift:395`,
          `sendCopyOnWrite` `:267`, the 16 KiB threshold
          `ChannelTransfers.swift:53`. The mechanisms are as recorded. What the
          re-read adds is who runs them.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "20354-20360")

        DocMarkdown(#"""
        **Gap (composition), all of §16:** the linked kernel
            (`tessera/build/tarwin-kernel`) compiles `TarwinIPC`,
            `TarwinIPCChannels`, `TarwinChannelCalls` and `TarwinIPCObservers`
            (`build-kernel.sh:121` to `:124`) and no file under its `Sources`
            imports one of them. `tarwin-ipc/kernel` (`TarwinIPCKernel`: the
            channel, port, service and timer spaces and their contexts) and
            `tarwin-syscall/providers/Sources/TarwinCallKernel` (the kernel
            call context they are built on) are not in the build's module list
            at all. No source outside the tests constructs a
            `KernelChannelSpace`, `KernelPortSpace`, `KernelServiceSpace` or
            `KernelTimerSpace`, and no source outside the tests conforms to
            `PortCallMachine` (`kernel/Sources/TarwinIPCKernel/KernelPortContext.swift:31`),
            `ServiceCallMachine` (`KernelServiceContext.swift:36`) or
            `TimerCallMachine` (`KernelTimerContext.swift:10`). With §10's
            finding of 4254 (the exception dispatch panics on a system call) no
            booted kernel has a channel, an event, a port or a service. The one
            kernel that runs any of §16 is the hosted one, and the conformance
            guest runs the portable state machines on QEMU machines without a
            system call.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "20361-20379")

        DocMarkdown(#"""
        §16.1 ("moves the handles, with their rights, out of the sender's
            table"): `moveForChannel`, called from the queue's send and from the
            direct path (`DirectServiceCall.swift:40`). Present.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "20380-20382")

        DocMarkdown(#"""
        §16.1 ("default 1,024 messages"): unchanged. The hosted kernel still
            gives a direction 8 messages and 64 KiB of bytes
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Calls.swift:150`
            to `:154`), so one message of the largest size the same sentence
            allows fills a direction; `KernelChannelSpace` takes the depth from
            its creator (`KernelChannelSpace.swift:124`, `:135`), and
            `defaultMessages` is read only by
            `conformance/guest/Sources/GuestCases/Limits.swift:269`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "20383-20390")

        DocMarkdown(#"""
        §16.1 (copy-on-write from 16 KiB): unchanged since 2656. Every
            transfer owner a source hands a channel refuses
            (`NoChannelPageTransfers`, `ChannelQueue.swift:7`, used at `:262`
            and `:374`; `NoServicePageTransfers`, `ServiceQueued.swift:7`, used
            at `:83` and `BlockingChannelCall.swift:234`;
            `ChannelWriteNoPageTransfers`,
            `tarwin-syscall/channel-calls/Sources/TarwinChannelCalls/Write.swift:23`),
            and nothing outside `tarwin-mm/calls` names
            `MemoryChannelTransfers`. A request or a reply of a synchronous call
            that takes the channel path is therefore always copied, whatever its
            size and alignment.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "20391-20401")

        DocMarkdown(#"""
        §16.2: `Event.create` and `EventPair.create` are `EventCalls`
            (`tarwin-syscall/providers/Sources/TarwinObjectCalls/EventCalls.swift:22`)
            over `EventNamespace`, which the kernel call context
            (`tarwin-syscall/providers/Sources/TarwinCallKernel/CallContext.swift:257`)
            and the hosted kernel (`Calls.swift:25`) implement; `PEER_CLOSED` on
            the survivor is `EventEndpoints.swift:176`, from `closeEnd` (`:162`).
            Present as mechanism; the composition gap above applies.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "20402-20408")

        DocMarkdown(#"""
        §16.4 rule 1 ("A `Service` object is bound to the server end of a
            channel"): no call creates or binds a Service and no handle names
            one. `Service.receive` and `Service.reply` take the channel handle
            (`libtessera/Sources/LibTesseraNative/Channels.swift:161`, `:181`);
            the kernel makes an object of type 28 itself, with no rights, at the
            first receive or the first blocking call on an end
            (`tarwin-ipc/Sources/TarwinIPCChannels/ServiceBindings.swift:135`,
            IP-062). §9.2's row "28 | `Service` | The server side of synchronous
            calls on a channel" is then an object no process can hold, wait on
            or close. The specification says a Service "is bound" without a
            call that binds it, so this is recorded as a choice (IP-062) and
            not as a gap; open question 28.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "20409-20420")

        DocMarkdown(#"""
        §16.4 rule 3 ("travel in registers and a per-thread message area,
            with no copy through kernel buffers"): the portable direct path
            writes from the sender's buffer into a `ServiceArea` its caller
            names (`DirectServiceCall.swift:28`). In the native kernel that
            area is kernel memory: `KernelServiceAreas`
            (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceContext.swift:90`),
            128 bytes and four names a thread slot, written while the
            destination thread is switched out and copied to its user buffer
            when it runs again (IP-068, "a switch never writes through the
            memory of a process that is not the one running", `:85` to `:89`).
            A direct message is therefore copied twice, once into kernel memory
            and once out, where the clause has none through kernel buffers; the
            calls take the addresses of user buffers
            (`libtessera/Sources/LibTesseraNative/Channels.swift:120` to `:126`)
            and carry no message bytes in registers. **Gap** against the clause as
            written; whether the area is user memory the kernel maps for the
            purpose, and how a thread names it, the specification does not say
            (open question 28).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "20421-20438")

        DocMarkdown(#"""
        §16.4 rule 4: no measurement on a reference device, as before; the
            host figures are `DirectSwitchBenchmarkTests` and
            `ServiceContextBenchmarkTests`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "20439-20441")

        DocMarkdown(#"""
        **Gap, §16.4 rule 5 ("LibTessera's RIDL channel transport chooses
            it automatically for request–reply calls"):** the transport is
            `channelRequest`
            (`libtessera/Sources/LibTesseraNative/Channels.swift:133`: one
            blocking `Channel.call`, the reply checked against the request's
            ordinal and transaction). It has no caller outside
            `libtessera/Tests/LibTesseraNativeTests/BlockingCallTests.swift`,
            and no package under `tessera-packages/` generates a RIDL client, so
            nothing chooses it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "20442-20450")

        DocMarkdown(#"""
        §16.5: the call table (`tarwin-ipc/Sources/TarwinIPC/ChannelCallTable.swift`:
            `expire` `:22`, `reply` `:35`, `takePeerClosed` `:310`) and, in the
            native kernel, `KernelServiceSpace.endpointClosed` passed as the
            `closed:` callback of every closing call (IP-066). The deadline of
            a blocked caller is `ServiceCallMachine.onCPU(deadline:)`, which no
            machine implements (above).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "20451-20456")

        DocMarkdown(#"""
        §10.5 rule 2 with §9.6 and §17.2 at 4942 (IP-074, folded at 4943;
          read, tests not run). Of what the 4111 entry of section 9 quotes the
          package's README as not done ("signal waits submitted through a
          port's ring, cancellation when the name an observer was armed through
          is closed, and timer objects"), the first is done and the third was
          IP-073: `KernelRingSignals`
          (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelRingObjects.swift:28`,
          `waitSignal` `:44`) and `KernelRingTimers` (`:121`, `setTimer`
          `:141`) are the two halves of a machine's `PortRingBackend`
          (`tarwin-ipc/Sources/TarwinIPCObservers/RingExecution.swift:91`). A
          wait or a timer armed through the ring is an observer of
          `KernelObserverSpace` or an arming of `KernelTimerSpace` like one a
          system call arms and completes on the ring's own port (IP-013). A
          turn holds the handle table and the port, which are ordered after an
          observer list and a timer shard, so it takes those without waiting;
          when it cannot, the backend answers `busy`, the record stays in the
          submission ring and the port gets another turn. Unstated by §10.5
          and decided by IP-074: that order, and that a timer armed on another
          port is withdrawn and completed as Cancelled by the next `settle`
          before the turn after arms it. Tests
          `kernel/Tests/TarwinIPCKernelTests/RingObjectTests.swift`; benchmark
          `RingObjectBenchmarkTests.swift` (16 against 16,384 other observed
          objects and armed timers). **Gaps that stand:** no source outside
          the package and its tests names `KernelRingSignals` or
          `KernelRingTimers`, and no source outside the tests conforms to
          `PortCallMachine`, whose `RingBackend`
          (`KernelPortContext.swift:35`) would be built from them; the
          composition gap of the 4400 re-read above is unchanged
          (`TarwinIPCKernel` is not in the linked kernel's module list).
          Cancellation when the name an observer was armed through closes is
          still listed as not covered (IP-072).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "20458-20488")

        DocMarkdown(#"""
        §10.5 rule 2 with §16.1 at 5955 (IP-076, landed at 5905; read,
          `TarwinIPCKernelTests.RingChannelTests` and
          `RingChannelBenchmarkTests` run in `tarwin-ipc/kernel`, 10 tests
          passed). "LibTessera writes operations (I/O, timers, waits, channel
          operations) to the submission ring. The kernel consumes them when a
          thread calls `Port.enter`": `Channel.write` and `Channel.read`
          records now have a native carrier, `KernelRingPortContext`
          (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelRingChannels.swift:180`,
          a `PortEnterCaller` at `:488`). Its turn's work,
          `KernelRingChannelWork` (`:65`, `capture` `:86`), checks the handle,
          its type and its right (§9.3.2) under the table's lock, reserves the
          completion and parks the operands with it
          (`tarwin-ipc/Sources/TarwinIPC/CompletionPort.swift:447`,
          `deferWork`); a record refused there completes in the turn. After
          the turn's locks are dropped the entering thread drains the port
          (`drain`, `KernelRingChannels.swift:206`; one drainer, oldest first,
          `CompletionPort.swift:472`), pinning user memory through the
          `ChannelUserInput` and `ChannelUserOutput` the calls use, and each
          operation is carried out under the handle table, the pair and the
          port only if still live (`finish` `:241`, `isLive`
          `CompletionPort.swift:498`); a cancelled one completes as Cancelled
          and is not carried out. What §16.1 and 16-libtessera.md section 10
          give the calls is what the completions carry: the limits of 64 KiB
          and 64 handles (`write` `:279`, OutOfRange), ShouldWait for a full
          or an empty queue, PeerClosed, and for BufferTooSmall the bytes
          needed in the detail word (`read` `:402`). §10.5 rule 3, "in
          completion order per object", follows from the single drainer
          (`testABatchKeepsTheOrderOfItsSubmissions`,
          `testConcurrentEntersCarryOutEachOperationOnce`). Unstated by §10.5
          and decided by IP-076: that a turn parks rather than carries out,
          that a batch of channel operations is bounded by the port's
          capacity with the rest left in the ring, and that a caller that may
          not sleep takes its turn again after draining. Benchmarks
          `RingChannelBenchmarkTests` and
          `tests/TarwinIPCTests/PortDeferredWorkTests.swift` (16 against
          16,384 other channels, ports and pending operations). **Gaps that
          stand:**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "20490-20526")

        DocMarkdown(#"""
        No source outside `tarwin-ipc/kernel` and its tests names
            `KernelRingPortContext` or `KernelRingChannelWork`; `PortEnterCalls`
            is built over it only in the README (`tarwin-ipc/README.md:315`)
            and in `RingChannelTests.swift:61`. `TarwinIPCKernel` is not in
            the linked kernel's module list
            (`tessera/build/tarwin-kernel/build-kernel.sh:135`–`138` lists
            `TarwinIPC`, `TarwinIPCChannels` and `TarwinIPCObservers` only),
            and `PortCallMachine` is conformed to by tests and the libtessera
            target probe alone (`libtessera/Tests/TargetProbe/Kernel.swift:282`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "20527-20535")

        DocMarkdown(#"""
        `Channel.call` records (`PortSubmissions.swift:84`, completion
            kind 10) are not parked: the work hands them to the machine's
            backend (`RingExecution.swift:288`, `callChannel`), and nothing in
            `tarwin-ipc/kernel/Sources` implements `callChannel`. §10.5 rule
            2's "channel operations" are, natively, the write and the read.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "20536-20540")

        DocMarkdown(#"""
        "or continuously when the port belongs to a process with a
            dedicated polling CPU": the parked operations are drained only
            from `withPort`, that is from `Port.enter`
            (`KernelRingChannels.swift:535`). `ringPollPass`
            (`Sources/TarwinIPCObservers/RingPolling.swift:71`) takes turns
            through a `RingPollMachine`. The native one, `KernelRingPoller`
            (`kernel/Sources/TarwinIPCKernel/KernelRingPolling.swift`, IP-084),
            takes its turns with `CorePortRingWork` and is for a kernel without
            ring channel operations. `KernelRingChannelPoller` (same file) parks
            channel writes, reads and joined calls with `KernelRingChannelWork`
            and drains the port after every turn through the service's
            `KernelRingPortContext`, which the composition builds on the polling
            thread (`RingPollChannels`); `KernelRingChannelPollingTests`
            (`kernel/Tests/TarwinIPCKernelTests/RingPollingTests.swift`) covers
            writes, reads, handles, a call's reply and a revoked grant.
            **Gap:** no composition conforms to `RingPollChannels`, so nothing yet
            supplies user memory that reaches a service's address space from the
            polling thread.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "20541-20558")

        DocMarkdown(#"""
        A parked operation cancelled through `Port.cancel`, by the close of
            the name it was submitted on, or dropped with its port is covered by
            `RingChannelCancelTests`
            (`kernel/Tests/TarwinIPCKernelTests/RingChannelCancelTests.swift`,
            four tests), which stop a `Port.enter` between its turn and its
            drain; on the queue alone by
            `PortDeferredWorkTests.testCancelledWorkIsNotCarriedOut`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "20559-20565")

        DocMarkdown(#"""
        Folded at 6370 (IP-077, the change of 6201; read, `CallSpaceTests`
          run: 10 passed), §16.5 with §10.5's `callChannel`. The gap the
          IP-076 entry above records ("`Channel.call` records … are not
          parked") has its store: `KernelCallSpace`
          (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelCallSpace.swift:54`)
          holds a fixed pool of `ChannelCallTable`s bound one per channel end,
          with a heap keyed by each table's earliest deadline (`nextDeadline`,
          `:133`); `begin` (`:263`), `activate` (`:291`), `abandon` (`:301`),
          `match` (`:319`), `cancel` (`:331`), `takeExpired` (`:340`),
          `takeClosed` (`:350`) and `expire(now:limit:ended:)` (`:367`) are the
          operations a call path needs. **Gap that stands:** the space is named
          only by its own tests (`CallSpaceTests.swift`,
          `CallSpaceBenchmarkTests.swift`); nothing in
          `tarwin-ipc/kernel/Sources` implements `callChannel` over it, no
          timer path calls `expire`, and `TarwinIPCKernel` is still not in the
          linked kernel's module list
          (`tessera/build/tarwin-kernel/build-kernel.sh:111`–`:157`). §16.5's
          "the caller blocks until the matching reply, the deadline, or the
          peer's closure" is therefore still not something a thread of a kernel
          does.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "20566-20585")

        DocMarkdown(#"""
        Folded at 7069 (IP-078, the change of 6986; read, tests not run),
          §16.5 ("fails pending calls with `PeerClosed`. A caller's deadline
          expiring cancels its call; the server's reply to a cancelled call is
          discarded") with §10.5's `callChannel`. The first half of the gap
          of the IP-077 entry above ("nothing in `tarwin-ipc/kernel/Sources`
          implements `callChannel` over it, no timer path calls `expire`") is
          **closed in the package.**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "20587-20593")

        DocMarkdown(#"""
        `KernelCallRouting`
            (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelCallRouting.swift:45`)
            joins a channel pair's operations to `KernelCallSpace`: what ends
            a call (its reply, a peer close, a passed deadline, a
            cancellation) is parked on the call's completion port as deferred
            work, and a thread of the calling process that enters the port
            carries it out, copying the reply into the buffers the call named.
            A ring port context takes the routing with `join(_:)`
            (`KernelRingCalls.swift:56`); its `callChannel(words:)` (`:508`)
            is the asynchronous system call and the `channelCall` record of a
            submission ring, and `expireCalls(limit:)` (`:72`) is what a timer
            path calls when `ChannelCallMachine.callDeadlineChanged` (`:21`)
            told it of an earlier deadline.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "20594-20606")

        DocMarkdown(#"""
        Tests: `AsyncCallTests` (16 tests: reply, wake of a sleeper,
            handles in a reply, a reply too large, matching by transaction,
            deadline, cancellation, close of the name and of the peer, the
            ring path, another process on the same port) and
            `AsyncCallBenchmarkTests` (a call costs the same however many
            others are outstanding). They are in the registry's `ipc.kernel`
            entry through its filter.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "20607-20613")

        DocMarkdown(#"""
        IP-078 decides what the specification leaves open: which thread
            copies the reply (one of the calling process, on entering the
            port), and that a reply the call's buffers cannot hold fails the
            call with `BufferTooSmall` and is destroyed. Its row cites "§16.4
            rule 2 says the reply arrives as a completion"; that sentence is
            LibTessera's, not Tarwin §16.4 rule 2, which describes only the
            direct switch of a synchronous call. Tarwin's own words for the
            asynchronous form are §10.5's and §16.5's. Not a defect of the
            specification; the row's citation is its writer's.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "20614-20622")

        DocMarkdown(#"""
        **Gaps that stand.** `ChannelCallMachine` has one conformer, in
            the tests (`kernel/Tests/TarwinIPCKernelTests/Host.swift:374`),
            and `expireCalls` is called only by `AsyncCallTests`: no kernel
            timer calls it. `TarwinIPCKernel` is still not in the linked
            kernel's module list (`tessera/build/tarwin-kernel/build-kernel.sh`)
            nor in the conformance guest's, so §16.5 is still not something a
            thread of a kernel does.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "20623-20629")

        DocMarkdown(#"""
        Folded at 7724 (IP-079, the change of 7622; read, tests not run),
          §13.13 ("the kernel memory charged to it (page tables, handles,
          objects, IPC buffers)") and §14.5 ("Kernel memory is charged to the
          job on whose behalf it is allocated"): a queued channel message's
          copied bytes are counted against the process that wrote it.
          `ChannelBufferAccounts`
          (`tarwin-ipc/Sources/TarwinIPCChannels/ChannelBufferAccounts.swift:28`)
          holds one account per process slot, named by a stamp of slot and
          generation (`open` `:93`, `close` `:108`, `bytes` `:118`); a queue
          charges on enqueue and records the stamp beside the message
          (`ChannelQueue.swift:196`), and gives the bytes back when the
          message leaves. Handle slots and copy-on-write pages (§16.1,
          messages of 16 KiB and more) are not counted here. Tests: 8 in
          `tests/TarwinIPCTests/ChannelBufferAccountTests.swift`, 6 in
          `kernel/Tests/TarwinIPCKernelTests/ChannelBufferTests.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "20631-20645")

        DocMarkdown(#"""
        **Standing:** `KernelChannelSpace.accounts` is optional and
            defaults to nil (`KernelChannelSpace.swift:87`, `:137`), and no
            source outside tests constructs a `ChannelBufferAccounts`. IP-079
            says "The composition adds `bytes(stamp)` to the `kernelBytes` of
            the memory manager's footprint"; no composition does, so no
            footprint a kernel reports includes these bytes yet.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "20646-20651")

        DocMarkdown(#"""
        The account is per process; §14.5's charge is to the job. It
            reaches the job only through the footprint sum of §13.13, which
            is the reading IP-079 takes. A write is never refused for its
            writer's footprint (the limit acts through jetsam), which the
            specification permits: §14.5 does not say an allocation fails at
            a job's limit.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "20652-20657")

        DocMarkdown(#"""
        Folded at 8240 (IP-080, the change of 8221; read, tests run), §16.4
          rule 3 ("Messages of up to 128 bytes and 4 handles travel in
          registers and a per-thread message area, with no copy through kernel
          buffers"). Until this change the native kernel's context sent every
          message that carried a handle through the channel's queue (IP-065),
          so the handle half of rule 3 was not met there.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "20659-20664")

        DocMarkdown(#"""
        `ServiceArea.transit`
            (`tarwin-ipc/Sources/TarwinIPCChannels/DirectServiceCall.swift:86`)
            is storage for four `ObjectGrant`s per thread slot, held by
            `KernelServiceAreas`
            (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceContext.swift:102`,
            `grants(_:)` `:135`). `deliver` (`DirectServiceCall.swift:28`),
            when the receiver's table is not locked, moves the handles out of
            the sender's table into that storage (`:53` to `:68`); the capability
            itself waits there, never a name. The thread the area belongs to
            installs them in its own process's table, all or none
            (`ServiceTransit.install`, `:117`; `takeArea`,
            `KernelServiceContext.swift:743`), and a reply's handles are
            installed the same way by the caller (`:527` to `:540`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "20665-20677")

        DocMarkdown(#"""
        Not in the specification, chosen by IP-080 and recorded here: what
            happens when the receiving table has no room. §16.4 names no such
            case. A `Channel.call` whose reply's handles do not fit fails with
            `TooManyHandles` and the handles are closed. A `Service.receive`
            fails with `TooManyHandles` and the request stays in the thread's
            area (the thread keeps a reference to the end, `:773` to `:781`)
            for that thread's next `Service.receive` on the same end;
            meanwhile its `Service.receive` on another end or its
            `Channel.call` fails with `BadState` (`:398`, `:426`). A retained
            request whose call is no longer being served is dropped with its
            handles by the thread's next call (`owesRequest`, `:793`), a call
            that ends before its caller took a direct reply closes the reply's
            handles (`:605` to `:609`), and `KernelServiceAreas.discard(slot:retire:)`
            (`:147`) closes what a thread that ended left.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "20678-20691")

        DocMarkdown(#"""
        Run here: `ServiceTransitTests` (3 passed),
            `ServiceContextTests` (16 passed: one and four handles with the
            direct switch, a full table on either side, a retained request
            whose call ended, discard) and `ServiceContextBenchmarkTests` (2
            passed: the round trip with and without a handle, 16 against 8,192
            bound services). `check-embedded.sh` was not run.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "20692-20697")

        DocMarkdown(#"""
        **Standing:** no source outside `tarwin-ipc` names
            `KernelServiceAreas`, `ServiceTransit` or `discard(slot:` (searched
            every package), so no kernel calls `discard` when a thread ends,
            and the gap above is unchanged: nothing in the kernel image
            implements `ServiceCallMachine` or registers these providers. The
            rule is met by the mechanism, in no booted kernel. The section
            stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "20698-20704")

        DocMarkdown(#"""
        Folded at 9032 (AC-043, the change of 8665, and IP-081, the change
          of 8848; read), §16.1 and §16.4 rule 4 ("Round trip of a 64-byte call and reply
          between two processes on one CPU").
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "20706-20708")

        DocMarkdown(#"""
        AC-043: the conformance guest's System calls suite now composes
            `Channel.create`, `write`, `read` and `peek` over
            `KernelChannelContext` and a `KernelChannelSpace` of the image
            (`conformance/guest/Sources/GuestCases/Syscalls.swift`;
            `conformance/syscall-boundary.tsv:3` to `:6` are `valid-index`
            rows for the four). **What it does not cover:** the image has no
            memory manager under its user block, so every message is copied
            (`ChannelWriteNoPageTransfers`) and no page is transferred there; `Channel.call`, `Service.receive` and
            `Service.reply` stay `not-composed`, because the case's
            one-processor recording machine has no direct switch.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "20709-20718")

        DocMarkdown(#"""
        IP-081: `TarwinIPCRoundTrip`
            (`tarwin-ipc/Sources/TarwinIPCRoundTrip/RoundTrip.swift:135`) is
            the §34.2 "IPC round trip" workload, a 64-byte
            `Channel.call`/`Service.reply` between two processes pinned to
            one CPU (§16.4 rule 4), and `tarwin-ipc/linux/ping-pong.c` with
            `linux/run.sh` its Linux pipe, Unix-socket and futex comparator.
            A trial with a wrong answer has no value. Section 34 has what
            this does and does not gate.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "20719-20726")

        DocMarkdown(#"""
        Folded at 9247 (IP-082, the change of 9241; read), §16.4 rules 1 and
          2 ("Server threads wait in `Service.receive`"; "`Service.reply`
          switches directly back"). `Service.reply` (private call 65546) has a
          waiting form, selected by bit 63 of its sixth word, that replies and
          waits for the next request in one system call (`ServiceReplyWait`,
          `tarwin-ipc/Sources/TarwinIPCObservers/ServiceCalls.swift:237`;
          decoded at `:282`; `ServiceReplyContext.replyAndReceive`, `:140`;
          the kernel context's, `tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceContext.swift:990`).
          Below the call, `DirectSwitchCPU.replyAndWait`
          (`tarwin-ipc/Sources/TarwinIPCChannels/DirectSwitch.swift:87`) lets a
          scheduler leave the server parked as a receiver of the same service,
          so the next call switches to it without the server having run.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "20727-20738")

        DocMarkdown(#"""
        Not in the specification, chosen by IP-082: the form itself. §16.4
            gives a server two calls and none that does both; the choice adds
            no call number, keeps the two calls as they were, and fails only
            when nothing was replied. It contradicts no rule: rule 2's direct
            switch back is unchanged, and what the form adds is that the
            server is waiting again when rule 2's next caller arrives. The
            words of the call are LibTessera.md's to carry (the sixth word's
            bit 63 and the packed capacities); no text of Tarwin.md was
            changed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "20739-20747")

        DocMarkdown(#"""
        **Gaps that stand.** The only `replyAndWait` that parks the
            server is the tests' harness
            (`tarwin-ipc/tests/TarwinIPCTests/DirectSwitchHarness.swift:156`);
            every other `DirectSwitchCPU` has the default (`DirectSwitch.swift:97`),
            which replies and leaves the server schedulable, so in package
            sources the form saves one kernel entry and not the server's run.
            LibTessera's native backend does not send the form (no source
            under `libtessera/Sources` or `tessera-packages/libtessera/app/Backend/Tarwin`
            names it). The status stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "20748-20756")

        DocMarkdown(#"""
        Folded at 10157 (LT-043, the change of 10086; read;
          `ServiceKernelTests` run here, 14 passed), §16.4 rules 1 and 2.
          One of the gaps of 9247 above is closed: LibTessera's native
          backend sends the waiting form of `Service.reply`
          (`serviceReplyAndReceive`,
          `libtessera/Sources/LibTesseraNative/Channels.swift:213`), with one
          byte buffer and one handle buffer that are both the reply and the
          room for the next request, and returns `ServiceNext` (`:251`): the
          next request, or the error the wait ended with once the reply was
          accepted, so an accepted reply never looks like a failed one. The
          tests run it and the plain synchronous calls on the kernel's own
          `KernelServiceContext` for the three call conventions, where
          before they ran on a scripted channel. **Gaps that stand:** no
          server calls it (its only caller outside the package's tests is
          `libtessera/Benchmarks/LibTesseraBench/main.swift:270`; nothing
          under `tessera-packages/libtessera` names it), and the other gap of
          9247 (only the tests' harness parks the server) is as it was. The
          status stays Mechanism.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "20758-20775")

        DocMarkdown(#"""
        Read at 11170 (IP-085; `ServiceWaiterTests` run here, 3 passed),
          §16.4 rules 1 and 2. The scheduler half of the gap of 9247 is closed
          at the IPC package boundary: `TarwinSched.BootstrapCPU` now has the
          fused transition (`BootstrapCPU.replyAndWait`), while the IPC protocol
          names its requirement `replyAndWaitResult` because the scheduler's
          native result cannot be IPC's enum without making the lower layer
          depend on this package. `SchedulerBridge`
          (`tarwin-ipc/Sources/TarwinIPCChannels/SchedulerBridge.swift`) is the
          one conversion point, and
          `ServiceWaiterTests.testProductionSchedulerReplyAndWaitFeedsTheNextDirectCall`
          proves that the converted receiver is immediately consumable by the
          next direct call although the server never became runnable in between.
          A scheduler without the operation still has the boundary's ordinary
          reply fallback. **Gaps that stand:** the composition gaps above are
          unchanged (`TarwinIPCKernel` is not linked into the kernel image), and
          no production server loop outside the package tests and benchmark is
          yet shown calling LibTessera's waiting reply form.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "20777-20793")

        DocMarkdown(#"""
        Folded at 11782 (IP-086, the change of 11465; read;
          `BlockingChannelCallTests.testQueuedLargeAlignedCallAndReplyUseCopyOnWriteSnapshots`
          and `.testLargeAlignedReplyToADirectCallUsesCopyOnWriteSnapshot` run here,
          one passed each), §16.1's copy-on-write transfer with §16.4 rule 3's
          "Larger messages use the channel path".
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "20795-20799")

        DocMarkdown(#"""
        The portable service path is transfer-aware. `ServiceMessage` now
            carries `copyOnWriteAddress` beside its immutable bytes
            (`tarwin-ipc/Sources/TarwinIPCChannels/DirectServiceCall.swift:7` to
            `:20`); `ChannelPair.sendServiceMessage` chooses
            `sendCopyOnWrite` when that address is page-aligned and the payload is
            at least 16 KiB (`ChannelPair.swift:304` to `:328`,
            `ChannelTransfers.swift:50` to `:57`); queued requests and queued
            replies take it through `BlockingChannelCall.start` and `replyQueued`
            (`BlockingChannelCall.swift:182` to `:209`, `:327` to `:343`), and a
            large reply to a direct call takes it through the transfer-aware
            `ActiveServiceCalls.reply` (`ActiveServiceCalls.swift:496` to `:525`).
            `KernelServiceContext` is generic over a `ChannelPageTransfers` owner
            and threads it through `Channel.call`, `Service.receive`,
            `Service.reply` and the fused reply-and-receive path
            (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceContext.swift:239`
            to `:248`, `:409` to `:455`, `:565` to `:586`, `:678` to `:732`,
            `:956` to `:987`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "71")
            .docAttribute("audit-node-source-lines", "20800-20816")

        DocMarkdown(#"""
        The two tests prove the queue-token behaviour in both directions
            against the harness's `ServiceSnapshotTransfers`: capture of the
            request and reply addresses, exact snapshot contents, release once
            after the read, and ordinary completion of the calls
            (`tests/TarwinIPCTests/BlockingChannelCallTests.swift:421` to `:471`,
            `:510` to `:539`). That owner copies host memory into a dictionary
            (`:22` to `:50`); it is evidence for the IPC state machine, not for
            `tarwin-mm`'s snapshot owner and not on a target.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "72")
            .docAttribute("audit-node-source-lines", "20817-20824")

        DocMarkdown(#"""
        **Narrowed, not closed (composition):** nothing outside
            `tarwin-mm/calls` and its tests names `MemoryChannelTransfers` or
            `MemoryMessageCaptures`; nothing outside tests constructs a
            `KernelServiceContext`; `TarwinIPCKernel` is still absent from the
            linked kernel's module list. The compatibility forms still use a
            zero-page owner that makes every payload ineligible
            (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceSpace.swift:8`
            to `:21`). No booted kernel therefore transfers a synchronous service
            message copy-on-write.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "73")
            .docAttribute("audit-node-source-lines", "20825-20833")

        DocMarkdown(#"""
        **Gap against §16.1's alternative ("or ... transfers the pages
            copy-on-write"):** the kernel context still captures the whole
            payload before it decides that the payload is eligible. `ChannelUserInput`
            defines `withCaptured` as capture "in immutable kernel storage"
            (`tarwin-syscall/channel-calls/Sources/TarwinChannelCalls/Write.swift:7`
            to `:16`), yet `startCall` passes the complete request byte span
            (`KernelServiceContext.swift:413` to `:425`), `Service.reply` the
            complete response span (`:959` to `:969`) and reply-and-receive the
            same (`:689` to `:699`) before constructing the `ServiceMessage`.
            The ordinary channel-write provider does the opposite: for an eligible
            large payload it passes no byte span to `withCaptured`, because "an
            eligible large payload must not be copied into immutable capture
            storage first" (`Write.swift:60` to `:67`). The new tests cannot see
            this copy: their harness already has the bytes in host memory. So the
            state machine now knows how to queue a service message as a snapshot,
            but no conforming memory input can yet reach that path without first
            copying the whole payload for capture; §16.1's copy-on-write
            alternative is still not implemented for synchronous service messages.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "74")
            .docAttribute("audit-node-source-lines", "20834-20851")

        DocMarkdown(#"""
        Folded at 12129 (IP-088, the change of 12110; `KernelDirectSchedulerBridgeTests`
          run here, 1 passed), §16.4 rules 1 and 2. `KernelDirectCPU`, the
          production scheduler's direct-operation CPU, is now retroactively
          conformed to IPC's `DirectSwitchCPU` in
          `tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelDirectSchedulerBridge.swift:13`.
          Every operation except the fused reply is witnessed by the production
          scheduler operation of the same name; `replyAndWaitResult` converts
          the scheduler's `ReplyWait` case for case and preserves a parked
          receiver's service and thread identity (`:18` to `:40`). The bridge
          is in IPC's kernel-composition package because tarwin-sched is the
          lower layer and cannot name the IPC protocol. **Gaps:** no linked
          kernel composes the IPC kernel package or a synchronous service call
          through this bridge, and the copy-on-write capture gap recorded
          immediately above is unchanged. The round-trip budget remains
          unproven on target.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "75")
            .docAttribute("audit-node-source-lines", "20853-20867")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 12537 (last full
          re-read 4400; `TarwinIPCKernelTests.ServiceContextTests` run here, 21
          passed, including the IP-087 snapshot test). §16 remains Mechanism.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "76")
            .docAttribute("audit-node-source-lines", "20869-20871")

        DocMarkdown(#"""
        §16.1: the 64 KiB/64-handle wire limits, bounded queues, `ShouldWait`
            and `WRITABLE` are still the portable channel mechanisms recorded
            above. The conformance guest's System calls image now constructs
            `KernelChannelSpace` and serves `Channel.create`, `write`, `read` and
            `peek` through `KernelChannelContext`
            (`conformance/guest/Sources/GuestCases/Syscalls.swift:294` to `:310`,
            `:1004` to `:1052`), correcting the older statement that the guest
            runs only the portable state machines. It deliberately uses four
            messages and 512 bytes a direction for the limit fixture (`:163` to
            `:166`), so it is not evidence for the default queue. The default
            1,024 messages is still read by the limit case only; the hosted
            kernel and the native space take creator-chosen depths. No kernel
            composition creates a process channel.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "77")
            .docAttribute("audit-node-source-lines", "20872-20884")

        DocMarkdown(#"""
        §16.1 copy-on-write: **the precapture defect recorded after IP-086
            is closed in the IPC package by IP-087.** For an eligible payload
            `KernelServiceContext` now validates the range, reads only the
            three-word header and passes `nil` as the byte span to
            `withCaptured`, with the logical byte count and copy-on-write address
            carried separately (`KernelServiceContext.swift:413` to `:455`;
            reply `:689` to `:732`, `:956` to `:987`). The filtered
            `ServiceContextTests` passed here, including
            `testLargeAlignedCallsAndRepliesAreSnapshottedWithoutAPayloadPrecapture`.
            **Standing:** no source outside `tarwin-mm/calls` and tests names
            `MemoryChannelTransfers` or `MemoryMessageCaptures`, so no kernel
            memory manager is composed as the snapshot owner; the conformance
            guest has no memory manager under its user block and copies every
            message. The transfer is therefore mechanism evidence only.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "78")
            .docAttribute("audit-node-source-lines", "20885-20898")

        DocMarkdown(#"""
        §16.2: event and event-pair signal mechanism stands; composition is
            still absent outside the object/call providers and their harnesses.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "79")
            .docAttribute("audit-node-source-lines", "20899-20900")

        DocMarkdown(#"""
        §16.3: the conformance guest now also constructs `KernelPortSpace`,
            `KernelObserverSpace` and `KernelTimerSpace` and its
            `CallGuestMachine` conforms to `TimerCallMachine` (therefore to
            `PortCallMachine`) for the port, observer and timer calls
            (`Syscalls.swift:263` to `:293`, `:541`). That narrows the old
            "tests only" wording for those protocols. It does not close the
            kernel gap: `TarwinIPCKernel` is still absent from the linked
            kernel's module list (`tessera/build/tarwin-kernel/build-kernel.sh:169`
            to `:172` lists the portable IPC modules only), no file under the
            linked kernel's `Sources` imports any IPC module, and nothing in a
            product kernel registers the port or timer providers.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "80")
            .docAttribute("audit-node-source-lines", "20901-20911")

        DocMarkdown(#"""
        §16.4: `KernelServiceSpace`, `KernelServiceContext`, direct handle
            transit, the fused reply-and-receive form and the production
            scheduler edge of IP-088/IP-089 are present as package mechanisms.
            `KernelScheduler.serviceOnCPU` now adapts the production scheduler's
            direct operation (`KernelDirectSchedulerBridge.swift:43` to `:75`).
            **Gaps unchanged:** no source outside tests composes a
            `KernelServiceSpace` or conforms to `ServiceCallMachine`; the
            conformance guest does not compose `Channel.call`, `Service.receive`
            or `Service.reply`; and the direct message area remains kernel memory
            copied into and out of rather than the no-kernel-copy per-thread area
            the clause names (open question 28). LibTessera's
            `serviceReplyAndReceive` exists, but no production server loop calls
            it (its only non-test caller found is the benchmark), and
            `channelRequest` still has no caller outside LibTessera tests.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "81")
            .docAttribute("audit-node-source-lines", "20912-20925")

        DocMarkdown(#"""
        §16.4 rule 4: the Linux comparator and workload exist as recorded,
            but no reference-device Tarwin measurement exists. Rule 5's automatic
            RIDL use remains absent because no generated RIDL client or service
            package calls the transport.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "82")
            .docAttribute("audit-node-source-lines", "20926-20929")

        DocMarkdown(#"""
        §16.5: reply/deadline/close state machines and asynchronous call
            routing are package mechanisms; no kernel timer calls `expireCalls`
            in composition and no booted kernel has pending user calls. The
            strict-memory-safety warnings emitted while building these tests are
            recorded in section 8; they do not invalidate the passed state-machine
            tests, but they mean the package is not yet clean under the kernel
            profile's first rule.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "83")
            .docAttribute("audit-node-source-lines", "20930-20936")

        DocMarkdown(#"""
        Folded at 13119 (the change of 13114; read, benchmark not run), §16.4.4's
          direct-switch performance evidence. `DirectSwitchBenchmarkTests`
          (`tarwin-ipc/tests/TarwinIPCTests/DirectSwitchBenchmarkTests.swift:1` to
          `:24`) now separates the complete round trip through the production
          `BootstrapCPU` boundary from the IPC state machine's own share through a
          switch-only CPU. A measured iteration parks a server, submits a 64-byte
          tracked direct call and replies 64 bytes; the scale test compares steady
          batches over repeated round trips, and a second test compares 16 with
          4,096 unrelated parked receivers (`:264` to `:306`). The stated gates are
          failure-free execution, final batch within noise of the first, and a
          shared-host debug ceiling intended only to reject accidental scans.
          **Gaps:** hosted nanoseconds are not the §16.4.4 reference-device ≤0.6 µs
          proof; no run was performed here; and the benchmark measures the IPC and
          scheduler-boundary state machines, not a linked-kernel syscall round trip.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "84")
            .docAttribute("audit-node-source-lines", "20938-20951")

        DocMarkdown(#"""
        Folded at 13173 and 13190 (both read). The 13173 benchmark extension is
          evaluated in §34 and was run here: the production direct-switch boundary
          and the IPC state machine both stayed flat within noise between 16 and
          4,096 unrelated parked receivers. That is scale evidence for §16.4 rule
          2's direct-switch mechanism, not the rule 4 reference-device latency
          proof. The change of 13190 tightens `Service.reply`
          (`tarwin-ipc/Sources/TarwinIPCChannels/DirectServiceCall.swift:194` to
          `:388`): inline, transfer-aware channel, reply-and-wait and
          would-block paths now apply the same transaction, open-service,
          deadline, server-table, reply-area ownership and capacity validation
          before the exactly-once reply transition, and channel delivery checks
          capacity before publication. This narrows the validation divergence
          between the small-register path of rule 3 and the larger channel path.
          It remains IPC package evidence: no linked kernel composes the direct
          service path, no production server loop is driven by it, and peer-death
          or deadline cancellation under a target kernel is still untested.
          Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "85")
            .docAttribute("audit-node-source-lines", "20953-20969")

        DocMarkdown(#"""
        Folded at 13234 and 13286 (both read, neither run), test evidence for
          §16.4 rules 2 and 3 and §16.5. The first adds a regression test that a
          fused reply-and-wait exactly at the caller's deadline is rejected before
          a scheduler transition: the server is not parked, the receiver is not
          adopted, the caller's output stays empty and the later deadline expiry
          still revokes the donation exactly once
          (`tarwin-ipc/tests/TarwinIPCTests/ServiceWaiterTests.swift:932` to
          `:982`). The second makes the kernel-service test rig retain its pinned
          control-page window and asserts that a small direct request arrives in
          the server thread's control-page message area and the reply in the
          client thread's, at the layout offset, rather than through a compact
          kernel-copy area (`kernel/Tests/TarwinIPCKernelTests/ServiceContextTests.swift:269`
          to `:279`). Neither changes production code; they pin behavior already
          claimed by the direct-switch mechanism. The linked-kernel composition and
          reference-device latency gaps stand. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "86")
            .docAttribute("audit-node-source-lines", "20971-20985")
    }
}
