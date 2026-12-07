import DocKit

/// DocKit conversion of `ST-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-061 — KernelFileContext (TRFSKernel) runs every namespace and file call to its end inside the…", path: "tarwin/decisions/st/st-061-kernelfilecontext-trfskernel-runs-every-namespace-and-file-57df7e4a")
enum DecisionST061KernelfilecontextTrfskernelRunsEveryNamespaceAnd57DF7E4A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        `KernelFileContext` (`TRFSKernel`) runs every namespace and file call to its end inside the call, holding the mount exclusively (`FileCallMachine.withMount`, a sleeping lock composition owns), and posts the completion before the call returns; the completion is reserved first, so a full port fails the submission (`QuotaExceeded`) with nothing changed. The exception is a conflicting `File.lock`, whose reservation waits in `KernelFileSpace`. Operation errors travel in the completion (subsystem 1): the submission status only reports a bad handle, right, port or argument shape. Choices where LibTessera section 13 and TRFS.md are silent: (1) TRFS.md defines no timestamps and no hidden or immutable bits, so `NodeInfo`, `DirEntry` and `FileInfo` report those fields as zero, `attributes` reports `ENCRYPTED_AT_REST` (section 20.3: every page is encrypted), `allocated` is the size rounded up to 4 KiB, and `Node.setAttributes` completes `Unsupported` rather than pretending to store them; (2) `Node.list` returns whole `DirEntry` records only and completes `OutOfRange` when the buffer holds not even the next one; (3) TRFS has no trash, so `Node.delete` is permanent with or without `Permanent`; (4) `File.sync` flushes the volume for both `Data` and `All`, since one anchor publishes data and metadata together; (5) a `Watch.read` that races another reader of the same Watch returns zero bytes, as there is no `Busy` status for it; (6) a watch event is posted to the watches of the changed directory and to the recursive watches of each directory above it, found through `parent(ofDirectory:in:)`; where a parent is not recorded or the chain is deeper than 64, the mount's recursive watches report an overrun (ST-059) and rescan; a write, resize, allocate, clone or truncating open posts `Modified` to the watches of the file's own node only, because a File capability has no parent; (7) `File.readMemory`/`writeMemory` and scatter I/O answer the bytes transferred when a later piece fails, and the error only when nothing was transferred; (8) `SharedContainer.open` identifiers longer than 64 bytes name no container (`NotFound`); which containers exist and who is entitled is the Namespace service's answer through `FileCallMachine.sharedContainer`, as is `Node.displayPath` (`Unsupported` when the service gave the kernel no path). `mintRoot` is the kernel-internal operation behind the Namespace service's minting: it requires a handle to the registered `Namespace` resource.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2530, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
