import DocKit

/// DocKit conversion of `MM-199` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-199 — tarwin-mm is held to the kernel profile by tarwin-mm/tests/check-kernel-profile.sh…", path: "tarwin/decisions/mm/mm-199-tarwin-mm-is-held-to-the-kernel-profile-b797247b")
enum DecisionMM199TarwinMmIsHeldToTheB797247B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-mm` is held to the kernel profile by `tarwin-mm/tests/check-kernel-profile.sh`: `TarwinMM` is compiled as the kernel compiles it (Embedded Swift for aarch64, x64 and rv64 over `kcore` alone) with strict memory safety, and `tarwin-kernel-check` refuses a context violation (`TARWIN-K0001`), recursion (`TARWIN-K0002`) and an `unsafe` expression with no `// Invariant:` comment (`TARWIN-K0003`); an unmarked unsafe construct, an unwind table in the object, or a floating-point or vector register in the aarch64 object also fails it. Record storage, which the package keeps in caller-provided buffers, is reached through `RecordTable` and `RecordCell` (`RecordTable.swift`): a structure takes its buffer once, when it is created, and every later read or write is by a position checked in every build, a position outside the table stopping the kernel. The `unsafe` sites that remain are the initializers taking storage, raw page and heap bytes, and pointers passed through.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.1 rule 1 wants every unsafe construct to state the invariant it relies on. The package indexed its buffers directly at several hundred sites, each of which would have needed its own invariant restating that the index is in range; one checked type states the bound once and leaves the buffer's lifetime, which no type can check, as its creator's contract. The check compiles the package for the three instruction sets because a diagnostic of the kernel profile can depend on the target.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1708, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
