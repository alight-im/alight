import DocKit

/// DocKit conversion of `SE-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-019 — Sandbox admission is a fixed-cost capability boundary after object-handle resolution…", path: "tarwin/decisions/se/se-019-sandbox-admission-is-a-fixed-cost-capability-boundary-7f7bd98d")
enum DecisionSE019SandboxAdmissionIsAFixedCost7F7BD98D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sandbox admission is a fixed-cost capability boundary after object-handle resolution: every non-handle source (user or group identifier, superuser, global file namespace, global network access, process number or shared kernel state) is denied before object evidence is considered, and a handle-derived capability must name a live object of exactly the required family with nonzero required rights present and no rights outside the object's maximum. Network endpoint creation maps client, server, local and VPN each to exactly its own section 25.4 entitlement, evaluated after the signed-image/job-ceiling intersection. Direct key-management, attestation-quote and sealed-storage operations require both object-layer proof of the boot Security resource and the security-service caller; an application is refused even if a resource handle erroneously reaches it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 25.1 and 25.9 state capability-only authority and the absence of ambient or global reach but do not define the portable decision point after the object package decodes a handle. Making the negative ambient cases explicit prevents a numeric identity from accidentally becoming a fallback, while exact-family/rights validation is the narrow check the security layer can add without duplicating handle lifetime logic. Section 25.4 lists four network entitlement names without saying one implies another, and §9.4 gives the Security resource only to the security service; exact mapping and a second application refusal fail closed without weakening either boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 517, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
