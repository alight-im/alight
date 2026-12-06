import DocKit

/// Specification audit for §31, LibTessera on Tarwin. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 33276–34037.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§31 LibTessera on Tarwin — Partial", path: "tarwin/spec-audit/systems/31-libtessera-on-tarwin")
enum Section31LibTesseraOnTarwinAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 33276–34037. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "33276-34037")
            .docAttribute("audit-source-sha256", "06385b2bf8625fdb4ff7ab9c6aa6e632e0c97cecd34b1328c50121aaeb66ce65")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16200; read, not run), §31. LibTessera's
          textual kernel fields now use bounded well-formed UTF-8 prefixes: malformed
          input is rejected, a scalar split only by the transmission limit is omitted
          whole rather than emitted malformed, and bytes beyond that limit are not
          inspected. This applies across launcher, process, power, diagnostic and
          trace-ring wire paths. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "33278-33283")

        DocMarkdown(#"""
        Folded at 16161 (the change of 16117; read, not run), §31. LibTessera's
          user-side wire validators now treat service, object and thread names plus
          namespace paths as UTF-8 before entry, reject malformed input at the first
          bad byte and enforce the namespace component/path syntax rather than passing
          arbitrary bytes into kernel calls. Unicode names remain valid and ordered by
          their exact wire bytes. This is user-side validation only; it does not widen
          any kernel wire format or prove the linked syscall boundary. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "33285-33292")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15781, LT-069; read, not run),
          §31.1. The native user library no longer decides the
          writable-or-executable policy itself: memory-shape validation remains
          in `LibTesseraNative`, while the kernel receives the exact requested
          protection and owns the `tessera.jit` entitlement decision and audit
          reference (`libtessera/Sources/LibTesseraNative/Memory.swift`).
          Section 25 carries the security-rule evidence; this is a host-tested
          client-boundary correction, not kernel entitlement composition. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "33294-33302")

        DocMarkdown(#"""
        Folded at 15710 (the change of 15678; read, not run). LibTessera's
          native startup gains readback helpers for the bootstrap message a
          process was started with (`libtessera/Sources/LibTesseraNative/Startup.swift`).
          Host tests only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "33304-33307")

        DocMarkdown(#"""
        Folded at 14905 (the changes of 14753 and 14890, LT-066 and LT-067;
          read, not run): LibTessera's native wire decoding now validates every
          string it exposes. `EntitlementSet` validates each entitlement name as
          well-formed UTF-8 while it walks the page, with no separate size cap
          beyond the carrying Memory and the reader's structural bounds (LT-066),
          and `MessageDecoder.getString()` is the borrowing read for a wire-format
          String — validating UTF-8 without copying and throwing `invalidArgument`
          otherwise — which `tessera.system` uses for `connectService` names,
          `listServices` names and required entitlements, and the `volumeChanged`
          path and `localeChanged` locale in events (LT-067). Accepting invalid
          bytes previously handed callers values outside the String type the wire
          format defines. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "33309-33320")

        DocMarkdown(#"""
        Folded at 13808 (the changes of 13758 and 13771, LT-060; read, not run):
          the user surface now exports the random operation as `randomFill`
          (`libtessera/Sources/LibTesseraNative/Random.swift:23` to `:34`), still
          zeroing the whole output on failure and reseeding on a virtual-machine
          generation change; and `Port.create` exposes the versioned options form
          with only `PortOptions.none` for user code beside the train-private
          ring-descriptor form (`libtessera/Sources/LibTesseraNative/Ports.swift:78`
          to `:124`). These are API-contract conformance details exercised through
          kernel decoders in host tests, not new kernel composition. Central
          `docs/decisions.md` lacks the LT-060 row (section 38). No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "33323-33332")

        DocMarkdown(#"""
        Folded at 13729 (the change of 13721, LT-059; read, not run): positional
          file data methods are exported under the exact user-facing names
          `fileReadAt` and `fileWriteAt`, while the train-private system-call
          operations remain `fileRead` and `fileWrite`; no alternate user-facing
          spelling is exported. Tests exercise the exported names through the
          kernel decoders and namespace behavior. This is API naming conformance,
          not new file-I/O mechanism. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "33334-33340")

        DocMarkdown(#"""
        Folded at 13659 (the change of 13628, LT-058; read, not run):
          `LibTesseraNative` now exposes the Launch resource service calls beside
          the process-creation calls. `launchNext` borrows the caller's output
          buffer through a strict `LaunchRequest` view and `launchComplete`
          validates the success/failure handle shape locally before entering the
          kernel; the tests run them through the production `LaunchServiceCall`
          implementation. This is real user-side API evidence for §31.1's process
          and job surface, but the Launch service is still not composed in a booted
          Tarwin system. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "33342-33350")

        DocMarkdown(#"""
        Folded at 13568 (the change of 13410; read, not run), §31.1's native
          task surface. The native task-kernel test `killingAnEmptyJobTerminatesIt`
          proves that a killed job with no process cannot wait indefinitely for a
          future empty-job event: kill terminates it immediately. This is a small
          semantic edge in the host test kernel, useful evidence for the job API but
          not evidence of endpoint, channel or process composition in Tarwin. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "33352-33358")

        DocMarkdown(#"""
        Kernel side present for objects, ports, memory, threads, time, events,
          channels, processes, endpoints, fences, wake locks and random
          (`tarwin-security/random/Sources/TarwinRandomCore/Stream.swift:39`,
          generation reseed `Epoch.swift:32`); call providers under
          `tarwin-syscall/providers/Sources/TarwinKernelCalls/`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "33360-33364")

        DocMarkdown(#"""
        User side: `libtessera/Sources/LibTesseraNative` has one typed method per
          call of LibTessera's index and the no-trap paths (time page, port rings,
          per-thread random with reseed on a generation change), one file per row
          of §31's table (`libtessera/README.md`; LT-001 to LT-012).
          `libtessera/Tests/LibTesseraNativeTests` runs it against the kernel's
          `dispatchCall` and call providers on the host for all three instruction
          sets.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "33365-33371")

        DocMarkdown(#"""
        On a target: `libtessera/Tests/TargetProbe/run.sh` runs an unprivileged
          process under QEMU on aarch64, x64 and rv64 whose calls go through
          `LibTessera<NativeHardwareGate>` and LibTessera's generated gate into the
          trap decoders, `dispatchCall` and the handle, log, time and
          system-information providers (LT-018). That covers the register path, the
          argument-block path, records written to and read from process memory,
          typed errors and the §10.1 origin check.
          `libtessera/Tests/check-embedded.sh` compiles the whole surface for the
          native gate as Embedded Swift with allocation forbidden on the three
          kernel targets (LT-017).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "33372-33381")

        DocMarkdown(#"""
        At 2609 the target probe also runs the events, event pairs,
          `Object.signal`, `Object.wait`, `Object.setName`, `Object.info`,
          `Sync.wait32`, `Sync.wake`, `Sync.requeue` and the `OwnerLock` from the
          unprivileged process on the three targets, against the kernel's own
          handle table, event pool and wait tables (`TarwinCallKernel`;
          `libtessera/Tests/TargetProbe/Kernel.swift`, `User.swift`). The kernel
          half checks that its entry count equals the one the process's gate
          counted, so locally refused calls and the uncontended lock are shown not
          to trap. No wait sleeps there (the probe has no scheduler): each is
          satisfied or past its deadline.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "33382-33391")

        DocMarkdown(#"""
        At 2767 the target probe also runs `Channel.create`, `Channel.write`,
          `Channel.read` and `Channel.peek` from the unprivileged process on the
          three targets against the kernel's channel space (`TarwinIPCKernel`,
          `TarwinChannelCalls`): a wire format message built by `MessageEncoder`
          moves an event's handle and decodes on the other end to the same event, a
          short buffer is told the size, an unreadable payload is refused with its
          handle consumed, and a closed end raises `PEER_CLOSED` on the other. The
          kernel half requires the channel and event pools empty afterwards. The
          probe has no memory manager: messages cross through a kernel copy moved
          with the unprivileged accessors, not pinned pages.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "33392-33401")

        DocMarkdown(#"""
        At 3018 the target probe also runs `Port.create`, `Port.post`,
          `Port.wait` and `Port.cancel` on a plain port from the unprivileged
          process on the three targets against the kernel's port space
          (`TarwinIPCKernel`, `PortCalls`, `PortWaitCalls`, `PortEnterCalls`): the
          queue fills and says so, completions come back in order as user
          completions with the kernel's timestamp, an empty port is told apart by
          poll and by a passed deadline, a completion whose destination the process
          cannot write stays queued, and Write and Wait are each required. The
          kernel half requires the port pool empty afterwards. Ring-backed ports
          are not run there: the probe has no Memory objects. From the same
          sequence the probe's kernel half reaches process memory through the
          architecture packages' copy routines (`TarwinUserCopy`), following
          `tarwin-syscall/tests/UserTrapProbe`, whose boot code no longer carries
          accessors of its own.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "33402-33415")

        DocMarkdown(#"""
        The hypervisor domain (§33 rule 5): `libtessera/Sources/LibTesseraNative/Hypervisor.swift`
          has one typed method per operation of §23.3 over HV-015's numbers and
          word layouts, a strictly decoded `VirtualCpuExit`, the dirty log read in
          64-word pieces into the caller's bitmap, and `virtualCpuComplete`
          (LT-025 to LT-028). `Tests/LibTesseraNativeTests/HypervisorKernelTests.swift`
          runs it on the three calling conventions through the kernel's
          `VirtualMachineCalls` and `IntegerRegisterCalls`, handle table, exit
          wire, register banks, exit completion and idle-aware run; the guest and
          stage two are a script (host evidence only, no hardware entry).
          `tvmm` does not use it yet.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "33416-33425")

        DocMarkdown(#"""
        Gaps: on a target only the calls of the target probe have been made
          through this surface (handles, events, object waits and properties,
          wait-on-address, channels, plain ports, log, time, system information),
          and none of
          its waits
          blocks; every other row has been exercised on the host only. Rows whose
          kernel
          mechanism is a system service ("The System channel", "Grants and
          presence", "Namespace" service side) have the client methods only; the
          Launcher, Namespace and Presence services do not exist.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "33426-33435")

        DocMarkdown(#"""
        Read at 2465. "Device streams": the provider is `StreamCalls`
          (`tarwin-syscall/providers/Sources/TarwinKernelCalls/StreamCalls.swift:45`)
          over a `StreamContext` protocol (`:28`). **Gap:** nothing conforms to
          `StreamContext` outside tests, so no kernel `Stream` object or
          kernel-mediated ring stands behind the calls.
          Since EX-156 `KernelStreamContext`
          (`tarwin-syscall/streams/Sources/TarwinStreamKernel/KernelStreamContext.swift`)
          conforms to it over `KernelStreamSpace`, which creates the two ends of a
          stream as headers of type Stream and enforces slot ownership, rights and
          `OVERRUN`. **Gap that remains:** the kernel composition links neither,
          and `Device.list`, `Stream.open` and `Stream.control` end at
          `StreamCallMachine.forwardStream`, which nothing implements, there being
          no Devices service. Since LT-033 LibTessera also has the device end's
          five calls (`libtessera/Sources/LibTesseraNative/StreamDevice.swift`),
          and `libtessera/Tests/LibTesseraNativeTests/StreamKernelTests.swift`
          runs both ends through `KernelStreamSpace`; the gaps above are
          unchanged. "GPU": the specification
          was corrected (TW-031). The row named a `GpuDevice` object that
          LibTessera's section 17 ("LibTessera has none"), §9.1's type table and
          §22 do not have; `libtessera/Sources/LibTesseraNative` rightly has no
          GPU or fence method (only the object-type code, `Types.swift:94`), and
          the kernel side is `tarwin-gpu` (see §22).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "33436-33457")

        DocMarkdown(#"""
        At 2436: `Thread.spawn` is composed in the library from `Memory.reserve`,
          `Memory.create`, two fixed maps and the train-private `Thread.create` and
          `Thread.start` (`libtessera/Sources/LibTesseraNative/ThreadCreation.swift`,
          LT-013 to LT-015), and the server side of synchronous calls
          (`serviceReceive`, `serviceReply`, `Channels.swift`, LT-016) checks a
          reply locally before entering the kernel. Host evidence only
          (`Tests/LibTesseraNativeTests/ThreadAndServiceTests.swift`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "33458-33464")

        DocMarkdown(#"""
        At 2511: `Tests/LibTesseraNativeTests/ObjectKernelTests.swift` runs
          LibTessera's handle, event, `Object.info`, `Object.wait` and
          wait-on-address methods over the kernel's own handle table, event pool
          and wait tables (`TarwinCallKernel`, EX-134), with host threads in place
          of the scheduler, and `PresenceKernelTests.swift` drives the grant calls
          through `PresenceCalls`. Host evidence: it replaces a test double with
          kernel package code for those rows and adds nothing on a target; the
          target evidence for §31 is still the probe of LT-018, which composes the
          handle, log, time and system-information providers only.
          At 2527 `ChannelKernelTests.swift` does the same for channels: wire
          messages and handles through the kernel's channel pair and its write,
          read and peek handlers, and the kernel-built startup message read from a
          bootstrap channel (host evidence).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "33465-33477")

        DocMarkdown(#"""
        At 2632: `Tests/LibTesseraNativeTests/TaskKernelTests.swift` runs
          LibTessera's job, process and thread methods (`Job.create`,
          `Job.setPolicy`, `Job.kill`, `Job.freeze`, `Job.thaw`, `Process.kill`,
          `Process.suspend`, `Process.resume`, `Process.current`, `Process.exit`,
          `Thread.create`, `Thread.start`, `Thread.current`, `Thread.id`,
          `Thread.setQos`, `Thread.setRealtime`, `Thread.kill`, `Thread.exit`) over
          the kernel's job tree, process and thread pools, per-process handle
          tables and lifecycle (`KernelTaskSpace`, `KernelThreadSpace`,
          `KernelTaskContext`). TERMINATED is observed through `Object.wait` on the
          process, thread and job handles. The test supplies the scheduler's half
          (taking a stopped or kicked thread off its CPU and reporting it with
          `threadStopped`), accepts every stack as mapped, and creates processes
          through `createProcess` directly, since `Process.launch` has no kernel
          conformer (`ProcessLaunchContext`). Host evidence only.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "33478-33491")

        DocMarkdown(#"""
        At 4197 (written as "At 3814"; the change landed as 4197):
          `Sources/LibTesseraNative/Launcher.swift` adds the Launcher's
          train-private `Process.create` and `Process.start` (section 11.2, EX-146,
          EX-147, LT-029), and `TaskKernelTests.swift` runs them over the kernel's
          `ProcessCreationCalls` and `KernelTaskContext` on the three ISAs: the
          process is made in the job with the identity the options state, the
          bootstrap channel leaves the Launcher's table and is the child's only
          handle, the main thread is held until the one `Process.start` (a second
          is `BadState`), the process holds only the entitlements both asked for
          and declared by the executable, and each refusal (`AccessDenied`,
          `WrongType`, `InvalidHandle`, `InvalidArgument`, `NotFound`,
          `QuotaExceeded`) leaves the bootstrap handle with the caller and no
          process behind. The test supplies `prepareProcess` (the address space and
          loaded image), which has no kernel conformer on main. `Process.launch`
          (the application's request, served by the Launcher) still has no kernel
          conformer. Host evidence only.
          (Read against its sources at 4230 and stands: `Launcher.swift:62`,
          `:79`; the three tests at `TaskKernelTests.swift:900`, `:961` and
          `:1040`, the first two on the three ISAs. Not run here.)
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "33492-33510")

        DocMarkdown(#"""
        After 6690: `Sources/LibTesseraNative/Performance.swift` and `Probes.swift`
          add the last five assigned calls that had no LibTessera method: the four
          `PerformanceSession` calls (section 28.3, EX-003, LT-034) and
          `Probe.attach` (section 27.4, LT-035), with `PerformanceSample` and the
          no-trap `ProbeRingReader`. `InstrumentKernelTests.swift` runs them on the
          three ISAs over the kernel's handle table, `ResourceDirectory`, session
          objects, `CpuCounters`, `attachSignedProbeImage` and last-close detach,
          and compares the sample reader and the ring reader with the kernel's
          writer, parser, ring map and consumer. **Gap that remains:** no kernel
          call provider decodes these five calls (the test's `InstrumentCalls`
          does, with the words of LT-034 and LT-035), no call creates a probe map
          or maps a ring's storage and cursors into a process, and nothing
          delivers a session's sample records to its owner; the counter unit and
          the signature check are the test's. Host evidence only.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "33511-33524")

        DocMarkdown(#"""
        After 7424: `Sources/LibTesseraNative/TraceRing.swift` adds the writing
          end of a thread's trace ring (section 28.2, "user trace events written
          by LibTessera's `Trace` calls into per-thread rings without system
          calls"; LT-037): `ThreadTraceRing` has the six `Trace` operations, takes
          the time from the time page and never enters the kernel, and
          `TraceEnableMap` is the shared bitmap of LibTessera section 20.1, one
          bit per category by a fixed hash of its name. `TraceRingTests.swift`
          holds it to `tarwin-trace`'s `parseUserTraceRecord`,
          `encodeUserTraceRecord`, `userTraceShape` and the geometry of
          `UserTraceProducer`. **Gap that remains:** nothing maps a ring, its
          counts or the bitmap into a process, no trace service reads one or sets
          a bit, and how a thread is told where they are is still open question
          36; the test owns the bitmap and the count read. Host evidence, and
          `check-embedded.sh` for the three targets.
          (Read against its sources at 7266 and stands: `Performance.swift:66`
          to `:101`, `PerformanceSample` `:119`; `Probes.swift:38`
          `probeAttach`, `:68` `ProbeRingReader`; `InstrumentCalls` at
          `Tests/LibTesseraNativeTests/InstrumentKernel.swift:315`; 17 tests in
          `InstrumentKernelTests.swift`. The kernel has the operations behind
          decoded arguments, `performanceSessionCall`
          (`tarwin-trace/counters/Sources/TarwinCounterCalls/Calls.swift:31`)
          and `attachSignedProbeImageAfterAuthority`
          (`tarwin-probe/Sources/TarwinProbe/Native.swift:63`), and no
          `CallProvider` that decodes the calls' words, as section 28.3
          records. Not run here.)
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "33525-33549")

        DocMarkdown(#"""
        After 7400 (section 21.2, "Operations are submitted through port
          rings"; LT-036): `SubmissionRing` gains `endpointConnect`,
          `endpointSendTo` and `endpointReceiveFrom`
          (`libtessera/Sources/LibTesseraNative/Submissions.swift`), so each of
          the eight operations `EndpointRingCalls` carries (NET-060) has a typed
          ring method. `NetworkKernelTests.swift` writes them to a ring and has
          the kernel's reader (`PortSubmissions`), interpreter
          (`CorePortRingWork`) and carrier (`EndpointRingCalls`) run them on the
          loopback worker: a stream accepted, connected, sent and received; a
          datagram with its destination and source; a batch each way; a refusal
          arriving as the operation's completion with the code the system call
          returns; no gate entry and no post to a port handle for any of them.
          This supersedes, for endpoints, the sentence of the 2713 entry below
          that ring operations have no backend to run against. **Gap that
          remains:** the test is the composition (it holds the port's queue and
          calls the drain); no kernel links `EndpointRingCalls` into a port's
          ring turn. Host evidence only.
          Read against its sources at 7431; it stands (`Submissions.swift:279`,
          `:288`, `:304`; outside tests `EndpointRingCalls` is named only by
          `tarwin-net/Sources/TarwinNet/EndpointRing.swift`). Tests not run
          here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "33550-33570")

        DocMarkdown(#"""
        At 2713 (landed at 2722): `Tests/LibTesseraNativeTests/PortKernelTests.swift` runs
          LibTessera's port methods (`Port.create` plain and with a ring
          descriptor, `Port.post`, `Port.wait`, `Port.cancel`, `Port.enter`, the
          ring-reading `portWait`, `portFlush` and `SubmissionRing`) over the
          kernel's port pool and its providers (`KernelPortSpace`,
          `KernelPortContext`, `PortCalls`, `PortWaitCalls`, `PortEnterCalls` in
          `tarwin-ipc/kernel`): order and kind of posted completions, a full queue,
          READABLE through `Object.wait`, sleepers woken one a completion, a sleeper
          cancelled by closing its name, rights on a port name, submissions taken at
          one entry and their completions read from the ring with none, refused
          ring creations leaving nothing behind, and the ring's pin lasting as long
          as the port. The test owns the Memory object's pages and pins, and the
          owner of the one asynchronous call submitted; the signal, timer, channel,
          file and endpoint ring operations have no kernel-composed backend to run
          against. Host evidence only.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "33571-33585")

        DocMarkdown(#"""
        **Disagreement between two kernel readers of a buffer list.**
          `Endpoint.send`/`receive` and `File.read`/`write` take `[Buffer]`.
          `TarwinKernelCalls` validates the list as 16 bytes an entry
          (`tarwin-syscall/providers/Sources/TarwinKernelCalls/EndpointIoCalls.swift:104`,
          `:168`, `:176`; `FileIoCalls.swift:113`), which is what LibTessera
          encodes (LT-023). `TarwinNet` copies in and decodes 24 bytes an entry
          (`tarwin-net/Sources/TarwinNet/EndpointCalls.swift:517`, `:690`, `:792`,
          `:1038`, `:1081`, `:1196`, decoder at `:1643`). Tarwin.md states no
          layout; LibTessera.md section 2.1's "24" is the width of `Buffer` in a
          Kira caller. Until the two agree, a send or receive that passes the
          entry check is read with the wrong stride by the network stack:
          `libtessera/Tests/LibTesseraNativeTests/NetworkKernelTests.swift` marks
          its stream and datagram transfers as a known issue for that reason.
          Endpoint creation, bind, listen, connect, accept and options are not
          affected.
          (Closed by NET-059: `TarwinNet` reads 16 bytes an entry,
          `bufferEntryBytes` and `decodeBufferVector` in
          `tarwin-net/Sources/TarwinNet/EndpointCalls.swift`, and
          `NetworkKernelTests` runs its transfers with no issue recorded. The
          known-issue wrapper in that test file is the library's to remove.
          Removed after 7400: the transfers there are plain expectations.)
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "33586-33606")

        DocMarkdown(#"""
        The entry the change of 3077 wrote above (plain ports in the target
          probe, user memory through `TarwinUserCopy`) was read against
          `libtessera/Tests/TargetProbe/Kernel.swift` at 3525 (`PortCalls`,
          `PortWaitCalls` and `PortEnterCalls` at `:467` to `:471`, the import
          at `:25`) and stands as written; the probe was not run. It is a test
          composition: the kernel half is the probe's, not the linked kernel,
          which still has no port (section 16).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "33607-33613")

        DocMarkdown(#"""
        The rows "Time" and "Namespace" at 3717. "Time": the timer objects of
          the row now keep the clock LibTessera's `Timer.create` names and the
          wake option of `Timer.set` (section 17, the entry of 3636); the only
          kernel behind the timer calls is still the hosted one. "Namespace":
          the kernel `Node`, `File` and `Watch` objects have an owner in the
          kernel profile (`TRFSKernel`, section 20, the entry of 3707) and no
          call context over it, so `Node.lookup`, `File.read` and `Watch.read`
          made through LibTessera still reach test doubles only
          (`libtessera/Tests/LibTesseraNativeTests/Support.swift` conforms to
          `NamespaceContext`); the row's "and file-system servers" has no
          kernel object, and the Namespace service does not exist.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "33615-33625")

        DocMarkdown(#"""
        The row "GPU devices, buffers and fences" and section 10.1 at 4486
          (LT-030). `libtessera/Sources/LibTesseraNative/DeviceKit.swift` makes
          the fifteen calls of the device bank, so a driver's DeviceKit runtime
          has a way into sections 19 and 22.2 from inside LibTessera's code;
          the public surface still has no device or fence type.
          `libtessera/Tests/LibTesseraNativeTests/DeviceKernelTests.swift` runs
          them on the three instruction sets through `TarwinDevice`'s providers
          and `TarwinGPU.FenceCalls`. Gaps: for interrupt inventory, vector
          allocation, the IOMMU domain, doorbell grants, DMA buffers and
          firmware calls only the provider's word decoding is the kernel's, the
          test answers the locked query (its type has no public way to be
          issued outside `TarwinDevice`), and the fence test's timeline is the
          test's; nothing here runs against `TarwinDeviceKernel` or on a
          target. The call that resolves a `DeviceSlotHandle` (PD-026) has no
          kernel entry and so no method. The performance-session calls and
          `probeAttach` have call numbers and no kernel provider, and no
          method.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "33627-33643")

        DocMarkdown(#"""
        Re-read row by row, caller by caller, at 4581 (last at 2465). What
          the earlier entries say of each row's tests stands; this entry is who
          runs the row outside tests.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "33645-33647")

        DocMarkdown(#"""
        **Gap, the section's first sentence ("Tarwin is LibTessera's native
            backend"):** no process runs on the native backend.
            `import LibTesseraNative` occurs only under `libtessera/Tests` and
            `libtessera/Benchmarks` (searched in every package and in
            `tessera/build`): no early process, system service, driver, `tvmm`
            or conformance guest is built on it, so every row below has host
            tests and, for the calls of the target probe, an unprivileged test
            process as its only callers.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "33648-33655")

        DocMarkdown(#"""
        **Gap, "Every LibTessera guarantee is enforced by the kernel":** the
            linked kernel enforces none, since its exception dispatch panics on
            a system call (section 10, the re-read of 4254). `TarwinCallKernel`,
            `TarwinIPCKernel`, `TRFSKernel`, `TarwinDeviceKernel`,
            `TarwinGPUKernel`, `TarwinMMCalls` and `TarwinPowerCalls`, which
            hold the call contexts of the rows, are not in its module list
            (`tessera/build/tarwin-kernel/build-kernel.sh:96` to `:142`); the
            kernels that answer LibTessera's calls are the hosted one
            (`tessera/build/tarwin-hosted`) and the test compositions. Of the
            nine guarantees of the enforcement ledger the sentence cites
            (`tessera/roadmap/16-libtessera.md` section 21.4, column "Native
            kernel"), the kernel packages hold a mechanism for the handle
            rights (section 9), the rights on received handles (section 16),
            file access per handle and name resolution from a `Node` (section
            20.4) and process and job limits and kill (section 11);
            "Entitlements (network, jit, realtime, devices)" is as section 25
            records it, decisions without a caller in a kernel.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "33656-33672")

        DocMarkdown(#"""
        Objects and handles; Events; Threads and synchronization; Processes
            and jobs: the kernel call context conforms to the providers'
            contexts (`HandleCallContext`, `ObjectPropertyContext`,
            `EventNamespace`, `WaitCallContext`, `ObjectWaitParkContext`,
            `ThreadObjectContext`:
            `tarwin-syscall/providers/Sources/TarwinCallKernel/CallContext.swift`;
            the job, process and thread contexts: `TaskContext.swift`,
            `ThreadSpace.swift`, `ThreadControl.swift`, `ProcessCreation.swift`).
            Its machine boundaries (`CallMachine`, `ThreadControlMachine`,
            `ExceptionMachine`, `ProcessLaunchMachine`) have conformers only in
            tests and probes. `ThreadSpawnContext` and `ProcessLaunchContext`
            have a conformer only in the hosted kernel. "the Launcher holds the
            `Launch` resource": the check exists, no source constructs the
            resource registry (section 9, the re-read of 3607), and there is no
            Launcher.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "33673-33687")

        DocMarkdown(#"""
        Ports and completions: `KernelPortContext` and
            `KernelObserverContext` (`tarwin-ipc/kernel/Sources/TarwinIPCKernel`)
            are generic over `PortCallMachine`, which only tests and the target
            probe implement (section 16, the re-read of 4400).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "33688-33691")

        DocMarkdown(#"""
        Memory: `MemoryCallContext`
            (`tarwin-mm/calls/Sources/TarwinMMCalls/MemoryCalls.swift:14`) has
            one conformer outside tests, the hosted kernel's
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/MemoryObjects.swift:132`);
            `MemoryObjectContext`
            (`tarwin-syscall/providers/Sources/TarwinKernelCalls/MemoryObjectCalls.swift`)
            has none. No native kernel context joins the memory calls to
            `tarwin-mm`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "33692-33699")

        DocMarkdown(#"""
        Time: `TimePage` reads the counter through `CounterSource`
            (`libtessera/Sources/LibTesseraNative/Time.swift:39`, `:45`), which
            only `Tests/LibTesseraNativeTests/FastPathTests.swift:14`
            implements, so the library has no reader of an architectural
            counter. `TimeCallClock` is implemented by tests and the target probe,
            `TimeDetailsSource` by tests; the timer calls end at
            `TimerCallMachine`, implemented by tests (section 17).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "33700-33706")

        DocMarkdown(#"""
        Channels and IPC: `KernelChannelContext` conforms to the creation
            and handle contexts; `ChannelCallContext` has no conformer outside
            tests, and the service contexts end at `ServiceCallMachine`,
            implemented by one test rig (section 16).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "33707-33710")

        DocMarkdown(#"""
        The System channel: the client is
            `libtessera/Sources/LibTesseraNative/SystemChannel.swift`; no source
            is the other end of `tessera.system` (unchanged).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "33711-33713")

        DocMarkdown(#"""
        Namespace: `NamespaceContext` and `FileIoContext` have conformers
            in `trfs/kernel/Sources/TRFSKernel` (`KernelNamespaceCalls.swift`,
            `KernelFileIoCalls.swift`; section 20, folded at 4111), which
            supersedes the sentence above that `TRFSKernel` has no call context
            over it. They end at `FileCallMachine`, implemented by its tests.
            Nothing registers the `Namespace` resource, and there is no
            Namespace service.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "33714-33720")

        DocMarkdown(#"""
        Grants and presence: the rule on rights is enforced where a handle
            is made and where an object is created
            (`tarwin-object/Sources/TarwinObject/Handle.swift:49`,
            `ObjectHeader.swift:56`). **Gap:** `PresenceContext` has no
            conformer outside tests, and no source outside the tests and the
            conformance guest creates an object of kind `presence`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "33721-33726")

        DocMarkdown(#"""
        Network: `EndpointCallContext` has a conformer in the hosted kernel
            only (`tessera/build/tarwin-hosted/Sources/TarwindKernel/EndpointRegistration.swift`);
            `EndpointIoContext` has none. The disagreement over the buffer
            list stands as written above: `tarwin-net` still copies 24 bytes
            an entry (`tarwin-net/Sources/TarwinNet/EndpointCalls.swift:548`,
            `:728`, `:830`), the provider still checks 16
            (`EndpointIoCalls.swift:104`, `:168`, `:176`), and
            `NetworkKernelTests.swift:191` still marks the transfers a known
            issue. (The stride is closed by NET-059: both readers take 16
            bytes an entry.)
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "33727-33736")

        DocMarkdown(#"""
        Device streams: unchanged. `StreamContext` has no conformer outside
            tests, and no source names the object kind `stream`
            (`tarwin-object/Sources/TarwinObject/ObjectKind.swift:18`) or
            raises `OVERRUN` for one: the two user-space rings that count
            overruns are drivers' own (`drivers/mac-audio`, `drivers/mac-hid`),
            not kernel-mediated.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "33737-33742")

        DocMarkdown(#"""
        GPU devices, buffers and fences: the fence and doorbell contexts
            have kernel conformers (`KernelFenceContext`,
            `KernelGpuDoorbellContext`, GP-052) over `FenceCallMachine` and
            `DoorbellCallMachine`, which tests implement (section 22).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "33743-33746")

        DocMarkdown(#"""
        Power and thermal: `PowerCallBridge`
            (`tarwin-power/Sources/TarwinPowerCalls/PowerCallBridge.swift:64`)
            conforms to `PowerCallContext` over `PowerCallHost` and
            `PowerCallUserMemory`, which no source outside tests implements; no
            source outside tests names the object kind `wakeLock`, so no
            `WakeLock` object is made (section 26).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "33747-33752")

        DocMarkdown(#"""
        Random: **gap, "reseeds them when the kernel reports a
            virtual-machine generation change".** The kernel side returns the
            generation with each seed and requires the caller to compare it
            with a shared observation before every draw
            (`tarwin-security/random/Sources/TarwinRandomCore/Epoch.swift:23`
            to `:45`; `TarwinRandomCalls/RandomCalls.swift:5`), and
            `ThreadRandom.fill` takes that observation as a `RandomEpochSource`
            (`libtessera/Sources/LibTesseraNative/Random.swift:13`). Nothing
            conforms to `RandomEpochSource` outside
            `Tests/LibTesseraNativeTests/FastPathTests.swift:161`, and nothing
            conforms to `KernelRandomCallContext` or `RandomCallContext`
            outside tests: no kernel publishes the generation to a process and
            no process reads it. The generation itself is read from the
            platform by `tarboot` (`Sources/Tarboot/QEMUGeneration.swift`,
            `Q35GenerationTable.swift`) and by the W1 bootstrap on aarch64
            (`tessera/build/tarwin/Sources/TarwinW1Bootstrap/KernelGeneration.swift`).
            The specification named no way
            for the kernel to report a change; corrected (TW-042: a read-only
            page mapped into every process, section 10.4). The two providers
            of `Random.fill` still take different words (section 10).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "33753-33772")

        DocMarkdown(#"""
        Diagnostics: `LogCallContext` is implemented by tests and the
            target probe, `TraceCallContext` by tests, `DebugCallContext` and
            `CrashReporterContext` by nothing outside tests; crash reporting
            is as section 11.4 records it (the re-read of 4230).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "33773-33776")

        DocMarkdown(#"""
        The row "Processes and jobs" on a target, and section 11.5, at 5565.
          The target probe (`libtessera/Tests/TargetProbe`) now makes the job
          calls and `Process.current` from the unprivileged process on the
          three instruction sets: `JobControlCalls` and `ProcessCurrentCalls`
          over `KernelTaskContext` and the kernel's task space, with the
          process started holding a handle to the root job. It checks a job
          made under the caller's, a looser policy refused at creation and by
          `Job.setPolicy`, `Manage` required, a process refused as a job,
          freeze, thaw, kill, a killed job admitting nothing, and at the end
          the job reclaimed with only the root left. A test composition, like
          the rest of the probe; processes and threads are not created in it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "33778-33788")

        DocMarkdown(#"""
        **Gap, section 11.5 (a job with no process left that can have none
            again signals TERMINATED):** `Job.kill` of a job that is already
            empty publishes nothing. `JobControlCalls` kills with
            `tree.kill(key)`
            (`tarwin-syscall/providers/Sources/TarwinObjectCalls/JobControlCalls.swift:161`),
            the form without an observer, and `JobTree.publishTerminationIfDead`
            (`tarwin-object/Sources/TarwinObject/JobTree.swift:505`) marks the
            job's exactly-once publication as made there. The kill that
            `KernelTaskContext.withJob` makes afterwards with `jobTerminated`
            as its observer
            (`tarwin-syscall/providers/Sources/TarwinCallKernel/TaskContext.swift:220`)
            then finds it already published, so the object's signal word never
            gains TERMINATED and a waiter on the job sleeps for ever. A job
            emptied after the kill is not affected: its last `detach` carries
            the observer. Seen on all three targets in the probe (a wait on the
            killed job timed out) and on the host:
            `libtessera/Tests/LibTesseraNativeTests/TaskKernelTests.swift`
            (`killingAnEmptyJobTerminatesIt`) marks the signal a known issue,
            and the probe does not ask for it. The fix is the provider's or the
            tree's (kill through the context's observer, or do not mark the
            publication made when there is no observer); neither is
            LibTessera's.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "33789-33810")

        DocMarkdown(#"""
        The rows "Time" and "Random" on the process side, at 5802 (LT-031,
          LT-032). The two gaps the re-read of 4581 records for them in the
          library are closed. "Time": `ArchitecturalCounter`
          (`libtessera/Sources/LibTesseraNative/Counter.swift`) conforms to
          `CounterSource` with one ordered counter instruction per instruction
          set (`libtessera/Sources/LibTesseraCounter/counter.S`), and
          `TimePage(page:)` uses it; `Tests/check-embedded.sh` assembles the
          routine for the three targets, requires exactly one counter
          instruction in it and links it with the library, and
          `Tests/LibTesseraNativeTests/SharedPageTests.swift` reads clocks from
          a page `TimePageWriter` calibrated at the host's counter with no
          kernel entry (x64 host here; the aarch64 and rv64 routines are
          assembled, not executed). "Random": `GenerationPage`
          (`GenerationPage.swift`) conforms to `RandomEpochSource` over the page
          of TW-042, with the layout and place of LT-031; the same tests draw
          through `ThreadRandom` against it, reseed when the page changes, draw
          nothing from an unpublished or half-replaced page, and read while
          another thread replaces the generation without seeing a torn one.
          **Gaps that remain:** no kernel source maps a page at
          `GenerationPage.address` or writes those words, so the layout has a
          reader and a test writer only; the target probe does not read the
          generation page. Since LT-039 the target probe's process reads
          Monotonic and Boottime through a time page the kernel half publishes
          with `TimePageWriter`, with the counter the kernel half grants the
          unprivileged mode (`libtessera/Tests/TargetProbe/machine.S`), on the
          three targets under QEMU: no kernel entry, readings that never go back,
          and the kernel's own answer between two page readings. The page there
          is a copy inside the process's block, not a read-only mapping at the
          Appendix A.2 address (the probe has no memory manager), and a suspended
          page is not run on a target.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "33812-33841")

        DocMarkdown(#"""
        Folded at 11219 (LT-046, the change of 11201; read, not run here),
          the Random row. `libtessera/Tests/LibTesseraNativeTests/RandomKernelTests.swift`
          (9 tests) runs `ThreadRandom` over `GenerationPage` through
          `dispatchCall` into `tarwin-security/random`'s `RandomCalls`, whose
          test context draws each seed from a real `KernelRandom`. On all
          three call ISAs it checks that a thread's output is the stream of
          the one seed the kernel gave it, two threads get different seeds, a
          restored virtual machine gives nothing until the kernel receives
          fresh entropy, two copies of one snapshot share no output, a seed of
          another generation is not used, the entropy accounting bounds the
          seeds given, and a seed the kernel cannot deliver seeds nothing.
          This narrows the row's integration gap: the library's words and the
          security package's provider are now shown to agree. **What stands:**
          the machine parts are still the test (`KernelRandomCallContext`,
          hardware samples, generation reports and the generation page); no
          kernel composition implements them, no kernel maps the page at the
          Appendix A.2 address, and the two incompatible `Random.fill`
          providers of section 10 are still both present.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "33842-33859")

        DocMarkdown(#"""
        Folded at 6370 (the change of 6253; read, tests not run), the Time
          row with §17.2.
          `libtessera/Tests/LibTesseraNativeTests/TimerKernelTests.swift`
          drives LibTessera's `TimerCalls` over the kernel's own timer space
          (`TarwinIPCKernel.KernelTimerSpace`), with the test as the clock and
          as each CPU's timer interrupt. It shows the two sides agree on the
          call's form. It is a composition made by a test: the linked kernel
          still does not list `TarwinIPCKernel`, so the gap of the Time row
          stands.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "33860-33868")

        DocMarkdown(#"""
        Folded at 8572 (LT-038, the change of 8421; read, tests not run),
          the Namespace row ("Kernel `Node`, `File` and `Watch` objects over
          TRFS and file-system servers (section 20.4)").
          `libtessera/namespace-tests/` (`LibTesseraNamespaceTests`, 14
          tests in `NamespaceKernelTests.swift`) runs LibTessera's namespace
          and file calls through `dispatchCall`, on the three ISAs' argument
          conventions, into `NamespaceCalls` and `FileIoCalls` over
          `KernelFileSpace` and a TRFS volume formatted in host memory. It
          is a package of its own because one SwiftPM graph cannot hold both
          `trfs/kernel` and `tarwin-ipc/kernel` (the decision's reason).
          Before it, the row's two halves had been tested apart.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "33870-33880")

        DocMarkdown(#"""
        **Gaps that stand**, in the test file's own words: the test
            supplies "what no kernel composition links to the file space
            yet", the media, the completion port's queue, the bytes of a
            Memory object and the Namespace service's answers. Nothing
            registers the `Namespace` resource and there is no Namespace
            service, as above; "file-system servers" are reached by none of
            the 14 tests. The package is in no entry of the host-suite
            registry. LT-038's row has two cells and no reason (section 38).
            It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "33881-33889")

        DocMarkdown(#"""
        Folded at 9247 (LT-040 and PR-048 to PR-050, the changes of 9205 and
          9246; read). Of the "gap that remains" of the entry "After 6690"
          above: the four `PerformanceSession` calls are now run from
          LibTessera's methods into the kernel's own provider
          (`Tests/LibTesseraNativeTests/PerformanceSessionKernelTests.swift`,
          13 tests; section 28's entry of this sequence), and the tests' own
          decoding of them is removed; `Probe.attach` has a kernel provider
          (`tarwin-probe/probe-kernel`, section 27's entry of this sequence)
          but LibTessera's tests do not yet enter it, and keep their decoding
          (LT-040: "`Probe.attach` still has no provider, so its test
          decoding stays", written before 9246 landed). Whether the seven
          words LT-035 sends are the seven PR-048 takes was compared here by
          reading both rows: the same seven in the same order (resource,
          family, point, image address and length, map names' address and
          count); PR-048 adds that the image buffer ends with the 3,373-byte
          detached signature, which LT-035's "the signed image" does not
          state. Not shown by a run. Still missing: delivery of a session's
          sample records to its owner. Host evidence only.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "33890-33907")

        DocMarkdown(#"""
        Read at 9247: the entry above on LT-039 (the target probe's time
          page; written by the change of 9167) and the restored rows LT-034
          and LT-035 were compared with `docs/decisions.md` and stand; the
          statement "LT-034 and LT-035 are still not rows" in section 38's
          counts is of before 9167.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "33908-33912")

        DocMarkdown(#"""
        Folded at 9418 (EX-171, the change of 9276; read), LibTessera.md
          section 20.3 with §9.2 (rights are kernel-enforced). `System.info`
          has a kernel conformer: `KernelTaskContext` conforms to
          `SystemInfoContext` over a `SystemInfoMachine`
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/SystemInfo.swift:216`,
          `:234`). Five topics are written once into one pinned page by
          `PublishedSystemInfo.init` (`:103`) and copied with no lock; Session
          is the calling process's identity, koid and job.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "33913-33920")

        DocMarkdown(#"""
        Not in the specification, chosen by EX-171: the page's layout and
            who fills it, and that Session is not in it. LibTessera 20.3's
            "shared read-only page mapped at init" is not met yet: the page
            is copied from by the call, and no source maps it into a process.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "33921-33924")

        DocMarkdown(#"""
        **Gaps that stand.** `SystemInfoMachine` has no conformer outside
            the package's test host
            (`Tests/TarwinCallKernelTests/Host.swift:703`), and nothing outside
            tests constructs a `PublishedSystemInfo`. The hosted kernel
            conforms its own context to `SystemInfoContext` separately
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/DiagnosticsIntegration.swift:43`),
            so two implementations of the call exist. EX-171 is a row of
            `tarwin-syscall/decisions.md` only.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "33925-33932")

        DocMarkdown(#"""
        Folded at 9418 (LT-041, the change of 9268; read): the time
          service's three train-private calls as LibTessera methods; see the
          section 17 entry of the same date. They are outside LibTessera's
          public index, as §9.4 keeps them to the holder of `Clock`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "33933-33936")

        DocMarkdown(#"""
        Folded at 9598 (LT-042, the change of 9528; read, run):
          `Probe.attach` as LibTessera
          packs it now enters the kernel-side provider in a test
          (`ProbeKernelTests`), which supersedes the sentence above that
          LibTessera's tests do not yet enter that provider and keep their
          own decoding (LT-040); see the section 27 entry of the same date.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "33937-33942")

        DocMarkdown(#"""
        Folded at 10157 (LT-043; see section 16 for what it does), §31's
          row "Channels and IPC (section 10) | Channels, wire format v1
          unchanged, and synchronous calls (section 16)": the waiting reply
          of IP-082 has its LibTessera method. LT-043 gives as its reason
          that "Section 31 requires a typed call for every kernel operation";
          the section's text is the table of mechanisms and the sentence
          that every LibTessera guarantee is enforced by the kernel, and has
          no such requirement in those words (the LibTessera owner's to
          cite from LibTessera.md instead). It changes no status.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "33944-33952")

        DocMarkdown(#"""
        Folded at 12129 (LT-049, the change of 12055), §31's Time row. The
          native backend now implements the row's syscall-free half for the
          three page clocks exactly as section 17's entry records: no fallback
          trap when the page cannot answer, `BadState` locally, and kernel calls
          only for `ProcessCpu` and `ThreadCpu`. **Gaps:** no process of a booted
          system yet receives the page through the process-creation path, and
          every other standing LibTessera composition gap of this section is
          unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "33954-33961")

        DocMarkdown(#"""
        Folded at 12584 (LT-051 and LT-052, the change of 12562; read, the
          target probe not run), §31's rule that process generation reads observe
          the machine without entering the kernel. LibTessera's target probe now
          publishes a generation page immediately after the time page with
          constants independent of the reader, and the unprivileged half builds
          `GenerationPage` at that address, reads the virtual-machine generation
          1,000 times and asserts the kernel gate was never entered
          (`libtessera/Tests/TargetProbe/User.swift:655` to `:672`). LT-051 also
          removes Swift arrays from the DeviceRoot record path: node/event
          records decode in fixed stack scratch and the sixteen possible MMIO
          apertures sit inline in `DeviceRootApertures`
          (`libtessera/Sources/LibTesseraNative/DeviceKit.swift:107` to `:145`,
          `:175` to `:192`), which is Embedded-profile evidence rather than a
          semantic change. **Gaps:** the probe was not run here, it is a target
          fixture rather than the product kernel's generation page, and no real
          kernel composition publishes that page to processes. The section's
          unknown-generation and attacker-model gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "33963-33979")

        DocMarkdown(#"""
        LT-055 adds the user side of the power service's train-private resource
          calls (PW-110 through PW-116): wake-lock and wake-source pages, thermal-zone
          registration/sample/removal/state, polling grants, frequency ceilings,
          network wake patterns, process-energy accounts and synchronous shutdown
          initiation, in `libtessera/Sources/LibTesseraNative/PowerService.swift`.
          `PowerServiceKernelTests` runs every method through the production
          `PowerServiceCalls` decoder on aarch64, x64 and rv64 argument passing.
          **Gaps:** host evidence only; no power service process or kernel composition
          consumes this surface, and the composition gaps of PW-110 through PW-116
          stand. The sleep operation has since been numbered (PW-117) and exposed by
          LT-057 below.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "33981-33991")

        DocMarkdown(#"""
        LT-056 adds the user side of the train-private WorkInterval calls of
          section 12.4/EX-188: create, join, leave, begin and complete in
          `libtessera/Sources/LibTesseraNative/WorkIntervals.swift`.
          `ObjectKernelTests.workIntervalCallsReachTheKernelObjectOwner` runs every
          method through the production `WorkIntervalCalls` decoder and
          `KernelWorkIntervalSpace` on aarch64, x64 and rv64 argument passing.
          **Gaps:** host evidence only; no train composition yet wires the provider
          into the scheduler's production kernel composition.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "33993-34000")

        DocMarkdown(#"""
        LT-057 adds the user side of `Power.sleep` (sections 26.1–3, PW-117):
          suspend-to-idle and connected standby modes and the nine synchronous sleep
          outcomes in `libtessera/Sources/LibTesseraNative/PowerService.swift`.
          `PowerServiceKernelTests.powerSleepReachesTheKernelDecoderWithEveryOutcome`
          runs both modes through the production `PowerServiceCalls` decoder on
          aarch64, x64 and rv64 argument passing, checks every outcome word's typed
          decoding and refuses an unknown outcome as `BadState`. **Gaps:** host
          evidence only; no power service process consumes the surface, and the
          kernel-composition gaps of PW-117 stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "34002-34010")

        DocMarkdown(#"""
        Read at 13327: the LT-056 and LT-057 entries immediately above, written
          into this file by the implementation changes of 13202 and 13285, are
          accurate as far as they go. Both are thin native marshals with host
          decoder evidence, not public LibTessera.md contract amendments and not
          proof of a consumer. For work intervals the implementation-absence part
          of open question 26 is now superseded; for power sleep the kernel-path
          and machine-composition gaps of PW-117/PW-118 stand. Neither change makes
          §1.2's native-object coverage target conformant, because no production
          train service, application or linked kernel exercises either surface.
          Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "34012-34021")

        DocMarkdown(#"""
        Folded at 15123 (LT-065, the change of 14643; read, tests not run),
          §31's launch startup surface. `LaunchInfo(bytes:)` is now a strict
          borrowing view of the untrusted launch Memory: the object stays within
          the cross-backend 64 KiB bound, the vector within 512 arguments of at
          most 4,096 bytes, every String field is valid wire UTF-8, intent stays
          opaque, and a present URL is nonempty and control-free
          (`libtessera/Sources/LibTesseraNative/Startup.swift:80` to `:157`).
          `launchInfoCreateURL` writes the typed URL field rather than adding it
          to the argument vector and uses the same bounds (`:170` to `:245`).
          The tests cover maximum bounds, Unicode, opaque intent, malformed
          strings, invalid URLs and oversized objects
          (`Tests/LibTesseraNativeTests/FastPathTests.swift:306` to `:350`).
          **Gaps:** host library evidence only; no production launcher/kernel
          composition is shown exchanging launch memory, and §31's other native
          composition gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "34023-34037")

    }
}
