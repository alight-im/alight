import DocKit

/// DocKit conversion of `ST-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-014 — TRFS namespace symbolic-link creation exposes the format's relative-link record…", path: "tarwin/decisions/st/st-014-trfs-namespace-symbolic-link-creation-exposes-the-format-a12a0e31")
enum DecisionST014TrfsNamespaceSymbolicLinkCreationExposesA12A0E31 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS namespace symbolic-link creation exposes the format's relative-link record directly: creation never resolves or requires the target to exist, and `readLink` returns the link's own bytes without following it. Because a symbolic link's target is its data-like payload in the Node model, Read is the required right for `readLink`; Traverse is irrelevant when nothing is resolved.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS defines the immutable symlink record and lookup behavior, while the generic A.5 protocol names `readLink`, but neither assigns one Node right bit to reading the target. Treating the bytes as link data keeps rights narrowing coherent with file reads and prevents a capability with only metadata inspection from disclosing path bytes the compositor chose not to grant. Creation intentionally does not resolve the target because dangling relative links are valid namespace contents.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1372, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
