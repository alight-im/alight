import DocKit

/// DocKit conversion of `PW-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-084 — Object.info for a WakeLock, version 1, is 96 little-endian bytes: state (UInt32: 0…", path: "tarwin/decisions/pw/pw-084-object-info-for-a-wakelock-version-1-is-f450b65f")
enum DecisionPW084ObjectInfoForAWakelockVersionF450B65F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Object.info` for a WakeLock, version 1, is 96 little-endian bytes: state (`UInt32`: 0 active, 1 expired, 2 revoked), kind (`UInt32`), the acquiring process's koid, the Boot-clock deadline (zero for none), the reason's length (`UInt64`) and the reason in 64 bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §18.2 says only that `Object.info` shows a revoked lock; no record is laid out anywhere. The fields are what the audit record already holds, so nothing new is disclosed to a holder of the handle with Inspect.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1868, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
