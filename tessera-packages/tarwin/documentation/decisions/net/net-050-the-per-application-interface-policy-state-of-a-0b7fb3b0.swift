import DocKit

/// DocKit conversion of `NET-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-050 — The per-application interface policy state of a worker (rule 2 of section 21.3…", path: "tarwin/decisions/net/net-050-the-per-application-interface-policy-state-of-a-0b7fb3b0")
enum DecisionNET050ThePerApplicationInterfacePolicyState0B7FB3B0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The per-application interface policy state of a worker (rule 2 of section 21.3, NET-027) is `ApplicationPolicyTable`, in words the owner supplies (`storageWords(endpoints:applications:)`): one `WordMap` keyed by endpoint object (its application, its neighbours among that application's endpoints, a revoked bit) and one keyed by application (its first endpoint, how many it holds, a denied bit). An application has a record only while it is denied or holds an endpoint. Attributing, forgetting, denying, allowing, revoking and the per-packet refusal check are each a fixed number of map lookups; a denial walks only the denied application's endpoints through the list. A full table refuses (`attribute` answers false, `deny` answers `full`) and changes nothing, and `move(into:)` carries a table into larger storage. The worker, which still allocates, holds the table through `ApplicationPolicyState` in `LegacyArrayForms.swift`, which doubles the full side and moves. `ApplicationPolicyTable.swift` joins `check-kernel-profile.sh`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The state was two dictionaries, a dictionary of sets and a set, so the policy check on every send and receive path could not be part of the kernel image (NET-036). The specification does not say how the kernel keeps the decision. A linked list through the endpoint records keeps the reverse index (application to endpoints) without a second allocation per application, and the cost of a denial stays proportional to what it revokes, measured beside a million endpoints of other applications. Refusing when full, rather than evicting, keeps a denial from ever being forgotten: the composition sizes the table to its endpoint limit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1953, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
