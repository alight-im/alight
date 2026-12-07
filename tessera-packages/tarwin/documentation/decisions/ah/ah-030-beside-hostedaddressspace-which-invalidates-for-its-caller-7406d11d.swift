import DocKit

/// DocKit conversion of `AH-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-030 — Beside HostedAddressSpace, which invalidates for its caller (AH-010), the hosted port…", path: "tarwin/decisions/ah/ah-030-beside-hostedaddressspace-which-invalidates-for-its-caller-7406d11d")
enum DecisionAH030BesideHostedaddressspaceWhichInvalidatesForIts7406D11D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Beside `HostedAddressSpace`, which invalidates for its caller (AH-010), the hosted port has the translation hardware a kernel drives itself (`KernelTranslation.swift`): `HostedTranslationTable` is page tables the kernel edits with no effect on any cache, and `HostedTranslationUnit` gives each CPU of a machine a direct-mapped translation cache keyed by address-space identifier and page. `install(_:identifier:flushLocal:)` takes the fields of kcore's `ContextIDAssignment`; a cached translation is used for whichever table is installed under its identifier. Entries leave only by `invalidateLocal` (range, identifier or all), `invalidateBroadcast` (which a unit may be created without, as on CPUs lacking `invlpgb` or Svinval broadcast, leaving the kernel to run the local form by inter-processor interrupt) or a flushing install. `map` refuses a mapped page, so a live translation is never replaced in place. A cached translation lacking the attempted access is walked again rather than faulting. Invalidation of a CPU's cache excludes that CPU's accesses in flight. The unit has between 2 and 65,536 identifiers. `staleTranslationCount` reads whole caches and is for tests. A CPU that goes offline keeps its cache; global (kernel) mappings are not modelled.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 puts invalidation and identifier reuse in the kernel's hands (tarwin-mm's shootdown coordinator, kcore's identifier generations). Against a space that invalidates itself those cannot fail; against hardware that forgets nothing on its own, a missed shootdown or a skipped generation flush is an observable access to the wrong page. Re-walking on missing access matches what the kernel's spurious-fault path would do on hardware without modelling the fault.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2038, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
