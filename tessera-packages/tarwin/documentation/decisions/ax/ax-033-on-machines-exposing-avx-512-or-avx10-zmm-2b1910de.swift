import DocKit

/// DocKit conversion of `AX-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-033 — On machines exposing AVX-512 or AVX10 ZMM/opmask state, context switch uses a separate…", path: "tarwin/decisions/ax/ax-033-on-machines-exposing-avx-512-or-avx10-zmm-2b1910de")
enum DecisionAX033OnMachinesExposingAvx512Or2B1910DE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On machines exposing AVX-512 or AVX10 ZMM/opmask state, context switch uses a separate complete standard-XSAVE image and a dedicated privileged switch whose mask is exactly x87, SSE, AVX, OPMASK, ZMM_Hi256 and Hi16_ZMM. OPMASK is exactly 64 bytes, ZMM_Hi256 exactly 512 bytes and Hi16_ZMM exactly 1,024 bytes; their offsets are CPUID leaf-D evidence, 64-byte aligned, after the fixed 832-byte x87/SSE/AVX prefix, nonoverlapping and wholly inside caller-pinned 64-byte-aligned storage. Outgoing and incoming images must be disjoint, first-use images start zeroed so a zero XSTATE_BV yields architectural initial state, and the machine-wide switch primitive replaces the baseline switch for every thread rather than splitting the register file. The IBPB process-boundary form preserves the same extended operands across its MSR write. AMX remains lazy and outside this mask.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 5.1 and 12.10 make AVX-512/AVX10 optional instructions but their vector state ordinary and eager when exposed, while the fixed 1 KiB x64 machine-context image cannot contain the architectural ZMM components. A complete mask-exact transition is required because saving baseline state in one place and wider state in another would create ordering gaps or let a first-entered thread inherit stale lanes. Hardware-enumerated offsets preserve the standard XSAVE format without guessing implementation layout, and machine-wide selection avoids threads observing different parts of the same architectural register file. AVX10 changes instruction enumeration, not the ZMM/opmask state representation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1557, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
