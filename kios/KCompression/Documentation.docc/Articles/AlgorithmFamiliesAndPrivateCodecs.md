# Algorithm families and private codecs

Accepted numeric families, container formats and codec-only surfaces.

## Overview

The public constants are LZ4 0x100, raw LZ4 0x101, zlib 0x205, LZMA 0x306, LZBITMAP 0x702, LZFSE 0x801, LZVN 0x900 and Brotli 0xB02. The buffer decoder accepts broader numeric families: raw and zlib-wrapped DEFLATE ranges, LZX 0x407, LZBITMAP ranges, LZFSE variants including the iBoot form, LZVN variants, LZ24 0xA00-0xAFF, Brotli 0xB00-0xB09, LZNT1 and LZ77 forms, all LZRAVEN values 0xD00-0xDFF and selected LZMESH values. Every other value returns zero.

LZ4 frames are sequences of `bv41`, `bv4-` and final `bv4$` blocks. The decoder keeps 64 KiB of history plus block staging and does not trust decoded-size headers as a substitute for token decoding. Public zlib compression emits raw DEFLATE at level 5; the zlib-wrapped family is decode-side compatibility. LZMA uses an XZ container, preset 6 and no integrity check. LZVN and LZFSE output depends on input chunking because matching near the end of staged input is deferred until more input or finalization arrives.

LZBITMAP, LZMESH and LZRAVEN are buffer codecs rather than stream algorithms. LZRAVEN uses context-mixed arithmetic coding over executable-filtered blocks. Its ARM64 and x86 branch filters are trial-applied only when they improve the LZ4 trial by more than 64 bytes. LZMESH and LZBITMAP have independent tiling, bitstream and literal rules specified in `SPEC.md`.

## Private entry points

The yzip family covers pixel-plane compression formats. The touchpad family is a separate private codec surface. The cosl and cosmix families expose ten C-style entry points each for model creation, model updates, codec-file persistence, mapping and encoding/decoding. Model levels 0-5 are accepted; other levels produce no model. Six malformed cosl argument cases that terminate the platform process deliberately return zero or NULL in KCompression instead.

`compression_stream_identify_algorithm` inspects only the first four bytes. It recognizes LZFSE block magic, xz magic, LZ4 frame magic, the LZVN stream introducer and LZBITMAP's masked `ZBM` form. It never identifies zlib, raw LZMA, Brotli or LZRAVEN.
