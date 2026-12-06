# LZVN opcode format and chunking

Exact LZVN opcode decoding, stream windows and encoder decisions.

## Overview

`COMPRESSION_LZVN` is algorithm value 0x900. The internal 0x901 variant is accepted in both directions and decodes identically. The opcode set includes small, medium and large-distance literal-and-match operations, match-only operations that reuse the previous distance, large and small literals, two no-op bytes and an eight-byte end-of-stream operation. The undefined ranges are `0x1E`, `0x26`, `0x2E`, `0x36`, `0x3E`, `0x70...0x7F` and `0xD0...0xDF`.

Checked literal-and-match distances may not be zero or point before the output region. Match-only operations intentionally reuse the previous distance unchecked. Copying reproduces wide-copy behavior, including writes that can pass the nominal end of an opcode; the decoder tracks the furthest byte written.

Stream decoding uses a 256 KiB input window and a 256 KiB output window. Output slides after 128 KiB has been copied out while retaining 64 KiB of history. Input slides after 128 KiB has been consumed. Input can continue moving `src_ptr` even after logical end-of-stream. Truncated opcodes roll back to the prior opcode boundary, while split literals and matches are resumed across output-window boundaries.

The encoder uses a 14-bit hash for 0x900 and an 11-bit hash for 0x901. Inputs under 8 bytes or capacities under 8 produce nothing. Matches are selected by explicit gain rules, pending matches at end of input are dropped, literals are emitted in runs of at most 271 bytes and output must remain enough spare capacity for the end marker. A `bvxn` LZFSE block embeds the same LZVN payload format.

## Topics

### Related contracts

- <doc:StreamAPI>
- <doc:StreamStateMemory>
- <doc:AlgorithmFamiliesAndPrivateCodecs>
