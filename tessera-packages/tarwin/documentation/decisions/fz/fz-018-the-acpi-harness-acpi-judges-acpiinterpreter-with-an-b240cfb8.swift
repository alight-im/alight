import DocKit

/// DocKit conversion of `FZ-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-018 — The ACPI harness (acpi) judges AcpiInterpreter with an AML encoder and an evaluator of…", path: "tarwin/decisions/fz/fz-018-the-acpi-harness-acpi-judges-acpiinterpreter-with-an-b240cfb8")
enum DecisionFZ018TheAcpiHarnessAcpiJudgesAcpiinterpreterB240CFB8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The ACPI harness (`acpi`) judges `AcpiInterpreter` with an AML encoder and an evaluator of its own, written from ACPI 6.5 chapters 19 and 20, over a subset it can decide exactly: integer arithmetic and logic in both integer widths, stores to locals, named integers, buffer bytes, package elements, region fields (byte to quadword access, the three update rules, an index/data pair) and buffer fields, If/Else, While with Break and Continue, Return. The verdict has three values: a sound method must return the model's value and leave the model's state; a division by zero or an index past its object must fail; a method that touches a field whose last access unit, or a buffer field whose bits, leave their object may fail or succeed. Arbitrary and patched tables are judged on bounds only, under limits of 1,024 names, 512-byte objects and 2,048 steps.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.1 makes the kernel run firmware's byte code, and section 30 requires each parser of outside input to be fuzzed. Comparing with the package's own decoder would repeat its mistakes; comparing every construct would need a second interpreter as large as the first. ACPI leaves an access past a region to the implementation, so the model does not choose. Small limits let an input reach each limit inside one execution.
        """#)

        DocText("Evidence references").docHeading(1).tocID("evidence-references-1")

        DocMarkdown(#"""
        `conformance/fuzz/Sources/FirmwareFuzz/`
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2420, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
