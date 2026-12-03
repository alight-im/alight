# tarwin-device/device-memory

`TarwinDeviceMemory` is the memory manager's side of DMA (Tarwin §19.4
rule 2: `DmaBuffer.create` "pins a Memory object range"). It conforms
`DmaMemoryPins` (`tarwin-device/kernel`) over `MemoryComposition`
(`tarwin-mm`). It is a package of its own because `tarwin-device` and its
kernel join do not depend on the memory manager. Decisions DV-110 and
DV-111.

## What it does

`DmaPagePins.prepare` runs in the memory composition's serialization, in
the calling thread, before `DmaBuffer.create` takes a lock
(`DeviceDmaHardware.prepare`). It brings every page of the span back from
the compressed pool, swap or its file, makes each the object's own (a frame
shared copy-on-write is copied first), pins it and records its physical
address. While pinned a page cannot be decommitted, compressed, swapped,
moved or freed, and destroying the object waits for the release.

Under the device lock nothing of the memory manager is touched: `frame`
reads the recorded address, and `release` marks the pin and pushes it on a
lock-free list. `drain`, in the memory worker, unpins what was released.
The device side releases a pin only after the mapping was detached,
invalidated in the unit's and the devices' caches and its writes drained
(rule 3).

A refused pin carries the error the call answers: 6 for a span that is not
whole pages inside the object, 23 for an object whose pages may not be
given to a device (unbound, device or firmware memory, sealed or
read-only), 30 when no pin, frame word or page is free.

## What a composing kernel does

1. Pin `DmaPagePinSlot` storage (the most DMA buffers live at once, plus
   those waiting for a drain), one `DmaPagePinIndex`, and frame words: one
   chunk of `chunkWords` words per pin of up to `chunkWords` pages, one
   more per `chunkWords` pages for a larger pin. One pin holds at most
   `chunkWords` squared pages. Make `DmaPagePins` over them with the
   physical address of frame zero of the memory manager's frame memory.
2. Conform a value to `DmaMemoryGate`: `withMemory` enters the memory
   composition's serialization from a system call's thread, `memoryNeedsDrain`
   wakes the memory worker, and the rest forwards the random generator, the
   peer consent table and developer-mode recording.
3. Give `IommuDma` a `MemoryDmaPins(pins:gate:)`.
4. In the memory worker, call `drain(memory:)` when `needsDrain` is set and
   then `MemoryComposition.reclaimRetiredBindings`.

## Checks

`nice -n 10 swift test -j 2 --filter TarwinDeviceMemoryTests` runs the
behavior tests and the scale benchmark (`DmaPagePinBenchmarkTests`: a pin,
its frames, its release and the drain cost the same beside 16 and beside
8192 live pins). `./check-embedded.sh` compiles the module with the memory
manager and the kernel modules it joins as freestanding Embedded Swift
without allocation for the three targets.
