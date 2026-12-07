import DocKit

/// DocKit conversion of `AC-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-005 — --qemu-suites uses a three-architecture inventory (qemu-suite arch serial tarwin-build…", path: "tarwin/decisions/ac/ac-005-qemu-suites-uses-a-three-architecture-inventory-qemu-fa6f0df0")
enum DecisionAC005QemuSuitesUsesAThreeArchitectureFA6F0DF0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `--qemu-suites` uses a three-architecture inventory (`qemu-suite arch serial tarwin-build nested confidential`, with x64 rows appending `vmx` or `svm`), plans the full functional section 34 catalog with the execution or refusal form of each conditional virtualization case selected by those declared machine facilities, emits exact section 32 definitions and omits form-factor, W10 and comparator trials. Passing it blocks no performance gate and implies neither physical acceptance nor W0/W1 completion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The emulator suite must exercise everything the functional catalog can express before reference hardware exists, yet its inventory cannot truthfully discover batteries, native storage or machine roles. Keeping exact definitions while excluding claims that require hardware preserves semantic authority and still makes every missing architecture or case fail closed. Nested and confidential virtualization are optional hardware facilities, so requiring both presence and absence outcomes from one machine would be impossible; the operator-controlled emulator row must declare them and the adapter must validate that declaration. The x64 backend is explicit because VMX and SVM are mutually exclusive CPU models; an unidentified row would otherwise demand both suites from one machine and could never pass.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 484, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
