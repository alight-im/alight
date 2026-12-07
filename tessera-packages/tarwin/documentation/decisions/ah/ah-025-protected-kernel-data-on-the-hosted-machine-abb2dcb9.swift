import DocKit

/// DocKit conversion of `AH-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-025 — Protected kernel data on the hosted machine (ProtectedMemory.swift) is a…", path: "tarwin/decisions/ah/ah-025-protected-kernel-data-on-the-hosted-machine-abb2dcb9")
enum DecisionAH025ProtectedKernelDataOnTheHostedABB2DCB9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Protected kernel data on the hosted machine (`ProtectedMemory.swift`) is a `HostedProtectedMemory`: whole host pages backed by a nameless shared-memory object and mapped read-only for their whole life, so a store through the view is a host fault. The per-CPU writable alias of section 25.2.1 is one page of address space per CPU, reserved inaccessible for the machine on first use; `openAlias(containing:)` maps the target page there read-write and `closeAlias()` replaces it with inaccessible space again. An alias is opened only by a thread executing for a CPU of the machine, with ordinary interrupts masked on it, and a CPU has at most one; `store` writes only inside the open alias's page; a close the host refuses leaves the alias recorded as open, so that CPU opens no other. A CPU that goes offline has its alias closed. The port does not validate what is written and offers no permission overlay or protection key.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2.1 says what the gated writer does and `GatedWriter` in tarwin-security takes the mask, the alias open, the write and the alias close from the architecture, but neither says what a hosted alias is. Two real mappings of the same pages make the property the section is about checkable on a host: the bytes cannot change except through the window, and the window does not exist outside the bracket. One window per CPU rather than one writable mapping per protected region keeps address space and mapping count independent of how much data is protected. Validation stays in the writer because it depends on the data's invariants, which the port does not know. Open and close are two host mapping calls, measured at 26 µs for the whole masked write on the shared development host and the same with one page or 16,384 protected and one CPU or 512.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2033, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
