import DocKit

/// DocKit conversion of `IP-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-086 — A synchronous service message carries its original user payload address in…", path: "tarwin/decisions/ip/ip-086-a-synchronous-service-message-carries-its-original-user-40e45f7b")
enum DecisionIP086ASynchronousServiceMessageCarriesIts40E45F7B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A synchronous service message carries its original user payload address in `ServiceMessage.copyOnWriteAddress` alongside the immutable captured bytes. Every channel-path send of a service request or reply — the queued request fallback, a queued reply, and a direct-call reply too large for the register path — goes through `ChannelPair.sendServiceMessage`, which chooses §16.1 copy-on-write capture when that address is page-aligned and at least 16 KiB and the ordinary one-copy write otherwise. `KernelServiceContext` threads its memory-manager transfer owner through `Channel.call`, `Service.receive`, `Service.reply` and the fused reply-and-receive path; compatibility forms use a zero-page owner and therefore keep the former copy behavior.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §16.1 says a large page-aligned channel message moves copy-on-write, while §16.4 says a larger service message uses the channel path. The direct small-message path still needs immutable bytes in registers or the per-thread area, but the channel fallback needs the user address to capture pages rather than copy them again; carrying both representations in the kernel-private message keeps handle validation, transaction validation and direct delivery exactly unchanged. The transfer owner remains behind the channel boundary, so tarwin-ipc does not depend on tarwin-mm and compositions without memory snapshots retain a total implementation. `BlockingChannelCallTests.testQueuedLargeAlignedCallAndReplyUseCopyOnWriteSnapshots` and `.testLargeAlignedReplyToADirectCallUsesCopyOnWriteSnapshot` prove capture, snapshot contents, exact release and ordinary completion for both directions.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2696, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
