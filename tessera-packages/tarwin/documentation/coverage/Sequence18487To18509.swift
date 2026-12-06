import DocKit

/// Landed Tarwin evidence supplement for 18487–18509.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 1590-1678.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 18487–18509", path: "tarwin/coverage/sequences-18487-18509")
enum CoverageSequence18487To18509 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 18487–18509").docHeading(1).tocID("landed-evidence-supplement-sequences-18487-18509").docAttribute("tarwin.coverage.sequence", "18487-18509").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "1590")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after the previous supplement without changing the release-blocked status. Documentation-only folds in the same sequence range are not listed as implementation evidence.
        """#).docAttribute("tarwin.coverage.sequence", "18487-18509").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "1592-1595")

        DocMarkdown(#"""
        Architecture and diagnostics evidence: rv64 IMSIC device MSI routing now serializes the exact architectural message for every vector. One contiguous identity run stays inside the interrupt file's implemented identity range, never uses the kernel IPI identities, requires power-of-two count alignment for multi-message PCI MSI while allowing the single-vector MSI-X form, and emits the target interrupt-file address plus the vector's exact identity as message data; retargeting reconstructs the same validated run at another file index. The x64 counter probe (OB-127, copied centrally) is real bare-metal evidence when run: it enters one QEMU q35 processor through PVH, drives the production `X64PmuProcessor` MSR/CPUID path and proves system and thread cycle/instruction counting, privilege filtering, thread-session stopping, one sample per counter period and a stopped counter staying still, with traps distinguished from wrong counts. When this supplement was written, that probe was package-level evidence only and was wired into neither `platform-tests.sh` nor the host-suite registry; sequence 18564 later added the registry wiring recorded in the supplement above. The aarch64 process counter grant also uses the scalar constant directly rather than an OptionSet array literal, preserving the allocation-free shape required by the kernel profile without changing the grant bits.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18487-18509").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "1597-1615")

        DocMarkdown(#"""
        Hosted storage evidence: hosted image creation now treats directory-entry durability as part of creation. After synchronizing the image and any journal or zone sidecar, creation synchronizes the parent directory — including `.` for a relative image path — and, when that cannot be committed, fails closed and removes the new image and sidecars rather than reporting a disk whose names a power loss could drop.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18487-18509").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "1616-1621")

        DocMarkdown(#"""
        Execution evidence: sleeping-lock cancellation now publishes inheritance evidence inside the same state gate as waiter removal (SY-048, copied centrally). Mutex cancellation reports the sole owner's exact post-cancellation base and inherited state; reader-writer cancellation activates readers admitted by a cancelled writer, publishes every active owner's exact final state and only then emits wake evidence, with `RwWake` carrying the newly activated owner's inherited context and precedence. Batched readers do not donate to one another, while readers still queued because owner-slot capacity is full do. Loader page-in memory ownership now proves the page frame, witness scratch and immutable chaining values disjoint from the mutable instance bookkeeping and attachment table before the first witness or storage byte is produced, so population cannot rewrite the populated-page count or attachment links it is simultaneously advancing.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18487-18509").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "1622-1635")

        DocMarkdown(#"""
        IPC scale evidence: large-message benchmarks now measure 16 KiB copy-on-write write/read round trips through production channel-queue code and reject growth by a factor of four or more when outstanding captures rise from 16 to 512 or queue capacity rises from 4 to 1,024 slots. The precapture prepare/consume/release/finish cycle is likewise measured with 16 against 512 outstanding captures. These are host scale guards for the fixed-storage/no-scan contract, not the release performance gate.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18487-18509").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "1636-1642")

        DocMarkdown(#"""
        Hosted scheduling and power evidence: hosted realtime workers preserve Tarwin's three independent nanosecond values through XNU's time-constraint policy. Computation, constraint and period no longer collapse constraint to period; `currentTimeConstraint()` reads the policy XNU holds, converted back to nanoseconds, and leaving realtime resets the thread to standard scheduling, while invalid budgets and host refusals throw. Linux keeps the same validated shape and fails realtime scheduling and lookup closed as unsupported. `KernelFrequencyComposition` (PW-157, copied centrally) is the shared machine-facing frequency half of `Power.setFrequencyCeiling` and thermal propagation: certified control points are binary-searched, service and thermal ceilings round down before policy and actuator use, unsatisfiable maxima refuse before any write, enforcement evidence is positive only when the exact rounded request has converged without a current refusal, and scheduler enforcement remains behind the composition's governor-serialization boundary. The operation is measured level from 16 to 4,096 machine CPUs when only the same small cluster is driven; no x64 or rv64 platform kernel composition pins this composition yet.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18487-18509").docAttribute("tarwin.coverage.item", "evidence-bullet-5").docAttribute("tarwin.coverage.source-lines", "1643-1659")

        DocMarkdown(#"""
        Packaging evidence: publication and mirror trees are enumerated component by component in the portable archive namespace rather than through a host path spelling. Nested directories always receive `/` separators on every host; a literal backslash in a POSIX filename remains bytes in that one component instead of becoming a false directory boundary; links and special objects remain non-regular refusals; and archive-order comparisons stay sorted by UTF-8 bytes rather than host enumeration order.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18487-18509").docAttribute("tarwin.coverage.item", "evidence-bullet-6").docAttribute("tarwin.coverage.source-lines", "1660-1667")

        DocMarkdown(#"""
        Harness integrity evidence: the virtual-memory restoration fixture now owns its composition, object records, memory and handle state for the whole restoration operation and treats fixture-object creation as optional evidence rather than inventing an invalid handle. These are corrections to test fidelity, not new production memory behavior. Repository CI also degrades a checkpoint-evidence scan outage for a push to the event-local range the push already carries rather than amplifying one API outage into full matrices across the uncancelled fleet; scheduled and manual batches retain the wider fallback. This is validation-infrastructure resilience, not machine behavior evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18487-18509").docAttribute("tarwin.coverage.item", "evidence-bullet-7").docAttribute("tarwin.coverage.source-lines", "1668-1677")
    }
}
