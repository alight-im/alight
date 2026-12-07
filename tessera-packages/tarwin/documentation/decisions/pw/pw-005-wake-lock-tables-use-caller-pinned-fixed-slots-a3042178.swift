import DocKit

/// DocKit conversion of `PW-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-005 — Wake-lock tables use caller-pinned fixed slots rather than kernel-allocated growable collections.", path: "tarwin/decisions/pw/pw-005-wake-lock-tables-use-caller-pinned-fixed-slots-a3042178")
enum DecisionPW005WakeLockTablesUseCallerPinnedA3042178 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Wake-lock tables use caller-pinned fixed slots rather than kernel-allocated growable collections. A handle packs a per-slot generation and slot index; release/revoke validate both directly, and a slot whose generation would overflow is permanently retired rather than reused. Finite-deadline active locks also occupy an intrusive fixed-storage min-heap, so expiry cost is proportional to due work and `nextExpiry` is direct; a count of system-scoped active locks makes system-sleep admission constant time. Active assertions form an intrusive list for complete who-holds-what snapshots; it walks neither empty slots nor terminal objects merely retained by handles. There is no process-teardown scan in this table because object destruction is exactly the object layer's final-close callback, even when handles crossed processes. Device/subsystem scopes form intrusive chains in a caller-pinned power-of-two hash bucket table sized with the lock table, so an exact slot-power query visits only that bucket rather than unrelated locks or empty slots.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2 requires attributed visible WakeLocks but does not specify storage. Kernel rules require caller-allocated collections and bounded work; generationed fixed slots give constant-time hot-path validation without implicit allocation or handle aliasing, while the separate indexes keep timer, admission, device-transition, audit and final-close cost independent of empty-table capacity, terminal retained handles and completed-history length.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1099, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
