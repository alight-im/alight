import DocKit

/// DocKit conversion of `PW-150` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-150 — PowerCallMachine.powerWakeLockEnded is the exact kernel-composition observation point…", path: "tarwin/decisions/pw/pw-150-powercallmachine-powerwakelockended-is-the-exact-kernel-3609d4cc")
enum DecisionPW150PowercallmachinePowerwakelockendedIsTheExactKernel3609D4CC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PowerCallMachine.powerWakeLockEnded` is the exact kernel-composition observation point for a wake lock that stops holding power without being released. `KernelPowerHost.wakeLockEnded` calls it with the attributed holder and terminal state under the power lock before publishing PEER_CLOSED; `TarwinPowerKernelLog`'s `reportWakeLockEnd` turns that same hook value into the §28.1 wake-lock entry, while an active state writes nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-069 defined expiry and revocation as kernel-log events, but the production power space only updated object signals and gave a composition no moment at which the terminal state and attribution were both known. Copying the table afterward could miss the ending or attribute it to a recycled generation, and logging before the table transition could report an end that never happened. One hook at the existing serialized state transition keeps the log, object publication and terminal record in the same order without making `TarwinPowerKernel` depend upward on the log package.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Logging inside `KernelPowerHost` directly (rejected: the kernel power layer would depend upward on tarwin-trace). Deriving endings from object closure (rejected: ordinary release is not a power event and a transferred handle can close long after expiry). Scanning the wake-lock table for terminal states (rejected: cost grows with capacity and can miss or duplicate transitions).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 116, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
