import DocKit

/// DocKit conversion of `PW-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-043 — Authority over the Power resource's operations is a PowerAuthority, a value that can…", path: "tarwin/decisions/pw/pw-043-authority-over-the-power-resource-s-operations-is-c9e84128")
enum DecisionPW043AuthorityOverThePowerResourceSC9E84128 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Authority over the Power resource's operations is a `PowerAuthority`, a value that can only be made from the registered resource object of kind `Power` in the kernel's `ResourceDirectory`. Every policy operation of `PowerResourcePolicy` that the power service asks for (polling allowance, sleep admission, shutdown, wake-source selection, wake-lock revocation, frequency ceiling) takes one; the paths the kernel takes on its own (process exit, CPU offline, recovery, the polling question itself) take none.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §9.4 gives the Power resource to the power service and says what it grants, but no call carries it yet (see spec-audit open question 9). Asking for the value in the signature keeps the check next to the operation whatever call later delivers the handle, the same way `NetworkAuthority` does for the Network resource.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1827, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
