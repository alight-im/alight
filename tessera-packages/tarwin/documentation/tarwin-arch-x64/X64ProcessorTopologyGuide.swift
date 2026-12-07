import DocKit

/// Conceptual documentation for x64 logical-processor topology evidence and
/// its use in sibling-sensitive scheduling and speculation decisions.
@DocPage(title: "x64 processor topology evidence", path: "tarwin/arch-x64/processor-topology")
enum X64ProcessorTopologyGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        x64 processor topology is architectural evidence, not a convenience label copied from firmware. CPUID leaf 0xB, its replacement leaf 0x1F, or the AMD-compatible extended topology leaf 0x8000_0026 gives each logical processor an x2APIC identifier and a sequence of cumulative bit widths. Those widths are what make two identifiers comparable: shifting away the bits of the inner domains leaves the identifier of the shared outer domain. A scheduler or speculation composition that guesses this relation from contiguous CPU numbering, ACPI order or package indexes is using non-architectural evidence.
        """#)

        DocText("Evidence, not placement policy").docHeading(1).tocID("evidence-not-policy")

        DocText(#"""
        The x64 port owns the exact row decode. It requires a complete subleaf sequence ending in the architectural terminator (a zero level type or a zero processor count), coherent level numbers and reserved fields, one x2APIC identifier across the sequence, strictly increasing bit widths, representable logical-processor counts and no repeated domain type. Leaf 0xB is limited to the original simultaneous-multithreading and core rows. Module, tile, die and die-group rows are accepted only from leaf 0x1F. AMD leaf 0x8000_0026 maps its CCD/complex and socket rows into the unified tile and die positions so comparisons remain vendor-neutral. AMD's heterogeneous-core encoding occupies upper bits that are reserved in the homogeneous row form; this surface deliberately fails closed on that encoding rather than extracting widths while discarding processor-class evidence. A newer enumerated leaf is never silently bypassed through the superseded leaf.
        """#)

        DocText(#"""
        What the port does not infer is as important as what it decodes. It does not use the legacy initial APIC identifier in CPUID leaf 1, because that leaf does not carry the hierarchy widths. It does not treat absence of a die or module row as proof that the physical machine lacks such a structure. It does not divide one level's count by another to manufacture fan-out facts the CPU did not state. And it does not decide whether a heterogeneous machine may boot: topology shape intersection is evidence for processor admission, not a policy hidden inside the decoder.
        """#)

        DocCode(#"""
        read CPUID.0 on the processor being admitted
        choose AMD leaf 0x8000_0026 on AuthenticAMD, otherwise leaf 0x1F before leaf 0xB
        copy rows until the architectural terminator, bounded by fixed storage
        validate and decode the whole sequence before any use
        compare only the shape across processors; keep each x2APIC ID separate
        """#, language: "text")

        DocText("Sibling questions are optional truths").docHeading(1).tocID("optional-truths")

        DocText(#"""
        A same-core question has three answers, not two. True means both x2APIC identifiers agree after the architectural inner-boundary shift. False means the same complete topology shape proves that they differ. Nil means the evidence does not enumerate a core level or the two processors do not share a common shape. That third answer matters to Tarwin's speculation boundary: treating missing topology as separation can leave a vulnerable same-core pair unaccounted for, while treating it as sharing can disable valid parallelism on a machine whose topology is merely unenumerated. Composition must keep the conservative decision explicit.
        """#)

        DocText(#"""
        The same rule applies to wider domains. Sharing a module, tile, die or die group is answered through the cumulative width of the next inner enumerated level, not through the numeric value of the domain type alone. The package is the architectural outer boundary rather than another numbered row: its identifier is what remains after shifting away the outermost enumerated width. This preserves row-order evidence and avoids inventing a fixed hierarchy where newer x64 processors insert or omit levels. Domain numbers classify the level; row order and bit widths describe the nesting.
        """#)

        DocText("Machine-wide shape").docHeading(1).tocID("machine-wide-shape")

        DocText(#"""
        A processor topology value separates the per-CPU x2APIC identifier from the shape composed of present domain kinds, counts and widths. Machine admission can therefore fold one CPU at a time in constant work: the first shape is retained and each later CPU must present exactly the same shape. This is not a duplicate-identifier check and does not scan prior processors. Duplicate x2APIC identifiers, bring-up order, offline lifetime and any decision to reject or partition heterogeneous topology remain the responsibility of the machine composition that owns the processor set.
        """#)

        DocText(#"""
        The scheduler consumes this evidence when it decides whether a non-idle sibling must share a job on vulnerable SMT cores. Idle machinery consumes the related buffer-clearing decision independently: clearing store-buffer state before MONITOR/MWAIT is a mitigation on the CPU entering idle, while topology evidence says which other logical processors are siblings. Neither primitive may substitute for the other.
        """#)

        DocText("Evidence ladder").docHeading(1).tocID("evidence-ladder")

        DocText(#"""
        Host tests prove exact decoding, malformed-row refusal, the true/false/nil distinction, wider-domain shift composition, machine-shape intersection and constant-shape insertion across Tarwin's processor ceiling. They do not prove that a physical CPU or hypervisor enumerates truthful topology. Live processor admission must read the leaf on the CPU being admitted; a hypervisor that supplies incoherent CPUID rows is malformed equipment evidence, not a reason to fall back to a friendlier legacy description. Physical reference acceptance remains a separate release gate.
        """#)
    }
}
