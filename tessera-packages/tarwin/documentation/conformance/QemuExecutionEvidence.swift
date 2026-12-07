import DocKit

/// Conceptual documentation for QEMU-suite execution evidence: what the
/// emulator provenance artifact binds, why functional emulator evidence is
/// deliberately narrower than physical acceptance and how the length-framed
/// transcript keeps guest bytes exact.
@DocPage(title: "Tarwin QEMU execution evidence", path: "tarwin/conformance/qemu-execution")
enum QemuExecutionEvidence {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The qemu-suite target exercises the functional conformance catalog on emulator machines for all three architectures. An emulator run is not a physical machine: it has no battery, no native storage inventory, no form factor and no performance comparators, and its timing says nothing about section 34.2. What it can prove is behavior, that the kernel composition admitted the right machines, enforced the right boundaries and produced the right refusals, provided the archive binds the execution tightly enough that the reviewed bytes really are the bytes the guest emitted. QEMU execution evidence is that binding.
        """#)

        DocText("The execution artifact").docHeading(1).tocID("execution-artifact")

        DocText(#"""
        Every qemu-suite reference directory carries a `qemu/execution.tsv` artifact beside the result rows. The artifact is an exact `tarwin-qemu-execution` v1 record bound to the collection identifier, architecture, serial and Tarwin build. It states the machine's processor population, the processor population that actually started, the memory size, the accelerator (TCG or KVM), the inventory's nested and confidential flags and the exact x64 virtualization backend. It then carries SHA-256 digests of the guest image, the machine description, the controller's plan, the sealed definitions, the raw serial transcript and the emulator process log, and closes with the emulator's exit status. Row order is part of the contract, so two executions cannot differ only by an unreviewable permutation of equally plausible rows.
        """#)

        DocText(#"""
        Two rules in that record deserve attention because they are easy to weaken accidentally. First, the started processor population must equal the machine population exactly: a partial SMP boot cannot be execution evidence for the full-machine concurrency cases, because a case that passed with half the vCPUs never online proves nothing about the every-processor obligation. Second, the nested, confidential and backend fields must equal the inventory row exactly. An adapter cannot substitute a more capable or less capable emulator machine than the fleet definition approved; the inventory is the contract and the artifact either matches it or is not evidence. Memory is bounded between 64 and 65,536 MiB so a machine too small to be a meaningful target, or an implausibly large claim, is malformed rather than reviewed on faith.
        """#)

        DocText("Length-framed transcripts").docHeading(1).tocID("transcripts")

        DocText(#"""
        The on-target conformance composition emits one length-framed transcript per boot under the `tarwin-qemu-suite` v2 header. A case capture is the exact byte string the guest produced; the adapter never reformats guest output into a stricter health header and never invents rows the guest did not emit, because either transformation would make the archive review the adapter's editing rather than the kernel's behavior. A bounded firmware preamble may precede the header, since real firmware chatter is part of the machine, but the framing itself is exact, the case population is bounded, and the whole transcript is digest-bound into the execution artifact so a capture cannot be swapped after sealing. Streaming digest computation keeps even a maximum-size transcript bounded in host memory.
        """#)

        DocText("What the evidence does not prove").docHeading(1).tocID("evidence-limits")

        DocText(#"""
        The artifact is provenance evidence for review, not proof beyond the already trusted adapter that QEMU behaved in a particular way. The controller proves presence, exact binding, immutable sealing and internal consistency; the laboratory's machine descriptions, image construction and emulator invocation remain review material, anchored by the digested process log and machine description rather than by prose. QEMU-suite success is therefore functional development evidence: it is necessary for the train and it blocks regressions cheaply on every architecture, but it never becomes physical acceptance, never implies the W0/W1 first-boot milestones and never substitutes for the reference-ISA, platform-capability or performance gates of a real machine. The controller's own summary line states this boundary explicitly so an archive reader cannot mistake one evidence class for another.
        """#)

        DocText("Relationship to physical reference evidence").docHeading(1).tocID("physical-relationship")

        DocText(#"""
        The physical and emulator evidence families share one discipline (exact machine-readable artifacts, canonical row order, digest binding, sealed definitions and reviewable raw captures) because the substitution attacks they resist are the same. They differ in what the machine is allowed to be. Physical evidence must additionally bind the measured boot log, board configuration, all-core reference-ISA feature inventory, platform capabilities, measurement method artifacts and Linux comparator provenance of a real approved machine; none of those artifacts exists for an emulator because none of them is meaningful for one. Keeping the two artifact families distinct in name and shape, rather than reusing one format with optional sections, is what makes a mislabeled archive malformed instead of merely unusual.
        """#)

        DocText("Adapter preflight").docHeading(1).tocID("preflight")

        DocText(#"""
        `QemuSuiteEvidenceKit.validateArchive(archiveRoot:serial:)` is the adapter-facing repair surface for this contract, and `tarwin-qemu-evidence-preflight` exposes the same operation in a trusted laboratory pipeline. The preflight reads the collection inventory, selects exactly one qemu-suite machine row for the requested serial, compares the controller definitions byte for byte, validates the execution record and then reparses the framed transcript deeply enough to confirm that every planned case appears in catalog order and that every frame reproduces the archived result row and capture bytes. It emits stable component and issue fields when one of those handoffs is malformed. Preflight is deliberately not acceptance scoring: an empty diagnostic list proves an exactly bound execution handoff, while the controller still independently scores the semantic health inside every capture and seals the completed collection receipt.
        """#)
    }
}
