import DocKit

/// DocKit conversion of `IP-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-022 — ActiveServiceCalls.submitTracked is the only direct-donation submission composition…", path: "tarwin/decisions/ip/ip-022-activeservicecalls-submittracked-is-the-only-direct-1bf660ec")
enum DecisionIP022ActiveservicecallsSubmittrackedIsTheOnlyDirect1BF660EC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ActiveServiceCalls.submitTracked` is the only direct-donation submission composition edge: it reserves transaction capacity before the scheduler can create a donation, installs exactly that donation on the direct branch, and abandons the reservation on queued, expired, failed or wake-inconsistent branches. Direct tokens never escape the table as loose ownership.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IP-008 fixes reservation-before-switch as a discipline but leaves two independently owned objects to be combined correctly by every caller. Making the composition edge atomic in the API removes the class of bug in which a fallback retains a reservation or a successful donation is never indexed, without changing the channel fallback semantics needed by messages over 128 bytes or four handles.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1399, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
