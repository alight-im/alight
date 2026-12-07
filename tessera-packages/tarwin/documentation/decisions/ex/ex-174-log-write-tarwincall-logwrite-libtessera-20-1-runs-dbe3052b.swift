import DocKit

/// DocKit conversion of `EX-174` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-174 — Log.write (TarwinCall.logWrite, LibTessera 20.1) runs over the native call machine in…", path: "tarwin/decisions/ex/ex-174-log-write-tarwincall-logwrite-libtessera-20-1-runs-dbe3052b")
enum DecisionEX174LogWriteTarwincallLogwriteLibtessera20DBE3052B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Log.write` (`TarwinCall.logWrite`, LibTessera 20.1) runs over the native call machine in the nested package `tarwin-syscall/diagnostics` (`TarwinDiagnosticsKernel`): `KernelDiagnosticsContext` conforms to `LogCallContext` over a `DiagnosticsMachine`. The spec says entries are "ring-buffered by the system logger" and gives no layout. The kernel's end is one region of whole pages the logger service maps (`KernelDiagnosticsSpace.logRegion`, layout in `UserLogLayout`): a directory page and one byte ring per CPU, a power of two from 32 KiB to 1 GiB. A record is variable-length (48-byte header, then subsystem, category, message, padded to 8 bytes) and carries what the caller cannot choose: `Monotonic` time, the koid of the calling process and thread, and the ring's sequence number. A call writes the ring of the CPU it runs on inside the machine's critical section, so the rings take no lock. A full ring drops its oldest records (EX-017): `oldest` is published before their bytes are overwritten and `head` after the new record's, and a reader re-reads `oldest` after copying to discard a torn copy; the gap in `sequence` is what it lost. The kernel keeps its own positions and believes a length read back from the ring only when it is a record length inside the published bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A kernel log record (section 28.1) holds 256 bytes and never overwrites; `Log.write` messages reach 4 KiB and must never fail. Per-CPU rings keep a hot path free of a shared lock and of cross-CPU waiting.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 964, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
