import DocKit

/// Specification audit for §17, Time and timers. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 20987–21643.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§17 Time and timers — Partial", path: "tarwin/spec-audit/foundation/17-time-and-timers")
enum SpecAudit17TimeAndTimers {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 20987–21643. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "20987-21643")
            .docAttribute("audit-source-sha256", "517099e3d7ab8a4265e36377735b679ed715d053119128f4d33c110d3dd4e429")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 17364 (the change of 17364, recorded centrally as TS-183; read,
          not run), §17.2. The target-CPU half of a machine clock refresh is now one
          package operation. It samples the exact owed ticket, refreshes that CPU's
          lane and architectural comparator from the already published clock and only
          then acknowledges the ticket. A missing clock snapshot remains
          unacknowledged, a ticket superseded during service is explicit uncertainty
          rather than completion evidence for either generation, and the interrupt-
          safe form masks across ticket sampling, lane repair, comparator programming
          and acknowledgment. This removes the three-call composition hole in the
          rendezvous, but no architectural multi-CPU clock correction ran here. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "20989-20999")

        DocMarkdown(#"""
        Folded at 16204 (the changes of 16175 and 16179; read, not run), §17.2.
          Scheduler timer wakes preserve the owed deadline for section 12.11 latency
          accounting, while the deep-timekeeping module and instantiation objects are
          held to the freestanding machine-code profile (TS-174). The timer semantic
          is host-tested and the machine-code check is a compile gate; neither is a
          booted multi-CPU timer acceptance run. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "21001-21006")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15897, 16079 and 16147; read, not run),
          §17.2. Deep timer mutation is now mutation-and-replan: owning-CPU arm, rearm,
          cancellation, publication and withdrawal reprogram the same lane's comparator
          before returning, while a remote publisher kicks only for exact
          earlier-or-unproven deadline evidence (restored as TS-173). Comparator
          interrupt service is split so lane-owned queues drain before external owners
          drain and republish their own queues ahead of the single comparator write
          (TS-172). Scheduler wake composition now uses those deadline centres. Host
          tests and embedded composition evidence only; no architectural timer hardware
          ran the complete scheduler. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "21008-21017")

        DocMarkdown(#"""
        Folded at 15710 (the changes of 15654, 15688 and 15693; read, not
          run), §17.2. The deep-timer package composes clock publication with
          per-CPU lane propagation in one serialized transition (the TS-166
          decision of 15654: a lane brought back into agreement with the
          published clock snapshot either refreshes its exact one-shot
          comparator state or marks its queue evidence unavailable, never
          retaining stale concrete deadlines — `ClockTransitions.swift`), gains
          the fixed-storage UTC deadline queue around `OneShotTimers` — owners
          keep deadlines in UTC, only the projected Boot window is published
          for comparator coalescing, so a UTC step, slew or leap smear never
          rewrites timer objects (`UTCQueue.swift`) — and now has an Embedded
          Swift check target of its own (`tarwin-time/deep/check/Instance.swift`,
          `check-embedded.sh`). Host and embedded-check evidence; nothing of it
          is composed in the linked kernel. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "21019-21032")

        DocMarkdown(#"""
        Folded at 15580 (the change of 15576; read, not run), §17.1. The
          deep-timekeeping package gains the architectural deadline adapters
          (`tarwin-time/deep/Sources/TarwinTimeDeep/ArchitectureTimers.swift`),
          binding the lane mechanism to the per-architecture timer hardware
          shapes. Host-tested mechanism. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "21034-21038")

        DocMarkdown(#"""
        Folded at 15526 (the change of 15507; read, not run), §17.1. The
          deep-timekeeping package gains per-CPU timer lanes with exact keys,
          expirations and interrupt results
          (`tarwin-time/deep/Sources/TarwinTimeDeep/TimerLane.swift:6` to `:35`)
          beside its CPU accounting (`CPUAccounting.swift`). Host-tested
          mechanism; the standing gap that the linked kernel's local timers
          serve only the boot processor's scheduler stage is unchanged. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "21040-21047")

        DocMarkdown(#"""
        Folded at 15432 (the change of 15347; read, not run), §17.2. The
          `tarwin-time/deep` package implements deep deadline publication and
          tickless one-shot comparator state: sources publish coalesced earliest
          windows in Monotonic or Boot time, `unavailable` is not a deadline,
          CPU-time deadlines become Monotonic through continuous-execution
          checkpoints, and replanning distinguishes fire-now, exact armed,
          clock-unreadable and programming-refused outcomes
          (`tarwin-time/deep/Sources/TarwinTimeDeep/DeadlineCenter.swift:1` to
          `:45`; `Tickless.swift:1` to `:56`, `:308` to `:354`). No production
          owner outside the package/tests was found, so timer objects, scheduler
          sleep queues and idle entry do not yet use it. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "21049-21059")

        DocMarkdown(#"""
        Folded at 15365 (the change of 15310, TS-160; read, not run), §17.1.
          The W1 clock publisher now receives the object identities of the Clock
          and Power resources when its pinned time page starts, and every update
          presents the acting resource to `PublishedClocks` rather than treating
          the publisher itself as authority (`tessera/build/tarwin/Sources/TarwinW1Bootstrap/ClockPage.swift:707`
          to `:738`). This is in the W1 bootstrap composition, but still aarch64
          bootstrap machinery rather than target clock-service end-to-end
          evidence. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "21061-21068")

        DocMarkdown(#"""
        Folded at 13729 (the change of 13714; read, not run): the timer table's
          fixed slots, free/object chains and five embedded heaps are now in
          memory-safe pinned storage. The documented semantics remain the §17.1
          monotonic/boot clock split, coalescing by window end, wake-source
          accounting and completion reservation at arm time. No composed kernel is
          shown calling `systemSlept`, reading `nextWakeBoot` or programming the
          architectural comparator from this table. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "21071-21077")

        DocMarkdown(#"""
        Folded at 13659 (the change of 13618; read, not run): the native
          conformance guest gained `time.clock-page` and `time.timer-deadlines`.
          The first publishes and reads a time page while the machine's
          architectural counter runs, then checks a boot UTC step and a positive
          slew for continuity without moving Monotonic or Boot. The second arms two
          Boot timers with overlapping slack, proves nothing fires before the first
          deadline, programs the machine's deadline comparator once at the first
          closing window, and drains both expired one-shot timers in deadline order.
          They are registered in the scheduling guest case list. This is native
          machine evidence for §17.1 and §17.2.1, still QEMU/probe evidence rather
          than a production kernel composition or reference-device timing proof. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "21079-21090")

        DocMarkdown(#"""
        §17.1: clocks `tarwin-time/Sources/TarwinTime/OneShotTimers.swift:2`; slew
          limit `SystemClocks.swift:94`; `LeapSmear.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "21092-21093")

        DocMarkdown(#"""
        §17.2: slack and wake timers `OneShotTimers.swift:53`, `:235`.
          Rule 3's per-CPU deadline timers run on a machine for all three
          architectures: `tarwin-time/tests/ArmDeadlineProbe/run.sh` (generic timer),
          `tests/RvDeadlineProbe/run.sh` (Sstc) and `tests/X64DeadlineProbe/run.sh`
          (local APIC in TSC-deadline mode under KVM, TS-106). Gap: the x64 run on
          this build host uses the corroborated-rate image, because the host hides
          the invariant-TSC bit; the strict image is shown to refuse there and has
          not run to completion on a host that reports an invariant TSC.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "21094-21101")

        DocMarkdown(#"""
        Re-read at 2443, no new gap in the mechanism: the five clocks
          `OneShotTimers.swift:2`; calibration against a second reference
          `CounterCalibration.swift:14`; the time page `TimePage.swift`,
          `PublishedClocks.swift`, read without a call by
          `libtessera/Sources/LibTesseraNative/Time.swift`; coalescing within slack
          `Counters.swift:70`, `OneShotTimers.swift:623`; no tick for a lone thread
          `tarwin-sched/Sources/TarwinSched/BootstrapCPU.swift:2330`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "21102-21108")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 2839. The citations
          above moved: the five clocks are `TimerDomain`
          (`tarwin-time/Sources/TarwinTime/OneShotTimers.swift:1`), the slack
          bands `TimerTolerance` (`:34`) and `backgroundSlack`
          (`Counters.swift:63`), the 500 ppm budget `SystemClocks.swift:58`, the
          step and the slew `:91` and `:103`. The mechanism of `tarwin-time` is
          as recorded. What the re-read adds is who uses it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "21109-21115")

        DocMarkdown(#"""
        **Gap, §17.2 rule 1 ("Timer objects fire at a deadline on a clock"):**
            there are two timer tables and the system calls reach the one that
            has no clock. `Timer.create`, `Timer.set`, `Timer.setPeriodic` and
            `Timer.cancel` are `TimerCalls`
            (`tarwin-ipc/Sources/TarwinIPCObservers/TimerCalls.swift`) over
            `TimerTable` (`TimerObjects.swift`). `Timer.create` takes Monotonic
            or Boottime (`TimerCalls.swift:68`, as 16-libtessera.md section 8
            has it) and hands the clock to the context; the table's `register`
            does not take it, a slot has no field for it, and the context
            protocol gives every timer one instant, "the kernel monotonic time"
            (`TimerCaller.withTimers`, `TimerCalls.swift:19`). A Boottime timer
            is therefore a Monotonic one: after a sleep it fires late by the
            time slept. The only conformer is the hosted kernel
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/TimerIntegration.swift:30`),
            which records the clock by object and never reads it, because that
            kernel does not sleep. `OneShotTimers` of `tarwin-time`, which has
            the five clocks, a queue per clock and the conversion of a UTC
            deadline (`WakePlan.swift:23`), is constructed outside tests only
            for thread sleeps in the hosted kernel (`Kernel.swift:38`) and in
            the conformance guest (`conformance/guest/Sources/GuestCases/PowerWake.swift:306`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "21116-21135")

        DocMarkdown(#"""
        **Gap, §17.2 rule 1 ("a slack the caller states or the thread's QoS
            implies"):** no timer gets a slack from its thread's class.
            `TimerCalls` passes the caller's `slack` word as it is
            (`TimerCalls.swift:104` to `:117`); the bands exist
            (`TimerTolerance`) and so does the mapping from a scheduling class
            (`timerTolerance(forSchedulingClass:)`,
            `tarwin-sched/Sources/TarwinSched/TimerPolicy.swift:9`), which no
            source calls. See open question 19: LibTessera gives slack 0 the
            meaning "precise", so the call has no way to leave the slack to the
            class.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "21136-21145")

        DocMarkdown(#"""
        §17.2 rule 1 ("coalesces timers within their slack"): `TimerTable`
            orders its programming by the end of each window
            (`TimerObjects.swift:257`, `nextDeadline`) and fires everything due
            at a turn (`:459`). **Gap:** `nextDeadline` has no caller outside
            tests; the hosted kernel calls `fireDue` on its own turns
            (`Kernel.swift:225`) and programs nothing from the table.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "21146-21151")

        DocMarkdown(#"""
        **Gap, §17.2 rule 2 ("Timers marked as wake sources wake the system
            from sleep"):** `TimerTable.arm` checks the entitlement for the
            `Wake` option and then drops the option
            (`TimerObjects.swift:396` to `:401`; `TimerSlot`, `:8`, has no field
            for it). Nothing carries a timer object's deadline to the wake plan
            of §26.2: `nextWake(preparingSleep:)` (`WakePlan.swift:56`) reads
            `OneShotTimers`, which holds no timer object. The entitlement
            itself is `tessera.power.wake`, now in §25.4 (TW-038, see §25).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "21152-21159")

        DocMarkdown(#"""
        §17.2 rule 2 ("others are deferred while the system sleeps"):
            follows from evaluating against Monotonic time, in both tables;
            `OneShotTimers` also refuses a sleep that a Monotonic wake source
            could not end (`TimerSleepAdmission`, `OneShotTimers.swift:29`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "21160-21163")

        DocMarkdown(#"""
        **Gap, §17.1 (`Monotonic` "not advancing during system sleep",
            `Boot` "including sleep"):** `SystemClocks.suspend` and `resume`
            (`SystemClocks.swift:113`, `:123`) make the difference, through
            `PublishedClocks.update(.suspend)` and `.resume(sleptNS:)` under the
            `Power` resource (`PublishedClocks.swift:50`). No source calls
            either: the suspend path of `tarwin-power` takes a `TimerWakePlan`
            and tells no clock that the system slept or for how long
            (`tarwin-power/Sources/TarwinPower/SystemSleep.swift`,
            `TarwinPowerHosted/HostedSuspendPlatform.swift:154`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "21164-21172")

        DocMarkdown(#"""
        **Gap, §17.1 ("set only by the time service through the `Clock`
            resource", "slews UTC at most 500 ppm and steps it only at boot or
            by explicit administrative action", "leap seconds are smeared over
            24 hours"):** the kernel operations are `stepUTC`, `slewUTC` and
            `scheduleLeap` (`LeapSmear.swift:43`, window `:6`), reached through
            `PublishedClocks.update`, which compares a resource word the caller
            supplies. No system call reaches them (open question 20), and no
            source outside tests calls `update`, except
            `tessera/build/tarwin/Sources/TarwinW1Bootstrap/ClockPage.swift:49`,
            which calls an initializer `PublishedClocks` no longer has (it now
            takes the two resources). UTC is therefore absent on every kernel:
            the hosted kernel starts its clocks without one (`Kernel.swift:100`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "21173-21184")

        DocMarkdown(#"""
        **Gap, §17.1 ("calibrated at boot against the firmware-reported
            frequency and, where available, a second reference"):**
            `BootCounterRate` (`CounterCalibration.swift:22`) has no caller
            outside the tests and the deadline probes; the linked kernel
            (`tessera/build/tarwin-kernel`) constructs no `SystemClocks`, and
            the hosted kernel's counter is the host's clock in nanoseconds.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "21185-21190")

        DocMarkdown(#"""
        **Gap, §17.1 ("Every process maps the kernel time page"):** the
            hosted kernel writes the page (`Kernel.swift:102`) and maps it into
            no process; its only reader is a test. The linked kernel has no time
            page. LibTessera's reader (`libtessera/Sources/LibTesseraNative/Time.swift:43`)
            has nothing to be given. See §10.4.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "21191-21195")

        DocMarkdown(#"""
        `ThreadCpu`, `ProcessCpu`: `Time.read` takes the five selectors
            (`tarwin-syscall/providers/Sources/TarwinKernelCalls/TimeCalls.swift:10`)
            and CPU-time queues are bound to one thread or process
            (`TimerClockBinding`). `TimeCallClock` is implemented by the hosted
            kernel only; `TimeDetailsSource` (`Time.resolution`,
            `Time.realtimeDetails`) by no source.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "21196-21201")

        DocMarkdown(#"""
        Status changed from Mechanism to Partial: rule 1's class slack and
            rule 2's wake timers are not behind the timer calls in any form.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "21202-21203")

        DocMarkdown(#"""
        §17.1 at 3575 (AH-044, folded at 3607; read, tests not run). The
          hosted machine can now be given what a calibration checks against:
          the frequency firmware reports for the counter, right, wrong or
          absent; a second reference that wraps, has its own error and takes
          time to read; a per-CPU counter skew; and a real-time clock in the
          reset domain that survives resets and soft reboot
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/TimeHardware.swift:14`
          `HostedReferenceTimer`, `:86` `installTimeHardware`, `:139`
          `readCounter`, `:212` `passTime`). **Gap that remains:** no source
          outside `tarwin-arch-hosted` and its tests names any of these, so
          `BootCounterRate` and the cross-CPU rendezvous of `tarwin-time` are
          still not run against them, and the calibration gap above stands as
          written.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "21204-21216")

        DocMarkdown(#"""
        §17.1, §17.2 at 3636 (IP-071, folded at 3717; `TimerClockTests` run
          here, 10 tests passed). The timer table behind the system calls now
          has a clock and a wake mark, which closes the first and third gaps of
          the re-read of 2839 in the table itself. `Timer.create`'s clock word
          is `TimerClock` (`tarwin-ipc/Sources/TarwinIPCObservers/TimerObjects.swift:11`)
          and `register` takes it (`:303`); a slot keeps it and whether its
          arming is a wake source (`:47`, `:49`). The table is driven with
          Monotonic instants and holds the time slept (`slept`, `:97`;
          `systemSlept(for:)`, `:297`), so a Boot timer whose deadline passed in
          a sleep is due at the first turn after it and a Monotonic one is not;
          `nextDeadline` (`:275`) covers both clocks, `nextWakeBoot` (`:289`) is
          the earliest window end among armed Boot wake sources, and
          `monotonicWakeSources` (`:101`) counts those a sleep cannot carry
          (TS-088). **Gaps that remain:**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "21218-21231")

        DocMarkdown(#"""
        No source outside the tests calls `systemSlept`, reads
            `nextWakeBoot` or `monotonicWakeSources`, or programs a timer from
            this table's `nextDeadline` (searched in every package and in
            `tessera/build`). The one conformer of `TimerCaller` is still the
            hosted kernel
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/TimerIntegration.swift:30`),
            which does not sleep and calls `fireDue` on its own turns. So
            "Timers marked as wake sources wake the system from sleep" (§17.2
            rule 2) has its instant and nothing that sets a wake alarm to it:
            the wake plan of §26.2 (`tarwin-time`, `WakePlan.swift`) still reads
            `OneShotTimers`, which holds no timer object, and `tarwin-power`'s
            suspend path names neither table of `tarwin-ipc`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "21232-21243")

        DocMarkdown(#"""
        Two clocks only. A timer object is Monotonic or Boot, as
            16-libtessera.md section 8 has it; §17.2 rule 1's "a deadline on a
            clock" is met for those two and the table has no UTC or CPU-time
            timer, which no call asks for.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "21244-21247")

        DocMarkdown(#"""
        The class slack of rule 1 (open question 19) and the gaps of §17.1
            on `SystemClocks.suspend` and `resume`, UTC, calibration and the
            time page are unchanged: this change gives the timer table its own
            count of the time slept and does not tell the clocks.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "21248-21251")

        DocMarkdown(#"""
        §17.2 at 4299 (IP-073, folded at 4400; `TimerSpaceTests` run here,
          13 tests passed). The native kernel has its timer objects:
          `KernelTimerSpace`
          (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelTimerSpace.swift:74`)
          pools them in storage its creator supplies and keeps their deadlines
          in shards, one `TimerTable` behind one spin lock each, which a kernel
          sizes at one per CPU ("Deadline timers are programmed on the per-CPU
          architectural timer", rule 3); a timer joins the shard of the CPU that created it
          (`create(ownerJob:cpu:)`, `:341`). `KernelTimerContext`
          (`KernelTimerContext.swift:37`, `TimerCaller` at `:108`) puts
          `TimerCalls` over the native call context. Each shard publishes its
          earliest deadline (`nextDeadline(shard:)`, `KernelTimerSpace.swift:223`) and the machine is
          told when a call made it sooner (`TimerCallMachine.timerDeadlineChanged`,
          `KernelTimerContext.swift:21`); `fire(shard:now:ports:)`
          (`KernelTimerSpace.swift:262`) is what a CPU's timer interrupt calls. The space forwards
          `systemSlept(for:)`, `nextWakeBoot` and `monotonicWakeSources`
          (`KernelTimerSpace.swift:276`, `:289`, `:302`) to every shard, and `wakeEntitled` asks the
          machine for `tessera.power.wake` at each call
          (`KernelTimerContext.swift:14`, `:111`). The cost of a timer does not
          grow with the number armed
          (`kernel/Tests/TarwinIPCKernelTests/TimerSpaceBenchmarkTests.swift:104`).
          The hosted kernel's conformer was changed with it (`withTimers` now
          takes the source name,
          `tessera/build/tarwin-hosted/Sources/TarwindKernel/TimerIntegration.swift:56`).
          **Gaps that remain:**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "21253-21277")

        DocMarkdown(#"""
        No source outside the tests constructs a `KernelTimerSpace` or
            conforms to `TimerCallMachine`, and `tarwin-ipc/kernel` is not among
            the linked kernel's modules (§16, the re-read of 4400). So nothing
            programs an architectural timer from `timerDeadlineChanged`, calls
            `fire` from a timer interrupt, calls `systemSlept` or reads
            `nextWakeBoot`: the first gap of the 3636 entry stands, now with the
            native space as the thing that is not driven.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "21278-21284")

        DocMarkdown(#"""
        IP-073 states one itself: timers armed through a port's submission
            ring arrive under the port lock, before the shard lock, and are not
            covered natively.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "21285-21287")

        DocMarkdown(#"""
        The class slack of rule 1 (open question 19) is unchanged: the
            context passes the caller's slack word.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "21288-21289")

        DocMarkdown(#"""
        §17.1 at 4470 (TS-126 to TS-129; `TarwinTimeHostedTests` run here, 16
          tests passed, and `CounterExchangeTests`, 7 passed; the kernel profile
          of `tarwin-time` holds on the three targets). The hosted machine's
          time hardware of AH-044 now has a user, the nested package
          `tarwin-time/hosted` (`TarwinTimeHosted`):
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "21291-21295")

        DocMarkdown(#"""
        "calibrated at boot against the firmware-reported frequency and,
            where available, a second reference":
            `HostedMachine.bootCounterFrequency`
            (`tarwin-time/hosted/Sources/TarwinTimeHosted/BootCalibration.swift:56`)
            runs `BootCounterRate` against the machine's wrapping reference
            through `ReferenceCounter`
            (`tarwin-time/Sources/TarwinTime/ReferenceCounter.swift`), accepts
            the reported frequency alone where there is no reference, and
            refuses a machine whose report is absent or contradicted.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "21296-21304")

        DocMarkdown(#"""
        One `Monotonic` on every CPU: `CounterExchange`
            (`tarwin-time/Sources/TarwinTime/CounterExchange.swift`), run
            between two hosted CPUs by `HostedTimekeeper.checkPeerCounter`
            (`hosted/Sources/TarwinTimeHosted/Timekeeper.swift`), finds a CPU
            whose counter is skewed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "21305-21309")

        DocMarkdown(#"""
        `Monotonic` "not advancing during system sleep", `Boot` "including
            sleep": `HostedTimekeeper.sleep` publishes the suspend and the
            resume around a park and is tested over the machine's wake alarm.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "21310-21312")

        DocMarkdown(#"""
        UTC "set only by the time service through the `Clock` resource":
            the timekeeper starts with no UTC and reads no real-time clock
            (TS-127); a test plays the time service with the reset domain's
            real-time clock.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "21313-21316")

        DocMarkdown(#"""
        **Gaps that remain:** `HostedTimekeeper` is constructed by the tests
        only. The hosted kernel (`tessera/build/tarwin-hosted`) still starts
        its own `SystemClocks` uncalibrated, the suspend platform of
        `tarwin-power` (`HostedSuspendPlatform.parkBootCPU`) does not call
        `sleep`, and no system call carries the time service's `Clock`
        operations (open question 20). The native kernel calibrates nothing.
        """#)
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "21317-21322")

        DocMarkdown(#"""
        §17.2 rule 2 at 4518 (TS-130; `TimerObjectSleepTests` run here, 3
          tests passed). The wake plan of a system sleep now covers timer
          objects. `SystemSleepTimers`
          (`tarwin-time/Sources/TarwinTime/SleepTimers.swift:27`) folds every
          `OneShotTimers` queue (`include`, `:39`) and every table of timer
          objects (`includeTimerObjects`, `:54`, from the table's `nextWakeBoot`
          and `monotonicWakeSources`) into the one `TimerWakePlan` and
          `TimerSleepAdmission` that `SystemSleep.admit` of `tarwin-power`
          takes; `TimerWakePlan.atMonotonic` (`:7`) is the plan a running CPU
          programs its timer from, given a table's `nextDeadline`. On the hosted
          machine `HostedTimekeeper.sleep(authorizedBy:timers:park:afterWake:)`
          (`tarwin-time/hosted/Sources/TarwinTimeHosted/Timekeeper.swift`) makes
          the fold with the clocks held, refuses a sleep over a Monotonic wake
          source or a wake already owed, and gives `park` the counter value for
          the machine's wake alarm.
          `tarwin-time/hosted/Tests/TarwinTimeHostedTests/TimerObjectSleepTests.swift`
          runs it over the real `TimerTable` of `tarwin-ipc`: a Boot wake
          source's window end is where the sleep ends, a Boot timer that is no
          wake source and falls inside the sleep does not end it and is due at
          the first turn after, a Monotonic timer is as far off after the sleep
          as before, and a queue and a table share one alarm. This closes, for
          the fold and for the hosted timekeeper, "Nothing carries a timer
          object's deadline to the wake plan of §26.2" of the 2839 re-read.
          **Gaps that remain:** `HostedTimekeeper` is still constructed by tests
          only; the suspend path of `tarwin-power`
          (`TarwinPowerHosted/HostedSuspendPlatform.swift`) and the hosted
          kernel build no `SystemSleepTimers`, and the native kernel has no
          sleep path that reads `KernelTimerSpace.nextWakeBoot`. The test's
          table is one `TimerTable`, not the sharded `KernelTimerSpace`, whose
          two words are the same over every shard. Class slack (open question
          19) and the `Clock` calls (open question 20) are unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "21323-21353")

        DocMarkdown(#"""
        §17.1 at 5293 (TS-131; `BootCalibrationTests` run here, 12 tests and
          one benchmark passed, `HostedTimekeeperTests` passed, and the kernel
          profile of `tarwin-time` holds on the three targets). "calibrated at
          boot against the firmware-reported frequency and, where available, a
          second reference" is now one procedure of the kernel profile,
          `calibrateCounter`
          (`tarwin-time/Sources/TarwinTime/BootCalibration.swift`), which the
          hosted machine's `bootCounter` calls and any port can: it corroborates
          an exact report against the reference, accepts it alone where there
          is no reference, and measures a counter nothing states exactly (an
          x64 processor without CPUID leaf 15H) from two agreeing comparisons.
          **Gap that remains:** the native kernel still calibrates nothing;
          `archCounterFrequency` of `tessera/build/tarwin-kernel`
          (`ArchX64.swift`) reads the CPUID leaves itself, takes leaf 16H's
          nominal frequency as the counter's and reads no second reference.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "21354-21368")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 5284, last re-read at
          2839; the change of 5274 (IM-026 to IM-030) is folded here. Every
          symbol below was searched for in the sources of every package and of
          `tessera/build`, outside tests, fuzz targets and benchmarks. No test
          was run and the image was not rebuilt to completion here (Overall 1).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "21369-21373")

        DocMarkdown(#"""
        **§17.1 ("Sources are the architectural counters ... calibrated at
            boot against the firmware-reported frequency and, where available,
            a second reference"), now partly in the linked kernel.** The
            scheduler stage constructs the first `SystemClocks` of a linked
            kernel (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Scheduler.swift:254`),
            from the counter and the rate the machine states: `CNTFRQ_EL0` on
            aarch64 (`ArchAarch64.swift:430`), CPUID leaf 15h, else 16h, on x64
            (`ArchX64.swift:379`), the device tree's `timebase-frequency` on
            rv64 (`ArchRv64.swift:238`). A machine that states no rate is
            refused and stays at the memory stage (IM-026). This replaces "the
            linked kernel ... constructs no `SystemClocks`" of 2839.
            **Gaps:**
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "21374-21385")

        DocMarkdown(#"""
        No second reference. The calibration procedure of the kernel
              profile (`calibrateCounter`,
              `tarwin-time/Sources/TarwinTime/BootCalibration.swift`, TS-131,
              the entry of 5293 above) is called by the hosted machine only;
              the composition takes the stated rate as it is, and the x64 file
              says so ("calibration against a platform timer is not composed",
              `ArchX64.swift:378`). An x64 processor whose CPUID states neither
              leaf is refused, where the procedure could have measured the
              rate.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "21386-21394")

        DocMarkdown(#"""
        On aarch64 the counter read is `CNTPCT_EL0`
              (`archCounter`, `ArchAarch64.swift:434`, `armPhysicalCounter`),
              where §17.1 names `CNTVCT_EL0`. The architecture package's own
              comment leaves the virtual counter to "composition code that has
              proved the virtual offset"
              (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ArchitecturalPrimitives.swift:215`);
              LibTessera's reader is specified over `CNTVCT_EL0`
              (`libtessera/Sources/LibTesseraNative/Time.swift:36`). The two
              counters agree only where the virtual offset a process sees is
              zero; nothing in the composition sets or checks that yet, and it
              has no process to see it. To settle when the time page is mapped.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "21395-21405")

        DocMarkdown(#"""
        The clock is the boot processor's alone: no `CounterExchange`
              with another processor, since none is started.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "21406-21407")

        DocMarkdown(#"""
        **§17.1 (`Monotonic`, `Boot`, `UTC`)**: the composition's clock is
            read for one purpose, converting the run queue's slice end
            (`reschedule`, `Scheduler.swift:175`). Nothing calls `suspend`,
            `resume`, `stepUTC`, `slewUTC` or `scheduleLeap` on it: the
            suspend, UTC and leap gaps of 2839 stand for the linked kernel. On
            the hosted side they have moved since 2839: `HostedTimekeeper`
            (TS-126 to TS-130) and `HostedClockedSuspendPlatform`
            (`tarwin-power/hosted-clocks/Sources/TarwinPowerHostedClocks/ClockedSuspendPlatform.swift:103`,
            §26) tell a clock how long the machine slept; the hosted kernel
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:101`)
            still starts its own clock at a fixed 1 GHz and uses neither.
            Open question 20 (no call carries the `Clock` operations) is
            unchanged.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "21408-21420")

        DocMarkdown(#"""
        **§17.1 ("Every process maps the kernel time page")**: unchanged.
            `PublishedClocks` is constructed by the hosted timekeeper and by
            `tessera/build/tarwin/Sources/TarwinW1Bootstrap/ClockPage.swift:49`,
            which still calls an initializer that no longer exists;
            `TimePageWriter` by the hosted kernel (`Kernel.swift:103`), which
            maps the page into no process. The linked kernel writes no time
            page.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "21421-21427")

        DocMarkdown(#"""
        `ThreadCpu`, `ProcessCpu`: unchanged. `TimeCallClock` has the hosted
            kernel as its one conformer
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Calls.swift:26`)
            and `TimeDetailsSource` none.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "21428-21431")

        DocMarkdown(#"""
        **§17.2 rule 3 ("Deadline timers are programmed on the per-CPU
            architectural timer (generic timer, TSC-deadline, Sstc `stimecmp`);
            there is no periodic tick on idle CPUs or on CPUs running a single
            thread"), now in the linked kernel for the scheduler's own
            deadline.** The comparator is the EL2 physical timer on aarch64
            (`archSetTimer`, `ArchAarch64.swift:323`), the local APIC's
            TSC-deadline register on x64 (`ArchX64.swift:292`, after a check of
            x2APIC, the invariant counter and the deadline timer, `:268`) and
            `stimecmp` on rv64 (`ArchRv64.swift:163`), programmed in counter
            units from `BootCPU.Dispatch.programDeadline`
            (`tessera/build/tarwin/Sources/TarwinBootstrap/BootCPU.swift:49`)
            and stopped when the interrupt is taken; there is no periodic tick
            (IM-028). **Gaps:**
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "21432-21444")

        DocMarkdown(#"""
        Only the slice end is ever programmed: `reschedule` passes
              `timers: .none` ("No timer object exists yet",
              `Scheduler.swift:173`, `:176`). `programDeadline` has the case
              that folds a timer deadline in (`.atBoot`), and nothing supplies
              one: `KernelTimerSpace` is still constructed by no source outside
              tests, `TimerCallMachine` has no conformer, and `TarwinIPCKernel`
              is not among the image's modules. So no timer object fires on a
              target, as at 4400.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "21445-21452")

        DocMarkdown(#"""
        The rv64 composition enables the comparator with no check of its
              own that the hart has Sstc (`archStartTimer`, `ArchRv64.swift:155`,
              returns true unconditionally), and `ArchRv64.swift` reads no
              extension list; the refusal IM-028 states for "a processor
              without the named timer" is visible in the x64 path (CPUID) and
              the aarch64 path (the interrupt controller must be found). Whether
              the rv64 entry assembly refuses a hart without Sstc was not
              traced here.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "21453-21460")

        DocMarkdown(#"""
        §17.2 rule 1 (class slack): unchanged. `timerTolerance(forSchedulingClass:)`
            (`tarwin-sched/Sources/TarwinSched/TimerPolicy.swift:9`) still has
            no caller; open question 19 stands.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "21461-21463")

        DocMarkdown(#"""
        §17.2 rule 2 (wake sources): the fold exists in three places
            outside tests now (`SystemSleepTimers` in
            `tarwin-power/Sources/TarwinPower/SuspendCycleSuite.swift:37`, the
            clocked suspend platform above, and the hosted timekeeper), all
            hosted; `systemSlept`, `nextWakeBoot` and `monotonicWakeSources` of
            the timer tables still have no reader outside `tarwin-ipc` and the
            tests. No native sleep path exists.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "21464-21470")

        DocMarkdown(#"""
        Status stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "21471-21471")

        DocMarkdown(#"""
        §17.1 at 5319 (TS-132; `AcpiReferenceTimerLookupTests`,
          `EventTimerBlockTests`, `PlatformCalibrationTests` and the boot
          calibration tests run here and passed, the kernel profile of
          `tarwin-time` holds on the three targets, and
          `tarwin-time/tests/X64ReferenceTimerProbe/run.sh` passed under
          QEMU 6.2 with KVM on q35, with and without the event timer). The
          second reference "where available" no longer needs a port to find
          it: `findAcpiReferenceTimers` reads the power-management timer and
          the event timer out of firmware's ACPI tables, and
          `calibrateCounter(report:acpiRootPointer:memory:policy:bus:)`
          (`tarwin-time/Sources/TarwinTime/PlatformReferenceTimers.swift`)
          calibrates against the event timer, else the power-management timer,
          from the boot information block's root pointer and a bus of port and
          register reads. The probe measures the time-stamp counter against
          both timers of a real machine model, finds the two measurements
          agree, and sees a frequency one percent off refused. Comparisons
          whose reads trap to a hypervisor are stretched (`maximumNS`).
          **Gap that remains:** composition only. `archCounterFrequency` of
          `tessera/build/tarwin-kernel` (`ArchX64.swift`) still does not call
          it; it needs a `FirmwareTableMemory` over the direct map, a
          `PlatformTimerBus` over port reads and `mapDeviceRegisters`, and
          `x64CounterFrequencyReport` for the CPUID leaves. The probe's host
          stated no time-stamp counter frequency (no CPUID leaf 15H, no
          hypervisor timing leaf, no `tsc_freq_khz`), so the measurement was
          checked against the second timer and not against a host statement.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "21472-21496")

        DocMarkdown(#"""
        Folded at 8572 (EX-164 to EX-166, the change of 8462; read,
          `TimeKernelTests` and its benchmarks run here, 14 passed), §17.1
          ("`UTC` | Wall-clock time, set only by the time service through the
          `Clock` resource; leap seconds are smeared over 24 hours"; "The
          time service slews UTC at most 500 ppm and steps it only at boot or
          by explicit administrative action") with §9.4. **Two sentences
          above are superseded:** "`TimeDetailsSource` … by no source" and
          "no system call carries the time service's `Clock` operations".
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "21498-21505")

        DocMarkdown(#"""
        `KernelClockSpace`
            (`tarwin-syscall/providers/Sources/TarwinTimeKernel/KernelClockSpace.swift:57`)
            owns the one `PublishedClocks` and its time page under a lock of
            class 27. `KernelTimeContext` (`KernelTimeContext.swift:10`)
            conforms to `TimeCallClock`, `TimeDetailsSource` and
            `ClockControlContext`: `Time.read` of Monotonic, Boottime and
            Realtime reads the page as a process does, Realtime is refused
            while UTC is unset, and the two CPU clocks come from the task
            accounting (`TimeCallMachine`, `:18`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "21506-21514")

        DocMarkdown(#"""
        "set only by the time service through the `Clock` resource":
            `ClockCalls` (`TarwinKernelCalls/ClockCalls.swift:40`) proves the
            handle before anything else, with
            `KernelTaskContext.proveResource(_:kind:need:)`
            (`TarwinCallKernel/ResourceProof.swift:22`; EX-166): a handle that
            is not a Resource is `WrongType`, a Resource that is not the
            registered `Clock` is `AccessDenied`. Then `Clock.step`,
            `Clock.slew` and `Clock.leap` reach `PublishedClocks.update` with
            `.stepUTC`, `.slewUTC` and `.leap`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "21515-21523")

        DocMarkdown(#"""
        Read against the second sentence: the 500 ppm bound is the
            publisher's, as recorded above; "steps it only at boot or by
            explicit administrative action" is a rule for the service, and
            the kernel takes a step whenever the holder of `Clock` asks for
            one (EX-164 says so). No contradiction: the sentence's subject is
            the time service.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "21524-21529")

        DocMarkdown(#"""
        **Gaps that stand.** `KernelClockSpace` and `KernelTimeContext`
            are constructed by no source outside `TimeKernelTests.swift`;
            `check-kernel-profile.sh:120` compiles `TarwinTimeKernel` for the
            kernel profile, and `build-kernel.sh` does not link it. No time
            service exists and nothing registers a `Clock` resource in a
            booted kernel, so UTC is set on no machine. The boundary table
            below is the reading of 3717 and still lists `TimeCallClock` and
            `TimeDetailsSource` outside its first column; they now have a
            conformer in a package source. EX-164 to EX-166 are rows of
            `tarwin-syscall/decisions.md` only. It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "21530-21539")

        DocMarkdown(#"""
        Folded at 9247 (AH-068, the change of 9247; read), §17.1 ("calibrated
          at boot against the firmware-reported frequency and, where
          available, a second reference"). The hosted machine had the second
          reference only as a call with the finding and the reading already
          done (`readReferenceTimer`, AH-044). `HostedEventTimer`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/EventTimer.swift:88`)
          is a high precision event timer in the IA-PC HPET register layout
          on the machine counter with the oscillator's own error; a 64-bit
          count read as two halves can tear, and the main counter may be left
          halted by firmware. `acpiTables` given a `HostedACPIEventTimer`
          (`EventTimer.swift:244`; `FirmwareACPI.swift:275`) writes the HPET
          table, and `HostedPlatformTimerBus` (`EventTimer.swift:275`) has the
          members of `tarwin-time`'s `PlatformTimerBus`
          (`tarwin-time/Sources/TarwinTime/PlatformReferenceTimers.swift:249`)
          and `FirmwareTableMemory` (`:8`), so the calibration that finds the
          timer in the tables and reads it through registers can be run
          against it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "21540-21556")

        DocMarkdown(#"""
        Not in the specification, chosen by AH-068: the comparators raise
            nothing (the machine's deadlines stay the per-CPU comparators),
            the main counter is written only while halted, and the device
            tree states no event timer. None contradicts §17.1, which asks
            for a reference to calibrate against and for no second source of
            deadlines.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "21557-21562")

        DocMarkdown(#"""
        **Gap that stands.** `tarwin-arch-hosted` does not depend on
            `tarwin-time` (its `Package.swift` names no such package), so
            `HostedPlatformTimerBus` matches the two protocols member for
            member without conforming to them, and its tests restate
            `tarwin-time`'s finding and reading (`EventTimerTests.swift:7`,
            `:43`) instead of calling them. No source outside
            `tarwin-arch-hosted` names `HostedEventTimer` or
            `HostedPlatformTimerBus`: no hosted kernel calibrates against it,
            and the linked kernel still reads no second reference (the entry
            above on its calibration). Host evidence only
            (`EventTimerTests.swift`, 9 tests). The status stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "21563-21573")

        DocMarkdown(#"""
        Folded at 9418 (LT-041 and AC-044, the changes of 9268 and 9295;
          read), §17.1 ("`UTC` | Wall-clock time, set only by the time service
          through the `Clock` resource; leap seconds are smeared over 24
          hours"; "The time service slews UTC at most 500 ppm and steps it
          only at boot or by explicit administrative action") with §9.4 and
          §10.1.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "21574-21579")

        DocMarkdown(#"""
        LibTessera has the three calls as typed methods (`clockStep`,
            `clockSlew`, `clockLeap`,
            `libtessera/Sources/LibTesseraNative/ClockService.swift`), the
            only way a time service could make them, since §10.1 ends a
            process whose call instruction is outside LibTessera.
            `ClockKernelTests` (8 tests) runs them through `dispatchCall` into
            `ClockCalls` over `KernelTimeContext` and `KernelClockSpace`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "21580-21586")

        DocMarkdown(#"""
        The conformance guest's System calls suite composes `TimeCalls`,
            `TimeDetailsCalls` and `ClockCalls` over the same context and
            space and runs `Time.read`, `Time.resolution`,
            `Time.realtimeDetails`, `Clock.step`, `Clock.slew` and `Clock.leap`
            on the target (`conformance/guest/Sources/GuestCases/Syscalls.swift:2627`
            and after; `syscall-boundary.tsv`). This supersedes, for the guest
            image, "No system call reaches them" in the gap above: the calls
            reach `stepUTC`, `slewUTC` and `scheduleLeap` there.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "21587-21594")

        DocMarkdown(#"""
        Not in the specification, chosen by AC-044: a scenario's process
            receives the `Clock` or `Power` resource handle by direct
            installation in its handle table, "because no call creates a
            resource handle"; suspend and resume are the clock space's own
            updates, "since the power path's calls are not composed". Both
            are stand-ins the row names as such.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "21595-21600")

        DocMarkdown(#"""
        **Gaps that stand.** No time service exists: no source outside
            tests and the conformance guest calls `clockStep`, `clockSlew` or
            `clockLeap`, so UTC is still set on no kernel that boots a system.
            The linked kernel (`tessera/build/tarwin-kernel`) composes none of
            the three providers. Nothing tells the clock space of a sleep
            except a test. The 500 ppm bound and "only at boot or by explicit
            administrative action" are therefore checked at the provider and
            by no caller. The guest image was not built or run here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "21601-21608")

        DocMarkdown(#"""
        Folded at 12129 (LT-049, the change of 12055; read and filtered test run here,
          `thePageAndTheKernelAgreeWhileTheTimeServiceMovesTheClock` passed), §17.1's
          last sentence. `Time.read(clock:page:)` now never falls back to the
          kernel for `Monotonic`, `Boottime` or `Realtime`: it reads the time
          page and throws `BadState` locally when the page cannot answer, while
          the two CPU clocks still enter the kernel
          (`libtessera/Sources/LibTesseraNative/Time.swift:83` to `:97`).
          **Gaps:** the page's publisher and the time-service composition gaps
          of this section stand; this is the client half of the rule, not a
          kernel that maps or maintains the page in every process.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "71")
            .docAttribute("audit-node-source-lines", "21610-21619")

        DocMarkdown(#"""
        Re-read at 12750, narrowly, §17.2 rule 1's slack path after 12279
          and 12401. `TimerCalls` now reads `context.callerSchedulingClass`,
          derives the class cap through `timerTolerance(forSchedulingClass:)`,
          and clamps a caller-stated slack with `min` before arming the table
          (`tarwin-ipc/Sources/TarwinIPCObservers/TimerCalls.swift:128` to
          `:146`); `KernelTimerContext` forwards the machine's answer
          (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelTimerContext.swift:127`).
          The conformance guest does construct a one-shard `KernelTimerSpace`
          (`conformance/guest/Sources/GuestCases/Syscalls.swift:326` to `:334`)
          and fires it from its harness timer operation (`:1199` to `:1203`).
          **Gaps:** the machine hook has a protocol-extension default of nil
          (`KernelTimerContext.swift:33` to `:36`), and the guest machine does
          not override it — a search of `Syscalls.swift` finds no
          `callerSchedulingClass` member — so the on-target timer calls still
          apply no class cap there; outside tests, no conformer supplying a real
          thread class was found. The guest's `timerDeadlineChanged` only counts
          the programming request (`Syscalls.swift:738`) and no architectural
          timer is programmed from it. No linked kernel composes
          `KernelTimerSpace` or `TimerCallMachine`. Open question 19 stands:
          the implementation treats slack zero as an explicit precise request
          and caps it only downward, while the specification's "or the thread's
          QoS implies" does not say whether zero means "use the class default"
          or "precise". The status stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "72")
            .docAttribute("audit-node-source-lines", "21621-21643")
    }
}
