import DocKit

/// Conceptual documentation for eager dependency-closure loading, atomic
/// symbol resolution, batch registration and initializer publication.
@DocPage(title: "Tarwin process closure loading", path: "tarwin/loader/process-closure-loading")
enum TarwinProcessClosureLoadingGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Loading a Tarwin image into a user process is a graph operation, not a sequence of independent dynamic-library operations. Every import is bound eagerly before the importing image can execute, a dependency is installed before every dependent that imports it, and one refusal leaves neither half-linked memory nor half-registered process state. The loader has two forms of the same contract: the recursive `ProcessImageSet.load` walk and the placement-first batch form used when a complete authenticated closure has already been planned.
        """#)

        DocText("Planning is ordering evidence").docHeading(1).tocID("planning")

        DocText(#"""
        Dependency planning consumes authenticated image nodes and canonical, strictly sorted dependency edges. It emits each node exactly once, with every dependency before its dependents. A module already loaded by the process remains in the order as reuse evidence: descendants still depend on its position in the authenticated graph, but the installer must not map, bind, register or initialize that image again. A cycle is not a partial load order because eager binding has no first image of the cycle whose imports can all be satisfied.
        """#)

        DocText(#"""
        The plan is caller-pinned evidence, not heap-owned graph state. Its scratch arrays are exact-size, disjoint extents. This matters in kernel code because an output cursor that overlaps an input edge or node array could rewrite the very graph whose order is being proved. Validation therefore precedes mutation, and invalid input leaves no trusted partial order.
        """#)

        DocText("Placement before resolution").docHeading(1).tocID("placement-before-resolution")

        DocText(#"""
        The batch installer first draws every new image placement. Only then does it resolve symbols once against the process module table. This ordering removes a circular dependency: symbol resolution needs final dependency bases, while ASLR and image placement must not depend on whether linking later succeeds. If resolution or any install is refused, placements, memory mappings, static-TLS reservations, image-cache holds and module reservations are withdrawn in reverse ownership order.
        """#)

        DocText(#"""
        Atomic resolution also prevents a mixed linkage snapshot. No image of the closure is bound against one generation of modules while a later image is bound against another. Existing modules are reused as process state, while newly installed modules must be bound at exactly the base of their own placement. The handle returned by reservation is not interchangeable evidence: later registration checks that the handle is the live binding of the same module name at the same base.
        """#)

        DocText("Memory installation is not process publication").docHeading(1).tocID("publication")

        DocText(#"""
        A successful memory batch leaves bytes written, relocations applied, import slots populated, final protections planned and module bindings present. It still has not published the images as executable process state. Publication is the separate adoption edge: trap-site and unwind tables are registered at final addresses, entries are appended in dependency order and initializer plans are sealed only after every registration succeeds.
        """#)

        DocText(#"""
        `ProcessImageSet.adoptInstalledClosure` is intentionally narrow. It does not open files, draw placements, map memory or close image holds; those are the batch installer's ownership operations. It validates the parallel closure arrays and the planned order, refuses reused steps that carry installation evidence, checks exact module-handle identity, stages registrations and commits entries only as one atomic publication step. A refusal withdraws the registrations made by that edge and commits no entry.
        """#)

        DocText(#"""
        `ProcessImageMemoryInstaller.installAndAdoptLinkClosure` is the production composition edge over those two narrow operations. It proves that the module-record witness is the exact backing of the process's own module table, fills publication record scratch from the validated immutable image evidence, runs the memory batch against that table and then adopts it. If adoption refuses, the composition itself removes the installed images newest first, restores the pre-batch static-TLS layout (including a surplus the unfinished initial load newly reserved), withdraws the eager bindings in reverse dependency order and closes every opened image before returning the publication refusal. On success it clears the caller's module-handle copies because ownership of those live bindings has moved into process entries.
        """#)

        DocText(#"""
        This separation is what keeps failure domains explicit. The memory installer knows how to unmap and return cache holds. The process set knows what counts as visible to trap handling, unwinding, initializer ordering and eventual unload. The composition does not merge those proofs or let one side assume the other succeeded; it sequences their exact evidence and owns only the rollback path between them.
        """#)

        DocText("Initializer visibility").docHeading(1).tocID("initializers")

        DocText(#"""
        An initializer plan remains sealed off until loader writes, relocation sealing and process table registration are complete. Emission then follows process load order, not a global priority sort across unrelated images. Within one image, priority and function-index order are exact wire-validated ordering; across images, dependency order is the ordering guarantee that lets a framework establish state before its dependent runs.
        """#)

        DocText(#"""
        Process-main-thread initializers gate the executable entry edge. The fixed-tag `_tarwin_process_start` landing pad may be published only after every initializer assigned to process startup has been emitted. Late-load initializers belong to the loading thread context and do not retroactively reorder process startup. Reused modules are never initialized a second time.
        """#)

        DocText("Scale and rollback").docHeading(1).tocID("scale")

        DocText(#"""
        The design avoids algorithms whose cost grows with unrelated system state. Planning is linear in nodes plus edges after canonical edge input; module lookup is binary search over the process's sorted module table; registration is insertion into the process's sorted image table; rollback walks only the images this batch touched. Closure size is bounded by caller-pinned storage rather than hidden allocation, so exhaustion is explicit before mutation whenever possible.
        """#)

        DocText(#"""
        Behavioral tests exercise successful adoption in dependency order, reuse of an already loaded module without reinitialization, stale module-handle refusal before registration, capacity refusal before mutation and unload of adopted entries through the ordinary newest-first process teardown. These tests pin ownership and ordering behavior rather than incidental byte constants.
        """#)
    }
}
