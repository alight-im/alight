import DocKit

/// DocKit conversion of `IP-090` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-090 — The synchronous message area of a thread is bytes 64 through 223 of the zeroed…", path: "tarwin/decisions/ip/ip-090-the-synchronous-message-area-of-a-thread-is-7db0a9dc")
enum DecisionIP090TheSynchronousMessageAreaOfA7DB0A9DC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The synchronous message area of a thread is bytes 64 through 223 of the zeroed thread-control-block page that the fused `Thread.spawn` already gives it: 128 payload bytes at offset 64 followed by four handle names at offset 192. `KernelServiceAreaLayout` records the layout and `KernelServiceAreas` now takes byte and name strides, so a kernel that pins each control page for the thread's lifetime and maps those pages consecutively in a kernel window passes a page stride and writes directly into the receiving process's memory. Handle grants themselves remain in kernel transit slots and are installed by the receiving thread. The compact contiguous layout remains available to kernels and tests that have not composed control pages.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §16.4 rule 3 requires messages of up to 128 bytes and four handles to travel in a per-thread message area with no copy through kernel buffers, but does not say where that area is. The control page is the only per-thread user memory the kernel itself creates, and EX-167 already reserves a full page for a 64-byte control block. Placing the area there adds no allocation or system call, keeps it private to the thread and lets the kernel write the receiver's own memory during a direct switch. Handles are not user memory because they are not names yet: they are object references in transit until installed in the receiver's table (IP-080).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2757, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
