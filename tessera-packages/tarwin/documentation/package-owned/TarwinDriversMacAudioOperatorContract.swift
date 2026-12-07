import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/mac-audio/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "mac-audio", path: "tarwin/drivers/mac-audio/operator-contract")
enum TarwinDriversMacAudioOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Swift 6.2 / macOS 26 package. Products are `MacAudioWire` (PCM ring and family-2
        codec helpers), `MacAudioHost` (HAL), and `MacAudioDriver` (Tarwin endpoint state).
        Depends on `HostedDeviceWire` in `../mac-hid`; no changes to that package required.
        """#)

        DocText("Hosted platform registry").docHeading(1).tocID("hosted-platform-registry")

        DocMarkdown(#"""
        Register `try MacAudioDeviceProvider(driver: driver)` in `HostPlatform.devices`
        or a standalone `HostDeviceRegistry`. Kind is `audio`; slot 0 is the default
        playback/capture endpoint inbox and returns an owned `HostPort` send reference.
        Other slots throw. `HostedDriverEndpoint.send(frame:to:)` forwards family-2
        host events to `driver.receive`; see mac-hid's README for the Mach envelope.
        Keep the provider alive and use only one inbound transport at a time. Driver
        control operations must be externally serialized with this inbox's delivery;
        return/control traffic still uses the injected HostedDeviceChannel. Frame times
        use `HostClock.monotonicNanos()` in the continuous epoch, not absoluteNanos.

        ```
        swift build && swift test
        TARWIN_AUDIO_HAL=1 swift test
        ```

        The signal test creates driver-owned shared links and maps separate host views,
        then opens/configures/starts both endpoints through the frame channel. Normally
        it loops offline render output through the capture processor, the same methods
        called by HAL. The opt-in test requires a loopback device
        selected as both default input and output. After 250 ms of startup silence to
        prime both independently started AudioUnits, it plays a deterministic pseudorandom
        marker followed by a stereo 1 kHz sine through the playback ring, records through
        the capture ring, checks marker correlation (>0.99), waveform RMS error (<0.005),
        and advancing position frames for both endpoints. Missing devices or silence
        fail the opted-in test rather than skipping it. Microphone access and device
        routing are host responsibilities, not simulated successes.

        BlackHole 2ch setup on this Mac (no reboot was needed):

        ```sh
        brew install --cask blackhole-2ch
        brew install switchaudio-osx
        sudo killall coreaudiod
        SwitchAudioSource -a
        SwitchAudioSource -s 'BlackHole 2ch' -t input
        SwitchAudioSource -s 'BlackHole 2ch' -t output
        SwitchAudioSource -c -t input
        SwitchAudioSource -c -t output
        TARWIN_AUDIO_HAL=1 swift test
        ```
        """#)

        DocText("Host integration / lifetime").docHeading(1).tocID("host-integration-lifetime")

        DocText("Plug-and-play links").docHeading(2).tocID("plug-and-play-links")

        DocMarkdown(#"""
        Tarwind allocates one link per endpoint. `makeLink` allocates a page-rounded
        `mmap(MAP_SHARED | MAP_ANON)` region, initializes the ring, stages the driver's
        ring/configuration, and returns a libxpc dictionary ready to carry to the app:

        ```swift
        let configuration = AudioConfiguration(sampleRate: 48000, channels: 2, format: .f32)!
        let object = try driver.makeLink(.playback, configuration: configuration, capacity: 16384)
        // Deliver object and await successful app attach before issuing these commands.
        try driver.open(.playback)
        try driver.configure(.playback)
        try driver.start(.playback)
        ```

        Repeat for `.capture`. Staging does not emit configure prematurely: the host must
        have mapped the link before open/configure/start. `configure(endpoint)` uses the
        staged ring; the existing `configure(endpoint, ring:)` API remains available.
        Wait for each matching successful status on asynchronous transports. Access PCM
        through `driver.snapshot(endpoint).ring`: tarwind writes playback and reads
        capture; the host does the inverse.

        The app constructs `MacAudioHost(channel: channel)` once. Its **two incoming
        message calls** are:

        ```swift
        try host.attach(object)                       // link dictionary; acknowledge success
        frameData.withUnsafeBytes { host.receive($0) } // subsequent tw.frame bytes
        ```

        Alternatively the injected channel's existing `onReceive` callback already calls
        `host.receive`; do not deliver a frame through both paths. Attach returns the
        endpoint, validates the envelope against the mapped ring header, stops/replaces
        any previous processor for that endpoint, and resets it to closed. Missing
        mappings return status 2 (including close after an already-detaching stop);
        malformed/unknown endpoints return status 1. Attach errors throw without
        replacing a valid existing endpoint.

        Envelope fields (XPC has uint64 rather than a native u32 scalar type; all numeric
        values must fit u32):

        | Key | XPC type | Value |
        |---|---|---|
        | `tw.shmem` | shmem | page-rounded mapping |
        | `tw.version` | uint64 | 1 |
        | `tw.endpoint` | uint64 | playback=1, capture=2 |
        | `tw.rate` | uint64 | 44100 or 48000 |
        | `tw.channels` | uint64 | 1 or 2 |
        | `tw.format` | uint64 | F32=1 or I16=2 |
        | `tw.capacity` | uint64 | power-of-two frames |

        Carry the **whole dictionary** on a libxpc-capable transport, not just its
        `tw.shmem` value. Do not pass it to `XPCDeviceChannel.sendSharedMemory`, which
        would discard the endpoint/configuration metadata, or serialize it as Data.
        `XPCDeviceChannel.send(object:)` carries the dictionary through the channel's
        `tw.object` wrapper with its nested shmem intact; set the receiving channel's
        `onObject` to call `host.attach` synchronously. XPC message ordering then makes
        later open/configure/start frames reach the host only after the attach handler
        has run, and their status replies are the command-level acknowledgment.
        Foundation NSXPC `[String: Data]` alone cannot carry XPC shmem objects. No
        transport listener or service is installed by this package.

        Stop, close, and completed drain release managed links on both sides. Explicit
        `host.detach(endpoint)` and `shutdown()` also stop hardware before dropping views.
        After stop/drain, make/attach a fresh link and open/configure/start again; linked
        streams do not preserve queued PCM. Caller-supplied legacy rings retain their
        existing stop/restart behavior. A ring or processor retained by a caller keeps
        its mapping alive until released, preventing dangling snapshot pointers. Release
        old snapshots and message objects when no longer needed. Both creator and mapped
        views use `munmap`, never Swift heap deallocation, for these shared regions.

        For restart, first quiesce/shut down the old host, then use:

        ```swift
        try driver.restore(on: newChannel) { object in
            // Deliver each fresh link and await attach acknowledgment before returning.
            try newHost.attach(object)
        }
        ```

        This creates fresh managed mappings and replays configuration/gain/mute/running
        state, not old queued PCM. Omitting the attach callback for managed links throws
        before changing driver state. Driver calls and receive callbacks still require
        external serialization. Host attach/receive/detach serialize internally; do not
        reenter synchronous host APIs from its outgoing channel callback.

        Tessera.app/H7 owns XPC acceptance and mapping. Supply one `HostedDeviceChannel`
        and optional playback/capture `AudioRing` views to `MacAudioHost`. It uses separate
        HALOutput AudioUnits for playback (bus 0) and input (bus 1), with interleaved F32
        client streams. The ring may be F32 or I16, 44100/48000 Hz, mono/stereo; conversion
        occurs in the shared callback processor. The input callback calls AudioUnitRender
        into a preallocated buffer. Slice sizes up to 4096 frames are supported.

        Default input **and** output device listeners rebuild running units on a
        user-interactive control queue. Ring mappings, gain, mute, and stream position
        survive the rebuild; `lastDeviceError` records failures. Device disconnects may
        require the owner to restart once hardware returns. No listener/service/agent
        outside Core Audio is installed. Call `shutdown()` before discarding the host.

        The render thread never performs XPC sends. A high-QoS 10 ms timer sends the
        latest position for each active endpoint, and reports xrun counter changes;
        normal scheduler jitter applies. Hardware callbacks timestamp each batch from
        the `AudioTimeStamp` host time, which names the batch's first frame at the
        converter; the published pair is the position after the batch with the
        continuous-time nanosecond instant its last frame reaches the converter, a
        sample-accurate synchronized clock pair rather than the callback's own
        scheduling instant. A callback whose stamp lacks a valid host time falls back
        to the reception clock. `flushPositions()` publishes
        immediately (also used by deterministic offline tests). `automaticPositions:
        false` is intended only for these tests. Hardware callbacks and offline tests
        share `AudioProcessor.render` / `capture`; missing playback data is always zero.
        Volume and mute apply in these methods, not to the user's global device volume.

        Create a `MacAudioDriver` with the remote channel, then open, configure with a
        mapped ring, and start each endpoint. Commands and receive callbacks must be
        serialized by its owner; the host serializes control internally. XPC ping/pong
        is answered on HostedDeviceWire's high-QoS queue; offline channels have a direct
        family-2 fallback. Health/restart supervision (500 ms ping, 100 ms restart budget)
        is external. `onGap` is the input to the Tarwin audio service's **OVERRUN** gap
        signal. A full ring drops newest frames; a playback underrun inserts silence.

        For legacy caller-supplied rings, retain `AudioStreamSnapshot`s, re-send/map their rings in H7, and
        call `restore(on:)` with a fresh channel. This replays open/configure/gain/mute
        and running/draining state. Never reset shared indices while a producer or
        consumer is active. Drain forbids new producer writes by convention, consumes
        queued playback, then stops; capture drain is rejected. Stop preserves queued
        data and position; close releases logical state, not ownership of legacy external maps.
        """#)

        DocText("Shared-memory ring ABI (version 1)").docHeading(1).tocID("shared-memory-ring-abi-version-1")

        DocMarkdown(#"""
        The region is little-endian on macOS, at least 8-byte aligned (64 recommended),
        with a **64-byte header** followed by interleaved PCM frames. No Swift object or
        pointer is in shared memory. Immutable header fields must not change after
        publication. Validate before using `AudioRing(region:byteCount:)`; the view does
        not own the mapping. `AudioRing.initialize` is for a fresh exclusively owned
        region; its preconditions are deliberately not a decoder for untrusted input.

        | Offset | Type | Meaning |
        |---|---|---|
        | 0 | u32 | magic `TWAR`, numeric 0x52415754 |
        | 4 | u32 | capacity in frames, nonzero power of two |
        | 8 | u32 | channels, 1 or 2 |
        | 12 | u32 | format: F32=1, signed I16=2 |
        | 16 | u32 | sample rate, 44100 or 48000 |
        | 20 | u32 | reserved zero |
        | 24 | atomic u64 | monotonically wrapping write index, producer-owned |
        | 32 | atomic u64 | monotonically wrapping read index, consumer-owned |
        | 40 | atomic u64 | overrun calls, producer-owned |
        | 48 | atomic u64 | underrun calls, consumer-owned |
        | 56 | u64 | reserved zero |
        | 64 | PCM[] | capacity × channels × sample bytes |

        This is SPSC, including across processes. Indices publish sample copies with
        full memory barriers (Darwin OSAtomic 64-bit operations, stronger than required
        acquire/release); other implementations may use lock-free acquire loads and
        release stores. Never use ordinary loads/stores for the four atomic words.
        Do not share an owning AudioRing object across processes: share its raw region
        via `XPCDeviceChannel.sendSharedMemory` (`tw.shmem`, xpc_shmem_create), map it with
        xpc_shmem_map, retain the XPC object/mapping, then construct a nonowning view.
        H7 must associate each mapping with an endpoint **before** configure/start.

        Data offset is `64 + ((index & (capacity-1))*channels + channel)*sampleBytes`.
        Use `requiredBytes` for checked sizing. A read fills the entire requested output
        with data followed by silence, returning actual frames consumed. A write returns
        actual frames accepted. Counters count affected calls, not lost frames. I16
        conversion clamps [-1,1] to [-32768,32767]; non-finite float-to-I16 becomes zero.
        Ring and frame operations use no Foundation and allocate no steady-state memory.
        """#)

        DocText("Family 2 frame kinds").docHeading(1).tocID("family-2-frame-kinds")

        DocMarkdown(#"""
        Outer header is the 32-byte `HostedDeviceWire` TWHD header, version 1. All fields
        below are packed little-endian; payload lengths are exact. Endpoint is u32:
        1 playback, 2 capture. Header timestamps use mach_continuous_time converted to
        nanoseconds; sequence identifies a command and is echoed in status. Data flows
        through the mapped PCM rings, not frame payloads.

        | Kind | Direction | Payload |
        |---|---|---|
        | 1 open | driver→host | endpoint u32 |
        | 2 configure | driver→host | endpoint, rate, channels, format, capacity: five u32 |
        | 3 start | driver→host | endpoint u32 |
        | 4 stop | driver→host | endpoint u32 |
        | 5 drain | driver→host | endpoint u32 (playback only) |
        | 6 volume | driver→host | endpoint u32, gain F32 bits (finite 0…1) |
        | 7 mute | driver→host | endpoint u32, boolean u32 (0/1) |
        | 8 close | driver→host | endpoint u32 |
        | 0x100 position | host→driver | endpoint u32, frames u64, hostTimeNs u64, queuedLatencyNs u64 |
        | 0x101 gap | host→driver | endpoint u32, cumulative overruns u64, cumulative underruns u64 |
        | 0x102 status | host→driver | endpoint u32, command kind u16, status u16 |
        | 0xffff ping | either | empty |
        | 0xfffe pong | either | empty; echo ping sequence/timestamp |

        Position counts actual frames transferred (not silence inserted); its
        hostTimeNs is the hardware batch timestamp of the frame completing that count,
        converted into the continuous-time domain, so position and time form one
        synchronized clock pair. Latency is
        queued frames × 1e9 / sampleRate, excluding unmeasured hardware pipeline latency.
        Status: 0 success, 1 malformed/unknown kind, 2 configuration, 3 invalid state,
        4 Core Audio failure, 5 no device. Unknown endpoint or invalid outer frame is
        ignored. Configuration must match the already-mapped ring. Driver state changes
        are optimistic; nonzero host status moves it to stopped and exposes `lastStatus`.
        Callers must inspect status before proceeding on a real asynchronous transport.

        Transitions: closed→open→configured→running; running→draining→stopped;
        running/draining→stopped; configured/stopped→configured or running; any→closed.
        Neither configure while running nor capture drain is allowed.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
