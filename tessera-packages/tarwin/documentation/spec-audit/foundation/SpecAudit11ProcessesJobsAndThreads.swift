import DocKit

/// Specification audit for §11, Processes, jobs and threads. Status: Mechanism.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 16695–17350.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§11 Processes, jobs and threads — Mechanism", path: "tarwin/spec-audit/foundation/11-processes-jobs-and-threads")
enum SpecAudit11ProcessesJobsAndThreads {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Mechanism")
            .docAttribute("audit-status", "mechanism")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 16695–17350. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "16695-17350")
            .docAttribute("audit-source-sha256", "780f38737fac13e980a55ac8a0654317910e2c863873f0d3e9c95c912af366ea")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15911, 15916, 15941, 15995, 16005, 16116,
          16125 and 16155; read, not run), §11.1 through §11.3. Lifecycle composition
          now routes launch service calls, serializes standing publication and projects
          the newest process standing into fixed caller-pinned scheduler/I/O records
          indexed by koid; overflow is composition failure rather than displacement of
          another process. Process I/O ceilings are projected into block QoS, exact
          launch/job and thread-control-block edge inputs are refused before providers
          act, and hosted exception lifecycle evidence now includes process
          termination. Boot-service registration preserves object identity while a
          consumed startup endpoint remains live. Host composition evidence only; no
          booted job tree or production service manager exercised the projection. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "16697-16708")

        DocMarkdown(#"""
        Folded at 15783 (the changes of 15756 and 15780, EX-203, EX-206,
          TL-006 and TL-007; read, not run), §11.1, §11.4 and §11.5. The edge
          oracle now states the process/thread cases exactly: an absent,
          failing or unhandled exception lane passes control onward, a thread
          stopped while waiting ends as thread termination rather than a second
          crash, termination causes have no priority order beyond the first
          claimant, cleanup publishes handles then memory then `TERMINATED`
          observers then job accounting, freeze holds a completed thread at the
          user-return gate without rewriting its result, and `Thread.start`
          admits only the created-suspended state. In the lifecycle package,
          process teardown keeps the fixed record retired until both pressure
          retirement and exact address-space teardown completion arrive; a
          second fixed AVL index keyed by memory-manager slot makes completion
          logarithmic rather than a scan, generation waiting uses a lifecycle
          word rather than spinning, and jetsam termination returns only after
          that generation's memory teardown completed. `LifecycleCalls` now
          composes the complete section-11 process/job/thread call surface
          behind one allocation-free provider, while `LifecycleWorker` drains
          standing projections, footprint violations and sleepable memory
          teardown outside interrupt and call paths. Host tests only; no linked
          kernel routes these providers. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "16710-16730")

        DocMarkdown(#"""
        Folded at 15710 (the change of 15616; read, not run), §11.4. The
          exception route is exact: thread, process, ancestor jobs nearest
          first, then the system crash handler, as a closed position type with
          the terminal ordering after an unhandled exception
          (`tarwin-syscall/edge/Sources/TarwinSyscallEdge/ExceptionEdges.swift`),
          benchmarked. The functions are deliberately independent of channel
          storage — they define which lane is offered next and which answers
          end the route. Host tests only; the exact-dispatch composition gap of
          round 106 stands. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "16733-16741")

        DocMarkdown(#"""
        Folded at 15526 (the changes of 15409 and 15427; read, not run),
          §11.5. The lifecycle machine now owns the termination fallback of an
          unadmitted image itself: where the base machine's own termination hook
          is not part of the composed machine, the fallback releases the
          prepared address space directly
          (`tarwin-task/lifecycle/Sources/TarwinTaskLifecycle/LifecycleMachine.swift:128`,
          the composition contract at `:25`), preserving the call layer's
          invariant that a failed admission terminates exactly once.
          15427 records the machine's composition in `decisions.md`. Host tests
          only; no linked-kernel caller. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "16743-16752")

        DocMarkdown(#"""
        Folded at 15432 (the change of 15400; read, not run), §11.2, §11.5
          and §13.3. `LifecycleMachine` wraps a memory/call machine: standing
          kicks queue lifecycle work without sleeping and still reach the base
          scheduler, admitted termination retires pressure and releases memory
          exactly once while rollback falls back to the base machine, first
          thread preparation is the pre-publication admission edge, and footprint
          reports enter lifecycle/jetsam/job accounting
          (`tarwin-task/lifecycle/Sources/TarwinTaskLifecycle/LifecycleMachine.swift:23`
          to `:55`, `:420` to `:468`). No production instantiation outside the
          package was found, so footprint ceilings are mechanism rather than live
          kernel behavior. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "16754-16764")

        DocMarkdown(#"""
        Folded at 15365 (the change of 15311; read, not run), §11.2 and
          §11.5. This is the actual landing of the process-creation edge that the
          first increment mistakenly attributed to 15260: create the task-space
          object over the prepared image, admit that exact object to lifecycle and
          pressure before publication, terminate the still-unpublished object if
          admission refuses it, and use `KernelTaskSpace.settle`'s single callback
          to make either lifecycle or the unadmitted-image fallback — never both —
          release the image (`tarwin-task/lifecycle/Sources/TarwinTaskLifecycle/LifecycleComposition.swift:27`
          to `:61`, `:116` to `:191`). **Composition gap:** these edges still have
          no production caller outside the package and decisions. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "16766-16775")

        DocMarkdown(#"""
        Folded at 15319 (the change of 15260, TL-002; read, not run), §11.1.
          Lifecycle standing kicks are level-state work: an any-context kick sets
          one per-record bit and a bounded sleepable drain rereads current standing,
          applies memory/pressure state first and only then publishes the
          scheduler/I/O projection (`LifecycleComposition.swift:73` to `:114`).
          This corrects the first increment's attribution; the creation/termination
          edge belongs to 15311 above. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "16777-16783")

        DocMarkdown(#"""
        Folded at 15225 (the change of 15126, TL-001, plus the compile
          corrections of 15142 and 15154; read, not run). `TarwinTaskLifecycle`
          is the missing composition bridge for §11.1 and §11.5: a fixed-capacity,
          generation-checked koid index admits a process into memory pressure with
          its band and footprint, applies freeze/thaw to `KernelMemorySpace`
          before publishing the projected `ioRank`, `cpuShare`, `maxQos` and
          frozen state to scheduler/I/O consumers, queues address-space teardown
          and pressure retirement exactly once, and resolves jetsam back to the
          pinned task-space process (`tarwin-task/lifecycle/Sources/TarwinTaskLifecycle/LifecycleRegistry.swift:60`
          to `:65`, `:129` to `:180`, `:199` to `:240`, `:242` to `:311`;
          `LifecycleComposition.swift:33` to `:65`). This directly addresses the
          recorded gap that freeze never reached memory reclamation and job policy
          never reached consumers, but only as a mechanism: no caller outside the
          package tests constructs or drives `TaskLifecycleRegistry` at this
          sequence, and no linked kernel wires task-space kicks to it. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "16785-16800")

        DocMarkdown(#"""
        Folded at 13659 (the change of 13628, LT-058; read, not run), §11.2 and
          §11.3. LibTessera now exposes the Launch resource's train-private
          `Launch.next` and `Launch.complete`: `launchNext` strictly views exactly
          the kernel-written request bytes in a caller-owned maximum-size buffer,
          with borrowed name/startup entries and local shape refusal;
          `launchComplete` locally refuses the impossible success/failure handle
          shapes before the kernel's authoritative request, resource and handle
          checks. `LaunchKernelTests` drives both through the production launch
          service-call implementation. This closes more of the Launcher's user-side
          surface, but no linked kernel composition runs a Launcher. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "16803-16813")

        DocMarkdown(#"""
        Folded at 13568 (the change of 13410; read, not run):
          `killingAnEmptyJobTerminatesIt` in LibTessera's native task-kernel tests
          makes the §11.5 empty-job edge explicit — a killed job that already has no
          process can never gain one and is terminated at once. The test stands in
          for the scheduler and for the memory manager's and loader's halves of
          process creation; it is not evidence of a linked kernel job tree. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "16815-16821")

        DocMarkdown(#"""
        Correction at 2430 to the first pass: `tarwin-task` is not kernel code.
          `TarwinTaskTransport`, `TarwinTaskProtocol` and `TarwinTaskHost` are the
          hosted kernel's Mach task host (`tarwin-task/README.md`, TarwinHosted.md);
          `TarwinTaskCore` holds contract types (`JobPolicy`, `LaunchContract`,
          `ThreadSpawnLayout`, `JobFreeze`, `ProcessTermination`) that only the
          hosted kernel and the conformance tests import. No kernel package depends
          on any of it. The earlier citations of `TaskSpawner.swift`,
          `ThreadSpawnLayout.swift` and `JobFreeze.swift` for §11.1 to §11.3 are
          withdrawn; the kernel-side sources are below.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "16823-16831")

        DocMarkdown(#"""
        §11.1: the kernel's job tree is
          `tarwin-object/Sources/TarwinObject/JobTree.swift`: policy `JobLimits`
          (`:3`: processes, threads and handles per process, footprint, CPU share,
          QoS ceiling, jetsam band, I/O rank, entitlement ceiling, kill on close),
          freeze `setFrozen` (`:732`) and the return-to-user gate `returnGate`
          (`:774`), reached from `Job.freeze` and `Job.thaw` in
          `tarwin-syscall/providers/Sources/TarwinObjectCalls/JobControlCalls.swift:161`.
          Gaps: `JobLimits.cpuShare` has no window ("Maximum share of CPU time over
          a window"; the window is only in `TarwinTaskCore`'s `JobPolicy`), and
          "frozen processes … are first in line for memory reclamation" is
          implemented in `tarwin-mm` (`UserAddressSpace.setFrozen`,
          `MemoryObjectSpace.setReclaimFirst`, decision MM-189; tested by
          `tarwin-mm/tests/TarwinMMTests/FrozenReclaimTests.swift`) but no caller
          exists: the `Job.freeze`/`Job.thaw` path does not call `setFrozen` yet.
          What that caller reads exists: `Job.freeze` and `Job.thaw` kick each
          member process (`CallMachine.kick`), and `KernelTaskSpace.standing(of:)`
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/TaskSpace.swift`,
          over `JobTree.standing`; decision EX-149) answers frozen or not for the
          work the kick queues; tested by `TaskTests.testAKickedProcessReadsItsStanding`
          and `JobTreeTests.testAProcessStandingFollowsEveryAncestor`. The linked
          kernel has no `CallMachine` conformer, so nothing queues that work yet.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "16832-16852")

        DocMarkdown(#"""
        §11.1, policy table read row by row at 2532 (which kernel code reads each
          field of `JobLimits`):
          memory limit, every ancestor checked before a footprint grows
          (`JobTree.swift:644`, `resizeFootprint`);
          QoS ceiling (`tarwin-object/Sources/TarwinObject/ProcessExecution.swift:531`);
          limits: processes (`JobTree.swift:615`, `attach`), threads per process
          (`ProcessExecution.swift:532`), handles per process
          (`ProcessExecution.swift:201`, `:442`);
          entitlement ceiling (`ProcessExecution.swift:260`);
          kill on close (`JobTree.swift:763`, `lastHandleClosed`).
          **Gaps:** three fields are stored and narrowed by a child but read by
          nothing. `jetsamBand` never reaches the victim index of §13.10
          (`tarwin-mm/Sources/TarwinMM/Pressure.swift:363`, whose bands come from
          its caller); `ioRank` never reaches the request queues of §20.2; `cpuShare`
          never reaches `tarwin-sched`, so no job is held to a share of CPU time.
          The three are now readable per process, as narrowed by every ancestor,
          through `KernelTaskSpace.standing(of:)` (`ProcessStanding`; decision
          EX-149), and `Job.setPolicy` kicks the processes beneath a job whose
          policy changed (`JobControlCalls.swift`, `Job.setPolicy`), so the
          consumers can be told; the gap that remains is the composition: no
          `CallMachine` conformer in the linked kernel passes the standing to
          `Pressure`, the request queues or the scheduler.
          The call cannot set four of the rows either: the 64-byte `JobPolicy` of
          16-libtessera.md has no jetsam band, I/O ceiling, entitlement ceiling or
          kill on close, so `Job.create` and `Job.setPolicy` copy them from the
          parent (`JobControlCalls.swift:33`, `:88`) and every job has the root
          job's values. See open question 10.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "16853-16879")

        DocMarkdown(#"""
        §11.2: the Launcher's operation is the private call `Process.create`
          with `Process.start` (EX-146):
          `tarwin-syscall/providers/Sources/TarwinObjectCalls/ProcessCreationCalls.swift`
          decodes it and
          `tarwin-syscall/providers/Sources/TarwinCallKernel/ProcessCreation.swift`
          runs it on `KernelTaskContext` (EX-147): the `Launch` resource is proved
          by identity, the process is made in the named job with its handle table,
          the main thread is admitted and held, the identity and entitlements are
          recorded, and the bootstrap channel becomes the child's one handle. Host
          tests and benchmark: `ProcessCreationTests`, `ProcessCreationBenchmarks`.
          `Process.launch` (the application's request,
          `tarwin-syscall/providers/Sources/TarwinKernelCalls/ProcessLaunchCalls.swift`)
          is the Launcher service's to answer.
          (This entry landed with the change, at 2744, and was read against its
          sources at 2750: the two calls are a private bank the specification
          does not name, recorded as EX-146 in `tarwin-syscall/decisions.md`;
          the one conformer of `ProcessLaunchMachine` is the host test machine,
          `tarwin-syscall/providers/Tests/TarwinCallKernelTests/Host.swift:502`.)
          **Gap.** Rule 1's memory and architecture steps (address space, loading
          through §7.2, keys, tagging mode, `vscale`, shadow-stack configuration,
          system-call range) are `ProcessLaunchMachine.prepareProcess`, which no
          linked kernel implements yet; the pieces exist apart: per-architecture
          first user state (`tarwin-arch-*/Sources/*/InitialState.swift`), the
          loader's system-call range
          (`tarwin-loader/Sources/TarwinLoader/SystemCallRange.swift:22`),
          pointer-authentication keys
          (`tarwin-security/random/Sources/TarwinProcessKeys/ArmProcessKeys.swift:7`).
          No boot path binds a `ResourceDirectory` to the task space
          (`KernelTaskSpace.bind(resources:)`), and no Launcher service calls it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "16880-16908")

        DocMarkdown(#"""
        §11.3: guard of at least 64 KiB
          `tarwin-object/Sources/TarwinObject/ProcessExecution.swift:33`
          (`ThreadLaunch.minimumGuardBytes`), checked by
          `tarwin-syscall/providers/Sources/TarwinObjectCalls/ThreadCreationCalls.swift:79`
          (whose `ThreadCreationContext` is met by `KernelTaskContext` since EX-139,
          `tarwin-syscall/providers/Sources/TarwinCallKernel/ThreadSpace.swift`; the
          proof of the mapping and guard is `CallMachine.prepareThread`, which no
          linked kernel implements yet). Rule 2's
          shadow stack of one eighth, at least 16 KiB:
          `tarwin-arch-x64/Sources/TarwinArchX64/Security.swift:115`,
          `tarwin-arch-rv64/Sources/TarwinArchRv64/Security.swift:57`,
          `tarwin-arch-aarch64/Sources/TarwinArchAarch64/InitialControlStack.swift`.
          To verify: a thread-creation path that allocates it; none calls these
          outside the architecture packages.
          Rule 3 is the entry for §12.10 (section 12). Rule 4, at 2532: the first
          user state of each architecture puts the TCB address in the thread
          pointer register after checking that it is aligned, mapped as data and
          outside the stack and its guard
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/InitialState.swift:45`,
          `TPIDR_EL0`; `tarwin-arch-x64/Sources/TarwinArchX64/InitialState.swift:54`,
          FS base; `tarwin-arch-rv64/Sources/TarwinArchRv64/InitialState.swift:73`,
          `tp`), and it is part of the saved frame
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/TrapFrame.swift:81`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "16909-16931")

        DocMarkdown(#"""
        §11.2 rule 3: five keys from the kernel generator, one bank per process
          (`ArmProcessKeys.swift:7`, `ProcessExecution.swift:458`,
          `issueArmKeys`); nothing but tests and the probe below constructs one.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "16932-16934")

        DocMarkdown(#"""
        §11.5: `TarwinObject.ExitReason` (`ProcessExecution.swift:3`), the
          `TERMINATED` signal (`ProcessExecution.swift:667`, `:735`) and the
          job gate above. Since EX-136 the native path is
          `KernelTaskSpace.settle`
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/TaskSpace.swift`):
          every handle closed, the process detached from its job, `TERMINATED`
          published on the process and on each job emptied for good, references
          released; `KernelTaskContext` (`TaskContext.swift`) conforms to
          `ExitingProcessContext`, `ProcessControlContext`, `JobControlContext`,
          `CurrentProcessContext`, `CurrentThreadContext` and `ThreadExitContext`
          (`providers/Tests/TarwinCallKernelTests/TaskTests.swift`,
          `TaskBenchmarks.swift`). The address space is handed to
          `CallMachine.terminated(process:)` on the same path. Since EX-139
          `KernelTaskContext` also meets `ThreadCreationContext` and
          `ThreadManagementContext` over `KernelThreadSpace`
          (`TarwinCallKernel/ThreadSpace.swift`, tests in
          `providers/Tests/TarwinCallKernelTests/ThreadTests.swift`). Still a
          **Gap:** `ObjectWaitAsyncContext` has no native conformer, and no linked
          kernel conforms to `CallMachine`'s `kick`, `stop`, `exitCurrentThread`,
          `terminated`, `prepareThread`, `discardThread`, `started` and `apply`. The hosted kernel
          implements `ExitingProcessContext` too
          (`tessera/build/tarwin-hosted/Sources/TarwindKernel/ProcessLifecycle.swift:280`).
          Two probes implement it for one process: `tarwin-syscall/tests/ExecutionProbe/Probe.swift:89`
          feeds the dispatcher a saved program counter, and
          `tarboot/tests/VHEProbe/ExitProbe.swift:7` takes one `SVC` from EL0 on
          QEMU into the exit provider and acknowledges the exit on the scheduler
          stack.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "16935-16961")

        DocMarkdown(#"""
        Not cited before 2532: `tarboot/tests/VHEProbe` (aarch64, one CPU at EL2
          with VHE, on QEMU). By its `README.md` it runs unsigned code at EL0 on
          the user stack with its thread pointer, GCS and five pointer-authentication
          keys, takes `SVC`s through the private dispatcher, reaches the
          current-process and exit providers, reads the time page of Appendix A.2
          at EL0 and copies through unprivileged loads and stores with fault
          recovery. It states what it is not: no signed image, no first entry of
          `tessera.init`, no scheduler, no second CPU. It is evidence for parts of
          §10.1, §11.3, §11.5, §13.5 and §17, on one architecture. Not rerun for
          this audit: it needs `EMBEDDED_SWIFTC` and QEMU 11.1; the audit machine
          has QEMU 6.2.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "16962-16972")

        DocMarkdown(#"""
        §11.4: handler chain `tarwin-object/Sources/TarwinObject/ExceptionDelivery.swift:80`;
          backtrace `ExceptionBacktrace.swift:22`. Rule 2's runtime codes
          (`TIR-RT-0012`, `-0013`, `-0014`, `-0021`, `-0032`, and the trap-site code)
          come from the fault cause: `ExceptionDelivery.swift:24` (the mapping in
          `tarwin-task/Sources/TarwinTaskCore/ExceptionRouting.swift:25` is the
          hosted kernel's, see the correction above).
          Native delivery (decisions EX-151 to EX-153):
          `tarwin-syscall/providers/Sources/TarwinCallKernel/ExceptionSpace.swift`
          keeps the lanes and the exchanges in flight, and
          `ExceptionRaise.swift` (`KernelTaskContext.raise`) walks the route, holds
          the faulting thread until a handler answers, and at the end records the
          crash and terminates the process; tests
          `providers/Tests/TarwinCallKernelTests/ExceptionTests.swift`.
          **Gaps:** `ExceptionMachine` (the channel write and the crash record) has
          only the test host as conformer; no trap handler of the linked kernel
          calls `raise` (see the §18.4 entry, gap (a)); no provider calls
          `KernelExceptionSpace.bind`, so `Crash.setReporter` and the `Debug`
          resource do not yet fill a lane.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "16973-16990")

        DocMarkdown(#"""
        Folded at 3525 (the changes of 3033 and 3034; read, not run).
          `JobTree.forEachJob`
          (`tarwin-object/Sources/TarwinObject/JobTree.swift:834`) visits every
          live job, the root included, by passing over every slot of the job
          table. Its one caller is the hosted kernel's footprint audit
          (`tessera/build/tarwin-hosted/Sources/TarwindKernel/MemoryFootprint.swift:487`).
          It answers no clause of §11; it is recorded because its cost is the
          table's capacity, not the number of jobs asked about, so it is fit
          for an audit pass and not for a call path (§11.3's controls walk the
          subtree through the child and member lists instead).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "16991-17000")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 4230 (sources only;
          no test was run). What changed since 2532 and what did not:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "17001-17002")

        DocMarkdown(#"""
        §11.1: unchanged. `JobLimits.cpuShare` still has no window;
            `jetsamBand`, `ioRank` and `cpuShare` are still read by nothing but
            `JobTree.standing` (`tarwin-object/Sources/TarwinObject/JobTree.swift:815`),
            whose one caller, `KernelTaskSpace.standing(of:)`
            (`tarwin-syscall/providers/Sources/TarwinCallKernel/TaskSpace.swift:605`),
            has no caller; `UserAddressSpace.setFrozen`
            (`tarwin-mm/Sources/TarwinMM/AddressSpace.swift:1507`) has no caller,
            so "frozen processes … are first in line for memory reclamation"
            still holds in `tarwin-mm`'s tests only.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "17003-17011")

        DocMarkdown(#"""
        §11.2: LibTessera now has the Launcher's two calls
            (`libtessera/Sources/LibTesseraNative/Launcher.swift`, LT-029; section
            31), and the loader's part of `prepareProcess`, the entitlement
            record of an admitted executable whose instance is executable, is
            `KernelProtectedData.prepareProcess`
            (`tarwin-loader/loader-kernel/Sources/TarwinLoaderKernel/ImageInstance.swift:189`;
            sections 7 and 25). **Gap, unchanged:** `ProcessLaunchMachine` is
            conformed to by the two test machines only
            (`tarwin-syscall/providers/Tests/TarwinCallKernelTests/Host.swift`,
            `libtessera/Tests/LibTesseraNativeTests/TaskKernelTests.swift:773`);
            `KernelTaskSpace.bind(resources:)` (`TaskSpace.swift:203`) has no
            caller; and no source outside tests and benchmarks constructs a
            `KernelTaskSpace`, a `KernelThreadSpace` or a `KernelTaskContext`,
            so no kernel has a root job. Rule 2 ("The Launcher returns a
            `Process` handle and a private channel to the parent") is the
            Launcher service's, which does not exist.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "17012-17027")

        DocMarkdown(#"""
        §11.3: unchanged. The shadow-stack sizes of rule 2 are still called
            by nothing outside the architecture packages, and
            `CallMachine.prepareThread` has no conformer in a kernel.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "17028-17030")

        DocMarkdown(#"""
        §11.4, rule 1 ("delivered as exception messages to the thread's
            exception channel, then the process's, then each ancestor job's,
            then the system crash handler, until one resumes or terminates the
            thread"). **Gap.** The order is `ExceptionRouteCursor`
            (`tarwin-object/Sources/TarwinObject/ExceptionDelivery.swift:114`),
            which names destinations (thread, process, each job upward, the
            crash handler); the handler behind each is a closure of the caller
            (`deliverException`, `:172`). Nothing more exists: (a) no thread,
            process or job state has an exception channel (no field or type
            named for one in any package but the hosted kernel's contract types,
            `tarwin-task/Sources/TarwinTaskCore/JobContract.swift`), and neither
            Tarwin.md nor LibTessera.md has a call that sets one: see open
            question 27; (b) `deliverException`, `ExceptionRouteCursor`,
            `ExceptionMessage` and `collectFramePointerBacktrace`
            (`ExceptionBacktrace.swift:81`) are named by no source outside
            `tarwin-object` and its tests; (c) no source turns an architecture's
            user-fault kind (`ArmUserExceptionKind`, `X64UserExceptionKind`,
            `RvUserExceptionKind`) into an `ExceptionCause`
            (`ExceptionDelivery.swift:4`): the three kinds do not tell a page
            fault with no mapping from a permission fault, a stack-protector
            failure or a fault at a guard region, which are the memory manager's
            and the trap table's to tell, and nothing joins them. The linked
            kernel halts on a user fault (section 18.4, gap (a)), which no user
            thread can yet reach.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "17031-17054")

        DocMarkdown(#"""
        §11.4, rule 2 ("and the code in the trap-site table for TIR
            traps"). **Gap.** The loader validates `.tirtrap` and exposes it as
            a cursor in offset order (`ImageTrapCursor`,
            `tarwin-loader/Sources/TarwinLoader/ImageExceptionTables.swift:13`);
            `ImageTrapCursor` and `ImageTrapEntry` are named by no source
            outside that file, so no kernel source finds the code of a faulting
            address, and `ExceptionCause.tirTrap(code:)` is constructed by tests
            only. The other five codes are constants of the cause
            (`ExceptionDelivery.swift:24`). The message's registers and
            backtrace are buffers its maker supplies (`:52`); see (b).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "17055-17064")

        DocMarkdown(#"""
        §11.4, rule 3 ("When nothing handles an exception, the process
            terminates and the crash handler records a crash report"). **Gap.**
            `deliverException` returns `processTerminatedUnhandled` after
            calling its `recordCrash` closure; no source ends a process on that
            outcome. `ExitReason.crashed`
            (`tarwin-object/Sources/TarwinObject/ProcessExecution.swift:3`) is
            passed by no source: the three `TaskExit` values made outside tests
            are `exited` (`ProcessExitCalls.swift:25`), `killed`
            (`ProcessControlCalls.swift:42`, `ProcessCreation.swift:211`) and
            `jobKilled` (`ProcessExecution.swift:693`, `:721`). `Crash.setReporter`
            (LibTessera.md section 20.2) is decoded
            (`tarwin-syscall/providers/Sources/TarwinObjectCalls/ThreadExitCalls.swift:53`)
            and `CrashReporterContext` (`:47`) is conformed to by a test only.
            The report itself is section 28.4's entry.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "17065-17078")

        DocMarkdown(#"""
        §11.4, rule 4 ("There are no signals"): nothing to find; no signal
            call number exists (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "17079-17080")

        DocMarkdown(#"""
        §11.5 ("or by jetsam"). **Gap.** `ExitReason.outOfMemory` is passed
            by no source: the pressure thread hands each victim it chooses to
            `MemoryPressureMachine.terminate`
            (`tarwin-mm/Sources/TarwinMM/PressureThread.swift:169`, called at
            `:285`), which a test and the conformance guest
            (`conformance/guest/Sources/GuestCases/MemoryFaultEntry.swift:789`)
            conform to, and no source calls
            `KernelTaskSpace.terminate` (`TaskSpace.swift:649`) for one. The other three causes and the
            four consequences ("Its handles are closed, its memory released,
            its observers notified with `TERMINATED`, and its job's accounting
            updated") are `KernelTaskSpace.settle` (`TaskSpace.swift:672`) as
            recorded above; "its memory released" is
            `CallMachine.terminated(process:)`, which no kernel implements.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "17081-17093")

        DocMarkdown(#"""
        §11.3, the fused `Thread.spawn` (LibTessera 7.3), after EX-167 and
          EX-168: `ThreadSpawnContext` has a kernel conformer,
          `KernelTaskContext` over a `ThreadSpawnMachine`
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/ThreadSpawn.swift`),
          which supersedes "met only by the hosted kernel" in the section 10 and
          section 31 entries for this protocol. Admission, the handle and the
          start are one step under the process's lock (`admit`,
          `ThreadSpace.swift`). Host evidence only
          (`providers/Tests/TarwinCallKernelTests/ThreadSpawnTests.swift`).
          **Gap.** `ThreadSpawnMachine` (the address space's reservation of guard,
          stack and control page) has a conformer only in that test host; no
          kernel composition routes `TarwinCall.threadSpawn`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "17094-17105")

        DocMarkdown(#"""
        Narrowed at 11853 (the change of 11804; read; host evidence in the
          §10 entry above). The conformance guest's `CallGuestMachine` now
          conforms to `ThreadSpawnMachine` and routes `ThreadSpawnCalls`, and its
          target boundary records valid and invalid `threadSpawn` executions on
          all three instruction-set guests. That supersedes "a conformer only in
          that test host". The §11.3 composition gap is narrower, not closed:
          the machine is the guest's first-fit arena over one flat user block,
          not the memory manager of a kernel, and no linked kernel composes the
          call. The normative user-visible thread primitive of §11.3 rule 1
          remains `Thread.create` plus `Thread.start`; the fused spawn is
          LibTessera's composed fast path, whose kernel-side layout choices are
          EX-167/EX-168 in `tarwin-syscall/decisions.md` rather than the
          `docs/decisions.md` that §1.4 rule 1 names.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "17106-17118")

        DocMarkdown(#"""
        Folded at 9247 (EX-169 and EX-170, the change of 9168; read), §11.4
          rule 3 ("When nothing handles an exception, the process terminates
          and the crash handler records a crash report (section 28.4)") and
          LibTessera.md section 20.2. `Crash.setReporter` has a kernel
          conformer: `KernelTaskContext` conforms to `CrashReporterContext`
          over a `CrashReporterMachine`
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/CrashReporter.swift:6`,
          `:15`, `:29`), which supersedes "conformed to by a test only" in the
          §11.4 entry above. A reporter is a record of `KernelExceptionSpace`
          keyed by the process's koid (`ExceptionSpace.swift:223`, tag 5
          beside the four lanes, `:254`); a new registration replaces the
          process's previous one. At the end of an unhandled route the
          faulting thread writes the report with no lock held, before
          `recordCrash` and before the process is told to terminate
          (`ExceptionRaise.swift:104`, `:109`); a channel that cannot take
          the report does not hold the crash back.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "17119-17134")

        DocMarkdown(#"""
        Not in the specification, chosen by EX-169 and EX-170: where the
            registration lives, that `tessera.debug.crash` is an exact-name
            query on the signed note and not a bit of the entitlement word
            (it is not in §25.4's kernel-enforced table), and that the report
            precedes termination. EX-170's reason gives "to the registered
            reporter channel" as the words of rule 3; Tarwin.md has no such
            words (rule 3 is quoted above, and "reporter" occurs nowhere in
            it): the registered channel is LibTessera.md section 20.2's
            ("Registers a channel that receives CrashReport ... before
            termination"). The choice agrees with both documents; the row's
            citation is the owner's to correct. No text was changed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "17135-17145")

        DocMarkdown(#"""
        **Gaps that stand.** `CrashReporterMachine`
            (`permitsCrashReporter(of:)`) and `ExceptionMachine.sendCrashReport`
            have no conformer outside the package's test host (searched the
            sources of every package and of `tessera/build`), and no trap
            handler of the linked kernel calls `raise` (the §18.4 entry, gap
            (a)), so no kernel registers a reporter or writes a report. EX-169
            and EX-170 are rows of `tarwin-syscall/decisions.md` only; §1.4
            rule 1 names `docs/decisions.md`. Host evidence only
            (`CrashReporterTests.swift`, 8 tests). The status stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "17146-17154")

        DocMarkdown(#"""
        Read at 9247: the entry above on the fused `Thread.spawn` (EX-167,
          EX-168; written by the change of 9074) was compared with its
          sources and stands.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "17155-17157")

        DocMarkdown(#"""
        Folded at 9418 (EX-172 and EX-173, the change of 9346; read), §11.4
          rule 1 (the thread's and the process's exception lanes) and
          LibTessera.md section 20.2. `Debug.isAttached` and `Debug.break`
          have a kernel conformer: `KernelTaskContext` conforms to
          `DebugCallContext` over a `DebugBreakMachine`
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/DebugBreak.swift:5`,
          `:19`). A debugger is attached when the calling thread's lane or its
          process's has a handler (`KernelExceptionSpace.isBound`,
          `ExceptionSpace.swift:368`: one load when no lane is bound in the
          kernel, else a hashed lookup under the space's lock for each of the
          two lanes). `Debug.break` then offers a `breakpoint` message built
          from the caller's user state to those two lanes only
          (`deliver(_:toOwnLanesOnly:)`) and never records a crash or ends the
          process.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "17158-17171")

        DocMarkdown(#"""
        Not in the specification, chosen by EX-172 and EX-173: what "an
            attached debugger" is on Tarwin (§11.4 has no debugger object, and
            §28.5's debugger is the kernel's own stub), that a job's handler
            and the system crash handler do not count, and that the break
            stops after the process's lane. Tarwin.md does not name either
            call; both are LibTessera's. No text was changed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "17172-17177")

        DocMarkdown(#"""
        **Gaps that stand.** `DebugBreakMachine` (`withCallerState`) has no
            conformer outside the package's test host
            (`Tests/TarwinCallKernelTests/Host.swift:745`), as for the other
            exception providers (the EX-169 entry above). EX-172 and EX-173 are
            rows of `tarwin-syscall/decisions.md` only; §1.4 rule 1 names
            `docs/decisions.md`. Host evidence only (`DebugBreakTests`, run
            here with `SystemInfoTests`: 12 tests, passed).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "17178-17184")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 10962 (round 67;
          sources read, and three suites of `tarwin-object` run here with
          `nice -n 10 swift test -j 2 --filter`: `JobTreeTests` (10),
          `ExceptionDeliveryTests` (5), `ExceptionBacktraceTests` (7), and
          four of `tarwin-syscall/providers`: `TaskTests`, `ExceptionTests`,
          `ProcessCreationTests`, `ThreadSpawnTests` (35 tests together); all
          passing). Line numbers are those of 10962. What changed since 4230
          and what did not:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "17185-17192")

        DocMarkdown(#"""
        **Where the section is composed.** The linked kernel
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel`, thirteen
            files) imports neither `TarwinObject` nor `TarwinCallKernel`, so it
            still has no job tree, no root job, no process and no user thread.
            Out of date in the entry of 4230: "no source outside tests and
            benchmarks constructs a `KernelTaskSpace`, a `KernelThreadSpace` or
            a `KernelTaskContext`". The conformance guest now constructs all
            three (`conformance/guest/Sources/GuestCases/Syscalls.swift:201`,
            `:212`, `:828`), with a root job, and binds a resource directory
            (`:289`); its `CallGuestMachine` (`:377`) is the one conformer of
            `CallMachine`'s `kick`, `stop`, `exitCurrentThread`, `terminated`,
            `prepareThread`, `discardThread`, `started` and `apply` that does
            anything (`:500` to `:555`; the two probes' are empty,
            `libtessera/Tests/TargetProbe/Kernel.swift:266`,
            `tarwin-syscall/tests/UserTrapProbe/Kernel.swift:163`). The guest
            is a test image with a world of its own (one user block, a scripted
            clock), not a kernel composition: sections 10 and 34 hold what it
            proves. The status stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "17193-17210")

        DocMarkdown(#"""
        §11.1, the tree and the table: unchanged in substance. `JobLimits`
            (`tarwin-object/Sources/TarwinObject/JobTree.swift:3`) has gained
            `denials` (`:13`; three bits, narrowing the entitlement ceiling
            through `TarwinEntitlement.jobCeiling`,
            `tarwin-object/Sources/TarwinObject/Entitlements.swift:37`, read at
            `ProcessExecution.swift:268`; section 25 holds it). `cpuShare`
            (`:8`) still has no window. The readers of each row are those of
            2532, at `attach` (`:638`), `resizeFootprint` (`:667`),
            `lastHandleClosed` (`:791`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "17211-17219")

        DocMarkdown(#"""
        §11.1, "Jetsam band", "CPU limit", "I/O ceiling". **Gap,
            narrowed by one caller.** `KernelTaskSpace.standing(of:)`
            (`tarwin-syscall/providers/Sources/TarwinCallKernel/TaskSpace.swift:629`)
            now has a caller outside its package: the GPU footprint ledger
            reads the gate before it charges a client
            (`tarwin-gpu/gpu-kernel/Sources/TarwinGPUKernel/KernelGpuFootprints.swift:188`,
            `:202`; section 22.1 rule 2). It reads `gate` only. `jetsamBand`,
            `ioRank` and `cpuShare` of a standing are still read by no source
            outside `JobTree.standing` (`JobTree.swift:815`, `:828`) and the
            hosted kernel's own `JobPolicy`
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Pressure.swift:42`),
            so no job's band reaches the victim index of §13.10, no I/O ceiling
            a request queue of §20.2 and no CPU limit the scheduler (section
            12, the entry of round 66). `Job.create` and `Job.setPolicy` still
            copy the band, the I/O rank and kill on close from the parent
            (`tarwin-syscall/providers/Sources/TarwinObjectCalls/JobControlCalls.swift:88`
            to `:91`): open question 10 stands.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "17220-17236")

        DocMarkdown(#"""
        §11.1, "frozen processes use no CPU and are first in line for
            memory reclamation". **Gap, unchanged.** `Job.freeze` and
            `Job.thaw` set the tree (`JobControlCalls.swift:163`, `:165`;
            `JobTree.setFrozen`, `:755`; the gate, `:802`). The memory side,
            `UserAddressSpace.setFrozen`
            (`tarwin-mm/Sources/TarwinMM/AddressSpace.swift:1533`) over
            `MemoryObjectSpace.setReclaimFirst`
            (`tarwin-mm/Sources/TarwinMM/MemoryObject.swift:3430`), still has
            no caller outside `tarwin-mm`'s tests.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "17237-17245")

        DocMarkdown(#"""
        §11.2 rule 1. **Gap, narrowed in the loader.** The loading part
            ("loads the executable and its dependencies (section 7.2)") now
            exists as code a kernel can call: `launchExecutable`,
            `loadBoundProcess` and `endLaunchedProcess` of
            `KernelProtectedData`
            (`tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/ImageProcessLaunch.swift:214`,
            `:272`, `:322`), called by the process image installer
            (`ProcessImageInstall.swift:385`, `:401`, `:437`), and the main
            thread's area (`MainThreadArea.swift`); section 7 holds them. They
            are called by no source outside `tarwin-loader` and its tests.
            `ProcessLaunchMachine.prepareProcess`
            (`tarwin-syscall/providers/Sources/TarwinCallKernel/ProcessCreation.swift:61`,
            called at `:177`) is still conformed to by test machines only
            (`providers/Tests/TarwinCallKernelTests/Host.swift:719`,
            `libtessera/Tests/LibTesseraNativeTests/TaskKernelTests.swift:816`);
            the guest's machine does not conform, so not even the guest creates
            a process through `Process.create`. Nothing joins the loader's
            launch to the provider's `prepareProcess`, and nothing sets the
            memory-tagging mode, `vscale` or the shadow-stack configuration of
            a process. `KernelTaskSpace.bind(resources:)` (`TaskSpace.swift:221`)
            is called by the guest only.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "17246-17266")

        DocMarkdown(#"""
        §11.2 rule 2: unchanged; no Launcher service exists (the callers of
            the private bank are LibTessera's wrapper,
            `libtessera/Sources/LibTesseraNative/Launcher.swift`, and tests).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "17267-17269")

        DocMarkdown(#"""
        §11.2 rule 3: unchanged. `issueArmKeys`
            (`ProcessExecution.swift:474`) is called by
            `tarwin-security/random/Sources/TarwinProcessKeys/ArmProcessKeys.swift:27`
            only, which no kernel composition calls.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "17270-17273")

        DocMarkdown(#"""
        §11.3 rules 1, 2 and 4: unchanged. `prepareThread`
            (`CallMachine.swift:119`; called at `ThreadSpace.swift:232` and
            `ProcessCreation.swift:210`) has the guest's conformer (`:529`)
            and no kernel's. The shadow-stack size of rule 2
            (`rvUserShadowStackBytes`,
            `tarwin-arch-rv64/Sources/TarwinArchRv64/Security.swift:57`, and
            its two siblings) is still called by nothing outside the
            architecture packages and the hosted kernel's contract
            (`tarwin-task/Sources/TarwinTaskCore/ThreadCreateContract.swift:33`).
            Rule 3 is section 12.10's (round 66).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "17274-17283")

        DocMarkdown(#"""
        §11.4 rule 1. **Out of date in the entry of 4230, item (b), and
            corrected here.** "`deliverException`, `ExceptionRouteCursor`,
            `ExceptionMessage` … are named by no source outside `tarwin-object`"
            no longer holds for two of the four: `KernelTaskContext.raise`
            walks an `ExceptionRouteCursor`
            (`tarwin-syscall/providers/Sources/TarwinCallKernel/ExceptionRaise.swift:57`,
            `:94`), as the EX-151 entry above already said, and `Debug.break`
            builds an `ExceptionMessage` (`DebugBreak.swift:54`).
            `deliverException` (`ExceptionDelivery.swift:172`) and
            `collectFramePointerBacktrace` (`ExceptionBacktrace.swift:81`) are
            still called by tests only, so no message outside a test carries
            the backtrace of rule 2. Items (a) and (c) stand: the lanes are
            records of `KernelExceptionSpace`, filled by no call of either
            specification but `Crash.setReporter` (open question 27), and no
            source turns an architecture's user-fault kind into an
            `ExceptionCause`. **Gap, unchanged:** `raise` has no caller outside
            tests (searched `.raise(` in every source of `tarwin` and
            `tessera/build`: the other matches are interrupt lines of device
            models), and `ExceptionMachine` has no conformer outside two test
            machines (`Host.swift:664`,
            `libtessera/Tests/LibTesseraNativeTests/TaskServicesKernelTests.swift:213`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "17284-17304")

        DocMarkdown(#"""
        §11.4 rule 2, "the code in the trap-site table for TIR traps".
            **Gap, narrowed in the loader.** The lookup now exists:
            `ProcessImageTables.trapCode(at:)`
            (`tarwin-loader/Sources/TarwinLoader/ProcessImageTables.swift:197`),
            kept by `ProcessImageSet` (`ProcessImageSet.swift:217`); the
            section 7 entry holds it. It is called by tests only, and
            `ExceptionCause.tirTrap(code:)` is still constructed by tests only.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "17305-17311")

        DocMarkdown(#"""
        §11.4 rule 3. **Out of date in the entry of 4230 and corrected
            here:** "`ExitReason.crashed` … is passed by no source". `raise`
            ends the process with `TaskExit(.crashed, …)` whose code is the
            message's runtime code (`ExceptionRaise.swift:73`, `:74`), after
            the reporter's report and `recordCrash`. The gap that stands is the
            one above: nothing calls `raise`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "17312-17317")

        DocMarkdown(#"""
        §11.4 rule 4: nothing to find, as before.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "17318-17318")

        DocMarkdown(#"""
        §11.5, "or by jetsam". **Gap, unchanged.** `ExitReason.outOfMemory`
            (`ProcessExecution.swift:3`) is passed by no source (every other
            `.outOfMemory` in the tree is an error of another type). The two
            callers of `KernelTaskSpace.terminate` (`TaskSpace.swift:676`)
            outside tests are the crash (`ExceptionRaise.swift:73`) and a
            creation that failed (`ProcessCreation.swift:201`);
            `MemoryPressureMachine.terminate`
            (`tarwin-mm/Sources/TarwinMM/PressureThread.swift:285`) is still
            conformed to by a test and the guest
            (`conformance/guest/Sources/GuestCases/MemoryFaultEntry.swift:789`).
            "Its memory released" is `CallMachine.terminated(process:)`, which
            in the guest counts (`Syscalls.swift:524`) and in no kernel
            releases an address space. The other consequences are
            `KernelTaskSpace.settle` (`TaskSpace.swift:699`), as recorded.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "17319-17332")

        DocMarkdown(#"""
        No text of the specification was changed; open questions 10 and 27
            stand.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "17333-17334")

        DocMarkdown(#"""
        Folded at 13134 (JT-004, the change of 13134; read, tests not run),
          §11.1's freeze/thaw and §11.5's job kill as system-call provider
          behavior. `JobTree.frozenTransition` and `killTransition`
          (`tarwin-object/Sources/TarwinObject/JobTree.swift:779` to `:840`)
          distinguish `changed`, `latent`, `unchanged` and `refused`; the provider
          (`tarwin-syscall/providers/Sources/TarwinObjectCalls/JobControlCalls.swift:158`
          to `:174`) preserves idempotent success but kicks member processes only
          for `changed`. `JobControlTests.swift:375` to `:407` is the scale
          regression guard: with 512 member processes, repeated freeze calls add
          no kick and therefore do not walk the victim population again. This
          closes the repeated-control cost defect inside the package/provider
          mechanism. The larger composition gap stands: no linked kernel composes
          this job tree and provider, so §11.1 and §11.5 remain Mechanism rather
          than target-proven. JT-004 is a row of `tarwin-object/decisions.md`
          only at 13194 (section 38).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "17336-17350")
    }
}
