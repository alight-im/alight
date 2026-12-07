import DocKit

/// Conceptual documentation for eager dependency-closure loading, atomic
/// symbol resolution, batch registration and initializer publication.
@DocPage(title: "Tarwin process closure loading", path: "tarwin/loader/process-closure-loading")
enum TarwinProcessClosureLoadingGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Loading a Tarwin image into a user process is a graph operation, not a sequence of independent dynamic-library operations. Every import is bound eagerly before the importing image can execute, a dependency is installed before every dependent that imports it, and one refusal leaves neither half-linked memory nor half-registered process state. The loader has two forms of the same contract: the recursive `ProcessImageSet.load` walk and the placement-first batch form used when a complete authenticated closure has already been planned.
        """#)

        DocText("Catalog and trust indexes are pinned owners").docHeading(1).tocID("catalog-trust-ownership")

        DocText(#"""
        Framework reuse begins before a closure is planned: the image catalog remembers which installed module is admitted, being judged, refused or idle, and the trust store remembers which root certificate has which signer class. Both are fixed-memory hash indexes rather than allocating containers. Construction proves each index's record backing disjoint from its bucket backing before the first initialization write, and trust-state construction proves the immutable feature, entitlement and revocation inputs outside the trust index's writable backing. Insertion or enrolment also proves that the immutable name, image-file or certificate bytes being borrowed lie outside both mutable extents; because trust enrolment and catalog invalidation are one epoch edge, root bytes must be outside the catalog index as well as the trust index. Boot-root enrolment goes further because its copy is itself a write: the pinned destination must be disjoint from the handoff source, the trust index and the catalog index before the first copied byte. Otherwise the write that records the borrow could rewrite the bytes it has just measured, turning ownership evidence into self-modifying input.
        """#)

        DocText("The kernel owns one shared loading state").docHeading(1).tocID("kernel-owned-state")

        DocText(#"""
        `KernelImageLoadState` is the production owner behind a process's `CatalogImageProvider`. It joins the three authorities that must never be assembled independently by a process: the kernel trust state, the train's framework catalog and the per-train image-instance cache. A kernel composition creates those authorities at stable pinned addresses and keeps them there for as long as any provider, catalog hold or cached image exists. `KernelImageLoadState` is then a lightweight handle to that kernel-owned memory: copying the handle for each process copies no authority and performs no hidden allocation. Process providers receive the same `ImageLoadKernel` surface, but they do not choose the trust roots, revocation bytes, finalization evidence or running train used by a judgement.
        """#)

        DocText(#"""
        The composition's locking contract is part of admission. A trust mutation takes the trust-exclusive lock and then the catalog lock, mutates trust and advances the catalog epoch in that one serialized edge, and releases the locks in reverse order. A shared or executable judgement takes only the shared trust lock and uses the kernel's compile-service finalization evidence supplied when the state was created. Catalog installation, withdrawal and idle reclamation take the catalog lock alone; instance acquisition and release take the cache lock and use the running train already recorded in trust. This makes an answer either wholly before or wholly after a trust edge, without stopping independent image judgements behind catalog insertion. Diagnostic snapshots are not lock-free reads of mutable counters: they take trust-shared, catalog and cache exclusion in that same one-way order, so observability cannot tear an epoch, root count, catalog count or cache-hold count across a lifecycle edge.
        """#)

        DocText(#"""
        Boot-root enrolment is deliberately different from pinned-root enrolment. Bytes arriving in boot-chain transport memory are copied into kernel memory obtained through the platform's pinned allocator, the copy is enrolled, and a failed enrolment frees the copy in the same operation. The copy's ownership is exact rather than permanent leakage: successful withdrawal removes the root and returns that copy through the same allocator inside the trust/catalog edge, while externally pinned certificate memory is never freed. Mutating the transport afterwards cannot rewrite the trust store. Framework file/name, revocation and certificate input is likewise refused before the lifecycle edge if it overlaps any trust, catalog or cache object shell, so the mutation that consumes it cannot invalidate the immutable evidence being recorded or compared. The catalog itself remains in the kernel composition's pinned storage because `ImageLoadKernel.lockCatalog` lends a mutable catalog pointer for one locked operation; the pointer is that stable catalog, not a temporary pointer escaped from a movable Swift value.
        """#)

        DocText("Planning is ordering evidence").docHeading(1).tocID("planning")

        DocText(#"""
        Dependency planning consumes authenticated image nodes and canonical, strictly sorted dependency edges. It emits each node exactly once, with every dependency before its dependents. A module already loaded by the process remains in the order as reuse evidence: descendants still depend on its position in the authenticated graph, but the installer must not map, bind, register or initialize that image again. A cycle is not a partial load order because eager binding has no first image of the cycle whose imports can all be satisfied.
        """#)

        DocText(#"""
        The plan is caller-pinned evidence, not heap-owned graph state. Its scratch arrays are exact-size, disjoint extents. This matters in kernel code because an output cursor that overlaps an input edge or node array could rewrite the very graph whose order is being proved. Validation therefore precedes mutation, and invalid input leaves no trusted partial order.
        """#)

        DocText("Closure discovery opens each module once").docHeading(1).tocID("closure-discovery")

        DocText(#"""
        `ProcessImageMemoryInstaller.discoverLinkClosure` is the acquisition half of closure loading. Starting from an image the caller has already opened and judged, it walks authenticated `.tirload` import records transitively. Every distinct nonempty module name is looked up in a caller-pinned hash table, so repeated imports of the same framework neither reopen it nor rescan candidate lists. An absent module is opened through the catalog provider exactly once and keeps its provider resources, image-cache hold and whole-image linkage proof until the batch installer consumes them.
        """#)

        DocText(#"""
        A module already committed in the process is different evidence. Discovery does not trust a name match as permission to skip loading: the module table's inverse process-entry evidence must name an installed open image of the same process, and that image must carry the same catalog linkage proof shape as a newly opened module. Discovery copies that proof into a reuse node; the batch plan can therefore preserve dependency position while the memory installer's final slot is `-1`, preventing a second placement, binding, registration, initialization or close.
        """#)

        DocText(#"""
        Discovery output is strictly module-name ordered in pinned storage by an in-place heap sort, with parallel `LinkClosureImage`, installer slot, planner node and flat import-start arrays shaped for `planModuleDependencyOrder`, `resolveLinkClosure` and `installAndAdoptLinkClosure`. Export indexes and bases in the shaped images are deliberately placeholders: the memory installer replaces them with the opened instances' exact indexes and placements immediately before atomic resolution. Discovery storage is proved pairwise disjoint before use, and failure closes only the images discovery itself opened. The caller's root stays open because ownership of it was never transferred to discovery.
        """#)

        DocText("Placement before resolution").docHeading(1).tocID("placement-before-resolution")

        DocText(#"""
        The batch installer first draws every new image placement. Only then does it resolve symbols once against the process module table. This ordering removes a circular dependency: symbol resolution needs final dependency bases, while ASLR and image placement must not depend on whether linking later succeeds. Placement is itself a write to the process's reservation table, so the catalog provider first proves that table disjoint from the opened image's file, export index, page index, staging, binder, protection-plan and process-record memory. If resolution or any install is refused, placements, memory mappings, static-TLS reservations, image-cache holds and module reservations are withdrawn in reverse ownership order.
        """#)

        DocText(#"""
        Atomic resolution also prevents a mixed linkage snapshot. No image of the closure is bound against one generation of modules while a later image is bound against another. Existing modules are reused as process state, while newly installed modules must be bound at exactly the base of their own placement. The handle returned by reservation is not interchangeable evidence: later registration checks that the handle is the live binding of the same module name at the same base. A reuse step is likewise reproved at adoption through the module table's inverse process-entry evidence: its module must already be a committed image of the process, never merely named by the plan or bound by an unadopted batch.
        """#)

        DocText("Memory installation is not process publication").docHeading(1).tocID("publication")

        DocText(#"""
        A successful memory batch leaves bytes written, relocations applied, import slots populated, final protections planned and module bindings present. It still has not published the images as executable process state. Publication is the separate adoption edge: trap-site and unwind tables are registered at final addresses, entries are appended in dependency order and initializer plans are sealed only after every registration succeeds.
        """#)

        DocText(#"""
        `ProcessImageSet.adoptInstalledClosure` is intentionally narrow. It does not open files, draw placements, map memory or close image holds; those are the batch installer's ownership operations. It validates the parallel closure arrays and the planned order, refuses reused steps that carry installation evidence or name a module not committed as a process image, checks exact module-handle identity, stages registrations and commits entries only as one atomic publication step. A refusal withdraws the registrations made by that edge and commits no entry.
        """#)

        DocText(#"""
        `ProcessImageMemoryInstaller.installAndAdoptLinkClosure` is the production composition edge over those two narrow operations. It proves that the module-record witness is the exact backing of the process's own module table, fills publication record scratch from the validated immutable image evidence, runs the memory batch against that table and then adopts it. If adoption refuses, the composition itself removes the installed images newest first, restores the pre-batch static-TLS layout (including a surplus the unfinished initial load newly reserved), withdraws the eager bindings in reverse dependency order and closes every opened image before returning the publication refusal. On success it clears the caller's module-handle copies because ownership of those live bindings has moved into process entries.
        """#)

        DocText("The complete closure operation").docHeading(1).tocID("complete-operation")

        DocText(#"""
        `loadLinkClosure` sequences acquisition, ordering, memory installation and publication as the production closure operation. It begins with one already open and judged root, discovers every missing transitive framework exactly once, extracts canonical dependency edges with `planModuleDependencyOrder`, reuses discovery's flat import-start table as resolution output shape, and then invokes the batch publication edge under the installer's current initializer context. The kernel still pins every array explicitly through `LinkClosureLoadStorage`; composition does not introduce hidden allocation or resize policy. Edge storage and flat import-word storage have explicit capacities, and exhaustion is a closure refusal rather than a partial load.
        """#)

        DocText(#"""
        Ownership across the composed edge is exact. Before batch ownership transfer, a discovery, planning or malformed-storage refusal closes only the images discovery opened and leaves the caller's root open. Once the well-formed batch is accepted, every non-reuse image including that root is owned by the batch: install or adoption rollback closes each one exactly once, and success transfers them to ordinary process teardown. This distinction prevents the two opposite leaks of a graph loader — abandoning frameworks opened before a cycle is known, and closing the caller's root twice when an operation refuses before adopting it.
        """#)

        DocText(#"""
        This separation is what keeps failure domains explicit. The memory installer knows how to unmap and return cache holds. The process set knows what counts as visible to trap handling, unwinding, initializer ordering and eventual unload. Its entry, walk, module and registration arrays are themselves separate pinned owners: construction proves all four disjoint before initializing the first one, so overlapping storage cannot even become process-image state. The composition does not merge those proofs or let one side assume the other succeeded; it sequences their exact evidence and owns only the rollback path between them.
        """#)

        DocText("One process object owns the load").docHeading(1).tocID("process-image-loader")

        DocText(#"""
        `ProcessImageLoader` is the process-lifetime composition a kernel object holds. It pairs the `ProcessImageSet` that represents visible images with the `ProcessImageMemoryInstaller` that owns their open resources, cache holds, placements, memory writes and TLS layout mutations. Construction is failable rather than half-valid: the installer's slots, static-TLS layout and page frame must be pairwise disjoint, and each must also be outside the process table's entry, frame, module-record and registration backing. The provider's persistent mutable storage is part of that same boundary: in the production catalog provider the image-placement table is proved disjoint from all seven installer/process-table extents before the composition exists, because a later placement insertion or withdrawal writes through it. Those extents are all caller-pinned; the composition performs no hidden allocation and stores no independently resized collection.
        """#)

        DocText(#"""
        The composition's `startExecutable` is the process-creation root load. The provider judges executable bytes and pins their resources, the installer adopts that root with its entitlement-owner evidence, and the complete closure operation discovers, orders, installs and publishes the executable with every required framework as one edge. `loadFrameworkClosure` is the corresponding later root load for the loading thread, and publication is not its successful end: the same edge immediately drives every loading-thread initializer made runnable by the closure, after any older pending initializer that process load order places first. Its `.published` result therefore means initialized process state, not merely mapped and registered memory. Initial-thread preparation, the loading-thread initializer transition and teardown are invoked through the same object, so they cannot accidentally receive a process-image set different from the one whose bindings and registrations the installer made.
        """#)

        DocText(#"""
        Atomicity includes the acquisition edge. Lower-level `loadLinkClosure` deliberately leaves a caller-owned root open when discovery or planning refuses before batch ownership transfer. `ProcessImageLoader` is itself that opener, so leaving the root open would be a half-started process image rather than caller input. It closes exactly that root on pre-transfer refusal. After batch ownership transfer it does not close anything itself: install and adoption rollback already own the root and every discovery-opened framework exactly once. This preserves the lower operation's ownership distinction while giving process creation a single visible result — published closure or nothing.
        """#)

        DocText("Initializer visibility").docHeading(1).tocID("initializers")

        DocText(#"""
        An initializer plan remains sealed off until loader writes, relocation sealing and process table registration are complete. Emission then follows process load order, not a global priority sort across unrelated images. Within one image, priority and function-index order are exact wire-validated ordering; across images, dependency order is the ordering guarantee that lets a framework establish state before its dependent runs.
        """#)

        DocText(#"""
        Process-main-thread initializers gate the executable entry edge. The fixed-tag `_tarwin_process_start` landing pad may be published only after every initializer assigned to process startup has been emitted. Late-load initializers belong to the loading thread context and do not retroactively reorder process startup. The late framework edge refuses to run while the installer still assigns new initializers to process startup, because choosing the framework edge must never silently relabel startup user code. A checked invocation refusal is exact continuation state: nothing of the initializer ran, the same signed record remains first, and `runLoadingThreadInitializers` resumes it rather than reloading the module or skipping to a later priority. Reused modules are never initialized a second time.
        """#)

        DocText("Scale and rollback").docHeading(1).tocID("scale")

        DocText(#"""
        The design avoids algorithms whose cost grows with unrelated system state. Planning is linear in nodes plus edges after canonical edge input; module lookup and reuse-entry evidence are binary searches over the process's sorted module table; registration is insertion into the process's sorted image table; rollback walks only the images this batch touched. Initializer draining decodes and consumes each signed record once, never restarting at the first image after every invocation. Closure size is bounded by caller-pinned storage rather than hidden allocation, so exhaustion is explicit before mutation whenever possible.
        """#)

        DocText(#"""
        Behavioral tests exercise successful adoption in dependency order, reuse of an already loaded module without reinitialization across both recursive and batch publication, refusal of overlapping process-image, catalog or trust-index storage before its first write, refusal of borrowed catalog, certificate or revocation-update bytes overlapping those mutable indexes or any kernel authority shell, refusal of opened import records or module names overlapping any pinned process table, refusal of module names or export-index storage overlapping the process module table, refusal of initializer, export or trap evidence overlapping any pinned process table, refusal of process-registration records overlapping the signed bytes retained for trap lookup, refusal of placement-table storage overlapping opened-image memory before an address-space reservation, refusal of a reuse step whose module is absent or merely bound by an unadopted batch, stale module-handle refusal before registration, capacity refusal before mutation and unload of adopted entries through the ordinary newest-first process teardown. Resolution and rollback tests prove that the module-record witness is the exact backing of the process table: foreign storage or a prefix of the backing neither binds nor withdraws a module, and the raw memory batch refuses it before placement. Complete-operation tests publish an executable and its two frameworks through one discover-plan-install-publish edge and prove that a dependency cycle closes only the frameworks discovery opened while the caller's executable root remains owned by the caller. Process-composition tests then prove the kernel-held owner itself: `ProcessImageLoader.startExecutable` publishes the executable and frameworks as one process-visible closure, `loadFrameworkClosure` publishes a late TLS-capable framework closure under loading-thread context with existing-thread TLS initialization for every image, invokes signed initializer entries in dependency order before reporting completion, preserves and retries the exact first initializer after a false-before-entry invocation refusal, refuses the late edge while startup context is still active, and a missing transitive import before batch ownership transfer closes the root the composition opened and leaves neither visible entries nor open installer images. A wide-closure benchmark and a large loading-thread initializer-drain benchmark bound those operations to work proportional to their own closure or initializer count. These tests pin ownership, ordering and scaling behavior rather than incidental byte constants.
        """#)
    }
}
