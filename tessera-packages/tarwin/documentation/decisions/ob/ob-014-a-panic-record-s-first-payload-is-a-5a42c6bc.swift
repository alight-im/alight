import DocKit

/// DocKit conversion of `OB-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-014 — A panic record's first payload is a fixed TLV carrying the exact twelve-byte TARWIN-P<NNNN> cause spelling.", path: "tarwin/decisions/ob/ob-014-a-panic-record-s-first-payload-is-a-5a42c6bc")
enum DecisionOB014APanicRecordSFirstPayload5A42C6BC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A panic record's first payload is a fixed TLV carrying the exact twelve-byte `TARWIN-P<NNNN>` cause spelling. Validation rejects a committed record without exactly one well-formed panic-cause TLV in that position. The terminal panic entry corrects a non-panic diagnostic argument to `TARWIN-P0001`, freezes every other CPU before touching snapshots, does not capture when the freeze fails, mirrors only after the RAM commit, and invokes platform reset exactly once after the capture attempt.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 28.4 and 30.1 require a panic record and CPU stop followed by reboot, while section 35 assigns the panic cause codes, but none defines where the cause lives or how partial platform failure is sequenced. Making the cause mandatory prevents an intact but unexplained memory image from being archived as evidence. Freezing before snapshot access is the only way the register and backtrace snapshots are coherent; if that fails the snapshots are untrustworthy and reset is safer than reading them. Resetting exactly once preserves the mandated recovery path even when the reserved region is too small or the firmware mirror is absent.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 404, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
