import DocKit

/// DocKit conversion of `EX-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-023 — System.info takes (topic, version, out pointer, out length).", path: "tarwin/decisions/ex/ex-023-system-info-takes-topic-version-out-pointer-out-425cb034")
enum DecisionEX023SystemInfoTakesTopicVersionOut425CB034 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `System.info` takes (topic, version, out pointer, out length). Only version 1 of every topic is served; any other version is InvalidArgument, since unserved versions can never produce meaningful bytes. An undersized buffer writes nothing and fails with BufferTooSmall (7) carrying the required size in detail — a partial struct is meaningless to versioned readers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec fixes the structs and the versioning rule but not the rejection behaviour for unserved versions or short buffers; the short-buffer rule mirrors Object.info.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 705, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
