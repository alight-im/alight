# Stream API

Incremental compression with `compression_stream`.

## Overview

`compression_stream` is a 40-byte structure on 64-bit platforms: `dst_ptr`, `dst_size`, `src_ptr`, `src_size`, `state` (optional). `compression_stream_operation` is COMPRESSION_STREAM_ENCODE (0) or COMPRESSION_STREAM_DECODE (1); `compression_status` is OK (0), END (1) or ERROR (-1); COMPRESSION_STREAM_FINALIZE is 1 in the flags of `compression_stream_process`.

- `compression_stream_init` validates the algorithm (0x100, 0x205, 0x306, 0x801, 0x802, 0x891, 0x900, 0x901, 0xB02 are stream-supported), the operation and a nil `state`, allocates state memory and writes the header.
- `compression_stream_init_with_state_buffer` uses caller memory, which must be at least 16 bytes; correct usage requires the algorithm's required size.
- `compression_stream_reinit` resets state in place — supported for 0x100, 0x205, 0x801, 0x802, 0x891, 0x900, 0x901; LZMA and Brotli return ERROR.
- `compression_stream_process` updates the pointers and sizes in place and returns OK, END or ERROR. Dispatcher rule for every family: when the family reports OK but neither pointer moved, the call returns `-(flags & COMPRESSION_STREAM_FINALIZE)`.
- `compression_stream_destroy` releases state memory allocated by init. Caller-provided state buffers stay in the caller's ownership in KCompression — a deliberate deviation from the reference, which releases them unconditionally.

## Encoding behavior per family

- **ZLIB (0x205):** zlib 1.2.5, window bits -15, memory level 8, default strategy; `Z_NO_FLUSH` per call, `Z_FINISH` sticky once seen; every call after END is ERROR. Output releases two bytes at a time.
- **LZ4 (0x100):** input staged in 64 KiB blocks, compressed (`bv41`) when smaller otherwise stored (`bv4-`); one hash table serves all blocks with positions moved down by 64 KiB from the third block on; FINALIZE is not remembered.
- **LZVN (0x900, 0x901):** output starts with `0e 16 16 0e`; each pass encodes up to 400 bytes short of the staged input, so output depends on chunking; a finalized stream of fewer than 4 bytes is ERROR.
- **LZFSE (0x801, 0x802, 0x891):** input fills a 0xC0000-byte window; matching starts once 4096 bytes are staged; output drains from a 0xC0000-byte buffer and the window slides at 0x60000 staged bytes.
- **LZMA (0x306):** liblzma 5.4.3 `lzma_easy_encoder(preset 6, LZMA_CHECK_NONE)`; LZMA2 chunks release in bursts of about 61 KiB; after FINISH starts, a call whose input size changed is ERROR.
- **Brotli (0xB02):** RFC 7932 stream.

## LZMA decoding formats

The first input byte selects the format: 0xFD selects .xz as a single stream (bytes past the footer never read; LZMA2, delta and branch-converter chains up to four accepted; CRC32, CRC64 and SHA-256 verified); 0x4C selects one lzip member; anything else selects .lzma with picky header checks (dictionary size 2^n, 2^n + 2^(n-1) or all ones; known size below 2^38). The dictionary is malloc-backed, so a 4 GiB header only reserves memory and a failed allocation surfaces as ERROR where liblzma reports `LZMA_MEM_ERROR` — never a trap.

## Algorithm identification

`compression_stream_identify_algorithm` reads the first four bytes little-endian: `bvx` block magics → 0x801; `FD 37 7A 58` → 0x306; `bv4` magics → 0x100; exactly `0E 16 16 0E` → 0x900; `(first4 & 0xF0FFFFFF) == 0x004D425A` → 0x702. zlib, raw LZMA, Brotli and LZRAVEN are never identified; anything else returns -1 as `compression_algorithm(rawValue: 0xFFFFFFFF)`.
