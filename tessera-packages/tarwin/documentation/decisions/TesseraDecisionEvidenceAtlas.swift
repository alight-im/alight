import DocKit

/// Conversion-authored implementation and test cross-references for the nine
/// cross-cutting Tessera implementation decisions.
///
/// This atlas is not ledger text and does not replace the verbatim row pages.
/// It records where the decision is visible in implementation and which
/// behavioral tests currently exercise that behavior, so the absence of a
/// separate evidence column in `docs/decisions.md` is not mistaken for absent
/// implementation evidence.
@DocPage(title: "Tessera decision implementation evidence atlas", path: "tarwin/decisions/tessera-evidence")
enum TesseraDecisionEvidenceAtlas {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Scope and fidelity boundary").docHeading(1).tocID("scope-and-fidelity-boundary")

        DocText(#"""
        The cross-cutting source `docs/decisions.md` has three headed columns: Id, Decision and Reason. Its nine rows carry no additional unheaded evidence or test-reference columns, and none of their decision or reason cells names a test function. Every evidence and specification reference the source does carry is therefore preserved inline in the verbatim Decision or Reason section that carries it. This page is conversion-authored orientation added after that preservation; it neither restates nor compresses the source decisions and must not be treated as a substitute for the nine linked row pages.
        """#)

        DocText(#"""
        Repository references below were audited at main sequence 24158. Implementation references name the production file and contract point. Test references name the behavioral test function when one exists. A coverage-boundary note means no dedicated test with that exact negative or integration shape was found in the named suite at that sequence; it is not a claim that the behavior is unimplemented or that indirect coverage is absent.
        """#)

        DocText("TJ-001 evidence").docHeading(1).tocID("tj-001-evidence")

        DocLink(title: "TJ-001 full decision page", destination: "doc:tarwin/decisions/tj/tj-001-trfs-journal-rejects-a-volume-geometry-smaller-than-18dceb6d").docListItem()

        DocMarkdown(#"""
        Implementation evidence:

        - `tessera-packages/tarwin/trfs/journal/Sources/TRFSJournal/Committer.swift` makes `media.sectors >= 4` an initializer precondition together with exactly one 4096-byte scratch sector and the initial high-water mark of sector 2.
        - `tessera-packages/tarwin/trfs/journal/Sources/TRFSJournal/Anchor.swift` applies the same lower bound while decoding and recovering anchors, so a hand-written anchor cannot smuggle a smaller geometry through recovery after the committer constructor has accepted media.
        - `tessera-packages/tarwin/trfs/journal/Sources/TRFSJournal/CommittedSectors.swift` repeats the bound in the allocator value itself, keeping the invariant local to the type that interprets anchor-sector and high-water geometry.

        Behavioral test evidence:

        - `TRFSJournalReservationBoundaryTests.testCapacityExhaustionIsAnErrorNeverACommittedSectorOverwrite` uses a four-sector volume, the minimum accepted geometry, and exhausts exactly its two allocatable sectors.
        - `TRFSJournalMalformedAnchorTests.testChecksumValidAnchorShapeBoundariesFailClosed` proves checksum-valid anchor-shape violations fail closed, although its fixture uses an eight-sector volume rather than the minimum-volume rejection itself.

        Coverage boundary at the audited sequence: no dedicated journal test was found that constructs one-, two- or three-sector media and asserts that both the committer and allocator initializers return nil.
        """#)

        DocText("TJ-002 evidence").docHeading(1).tocID("tj-002-evidence")

        DocLink(title: "TJ-002 full decision page", destination: "doc:tarwin/decisions/tj/tj-002-a-trfs-journal-mount-incarnation-token-is-a-f975609c").docListItem()

        DocMarkdown(#"""
        Implementation evidence:

        - `tessera-packages/tarwin/trfs/journal/Sources/TRFSJournal/Committer.swift` receives `mount` as a caller-supplied `UInt64` initializer input and stores it without generating randomness or consulting a machine-global registry.
        - `tessera-packages/tarwin/trfs/journal/Sources/TRFSJournal/CommittedSectors.swift` stores the mount token in `TRFSJournalExtentLease` and compares exact token equality in `admitsReservedAccess` and `admitsReservedWrite` together with committed extent bounds.

        Behavioral test evidence:

        - `TRFSJournalCommittedSectorTests.testReservedExtentRewriteRequiresCommittedBoundsAndSameMount` proves the same lease is refused after remount state uses a different mount token.
        - `TRFSJournalReservationBoundaryTests.testReservedExtentPublicationIsAtomicAndMountBound` proves a committed reservation is not writable by a remount even when its high-water mark is visible.
        - `TRFSJournalReservationBoundaryTests.testCommittedExtentIsMutableForItsOwnMountAndLaterAllocationStaysAfterIt` proves the owning mount can write inside exact committed bounds while later allocation remains outside the reservation.
        - `TRFSJournalReservationBoundaryTests.testReservedSectorIOIsMountBoundAndSurvivesWriterFencing` proves exact-token input/output admission and refusal after remount.

        Coverage boundary at the audited sequence: token uniqueness across mount incarnations is intentionally a caller contract, so the journal tests prove exact comparison and remount refusal rather than generation of unique tokens inside the allocation-free journal codec.
        """#)

        DocText("TJ-003 evidence").docHeading(1).tocID("tj-003-evidence")

        DocLink(title: "TJ-003 full decision page", destination: "doc:tarwin/decisions/tj/tj-003-a-failed-appended-sector-write-abandons-the-whole-817df6d0").docListItem()

        DocMarkdown(#"""
        Implementation evidence:

        - `TRFSJournalCommitter.appendSector` in `tessera-packages/tarwin/trfs/journal/Sources/TRFSJournal/Committer.swift` abandons the complete open transaction after a failed or uncertain appended-sector write, records media failure and returns before publication.
        - The same file's publication path fences after flush or durable-anchor uncertainty because a new anchor may exist, preserving the decision's distinction between pre-publication append failure and publication failure.
        - `TRFSJournalCommittedSectors.abandonTransaction` in `tessera-packages/tarwin/trfs/journal/Sources/TRFSJournal/CommittedSectors.swift` rewinds the in-memory tail to the committed high-water mark without fencing the writer.

        Behavioral test evidence:

        - `TRFSJournalCommitterTests.testFailedAppendAbandonsTheWholeTransactionBeforeReuse` injects a false write answer, proves the transaction becomes inactive, proves a fresh transaction reuses the unreachable tail and proves the replacement bytes are what publication commits.
        - `TRFSJournalCommitterTests.testAbandonedTransactionReusesOnlyUncommittedTail` covers deliberate abandonment and reuse of only the unpublished tail.
        - `TRFSJournalCommittedSectorTests.testAbandonedTransactionRewindsBecauseItsSectorsAreUnreachable` tests the allocator-side rewind directly.
        - `TRFSJournalWritebackAndRewriteTests.testUncertainRewriteAbandonsTheWholeTransactionBeforeTailReuse` covers the same pre-publication uncertainty shape for transaction rewrite admission.
        """#)

        DocText("TJ-004 evidence").docHeading(1).tocID("tj-004-evidence")

        DocLink(title: "TJ-004 full decision page", destination: "doc:tarwin/decisions/tj/tj-004-swiftq-executes-jobs-by-fork-exec-of-the-3c457f56").docListItem()

        DocMarkdown(#"""
        Implementation evidence:

        - `tools/swiftq/Sources/swiftq/main.swift` serializes the executable, exact argument vector, caller working directory and caller environment into `RunRequest`; the optional `--argv0` override changes only argv zero rather than re-parsing the command.
        - `tools/swiftq/Sources/swiftqd/main.swift` forks a child, changes to the submitted working directory, builds the exact argv array, resolves `PATH` entries itself and calls `execve` directly. No shell string is constructed at any point.
        - The same execution path writes an exec failure to the job's stderr and exits 127, preserving shell-like failure status without inheriting shell quoting semantics.

        Behavioral test evidence:

        - `ProtocolTests.testRunRequestRoundTripsThroughEncoding` round-trips executable, argument vector, working directory and environment byte-exactly, including spaces in an argument and in the working directory.
        - `ProtocolTests.testTruncatedPayloadIsRejectedRatherThanMisdecoded` proves malformed wire input cannot be reinterpreted as a different command shape.
        - `SchedulingTests.testRunRequestIdentityCanonicalizesEnvironmentOrderingOnly` proves environment ordering canonicalization does not alter environment content in job identity.

        Coverage boundary at the audited sequence: `tools/swiftq/Tests` contains protocol and scheduling unit tests but no daemon integration test that forks and execs a fixture executable while asserting argv, environment and working-directory fidelity end to end.
        """#)

        DocText("TJ-005 evidence").docHeading(1).tocID("tj-005-evidence")

        DocLink(title: "TJ-005 full decision page", destination: "doc:tarwin/decisions/tj/tj-005-swiftqd-is-a-single-threaded-poll-event-loop-48b7e136").docListItem()

        DocMarkdown(#"""
        Implementation evidence:

        - `tools/swiftq/Sources/swiftqd/main.swift` documents and implements one daemon event loop around `poll`; client sockets and job output pipes are rebuilt into one poll vector each iteration.
        - The same file keeps queue state in daemon memory and counts running admissions as jobs, not as every process in a job's descendant tree.
        - Its child-start path removes any incoming `SWIFTQ_HELD` assignment, appends exactly `SWIFTQ_HELD=1` to the job environment and starts the child with `setsid`.
        - `tools/swiftq/README.md` documents the passthrough contract for toolchain shims and the reason nested `swiftc` or `swift-frontend` invocations must not consume independent slots.

        Behavioral test evidence:

        - `SchedulingTests.testFairSchedulerRoundRobinsWorkspacesInsteadOfFollowingGlobalFIFO` covers admission of queued job identities rather than process descendants.
        - `SchedulingTests.testSwiftPMWorkerCapRespectsLowerOverrideAndCapsHigherOverride` covers the separate nested SwiftPM worker environment cap, which complements rather than replaces `SWIFTQ_HELD` passthrough.
        - `SchedulingTests.testHeavyClassificationCoversCompilersButNotVersionQueries` covers which top-level submissions are treated as resource-heavy jobs.

        Coverage boundary at the audited sequence: no unit or integration test was found that executes nested shimmed compiler processes and asserts that exactly one queue slot is held while descendants pass through with `SWIFTQ_HELD` set.
        """#)

        DocText("TJ-006 evidence").docHeading(1).tocID("tj-006-evidence")

        DocLink(title: "TJ-006 full decision page", destination: "doc:tarwin/decisions/tj/tj-006-when-swiftqd-dies-queued-state-is-cleanly-lost-ac1d0762").docListItem()

        DocMarkdown(#"""
        Implementation evidence:

        - `tools/swiftq/Sources/swiftqd/main.swift` keeps jobs, queue order, clients and scheduler state in process memory; the only per-job durable output it writes is the job log.
        - The daemon header states the non-persistence contract directly: daemon death cleanly loses queued state, client connections break and already running children keep output in per-job logs.
        - `tools/swiftq/Sources/swiftq/main.swift` reports a mid-job daemon loss with the job identifier and log path and exits nonzero; a control-connection loss and a pre-acceptance loss are also loud failures rather than silent replays.

        Behavioral test evidence:

        - `ProtocolTests.testFrameParserReassemblesFramesSplitAcrossFeeds` and `ProtocolTests.testFrameParserYieldsBackToBackFramesInOrder` cover the framing substrate through which client loss and completion frames are reported.
        - `ProtocolTests.testOversizedFrameIsRejected` and `ProtocolTests.testPayloadReaderRefusesOverrun` prove malformed daemon input fails rather than being resurrected as queue state.

        Coverage boundary at the audited sequence: no integration test was found that kills a live daemon with accepted and running jobs, then asserts the client's nonzero status, diagnostic text, job identifier and log-path survival.
        """#)

        DocText("TJ-007 evidence").docHeading(1).tocID("tj-007-evidence")

        DocLink(title: "TJ-007 full decision page", destination: "doc:tarwin/decisions/tj/tj-007-the-swiftq-socket-lives-in-the-user-runtime-e8eaf746").docListItem()

        DocMarkdown(#"""
        Implementation evidence:

        - `tools/swiftq/Sources/SwiftQCore/Paths.swift` resolves `SWIFTQ_SOCKET` first, then `XDG_RUNTIME_DIR/swiftq.sock`, then the user state directory's `swiftq.sock`; it never falls back to the temporary directory.
        - The same file documents the tmp-cleaner hazard at the state-directory fallback and derives all job-log and pid-file paths from the stable user state directory.
        - Both `tools/swiftq/Sources/swiftq/main.swift` and `tools/swiftq/Sources/swiftqd/main.swift` use `SwiftQPaths.socketPath()`, so client and daemon cannot drift to different default locations.

        Behavioral test evidence:

        - No dedicated `SwiftQPaths` test was found in `tools/swiftq/Tests` at the audited sequence.

        Coverage boundary at the audited sequence: the suite does not yet assert the precedence order among `SWIFTQ_SOCKET`, `XDG_RUNTIME_DIR`, `SWIFTQ_STATE_DIR`, `XDG_STATE_HOME` and `HOME`, nor does it assert that a temporary-directory environment variable is never selected as the socket fallback.
        """#)

        DocText("TJ-008 evidence").docHeading(1).tocID("tj-008-evidence")

        DocLink(title: "TJ-008 full decision page", destination: "doc:tarwin/decisions/tj/tj-008-a-trfs-journal-mutation-epoch-is-the-mount-81d54c99").docListItem()

        DocMarkdown(#"""
        Implementation evidence:

        - `tessera-packages/tarwin/trfs/journal/Sources/TRFSJournal/MutationEpoch.swift` defines `TRFSJournalMutationEpoch` as exactly `mount` plus `generation`; no head digest field exists.
        - Its `mutationEpoch` implementation derives the pair from the committer's mount token and selected anchor generation, while `admitsMutationEpoch` compares both fields and rejects admission when the writer is fenced.
        - The file's inline contract explains why generation invalidation covers a fork that republishes the same digest and why recovery under a new committer mount invalidates the old epoch.

        Behavioral test evidence:

        - `TRFSJournalWritebackAndRewriteTests.testMutationEpochDiesAcrossForkAndRemountEvenForTheSameHead` proves a byte-identical forked head still changes generation, the old epoch dies across publication and remount admission requires the new mount's epoch.
        - `TRFSJournalWritebackAndRewriteTests.testFencingInvalidatesTheOrdinaryMutationEpoch` proves a fenced writer admits no ordinary mutation epoch.
        """#)

        DocText("TJ-009 evidence").docHeading(1).tocID("tj-009-evidence")

        DocLink(title: "TJ-009 full decision page", destination: "doc:tarwin/decisions/tj/tj-009-capacity-is-diagnosed-at-sector-or-extent-allocation-aa5c9600").docListItem()

        DocMarkdown(#"""
        Implementation evidence:

        - `TRFSJournalCommitter.beginTransaction` in `tessera-packages/tarwin/trfs/journal/Sources/TRFSJournal/Committer.swift` explicitly refuses to diagnose capacity while opening transaction state; its comment records the zero-append fork case.
        - `TRFSJournalCommittedSectors.allocateAppend` and `allocateExtent` in `tessera-packages/tarwin/trfs/journal/Sources/TRFSJournal/CommittedSectors.swift` are the points that return nil when storage would be consumed beyond the volume end.
        - `TRFSJournalCommitter.appendSector` and `reserveExtent` translate those allocation failures to `.volumeFull` while keeping zero-append publication legal.

        Behavioral test evidence:

        - `TRFSJournalReservationBoundaryTests.testCapacityExhaustionIsAnErrorNeverACommittedSectorOverwrite` fills a minimum-size volume, proves further append is `.volumeFull`, then proves opening transaction state and committing a zero-append fork remain legal at the same high-water mark.
        - `TRFSJournalReservationBoundaryTests.testReserveExtentRejectsZeroAndOutOfCapacityWithoutPartialAllocation` proves extent-capacity failure happens at reservation without partial allocation.
        - `TRFSJournalScaleBenchmarkTests.testCommittedSectorAdmissionCostDoesNotGrowWithHistory` and `TRFSJournalScaleBenchmarkTests.testReservationCostDoesNotGrowWithExtentOrHistory` are the scale evidence that allocation and reservation admission remain indexed operations rather than scans of committed history.
        """#)

        DocText("Maintenance contract").docHeading(1).tocID("maintenance-contract")

        DocText(#"""
        This atlas is additive orientation. When implementation or tests move, update the affected row section here in the same change that moves them; never edit the verbatim Decision or Reason payloads on row pages to track implementation drift. When a new TJ row appears, its full-fidelity row page and TJ shard link land first, and an evidence-atlas section is optional separate orientation rather than part of conversion fidelity.
        """#)
    }
}
