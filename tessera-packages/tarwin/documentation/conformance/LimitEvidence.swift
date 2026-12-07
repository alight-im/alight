import DocKit

/// Conceptual documentation for section 32 limit conformance: what the
/// on-target limit engine proves and why host mechanism tests remain only one
/// part of the evidence ladder.
@DocPage(title: "Tarwin limit conformance", path: "tarwin/conformance/limits")
enum LimitEvidence {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 32 limits are behavioral boundaries, not constants to be echoed back to a test. Conformance must show that the exact boundary is admitted, the first representable input beyond it is refused, refusal leaves no partial success, admitted populations can be released completely and simultaneous actors cannot overcommit the same resource. A test that only compares a constant in an implementation with a constant in a document proves neither behavior nor scale.
        """#)

        DocText("On-target measurement").docHeading(1).tocID("on-target-measurement")

        DocText(#"""
        The conformance guest's limit engine is given a kernel mechanism as operations for admission, release and population. It grows geometrically until refusal, closes the remaining admission interval by exact binary search in the mechanism's own admission operation rather than accepting a descending geometric approximation, and then probes one unit beyond the measured boundary. The mechanism, not the test case, supplies the behavior being measured. Admission exactness is part of the proof: when an operation reports success without moving the population by its whole amount, or reports refusal while moving it, the search records the adverse observation and stops constructing an exact interval at the population the mechanism actually reports rather than counting the requested amount as live evidence. Cleanup is driven from the mechanism's own reported population rather than the search's trusted arithmetic, including when geometric growth reaches its configured step cap without a refusal, so neither a nonconforming partial admission nor an inconclusive unbounded run can leak population into later cases; partial release progress is observed while the measurement remains a failure. The guest heap is checked for restored allocation accounting. A second measurement starts all available processors together and has them admit against the same mechanism under the kernel's locking discipline. A happens-before barrier separates shared saturation from the one-beyond probes, and a second barrier separates all probes from concurrent release, so unfinished legitimate admissions cannot masquerade as overcommit. The capture therefore records concurrent-actor count, exact accepted and rejected populations, partial-success state and concurrent cleanup rather than only a final integer.
        """#)

        DocText(#"""
        The strict `tarwin-limit-health` v3 prefix separates missing evidence from failed behavior. Its rows are positional in exactly the order sealed beside the limit definition: collection, key, architecture, build, rule and unit; the rule-shaped numeric observations; then override, cleanup, partial-success and concurrency rows. Reordering rows is malformed evidence rather than an equivalent encoding, because adapters must implement one wire contract rather than a family of rearrangements. A missing or malformed capture is not verified. A complete capture whose boundary, cleanup, override or concurrency rows contradict the sealed definition fails even if its result row says pass. Default and policy/option forms are independently addressable rows so a job-policy override cannot be skipped behind the default case. The v3 prefix also names the machine's logical processor population and the number of simultaneous actors; the two must be equal, at least two and within section 32's machine maximum, so a partially started SMP machine cannot weaken the concurrency proof. On physical references the same population must exactly equal the logical CPU count sealed in the reference-ISA feature inventory, because AC-027's every-processor measurement is the machine that artifact describes rather than a narrower width chosen by the limit capture. QEMU-suite captures use the same rule with the machine width sealed in the QEMU execution artifact: the case cannot independently invent the number of processors over which it measured concurrency. A missing population artifact is unverified; a positive population contradiction fails the method evidence. The terminator is also the end of the machine-readable input: at least one byte of opaque raw target output must follow it, even if those bytes are not valid UTF-8, so a header-only capture cannot masquerade as a measured on-target run and arbitrary target output cannot invalidate an otherwise complete health prefix.
        """#)

        DocText("Coverage ladder").docHeading(1).tocID("coverage-ladder")

        DocText(#"""
        Host conformance tests pin mechanism boundaries quickly: channel message width, queue construction, port credits, ring geometry, handle-table width, job policy, timer capacity, virtual-machine and virtual-CPU admission, probe cost and map capacity, mapping storage, memory-object size, processor count, physical-memory topology and NUMA machine-input validation. The shared exact search is also driven against the real port-credit accounting mechanism at its full 65,536-credit scale with a deliberately narrow operation width, so host parity evidence exercises the same geometric-growth and binary-closing path the guest uses rather than a simplified model. These tests are necessary development evidence because they catch regressions before an emulator boot, but they do not prove that a kernel sustains the population on a reference machine.
        """#)

        DocText(#"""
        The guest implements the limits whose enforcing kernel mechanisms can execute in its freestanding composition. A limit without an on-target enforcing mechanism remains an unproduced case frame and makes the guest transcript incomplete; it is never silently replaced by a host test. The hosted conformance registry may cover machine-description boundaries such as NUMA topology through the hosted machine, but that remains hosted development evidence. Release acceptance still requires the physical or QEMU-suite adapter to produce the planned limit evidence for every reference architecture.
        """#)

        DocText("Canonical capture serialization").docHeading(1).tocID("capture-serialization")

        DocText(#"""
        ReferenceEvidenceKit emits strict `tarwin-limit-health` prefixes from typed observations for both physical references and QEMU-suite machines. It owns row vocabulary, positional row order, rule-shaped numeric fields, collection/build binding and parser round-tripping, so a laboratory adapter does not maintain a second copy of the wire format. The conformance guest emits the same positional prefix directly from the on-target measurement rather than requiring the adapter to rearrange rows after collection. The serializer still preserves adverse observations: a wrong measured boundary, incomplete cleanup, partial success or concurrent overcommit is serialized as valid FAIL evidence rather than corrected to the specification. It rejects only evidence that cannot mean anything in the strict format, such as maximum rows on the ring-range case, range rows on a maximum case, or an unknown limit key. Raw target bytes remain the adapter's own observation suffix; the canonical prefix is evidence hygiene, not proof that the mechanism behaved as claimed.

        `limitCaptureMethodPreflight` then applies the controller's archive-level method inspection to one pair before an expensive collection. It distinguishes three outcomes precisely: missing or malformed capture/archive structure is missing evidence; contradictory method execution, such as incomplete cleanup, partial success, unused or overcommitted concurrency, an inconsistent one-beyond row or a machine-width mismatch with the reference-ISA or QEMU execution artifact, is method failure; and a complete clean measurement is valid even when its observed boundary is wrong. That last distinction is deliberate: adverse mechanism behavior must remain durable FAIL evidence for final scoring rather than being laundered into a missing-capture workflow. Physical captures are cross-bound to the logical CPU population in the sealed reference-ISA inventory, while QEMU-suite captures are cross-bound to the width in the execution artifact without rescanning the whole transcript once per limit case.
        """#)

        DocText("Scale relationship").docHeading(1).tocID("scale-relationship")

        DocText(#"""
        The scale package complements exact-boundary tests with sustained-population behavior: maximum handle transfers in flight, large mapping populations, timer queues, ports, channels and peer-death cleanup. These tests detect quadratic scans and ownership loss at realistic section 32 populations. They are host component evidence and do not relax the separate section 34.2 performance gates or make a missing on-target limit case acceptable.
        """#)
    }
}
