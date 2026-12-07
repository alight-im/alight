import DocKit

/// DocKit conversion of `LT-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-013 — Thread.spawn on Tarwin is composed in LibTessera from Memory.reserve, Memory.create…", path: "tarwin/decisions/lt/lt-013-thread-spawn-on-tarwin-is-composed-in-libtessera-b91403b3")
enum DecisionLT013ThreadSpawnOnTarwinIsComposedB91403B3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Thread.spawn` on Tarwin is composed in LibTessera from `Memory.reserve`, `Memory.create`, two fixed `Memory.map` calls and the train-private `Thread.create` and `Thread.start`. One reservation holds, from the bottom: the guard (at least 64 KiB, never mapped), the stack, one unmapped page, then the thread record, the static TLS blocks with their 64 KiB surplus and the 64-byte control block (TVISA §19). Name and QoS are set while the thread is still suspended; any failure kills the unstarted thread and unmaps the reservation. The fused index call stays available as `threadSpawnInKernel` for threads that use no TLS.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §11.3 and LibTessera.md §7.1 make LibTessera own the stack, guard and TLS; EX-122 gives the calls. The unmapped page keeps a stack underflow or an overrun of the TLS area from reaching the other.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2185, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
