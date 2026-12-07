import DocKit

/// DocKit conversion of `AH-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-066 — Sections 13.6 to 13.8 and 13.10 have the kernel compress cold pages, swap the coldest…", path: "tarwin/decisions/ah/ah-066-sections-13-6-to-13-8-and-13-ecbb1794")
enum DecisionAH066Sections136To138ECBB1794 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sections 13.6 to 13.8 and 13.10 have the kernel compress cold pages, swap the coldest, discard purgeable memory and reclaim under pressure, which on every architecture rests on what the hardware records in the page tables about a page being reached and stored to; no section says what a hosted machine records, and `HostedTranslationTable` recorded nothing. Each entry now has `HostedPageMarks` (`accessed`, `dirty`; `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/KernelTranslation.swift`). The walk by which a CPU caches a translation marks the entry accessed, and dirty when the access is a store (an ordinary store or a shadow-stack one); a cached translation is used without reading the tables, except that a store through one cached before the entry was dirty walks again, and is refused if the tables no longer allow it. So marks the kernel clears are set again only by a CPU that walks: clearing without invalidating loses later accesses and stores, which is the property of x64, aarch64 with hardware management of the access flag and dirty state, and rv64 with Svadu that a test must be able to show. A large page has one set of marks; `split` gives them to every piece and `merge` gives the large page the union, since either the model or the kernel must choose and losing a dirty mark loses data. Changing access keeps marks; a new mapping has none. The kernel reads and clears a range into a bitmap (`collectMarks`, the shape of the stage-two dirty log of AH-033; a clearing read refuses a range that reaches into a large page, which `clearMarksLarge` clears), reads one page (`marks(at:)`), and has the two counts in constant time. Because RVA23S64 mandates only Svade and base aarch64 has no hardware marking, a unit can be made with `hardwareMarks: false`: its walks mark nothing, an access that needs a mark the entry lacks is refused and counted (`markFaultCount(cpu:)`), and the kernel sets the mark (`setMarks`, `setMarksLarge`, which also let a kernel pre-mark on hardware that marks). The kernel tells such a refusal from a permission fault by reading its own tables, as it does for every refusal of the unit. A device bound to the table by PASID (AH-034) marks through the IOMMU's walk in the same way, and without hardware marks its access to an unmarked page is one the tables do not give, so it becomes a page request. `HostedAddressSpace`, the space that invalidates for its caller, records no marks.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        13.6, 13.7, 13.8, 13.10, 13.12, 18.3
        """#)

        DocText("Ledger status").docHeading(1).tocID("ledger-status-1")

        DocMarkdown(#"""
        Accepted
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2074, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
