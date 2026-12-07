import DocKit

/// DocKit conversion of `IP-096` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-096 — How the early services are wired to one another is boot composition data (BootWiring…", path: "tarwin/decisions/ip/ip-096-how-the-early-services-are-wired-to-one-6edc69c9")
enum DecisionIP096HowTheEarlyServicesAreWired6EDC69C9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        How the early services are wired to one another is boot composition data (`BootWiring`, `tarwin-ipc/services`), not kernel policy: each entry is a kernel object ordinal or a reference to another early service whose bootstrap peer end the entry's consumer receives. The validator refuses duplicate names, out-of-range tags, shared peer ends (one end has exactly one consumer) and reference cycles; `startOrder` is a bounded topological selection so every referenced service is registered before its consumers start; resolution is a dry run over every entry followed by a consumption pass, so a startup write that cannot complete leaves every other service's wiring intact.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.1 names the early processes and section 9.4 what init is given, but how kernel-started services reach one another is the composition's wiring. Expressing it as validated data keeps the kernel mechanism free of a hard-coded service list, and the all-or-nothing resolution keeps a failed boot exact rather than half-wired. The quadratic validation is constant-bounded by the table's fixed ceiling of services.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2974, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
