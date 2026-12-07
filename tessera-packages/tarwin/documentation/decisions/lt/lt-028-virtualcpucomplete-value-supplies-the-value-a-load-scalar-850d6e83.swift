import DocKit

/// DocKit conversion of `LT-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-028 — virtualCpuComplete(_:value:) supplies the value a load, scalar port input or register…", path: "tarwin/decisions/lt/lt-028-virtualcpucomplete-value-supplies-the-value-a-load-scalar-850d6e83")
enum DecisionLT028VirtualcpucompleteValueSuppliesTheValueA850D6E83 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `virtualCpuComplete(_:value:)` supplies the value a load, scalar port input or register read is owed, by writing register set 2 (HV-021). `GuestRegisterSet` is an open value (integer, program, completion, and x64's system, extended, interrupt-controller and vector sets), with `wordCount(for:)` giving the exact size the kernel requires per guest architecture or nil where the set does not exist; the get and set methods pass any set and any size through, so the kernel remains the judge.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The completion is the one register write every monitor makes on its hot path, so it gets a method that cannot get the set or size wrong. An open set type lets a later train add sets without a library that refuses them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2200, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
