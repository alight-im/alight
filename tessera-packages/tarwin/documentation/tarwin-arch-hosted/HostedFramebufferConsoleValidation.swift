import DocKit

/// Conceptual contract of hosted framebuffer-console validation: production
/// handoff admission, production glyph rendering and the hosted machine's
/// exact display aperture as one boot-chain behavior.
@DocPage(title: "Hosted framebuffer-console validation", path: "tarwin/arch-hosted/framebuffer-console")
enum HostedFramebufferConsoleValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The firmware framebuffer is the only early graphical output a debug kernel can rely on before device enumeration. It is also a ownership boundary: the boot information block describes one physical aperture, the handoff memory map proves that aperture is not allocator memory, the boot composition admits debug-image authority exactly once, and only then may architecture code create the single writer. Hosted validation treats every part of that chain as production behavior rather than constructing a console from test-supplied dimensions.
        """#)

        DocText("Admission before pixels").docHeading(1).tocID("admission-before-pixels")

        DocText(#"""
        `admitHostedFramebufferConsole` first runs `EarlyBootComposition.admitDebugConsole`. The resulting answer is positive only for an authenticated debug image whose handoff carries a linear 32-bit-pixel aperture large enough for one glyph cell. A release image, a headless machine and an undersized mode all produce the same legitimate negative answer, and even that answer is exact-once. The hosted port cannot manufacture a second token, because the only way to obtain `DebugConsoleAdmission` is the production composition.
        """#)

        DocText(#"""
        A positive token is authority, not memory. The hosted port must independently find the platform framebuffer and prove that its physical base, width, height, stride and pixel format are exactly the admitted description. A mismatch is machine evidence contradiction, not a minor mode negotiation. The token is consumed and no writer exists; the aperture the machine actually has remains untouched. This fail-closed ordering prevents a test or composition from accidentally drawing into memory merely because it happens to be shaped like a display.
        """#)

        DocText("Direct memory is the architecture mapping").docHeading(1).tocID("direct-memory-mapping")

        DocText(#"""
        On hardware a kernel does not issue a hypervisor or device-model call for every pixel. It maps the aperture and executes ordinary memory stores. `HostedFramebufferPixelMapping` is the hosted equivalent. It consumes one of the machine's fixed device-mapping slots, retains the framebuffer for the mapping's life, exposes exactly the aperture bytes and releases the slot when destroyed. The explicit MMIO mapping remains available for register-style tests, but the console port uses the direct form because that is what production graphics code compiles to.
        """#)

        DocText(#"""
        The hosted framebuffer's backing allocation is arranged so the exact aperture ends at a page boundary followed by an inaccessible guard page. A production renderer defect that writes beyond the described aperture therefore faults rather than silently corrupting unrelated host memory. Writes before the aperture have no valid representation in the console's unsigned pixel addressing. Padding inside a row remains memory exactly as the stride contract requires, while pixels beyond the width are never displayed.
        """#)

        DocText(#"""
        Immediate visibility of a direct store is not a violation of write-combining. Hardware may drain a combining buffer early; the only forbidden behavior is requiring every observer to wait for an explicit model-specific flush. `orderingBarrier` still performs the machine barrier so the architecture sequence used before display-driver takeover or cross-CPU observation is exercised without pretending that a second copy of the framebuffer exists.
        """#)

        DocText("Behavioral evidence").docHeading(1).tocID("behavioral-evidence")

        DocText(#"""
        The tests build a real boot-information wire block and memory-map descriptor stream, admit them through `EarlyBootComposition`, open the hosted console and write with tarwin-boot's `DebugConsole`. Assertions inspect what the display shows: the first write fills exactly one glyph cell, the second advances to the next cell, stride padding and neighbouring cells remain black, a foreign physical aperture receives nothing, and a soft reboot preserves drawn pixels because no firmware ran.
        """#)

        DocText(#"""
        The benchmark writes the same fixed text early and late in a large console history. Cost must not grow with output history: the renderer writes bounded glyph memory for the input and the aperture is direct memory, never a scan of prior output. This is development evidence for the boot-chain contract. It does not validate a physical display controller's scanout timing, PCIe BAR placement, resizing or power sequencing, which remain reference-machine evidence.
        """#)

        DocText(#"""
        The hosted conformance registry carries the same boundary as `hosted.boot.framebuffer-console`. That case builds the handoff wire bytes inside a fresh machine case, admits them through the production composition, proves two production writes by display-state change rather than font constants, and then requires a contradictory physical aperture to be refused without additional pixels. Because the row is part of the executable registry, the validation cannot drift into a compile-only port: the runner must link `TarwinArchHostedBoot`, construct the direct aperture and emit the exact evidence rows before the case can pass.
        """#)
    }
}
