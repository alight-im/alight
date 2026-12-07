import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/tarwin-loader/hosted/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "Hosted image loading", path: "tarwin/validation/hosted-image-loading")
enum HostedImageLoadingValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Add the package at `hosted/TarwinLoaderHosted` to the hosted kernel. The
        kernel supplies the authenticated image policy to `HostedVerifiedImage.admit`
        and its import, PAC, runtime, dispatch, feature, GPU and TLS bindings to
        `HostedImageLoader.load`. The verifier and loader read the same copied ELF
        snapshot. Authorization is required before placement or any Mach mapping.

        Keep one `HostedImageCache` per running kernel and one
        `HostedImageLoader` per task. The loader chooses uniformly across aligned
        free placements in the task's reserved 64 GiB window. That window alone
        offers at most 22 bits of 16 KiB page placement entropy; meeting a 28-bit
        absolute-address requirement additionally depends on the task-host
        reservation policy. Before sealing, the caller passes the admitted
        `trapRVAs` for each text segment to H2's rewriter. Only listed AArch64
        `svc #0` sites become eligible for syscalls; diagnostic BRK entries do
        not. The rewrite receives the guest veneer address and returns `text`,
        `veneers`, and `siteMap`. The loader maps the text and veneers RX in
        the same transaction, then returns the absolute veneer-PC-to-original-PC
        map for that process. Keep guest threads stopped until the map is enrolled.
        Different rewritten bytes never alias a cached right.

        For an executable with dependencies, call `loadGroup` with the admitted
        images in dependency-resolver order. The resolver gets the source image
        index and every image base before any mappings are installed, so it can
        bind against dependencies placed by that same transaction. The caller
        supplies dependency selection, RIDL matching, dispatch-member selection and
        per-process pointer signing. DISPATCH64 data fields are part of that input:
        the resolver receives `.dispatchFields` immediately after the dispatch table
        and must select the same virtual address for every field as for the dispatch
        slot the field references. On AArch64 each destination is signed separately;
        the signed slot word is never copied into a field. The group is returned in
        input order only after the batch maps.

        Admission validates the optional `.tirinit` table against the same immutable
        snapshot: a malformed table (wrong order, a zero or mismatched type tag, an
        entry that is not a tagged local landing pad of the image) refuses the
        image. `HostedVerifiedImage.initializers` carries the canonical
        `(priority, function index)` sequence copied out of the signed bytes, and
        each `HostedLoadedImage.initializers` gives the same records at their final
        virtual addresses once the batch is mapped: relocation writes, RELRO sealing
        and trap rewriting are complete before any initializer exists there, and a
        rolled-back load hands none out. The group invocation sequence is the
        concatenation in input order, dependencies first. The kernel runs it on the
        process main thread for a process image or on the loading thread for an
        image loaded later, with the checked indirect call each record's type tag
        requires; the loader does neither.

        The task command transport is `HostedTaskCommandMappings`. Its exchange
        closure sends the frozen H2 command and the optional capability, waiting
        for its matching reply. A transport failure with unknown outcome must
        invalidate the task before any address is reused. Before spawning a task,
        Tarwind can create a process-bound exception right with
        `makeExceptionSendRight(process:pager:)` and pass it to H2's spawner.
        The pager calls the process's `HostedAddressSpace.resumeAfterFileFault`
        for data page-ins and returns nil for other exceptions. Bind the address
        space after check-in and before resuming any guest thread. The fault reader
        must be bound to one authenticated immutable TRFS version. For jetsam the
        kernel feeds H1's `HostPressureLevel` to `HostedJetsam`, supplies reclamation
        and terminates/records events on its authoritative process state.

        The loader exposes the authenticated ELF TLS template and placement data;
        the kernel supplies thread-local storage and passes the TCB address in H2's
        `createThread`. H2's protocol uses the gate-page TCB path, not TPIDR_EL0.

        Run `swift test --package-path hosted/TarwinLoaderHosted` from
        `tarwin-loader` on an Apple silicon Mac.
        Run `swift test --package-path hosted/integration` to test the loader with
        H2's LibTessera trap rewriter. This test package is separate so that the
        kernel can depend on the loader without importing LibTessera's package graph.
        Run `swift test --package-path ../tarwin-mm/hosted/TarwinMMHosted` for the
        hosted memory suite.
        Run `swift test --package-path ../tarwin-mm/hosted/Integration` from the
        same directory to check a Tarwind-mounted TRFS page-in and guest resume
        through H1's exception pager and the H2 task host.
        """#)

        DocText("Signed guest fixtures").docHeading(1).tocID("signed-guest-fixtures")

        DocMarkdown(#"""
        Use the [native image contract](../IMAGE-WIRE.md), not Mach-O or a
        `.tirpkg` SDK archive. An AArch64 app fixture needs a finalized Tarwin
        `aarch64.base` ELF with the `app/executable` profile and a TSG1 signature
        accepted by the kernel's installed trust policy. The grant list is signed
        ELF note 3; the application identifier is supplied by launch policy, not
        that note or the file name. See [Tarwin](../../../tessera/roadmap/Tarwin.md)
        §§9.5, 11.2 and 25.4 for grants and the startup ABI: `_tarwin_process_start`
        takes one child-local bootstrap-channel handle.

        `HostedVerifiedImage.admit` delegates authorization to the caller; it
        does not provide a test signer or enroll trust roots. The disposable
        signer in [SIGN-FIXTURE.md](../SIGN-FIXTURE.md) supports QEMU and W1 system
        fixtures, not an app-profile I/O fixture. Use a compiler/linker that emits
        the native image contract and the matching guest LibTessera SDK; the
        unsigned inspector described in that contract checks structure, not
        authorization.
        """#)

        DocText("Page-in against protected records").docHeading(1).tocID("page-in-against-protected-records")

        DocMarkdown(#"""
        `hosted/TarwinLoaderProtected` pages signed code in against the kernel's
        protected code-signing records (`HostedProtectedData` of
        `tarwin-security/hosted`). Name an admitted image with
        `nameImage(_:train:)`, call `markExecutable` once its relocated data is
        read-only, `pageIn` for every code page a fault brings in, and `unload`
        when the last mapping is gone. `pageIn` must run on a thread that executes
        for a CPU of the hosted machine.
        The rules are those of `../loader-kernel` (`TarwinLoaderKernel`), which
        implements them for any machine; this package forwards to it (decision
        LD-125).

        `HostedImageLoader(space:cache:codeSigning:)` does this for the images it
        loads (decision LD-124). Give it the kernel's `HostedProtectedData` and the
        running train in a `HostedCodeSigning`, and call its loads on a thread that
        executes for a CPU of the machine:

        - An image is one instance in the records per cache, shared by every task
          that loads it; `HostedLoadedImage.codeSigning` names it.
        - The executable bytes a task maps are only the ones `pageIn` prepared, from
          the snapshot that was authorized. A page that no longer hashes into the
          signed tree marks the instance invalid and the load throws
          `codeSignatureInvalid` with nothing mapped; an image whose build
          identifier is not the digest of its bytes is `notSigned`; a full table or
          a refused store is `codeSigningUnavailable`.
        - The instance stays in the records until every loader that mapped it has
          been closed (`close()`, or the loader's deinitialization). An instance
          marked invalid is not handed to another task; loading the image again
          names a new one.

        `HostedImageLoader(space:cache:)` loads without the records.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
