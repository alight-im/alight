import DocKit

/// DocKit conversion of `HS-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-017 — Hosted runs are extra evidence, never a substitute for the aarch64, x64 and rv64…", path: "tarwin/decisions/hs/hs-017-hosted-runs-are-extra-evidence-never-a-substitute-a6f69e6d")
enum DecisionHS017HostedRunsAreExtraEvidenceNeverA6F69E6D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted runs are extra evidence, never a substitute for the aarch64, x64 and rv64 results Tarwin.md section 1.4 requires. `BackendInfo.kind` stays Native; a new flag `HOSTED` reports the hosted kernel.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 565, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
