import DocKit

/// DocKit conversion of `AC-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-004 — The three-ISA QEMU matrix is a sequential development harness whose rows are explicitly…", path: "tarwin/decisions/ac/ac-004-the-three-isa-qemu-matrix-is-a-sequential-80176858")
enum DecisionAC004TheThreeIsaQemuMatrixIs80176858 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The three-ISA QEMU matrix is a sequential development harness whose rows are explicitly namespaced `development.*`: stage-two translation, allocator, boot-CPU scheduler, console, and IRQ/timer diagnostics. A row passes only when its freestanding emulator diagnostic exits cleanly; missing QEMU/toolchain support is reported as not verified. `SWIFT_TOOLCHAIN` is authoritative when set: an incomplete named toolchain blocks the run rather than falling back to another compiler. These rows are never encoded as physical or W0/W1 acceptance evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin needs continuous three-architecture emulator execution long before signed init and reference hardware exist, but the specification does not make those debug diagnostics equivalent to the section 34 suites. A separate namespace preserves real execution evidence without weakening acceptance authority or hiding missing coverage. Making an explicit toolchain authoritative prevents an operator error from silently producing evidence with a different compiler than requested.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 483, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
