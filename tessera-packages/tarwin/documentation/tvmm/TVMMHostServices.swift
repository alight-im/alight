import DocKit

/// Conceptual ownership and concurrency rules for grant-scoped host services
/// behind virtio media devices.
@DocPage(title: "TVMM host services", path: "tarwin/tvmm/host-services")
enum TVMMHostServices {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Some virtio devices are not emulations of self-contained hardware. They are controlled crossings into services the host granted to one virtual machine: audio playback and capture, display surfaces, folder contents and input routing. TVMM keeps those crossings explicit. The device model owns the virtio wire contract and guest-visible ordering; the embedder owns the service object and its real host resources; the machine composition owns guest memory, queue pinning, interrupts and the serialized machine lane. Neither side silently takes over the other's responsibility.
        """#)

        DocText("Grant scope").docHeading(1).tocID("grant-scope")

        DocText(#"""
        A sound or display service is attached to one machine configuration and is therefore part of that machine's grant boundary. Handles allocated through such a service are host-local objects, never wire identifiers. The device model exposes only virtio stream, image-resource and scanout numbers; the service sees the handles it created. Revocation is a definite denial of further service operations, not fabrication of silent audio or black pixels. Destruction of the machine must also detach callbacks so a host service cannot resume device state after machine teardown.
        """#)

        DocText(#"""
        Snapshot coverage is deliberately narrower than device construction. A live audio or display service relationship cannot be serialized by copying a convenient host object. The sound device has a stopped-state record only while all streams remain in their initial idle ownership state; the display device has one only before host images or scanout state have come into existence. This is the conservative rule: capture must either represent the machine exactly or refuse while changing nothing.
        """#)

        DocText("Atomic service calls").docHeading(1).tocID("atomic-service-calls")

        DocText(#"""
        Audio data operations are atomic message ownership transfers. An output call either consumes the complete PCM message or consumes none of it; an input call either fills the complete message or answers the stream's explicit end-of-input exception. A temporary lack of capacity or input is a wait answer and must leave the validated descriptor head retained by the device. This lets backpressure pause the stream without reinterpreting mutable guest memory.
        """#)

        DocText(#"""
        Display transfers use the same pre-effect rule even though their service operation is an image update. The virtio-gpu adapter validates the complete scatter list, gathers every required tightly packed row from guest backing storage, and calls the display service once with exactly width times height times four bytes. A memory hole, truncated scatter list or detached backing therefore fails before the host image changes. No half-written rectangle is allowed to become host-visible merely because gathering stopped midway.
        """#)

        DocText("Readiness and lanes").docHeading(1).tocID("readiness-lanes")

        DocText(#"""
        Device state mutation happens on the machine lane. Host services may discover readiness on audio or display service threads, so asynchronous readiness callbacks do not touch the device directly. They enter the machine lane and then resume the queues whose ownership may have changed. The virtio-sound event queue is not part of this retry set in the reference profile because the device implements no event-generating jacks, controls or channel maps; rearming a permanently empty event queue would be a livelock, not progress.
        """#)

        DocText(#"""
        A wait answer is not retried in a busy loop. Only conditions local to the machine, such as deferred queue continuation or bus-master completion, are scheduled immediately. Service starvation waits for the service's readiness callback. This distinction is semantic rather than an optimisation: otherwise a machine with a legitimately idle microphone or saturated output device would consume the machine lane forever while making no virtio-visible progress.
        """#)

        DocText("Reference media profiles").docHeading(1).tocID("reference-media-profiles")

        DocText(#"""
        The reference sound profile is fixed-function PCM over virtio message transport: interleaved signed 16-bit samples at 48 kHz, mono or stereo, device-owned stream identifiers, no jacks, channel maps, control elements or events. Host lifecycle transitions commit before device-visible stream state changes, so a parameter or prepare failure cannot leave device and service disagreeing about the stream's direction.
        """#)

        DocText(#"""
        The reference display profile is virtio-gpu 2D over modern PCI: at most sixteen scanouts, bounded image count and pixel-memory charge, tightly packed 32-bit resources and update/flush plus cursor commands. VIRGL, capsets, contexts, blobs, resource UUIDs and EDID are outside this profile. That is not missing emulation polish; it is the boundary that lets the implementation prove ownership, accounting and atomic failure behavior before more complex graphics features are admitted.
        """#)
    }
}
