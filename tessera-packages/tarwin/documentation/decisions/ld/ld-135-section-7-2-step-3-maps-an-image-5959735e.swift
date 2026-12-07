import DocKit

/// DocKit conversion of `LD-135` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-135 — Section 7.2 step 3 maps an image's segments with their final protections after the…", path: "tarwin/decisions/ld/ld-135-section-7-2-step-3-maps-an-image-5959735e")
enum DecisionLD135Section72Step3Maps5959735E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 7.2 step 3 maps an image's segments with their final protections after the loader's relocation and import writes, and its last paragraph makes per-process data (writable data, relocated data, slots) copy-on-write; the spec does not say what the copy is taken of, nor how the loader's appliers, which write a contiguous reservation-sized buffer indexed by image offset, reach pages that live in memory objects. `TarwinLoaderMemory.ImageInstanceData` holds everything of an instance that is not code once, in a per-instance template object made from the authenticated file (`makeTemplate`, refused unless the file's build-ID note is the identity the instance's code is verified against). Each process gets a copy-on-write clone of the template mapped read-write over the data pages of its protection plan (`attach`, which copies no frame). The loader's writes go through `write`: the writable file-backed bytes are copied from the same file (checked against the template's identity; they are what an unwritten clone holds, so the clone is never read) into a caller-supplied staging buffer, the caller's closure runs the existing appliers over it with the process's base, and only pages whose bytes differ from the file's are written to the clone, so only those become the process's own; the staging buffer is erased before return. `ImageInstanceMapping.sealData` then gives the pages their final protections. `detach` unmaps and destroys the clone through `ImageDataMachine.destroyDataObject`; `discardTemplate` is refused while a process holds a clone. The template is not sealed: it is named only by the image cache's `ImageDataState`, never mapped and never handed out.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Holding the data once per instance and cloning it is what makes an untouched data page one frame for every process, which a per-process copy of the file would not; comparing before writing back keeps pages the loader read but did not change shared. A staging buffer keeps the tested loader core unchanged and independent of how a composition could window object pages into kernel address space. Sealing the template would make the memory manager refuse writes through its clones' shared pages.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2615, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
