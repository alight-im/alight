import DocKit

/// DocKit conversion of `AR-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-012 — rv64 per-CPU installation is one privileged primitive that moves the block address into…", path: "tarwin/decisions/ar/ar-012-rv64-per-cpu-installation-is-one-privileged-primitive-700edd2b")
enum DecisionAR012Rv64PerCpuInstallationIsOne700EDD2B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 per-CPU installation is one privileged primitive that moves the block address into `tp` and clears `sscratch`; the port exports no standalone kernel-mode write to `sscratch`. User transition assembly itself publishes the same base in `sscratch` immediately before SRET.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.4 and AR-002 make `tp=per-CPU base, sscratch=0` the kernel-mode invariant. A primitive that wrote only `sscratch` inverted that invariant while kernel text could trap, so the next kernel trap would be misclassified as a user entry. Making the transition indivisible removes the incorrect state rather than documenting that callers must avoid it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1330, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
