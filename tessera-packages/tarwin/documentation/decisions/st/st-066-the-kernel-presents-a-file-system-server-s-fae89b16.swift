import DocKit

/// DocKit conversion of `ST-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-066 — The kernel presents a file-system server's volume as Node, File and Watch objects…", path: "tarwin/decisions/st/st-066-the-kernel-presents-a-file-system-server-s-fae89b16")
enum DecisionST066TheKernelPresentsAFileSystemFAE89B16 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel presents a file-system server's volume as `Node`, `File` and `Watch` objects through `ServerVolume` (`trfs/Sources/TRFS/ServerVolume.swift`) and `TRFSKernel`'s `withServer` route. (a) One request at a time under the mount's lock: grant the two stages, submit, wake, wait, retire, revoke; a server that goes away or breaks the protocol ends the volume and every later call answers as a stale mount. (b) Rights are `TrfsNamespace`'s own rules, checked before the server is asked; a single name looked up without Traverse does not follow a link. (c) A server `File` carries no Map right. (d) A recursive delete of a non-empty directory, an exchange rename, a rename onto or of a directory over another, `Node.setAttributes`, `File.allocate` and `File.clone` answer unsupported; a non-recursive delete of a non-empty directory answers the new file code 42 (not empty). (e) An append travels as append requests of at most the stage size each, issued back to back while the mount's lock is held. (f) A recursive watch on a server volume is told to rescan after a change; the wire's `watch` operation is not asked. (g) The input stage is zeroed after a write.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 20.5 requires the same capability semantics as TRFS but A.5 has no recursive remove, exchange, attribute-set shape, allocation or clone, and names no parent in a change; reusing the TRFS rules is the only way to make the semantics the same rather than similar. A synchronous engine keeps the server from ever holding a stage outside one request and needs no allocation. No pager exists for server data, so Map would promise what cannot be delivered. Holding the lock across an append's requests keeps another caller's write from landing between them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2552, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
