import DocKit

/// Specification audit for §15, Synchronization. Status: Mechanism.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 19613–20019.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§15 Synchronization — Mechanism", path: "tarwin/spec-audit/foundation/15-synchronization")
enum SpecAudit15Synchronization {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Mechanism")
            .docAttribute("audit-status", "mechanism")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 19613–20019. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "19613-20019")
            .docAttribute("audit-source-sha256", "ed223207be2091f4f9346cc7e85956d34f51df53a440e605b69a9230768687b3")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15976, 15997, 16156 and 16159; read, not
          run), §15. Successor unpark tokens are preserved rather than collapsing a
          handoff into the wrong waiter generation, and blocking IPC evidence now
          proves the park occurs outside memory serialization. TarwinSyncAdvanced is
          checked under the kernel profile and KCore supplies the complete
          atomic-ordering forms needed to express exact publication/acquisition
          ordering. These are mechanism and compile checks; no target lockup or
          contention suite accepted the synchronization subsystem. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "19615-19622")

        DocMarkdown(#"""
        Folded at 15783 (the changes of 15720 and 15777, SY-034; read, not
          run), §15.1. Edge-queue wake completion is now two edges in code:
          publisher removal from the FIFO, then owner-side `consumeWake`. A
          woken fixed slot is not free storage between those edges; only
          consumption publishes it for re-arming, repeated consumption answers
          `.alreadyConsumed`, and a late timeout or cancellation may observe
          `.alreadyWoken` only until consumption. `ThreadParker.consumeWake`
          composes the same edge with the exactly-once unpark-token consume
          (`tarwin-sync/advanced/Sources/TarwinSyncAdvanced/EdgeWaitQueue.swift`,
          `ThreadParker.swift`). Host tests only; the standing gap that no
          linked-kernel sleeping lock or queue uses the advanced package is
          unchanged. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "19624-19635")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15774, SY-035; read, not run),
          §15.1. The bounded sequence lock's writer publication now uses a
          sequentially consistent odd-sequence store and a release even-sequence
          store, and reader retry backoff is architecture-neutral exponential
          invocation shaping with a caller cap, no jitter inside the primitive
          and no pause after the final permitted loss
          (`tarwin-sync/advanced/Sources/TarwinSyncAdvanced/BoundedSeqLock.swift`).
          Host tests only; no linked-kernel caller. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "19637-19644")

        DocMarkdown(#"""
        Folded at 15710 (the change of 15622; read, not run). kcore gains
          `FixedSummaryBitset`, the scalable bitmap-selection representation —
          caller-pinned leaf words plus caller-pinned summary levels, so a
          first-set or population query costs the height of the tree rather
          than the width of the bitset (`kcore/Sources/KCore/Bits.swift:109`,
          the KC-031 decision — its decisions.md row is among those lost on
          main, this round's header). Host tests only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "19647-19653")

        DocMarkdown(#"""
        Folded at 15580 (the change of 15559; read, not run), §15.1. The
          advanced package's lock-order depth tracking now audits live depth
          (`tarwin-sync/advanced/Sources/TarwinSyncAdvanced/LockOrderDepth.swift`).
          The standing gap — no kernel image records an order, nothing outside
          tests installs the validator — is unchanged. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "19655-19659")

        DocMarkdown(#"""
        Folded at 15526 (the changes of 15439, 15475 and 15520; read, not
          run), §15.1 and §15.2. The new `tarwin-sync/advanced` package holds
          the bounded-reader seqlock — a retry-bounded read that falls back to
          one short locked copy rather than starving
          (`tarwin-sync/advanced/Sources/TarwinSyncAdvanced/BoundedSeqLock.swift`) —
          edge-triggered wait queues, lock-order depth tracking, pinned storage
          and exact requeue semantics. 15520 admits timed waits with
          monotonic-clock deadlines into the edge wait queue: `UInt64.max` is
          the infinite deadline and a deadline already reached at insertion
          takes the timeout path
          (`tarwin-sync/advanced/Sources/TarwinSyncAdvanced/EdgeWaitQueue.swift:253`).
          kcore separately exposes standalone system-scope acquire, release,
          acquire-release and sequentially consistent fences
          (`kcore/Sources/KCore/MemoryOrdering.swift`), the publication edges a
          multiword lock-free state machine needs where no single atomic RMW
          orders it. Host-tested primitives; no linked-kernel caller, and the
          standing sleeping-lock backend gap below is unchanged. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "19661-19678")

        DocMarkdown(#"""
        Folded at 15432 (the change of 15340; read, not run), §15.1. kcore
          now exposes relaxed/acquire/seq-cst loads and stores plus release,
          acq_rel and seq-cst exchange/compare-exchange forms for both word
          widths (`kcore/Sources/KCore/Atomics.swift:24` to `:95`, `:172` to
          `:240`). This fills ordering parity in the primitive vocabulary but
          adds no synchronization composition or linked-kernel caller. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "19680-19686")

        DocMarkdown(#"""
        Folded at 15225 (the change of 15199; read, not run), §15.2 evidence.
          The `sync-wait-address` target drives hostile widths, alignments,
          physical words, owners, deadlines, stale tickets, object-wait collisions
          and requeue shapes through the production `AddressQueue` interface and
          compares results and event order against an independent FIFO model
          (`conformance/fuzz/Sources/SyncFuzz/SyncWaitFuzz.swift:4` to `:32`,
          `:278` to `:318`, operation decoding from `:332`). It strengthens
          negative coverage of the existing wait-on-address mechanism but changes
          no kernel composition; the §15 sleeping locks and queues still have no
          linked-kernel caller. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "19688-19697")

        DocMarkdown(#"""
        Folded at 14948 (the change of 14923, KC-029; read, not run): kcore's
          `KernelMutex` wake chain is exact under contention — bit 31 of the
          ownership word represents wake demand, with a fixed-storage count of
          threads between committing to the backend queue and returning from it;
          an acquisition that sees the bit clears it only when the count is zero,
          and unlock leaves the bit in the free word and wakes one waiter. This
          supersedes the wake-chain half of KC-014 and is the sleeping-lock
          mechanism of §15.1 at its hardest case; the standing gap that no kernel
          composition names the lock table's sleeping locks is unchanged. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "19699-19708")

        DocMarkdown(#"""
        §15.1: `kcore/Sources/KCore/{Locks,RwLock,SeqLock,SleepLocks,InterruptLocks}.swift`;
          lock-order cycles `LockOrder.swift:5`.
          `tarwin-sync` holds the primitives the object and call layers use:
          per-CPU epoch reader slots `tarwin-sync/Sources/TarwinSync/Epoch.swift:30`
          (SY-017), deferred reclamation `EpochReclaim.swift`, and the epoch entry of
          §9.3.4's handle lookup `TarwinSyncObjects/HandleEpoch.swift:8`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "19711-19716")

        DocMarkdown(#"""
        §15.2: `tarwin-sync/Sources/TarwinSync/WaitAddress.swift:17`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "19717-19717")

        DocMarkdown(#"""
        Re-read at 2443, no new gap in the mechanism: adaptive spinning and owner
          registration for inheritance `kcore/Sources/KCore/SleepLocks.swift:44`,
          `:55`; writer preference `RwLock.swift:33`; `WaitQueues.swift`; §15.2 the
          owner word (low 31 bits owner, bit 31 waiters) and validation after the
          shared physical page is pinned `tarwin-sync/Sources/TarwinSync/WaitAddress.swift:11`,
          `:19`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "19718-19723")

        DocMarkdown(#"""
        Re-read at 2501. **Gap, §15.1** ("Debug images build the kernel with
          lock-order validation, which records the order in which lock classes are
          taken and panics on a cycle"): two validators exist,
          `kcore/Sources/KCore/LockOrder.swift` (`KernelLockOrderContext`, a
          256-class order matrix) and `tarwin-sync/Sources/TarwinSync/LockOrder.swift:40`
          (`LockOrderValidator`), and no source outside those two files names
          either: no lock primitive in kcore or `tarwin-sync` calls a validator on
          acquisition, `build-kernel.sh` has no debug variant that would (it
          compiles `TarwinDebugImage`, the §28.3 debugger and dump, which names no
          lock order), and the
          `TARWIN-P0004` string (`tarwin-sync/Sources/TarwinSync/KernelLocks.swift:7`)
          and `PanicCause.lockOrderCycle`
          (`tarwin-panic/Sources/TarwinPanic/PanicCause.swift:184`) are raised by
          nothing. The recorded order therefore exists only in each validator's
          host tests.
          Narrowed at 2654 (SY-023 to SY-025, EX-145): under the compile condition
          `TARWIN_LOCK_ORDER` a classed `KernelSpinLock` of `tarwin-sync`
          validates before it waits and traps on a cycle
          (`tarwin-sync/Sources/TarwinSync/KernelLocks.swift:24`,
          `LockOrderDebug.swift:78` `install`), `tarwin-sync` classes its own
          state locks, and the call kernel classes seven
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/LockClasses.swift`,
          for example `CallContext.swift:19`, `TaskSpace.swift:84`).
          **Gap that stands:** the condition is set only by SwiftPM's debug
          configuration (`tarwin-sync/Package.swift:19`); `build-kernel.sh` does
          not pass `-D TARWIN_LOCK_ORDER` and no source outside tests calls
          `LockOrderDebug.install`, so no kernel image records an order;
          `KernelMutex` and `KernelRwLock` are not classed (SY-025), only their
          internal state locks; every lock of the other packages is class 0,
          which is not validated; and the kcore validator still has no caller.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "19724-19753")

        DocMarkdown(#"""
        **Gap, §15.1** (`Mutex`, `RwLock`, `WaitQueue`, `Completion` as
          sleeping primitives): `KernelMutex`, `KernelCompletion` and
          `KernelWaitQueue` are generic over `KernelSleepLockBackend`
          (`kcore/Sources/KCore/SleepLocks.swift:23`, `:49`;
          `WaitQueues.swift:22`, `:107`). The only conformer outside tests is the
          hosted machine's
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/SleepBackend.swift:248`);
          `tarwin-sched` supplies none, so in a linked kernel these locks cannot
          block and priority inheritance through them reaches no scheduler (see
          "Boundary protocols", row `kcore`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "19754-19763")

        DocMarkdown(#"""
        Re-read at 2904, caller by caller: each primitive of the §15.1 table
          was searched for by type name in every non-test source of
          `tessera-packages/tarwin` and of `tessera/build/tarwin-kernel`. The
          table exists twice, in kcore and in `tarwin-sync`, and the two families
          share no code.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "19765-19769")

        DocMarkdown(#"""
        `SpinLock`: `tarwin-sync`'s `KernelSpinLock` is the lock the composed
            call layers use: `TarwinCallKernel` (seven, each with a lock class,
            for example `CallContext.swift:19`, `ObjectSpace.swift:76`,
            `TaskSpace.swift:93`, `ThreadSpace.swift:51`), `TarwinIPCKernel`
            (`KernelChannelSpace.swift:13`, `:85`; `KernelPortSpace.swift:14`,
            `:82`; `KernelServiceSpace.swift:110`), `TarwinDeviceKernel`
            (`KernelDeviceSpace.swift:106`, `:107`) and `TarwinGPUKernel`
            (`KernelFenceSpace.swift:106`); the eight outside the call kernel
            have no class, so lock-order validation does not see them. kcore's
            `RawSpinLock` has one kernel user
            (`tarwin-security/security-kernel/Sources/TarwinSecurityKernel/ProtectedMemoryPort.swift:40`)
            and `TicketSpinLock` none. Three packages spin on an atomic of their
            own instead: `tarwin-gpu/Sources/TarwinGPU/FenceCalls.swift:75`
            (`FenceLock`), `tarwin-probe/Sources/TarwinProbe/Helpers.swift:73`
            (`ProbeMapLock`, which also tells a holder on its own CPU apart) and
            `tarwin-object/Sources/TarwinObject/ObjectHeader.swift:149` (the name
            lock; `tarwin-object` is below `tarwin-sync`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "19770-19786")

        DocMarkdown(#"""
        **Gap, §15.1** ("variants that also mask interrupts"): both families
            have the variant and neither is used. `KernelSpinLock.lockInterrupts`
            (`tarwin-sync/Sources/TarwinSync/KernelLocks.swift:74`) is called by
            its own test only. kcore's `InterruptMaskingSpinLock` and
            `InterruptMaskingTicketSpinLock` (`InterruptLocks.swift:31`, `:81`)
            are constructed by tests and by the architecture probes
            (`tarwin-arch-aarch64/tests/PreemptionProbe/Probe.swift:279`,
            `tarwin-arch-x64/tests/PreemptionProbe/Probe.swift:308`,
            `tarwin-arch-rv64/tests/IPIProbe/Probe.swift:233`), where they run on
            QEMU over the ports' masks (`ArmGICOrdinaryInterruptMask`,
            `X64InterruptFlagMask`, `Rv64InterruptEnableMask`). No kernel source
            takes a lock with interrupts masked; the call layers reach the same
            end through their machine's `critical` (`CallMachine.critical`,
            `tarwin-syscall/providers/Sources/TarwinCallKernel/CallMachine.swift`),
            which has no conformer outside tests and probes.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "19787-19801")

        DocMarkdown(#"""
        **Gap, §15.1** (`Mutex`, `RwLock`, `SeqLock`, `WaitQueue`,
            `Completion`): no source outside the defining package names
            `KernelMutex`, `KernelRwLock`, `KernelSeqLock`, `KernelWaitQueue` or
            `KernelCompletion` of either family. `tarwin-sync`'s mutex and
            reader-writer lock do not block by themselves: `lock` returns
            `.queued` with a ticket and the donation to apply
            (`Mutex.swift:43`, `:180`), and the caller is to sleep and to give
            the donation to the scheduler; with no caller, adaptive spinning,
            writer preference and priority inheritance through kernel locks are
            exercised by each family's own tests and nowhere else. This is wider
            than the backend gap above: there is neither a backend nor a use.
            The scheduler has the receiving side: `WaitPropagationChannel.mutex`
            (`tarwin-sched/Sources/TarwinSched/WaitPropagation.swift:3`), also
            reached only by tests and the conformance guest.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "19802-19815")

        DocMarkdown(#"""
        `Epoch`: in use. The call kernel, `TarwinIPCKernel`,
            `TarwinDeviceKernel` and `TarwinGPUKernel` read handles and objects
            inside `EpochDomain.withRead` with the calling CPU's slot (for
            example `CallContext.swift:176`, `KernelChannelSpace.swift:464`,
            `KernelDeviceSpace.swift:467`, `KernelFenceContext.swift:54`) and
            retire storage through one `EpochReclaimer`
            (`ObjectSpace.swift:63`, `:355`). "Writers free memory after every
            CPU has left the epochs that could see it" holds
            (`Epoch.swift:91` `finishGracePeriod`). Grace periods are driven
            only on demand: `KernelObjectSpace.reclaim` runs when a pool is
            empty (`ObjectSpace.swift:365` `afterReaders`, at most four passes of
            eight) and the other spaces' `reclaim` at their own creation and
            close paths; the comment's "timer tick or an idle CPU"
            (`ObjectSpace.swift:376`) has no caller, so retired storage waits
            until the next creation that finds its pool empty. Not a gap of the
            section, which sets no time. kcore's `KernelEpochDomain`
            (`kcore/Sources/KCore/Epoch.swift`) has no user.
            `HandleReadView.pin(_:kind:need:in:slot:)`
            (`TarwinSyncObjects/HandleEpoch.swift:9`) has no caller either; the
            spaces enter the domain themselves.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "19816-19835")

        DocMarkdown(#"""
        `tarwin-sync` also carries a `TranslationShootdown`
            (`tarwin-sync/Sources/TarwinSync/TranslationShootdown.swift`) that
            nothing imports; `tarwin-mm` has its own type of the same name
            (`tarwin-mm/Sources/TarwinMM/TranslationShootdown.swift`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "19836-19839")

        DocMarkdown(#"""
        Lock-order validation: unchanged since 2654. `TARWIN_LOCK_ORDER` is
            defined by `tarwin-sync/Package.swift:19` for SwiftPM's debug
            configuration and by `tarwin-sync/check-embedded.sh:45`;
            `build-kernel.sh` does not pass it and `LockOrderDebug.install` is
            called by two test files only.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "19840-19844")

        DocMarkdown(#"""
        §15.2 ("queue waiters on a hash of the physical page and offset"):
            `WaitAddress` is a frame and an offset, and its hash mixes both
            (`WaitAddress.swift:1`, `:35`); the table is `AddressQueue`, one
            lock per bucket, two buckets nested only by `requeue` in index order
            (`AddressQueue.swift:121`, `:398`). The calls are
            `tarwin-syscall/providers/Sources/TarwinSyncCalls/WaitCalls.swift`:
            the page is pinned and named by its physical address before the
            queue is entered (`withReadable`, `:19`, `:136`), the word is loaded once
            under the bucket lock, and a wake takes only the address, so a
            64-bit waiter is woken through the same key.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "19845-19854")

        DocMarkdown(#"""
        §15.2 ("the waiter's scheduling context is propagated to the
            owner"): a 32-bit wait resolves the owner bits of the expected word
            to a live thread (`WaitCalls.swift:141`, `liveOwner32`) and the
            queue reports `.block(ticket, key:, owner:)`, `.move(...,
            oldOwner:, newOwner:)` and `.ready` to the context
            (`AddressQueue.swift:77`), which hands them to
            `CallMachine.schedule` ("mark it blocked ..., moved or ready, and
            apply priority donation"). The donation is
            `tarwin-syscall/wait-donation/Sources/TarwinWaitDonation/WaitDonation.swift`
            (EX-150): `WaitDonation.apply(_:thread:scheduler:)` turns each
            change into an edge of the scheduler's one `WaitPropagation` graph
            (`.block` begins it, `.ready` ends it, `.move` ends the edge to the
            owner of the word left and begins one to the owner the target
            names) and gives every thread whose inherited class changed, down
            the chain of owners that themselves wait, to
            `DonationScheduler.lend` (`SchedulerHeart.propagateQoS`). What is
            lent is the class: §12.5's scheduling context is more ("class,
            relative priority, deadline parameters, budget accounting"), the
            scheduler's graph carries classes only, and a deadline waiter lends
            the interactive class rather than its reservation.
            `WaitDonationTests` runs it over the real `AddressQueue` and a
            `SchedulerHeart` (wake, timeout, cancellation, requeue, chains
            across wait kinds, cycles, a reclassified waiter, an owner that is
            gone); `WaitDonationBenchmarks` holds a wait and wake, and a class
            change, flat beside 200,000 standing waits;
            `tarwin-syscall/tests/check-kernel-profile.sh` compiles the module
            for the three ISAs without allocation. **Gap:** nothing calls it.
            `CallMachine` has four conformers, all tests or probes, none of
            which holds a `WaitDonation`; the two that run on QEMU answer
            `liveOwner32` with zero
            (`tarwin-syscall/tests/UserTrapProbe/Kernel.swift:143`), so no wait
            on a target has ever had an owner. **Open:** the owner of a wait is
            fixed when it is queued. After the owner's `Sync.wake` wakes one
            waiter, the waiters left on the word keep lending to the thread
            that released it until they are woken, requeued or time out;
            §15.2 does not say who they lend to once the word names a new
            owner, and no code re-reads the word.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "19855-19891")

        DocMarkdown(#"""
        `Sync.requeue` (LibTessera section 7.4, call 105) is implemented in
            the same provider: a moved 32-bit waiter takes the owner the target
            word names, sampled once with both bucket locks held, and a 64-bit
            waiter takes none (`AddressQueue.swift:437` to `:447`). §15.2 named
            three calls and no rule for a moved waiter; TW-039 states the rule
            the code follows (see Corrections).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "19892-19897")

        DocMarkdown(#"""
        The entry the change of 3115 wrote above (§15.2, `TarwinWaitDonation`,
          EX-150) was read against its source at 3525 and stands as written,
          its gap included: `WaitDonation` is named by no source outside
          `tarwin-syscall/wait-donation` and its tests, the module is not in
          the kernel's module list (`tessera/build/tarwin-kernel/build-kernel.sh:96`),
          and no `CallMachine` holds one. What it lends is the class
          (`DonationScheduler.lend`, `WaitDonation.swift:12`), which the entry
          states against §12.5's "class, relative priority, deadline
          parameters, budget accounting". Its "Open" (who the waiters left on a
          word lend to once the word names a new owner) is a question about
          §15.2's text; it is listed as open question 24.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "19898-19908")

        DocMarkdown(#"""
        At 6174 the section was re-read clause by clause, caller by caller
          (last re-read at 2904). Read; `tarwin-sync`'s `LockOrder`,
          `KernelLockTests` and `SpinLockTests` run, 37 passed.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "19910-19912")

        DocMarkdown(#"""
        §15.1, table row "Spin lock ... interrupts disabled where the lock
            is taken from interrupt context": the statement above that kcore's
            interrupt-masking locks are constructed by tests and the
            architecture probes is widened.
            `InterruptMaskingTicketSpinLock` now runs on target in the
            conformance guest
            (`conformance/guest/Sources/GuestCases/PreemptionBound.swift:114`,
            `:367`), and `RawSpinLock` is used by
            `kcore/Sources/KCore/ContextIDGenerations.swift:75` and by the
            guest (`LimitEngine.swift:113`, `CRuntime.swift:87`).
            `tarwin-sync`'s own `KernelSpinLock.lockInterrupts`
            (`KernelLocks.swift:74`) still has no caller outside its tests.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "19913-19924")

        DocMarkdown(#"""
        §15.1, rows "Mutex", "Reader-writer lock", "Sequence lock", "Wait
            queue / completion": unchanged. `KernelMutex` (`Mutex.swift:66`),
            `KernelRwLock` (`RwLock.swift:115`), `KernelSeqLock`
            (`SeqLock.swift:6`), `KernelWaitQueue` (`WaitQueue.swift:36`) and
            `KernelCompletion` (`:200`) are named by no source outside
            `tarwin-sync`, its tests and the hosted kernel's
            `KernelSupportTests`. No kernel thread blocks on any of them.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "19925-19931")

        DocMarkdown(#"""
        §15.1, row "Epoch reclamation": unchanged; kcore's
            `KernelEpochDomain` has no user.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "19932-19933")

        DocMarkdown(#"""
        §15.1 "Debug images build the kernel with lock-order validation":
            unchanged gap. `tarwin-sync/Package.swift:19` defines
            `TARWIN_LOCK_ORDER` for a debug build of the package;
            `build-kernel.sh` defines only `TARWIN_KERNEL_FAULT_PROBE` (`:88`)
            and `TARWIN_KERNEL_PREEMPT_PROBE` (`:95`), so no kernel image is
            built with validation. `LockOrderDebug.install` and
            `KernelLockOrderContext` have no caller outside tests.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "19934-19940")

        DocMarkdown(#"""
        §15.2, wait on address: the conformance guest builds an
            `AddressQueue` (`Syscalls.swift:107` to `:115`) and a
            `WaitPropagation` (`Scheduling.swift:526` to `:543`). The provider
            asks the context for the owner (`liveOwner32`,
            `tarwin-syscall/providers/Sources/TarwinSyncCalls/WaitCalls.swift:32`,
            used at `:141`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "19941-19946")

        DocMarkdown(#"""
        §15.2, the hosted kernel
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Calls.swift`,
            read, not built this round): `withReadable` (`:212`) keys a wait by
            the virtual address's page for a process span, or by the object's
            slot and page for object-backed memory, where §15.2 keys the queue
            by the physical page; the file's own comment calls the aliasing of
            shared slices under their own object identity a harness
            approximation. Two mappings of one page in two processes therefore
            do not meet on one queue there. `owner(of:ifEqualTo:)` answers 0
            (`:246`), so the hosted kernel lends no priority to a lock owner
            ("a waiter ... lends its scheduling parameters to the owner"), and
            it has no `liveOwner32`, the requirement `WaitQueueContext` now
            has, which agrees with section 10's entry that this composition no
            longer compiles.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "19947-19960")

        DocMarkdown(#"""
        §15.2, donation: the statement above that `WaitDonation` is named
            by no source outside `tarwin-syscall/wait-donation` and its tests
            is corrected: `tarwin-gpu/gpu-donation`
            (`Sources/TarwinGPUDonation/FenceDonation.swift:283`, `:311`,
            `:513`; GP-053, section 22's entry) lends through it for GPU
            fences. It is still in no kernel module list
            (`build-kernel.sh:111` onward) and no `CallMachine` holds one, so
            a thread blocked in `Thread.wait` on a priority-inheritance word
            in the linked kernel lends nothing.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "19961-19969")

        DocMarkdown(#"""
        At 12358 the section was re-read clause by clause, caller by caller
          (last re-read at 6174). Read; no test was run this round.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "19970-19971")

        DocMarkdown(#"""
        The kernel image's build script now lives at
            `tessera-packages/tessera/build/tarwin-kernel/build-kernel.sh`
            (the citations at and before 6174 name the path it had then,
            `tessera/build/tarwin-kernel`); its module list compiles
            `TarwinSync`, `TarwinSyncObjects` and the `TarwinSyncCalls`
            providers (`:154` to `:156`). The composition itself, the
            fourteen files of `Sources/TarwinKernel` searched whole, imports
            neither
            `TarwinSync` nor the sync call providers, references no primitive
            of the section's table and dispatches no system call, so on a
            target nothing enters a lock, an epoch, a wait queue or a wait on
            an address through the linked kernel's own paths; every clause
            below is package, host-harness or guest evidence as before.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "19972-19984")

        DocMarkdown(#"""
        §15.2, the native call context: `KernelCallContext` now conforms
            to `WaitCallContext`
            (`tarwin-syscall/providers/Sources/TarwinCallKernel/CallContext.swift:337`),
            its `withReadable` enforcing the machine's user range and holding
            the pin through the body and its `liveOwner32` resolving the owner
            bits to a live thread (`:354`). The hosted kernel's dispatch
            reaches the split wait and object-wait calls
            (`tessera-packages/tessera/build/tarwin-hosted/Sources/TarwindKernel/Calls.swift:646`,
            `:647`), but its context still keys a wait by the virtual page
            (`:215`, `frame: address / 4096`), which the file's own comment
            calls a harness approximation of §15.2's physical-page keying
            (`:220`), and its owner lookup still answers zero
            (`owner(of:ifEqualTo:)`, `:246`), so no hosted wait donates.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "19985-19997")

        DocMarkdown(#"""
        §15.1, row "Mutex": narrowed. kcore's `KernelMutex` now has
            package callers outside the lock families:
            `tarwin-mm/memory-kernel`'s memory space
            (`KernelMemorySpace.swift:123`, `:189`) and pressure ledger
            (`KernelMemoryPressure.swift:150`, `:182`). Two gaps stand. The
            backend gap of 2443: the hosted machine's `KernelSleepLockBackend`
            is still the only conformer outside tests, so where these locks
            are exercised the blocking is the hosted harness's. And the
            composition gap: no non-test source of the tree imports
            `TarwinMemoryKernel` and the module is in no kernel image's module
            list, so no kernel thread blocks on a sleeping lock of either
            family in any composition. `KernelRwLock`, `KernelSeqLock`,
            `KernelWaitQueue` and `KernelCompletion` of both families are
            still named by no source outside the defining packages and their
            tests (searched again at 12358).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "19998-20012")

        DocMarkdown(#"""
        §15.1, the interrupt-masking variants, the debug lock-order
            validation and the epoch rows: unchanged from 6174, each searched
            again. `KernelSpinLock.lockInterrupts` (`KernelLocks.swift:74`)
            has no caller outside its tests; `build-kernel.sh` passes no
            `-D TARWIN_LOCK_ORDER` and `LockOrderDebug.install` is called by
            test files only; kcore's `KernelEpochDomain` has no user; grace
            periods are still driven only on demand.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "20013-20019")
    }
}
