import DocKit

/// DocKit conversion of `OB-092` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-092 — Perfetto track UUIDs for one exported trace come from one service-owned allocator.", path: "tarwin/decisions/ob/ob-092-perfetto-track-uuids-for-one-exported-trace-come-026cdf5e")
enum DecisionOB092PerfettoTrackUuidsForOneExported026CDF5E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Perfetto track UUIDs for one exported trace come from one service-owned allocator. Regular kernel-CPU and user-thread tracks and interned user-counter tracks share the same nonzero sequence, so no counter can collide with another track and no bytes of a user record are interpreted as a track identity. A counter is interned by its validated `(category, name)`, receives the track label `category/name`, and emits its counter-track descriptor only when first interned; repeated events are one lookup with no duplicate descriptor. The service supplies the counter-table capacity, and a full table interns nothing and allocates no UUID.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-004 requires service-interned counter tracks but left their allocation and descriptor publication to composition. One allocator is the only way the distinctness the drain requires can be proven rather than trusted of each caller. First-use descriptors preserve the self-contained Perfetto stream while bounding repeated export work; refusing insertion when the fixed service table is full avoids unbounded growth from user-controlled category and name bytes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3076, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
