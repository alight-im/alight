import DocKit

/// Specification audit for §10, System calls. Status: Mechanism.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 15908–16693.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§10 System calls — Mechanism", path: "tarwin/spec-audit/foundation/10-system-calls")
enum SpecAudit10SystemCalls {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Mechanism")
            .docAttribute("audit-status", "mechanism")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 15908–16693. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "15908-16693")
            .docAttribute("audit-source-sha256", "693a845fe10b2c7c606d4761122726211487ce06db307adab14bb1920b714263")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 17363 (the changes of 17335 and 17363; read, not run), hosted
          user-mode evidence. The hosted Mach transport now refuses a send whose
          total message size is not representable at Mach's four-byte user-wire
          granularity: because the wire carries no separate inline payload length,
          padding would become payload rather than transport alignment. Complex port
          ownership remains exact after the correction. `GateReplyPort` then makes
          gate reply ownership exact across failure: a receive-phase timeout,
          interruption, death or malformed arrival retires the receive right because
          the kernel may still owe it an answer indistinguishable from a later reply;
          a send-phase failure owes none and keeps the port. This is real macOS
          transport mechanism evidence, not yet the complete composed Tarwin
          system-call gate or target acceptance. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "15910-15921")

        DocMarkdown(#"""
        Folded at 17235 (the change of 17230; read, not run), hosted user-mode
          evidence for HS-004's gate shape. `HostMachTransport` now owns simple
          Mach message transport beneath the hosted gate and task-host command
          channel: sending borrows a send right and copies it, a request can make
          a send-once reply right from a borrowed receive right, and received
          reply-right ownership ends exactly once: a successful answer moves the
          right into the reply, while failure, cancellation or destruction releases
          it. Port sets receive through borrowed members, complex descriptor
          messages are rejected before payload bytes are trusted, audit trailers
          expose the sender process identity at Mach's rounded boundary, and Linux fails
          closed. This is a real macOS primitive with host tests, not yet the
          composed Tarwin system-call gate, dispatcher evidence or target
          acceptance. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "15923-15935")

        DocMarkdown(#"""
        Folded at 16204 (the changes of 16202 and 16203; read, not run), §10.2 and
          §10.3. The rv64 preemption probe now exercises user-copy fault recovery at
          the architectural boundary. x64 integrates FRED as an event-entry path:
          single-level event stacks, exact MSR programming/readback, a validated
          aligned assembly entry point, and trap-frame preservation of the FRED event
          information, event data and CS words needed for matching architectural
          return. These are probe and host-mechanism advances, not completion of the
          system-call conformance matrix. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "15937-15944")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15916, 15956, 15966, 15968, 16005, 16141 and
          16154; read, not run), §10.1 and §10.2 with §34. Launch/job, vector-state,
          thread-control-block and call-observer inputs now have exact edge oracles
          rather than only happy-path provider tests, and the user-trap probe's
          train-edge expectation was corrected to the ABI distinction it runs under.
          The x64 and rv64 user-mode entry probes now exercise the architectural
          system-call instruction boundary in both directions on their emulators. This
          is meaningful entry evidence, but it does not replace the missing
          three-architecture linked-kernel syscall suite or provider composition. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "15946-15955")

        DocMarkdown(#"""
        Folded at 15783 (the changes of 15747, 15750, 15756 and 15780;
          read, not run), §10.1 to §10.3 and §11. The hosted registry now
          marks the development-only system-call evidence with `hosted.` keys
          (`hosted.syscall.dispatch-origin-arguments`,
          `hosted.syscall.user-copy-fault-isolation`), so it cannot be mistaken
          for the section 34 acceptance keys even though it drives the real
          dispatcher and user-copy routines. The new `syscall-dispatch` fuzz
          target drives `dispatchCall` directly with hostile provider and
          observer doubles across the three ISAs' register-capacity and saved-PC
          rules; normalized inputs cover unassigned numbers, arity and scratch
          boundaries, tail-copy boundaries and partial copy failure, while an
          independent oracle applies §10.2's gathering rule and the
          entry-then-exit observer rule (FZ-047). The edge package adds exact
          oracles for x64 `rcx`/`r11` control-state preservation versus the
          result registers of all three ISAs (EX-204) and for restartable
          blocking publication: condition first, published waiter, then a
          serialized condition/token recheck, with a terminal token winning a
          simultaneous condition (EX-205). TL-007's `LifecycleCalls` also
          composes the process, job and thread providers behind one
          allocation-free `CallProvider`; section 11 has the lifecycle entry.
          All are host evidence; none is a linked-kernel dispatch. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "15957-15978")

        DocMarkdown(#"""
        Folded at 15710 (the change of 15698, EX-200; read, not run), §10.1.
          The per-process system-call range is now write-once for kernel-made
          processes: the kernel composition pins the range at creation and no
          later call can widen it. Host-tested composition. The hosted
          conformance gained the dispatcher and user-copy cases of this
          section's suite rows at 15639 and 15677 (the §34 entry). No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "15981-15987")

        DocMarkdown(#"""
        Folded at 15580 (the change of 15572, EX-199; read, not run), §10.1.
          The call layer now carries the per-process system-call range: process
          creation admits the range and the call context enforces it
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/ProcessCreation.swift`,
          `CallContext.swift`). Host-tested composition; no linked kernel
          dispatches through it. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "15989-15994")

        DocMarkdown(#"""
        Folded at 15557 (the change of 15545; read, not run), §10.1. The
          syscall edge package now pins completion error exactness: completion
          wire kinds form one closed enumeration with exact issue reporting
          (`tarwin-syscall/edge/Sources/TarwinSyscallEdge/CompletionExactness.swift:5`
          to `:28`), benchmarked. Host tests only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "15996-16000")

        DocMarkdown(#"""
        Folded at 15432 (the change of 15392; read, not run), §10.1 and
          §10.2. Exact dispatch now has architecture trap entries: aarch64
          accepts only the exact EL0 `svc #0` shape and 31-register frame,
          validates library-origin exceptions, preserves non-result registers
          and carries stop/bad-origin outcomes; x64 consumes the architectural
          `syscall` frame and returns the four contract result words
          (`tarwin-syscall/edge/Sources/TarwinSyscallEdge/ExactTraps.swift:1` to
          `:69`, `:416` onward). **Composition gap:** no production caller
          outside the edge package was found, so these exact entries are not
          wired into live architecture vectors. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "16002-16011")

        DocMarkdown(#"""
        Folded at 15365 (the change of 15292; read, not run), §10.4. Exact
          dispatch now returns `.stopCaller` after a successful `Thread.exit` as
          well as `Process.exit`, so the trap composition switches off the exiting
          stack instead of resuming it (`tarwin-syscall/edge/Sources/TarwinSyscallEdge/ExactDispatch.swift:90`
          to `:101`). This is correct edge semantics; the larger exact-dispatch
          composition gap of round 106 remains. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "16013-16018")

        DocMarkdown(#"""
        Folded at 15319 (the change of 15269; read, not run), §10.1. The
          older `TarwinSyscall.dispatchCall` now makes the same train-edge
          distinction the exact edge does: a number outside the generated
          `TarwinCall` table is refused as invalid input before the provider is
          consulted, while an assigned number with no provider is unsupported
          (`tarwin-syscall/Sources/TarwinSyscall/Dispatch.swift:112` to `:130`).
          The architecture trap adapters call this dispatcher, so the correction
          is on real mechanism paths; the newer `TarwinSyscallEdge` composition
          gap recorded in round 106 is unchanged. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "16021-16029")

        DocMarkdown(#"""
        Folded at 15225 (the change of 15172, EX-196 to EX-198; read, not
          run), §10.1 to §10.3 and the §11.1 freeze edge. `TarwinSyscallEdge`
          distinguishes a train-unassigned number (`InvalidArgument`) from an
          assigned number without a provider (`Unsupported`), terminates a call
          from outside LibTessera's code range, validates or copies the argument
          tail before invoking a provider, returns copy failure as
          `InvalidArgument`, reports insufficient kernel scratch as `Internal`,
          and gives completion, timeout, cancellation and termination one
          exactly-once seq-cst claim (`tarwin-syscall/edge/Sources/TarwinSyscallEdge/ExactDispatch.swift:31`
          to `:99`; `RestartingUserCopy.swift`; `RestartSemantics.swift`). The
          implementation is host-tested and benchmarked, but `dispatchExactCall`
          has no caller outside the package's tests at this sequence, so the
          linked kernel still does not dispatch user system calls through it.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "16032-16045")

        DocMarkdown(#"""
        §10.1: `tarwin-loader/Sources/TarwinLoader/PlainImageBindingInstallation.swift:295`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "16048-16048")

        DocMarkdown(#"""
        §10.2: per-architecture traps
          `tarwin-syscall/Sources/TarwinSyscall/{Arm64Trap,X64Trap,Rv64Trap}.swift`;
          status word `Entry.swift:28`; sorted call index
          `tarwin-syscall/Sources/CallIndex/Catalogue.swift:67`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "16049-16052")

        DocMarkdown(#"""
        §10.3: `tarwin-syscall/Sources/TarwinSyscall/UserCopy.swift`; over the
          architecture's unprivileged routines,
          `tarwin-syscall/arch-copy/Sources/TarwinUserCopy/`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "16053-16055")

        DocMarkdown(#"""
        §10.4: time page `tarwin-time/Sources/TarwinTime/TimePage.swift:21`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "16056-16056")

        DocMarkdown(#"""
        §10.5: ring bounds `tarwin-ipc/Sources/TarwinIPC/Ring.swift:21`; polling
          turn `tarwin-ipc/Sources/TarwinIPCObservers/PortCalls.swift:110`, the
          dedicated CPU's pass and Power-policy admission
          `tarwin-ipc/Sources/TarwinIPCObservers/RingPolling.swift:71`, which ports
          a CPU polls `tarwin-ipc/Sources/TarwinIPC/RingPollDirectory.swift:108`.
          At 2486 (IP-055) a submission record can carry any asynchronous system
          call, not only the core object set: opcode namespace one holds the
          train's call number (`tarwin-ipc/Sources/TarwinIPC/PortSubmissions.swift:74`,
          `:267`) and the ring's work hands it to
          `PortRingAsyncCallBackend.submitCall`
          (`tarwin-ipc/Sources/TarwinIPCObservers/RingExecution.swift:76`).
          In the native kernel a ring-backed port is created by
          `KernelPortContext.createRingPort` and entered through the context's
          `PortEnterCaller` conformance
          (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelPortContext.swift`,
          IP-060); the range is pinned through `PortCallMachine.pinPortRing` for
          the port's whole life and returned by `KernelPortSpace.settle`
          (`tarwin-ipc/kernel/Tests/TarwinIPCKernelTests/PortRingTests.swift`,
          `PortRingBenchmarkTests.swift`).
          **Gap (§10.5 rule 1, "in a Memory object shared between the process and
          the kernel"):** `pinPortRing` has an implementation over `tarwin-mm`'s
          Memory objects in `PortRingPins` (`tarwin-ipc/ring-memory`, IP-083), but
          no kernel composition conforms to `PortCallMachine` yet. The dedicated
          polling CPU's pass is driven from the native port space by
          `KernelRingPoller` over `KernelPollSpace`
          (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelRingPolling.swift`,
          IP-084; tests and scale benchmark
          `tarwin-ipc/kernel/Tests/TarwinIPCKernelTests/RingPollingTests.swift`).
          **Gap:** no kernel composition makes a `KernelPollSpace`, runs a
          `KernelRingPoller` or `KernelRingChannelPoller` on a CPU, or calls
          `grant` with the Power policy.
          **Gap (§10.5 rule 2, "LibTessera writes operations (I/O, timers, waits,
          channel operations) to the submission ring"):** nothing conforms to
          `PortRingAsyncCallBackend` or `PortRingBackend` outside
          `tarwin-ipc/tests/TarwinIPCTests/RingExecutionTests.swift`, so no I/O
          call of another package is submitted through a ring yet.
          Narrower at 5905 (IP-076) for channel operations: see section 16's
          entry at 5955.
          The writing half exists: `libtessera/Sources/LibTesseraNative/Submissions.swift`
          (`SubmissionRing`, LT-019, LT-020) writes waits, timers, channel
          operations and asynchronous calls, and
          `libtessera/Tests/LibTesseraNativeTests/SubmissionRingTests.swift` has
          `PortSubmissions` and `CorePortRingWork` take them from the same memory.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "16057-16099")

        DocMarkdown(#"""
        On a target: `tarwin-syscall/tests/UserTrapProbe/run.sh` enters an
          unprivileged process under QEMU on aarch64, x64 and rv64; its system
          calls reach the trap decoders, `dispatchCall`, `UserCopy` and five
          providers composed with `CallProviderRouter` inside `UserCopyProvider`
          (`HandleCalls`, `EventCalls`, `ObjectWaitCalls`, `WaitCalls`,
          `NamespaceCalls`), compiled against a concrete context with allocation
          forbidden. Since EX-134 the context of the first four is the package's
          own `KernelCallContext` over a `KernelObjectSpace`
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/`); only the machine
          under it (`ProbeMachine`) and the namespace boundary are the probe's. It checks the result registers and preservation of every
          other register (§10.2), the argument block of a nine-argument call
          (§10.2 rule 2), InvalidArgument for a faulting buffer or block (§10.3),
          termination for a call outside LibTessera's code (§10.1), signals and
          level-triggered Object.wait on an Event and an EventPair (§9.6), and
          the non-sleeping outcomes of Sync.wait32 and Sync.wake (§15.2).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "16100-16114")

        DocMarkdown(#"""
        Gap: that probe's entry code is its own. The linked kernel installs each
          architecture package's trap vectors
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Arch{Aarch64,X64,Rv64}.swift`
          `archInstallTraps`, IM-015), but its exception dispatch classifies and
          halts: no system call is dispatched from it and there is no user process
          to make one. The probe has one thread and no timer, so no call made from
          a user process has slept and been woken, and only the calls of those
          five providers have been made from one.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "16115-16122")

        DocMarkdown(#"""
        Gap, read at 2430: a call provider under
          `tarwin-syscall/providers/Sources/` decodes and validates the wire shape
          and hands the operation to a context protocol. No source under
          `tessera-packages/tarwin/` outside tests conforms to any of them except
          `PowerCallContext` (`tarwin-power/Sources/TarwinPowerCalls/PowerCallBridge.swift`).
          (Corrected at 2449: `tarwin-syscall/channel-calls` takes
          `HandleRetirement` as a generic constraint and does not conform to it;
          its conformers are the hosted kernel's `Retirement` and probes.) Eighteen have
          conformers only in the hosted kernel
          (`tessera/build/tarwin-hosted/Sources/TarwindKernel/`, TarwinHosted.md):
          `ChannelCreateContext`, `CurrentThreadContext`, `EventNamespace`,
          `ExitingProcessContext`, `HandleCallContext`, `JobControlContext`,
          `ObjectPropertyContext`, `ObjectWaitContext`, `PinnedWaitWord`,
          `ProcessControlContext`, `ProcessLaunchContext`, `ThreadControlContext`,
          `ThreadExitContext`, `ThreadManagementContext`, `ThreadObjectContext`,
          `ThreadSpawnContext`, `TimeCallClock`, `WaitQueueContext`. Nineteen
          have none outside tests, in the hosted kernel or anywhere:
          `ChannelCallContext`, `CrashReporterContext`, `CurrentProcessContext`,
          `DebugCallContext`, `EndpointIoContext`, `FileIoContext`,
          `LogCallContext`, `MemoryObjectContext`, `NamespaceContext`,
          `ObjectWaitAsyncContext`, `ObjectWaitParkContext`, `PresenceContext`,
          `RandomCallContext`, `StreamContext`, `SystemInfoContext`,
          `ThreadCreationContext`, `TimeDetailsSource`, `TraceCallContext`,
          `WaitCallContext`. (Found by searching every Swift source of
          `tessera-packages/tarwin` and `tessera-packages/tessera/build` for each
          protocol name; the subsystem packages have call layers of their own, such
          as `tarwin-mm/Sources/TarwinMM/MemoryCalls.swift` and
          `tarwin-ipc/Sources/TarwinIPCObservers/PortCalls.swift`, which were not
          matched to these protocols.) So for the native kernel the calls of these
          providers end at a protocol with nothing behind it; section 1.4 rule 3
          does not count that as an implementation of the call.
          (Checked at 3010 by building it: the hosted kernel no longer compiles, so
          those eighteen conformers are source that does not build. `swift build
          --target TarwindKernel` in `tessera/build/tarwin-hosted` stops at
          `Sources/TarwindSigning/Admission.swift:95`, where `verifyHybridSignature`
          is ambiguous between `TarwinLoader` and `TarwinW0Verify`; with that call
          qualified it stops at six conformances that have fallen behind their
          protocols: `Retirement` lacks `HandleRetirement.lastHandleClosed(koid:kind:)`
          (`Calls.swift:18`), `CallContext` lacks `WaitQueueContext.liveOwner32`
          (`Calls.swift:25`, which still has the earlier `owner(of:ifEqualTo:)`),
          its `launch` takes `initialHandles` where `ProcessLaunchContext` passes
          the copied `initialEntries` (`LaunchExecution.swift:113`), it lacks
          `EndpointCallContext.copyOutSlice` (`EndpointRegistration.swift:9`),
          `HostedMemoryCallContext` has the array forms of `MemoryCallContext`'s
          `copyIn(address:into:)` and `copyOut(address:from:)`
          (`MemoryObjects.swift:132`), and `HostedSchedulerMachine` lacks the
          floating-point and CPU-accounting hooks of `SchedulerMachine`
          (`Scheduling.swift:154`). No test of `TarwindKernelTests` can run until
          it builds.)
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "16123-16171")

        DocMarkdown(#"""
        Narrowed by EX-134: `KernelCallContext`
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/CallContext.swift`)
          is a package source that conforms to `HandleCallContext`,
          `EventNamespace`, `WaitCallContext`, `WaitQueueContext`,
          `ObjectWaitContext` and `ObjectWaitParkContext`, and `KernelRetirement`
          to `HandleRetirement`. It is held to the kernel profile on the three
          ISAs (`tarwin-syscall/tests/check-kernel-profile.sh`), its sleeping,
          waking, cancelling and timing-out paths run on host threads
          (`providers/Tests/TarwinCallKernelTests`), and the user-trap probe runs
          its non-sleeping paths on the three targets. Since EX-135 it also conforms to `ObjectPropertyContext` and `ThreadObjectContext`, with the info record of each type asked of `CallMachine.objectInfo`; the `Job`, `Process` and `Thread` records are produced by `KernelTaskSpace.objectInfo` (EX-163). Still a **Gap:** nothing in
          `tessera/build/tarwin-kernel` conforms to `CallMachine` or composes the
          context, so the linked kernel dispatches none of these calls; and the
          other protocols listed above are as they were.
          Recounted at 2531 by matching each protocol name in the inheritance
          clause of every type and extension declaration outside tests (generic
          constraints left out): of the thirty-seven, eight are met by
          `KernelCallContext` (`EventNamespace`, `HandleCallContext`,
          `ObjectPropertyContext`, `ThreadObjectContext`, `WaitCallContext` and
          `ObjectWaitParkContext`, and through those two `WaitQueueContext` and
          `ObjectWaitContext`), twelve only by the hosted kernel, and seventeen by
          nothing: `ChannelCallContext`, `CrashReporterContext`,
          `CurrentProcessContext`, `DebugCallContext`, `EndpointIoContext`,
          `FileIoContext`, `LogCallContext`, `MemoryObjectContext`,
          `NamespaceContext`, `ObjectWaitAsyncContext`, `PresenceContext`,
          `RandomCallContext`, `StreamContext`, `SystemInfoContext`,
          `ThreadCreationContext`, `TimeDetailsSource`, `TraceCallContext`.
          Since EX-136 `KernelTaskContext` (`TarwinCallKernel/TaskContext.swift`)
          also meets `CurrentProcessContext`, `CurrentThreadContext`,
          `ExitingProcessContext`, `JobControlContext`, `ProcessControlContext` and
          `ThreadExitContext`, so `CurrentProcessContext` leaves the last list and
          the other five are no longer met only by the hosted kernel.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "16172-16202")

        DocMarkdown(#"""
        Re-read clause by clause at 2550. Present and unchanged: §10.2 the three
          register conventions (`Arm64Trap.swift`, `X64Trap.swift`,
          `Rv64Trap.swift`), rule 1 `syscallStatus` (`Entry.swift:26`), rule 2 the
          argument block (`Dispatch.swift:138`, `syscallTailBytes`
          `Entry.swift:13`), rule 4: `call-index` sorts the names of
          16-libtessera.md section 23 and writes one generated file to both sides
          (`tarwin-syscall/Sources/CallIndex/Driver.swift:26`); the kernel's
          `CallNumbers.swift` and
          `libtessera/app/Backend/Tarwin/CallNumbers.swift` are byte for byte the
          same at 2550 (compared here, 174 numbers). The tool is run by hand
          (`swift run call-index`, `--check` in the host suites,
          `conformance/Sources/HostSuites/Registry.swift:268`), not by a build.
          §10.4 time page: sequence word, clock parameters and UTC words
          (`tarwin-time/Sources/TarwinTime/TimePage.swift:5`), at the first page
          of the top 2^36 bytes of the user range (`:83`, Appendix A.2). §10.5
          rule 1 and rule 4: 64-byte records and 64 to 65,536 entries
          (`tarwin-ipc/Sources/TarwinIPCObservers/PortCalls.swift:58`, `:209`),
          completions held in the port's slab while the ring is full
          (`tarwin-ipc/Sources/TarwinIPC/CompletionPort.swift:74`, state `held`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "16203-16221")

        DocMarkdown(#"""
        **Gap, §10.1 ("The loader records the address range of LibTessera's code
          in each process"):** the loader computes the range
          (`tarwin-loader/Sources/TarwinLoader/SystemCallRange.swift:22`) and stores
          it in `ImageLoadRegistration.systemCallRange`
          (`ImageLoadRegistration.swift:13`), which no source reads. The launch
          contract has a field for it
          (`tarwin-task/Sources/TarwinTaskCore/LaunchContract.swift:42`,
          `SyscallRange`, `:123`), and no source outside the tests constructs a
          `SyscallRange` or a launch contract. The dispatcher takes the range as an
          argument (`libraryCode`, `Dispatch.swift:117`); the callers that pass one
          are the user-trap probe, the W1 bootstrap and the hosted kernel, each
          with a range of its own making. So no path carries the loader's range to
          the trap entry.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "16222-16234")

        DocMarkdown(#"""
        **Gap, §10.1 ("terminates the process with `TARWIN-S0001`"):** the
          dispatcher answers `terminateBadOrigin` and
          `tarwin-trace/observe/Sources/TarwinObserveSites/Diagnostics.swift:111` turns that answer into the
          log entry, but nothing calls that function, and the only code that acts
          on the answer is the probe, the W1 bootstrap (stops,
          `tessera/build/tarwin/Sources/TarwinW1Bootstrap/TrapDispatch.swift:67`)
          and the hosted kernel
          (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Calls.swift:672`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "16235-16242")

        DocMarkdown(#"""
        **Gap, §10.3 ("only through copy routines that use unprivileged loads and
          stores"):** the routines are joined to the system-call layer but no kernel
          composition uses the join. `ArchUserCopy`
          (`tarwin-syscall/arch-copy/Sources/TarwinUserCopy/Aarch64.swift`,
          `X64.swift`, `Rv64.swift`; decision EX-148) conforms to
          `UserCopyPrimitive` over each architecture package's fault-recoverable
          copies (`armCopyFromUser` over `ldtr`/`sttr`, `x64CopyFromUser` over
          `stac`/`clac`, `rvCopyFromUser` over `sstatus.SUM`), and
          `ArchUserCopyFaults` answers where a fault inside one resumes. The
          user-trap probe (`tarwin-syscall/tests/UserTrapProbe`) serves its system
          calls through them on QEMU for the three architectures, faulting copies
          included. `tessera/build/tarwin-kernel/build-kernel.sh` does not compile
          `TarwinUserCopy` or `TarwinCallKernel`, and no `CallMachine` conformer
          exists outside tests and probes. The other call layers reach user memory
          through boundary protocols of their own (`PortWaitUserOutput`,
          `ChannelUserInput`, `ChannelUserOutput`, `PowerCallUserMemory`) with no
          conformer over the routines. The tag check of the same sentence is the
          §13.11 gap.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "16243-16260")

        DocMarkdown(#"""
        **Gap, §10.2 rule 4 ("generated ... by the build"):** see above; a stale
          table fails a host suite, not a build.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "16261-16262")

        DocMarkdown(#"""
        **Gap, §10.4 ("mapped into every process"):** `PublishedClocks`
          (`tarwin-time/Sources/TarwinTime/PublishedClocks.swift:12`) is
          constructed only by the W1 bootstrap
          (`tessera/build/tarwin/Sources/TarwinW1Bootstrap/ClockPage.swift:49`,
          which also maps it, `:31`) and the hosted kernel; no source of
          `tarwin-task`, `tarwin-mm` or `tarwin-loader` maps the page when a
          process is made.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "16263-16269")

        DocMarkdown(#"""
        §10.5 and Appendix A.4: a port's ring pair carries any number of
          submissions and completions; its indices wrap (IP-059, TW-033;
          `tarwin-ipc/tests/TarwinIPCTests/RingIndexWrapTests.swift` runs the
          endpoint, the submission reader and the completion port across 2^32).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "16270-16273")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 4254. Where an entry
          above says otherwise, this one is the later reading.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "16274-16275")

        DocMarkdown(#"""
        **The linked kernel.** `build-kernel.sh` compiles `TarwinSyscall`,
            `TarwinObjectCalls`, `TarwinSyncCalls`, `TarwinKernelCalls`,
            `TarwinChannelCalls` and `TarwinRandomCalls`, and still not
            `TarwinCallKernel`, `TarwinUserCopy`, `TarwinIPCKernel`, `TRFSKernel`
            or `TarwinMMCalls`. Its exception dispatch no longer halts on a
            system call: the `.systemCall` disposition is a kernel-fault panic on
            the three architectures
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:244`,
            `ArchX64.swift:247`, `ArchRv64.swift:160`), which is right for a
            kernel with no user thread and means no call is dispatched there.
            The trap decoders (`dispatchArm64EL0`, `dispatchX64Syscall`,
            `dispatchRv64EL0`) are called by tests, fuzzers, the two target
            probes, the W1 bootstrap and the hosted kernel, and by nothing else.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "16276-16288")

        DocMarkdown(#"""
        **The machine boundary.** `CallMachine`
            (`tarwin-syscall/providers/Sources/TarwinCallKernel/CallMachine.swift`)
            now has seven refinements: `ThreadControlMachine`,
            `ProcessLaunchMachine`, `PortCallMachine`, `ServiceCallMachine`,
            `DeviceCallMachine`, `FenceCallMachine` and `FileCallMachine`. Every
            conformer of the eight is a test host or a probe
            (`tarwin-syscall/tests/UserTrapProbe/Kernel.swift:130`,
            `libtessera/Tests/TargetProbe/Kernel.swift:148` and `:277`, and the
            `Host.Machine` of each `*KernelTests` target). **Gap:** the same as
            at 2550, wider: every kernel-profile context of sections 9, 11, 16,
            19, 20 and 22 stands on a machine nothing provides.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "16289-16299")

        DocMarkdown(#"""
        **The provider contexts, recounted** by matching each protocol name
            in the inheritance clause of every type and extension declaration
            outside tests, probes, fuzzers and the conformance suite. The
            providers under `tarwin-syscall/providers/Sources/` now declare
            thirty-eight context protocols besides `PowerCallContext` and
            `HandleRetirement` (the thirty-seven of 2531 and
            `ProcessCreationContext`). Twenty-one are met by a package source:
            eight by `KernelCallContext` as at 2531; ten by `KernelTaskContext`
            (`CurrentProcessContext`, `CurrentThreadContext`,
            `ExitingProcessContext`, `JobControlContext`,
            `ProcessControlContext`, `ThreadExitContext`, and now
            `ProcessCreationContext`, `ThreadControlContext`,
            `ThreadCreationContext` and `ThreadManagementContext`:
            `TarwinCallKernel/ProcessCreation.swift:69`, `ThreadControl.swift:4`,
            `ThreadSpace.swift`); `ChannelCreateContext` by
            `KernelChannelContext` and `KernelServiceContext`
            (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/`); `FileIoContext` and
            `NamespaceContext` by `KernelFileContext`
            (`trfs/kernel/Sources/TRFSKernel/KernelFileIoCalls.swift:20`,
            `KernelNamespaceCalls.swift:29`). Four are met only by the hosted
            kernel, which did not build at 3010: `PinnedWaitWord`,
            `ProcessLaunchContext`, `ThreadSpawnContext`, `TimeCallClock`.
            (`StreamContext` is met since EX-156 by `KernelStreamContext`,
            `tarwin-syscall/streams`; the kernel composition does not link it.)
            Thirteen are met by nothing: `ChannelCallContext`,
            `CrashReporterContext`, `DebugCallContext`, `EndpointIoContext`,
            `LogCallContext`, `MemoryObjectContext`, `ObjectWaitAsyncContext`,
            `PresenceContext`, `RandomCallContext`, `StreamContext`,
            `SystemInfoContext`, `TimeDetailsSource`, `TraceCallContext`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "16300-16328")

        DocMarkdown(#"""
        **Two providers for one call number.** The call layers of the
            subsystem packages, not matched to these protocols at 2430, were
            matched here by the `TarwinCall` names each `CallProvider` decodes.
            Five of the thirteen protocols above belong to a provider whose
            calls a subsystem package decodes a second time, with a context of
            its own: `Random.fill`
            (`tarwin-syscall/providers/Sources/TarwinKernelCalls/RandomCalls.swift`
            and `tarwin-security/random/Sources/TarwinRandomCalls/RandomCalls.swift`),
            `Memory.create`, `resize`, `slice`, `read` and `write`
            (`TarwinKernelCalls/MemoryObjectCalls.swift` and
            `tarwin-mm/calls/Sources/TarwinMMCalls/MemoryCalls.swift`, which
            decodes all fifteen Memory calls), the fourteen `Endpoint` calls
            (`TarwinKernelCalls/EndpointIoCalls.swift` and
            `tarwin-net/Sources/TarwinNet/EndpointCalls.swift`), `Channel.call`
            (`TarwinKernelCalls/ChannelCallCalls.swift` and
            `tarwin-ipc/Sources/TarwinIPCObservers/BlockingChannelCalls.swift`,
            `AsyncChannelCalls.swift`) and `Object.waitAsync`
            (`tarwin-syscall/providers/Sources/TarwinObjectCalls/ObjectWaitAsyncCalls.swift`
            and `tarwin-ipc/Sources/TarwinIPCObservers/WaitAsyncCalls.swift`).
            The argument counts of each pair agree except for one.
            **Gap (§10.2 rule 4, one table "generated into both LibTessera and
            the kernel"; §31):** the two providers of `Random.fill` take
            different words under the one number. `TarwinRandomCalls` takes one,
            the address of a 32-byte seed (`RandomCalls.swift:19`), which is what
            LibTessera issues (`libtessera/Sources/LibTesseraNative/Random.swift`,
            `libtessera/Tests/LibTesseraNativeTests/FastPathTests.swift:168`);
            `TarwinKernelCalls` takes two, a buffer and a length
            (`RandomCalls.swift:16`), and would refuse LibTessera's call or read
            a length from an unset register. Both modules are compiled into the
            linked kernel; no source composes either, so nothing yet decides
            which answers. `Probe.attach` has a number (`probeAttach`, private
            bank) and decoding functions (`tarwin-probe/Sources/TarwinProbe/Native.swift:14`)
            but no `CallProvider`, as section 27 records.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "16329-16361")

        DocMarkdown(#"""
        §10.1, unchanged: `ImageLoadRegistration.systemCallRange`
            (`tarwin-loader/Sources/TarwinLoader/ImageLoadRegistration.swift:13`)
            is read by the loader's tests only; no source outside tests makes a
            `SyscallRange` or a `ProcessLaunchContract`
            (`tarwin-task/Sources/TarwinTaskCore/LaunchContract.swift:42`), from
            which `ProcessAccessControlState` would carry the range to a context
            restore (`MachineContextRestore.swift:17`). New since 2550: process
            creation exists in the kernel call context (EX-146), and puts the
            range behind `ProcessLaunchMachine.prepareProcess`
            (`TarwinCallKernel/ProcessCreation.swift:53`, "its ... system-call
            range (§11.2 steps 1 and 3)"), which only test hosts implement; the
            `ProcessImage` it returns has no field for the range, so the
            composition that will conform has to keep it for the trap entry
            itself. `terminateBadOrigin` is still acted on by the probes, the
            W1 bootstrap and the hosted kernel only, and
            `KernelLog.report(_:process:pc:cpu:at:)`
            (`tarwin-trace/observe/Sources/TarwinObserveSites/Diagnostics.swift:111`)
            is still called by its tests only.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "16362-16379")

        DocMarkdown(#"""
        §10.2, unchanged. The two `CallNumbers.swift` are byte for byte the
            same at 4254 (176 numbers; 174 at 2550); the tool is still run by
            hand or by the host suite, not by a build. Rule 3: the user-trap
            probe fills every general register, `v0` to `v31`, `f0` to `f31` and
            the low halves of `xmm0` to `xmm15` before each call and compares
            them after (`tarwin-syscall/tests/UserTrapProbe/boot/*-user.S`). On
            aarch64 and rv64 the probe's kernel half never touches those
            registers and its entry does not save them; on x64 the probe's own
            entry saves them with `fxsave64`. So what is shown is that the
            decoders and the dispatcher keep them, not that the kernel's entry
            or a scheduler restores them. Wider x64 state (`ymm`, `zmm`, mask registers) is not
            compared.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "16380-16391")

        DocMarkdown(#"""
        §10.3, unchanged: `ArchUserCopy` conforms to `UserCopyPrimitive` on
            the three architectures and is compiled by the two probes only.
            `PortWaitUserOutput`, `ChannelUserInput`, `ChannelUserOutput` and
            `PowerCallUserMemory` have no conformer outside tests, probes, the
            W1 bootstrap and the hosted kernel; `KernelServiceContext` takes the
            two channel protocols as a generic parameter
            (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceContext.swift:187`),
            so its composition must supply the copy.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "16392-16399")

        DocMarkdown(#"""
        §10.4, unchanged: `PublishedClocks` is constructed by the W1
            bootstrap alone outside tests
            (`tessera/build/tarwin/Sources/TarwinW1Bootstrap/ClockPage.swift:49`);
            the hosted kernel holds a `TimePageWriter` of its own. LibTessera's
            reader exists (`libtessera/Sources/LibTesseraNative/Time.swift:45`,
            `timeRead` at `:86` answers from the page and calls only when it
            cannot).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "16400-16406")

        DocMarkdown(#"""
        §10.5, unchanged: `PortRingBackend` and `PortRingAsyncCallBackend`
            are conformed to by tests and the LibTessera probe
            (`libtessera/Tests/TargetProbe/Kernel.swift:242`, a backend that
            refuses every operation); `RingPollMachine` by tests only, and
            `ringPollPass`, `grantRingPolling`, `suspendRingPolling` and
            `resumeRingPolling` are called by tests only (the policy is
            `DedicatedPollingPolicy`,
            `tarwin-power/Sources/TarwinPowerPolicy/RingPolling.swift:6`; see
            section 26).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "16407-16415")

        DocMarkdown(#"""
        Not rerun in this round: the two target probes
            (`tarwin-syscall/tests/UserTrapProbe/run.sh`,
            `libtessera/Tests/TargetProbe/run.sh`): a run of the first was
            started and was still waiting for the machine's compiler queue when
            this entry was written, so the on-target results above are those of
            the sequences at which they were recorded.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "16416-16421")

        DocMarkdown(#"""
        Folded at 5363 (AH-050, the change of 5296; read, tests not run),
          §10.3 ("only through copy routines that use unprivileged loads and
          stores") on the hosted machine: `HostedUserCopy` has the two bulk members EX-148 added to
          `UserCopyPrimitive`, `loadUserBytes` and `storeUserBytes`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/UserAccess.swift:398`,
          `:409`), one pass a page at a time instead of the boundary's
          word-at-a-time default; a refused store has written the pages before
          the one it stopped at, as the hardware routines do, and `copyOut`
          remains the store that writes nothing when refused
          (`KernelSupportTests.swift`, benchmark
          `testBulkUserCopyDoesNotGrowWithMappedPages`). It changes no finding:
          the gap above (no kernel composition uses the join of the copy
          routines to the call layer) is about the hardware ports and stands.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "16423-16435")

        DocMarkdown(#"""
        Folded at 8572 (EX-164, the change of 8462; read, tests run here),
          §10.2 rule 4 ("Call numbers are assigned per train by sorting
          LibTessera's call index (LibTessera.md section 23)") with §9.4
          (`Clock`: "Set UTC time"). `tarwin-syscall/extensions.txt` has a
          fourth train-private bank, `@0x10400`, with `Clock.step`,
          `Clock.slew` and `Clock.leap` (`TarwinCall.clockStep` is 66562).
          They are not in LibTessera's call index and are not meant to be:
          the file's first line says its operations are "not additions to the
          LibTessera public ABI", and only the time service calls them. Rule 4
          speaks of the index alone; the banks above it are the
          implementation's (EX rows of `tarwin-syscall/decisions.md`), as
          open questions 9, 14 and 20 record. The provider is `ClockCalls`
          (`providers/Sources/TarwinKernelCalls/ClockCalls.swift:40`); what
          it does is in section 17.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "16437-16450")

        DocMarkdown(#"""
        Folded at 9418 (AH-069, the change of 9344; read), §10.2 (the table
          of instruction, call number, arguments and results; rule 3, "Every
          register not used for results is preserved, including floating-point
          and vector registers"), §10.1 (the call instruction's address) and
          §11.3 rule 4 ("The thread pointer register is set to the TCB address
          at creation and preserved per thread"). The hosted machine has a row
          of its own, which the specification's table of three architectures
          does not: `HostedSystemCallConvention`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/SystemCallEntry.swift`)
          is aarch64's row over the 31 general registers of `HostedTrapFrame`,
          and `HostedMachine.executeSystemCall` (`:103`) stands for user code
          executing the instruction: it refuses a frame of kernel origin and
          reports, after the kernel returns, every register outside the four
          result registers that differs from before the instruction, so a
          hosted kernel's entry code can be held to rule 3. The thread pointer
          is a register of each CPU (`userThreadPointer`), kept in the thread's
          frame while the thread is off a CPU.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "16451-16467")

        DocMarkdown(#"""
        Not in the specification, chosen by AH-069: that the hosted
            machine uses aarch64's row. No text was changed; the hosted machine
            is not one of §5's architectures, and the choice is recorded where
            Appendix B asks.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "16468-16471")

        DocMarkdown(#"""
        **Gap that stands.** No source outside `tarwin-arch-hosted` names
            `executeSystemCall`, `HostedSystemCallConvention` or the hosted
            `userThreadPointer`, and inside the package only
            `SystemCallEntryTests` calls them: no hosted kernel's entry path
            (`tessera/build/tarwin-hosted`) is exercised through it, so rule 3
            is checked for the machine model's own bookkeeping and for no
            kernel. The status stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "16472-16478")

        DocMarkdown(#"""
        Folded at 9418 (IP-083, the change of 9414; read), §10.5 rule 1 ("in
          a Memory object shared between the process and the kernel"). The
          memory manager's side of `PortCallMachine.pinPortRing` and
          `unpinPortRing` (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelPortContext.swift:45`,
          `:51`) now exists: `PortRingPins` and `MemoryPortRings`
          (`tarwin-ipc/ring-memory/Sources/TarwinIPCMemory/PortRingPins.swift`,
          `MemoryPortRings.swift`) commit and pin every page of the range over
          `MemoryComposition.pinObject`, map the frames at consecutive pages
          of a window of kernel addresses given out by a buddy allocator,
          refuse a range that touches a page already holding a port's rings,
          and release from any context by marking the pin and leaving the
          unmapping, its settling on every processor and the unpinning to the
          memory worker's `drain`. Scale evidence is in the same change
          (`PortRingPinBenchmarkTests`: 16 against 8,192 standing pins).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "16479-16492")

        DocMarkdown(#"""
        Not in the specification, chosen by IP-083: how the kernel holds
            the rings; the refusals (InvalidArgument, OutOfRange, BadState,
            AlreadyExists, OutOfMemory); that a page that is still a file's
            cache page is refused. The last narrows rule 1, which says "a
            Memory object" without excluding one backed by a file; the row
            gives the reason (completions are written with no thread of the
            process running, where a pager cannot be waited for). No text was
            changed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "16493-16500")

        DocMarkdown(#"""
        **Gap that stands.** `PortRingMapping` and `PortRingMemoryGate`
            have no conformer or constructor outside the package's test
            harness (`Tests/TarwinIPCMemoryTests/Harness.swift:78`, `:188`),
            and no source outside `tarwin-ipc/ring-memory` imports
            `TarwinIPCMemory`: the conformance guest's machine answers
            `pinPortRing` itself (`conformance/guest/Sources/GuestCases/Syscalls.swift:481`),
            and no linked kernel composes port rings. Host evidence only; the
            package's `check-embedded.sh` was not run here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "16501-16508")

        DocMarkdown(#"""
        Full re-read at 11150 (round 68), against Tarwin.md lines 413–453 and
          the §34.1 system-call row at line 1335. Since 4254 the section has gained
          real call semantics, but the section's composition question is sharper:
          most new code is mechanism behind machine protocols, not a path a kernel
          or the conformance guest can execute.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "16510-16514")

        DocMarkdown(#"""
        §10.2 rule 4: the generated call table is still exact on both sides.
          `tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift` and
          `libtessera/app/Backend/Tarwin/CallNumbers.swift` compare byte-identical
          (`cmp` exit 0). The kernel copy has 192 `public static let` call
          constants; its `isAssigned` covers public numbers 1–135 and the private
          contiguous banks through `launchComplete`/`launchNext` at 67072/67073
          (`CallNumbers.swift:193`-`:197`). The conformance guest derives its table
          by sed-ing the kernel copy (`conformance/guest/build.sh`), so those three
          users agree at this sequence.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "16515-16523")

        DocMarkdown(#"""
        **Gap that stands, narrowed.** Rule 4 says "generated into both
            LibTessera and the kernel by the build." The generator exists
            (`tarwin-syscall/Sources/CallIndex`; `Package.swift:9` names the
            `call-index` executable, and `Catalogue.swift:110` emits the generated
            header), but `tarwin-syscall/decisions.md:17` still says to run
            `swift run call-index` by hand after changing either input, and the
            conformance host suite checks the result rather than the build
            generating it (`conformance/Sources/HostSuites/Registry.swift:275`).
            Agreement is therefore maintained by a manual tool plus a check, not
            by the build the clause requires.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "16524-16533")

        DocMarkdown(#"""
        New or materially completed mechanisms since 4254:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "16534-16534")

        DocMarkdown(#"""
        The Time providers are composed in the conformance guest:
            `TimeProviders` is `TimeCalls`, `TimeDetailsCalls` and `ClockCalls`
            over `KernelTimeContext` (`conformance/guest/Sources/GuestCases/Syscalls.swift:716`-`:722`),
            and `CallGuestMachine` conforms to `TimeCallMachine` (`:377`-`:379`).
            This is real guest coverage of the package semantics, but not evidence
            of the §10.4 no-call time page in a linked kernel.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "16535-16540")

        DocMarkdown(#"""
        `ThreadSpawnMachine` and `KernelTaskContext: ThreadSpawnContext` now
            implement the fused spawn reservation/admission path
            (`tarwin-syscall/providers/Sources/TarwinCallKernel/ThreadSpawn.swift:21`-`:42`,
            `:74`-`:164`); its provider is `ThreadSpawnCalls`
            (`TarwinKernelCalls/ThreadSpawnCalls.swift:37`-`:40`). The machine has
            to reserve and release the guard/stack/control region.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "16541-16546")

        DocMarkdown(#"""
        `SystemInfoMachine` publishes the five machine-wide topics once in a
            wire-layout page and `KernelTaskContext: SystemInfoContext` answers
            topics from it, with Session per process
            (`SystemInfo.swift:98`-`:104`, `:215`-`:219`, `:231`-`:240`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "16547-16550")

        DocMarkdown(#"""
        `CrashReporterMachine` asks the machine for the exact signed-note
            entitlement and `KernelTaskContext: CrashReporterContext` installs the
            process crash reporter (`CrashReporter.swift:7`-`:16`, `:17`-`:32`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "16551-16553")

        DocMarkdown(#"""
        `DebugBreakMachine` supplies caller state and `KernelTaskContext:
            DebugCallContext` implements `Debug.isAttached`/`break` over exception
            lanes (`DebugBreak.swift:5`-`:19`, `:20`-`:32`); decisions EX-172/173
            record that an unhandled break is a no-op rather than a crash.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "16554-16557")

        DocMarkdown(#"""
        The eight Presence calls have provider argument tables in
            `PresenceCalls` (`TarwinKernelCalls/PresenceCalls.swift:46`-`:58`) and
            native-context forwarding/validation in `KernelTaskContext:
            PresenceContext` (`PresenceForward.swift:50`-`:60`, `:144`-`:150`);
            EX-183–187 record handle re-proof, job-tree brokering and copy-once
            validation.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "16558-16563")

        DocMarkdown(#"""
        `Log.write` and the six Trace calls now have concrete kernel ring
            machinery in `tarwin-syscall/diagnostics`: the layouts are documented
            in `UserLogRing.swift:3`-`:35` and implemented through
            `KernelDiagnosticsContext: LogCallContext`/`TraceCallContext`
            (`KernelDiagnosticsSpace.swift:168`-`:235`, `:260`-`:293`). Their call
            providers are `LogCalls` and `TraceCalls` in `TarwinKernelCalls`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "16564-16569")

        DocMarkdown(#"""
        `Process.launch` has a kernel-side Launcher transport:
            `KernelLaunchContext`/`KernelLaunchSpace` and the two private service
            calls, with `LaunchServiceCalls.argumentCount` returning 3 for
            `launchNext` and 5 for `launchComplete`
            (`launch/Sources/TarwinLaunchKernel/KernelLaunchContext.swift:587`-`:620`);
            EX-178–182 record the boot-sized pool, handle movement, completion and
            restart semantics.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "16570-16576")

        DocMarkdown(#"""
        The §10.5 port-ring memory mechanism folded at 9418 remains present:
            `TarwinIPCMemory` pins and maps ring memory, but the caveat below it
            remains exactly right — no non-test conformer or linked-kernel
            composition (`spec-audit` lines just above this entry).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "16577-16580")

        DocMarkdown(#"""
        **Composition gap, narrowed but still decisive.** Every new native path
          above is conditional:
          `KernelTaskContext` conforms only `where M: ThreadSpawnMachine`,
          `SystemInfoMachine`, `CrashReporterMachine`, `DebugBreakMachine` or
          `PresenceCallMachine`. Source scans find conformers of those protocols in
          package test harnesses, not in a kernel machine. `CallGuestMachine` in
          the conformance guest declares only `ThreadControlMachine`,
          `TaskUsageMachine`, `TimerCallMachine` and `TimeCallMachine`
          (`Syscalls.swift:377`-`:379`). The guest composition at `:756`-`:766`
          contains object/process/thread/IPC/channel/time providers only; it names
          none of `SystemInfoCalls`, `PresenceCalls`, `DebugCalls`,
          `CrashReporterCalls`, `ThreadSpawnCalls`, `RandomCalls`, `LogCalls`,
          `TraceCalls`, `ProcessLaunchCalls`, `LaunchServiceCalls`, `FileIoCalls`,
          `StreamCalls`, `EndpointIoCalls`, `NamespaceCalls` or `MemoryObjectCalls`.
          The loop then treats every uncomposed generated number as `not-composed`
          and marks the case failed (`Syscalls.swift:2912`-`:2920`, `:2978`). Thus
          the suite is designed to fail until §10 is composed; it is not passing
          evidence yet.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "16581-16598")

        DocMarkdown(#"""
        Narrowed at 11853 (the change of 11804; read; the package's host
          `SystemInfoTests` and `ThreadSpawnTests` run here with
          `nice -n 10 swift test -j 2 --filter 'SystemInfoTests|ThreadSpawnTests'`,
          11 passed; `check-syscalls-guest.sh` not run here). The historical
          composition paragraph above is no longer current for these two calls.
          `CallGuestMachine` now conforms to `ThreadSpawnMachine` and
          `SystemInfoMachine` (`conformance/guest/Sources/GuestCases/Syscalls.swift:494`
          to `:510`), the image publishes the five machine-wide topics once in a
          `PublishedSystemInfo` (`:323` to `:347`; the publisher itself is
          `tarwin-syscall/providers/Sources/TarwinCallKernel/SystemInfo.swift:87`
          to `:183`), and `SystemInfoCalls` and `ThreadSpawnCalls` are in the
          guest's provider router (`Syscalls.swift:902` to `:915`, `:1028` to
          `:1038`). The valid scenarios compare every machine-wide topic
          byte-for-byte without writing past it and cross-check architecture,
          page size, default stack and the caller's own Session identity
          (`:1784` to `:1828`); the spawn scenario checks guard minimum and page
          rounding, a zero-filled stack/control region, launch state, running
          class, names, detached handles and region release (`:1830` to `:1878`),
          with the invalid forms immediately below (`:2105` onward).
          `conformance/syscall-boundary.tsv` records valid and invalid rows for
          `systemInfo` (109) and `threadSpawn` (118), which its header defines
          as executed on aarch64, x64 and rv64. **Gaps that stand:** this is
          still the conformance guest's machine model, not a linked kernel; the
          information page is kernel-model storage copied out by the call, not
          evidence that a process is started with LibTessera's read-only shared
          System.info page already mapped; and the spawn memory machine is a
          first-fit arena in the guest's flat user block, not `tarwin-mm`. The
          linked-kernel composition gap below is unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "16599-16626")

        DocMarkdown(#"""
        **Linked-kernel composition gap that stands.** The linked kernel's module
          list still compiles `TarwinKernelCalls` and `TarwinRandomCalls`
          (`tessera/build/tarwin-kernel/build-kernel.sh:134`-`:164`) but does not
          compile or compose `TarwinCallKernel`, `TarwinUserCopy`, `TarwinMMCalls`,
          `TarwinIPCKernel`, `TRFSKernel`, `TarwinDiagnosticsKernel` or
          `TarwinLaunchKernel`. Provider source existing in `TarwinKernelCalls` is
          therefore not evidence that a kernel can answer it: there is still no
          non-test call machine/context/router composition. The earlier exception
          fallback remains a panic in the examined kernel entry sources.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "16627-16635")

        DocMarkdown(#"""
        **Resolved defect: duplicate incompatible `Random.fill` providers.**
          Decision LT-005 (`tarwin/docs/decisions.md:1699`) resolves the ABI as the
          seed form, one word naming a 32-byte buffer with the reseed epoch in the
          result. `tarwin-security/random/Sources/TarwinRandomCalls/RandomCalls.swift`
          is that provider. EX-190 removes the contradictory two-word
          arbitrary-length provider from `TarwinKernelCalls`, so no composition is
          offered two incompatible decoders for the one train number. The remaining
          gap is composition, not the contract: no non-test machine yet composes the
          seed provider in the linked kernel.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "16636-16644")

        DocMarkdown(#"""
        **§10.1 gap that stands, narrowed.** The dispatcher does implement the
          origin comparison: `callOriginAllowed` checks the trapping instruction's
          address against the supplied library-code range
          (`tarwin-syscall/Sources/TarwinSyscall/Dispatch.swift:37`-`:41`), and
          `dispatchCall` answers `terminateBadOrigin` outside it (`:121`-`:123`;
          the enum names `TARWIN-S0001` at `:30`-`:32`). The missing path is the
          process-specific range and termination integration: the loader stores
          `ImageLoadRegistration.systemCallRange`
          (`tarwin-loader/Sources/TarwinLoader/ImageLoadRegistration.swift:13`-`:22`)
          and the launch contract carries `SyscallRange`
          (`tarwin-task/Sources/TarwinTaskCore/LaunchContract.swift:42`, `:123`,
          `:144`), but searches still find no kernel constructor/copy that carries
          the loader's recorded range into a linked trap entry. The conformance
          guest's `libraryCode` range is only its host-model constant
          (`Syscalls.swift:768`), and no linked kernel composition acts on
          `terminateBadOrigin` by terminating the process.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "16645-16660")

        DocMarkdown(#"""
        **§10.2 rule 3 evidence remains partial.** The architecture entry
          routines save/restore what their dispatchers use, and hosted-machine
          bookkeeping exists, but the whole-link register check is still gated by
          `if [ "$arch" = aarch64 ]` (`build-kernel.sh:403`-`:409`). There is no
          equivalent post-link check for x64 or rv64, and no probe under QEMU was
          run in this audit.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "16661-16666")

        DocMarkdown(#"""
        **§10.3 evidence improved but incomplete.** The new implementations do
          use the machine's fault-recoverable accessors (`SystemInfo.swift:221`-`:228`,
          `ThreadSpawn.swift:75`-`:82`, `KernelDiagnosticsSpace.swift:192`-`:199`),
          so provider code follows the required shape. The underlying machine copy
          primitive is still not implemented by a linked kernel machine, so the
          architectural `ldtr/sttr`, `stac/clac` or `sstatus.SUM` behavior of the
          clause remains unproven outside tests.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "16667-16673")

        DocMarkdown(#"""
        **§34.1 consequence.** The "System calls" row requires every call with
          valid and invalid arguments plus continuous coverage-guided fuzzing on
          all three architectures. The guest intentionally fails uncomposed calls,
          the linked kernel does not compose the native providers, duplicate
          `Random.fill` providers conflict, and although `TarwinSyscallFuzz` and
          `ring-fuzz` implement the strict health-record contract, no always-on
          on-target health record for the current build was found. Host-unit
          evidence is useful but does not satisfy the row.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "16674-16681")

        DocMarkdown(#"""
        Status stays **Mechanism**.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "16682-16682")

        DocMarkdown(#"""
        Folded at 11326 (AH-075, the change of 11275; read, tests not run),
          §10.3 on the hosted machine. `TarwinArchHostedSyscall`
          (`tarwin-arch-hosted/kernel-ports/Sources/TarwinArchHostedSyscall/UserCopy.swift`)
          is the leaf conformance of the hosted machine's `HostedUserCopy` to
          `UserCopyPrimitive`; `HostedUserCopyTests` run `copyWordsFromUser`,
          `UserCopyProvider` and the byte-granular bulk copies through a hosted
          address space rather than a scripted primitive. This narrows the
          hosted half of the copy-boundary evidence only. It does not compose a
          kernel: no non-test machine yet registers the system-call providers,
          and the §10 composition gaps above stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "16684-16693")
    }
}
