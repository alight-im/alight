import DocKit

/// Conceptual guide to x64 processor address-width evidence: why CPUID's
/// width row is machine evidence, how machine-wide narrowing works and why
/// missing width evidence is not a conservative default.
@DocPage(title: "x64 processor address-width evidence", path: "tarwin/arch-x64/processor-widths")
enum X64ProcessorWidthEvidenceGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        x64 page-table construction cannot be correct from the paging mode alone. The processor also reports how many physical-address bits it implements and how many linear-address bits form its canonical regime. Tarwin treats that CPUID row as exact machine evidence because physical frame numbers, table roots, VMX and SVM control regions, confidential-computing reverse-map state and device translation tables all silently alias when a width is guessed too wide.
        """#)

        DocText("Evidence, not a feature bit").docHeading(1).tocID("evidence-not-feature")

        DocText(#"""
        CPUID leaf 0x80000008 reports the width pair once per processor. It is not an optional acceleration that can be intersected as a boolean. The architecture port therefore keeps three distinct outcomes: the row may be absent because the producer or CPU does not cover the leaf; it may be malformed because reserved bits are nonzero or the widths are outside the long-mode forms Tarwin can use; or it may be a measured width pair. Only the measured outcome is evidence. Absence and malformation both refuse machine-wide use, but preserving the distinction keeps boot diagnostics truthful.
        """#)

        DocText(#"""
        The port does not invent the historical widths of older x64 implementations. A producer that omits the leaf has not proved them, and a zero row is not a narrow machine. This fail-closed rule is what allows every later translation constructor to treat its `paBits` input as machine evidence rather than as a convenient constant supplied by composition.
        """#)

        DocText("Machine-wide narrowing").docHeading(1).tocID("machine-wide-narrowing")

        DocText(#"""
        On an SMP machine the correct width is the narrowest width reported by any admitted processor. A wider machine-wide answer would let one CPU publish a physical frame number or linear address another CPU cannot represent. The x64 processor-set accumulator therefore folds width evidence beside the mandatory feature closure and optional-feature intersection. A CPU with absent or malformed width evidence poisons the machine-wide answer even when every architectural feature bit is present.
        """#)

        DocText(#"""
        Linear width interacts with paging-mode selection without replacing it. Four-level paging uses the 48-bit canonical regime every validated long-mode width contains. Five-level paging requires both machine-wide LA57 feature evidence and a 57-bit linear regime on every CPU. Meeting only one half is refusal evidence: LA57 instructions do not make a 48-bit CPU five-level, and a 57-bit width report does not license the mode when the feature bit is absent or heterogenous.
        """#)

        DocText("Consumers and ownership").docHeading(1).tocID("consumers-ownership")

        DocText(#"""
        The architecture port owns only the decode, validation and machine-wide narrowing. Boot composition owns reading the row on the processor being admitted, folding exactly one report per firmware-inventory processor and choosing the paging mode. Memory composition owns the physical width passed into leaf constructors and pinned-frame validation. Confidential-computing composition further narrows the data-address width when memory encryption consumes physical-address bits; that reduced width is never confused with the host width reported here.
        """#)

        DocText(#"""
        Host tests exercise exact rows, malformed rows, absent rows, heterogeneous narrowing and constant-cost folding at processor scale. The bare-metal processor-admission probe compares the production decode and live CPUID reader against an independent architectural model. Neither is physical heterogeneous-fleet acceptance: a fleet with CPUs of different widths still needs target hardware evidence before release conformance can claim it.
        """#)
    }
}
