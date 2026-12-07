import DocKit

/// DocKit conversion of `LD-141` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-141 — Section 7.2 step 3 has the kernel bind an image's imports \"eagerly against the images…", path: "tarwin/decisions/ld/ld-141-section-7-2-step-3-has-the-kernel-80376e7e")
enum DecisionLD141Section72Step3Has80376E7E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 7.2 step 3 has the kernel bind an image's imports "eagerly against the images already loaded or the frameworks it loads in turn (RIDL link check, `TIR-RT-0200`)" and says neither how a module of a process is named nor what the check compares. `ImageExportIndex` (`tarwin-loader/Sources/TarwinLoader/ImageExportIndex.swift`) is built once per framework image instance from the authenticated file into pinned storage sized by `imageExportRequirement`: one record per dynamic symbol sorted by (name hash, length, bytes), a copy of the names and of `.ridlmeta`, so a lookup is one binary search and needs no file, and processes sharing an instance share the index. A function export's type tag is read from the four bytes before its entry after the entry is proved a tagged landing pad of the machine in a read-execute segment; an export that is not, two exports of one name, metadata that is not a KLF-RIDL section 24.3 blob, or an image that is not a framework refuses the index. `ImageModuleTable` (`ImageModuleTable.swift`) is the process's modules by name over pinned records: a name is reserved before its framework is loaded and bound when it is, a second module of a name is refused (KLF-RIDL section 24.5, one UUID per module per process), and a RIDL module binds only under the name in its metadata while an image without metadata (a package framework) is named by its reservation. `ImageImportScan` yields the next import whose module is absent, resuming where it stopped, and reports a module still reserved as a cycle: an import cycle has no order in which every import is bound before code runs (TVISA.md section 18.4 rule 1), so it is refused rather than partially bound. `resolve` writes one unsigned address per import record (module base plus export address; the aarch64 installer signs) or refuses the whole image and zeroes every address: module absent, a RIDL import whose provider has no metadata or does not list the UUID as current or supported (a retired UUID is refused, the strict reading already taken for the early binding), symbol absent, function against data, or a function whose entry tag differs from the import's. Every refusal is `TIR-RT-0200` with the import's index and cause. The kernel checks per import record; the registration-time check of a module's own `.ridlmeta` import list stays LibTessera's (KLF-RIDL section 24.5).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2637, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
