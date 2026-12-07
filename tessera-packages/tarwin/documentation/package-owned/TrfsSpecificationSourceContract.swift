import DocKit

/// Package-owned filesystem specification converted from `tessera-packages/tarwin/trfs/TRFS.md`.
///
/// The conversion preserves the source prose, tables, links, decision records and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "TRFS specification", path: "tarwin/trfs/specification-source-contract")
enum TrfsSpecificationSourceContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The normative TRFS 1 specification is [`tessera-packages/tessera/roadmap/TRFS.md`](../../tessera/roadmap/TRFS.md). This package implements that specification; keep format changes in the roadmap document and implementation notes in this package's README.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
