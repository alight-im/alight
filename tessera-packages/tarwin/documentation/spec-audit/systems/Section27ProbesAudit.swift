import DocKit

/// Specification audit for §27, Probes. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 30035–30594.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§27 Probes — Partial", path: "tarwin/spec-audit/systems/27-probes")
enum Section27ProbesAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 30035–30594. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "30035-30594")
            .docAttribute("audit-source-sha256", "ec9c2ab856d4a2fcb4398e1b7a6bdf62136a6f633dabe0be9ddbceabf27f8a17")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15931, 15945 and 15996; read, not run), §27.2
          and §27.4. Probe populations are now part of scale conformance, and
          probe-image sealing/verification storage is hardened as recorded in section
          25. The central log now records PR-057's canonical shared-ring memory
          implementation and PR-061's instruction-fetch-synchronization rule; those
          rows document existing mechanism rather than adding a new compile-service
          path in this interval. No end-to-end signed-probe production composition or
          physical performance-counter acceptance changed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "30037-30044")

        DocMarkdown(#"""
        Folded at 15879 (the change of 15785, PR-060; read, not run), §27.4
          with §25.3. Live verified-probe train trust is now a two-slot
          canonical-wire revocation directory: an authenticated train member is
          copied into the inactive fixed slot before validation, validated in
          that exact copy, required to be a permitted monotone update of the
          current member and then atomically published. Each slot's open bit
          and reader count share one atomic word, so a writer closes new readers
          before draining and rewriting a slot; lookups remain binary searches
          in canonical wire bytes, allocate nothing and scan neither probe nor
          update history. Until the first train installs, trust lookups fail
          closed (`tarwin-probe/verified/Sources/TarwinProbeVerified/TrainTrust.swift`).
          Host scale tests only; no booted compile service or kernel attach path
          uses the directory. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "30046-30058")

        DocMarkdown(#"""
        Folded at 15710 (the change of 15670; read, not run), §27.4 with
          §25.3. Verified probe loading gains its production-shaped trust
          source: immutable public-key halves pinned by the device-key trust
          record, external this-device provenance, the device key's certificate
          serial and the current train's validated canonical revocation member,
          with revocation lookups as binary searches so verification cost never
          depends on the number of probes attached or previously verified
          (`tarwin-probe/verified/Sources/TarwinProbeVerified/Trust.swift`),
          plus scale benchmarks. Host tests only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "30060-30068")

        DocMarkdown(#"""
        Folded at 15557 (the change of 15527; read, not run), §27. The new
          `tarwin-probe/verified` package loads probes under verification: a
          verified probe image, wire admission outcomes and the attach-wire
          admission itself against a verification-trust boundary
          (`tarwin-probe/verified/Sources/TarwinProbeVerified/Admission.swift:15`
          to `:62`). Host-tested admission mechanism; the standing hook-site
          gap is unchanged. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "30070-30076")

        DocMarkdown(#"""
        Folded at 15432 (the change of 15394; read, not run), §27.2. Probe
          rings now have one authoritative shared-memory layout and consumer:
          byte 0 producer head, byte 64 consumer tail, records at byte 128,
          power-of-two sequence reduction, attach-time cursor reset plus exact
          record clearing, and tail publication only after a complete record is
          accepted (`tarwin-probe/Sources/TarwinProbe/RingMemory.swift:1` to
          `:56`, `:475` onward). This remains package-local evidence; no live
          probe service or kernel attach path outside tests consumes it. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "30078-30086")

        DocMarkdown(#"""
        Folded at 14096 (the change of 14050, OB-097; read, not run):
          `HostedObservation`
          (`tarwin-trace/observe/Sources/TarwinObserveHosted/HostedObservation.swift`)
          is the hosted machine's fixed-boot observation composition: one pinned
          `ProbeDispatcher` with a running-image slot for exactly each machine
          CPU, hook storage for the six kernel-wide hook points plus reserved
          startup points, and a `KernelObserver` over `HostedObserverPlatform`.
          It deliberately does not arm the per-CPU instruction meter, which
          remains a separate boot action. Its test composes the pieces on a
          two-CPU hosted machine, but a search finds no caller outside that test:
          no booted kernel or hosted kernel composition instantiates it, attaches
          probes through it, or uses its dispatcher in trap recovery. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "30088-30100")

        DocMarkdown(#"""
        Folded at 13808 (the change of 13786, OB-093; read, not run), §27.2
          rule 2's run-time instruction meter. `CpuCounters.armInstructionMeter`
          (`tarwin-trace/counters/Sources/TarwinCounters/CpuCounters.swift:304` to
          `:331`) claims one hardware counter for the rest of the boot, counts
          kernel-retired instructions with user counting off, and never gives that
          slot to a session; `readInstructionMeter` (`:336` to `:357`) widens a
          narrow free-running counter from sequential per-CPU reads. The comments
          correctly state the composition rule: without a meter a kernel must not
          attach probes. **Gap:** a search finds no caller outside the counter
          package's own tests, so no booted kernel or probe dispatcher yet arms or
          reads this meter. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "30102-30112")

        DocMarkdown(#"""
        Folded at 13659 (the change of 13610, AC-047; read, not run), §27.4
          rule 3 and §34.1. `probes.overhead` now measures an attached compiled and
          verified native tracepoint probe on target: seven repetitions each compare
          4,096 unarmed hook hits with 4,096 armed hits through the hook point,
          native entry trampoline and dispatcher, capture the best difference, and
          assert exact entry/drainage behavior. The QEMU case deliberately does not
          apply the 50 ns verdict; that remains the physical reference archive's
          `probe.trivial-ns` budget. This is measurement-path evidence, not proof
          of the reference-device performance target. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "30114-30122")

        DocMarkdown(#"""
        §27.2: budget `tarwin-probe/compiler/Sources/ProbeAnalysis/Analyze.swift:139`.
          §27.3: hook kinds `tarwin-probe/Sources/TarwinProbe/Profile.swift:24`.
          §27.4: device-key probe role
          `tarwin-probe/Sources/TarwinProbeSecurity/SignatureVerification.swift:78`.
          §27.3 hook sites: `tarwin-probe/Sources/TarwinProbe/HookPoint.swift`
          (`ProbeHookPoint.hit`, `filterPacket`, `filterEndpoint`, `ProbeHookDirectory`),
          typed contexts `HookContext.swift`; §27.4 rule 3 publish and drain through a
          point `HookAttach.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "30124-30131")

        DocMarkdown(#"""
        §27.1/§27.2 front end: `tarwin-probe/compiler/Sources/ProbeFrontend`
          (`lowerProbeModule`, `verifyProbeModule` in `Lower.swift`) reads the module
          `swiftc -emit-ir` prints for a probe compiled with
          `tarwin-probe/compiler/kit/ProbeKit.swift` (`Compile.swift` gives the
          arguments) and lowers what `tarwin_probe_entry` reaches to the term graph
          `worstCase` checks: loop bounds and value ranges `Ranges.swift`, control
          flow `Flow.swift`, PR-035 to PR-038. Tests run on compiler output for all
          three architectures (`compiler/tests/ProbeFrontendTests`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "30132-30139")

        DocMarkdown(#"""
        §27.4 rule 1 linking and §27.2 rule 4 helpers: `linkProbeObject`
          (`tarwin-probe/compiler/Sources/ProbeLink/Link.swift`, PR-040) links the
          compiler's object for all three architectures into the relocation-free
          text of the canonical image: entry veneer with the landing pad, helper
          stubs through the helper vector (`ProbeHelperVector`, PR-039), only what
          the entry reaches. The kernel side is
          `tarwin-probe/Sources/TarwinProbe/Helpers.swift` (`ProbeHelperFrame`, the
          seven helpers over the pinned maps, `ProbeMapLock`, `probeKeyedHash`,
          `ProbeHelperFrames.run`, PR-041) and the entry symbols
          `Sources/TarwinProbeEntries/Entries.swift`. `compiler/tests/ProbeLinkTests`
          compiles the fixture probes, links them and, on an x64 host, maps the text
          below a filled vector and runs it against real maps.
          **Gap:** no architecture port maps the vector, defines
          `tarwin_probe_current_frame` or consults `ProbeImageExtents` (PR-042) in
          its trap handler yet, so a trap inside a probe image is not turned into a
          failed hit on a booted kernel. The installed compiler emits no
          return-address signing or shadow-stack instructions for the freestanding
          targets, so inside a probe only the entry's landing pad is hardened.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "30140-30157")

        DocMarkdown(#"""
        Scheduler events: `tarwin-sched` raises every committed switch, wake-up
          and migration through `SchedulerMachine.schedulerEvent`
          (`tarwin-sched/Sources/TarwinSched/SchedulerEvents.swift:11`, TS-100); the
          cases map one-to-one onto `ProbeSchedulerEvent`.
          `KernelObserver.schedulerEvent`
          (`tarwin-trace/observe/Sources/TarwinObserveSites/Sites.swift`) forwards
          them to the scheduler hook point and the reporting CPU's trace ring.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "30158-30164")

        DocMarkdown(#"""
        Block and file events: `tarwin-block` raises every request that reached a
          driver and every accepted completion as a `BlockEvent`
          (`tarwin-block/Sources/TarwinBlock/Queue.swift`, `PortBlockQueue.swift`),
          and `trfs` raises file-system server requests and completions as an
          `FsEvent` (`trfs/Sources/TRFS/FsRingSession.swift`) and carries a kernel
          volume's block events through `TrfsBlockLink.observe` (ST-046). The fields
          are those of `ProbeContext.block` and `ProbeContext.file`. `KernelObserver.blockEvent` and `fileEvent` (same file) forward them to
          the block and file hook points, and block events to the trace ring.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "30165-30172")

        DocMarkdown(#"""
        Observation points: `KernelObserver`
          (`tarwin-trace/observe/Sources/TarwinObserve/Observer.swift`, OB-039) owns
          the hook directory and the trace rings, registers the six kernel-wide
          points and has one report function per §27.3 hook and §28.2 event.
          System calls: `dispatchCall` and the three architecture entries
          (`tarwin-syscall/Sources/TarwinSyscall/Dispatch.swift`, EX-132) report
          entry and exit to a `CallObserver`; `KernelCallObserver`
          (`TarwinObserveSites/Sites.swift`, OB-042) forwards them to the calling
          CPU's trace ring and the system-call hook points.
          Page faults (from `PageFault`), interrupts (a bracket around the handler),
          fence signals (from a signal's `FenceReply`) and the three audit events
          (from `HandleMutation`/`MoveInstallResult`, `KernelEntitlements` and a
          created process's KOID) have adapters in
          `TarwinObserveSites/KernelPathSites.swift` (OB-060); the network trace is
          a tap behind the worker's packet filters, `NetWorker.attachNetworkTrace`
          (`TarwinObserveNet/NetworkFilters.swift`, OB-061). Tests:
          `tarwin-trace/observe/tests/TarwinObserveSitesTests/KernelPathSites.swift`,
          `tests/TarwinObserveNetTests/NetworkTrace.swift`.
          **Gap:** no booted kernel image constructs it yet, so no trap handler,
          fence call, handle-table caller, entitlement check or process creation
          calls these adapters.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "30173-30193")

        DocMarkdown(#"""
        Network filters: `tarwin-net/Sources/TarwinNet/PacketFilter.swift`
          (packet filter, NET-026) and `EndpointFilter.swift` (endpoint filter,
          NET-034) take a handler per hook token; `NetWorker.attachPacketProbe` and
          `attachEndpointProbe`
          (`tarwin-trace/observe/Sources/TarwinObserveNet/NetworkFilters.swift`,
          OB-043) install the armed hook point's `filterPacket`/`filterEndpoint`
          there, and the probe's packet helper reads the worker's packet through
          `ProbePacket` (`tarwin-probe/Sources/TarwinProbe/Helpers.swift`, PR-043).
          Tests: `tarwin-trace/observe/tests/TarwinObserveNetTests/NetworkFilters.swift`.
          **Gap:** no booted kernel image registers the points and calls the attach
          functions when a probe is armed.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "30194-30204")

        DocMarkdown(#"""
        **Gap:** the callers of `tarwin-object`'s handle table and of
          `tarwin-security`'s entitlement masks do not hold an observer, so §27.3's
          security audit hook does not fire in a kernel path; the adapters they
          call are `auditHandleCreation`, `auditEntitlementCheck` and
          `auditProcessCreation` (OB-060).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "30205-30209")

        DocMarkdown(#"""
        Re-read clause by clause at 2645. The entries above stand (the
          searches were repeated: `tarwin_probe_current_frame` is declared only
          at `tarwin-probe/Sources/TarwinProbeEntries/Entries.swift:10`, and
          `ProbeImageExtents` is used only by the package and the fuzz target).
          Added:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "30210-30214")

        DocMarkdown(#"""
        §27.3, rows "Tracepoint", "Function entry and exit" and "Security
            audit": the report functions are `KernelObserver.tracepoint`,
            `functionEntry`, `functionExit` and `audit`
            (`tarwin-trace/observe/Sources/TarwinObserve/Observer.swift:375`,
            `:384`, `:395`, `:364`). **Gap:** none has a caller outside tests, the
            fuzz target and the conformance guest. No kernel package declares a
            tracepoint, and nothing makes "an exported kernel function" a hook
            site: there is no list of exported functions, no compiled-in site and
            no patching of an entry (terms searched outside tests:
            `.tracepoint(cpu`, `.functionEntry(cpu`, `.functionExit(cpu`,
            `.audit(cpu`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "30215-30225")

        DocMarkdown(#"""
        §27.2 rule 3 ("created as kernel objects with fixed capacities"):
            the four kinds are `ProbeMapKind`
            (`tarwin-probe/Sources/TarwinProbe/Profile.swift:49`), their owners
            `ElementMap.swift`, `HashMap.swift` and `RingMap.swift`, sized by one
            plan (PR-015). **Gap:** the specification defines no call that creates
            a probe map and the call table has one probe call, `probeAttach`
            (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:146`); the
            maps reach `attachSignedProbeImage` through its `attachmentMap`
            closure, which only tests, the fuzz target and the guest supply.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "30226-30234")

        DocMarkdown(#"""
        §27.4 rule 1 ("The compile service verifies ... compiles ... and
            signs it with the device key in the probe role"): verification,
            compilation, linking and signing are the host libraries of
            `tarwin-probe/compiler` (`ProbeAnalysis/CompileSign.swift:64`,
            `Sign.swift:17`, `signProbeDeviceImage`). There is no compile service
            on a device and no device key behind the signer outside tests.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "30235-30240")

        DocMarkdown(#"""
        §27.4 rule 2 ("Attaching a probe requires the `Probe` resource ...
            and a signed probe whose declared hook and maps match the
            attachment"): `attachSignedProbeImage`
            (`tarwin-probe/Sources/TarwinProbe/ObjectAuthority.swift:31`) checks
            the registered `Probe` resource object (`resources.authorizes(resource,
            kind: .probe)`, `:44`) before it parses anything, then the manifest's
            hook identifier and maps (`Native.swift:43`, PR-010). **Gap:** no
            system-call provider dispatches call 65544: outside `tarwin-probe`
            the only sources that name `probeAttach` are the number tables of
            `tarwin-syscall` and LibTessera's backend, so no process can attach a
            probe to any kernel. Open question 15 is about which resource a packet
            filter needs.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "30241-30252")

        DocMarkdown(#"""
        §27.4 rule 3 ("≤ 50 ns per hook hit on reference devices"): not
            measured on any device; the conformance guest has no overhead case
            (§34), and the host figures of `tests/TarwinProbeTests/HelperScaleBenchmarks.swift`
            are of helpers, not of a hook hit on a target.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "30253-30256")

        DocMarkdown(#"""
        Folded at 3525 (PR-044 and PR-045, the change of 3086; read, not
          run: `tests/NativeHitProbe/run.sh` needs QEMU for the three ISAs and
          was not started). Three things §27 needed and did not have:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "30257-30259")

        DocMarkdown(#"""
        §27.4 rule 1 ("under the kernel profile's code model and
            hardening"), and on whose stack a probe runs: a
            probe's machine code obeys a code model (no red zone, no
            floating-point or vector register), which the compile path enforces
            twice, by the flags it gives the compiler and by refusing
            (`codeModel`, `tarwin-probe/compiler/Sources/ProbeFrontend/Lower.swift:279`)
            any reachable function whose attributes do not state it. The
            specification says nothing of a probe's use of the interrupted
            stack or of vector state; PR-044 records the rule.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "30260-30268")

        DocMarkdown(#"""
        A probe that traps (the specification has no rule for it: §27.2
            rule 1 has "Defined semantics only", and Swift's own run-time checks
            end in a trap; PR-038, PR-042: such a hit is a failed hit): the
            dispatcher enters an image
            through `tarwin_probe_enter`
            (`tarwin-probe/Sources/TarwinProbeEntryAsm/Enter.S`), which records
            the callee-saved registers, and a trap inside a recorded image
            extent is answered by `probeTrapResume`
            (`Sources/TarwinProbeEntries/Entries.swift:128`), which unwinds that
            hit alone.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "30269-30278")

        DocMarkdown(#"""
        §27.4 rule 1: `tarwin-probe-build`
            (`compiler/Sources/tarwin-probe-build`, `ProbeBuild/Build.swift`)
            compiles, verifies and links a probe source into an image on the
            host, and `tests/NativeHitProbe` runs such images natively on QEMU
            for aarch64, x64 and rv64, as its README states, with a bare image
            playing the kernel.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "30279-30284")

        DocMarkdown(#"""
        **Gaps that stand:** no architecture port's trap handler calls
        `probeTrapResume` (the only callers are that probe's own vectors;
        searched in the sources of the three `tarwin-arch-*` packages and of
        `tessera/build/tarwin-kernel`), and `TarwinProbeEntries` with its
        assembly is not in the kernel's module list, so in the linked kernel
        a probe that trapped would be a kernel fault and a panic (§30.1).
        The trampoline's shadow-stack paths (GCS, CET, Zicfiss) have not run
        (the probe's README, "Not covered here"). `tarwin-probe-build` does
        not sign: the compile service on a device and its device key are
        absent as before, and call 65544 still has no provider. §27.4 rule
        3's 50 ns is still unmeasured on a target; the native probe checks
        results, not time.
        """#)
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "30285-30296")

        DocMarkdown(#"""
        PR-046 (the dispatcher): what a composition needs between a hook
          point's `enter` and a pinned image is now one type,
          `ProbeDispatcher` (`tarwin-probe/Sources/TarwinProbeEntries/Dispatcher.swift`).
          The image word is the address of a `ProbeLoadedImage` (entry, text
          extent, hook family, pinned maps); `enter(image:cpu:context:packet:)`
          builds the helper frame from it and enters through the trampoline,
          `currentFrame(cpu:)` is what `tarwin_probe_current_frame` returns, and
          `trapResume(programCounter:cpu:)` answers the trap handler from the
          image the CPU's current hit entered, with no table of attached images.
          Evidence, on an x64 Linux host with the process as the kernel
          (`compiler/tests/ProbeLinkTests/Dispatcher.swift`): the compiled
          tracing probe and packet filter entered for a tracepoint record and a
          packet context, a context of another hook family refused before the
          image runs, traps inside the running image, in a hit that interrupted
          another and in other text, and the cost of a hit at 4 and 200,000
          attached images. **Gaps that stand:** no architecture port and no
          kernel composition constructs it (it has run on no target; the three
          callers above are that test file's), `tests/NativeHitProbe` still
          enters images by hand over `ProbeImageExtents`, and nothing builds a
          `ProbeLoadedImage` from an attach call, since call 65544 has no
          provider.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "30297-30317")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 3633. No gap closed
          and none was found. The searches of the
          entries above were repeated in the sources of every package and of
          `tessera/build`, outside tests, the fuzz targets, the probes and the
          conformance guest: `probeTrapResume`, `tarwin_probe_current_frame`,
          `ProbeImageExtents`, `attachSignedProbeImage` and
          `signProbeDeviceImage` are named only inside `tarwin-probe`;
          `KernelObserver` and `ProbeHookDirectory` are constructed by nothing;
          the report functions for tracepoints, function entry and exit and
          audit, the three audit adapters and the three network attach
          functions have no caller; `probeAttach` is named outside the package
          only by the number tables
          (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:146`,
          `conformance/Sources/Acceptance/SyscallCalls.swift:153`). The kernel
          image build lists `TarwinProbe` and `TarwinProbeSecurity`
          (`tessera/build/tarwin-kernel/build-kernel.sh:127`, `:128`) and not
          `TarwinProbeEntries`, and no source of the kernel composition
          imports either, so the link keeps none of it. Confirmed present, by
          clause: §27.2 rule 1's four refusals and rule 2's "No recursion" are
          `assembly`, `targetIntrinsic`, `rawPointerConversion`,
          `unmanagedInstruction`, `indirectCall` and `recursion`
          (`tarwin-probe/compiler/Sources/ProbeFrontend/Lower.swift:17`, `:18`,
          refused at `:468`, `:538`, `:545`, `:548`, `:573`); rule 2's count
          and §32's map capacity are `Profile.swift:6` and `:8`; §27.3's eight
          rows are the eleven hook kinds of `Profile.swift:26` to `:36` (entry
          and exit, and system-call entry and exit, are two kinds each, and
          block and file events are two).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "30319-30345")

        DocMarkdown(#"""
        Folded at 6700 (PR-047, the change of 6642; read; the run of
          `conformance/check-probes-guest.sh` started here is recorded at the
          end of this entry), §27.2, §27.3 and §34.1. The conformance guest
          now enters compiled probes on the three targets
          (`conformance/guest/Sources/GuestCases/ProbesNative.swift`, ten
          cases at `:1453` to `:1465`: `probes.maps-and-rings`,
          `probes.helper-isolation` and one `probes.hook.*` for each of the
          eight rows of §27.3). Its `build.sh` builds `tarwin-probe-build` for
          the host and has it compile, verify and link five probes of the
          guest's own (`conformance/guest/probes/`) for the machine's
          architecture; a case copies a text below a helper vector page and
          the kernel's dispatcher enters it through the entry trampoline, the
          image answering `tarwin_probe_current_frame`
          (`conformance/guest/Sources/GuestMain/ProbePort.swift:6`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "30347-30360")

        DocMarkdown(#"""
        Closed in part, the PR-046 entry above ("no architecture port and
            no kernel composition constructs it (it has run on no target")):
            `ProbeDispatcher` is constructed on target by the guest
            (`ProbesNative.swift:250`, `:251`), with `TarwinProbeEntries` in
            the guest's module list (`conformance/guest/build.sh:92`). It is
            still constructed by no kernel: outside the package and its tests
            the guest is its only user, and `TarwinProbeEntries` is still
            absent from `tessera/build/tarwin-kernel/build-kernel.sh`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "30361-30368")

        DocMarkdown(#"""
        **Gaps that stand,** stated by the guest's README
            (`conformance/guest/README.md:319` to `:324`) and by PR-047: the
            instruction meter of §27.2 rule 2 is the case's counter (the guest
            has no retired-instruction meter); no hook site of a running
            kernel calls a hook point (§27.3); no trap is taken inside an
            image on these machines (trap recovery runs in
            `tarwin-probe/tests/NativeHitProbe` only); native hits are entered
            on the boot processor acting as each kernel CPU in turn; no signed
            artifact is loaded, so §27.1 ("signed with the device key") and
            the attach call (65544, no provider) are exercised by no case
            (`probes.signed-native` and `probes.resource` have none); §27.5's
            overhead has no on-target case.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "30369-30380")

        DocMarkdown(#"""
        PR-047 is a row of `tarwin-probe/decisions.md` (`:46`) and not of
            `docs/decisions.md` (section 38).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "30381-30382")

        DocMarkdown(#"""
        Run here at 6700 on QEMU 6.2 (`sh conformance/check-probes-guest.sh`):
            no verdict. The host tool and the aarch64 image were built; the
            run then waited on the machine's compiler queue and ended when the
            workspace's file system went away under it. The ten cases were
            not seen to pass or fail here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "30383-30387")

        DocMarkdown(#"""
        Folded at 9247 (PR-048 to PR-050, the change of 9246; read), §27.4
          rule 2 ("Attaching a probe requires the `Probe` resource (held by
          the trace service and the network service) and a signed probe whose
          declared hook and maps match the attachment") and §27.1. The call
          has a provider over the native call context:
          `ProbeAttachCalls`
          (`tarwin-probe/probe-kernel/Sources/TarwinProbeKernel/ProbeAttachCalls.swift:43`),
          `KernelProbeContext.attachProbe` (`KernelProbeContext.swift:152`)
          and `KernelProbeSpace` (`KernelProbeSpace.swift:111`), with Probe
          objects, image slots, loaded-image records and map owners from fixed
          slabs (`ProbeSlab.swift`). This supersedes "no `CallProvider`" in
          the §10 entry and "no kernel call provider decodes" for
          `Probe.attach` in the §31 entry. The resource handle is checked
          type first, then for `Inspect`, then against the registered `Probe`
          resource; the buffer (image followed by its detached signature) is
          copied once into the probe's slot and the signature decided over
          that copy before a byte is parsed; a probe stays attached until its
          object is destroyed, and `settle` (`KernelProbeSpace.swift:414`)
          detaches with no lock held, keeping the image sealed while hits are
          still inside it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "30388-30407")

        DocMarkdown(#"""
        Not in the specification, chosen by PR-048 to PR-050: the seven
            words of the call, the refusal for each failure, the rights of
            the new handle, and that a map handle is a `Memory` object handle
            with `Read` and `Write` whose pages the kernel pins (PR-049: "The
            spec defines no probe-map object type or creating call"). The
            last answers, for the implementation, what the §31 entry recorded
            as missing ("no call creates a probe map or maps a ring's storage
            and cursors into a process"): the service creates and maps the
            memory itself. §27.2 rule 3 has maps "created as kernel objects
            with fixed capacities" and §9 lists no probe-map object type; in
            PR-049's reading the kernel object is the `Memory` object and the
            capacity is the signed manifest's. The rule can also be read as
            asking for a map object of its own, which is open question 44.
            No text was changed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "30408-30421")

        DocMarkdown(#"""
        **Gaps that stand.** `ProbeCallMachine`
            (`KernelProbeSpace.swift:34`: the device-key check, sealing and
            unsealing the text, pinning a memory object's pages, the hash
            key) has no conformer outside the package's test host, and no
            source outside `tarwin-probe` imports `TarwinProbeKernel`
            (searched the sources and scripts of every package and of
            `tessera/build`), so no kernel dispatches the call, verifies a
            probe against the device key or seals its text.
            `check-embedded.sh` compiles the module for the targets without
            linking it. PR-048 to PR-050 are rows of
            `tarwin-probe/decisions.md` only; §1.4 rule 1 names
            `docs/decisions.md`. LibTessera's tests still carry their own
            decoding of the call (LT-040's last sentence). Host evidence only
            (`ProbeSpaceTests.swift`, 7 tests, and one benchmark). The status
            stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "30422-30436")

        DocMarkdown(#"""
        Folded at 9598 (LT-042, the change of 9528; read,
          `ProbeKernelTests` and `ProbeRingReaderTests` run), §27.2 and §27.4 rule 1. **The sentence
          above that LibTessera's tests carry their own decoding of the call
          no longer holds.** `probeAttach(probe:image:hook:point:maps:)`
          (`libtessera/Sources/LibTesseraNative/Probes.swift:79`) packs the
          call as PR-048 and PR-049 decode it, refuses before the call an
          image longer than `ProbeLimits.signatureBytes`, a hook point of
          zero, more than 64 maps and an invalid or repeated map handle, and
          `ProbeKernelTests`
          (`libtessera/Tests/LibTesseraNativeTests/InstrumentKernelTests.swift:49`,
          three tests) enters `ProbeAttachCalls` over `KernelProbeSpace`
          (`ProbeKernel.swift`; `libtessera/Package.swift:29`, `:32` take
          `tarwin-probe` and `TarwinProbeKernel`). `ProbeRingReader`
          (`Probes.swift:156`) reads a ring map's records from the mapped
          memory. So the caller's words and the provider's are shown the same
          by a run. **What stands:** the importer is a test target and no
          kernel dispatches `Probe.attach` (the entry of 9418 above). The
          status stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "30437-30454")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 10557 (last re-read
          at 3633). No gap closed in a kernel; one finding is new (the
          filters' maps, below). No change landed in `tarwin-probe` since
          PR-050 (9246): its `decisions.md` ends there. Run here, all
          passing: nine tests of `tarwin-probe` (the effect matrix, the hit
          and verdict rules, the `Probe` resource authority, the dispatcher's
          host budget) and `hookSiteCostStaysInsideTheTrivialProbeBudget`,
          `ProbeSpaceTests` of `tarwin-probe/probe-kernel` (7), and the 34
          tests of `tarwin-probe/compiler`'s `ProbeAnalysisTests`. Not run:
          `tests/NativeHitProbe/run.sh`, `conformance/check-probes-guest.sh`
          and the front end's and linker's tests, which compile for the
          three targets.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "30456-30467")

        DocMarkdown(#"""
        §27.1 ("Probes are how Tarwin is extended at run time: there are
            no loadable modules"): **stands as a gap in every kernel.** The
            searches of 3633 and 9247 were repeated in the sources and
            scripts of every package and of `tessera/build`, outside tests,
            fuzz targets, probes and the conformance guest.
            `probeTrapResume` and `signProbeDeviceImage` are named only
            inside `tarwin-probe`; `attachSignedProbeImage` outside it only
            by a comment of the observer
            (`tarwin-trace/observe/Sources/TarwinObserve/Observer.swift:38`);
            `KernelObserver` is constructed only by tests; `ProbeDispatcher`
            and `tarwin_probe_current_frame` are used outside the package by
            the conformance guest and LibTessera's test host only; no source
            but `libtessera/Package.swift` and its test host takes
            `TarwinProbeKernel`, and `ProbeCallMachine` has that one
            conformer besides the package's own test host; `probeAttach` is
            named by the number tables, LibTessera's caller and tests. The
            linked kernel's module list has `TarwinProbe` and
            `TarwinProbeSecurity`
            (`tessera/build/tarwin-kernel/build-kernel.sh:157`, `:158`; they
            were `:127`, `:128`) and not `TarwinProbeEntries`,
            `TarwinProbeKernel` or any module of `tarwin-trace/observe`, and
            no source under `tessera/build/tarwin-kernel/Sources` names a
            probe type, so the image keeps nothing of the section.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "30468-30490")

        DocMarkdown(#"""
        §27.2 rule 2 ("a verified worst-case instruction count of at
            most 1,000,000"): the verifier's bound is as before
            (`Profile.swift:6`). The run-time meter the hook point reads on
            each side of an entry is `KernelObserverPlatform.retiredInstructions`
            (`Observer.swift:11`, read at `:116`, `:331`, `:352`). **Gap,
            not stated by an entry before:** the protocol has no conformer
            outside the tests of `tarwin-trace/observe`, and no architecture
            package reads a retired-instruction counter for it (searched for
            `retiredInstructions` and "retired-instruction" in every
            package's sources), so on a target the bound is the verifier's
            alone; the conformance guest says the same of its own meter
            (the entry of 6700).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "30491-30502")

        DocMarkdown(#"""
        §27.2 rule 3 and §27.3, **new finding: a filter probe may touch
            no map and no ring.** `effectAllowed`
            (`tarwin-probe/Sources/TarwinProbe/Profile.swift:40`) gives the
            packet filter its four verdicts, the endpoint filter two, and
            neither `mapAccess` nor `ringWrite`. It is enforced three times:
            the verifier refuses a filter's map load, map store, hash helper
            and ring helper
            (`compiler/Sources/ProbeAnalysis/Analyze.swift:129`, `:131`,
            `:168`), the map owners refuse (`ElementMap.swift:24`,
            `HashMap.swift:68`, `RingMap.swift:29`), and the native helpers
            fault the hit (`Helpers.swift:306`, `:346`), which for a filter
            is a dropped packet (PR-034). Reads are refused with writes:
            `hashLookup` and `mapLoad` go the same way. Tests hold it
            (`tests/TarwinProbeTests/HookMatrix.swift:27`, `:28`, `:39`,
            `:40`; `compiler/tests/ProbeAnalysisTests/Cost.swift:63`), and
            the guest's three filters use no map. This follows the table's
            "Effect allowed" column to the letter ("Verdict (pass, drop,
            redirect to an endpoint, mark)") and no decision row records the
            reading (searched `tarwin-probe/decisions.md` and
            `docs/decisions.md`). The sentence under the table, "No probe
            can change kernel state other than its maps, its rings and its
            verdict", and rule 3 ("State lives in probe maps") except no
            hook. As implemented a filter can keep no count and consult no
            table the network service fills, so its verdict is a function of
            the packet and the context lanes only. Whether the column is the
            whole of what a filter may do is open question 46. It is recorded
            as a finding about an unrecorded choice, not as a deviation: the
            text allows the reading.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "30503-30530")

        DocMarkdown(#"""
        §27.3, the eight rows: unchanged in the package (the eleven
            kinds, `Profile.swift:26` to `:36`). The packet verdicts reach
            the network worker, which acts on each: `PacketFilterVerdict`
            (`tarwin-net/Sources/TarwinNet/PacketFilter.swift:27`), redirect
            and mark at `NetWorker.swift:362`, `:364`, `:434`, with a
            redirect to something that is not a live endpoint dropped
            (PR-012). **Standing:** the three rows with no site (tracepoint,
            function entry and exit, security audit) have none still, and
            for the other five the sites raise events that only a
            constructed observer forwards, which no kernel has.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "30531-30540")

        DocMarkdown(#"""
        §27.4 rule 1 ("signs it with the device key in the probe role"):
            as at 9247. No compile service exists on a device and no kernel
            composition names the keyring (section 25's entry of 10377), so
            there is no device key for the role; `tarwin-probe-build` does
            not sign.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "30541-30545")

        DocMarkdown(#"""
        §27.4 rule 2 ("requires the `Probe` resource (held by the trace
            service and the network service)"): the provider's check is as
            the entry of 9247 has it. **Standing, with section 9's entry of
            10344:** no resource object is created at boot, so nothing
            registers a `Probe` resource or hands one to a service, and
            neither service exists as a process of a booted system. Open
            question 15 stands.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "30546-30552")

        DocMarkdown(#"""
        §27.4 rule 3 ("≤ 50 ns per hook hit on reference devices"):
            unmeasured on any target. Two host tests carry the figure and
            were not cited here before:
            `trivialProbeDispatcherStaysWithinTheFiftyNanosecondBudget`
            (`tests/TarwinProbeTests/Overhead.swift:24`) times `runProbe`
            (`Runtime.swift:48`), the closure form that only tests, the fuzz
            target and the guest's portable cases call, not the native entry
            through `ProbeDispatcher`; its limit is 50 ns in an optimized
            build and 150 ns in the debug build `swift test` makes, which is
            the one that ran here. `hookSiteCostStaysInsideTheTrivialProbeBudget`
            (`HookPointScaleBenchmarks.swift:32`) times the hook point with
            closures for the meter and the entry. Both say of themselves
            that they are regression measurements and not the reference
            device's. The conformance guest has no overhead case (the entry
            of 6700).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "30553-30567")

        DocMarkdown(#"""
        The status stays Partial.
        """#)
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "30568-30568")

        DocMarkdown(#"""
        Folded at 13181 (PR-055, the change of 13181; read, tests not run),
          §27.4 rule 1's requirement that the compile service sign the verified
          probe with the device key. `buildAndSignProbe`
          (`tarwin-probe/compiler/Sources/ProbeBuild/Build.swift:188` to `:241`)
          binds canonical evidence to the exact image bytes and invokes the two
          device-key operations without exposing private key bytes.
          `tarwin-probe-build` (`Sources/tarwin-probe-build/main.swift:15` to
          `:23`, `:139` to `:201`) now has a host/offline composition: a 32-byte
          development seed enters a temporary keyring, derives the probe-role
          Ed25519 and ML-DSA-65 halves under context `probe device`, and writes
          the canonical ELF immediately followed by its detached hybrid
          signature, the exact byte string `Probe.attach` copies. `BuildSign.swift`
          parses the image back and verifies both signature halves. **Gaps:** the
          seed mode is host development evidence, not the production compile
          service; no kernel composition attaches one of these signed images, and
          the §27.4 rule 3 hook-hit overhead still has no native target
          measurement. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "30570-30586")

        DocMarkdown(#"""
        Folded at 15123 (FZ-042 and FZ-043, the changes of 14611 and 14672;
          read, targets not run), the network-hook rows of §27.3. The fuzz
          evidence recorded in section 21 proves the packet-helper boundary the
          network hooks expose: bounded big-endian reads, exact scalar context,
          immutable packet memory and exact attachment lifetime. It does not
          exercise probe verification, attachment authority or a kernel hook
          site; those gaps of this section stand unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "30588-30594")

    }
}
