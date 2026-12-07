import DocKit

/// DocKit conversion of `LT-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-001 — The §31 surface is one generic value, LibTessera<Gate>, with one typed method per call…", path: "tarwin/decisions/lt/lt-001-the-31-surface-is-one-generic-value-libtessera-4fda3082")
enum DecisionLT001The31SurfaceIsOneGeneric4FDA3082 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The §31 surface is one generic value, `LibTessera<Gate>`, with one typed method per call of the 135-call index; the gate is the only thing that traps. Calls of up to six words go straight into registers, longer ones through the A.3 argument block, on every instruction set.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §31 makes LibTessera the only code that issues system calls and §10.2 fixes one entry convention. A generic gate keeps the surface free of allocation and dynamic dispatch (safe in Embedded Swift) and lets the same code run against the hardware trap and against the kernel's dispatcher in tests.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2173, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
