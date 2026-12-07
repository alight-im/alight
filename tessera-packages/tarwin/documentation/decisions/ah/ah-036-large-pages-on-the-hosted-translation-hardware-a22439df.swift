import DocKit

/// DocKit conversion of `AH-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-036 — Large pages on the hosted translation hardware (KernelTranslation.swift).", path: "tarwin/decisions/ah/ah-036-large-pages-on-the-hosted-translation-hardware-a22439df")
enum DecisionAH036LargePagesOnTheHostedTranslationA22439DF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Large pages on the hosted translation hardware (`KernelTranslation.swift`). A `HostedTranslationUnit` is made with up to three large-page sizes, each a power-of-two number of host pages, strictly ascending; the default is none, and `largePageOrders(forPageBytes:)` gives section 13.2's sizes for the host's page size (the aarch64 contiguous hint is modelled as a size like any other). In a `HostedTranslationTable` a large page is one entry (`mapLarge`, `unmapLarge`, `protectLarge`) whose user address and host memory are both aligned to its size, with read or write access only (shadow-stack and tagged memory are mapped by the page); it cannot be mapped over or under anything, and `map`, `unmap` and `protect` refuse a range that reaches into one, so part of a large page is never changed without `split`. `split` replaces a large page by single pages or by large pages of a smaller size, `merge` replaces a wholly mapped, contiguous, uniform, aligned block by one large page, and neither touches a translation cache. A CPU caches a large page as one translation, dropped by an invalidation of any page inside it; a cached large page that the table no longer holds as an entry of that size counts as stale, whatever the pages it was split into map. A CPU that has cached translations of two sizes for an address refuses the access and counts it (`translationConflictCount(cpu:)`) until the kernel invalidates. Mapping a large page costs one lookup per size, not a search under it (per-block occupancy counts); split and merge cost the block's own entries.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.2 has the kernel split and merge large pages as needed, and section 18.3 leaves invalidation to it; the conformance list names large pages under Memory. What a kernel can get wrong is the order of the table edit and the invalidation when a translation changes size, and the strictest target (aarch64 without level-2 break-before-make support) raises a conflict abort for two cached sizes, so the model refuses rather than picking one: a kernel that is right here is right on x64 and rv64. An empty default leaves existing users of the unit with one cache probe a translation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2044, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
