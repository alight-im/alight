import DocKit

/// DocKit conversion of `IP-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-033 — Terminal asynchronous Channel.call completions use Kernel subsystem errors with result…", path: "tarwin/decisions/ip/ip-033-terminal-asynchronous-channel-call-completions-use-kernel-ec09f0f3")
enum DecisionIP033TerminalAsynchronousChannelCallCompletionsUseEC09F0F3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Terminal asynchronous Channel.call completions use Kernel subsystem errors with result lanes zero; BufferTooSmall carries the required response byte capacity in detail. Deadline and peer-close drains repeatedly take the transaction table's indexed victims and finish each reserved operation immediately, while user cancellation completes only through CompletionPort's cancellation transition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 names Timeout and PeerClosed completion errors, and section 16.1 uses BufferTooSmall detail for required bytes, but does not restate the asynchronous-call terminal packet shape. The port already enforces exactly-once token ownership; routing cancellation through its cancellation state preserves Cancelled rather than letting a later backend timeout overwrite the user-visible race winner.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1410, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
