import DocKit

/// Landed Tarwin evidence supplement for 18820–18862.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 823-937.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 18820–18862", path: "tarwin/coverage/sequences-18820-18862")
enum CoverageSequence18820To18862 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 18820–18862").docHeading(1).tocID("landed-evidence-supplement-sequences-18820-18862").docAttribute("tarwin.coverage.sequence", "18820-18862").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "823")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after the previous supplement without changing the release-blocked status. The prior supplement already folded Tarwin-as-guest hypervisor detection (TS-196) even though its changeset landed inside this sequence range, so that evidence is not repeated. Documentation-only folds, public-mirror work, generic Cairn/swiftq/GitHub infrastructure and non-Tarwin framework work in the same sequence range are not listed as implementation evidence.
        """#).docAttribute("tarwin.coverage.sequence", "18820-18862").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "825-832")

        DocMarkdown(#"""
        Architecture and power evidence: rv64 idle waiting now has validated wake-word objects above the Zawrs store-wait primitives. An `Rv64IdleWakeWord` is the first doubleword of a naturally aligned, exclusively owned 64-byte reservation block in canonical kernel memory; the remaining bytes stay unused so an unrelated write cannot end a wait early, the word is a wrapping generation counter, signaling is an ordered atomic advance rather than an ordinary store, and the wait primitive refuses invalid blocks or entry with supervisor interrupts unmasked. The zeroing initializer publishes a new block while the adopting initializer proves the same layout without resetting a generation other harts may be waiting on. The rv64 inter-processor interrupt probe now includes a hart waiting in this protocol and waking when the word is signaled. This is architecture-package and QEMU probe evidence, not physical-power or hardware acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18820-18862").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "834-847")

        DocMarkdown(#"""
        Hosted platform evidence: the macOS hosted platform implements XNU work intervals over real host workloop primitives with exact start/update/ finish ordering, malformed-interval and cancellation refusal, permanent cancellation and destruction cancellation; Linux construction fails closed rather than pretending a thread attribute is a work interval. Host benchmarks print start, update and finish progress reporting beside unrelated live workgroups as evidence that the path does not scan the process's other registrations. This is macOS user-mode scheduler-hint evidence, not native scheduler acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18820-18862").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "848-856")

        DocMarkdown(#"""
        Storage evidence: server-mounted volumes now carry the composing system's maximum file size exactly as kernel-native TRFS mounts do. Concatenated positional scatter writes preflight the whole range, appends preflight the serialized end of the file, and resize, allocation and clone operations are refused across that ceiling before a wire request can publish a prefix. `KernelFileContext` also implements the Appendix A.3 argument-tail copy both namespace and file-I/O contexts require through the call machine's fault-recoverable unprivileged-user accessor, rather than depending on a provider default that is fail-closed for every tail. These are host and package-composition facts, not target filesystem acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18820-18862").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "857-866")

        DocMarkdown(#"""
        Loader scale evidence: closure resolution is now measured over exact dependency-chain resolve/withdraw cycles at 16 and 64 frameworks. Every cycle must resolve exactly and withdraw every module; the measured per-image cost at the larger closure remains bounded against the smaller closure, giving host scale evidence that section 7.2 step 3 does not rescan the closure per image or per import. This is a package benchmark, not the section 34 performance gate.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18820-18862").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "867-873")

        DocMarkdown(#"""
        macOS hosted input evidence: the Mac HID scale benchmarks now prove the input-ring push/pop round trip, overflow drops, pointer, keyboard, tablet, gesture and consumer-control translation, and malformed-frame rejection keep constant cost after hundreds of thousands of operations. The evidence covers scans, allocation and compaction appearing with input history; it remains hosted driver evidence rather than physical-input acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18820-18862").docAttribute("tarwin.coverage.item", "evidence-bullet-5").docAttribute("tarwin.coverage.source-lines", "874-879")

        DocMarkdown(#"""
        USB audio evidence: stream routing now walks selector units instead of stopping the terminal path. A stream names the pin its terminal enters on, revision-2 clock selectors name the pin reaching the stream clock, and bring-up switches every selector on the path before publishing endpoints; a device that refuses selection still comes up because no later host action would make that path audible. The revision-1/revision-2 simulated headset exercises selected playback and capture paths and selection stalls. This is device-simulation evidence, not physical USB-audio acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18820-18862").docAttribute("tarwin.coverage.item", "evidence-bullet-6").docAttribute("tarwin.coverage.source-lines", "880-888")

        DocMarkdown(#"""
        Boot-set authentication evidence: `tarwin-image-verify --boot-set --signature` no longer lets a valid whole-archive signature vouch by itself for every native member. After tarboot's detached TSG1 archive authentication, the tool authenticates the kernel through tarboot's production kernel-image boundary and authenticates init, the DeviceKit manager, LibTessera and every policy-named driver through the loader's production native-image boundary, reporting each member's enrolled signer class. A signed production boot-set artifact therefore cannot carry an unsigned, revoked, unenrolled or malformed non-kernel image merely because the archive signature covers its bytes; only the kernel is required to share the boot-set signer class (BO-052), and the canonical configuration is admitted under the archive signer class. Without `--signature` the result remains internal artifact evidence rather than boot authority. This is host artifact-verification evidence, not a firmware boot.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18820-18862").docAttribute("tarwin.coverage.item", "evidence-bullet-7").docAttribute("tarwin.coverage.source-lines", "889-902")

        DocMarkdown(#"""
        Hosted loader conformance evidence: the section 34.1 Loader and code signing keys `loader.relocations`, `loader.image-integrity`, `loader.page-integrity`, `loader.expiry-revocation`, `loader.train-target` and `loader.trust-state` now execute on freshly booted hosted Tarwin machines over the production TarwinLoader admission, page-in verification, relocation and trust-state machinery. The cases use the loader interoperability boot set's signed aarch64 initial-process fixture, pin trust from its cryptographically verified chain, and use the hosted machine's pointer-signing mechanism where section 7.3 requires storage-form signing. `SuiteExecutionTests` executes all six keys, so the macOS hosted-conformance package gate includes them; their captures remain hosted user-mode evidence and never native aarch64/x64/rv64 acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18820-18862").docAttribute("tarwin.coverage.item", "evidence-bullet-8").docAttribute("tarwin.coverage.source-lines", "903-914")

        DocMarkdown(#"""
        Hosted I/O evidence: the hosted preflight's media-exclusion proof is now image-scoped. While the first kernel holds its data image, a concurrent boot of the same image must fail with the media-lock error and a concurrent boot of an independent data image must succeed. The pair of outcomes excludes the weaker interpretation that the hosted composition merely permits one kernel per process. This remains macOS development evidence, not guest application I/O or native storage acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18820-18862").docAttribute("tarwin.coverage.item", "evidence-bullet-9").docAttribute("tarwin.coverage.source-lines", "915-921")

        DocMarkdown(#"""
        Lifecycle identity evidence: TA-025 retires a lifecycle record whose 32-bit generation is exhausted rather than recycling the slot. Once generation `.max` is recycled the slot never reenters the free chain, so no later process can make a stale generationed token valid again; the capacity cost is exact and local to that slot. This closes the wrong-process death-attribution and accounting class that generation wrap would reintroduce, and is host package evidence rather than a booted lifecycle conformance capture.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18820-18862").docAttribute("tarwin.coverage.item", "evidence-bullet-10").docAttribute("tarwin.coverage.source-lines", "922-929")

        DocMarkdown(#"""
        Harness evidence repairs in the range are not new behavior: startup-channel tests now verify moved startup handles arrive as the same object, boot-set overlap tests pin per-fixture copies rather than sharing mutable fixture bytes, the panic-recovery build repair restores the existing evidence build, and TarwinObject kernel compile gates route compiler invocations through the machine-wide queue. These strengthen or preserve the evidence already recorded without moving any release boundary.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18820-18862").docAttribute("tarwin.coverage.item", "evidence-bullet-11").docAttribute("tarwin.coverage.source-lines", "930-936")
    }
}
