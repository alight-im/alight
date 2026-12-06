import DocKit

/// Conceptual documentation for the exact edge at which a loaded Tarwin
/// process becomes runnable: static TLS, initializers and the startup entry.
@DocPage(title: "Tarwin process startup", path: "tarwin/loader/process-startup")
enum TarwinProcessStartupGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Process startup is not the same event as image loading. Loading proves and writes bytes; startup is the first edge at which user-controlled control flow may exist. Tarwin therefore separates four kinds of evidence that must all be exact before `_tarwin_process_start` is published: the main thread's thread-pointer area and descending stack must already exist, every process-main-thread initializer must have run in loader order, and the executable entry must be the signed fixed-tag local landing pad named by the startup ABI.
        """#)

        DocText("The thread-pointer area precedes user code").docHeading(1).tocID("thread-pointer-area")

        DocText(#"""
        TVISA code may read its thread pointer from its first instruction. The main thread cannot therefore bootstrap its own control block in user code, as later threads can through LibTessera. The loader-memory layer builds the initial thread control block and static TLS area as one anonymous memory object, copies every initial image's template from the process's relocated image data, writes the control block's self pointer, and only then maps the object read-write and non-executable with guard pages on both sides. The initial image count is frozen when the late-load surplus is published, so an image loaded later can never be retroactively copied into the initial area.
        """#)

        DocText(#"""
        This ordering is security-relevant rather than ceremonial. A thread-local template may contain relocated pointers, so copying from the signed file would copy pre-relocation values. Copying from the process's written image data preserves the exact values the binding installer produced, while the protection proof refuses to source a template from executable or unwritten data. Scratch is zeroed after use because relocated pointers are process-local address evidence.
        """#)

        DocText("The initial stack is memory evidence").docHeading(1).tocID("initial-stack")

        DocText(#"""
        Initializers run on the process main thread, so they cannot be invoked before that thread has a stack. `ProcessMainThreadStack` creates one anonymous zero-filled object for the exact requested size (or the system default when the request is zero), rounds the size to whole user pages, and maps it read-write and non-executable with Tarwin's minimum 64 KiB inaccessible guard immediately below it. There is no accessible guard page inside the stack interval: `[stack.lowerBound, stack.upperBound)` is exactly the committed descending stack, and the initial stack pointer is its upper bound.
        """#)

        DocText(#"""
        The placement base remains caller evidence because random user-address placement belongs to the section 13.9 memory owner. The stack operation nevertheless owns exact object lifetime: a refused layout, collision or mapping failure leaves neither object nor mapping, repeated preparation recognizes the same record rather than making a second stack, and teardown unmaps, revokes translations and destroys the anonymous object before erasing the record.
        """#)

        DocText("Initializers are invoked, not merely enumerated").docHeading(1).tocID("initializers")

        DocText(#"""
        A `.tirinit` plan is immutable signed evidence. Parsing proves canonical `(priority, function index)` order and proves every record's target as an aligned local function entry with the matching type tag and architecture landing pad. Loader writes, RELRO sealing and trap or unwind registration finish before the plan is sealed for execution. Only after that edge may `ProcessImageSet` expose final process addresses.
        """#)

        DocText(#"""
        `runInitializers(on:invoke:)` is the reusable execution edge. It peeks one exact initializer, asks the thread machine to invoke that address and tag, and consumes the record only after successful invocation. If the thread machine cannot arrange the call before user code begins, it answers false and the record remains first; nothing is silently skipped. If user code faults after invocation begins, that is process termination evidence rather than a loader retry. This two-phase rule keeps resource refusal separate from partial user execution.
        """#)

        DocText(#"""
        Ordering is deliberately not a global priority sort. Images run in process dependency order, so a framework establishes state before its dependents. Records run by priority only inside one image, exactly as their signed wire order requires. An initializer belonging to the other thread context produces `.waiting`; startup must not skip it, because doing so would make later initialization observe a process whose earlier invariant was never established.
        """#)

        DocText("The startup entry is signed ABI evidence").docHeading(1).tocID("startup-entry")

        DocText(#"""
        `_tarwin_process_start` has the fixed type tag `TarwinProcessEntry.typeTag`. `validUserProcessEntry` proves that the ELF entry is aligned, points to that tag inside an executable segment and begins with the architecture's required landing pad. A merely executable address is not enough: without the fixed tag, the checked entry mechanism cannot distinguish the startup ABI from arbitrary code in the same image.
        """#)

        DocText(#"""
        Production launch validation performs this proof against the immutable authenticated file before the first mapping, cache attachment or entitlement write. The final protection plan is still checked for the entry page because structural signed evidence and final memory permissions are different facts: one says what the image means, the other says what this process may execute. Refusing either edge leaves no partial process, image-instance attachment, entitlement record or mapping.
        """#)

        DocText("Startup admission is the publication edge").docHeading(1).tocID("publication")

        DocText(#"""
        `admitInitialProcessEntry` combines the independent facts that must hold immediately before handoff: the executable belongs to the initial process, process-main-thread initializers are complete, the system-call range exists when the ABI requires it, the startup entry is structurally valid and the entry page's final protections are present, readable and executable. It returns the final entry PC, bootstrap-channel argument and system-call range rather than a boolean, so a caller cannot invent those values after admission succeeds.
        """#)

        DocText(#"""
        `prepareInitialThread` is the loader-memory composition edge. It makes or recognizes the thread area, then makes or recognizes the descending initial stack, drives initializers on that established thread-memory evidence, and only then reads the executable's own installer slot for the immutable file, inspected image, binder machine and final protection plan used by `admitInitialProcessEntry`. Caller-supplied parallel evidence cannot therefore describe a different file, a speculative protection plan or an unmapped startup stack. Retry is exact rather than repeated startup: `.alreadyMade` supplies the same thread pointer and stack ranges and the initializer cursor resumes at the first record not consumed.
        """#)

        DocText(#"""
        A thread machine owns only the machine-specific act of entering user mode and making checked indirect calls. It does not re-sort initializers, infer the entry address, or treat missing TLS as a runtime-library problem. The loader's composition edge hands it exact ordering and admission evidence; the machine consumes that evidence once.
        """#)

        DocText("The loading-thread transition is reproved").docHeading(1).tocID("loading-thread-transition")

        DocText(#"""
        Process creation does not end merely because startup preparation returned facts. The thread machine must accept those facts and the loader must complete the transition before the first return to user mode; only then may any subsequent framework use late-load semantics. `startLoadingThreadImages` is the loader-memory transition edge for that handoff. It independently admits the same `_tarwin_process_start` entry again from installer-owned file, protection and binder evidence, compares the exact bootstrap argument and system-call range, and requires the pinned area and stack records to be the memory named by the handoff. Only then does the installer's initializer context become `.loadingThread`.
        """#)

        DocText(#"""
        This transition protects two distinct invariants. First, a late image's static TLS block must be initialized in threads that already exist; treating it as an initial image would silently omit that copy. Second, a late image's initializers belong to the calling thread, so moving the context before process-main-thread initializers are complete would invert the initializer contract. Repeating the same exact handoff is safe and answers `.alreadyStarted`; substituted memory or unfinished initializers change nothing.
        """#)

        DocText("Teardown is the reverse publication edge").docHeading(1).tocID("teardown")

        DocText(#"""
        Loader memory published for startup has the opposite lifetime order from construction. Once the thread machine owns terminal evidence, with the initial thread unable to run again and no other thread able to execute through the process, `discardInitialThread` first unmaps the initial stack, then the main-thread control-block/TLS area, and only then unloads the process's images newest first. The order matters because startup memory is the memory a first user frame names directly; image instances and cache holds are shared loader state beneath it.
        """#)

        DocText(#"""
        Teardown is explicitly partial when ownership conflicts remain. If an address-space unmap refuses, the pinned record is left intact and the result says exactly which publication remains; the independent publications are still withdrawn rather than being kept as collateral damage. A complete result means no initial-stack object, no main-thread area object, no process image entry, no executable entitlement record and no image-instance hold remains. Retrying a partial teardown acts on the same pinned record rather than inventing a second stack or area.
        """#)

        DocText(#"""
        Neither discard enters user mode nor infers thread termination. Stopping the thread and proving no user frame can remain alive are process/thread-machine facts. Treating memory teardown as thread termination would reverse the ownership edge and could let a still-running thread observe its stack or image bytes disappearing.
        """#)

        DocText("Scale and failure shape").docHeading(1).tocID("scale")

        DocText(#"""
        Initializer driving performs one constant-time record decode per initializer and advances each image cursor once. It never rescans a consumed record or scans another process. TLS template copying is bounded by template bytes and uses caller-pinned scratch in bounded chunks. Startup-entry validation decodes a fixed number of ELF words and uses the executable segment's existing program-header hint when available. Loading-thread transition reproof performs that bounded entry validation plus one cursor inspection for each image of the same process; it has no pairwise image interaction and no cost in other processes.
        """#)

        DocText(#"""
        Failures remain in their owning domain. A malformed signed entry is `.noEntry`; an unfinished initializer sequence keeps startup admission closed; a thread-machine refusal leaves the same initializer first; an area-layout, template or stack failure leaves no partially constructed object; completed memory already published to the process record remains exact retry evidence. No layer repairs attacker input by reordering it, and no successful partial startup is visible to user code.
        """#)
    }
}
