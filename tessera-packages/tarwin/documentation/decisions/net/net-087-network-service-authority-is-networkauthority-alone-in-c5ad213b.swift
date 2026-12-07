import DocKit

/// DocKit conversion of `NET-087` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-087 — Network-service authority is NetworkAuthority alone in…", path: "tarwin/decisions/net/net-087-network-service-authority-is-networkauthority-alone-in-c5ad213b")
enum DecisionNET087NetworkServiceAuthorityIsNetworkauthorityAloneC5AD213B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Network-service authority is `NetworkAuthority` alone in `tarwin-net/Sources/TarwinNet/ApplicationPolicy.swift`, compiled by `check-kernel-profile.sh`: a value constructible only when `ResourceDirectory.authorizes` proves the presented object is the registered Network resource. The `NetWorker` policy enforcement surface moves unchanged to `ApplicationPolicyWorker.swift`, which remains with the unconverted worker. Existing `ApplicationPolicyTests` cover both the positive resource proof and refusal of another or unregistered resource, plus denial enforcement through the worker.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.3 rule 2 gives policy installation to the service holding the Network resource. The kernel profile (AC-008, NET-036) can represent that proof as an empty value, but the file previously also extended the hosted worker class and so could never compile in the profile. Splitting authority from enforcement keeps the capability proof in kernel mechanism while the object-owning worker is converted separately.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the worker extension in the same file (not expressible in the profile). Pass the resource object through every policy operation (the proof would be re-evaluated or could be confused with a different object). Use an entitlement bit instead (§21.3 names resource ownership, not merely a caller entitlement).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 567, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
