import DocKit

/// DocKit conversion of `EX-213` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-213 — A domain provider owning a call wider than the architecture's argument registers copies…", path: "tarwin/decisions/ex/ex-213-a-domain-provider-owning-a-call-wider-than-bc886b81")
enum DecisionEX213ADomainProviderOwningACallBC886B81 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A domain provider owning a call wider than the architecture's argument registers copies the Appendix A.3 tail through its boundary's fault-recoverable user byte input, word by word into dispatcher scratch. A context without that input fails closed as `InvalidArgument`; production Presence and Stream contexts forward the machine copy. `UserCopyProvider` remains a valid composition-level copy boundary where it is installed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.3 makes the tail part of the call's logical argument words, so invoking a wide call with only its register prefix would silently change the wire. Copying in the owning provider follows EX-121's number-aware routing while preserving the adapter composition; a fail-closed default makes an unready composition refuse rather than truncate the call. Tests: `ArgumentTailTests`, `PresenceForwardTests.testGrantRequestDispatchesItsX64TailThroughTheMachineCopy`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 174, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
