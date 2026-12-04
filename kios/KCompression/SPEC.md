# KCompression API specification

This document specifies the complete API surface and observable behavior of the KCompression package.
It is the authoritative reference for the implementation: every constant, signature, structure layout,
and behavior described here is part of the contract.

## 1. Buffer API

### Constants

`compression_algorithm` is a raw `UInt32` wrapper. Values:

| Value | Name | Notes |
| --- | --- | --- |
| 0x100 | COMPRESSION_LZ4 | Framed LZ4 (`bv4` blocks) |
| 0x101 | COMPRESSION_LZ4_RAW | Raw LZ4 block format |
| 0x205 | COMPRESSION_ZLIB | Raw DEFLATE streams (no zlib wrapper) |
| 0x306 | COMPRESSION_LZMA | xz container format with LZMA2 filter |
| 0x702 | COMPRESSION_LZBITMAP | Buffer API only |
| 0x801 | COMPRESSION_LZFSE | |
| 0x802 | (internal variant) | LZFSE-family stream variant |
| 0x891 | (internal variant) | LZFSE-family stream variant |
| 0x900 | COMPRESSION_LZVN | |
| 0x901 | (internal variant) | LZVN-family stream variant |
| 0xB02 | COMPRESSION_BROTLI | RFC 7932 stream |
| 0xD05 | COMPRESSION_LZRAVEN | Buffer API only |
| 0xE05 | COMPRESSION_LZMESH | Buffer API only |

### Source shape of the C-style declarations

Client source written for the platform module compiles unchanged against KCompression
(`ClientSourceShapeTests`):

- `compression_algorithm`, `compression_stream_operation` and `compression_stream_flags` wrap a
  `UInt32`, `compression_status` an `Int32`. Each has `init(_ rawValue:)`, `init(rawValue:)` and
  `rawValue`, and is `Equatable`; none has a zero-argument initializer.
- `compression_stream` has only the memberwise initializer
  `init(dst_ptr:dst_size:src_ptr:src_size:state:)`; `dst_ptr` and `src_ptr` are non-optional and
  `state` is optional.
- `compression_stream_process` takes its flags as `Int32`.
- Every function that returns a value may be called as a statement: its result is discardable, so
  `compression_stream_destroy(stream)` in a `defer` produces no unused-result diagnostic.
- Array arguments convert implicitly: `&array` for the destination, `array` for the source.

### compression_encode_buffer / compression_decode_buffer

```
func compression_encode_buffer(_ dst: UnsafeMutablePointer<UInt8>, _ dst_size: Int,
    _ src: UnsafePointer<UInt8>, _ src_size: Int,
    _ scratch: UnsafeMutableRawPointer?, _ algorithm: compression_algorithm) -> Int
```

Compresses the complete source into the destination. Returns the number of bytes written, or 0 on
failure: unsupported algorithm, `dst_size == 0`, or the output not fitting in `dst_size`. No partial
output is produced on failure. The scratch pointer may be nil; when non-nil it must point to at least
`compression_encode_scratch_buffer_size` (resp. decode) bytes of memory the codec may use.

### compression_decode_buffer, per algorithm value

`compression_decode_buffer` reproduces the platform for every value the platform decodes: the same
return value and the same bytes in `dst[0..<result]`, on valid, truncated, corrupted and
trailing-data input at any destination size (`BufferDecodingParityTests`). Bytes past the result
are scratch: the platform's wide copies and failed decodes leave unspecified data there. A few
damaged inputs make the platform read memory the input does not determine; they are listed with
their family and excluded from the comparison.

| Values | Format the platform decodes | KCompression |
| --- | --- | --- |
| 0x100 | LZ4 frame | `LZ4FrameBufferDecoder` |
| 0x101 | raw LZ4 block | `KCompressionLZ4.decodeBlock` |
| 0x200-0x209 (raw), 0x500-0x509 (zlib-wrapped) | DEFLATE, raw or zlib-wrapped | `ZlibStreamDecoder.decodeBuffer` |
| 0x306 | a narrow single-stream `.xz` decoder, then liblzma's `lzma_stream_buffer_decode` when that returns 0 | `XZBufferDecoder`, then `XZStreamDecoder` |
| 0x407 | LZX (decode only) | `LZXBufferDecoder` |
| 0x600-0x602 | LZBITMAP fast | `LZBitmapFastBufferDecoder` |
| 0x700-0x702 | LZBITMAP | `LZBitmapBufferDecoder` |
| 0x801, 0x802, 0x891 | LZFSE | `LZFSEStreamDecoder.decodeBuffer` |
| 0x8A1 | LZFSE, iBoot variant | `LZFSEIBootBufferDecoder` |
| 0x900, 0x901 | LZVN | `LZVNBufferDecoder` |
| 0xA00-0xAFF | LZ24 | `LZ24BufferDecoder` |
| 0xB00-0xB09 | `BrotliDecoderDecompress` | `BrotliStreamDecoder.decompress` |
| 0xC00 / 0xC10 / 0xC20 | LZNT1 / Plain LZ77 / LZ77+Huffman ([MS-XCA]) | `LZNT1BufferDecoder` / `PlainLZ77BufferDecoder` / `LZ77HuffmanBufferDecoder` |
| 0xD00-0xDFF | LZRAVEN | `LZRavenCodec` |
| 0xE00, 0xE01, 0xE05, 0xE09 | LZMESH | `LZMeshCodec` |

Every other value, including 0xC01-0xC0F, 0xC11-0xC1F, 0xC21-0xC2F, 0x400-0x406 and 0x408-0x40F,
returns 0. The decoders' rules:

- **LZ4 frame (0x100).** Blocks are walked straight into the destination. `bv4-` is copied; when the
  destination has room for no more than the block, it is filled and its size returned. `bv41` runs
  `lz4_decode` with the rest of the destination as limit and matches reaching back to the
  destination start; filling the destination returns its size, otherwise the block must produce
  exactly its raw size and consume exactly its payload. `bv4$` returns the bytes written; any other
  magic or a short header or payload returns 0. Once the destination is full the walk stops.
- **ZLIB (0x200-0x209, 0x500-0x509).** A wrapped stream's header needs method 8, no preset dictionary
  and a valid check value (the window size is not checked). With 9 or more input bytes the fast
  decoder runs 64 bits short of the end; unless it finishes the stream with output, the careful
  decoder continues over all input. The result is the bytes written when the careful decoder stops at
  the end of the stream, on a full destination, or inside a stored block that ran out of input; it is
  0 anywhere else, and for a stream that decodes to nothing. A wrapped stream's Adler-32 is compared
  only when 32 or more bits follow the byte-aligned end of the deflate data. The Huffman tables live
  in a scratch buffer the platform does not clear, and the code-length table in uninitialized stack:
  damaged streams that read an entry no block wrote are undetermined.
- **LZMA (0x306).** The platform's own decoder runs first and handles one .xz stream of single-filter
  LZMA2 blocks with check 0, 1, 4 or 10. It does not verify block padding, block checks, index
  records or the backward size. It ignores LZMA2 dictionary resets (the dictionary is the block's
  output), reads the range coder to the end of the whole input (zeros past it), and returns 0 for a
  destination too small, an empty block, any other filter chain, or anything it rejects. A 0 result
  falls back to liblzma's `lzma_stream_buffer_decode` (no memory limit, flags 0): one stream, all or
  nothing, decoded into the destination (see the stream decoding notes under COMPRESSION_LZMA).
- **LZX (0x407).** WIM-style LZX: 32 KiB chunks decoded independently, a chunk table of
  `chunks - 1` cumulative compressed ends, verbatim, aligned-offset and uncompressed blocks, E8
  translation with size 12000000. The destination size, not the stream, fixes the number and sizes
  of chunks; the result is all of it or 0. A chunk whose compressed size equals the bytes it still
  owes is copied raw. Matches may reach into earlier chunks. A chunk table pointing past the source
  makes the platform read outside it: undetermined (KCompression returns 0).
- **LZBITMAP fast (0x600-0x602).** Raw blocks `ff ff len:u16 00`, the end marker `ff ff 00 00 00`,
  and 128-byte match blocks of 16 groups of 8 bytes, each group's literal mask and distance coming
  from per-block bit lists; the current distance starts at 8 and persists. A full destination returns
  its size at once; a group whose distance exceeds its position (unless all literals) returns 0. The
  fast path loads each group's 8 match bytes before storing them, so distances below 8 read the
  destination's earlier contents.
- **LZBITMAP (0x700-0x702).** As documented under LZBITMAP, plus: a block that fills the destination
  returns its size at once (the decoded prefix of a truncated stream), stored blocks need only the
  bytes actually copied, and damaged mode sections read row state that earlier blocks left in the
  scratch buffer. The platform does not clear that buffer when the caller passes none; KCompression
  starts from zeros, which matches the platform given a zeroed scratch buffer.
- **LZFSE (0x801, 0x802, 0x891).** `lzfseDecode` (the stream decoder's block decoder) runs once over
  the whole input with the variant's literal limit (15000 for 0x891, 40000 otherwise). The end of
  stream returns the bytes written, a full destination returns its size (also when an LZVN block
  stopped short of it), and anything else 0. The bytes left in the destination include those of the
  platform's word-wide LZVN copies and of an LZVN opcode rolled back on truncated input.
  A stream whose block headers, followed one to the next, reach `bvx$` through uncompressed, `bvx1`
  and `bvx2` blocks only, each wholly inside the input, decodes straight into the destination; any
  other stream (an LZVN block, an unknown magic, a block cut short) decodes in a private buffer and
  is copied out. A direct decode returns the bytes written at the end of stream, the capacity when
  the destination fills, and 0 otherwise. While 32 bytes or more stay free past a match, literal
  runs are copied in 16-byte blocks and matches in 16- or 32-byte blocks, so up to 32 bytes past the
  bytes decoded so far hold scratch data; nearer the end of the destination the copies are exact.
  The FSE bit reader keeps spent bits in its accumulator and only counts them off: a refill leaves
  56 to 63 unread bits and the pulls between two refills take at most 54 (four literals of up to
  10 bits each, or an L, M and D of up to 14, 17 and 23 bits).
- **LZFSE iBoot (0x8A1).** The destination start and end must be 4-byte aligned. Only `bvx$` returns
  non-zero; every error, a truncated stream and a full destination in raw or LZFSE blocks return 0.
  LZVN blocks silently drop output past the destination and zero-distance matches. `n_raw_bytes` is
  ignored; LZFSE literals are decoded four at a time as matches need them and left-over literals are
  dropped; FSE tables are cleared once per call. A match reaching before the destination makes the
  platform read memory before it: undetermined.
- **LZVN (0x900, 0x901).** Every opcode must leave 8 input bytes after its literals, else 0 (a stream
  cut anywhere before its end-of-stream opcode returns 0). End of stream returns the bytes written;
  undefined opcodes, a distance before the destination start, or a zero distance return 0; filling
  the destination returns its size.
- **LZ24 (0xA00-0xAFF).** `size:u32le`, then blocks of min(4096, left) bytes: `00 00` and raw bytes,
  or 3-byte tokens (literal length bits 0-4, match length 5-9, distance 10-23) that must produce
  exactly the block. The result is the size or 0; the destination must hold the whole size, and a
  size of 0 returns 0.
- **Brotli (0xB00-0xB09).** `BrotliDecoderDecompress`: default parameters (no large window), and 0
  unless the stream completes within the destination.
- **LZNT1 (0xC00), Plain LZ77 (0xC10), LZ77+Huffman (0xC20).** Microsoft's [MS-XCA] formats, with the
  platform's bounds: no partial results (a full destination is an error); LZNT1 ends at a zero header
  or exactly at a chunk boundary, Plain LZ77 only when a match bit meets the exact end of input, and
  LZ77+Huffman at symbol 256 only when the input is used up exactly (otherwise symbol 256 is a match).

### compression_encode_buffer, per algorithm value

`compression_encode_buffer` reproduces the platform byte for byte for every value it encodes, at any
destination size: the same result and the same `dst[0..<result]` (`EncodingParityTests`). Values it
accepts: 0x100, 0x101, 0x200-0x209, 0x306, 0x500-0x509, 0x600-0x602, 0x700-0x702, 0x801, 0x802,
0x891, 0x8A1, 0x900, 0x901, 0xA01-0xA1F, 0xB00-0xB09, 0xC00, 0xC10, 0xC20, 0xD00-0xDFF, 0xE00, 0xE01,
0xE05 and 0xE09; every other value returns 0. Beyond the families documented in section 3:

- **zlib-wrapped DEFLATE (0x500-0x509).** zlib 1.2.5 `deflate` (window bits 15, memory level 8, default
  strategy) in one `Z_FINISH` call: header `78` and a flag byte for level class 0 (levels 0-1), 1
  (2-5), 2 (6) or 3 (7-9), the raw DEFLATE data of that level, the big-endian Adler-32. The result is
  all of it or 0; unlike raw DEFLATE, which needs one spare byte (zlib's `FLUSH_BLOCK` sees no room
  left), the stream may fill the destination exactly.
- **LZFSE 0x8A1** encodes exactly as 0x801.
- **LZBITMAP fast (0x600-0x602).** A raw block of the first min(8, n) bytes, then 128-byte match
  blocks while 144 or more input bytes remain, a raw tail block and the end marker; empty input
  returns 0. A 16-bit-position hash table (8192 entries for 0x600 and 0x601, 32768 for 0x602; hash
  `(le32 * 0x9E3779B1) >> 19`, or `>> 17` for 0x602) supplies candidate distances per 8-byte group;
  the current distance (starting at 8) is kept when it costs no more literals than a candidate plus
  2. A block that would exceed 133 bytes is written raw. Each block needs 164 bytes of room, and the
  tail and end marker their exact sizes, or the call returns 0.
- **LZ24 (0xA01-0xA1F, level = low byte).** Hash chains (at most 64 candidates, 16383-byte window,
  matches of at most 31 bytes, positions entering the table 31 bytes late) and, per 4096-byte block, a
  minimum-cost parse whose per-token penalty is binary-searched so the block uses at most
  ceil(block / level) tokens. A block whose tokens take block + 2 bytes or more is stored. Each block
  needs its size (+1 for compressed blocks, written with 4-byte stores) or the call returns 0. The
  platform keeps the last penalty in a caller-provided scratch buffer and starts the next call from
  it; KCompression, like the platform's own scratch, starts every call from 0.
- **LZNT1 (0xC00).** 4 KiB chunks, an 8192-slot hash table (20-bit tags, cleared once per call) with
  one lazy step; a chunk is stored when compressing it does not save at least 2 bytes. Each chunk
  needs 3 bytes of room; the `00 00` terminator is written only when 2 bytes remain.
- **Plain LZ77 (0xC10).** A 16384-slot hash table with 13-bit positions (offsets up to 8192), uncapped
  lengths and one lazy step. Capacities below 18 return 0; after every item the output plus 14 bytes
  must fit. The last flag word's unused bits are set.
- **LZ77+Huffman (0xC20).** 64 KiB blocks parsed greedily against a 3-way bucketed 15-bit hash; each
  block's 512-symbol Huffman code is built with the two-queue method on (frequency, symbol)-sorted
  leaves and rebuilt with halved weights while any code exceeds 15 bits. A block is written only when
  a size estimate fits the remaining space; otherwise the call returns 0. Empty input returns 0.

### compression_encode_scratch_buffer_size / compression_decode_scratch_buffer_size

Per-algorithm constants in bytes (0 means no scratch needed or unsupported):

| Algorithm | encode | decode |
| --- | --- | --- |
| 0x100 / 0x101 | 32768 | 0 |
| 0x200-0x209, 0x500-0x509 | 270336 | 131072 |
| 0x306 | 0 | 30080 |
| 0x407 | 0 | 526320 |
| 0x600, 0x601 | 16384 | 0 |
| 0x602 | 65536 | 0 |
| 0x700 | 78811 | 8320 |
| 0x701, 0x702 | 545755 | 8320 |
| 0x801 | 684288 | 47376 |
| 0x802 | 65536 | 47376 |
| 0x891 | 584288 | 22376 |
| 0x8A1 | 684288 | 7944 |
| 0x900 | 524288 | 0 |
| 0x901 | 65536 | 0 |
| 0xA00-0xAFF | 279532 | 0 |
| 0xB00-0xB09 | 0 | 0 |
| 0xC00 | 32768 | 0 |
| 0xC10 | 65536 | 0 |
| 0xC20 | 172392 | 5632 |
| 0xD00-0xDFF | 10907568 | 35424 |
| 0xE00 | 323468 | 65536 |
| 0xE01 | 1372044 | 65536 |
| 0xE05 | 1388428 | 65536 |
| 0xE09 | 8728460 | 65536 |
| anything else | 0 | 0 |

These are the 27 release's values. The 26 release reports different sizes for four ranges, and
agrees everywhere else from 0 to 0x10000:

| Algorithm | encode (26) | decode (26) |
| --- | --- | --- |
| 0x200-0x209, 0x500-0x509 | 270336 | 131216 |
| 0x8A1 | 684288 | 8088 |
| 0xD00-0xDFF | 0 | 0 |

## 2. Stream API

`compression_stream` is a 40-byte structure on 64-bit platforms:

```
+0x00  dst_ptr   UnsafeMutablePointer<UInt8>
+0x08  dst_size  Int
+0x10  src_ptr   UnsafePointer<UInt8>
+0x18  src_size  Int
+0x20  state     UnsafeMutableRawPointer?
```

`compression_stream_operation`: COMPRESSION_STREAM_ENCODE = 0, COMPRESSION_STREAM_DECODE = 1.
`compression_status`: COMPRESSION_STATUS_OK = 0, COMPRESSION_STATUS_END = 1, COMPRESSION_STATUS_ERROR = -1.
`COMPRESSION_STREAM_FINALIZE` = 1 in the flags argument of `compression_stream_process`.

### State memory header

Every stream's state memory begins with a 16-byte header:

```
+0   UInt32 operation (0 = encode, 1 = decode)
+4   UInt32 algorithm
+8   UInt32 magic 0xABCD0005
+12  UInt32 size-or-variant word
```

The word at offset 12 is, for the LZ4 (0x100), zlib (0x205) and LZFSE-family (0x801, 0x802, 0x891)
algorithms, the effective size of the state backing store: the maximum of the required size for the
algorithm and the size passed to `compression_stream_init_with_state_buffer`. Required sizes:

| Operation | Algorithm | Required size |
| --- | --- | --- |
| any | 0x100 | 295228 |
| encode | 0x205 | 0 (no fixed requirement) |
| decode | 0x205 | 459080 |
| encode | 0x801 | 2257368 |
| encode | 0x802 | 1637848 |
| encode | 0x891 | 2157368 |
| decode | 0x801, 0x802, 0x891 | 1620288 |

For LZVN-family algorithms (0x900, 0x901) the word is a variant constant instead of a size:
encode 0x900 → 0x100100, encode 0x901 → 0x90100, decode either → 0x80100.

### compression_stream_init(stream, operation, algorithm)

Validates the algorithm (must be one of the stream-supported algorithms), the operation, and that
`stream.state` is nil; allocates state memory, writes the header, and returns
COMPRESSION_STATUS_OK. Returns COMPRESSION_STATUS_ERROR otherwise.

Stream-supported algorithms: 0x100, 0x205, 0x306, 0x801, 0x802, 0x891, 0x900, 0x901, 0xB02.
(COMPRESSION_LZ4_RAW 0x101, LZBITMAP, LZMESH, LZRAVEN are not stream algorithms.)

### compression_stream_init_with_state_buffer(stream, operation, algorithm, buffer, size)

Uses caller-provided memory for the state. Validation: `size` must be at least 16 (enough for the
header); smaller sizes return COMPRESSION_STATUS_ERROR. The function zeroes the stream structure's
buffer fields, stores the buffer pointer in `stream.state`, zeroes the first 8 bytes of the buffer,
writes the magic at offset 8 and the passed size at offset 12, then performs the equivalent of
`compression_stream_reinit`. Correct usage requires `size` at least the algorithm's required size.

### compression_stream_reinit(stream, operation, algorithm)

Resets an existing stream's state in place so it can be reused, possibly for a different operation
or algorithm. Supported algorithms: 0x100, 0x205, 0x801, 0x802, 0x891, 0x900, 0x901 — notably not
0x306 (LZMA) or 0xB02 (Brotli), which return COMPRESSION_STATUS_ERROR. The size word at offset 12 is
recomputed as the maximum of the existing word and the new requirement for size-recording algorithms.

### compression_stream_get_state_size(stream) / get_encode_state_size / get_decode_state_size

`compression_stream_get_state_size` reads the stream's state pointer: nil state → 0; algorithms
0x100, 0x205, 0x801, 0x802, 0x891 → the word at offset 12; anything else (including LZVN) → 0.

`compression_stream_get_encode_state_size(algorithm)`:
0x100 → 295228, 0x801 → 2257368, 0x802 → 1637848, 0x891 → 2157368, 0x900 → 1048832, 0x901 → 590080,
everything else → 0.

`compression_stream_get_decode_state_size(algorithm)`:
0x100 → 295228, 0x205 → 459080, 0x801/0x802/0x891 → 1620288, 0x900/0x901 → 524544, else → 0.

### compression_stream_is_state_valid(state)

Takes the state memory pointer itself, not the stream. Returns 1 when the pointer is non-null, the
operation word is 0 or 1, and the magic word equals 0xABCD0005; returns 0 otherwise. Pure memory
validation: any memory satisfying these checks is "valid" regardless of provenance.

### compression_stream_identify_algorithm(data)

Inspects the first bytes of a compressed stream and returns the algorithm constant or -1 as
`compression_algorithm(rawValue: 0xFFFFFFFF)`. Detection order and rules, all on the first four
bytes interpreted little-endian:

1. LZFSE: bytes are exactly `bvx$`, `bvx-`, `bvx1`, `bvx2` or `bvxn` → 0x801.
2. LZMA: bytes are `FD 37 7A 58` (xz magic) → 0x306.
3. LZ4: bytes are `bv4$`, `bv4-` or `bv41` → 0x100.
4. LZVN: bytes are exactly `0E 16 16 0E` → 0x900.
5. LZBITMAP: `(first4 & 0xF0FFFFFF) == 0x004D425A` → 0x702 (top nibble of the fourth byte ignored).

zlib, LZMA's raw form, Brotli and LZRAVEN are never identified. Anything else → -1.

### compression_stream_process / compression_stream_destroy

`compression_stream_process` consumes from `src_ptr`/`src_size` into `dst_ptr`/`dst_size`, updating
the pointers and sizes in place, and returns OK, END (all output produced after finalization) or
ERROR. With COMPRESSION_STREAM_FINALIZE the stream produces its complete output. The platform's
dispatcher applies one rule to every family, encoding and decoding alike: when the family reports
OK but neither `src_ptr` nor `dst_ptr` moved, the call returns `-(flags & COMPRESSION_STREAM_FINALIZE)`,
that is ERROR on a finalizing call and OK otherwise.

Encoding, call by call (`EncodingParityTests`), for every chunking of input and output:

- **ZLIB (0x205).** zlib 1.2.5 `deflateInit2_(5, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY)`; each call
  runs one `deflate` with `Z_NO_FLUSH`, or `Z_FINISH` once a call has carried FINALIZE (sticky).
  `Z_OK` and `Z_BUF_ERROR` are OK, `Z_STREAM_END` is END, and every call after END is ERROR. zlib
  keeps up to 16 bits back and releases output two bytes at a time.
- **LZ4 (0x100).** Input is staged in 64 KiB blocks, each encoded when full or on any finalizing call
  (an empty stream is `bv4-` of length 0 and `bv4$`); a block is compressed (`bv41`) when that is
  smaller, otherwise stored. One hash table serves all blocks, its positions moved down by 64 KiB
  from the third block on, so matches reach into the previous block. FINALIZE is not remembered; a
  call offering input after END is ERROR.
- **LZVN (0x900, 0x901).** Output starts with `0e 16 16 0e`. Input fills a 256 KiB window; each pass
  encodes up to 400 bytes short of the staged input (8 once input is complete), so the output
  depends on the chunking. At the end the pending match is written, then the remaining literals and
  the end-of-stream opcode. A finalized stream of fewer than 4 bytes is ERROR.
- **LZFSE (0x801, 0x802, 0x891).** Input fills a 0xC0000-byte window; matching starts once 4096 bytes
  are staged and stops 400 bytes short of the staged input, so the output depends on the chunking.
  Input that ends below 4096 bytes before matching starts becomes one LZVN or stored block. The LZVN
  fallback hashes 14 bits for every variant. Output drains from a 0xC0000-byte buffer; the window
  slides once 0x60000 bytes are staged and matching is past 0x80000.
- **LZMA (0x306).** liblzma 5.4.3 `lzma_easy_encoder(preset 6, LZMA_CHECK_NONE)`; each call runs
  `lzma_code` with `LZMA_RUN`, or `LZMA_FINISH` once FINALIZE has been seen (sticky). LZMA2 chunks are
  coded into a private buffer and released when complete, so output arrives in bursts of about 61
  KiB. After FINISH starts, a call whose input size differs from what the previous call left is
  ERROR.
- **Brotli (0xB02).** As documented under COMPRESSION_BROTLI.

`compression_stream_destroy` releases the state and returns OK. State memory allocated by
`compression_stream_init` is released by destroy. For streams initialized with a caller-provided
state buffer, KCompression leaves the buffer in the caller's ownership. (The reference
implementation releases the memory unconditionally; callers there must not free it themselves.
KCompression's ownership split is a deliberate deviation so that caller-allocated memory is never
released behind the caller's back.)

## 3. Container and block formats

### LZ4 frame format (COMPRESSION_LZ4)

Sequence of blocks. Compressed blocks start with magic `bv41` (0x62 0x76 0x34 0x31) followed by
raw and compressed sizes as little-endian UInt32; uncompressed blocks use magic `bv4-` with the raw
size; the stream ends with an `bv4$` end marker block. Raw LZ4 block encoding follows the standard
token/literal/match sequence format with 4-byte minimum matches, maximum distance 65535, and the
final sequence containing only literals.

Encoder (byte-exact with the platform for 0x100 and 0x101):
- Sequence encoder. A 4096-entry table maps h = ((w * 0x9e3779b1) mod 2^32) >> 20 of a 4-byte
  little-endian word w to (last position, last word); every entry starts as position 0x80000000,
  word 0. Positions are 32-bit offsets from a base. The search starts at the pending literals and
  takes five positions p..p+4 per step from one 8-byte load: record p, record p+1, check p, record
  p+2, check p+1, record p+3, check p+2, record p+4, check p+3, check p+4 (record = remember the
  entry, then store this position and word; check = the remembered word equals this word and
  this position minus the remembered position is 1..65535). Then p += 5 while p is before the
  search end (block end - 128); the first step runs even at the search end. On a match the length
  grows from 4 in 8-byte comparisons, at least once and then while the end is before the search
  end, to the first differing byte; then backward while the start is after the pending literals,
  its source is after the base and the preceding bytes agree. Sequences need output room (128
  bytes short of the capacity) for the token, literals, 2-byte distance and length bytes (L >= 15:
  one byte plus (L - 15) / 255; likewise M - 4 >= 15); otherwise encoding stops at the last whole
  sequence. Searching resumes at the match end while that is before the search end and output is
  short of the 128-byte margin. A capacity below 128 encodes nothing. The block ends with one
  literal run of the remaining bytes when 1 + run (+ 1 + (run - 15) / 255 when run >= 15) is less
  than the remaining capacity.
- Raw (0x101): empty input encodes to nothing (0). Runs of at most 0x7ffff000 bytes use a fresh
  table with the run start as base; only the last run ends with the literal run, earlier runs
  carry their unmatched tail into the next (failing when 64 KiB or more remain); an incomplete last
  run fails.
- Frame (0x100): one table for the whole input with the input start as base. Each 64 KiB block
  needs 12 bytes of capacity left; it is encoded into the capacity less 12 and kept as `bv41`
  (block size, payload size, payload) when all of it was encoded into a nonempty payload with
  payload + 4 < block size; otherwise it is stored as `bv4-` (block size, bytes), failing when
  that does not fit. After a block, once 0x60000000 or more input bytes lie past the base, the
  base moves up 0x40000000 and every table position below it becomes 0x80000000 (others drop by
  0x40000000). `bv4$` ends the frame (needs 4 bytes); empty input is just `bv4$`.

Stream decoding (0x100 only; 0x101 has no stream API) follows the platform's stream decoder
(`LZ4StreamDecoder`), whose state memory starts zeroed. A block header is gathered in pieces: four
bytes, then up to 8 (`bv4-`) or 12 (`bv41`) once the magic is known; `bv4$` returns END at once,
consuming only its four bytes, and every later call returns END. Any other magic, a raw block over
64 KiB, or a compressed block whose payload or decoded size field exceeds 64 KiB is an error. The
block body (raw bytes, or the payload) is gathered whole before anything is produced. A payload is
then decoded into a 64 KiB + 128 byte block buffer placed right after a 64 KiB history, the way
`lz4_decode` does: a truncated length or literal run, an offset of zero or a missing offset fail;
the decoded-size field is not checked; output that would pass the block buffer is cut at its end;
the block may end after any literal run or match. Output is copied out of the block buffer as space
allows; once all of it has left, the first 64 KiB of the block buffer (whatever a short block left
there from earlier blocks included) are copied over the history and the next header is read. Every
call matches the platform for any chunking (`StreamDecodingChunkingParityTests`).

### COMPRESSION_ZLIB

Raw DEFLATE bitstreams (RFC 1951) with no zlib or gzip wrapper. Decoding tolerates truncation the
same way the platform implementation does for the buffer API.

The buffer API accepts 0x200-0x209 in both directions: levels 0-9 (COMPRESSION_ZLIB is 0x205, level
5). Encoding is byte-exact with the platform: zlib's deflate with window bits 15 (raw), memory level
8 and the default strategy, run over the whole input at once. The encode fails unless the stream
fits with at least one byte of capacity to spare.
- Configuration (good, lazy, nice, chain): 1 (4, 4, 8, 4), 2 (4, 5, 16, 8), 3 (4, 6, 32, 32) greedy;
  4 (4, 4, 16, 16), 5 (8, 16, 32, 32), 6 (8, 16, 128, 128), 7 (8, 32, 128, 256), 8 (32, 128, 258,
  1024), 9 (32, 258, 258, 4096) lazy (matches of 3 farther than 4096 are dropped).
- Hash 15 bits, shift 5, over a 64 KiB window that slides 32 KiB when the position reaches 32 KiB +
  (32768 - 262); bytes past the data are zeroed up to 258 ahead as zlib does (they can affect which
  candidate wins near the end of the input). Blocks end after 16383 symbols and at the end.
- Level 0 is zlib's original stored strategy (before zlib 1.2.11): a stored block is cut when it
  would reach 65531 bytes or when the window is about to slide, giving blocks of 65531, then 32773,
  then 32768 bytes for long inputs.
- Block choice: stored when its length + 4 is at most the dynamic and static estimates (in bytes,
  (bits + 3 + 7) / 8), else static when that estimate is no larger than the dynamic one, else dynamic.
  Huffman trees use zlib's heap order (ties broken by depth), its bit-length overflow repair and
  its run-length coding of code lengths.

Stream decoding is not zlib's `inflate` but the platform's own raw-DEFLATE decoder
(a fast pass, `zlibDecodeBuffer`, and a careful one, `zlibDecodeBufferSafe`, in `ZlibStreamDecoder`). Each
loop of a call copies input into a 64 KiB staging buffer and lets the decoders write at most the
caller's remaining output space (and what the 128 KiB window has free). A fast decoder runs when 9
or more bytes are staged, limited to all but the last 64 bits (it may finish an element using bits
past that limit, since it loads eight real bytes at a time); its errors fail the call at once. The
context (and both code tables) is then saved and a careful decoder runs over all staged bits,
zero-filling loads past them; if it reads past the staged bits or fails, the saved context is
restored, so such errors surface only once the fast decoder reaches them. Consumed whole bytes leave
the staging buffer, decoded bytes go to the caller, and the window keeps the last 64 KiB. A call
returns END once the final block's end is decoded, ERROR when a round produces nothing with the
staging buffer full, and loops while the caller still has both input and output. Decoder details:
a block header needs 3 bits, a stored header 16 bits before alignment (LEN is read, NLEN skipped
unchecked), a stored block copies whole available bytes; a dynamic header is read all at once or
retried later — insufficient bits and a repeat running past 319 lengths are both "retry", never an
error; codes are built without completeness checks (entries a code does not reach keep earlier
blocks' values, zero at first) and a repeat-previous code repeats the last literal length, not a
zero; literals, lengths and distances resume across a full output; a length code of 30 or more, a
distance code of 30 or more, a distance past the decoded data and block type 3 are errors. The
code-length table is built over the `next_code` words of its own canonical assignment, and entries
an incomplete code-length code leaves unwritten beyond those words are uninitialized stack memory
on the platform: streams whose damaged headers read such entries cannot be matched (KCompression
reads them as zero and reports them through `compressionStreamReadUndefinedPlatformMemory`). Every
other call matches the platform for any chunking (`StreamDecodingChunkingParityTests`).

### COMPRESSION_LZMA

xz container format: stream header magic `FD 37 7A 58 5A 00`, stream flags 0x0000 (check type NONE),
one or more blocks using the LZMA2 filter (0x21), index, and stream footer ending with `59 5A`
("YZ"). Encoded output uses LZMA2 uncompressed chunks for inputs that do not compress and compressed
chunks otherwise; both forms are valid xz and decode through any conforming xz decoder.

Encoder (byte-exact with the platform). The xz stream has check type NONE and, unless the input
is empty (then no block: an empty index follows the stream header), one block whose header carries
both sizes (flags 0xC0) and the LZMA2 filter (0x21, property 0x16 = 8 MiB). The header's size is
fixed before encoding from the worst-case compressed size n + 3 * ceil(n / 65536) + 1, so it may
end in padding; the actual compressed size is written. If the LZMA2 data exceeds that bound, the
block holds stored chunks of 64 KiB instead (0x01 first, then 0x02, then 0x00) with dictionary
property 0x00.

LZMA2 data: preset 6 (dictionary 8 MiB, lc 3, lp 0, pb 2, nice length 64, binary-tree match
finder with 2/3/4-byte CRC-32-based hash heads and depth 48, optimal parsing over 4096 positions).
A chunk covers at most 2 MiB of input and stops before the next symbol once compressed bytes +
pending range-coder bytes (cache size + 4) reach 61439; a chunk that did not shrink is stored
(control 1 for the first, else 2; the following compressed chunk resets the state, 0xA0). The
first compressed chunk is 0xE0 (dictionary reset, properties 0x5D), or 0xC0 after a stored first
chunk; later ones 0x80. A 0x00 byte ends the data. The first byte of the input is coded as a
literal before parsing starts.

Two timing details matter for exactness: the range coder renormalizes before each symbol (so the
last symbol's byte shift is still pending at the chunk-size check), and applies a symbol's
probability updates only after the symbol, so a length price table refreshed while coding a length
(every 63 lengths per position state) is computed from the probabilities before that length.
Distance prices refresh at the start of a parse after 128 new-distance matches, align prices after
16 matches with distance slots 14 and up.

LZMA streams are supported by the stream API in both directions. Encoding buffers its input and
encodes when the stream is finalized. LZMA is not accepted by `compression_stream_reinit` (returns
COMPRESSION_STATUS_ERROR).

Stream decoding is the system liblzma 5.4.3. Init calls `lzma_auto_decoder(strm, UINT64_MAX, 0)`,
and every `compression_stream_process` calls `lzma_code(strm, LZMA_RUN)` on the caller's buffers,
whatever its flags; LZMA_FINISH is never passed. `LZMA_OK` and `LZMA_BUF_ERROR` → OK,
`LZMA_STREAM_END` → END, and every other code → ERROR. The consumed input and produced output of
the failing call are still reported. Once a stream has ended, `lzma_code` keeps returning
`LZMA_STREAM_END` without reading; once it has failed, it keeps returning `LZMA_PROG_ERROR`. The
generic rule still applies: an OK call that moves neither pointer while finalizing → ERROR.

The first input byte selects the format:

- 0xFD selects .xz, decoded as a single stream (no `LZMA_CONCATENATED`, so bytes after the stream
  footer are never read):
  - Every block filter liblzma decodes is accepted: LZMA2, delta, and the x86, PowerPC, IA-64, ARM,
    ARM-Thumb, ARM64 and SPARC branch converters, in chains of up to four.
  - CRC32, CRC64 and SHA-256 checks are verified. Reserved check IDs are skipped by their size.
- 0x4C ('L') selects one lzip member (version 0 or 1).
- Any other byte selects .lzma (LZMA_Alone) with picky header checks:
  - the dictionary size must be 2^n, 2^n + 2^(n-1), or all ones;
  - a known size must be below 2^38;
  - an end marker is allowed after a known size.

`LZMAStreamDecoder` and the files it builds on (`XZStreamDecoder`, `LZMA2ChunkDecoder`,
`LZMA1Decoder`, `LZMADictionaryDecoder`, `XZFilterDecoders`, `XZIntegrityCheck`) port that chain
state for state:

- The LZ layer decodes into a dictionary of at least 4096 bytes, rounded up to a multiple of 16,
  and copies out. The dictionary comes from `malloc`, as liblzma's does, so the 4 GiB an all-ones
  .lzma header or LZMA2 property 40 asks for is only reserved; pages are committed as decoding
  reaches them. If the allocation fails, the stream fails with ERROR at the point liblzma reports
  `LZMA_MEM_ERROR`: after the block header (.xz), the 13-byte header (.lzma) or the dictionary-size
  byte (lzip). It never traps (`LZMADictionaryAllocationTests`).
- With no output space left, the LZMA decoder still decodes the next symbol (consuming its input)
  before blocking on the write.
- The block decoder bounds input and output by the header's declared sizes.
- Branch converters hold back the unconverted tail of each chunk.
- The index is checked record by record against the blocks.

The range decoder normalizes lazily, before each bit, so liblzma consumes an input byte only when a
bit needs it, and resumes mid-symbol. The port decodes whole symbols instead:

- With fewer than 64 input bytes left, it logs probability updates.
- If the input runs out mid-symbol, it undoes the updates and stashes the bytes as consumed, then
  replays the symbol next call.
- It also models the one variable that resuming does not restore, `eopm_is_valid`:
  - a symbol resumed past its `is_match` bit does not re-run the end-marker check;
  - one resumed at `SEQ_EOPM` skips the validity test.

Every call matches the platform for any chunking (`StreamDecodingChunkingParityTests`). This covers
the platform's own .xz output and the .xz (each check, each filter), .lzma and lzip streams
that `SystemLZMAStreamFixtures` builds through the system liblzma, valid, truncated, corrupted and
with trailing bytes.


### COMPRESSION_BROTLI

RFC 7932 brotli streams. The platform embeds Google's brotli 1.0.9 (`BrotliEncoderVersion` returns
0x1000009; its encoder has no 1.1+ dictionary hashers such as H58/H68), and KCompression's encoder
is a transcription of that encoder's quality 0-9 paths, byte-exact with the platform.

Buffer API. Algorithm values 0xB00 through 0xB09 are all accepted, by both directions;
`COMPRESSION_BROTLI` (0xB02) is one of them. `brotli_encode_buffer` calls
`BrotliEncoderCompress(quality = low byte, lgwin = 22, BROTLI_MODE_GENERIC)`, so the low byte is the
brotli quality. 0xB0A and above return 0. The result follows `BrotliEncoderCompress`:

- Empty input encodes as the single byte 0x06 (any capacity of at least 1).
- `BrotliEncoderMaxCompressedSize(n)` is `n + 2 + 4 * (n >> 14) + 3 + 1` (2 for n = 0).
- The compressed stream is returned when it fits the capacity and is no larger than that bound.
  Otherwise, when the capacity is at least the bound, the input is returned wrapped in uncompressed
  meta-blocks under a 1 KiB window (`MakeUncompressedStream`: `21 03`, then per chunk of at most
  16 MiB a 3- or 4-byte header and the bytes, then `03`); else the result is 0.

Stream API. Only 0xB02 initializes (other levels and `compression_stream_reinit` return
`COMPRESSION_STATUS_ERROR`). The encoder runs quality 2, lgwin 22, no size hint, and every call
drives `BrotliEncoderCompressStream` with `BROTLI_OPERATION_PROCESS`, or with
`BROTLI_OPERATION_FINISH` once any call has passed `COMPRESSION_STREAM_FINALIZE` (the flag is
sticky). A call returns `COMPRESSION_STATUS_END` when finalizing and the encoder has finished and
drained, `COMPRESSION_STATUS_OK` otherwise, and `COMPRESSION_STATUS_ERROR` on misuse (input after
the end). KCompression drives the same state machine incrementally, so the meta-block boundaries
follow the caller's input chunking exactly as on the platform: a 16 KiB input block that fills
during a non-final call is encoded with ISLAST unset, and the last block of a call that finalizes
with no input left is encoded as the last meta-block.

Stream decoding runs brotli 1.0.9's `BrotliDecoderDecompressStream` with
`BROTLI_DECODER_PARAM_LARGE_WINDOW` set, ported state for state (`BrotliStreamDecoder`):
`BROTLI_DECODER_RESULT_SUCCESS` is END, NEEDS_MORE_INPUT and NEEDS_MORE_OUTPUT are OK, errors are
ERROR (and stay ERROR), and COMPRESSION_STREAM_FINALIZE is ignored apart from the dispatcher rule.
Per call: when input runs out mid-read, all remaining input is consumed and parked in an 8-byte
internal buffer that later calls extend one byte at a time; on any other return, whole bytes left in
the bit reader are given back, so consumption ends at the byte holding the next unread bit, and
bytes after the final meta-block are not consumed. Output leaves the ring buffer (sized to the
smallest power of two of at least 1 KiB covering the stream, up to the window) when input runs out,
when the ring buffer fills, and at the end of the stream; a corrupted stream reports ERROR in the
call that reaches the damage, after whatever earlier flushes produced. Every call therefore matches
the platform for any input and output chunking (`StreamDecodingChunkingParityTests`).

While commands are decoded, a step (one command prefix with its extra bits, one literal, one
distance with its extra bits) that starts with at least 28 bytes of input left reads without
checking for the end of the input: it fills the 64-bit accumulator with every whole byte it has room
for, at most twice per step, so at least 57 bits are present before a symbol (15 bits at most) or a
group of extra bits (48 at most for a command, 32 for a distance) is read. A step that starts with
less input, a block switch, and a distance with more than 32 extra bits go through the checked
reader, which can stop and report NEEDS_MORE_INPUT. Both readers take the same bits, and whole
unread bytes go back to the input when a call ends, so the choice changes neither the output nor
what a call consumes. A copy whose source and destination do not overlap and do not reach the end
of the ring buffer is moved in 16-byte pieces when it is at most 32 bytes long; the bytes written
past its end are within 16 bytes ahead of the new position, where no distance reaches (the largest
distance is the window less 16), or in the 42 bytes of slack allocated past the ring buffer.

Encoder structure (brotli 1.0.9, with the parameters the platform uses):

- Window bits 22 (stream header bits `1011`); `lgblock` is 22 for qualities 0-1, 14 for 2-3,
  16 for 4-8 and 18 for 9. Distance parameters NPOSTFIX = NDIRECT = 0 (64 distance symbols,
  maximum distance 0x3FFFFFC); literal context mode is always UTF8.
- Qualities 0 and 1 compress the input directly in fragments of at most 4 MiB
  (`BrotliEncoderCompressStreamFast`) with a zeroed `int` hash table of 256 up to 2^15 (quality 0,
  odd bit counts only) or 2^17 (quality 1) entries, the smallest power of two at least the
  fragment size. Quality 0 emits meta-blocks of 96 KiB that may grow by
  64 KiB blocks up to 1 MiB when `ShouldMergeBlock` accepts them, with a literal code from a
  sampled histogram and a 64+64-symbol command/distance code adapted from the previous block's
  command histogram (seeded with `kCmdHistoSeed`; the first block uses the built-in default code).
  A symbol absent from a block's histogram keeps its previous code length. Quality 1
  collects commands per 128 KiB block, hashing 4 bytes (table
  bits up to 15) or 6 bytes, and reproduces brotli's rehash quirk: after the first copy of a match
  the position before the end is hashed at byte offset 0 rather than 2. A fragment whose output
  exceeds `31 + 8 * size` bits is replaced by an uncompressed meta-block.
- Qualities 2-9 copy input into the ring buffer (2^23 bytes plus a 2^lgblock tail, seven zero
  bytes after the data) and call `EncodeData` for each full input block and at the end. Commands
  accumulate across blocks until the meta-block would exceed 8 MiB or 1 MiB of literals or
  commands, or, below quality 4, until literals plus commands reach 0x2FFF. A pending command
  without a trailing insert is first extended over the new block when it continues the same
  distance (`ExtendLastCommand`; the length code is recomputed adding the raw 7-bit delta field).
- Match finding (`CreateBackwardReferences`): greedy search with up to four one-byte lazy steps
  (taken when the next position scores at least 175 more), sparse hashing after 64 (quality 9:
  512) literals without a match, and the static dictionary probed through the 32768-slot
  `kStaticDictionaryHash` table (two slots per 14-bit bucket, ten cutoff transforms) when no
  better match exists, until fewer than 1 in 128 lookups have matched. Hashers: quality 2 H2
  (2^16 buckets, 5-byte hash, one slot), 3 H3 (2^16, two slots, no dictionary), 4 H4 (2^17, four
  slots) or H54 (2^20, 7-byte hash, no dictionary) when the size hint is at least 1 MiB; 5-9 H5
  (4-byte hash, 2^14 buckets below quality 7, else 2^15, 2^(q-1) entries per bucket with 16-bit
  wrapping counters) or H6 (5-byte hash, 2^15 buckets) when the size hint is at least 1 MiB;
  4, 10 or 16 last distances checked (qualities 5-6, 7-8, 9). One-shot encodes pass the input
  size as the size hint; streams take it from the first block (`UpdateSizeHint`).
- Meta-block storage: a meta-block is stored uncompressed when `ShouldCompress` rejects it (fewer
  than `bytes / 256 + 2` commands, over 99% literals and sampled literal entropy above 7.92 bits)
  or when its compressed form exceeds the input by more than 4 bytes; the distance cache is then
  restored. Quality 2 uses `BrotliStoreMetaBlockFast` (static command and distance codes when it
  has at most 128 commands, else 14-bit-limited codes from the fast tree builder), quality 3
  `BrotliStoreMetaBlockTrivial`, and qualities 4-9 greedy block splitting
  (`BrotliBuildMetaBlockGreedy`: literal blocks of 512 symbols with split threshold 400, commands
  1024 / 500, distances 512 / 100) with RLE-optimized histograms. Qualities 5-9 choose 1, 2, 3 or
  13 literal contexts from UTF-8 prefix bigram statistics (13-context complex map only when the
  size hint is at least 1 MiB; 3 contexts only from quality 7).
- Entropy estimates use brotli's `kBrotliLog2Table`: single-precision literals widened to double,
  not exact `log2` values.

Decoding implements the full RFC 7932 format: stream-header and meta-block-header structure
(window-bits parsing, metadata and empty meta-blocks, length validation rules, byte alignment),
uncompressed meta-blocks, and complete compressed meta-block decoding — simple and complex prefix
codes, block-type/block-count switching for literals, insert-and-copy lengths and distances,
context modes and context maps, distance parameters NPOSTFIX/NDIRECT, the last-distance ring
buffer (initialized to 16, 15, 11, 4; distance code 0, explicit or implicit, never pushes onto it,
nor do static-dictionary references), and static-dictionary references with the 121 transforms.
Platform-encoded output decodes byte-exactly at all tested sizes and data shapes.

Prefix-code construction details worth noting:

- Code lengths for the code-length alphabet are read in the fixed permutation order, four bits at
  a time LSB-first decoded through the fixed variable-length code (length 0–5 per entry). Reading
  stops as soon as the Kraft space of 32 units fills exactly; unread entries are implicitly zero.
  The table is valid exactly when exactly one entry is nonzero or the space filled exactly.
- Symbol code lengths then use symbols 0–15 as literal lengths, 16 as repeat-previous-nonzero
  with 2 extra bits, 17 as repeat-zero with 3 extra bits. Repeats emit incrementally: a chained
  repeat modifies the count by (count - 2) << extra_bits + delta + 3, and only the delta over the
  previous emission is written each time. Termination (alphabet filled or Kraft space of 32768
  units exactly complete) is re-checked after every emission, so a repeat chain that exactly
  completes the alphabet ends reading immediately — the following bits belong to the next
  structure. The final Kraft space must be exactly zero-filled; overshoot or undershoot is
  invalid.
- Canonical decoding walks bit-by-bit MSB-first over counts-per-length plus symbols sorted by
  (code length, symbol value).

### COMPRESSION_LZVN

Opcode-stream format; decoding implements the full opcode set. The buffer API accepts 0x900 and
0x901 in both directions (they decode identically).

Encoder (byte-exact with the platform): inputs under 8 bytes and capacities under 8 encode to
nothing (0). The hash width is 14 bits for 0x900 and 11 for 0x901. Each bucket keeps the last
four positions and 4-byte little-endian values, newest first, all starting as position 0 with the
input's first four bytes; position p hashes to ((value(p) & 0xffffff) * 0x9e3779b1 mod 2^32) >>
(32 - bits). Positions 0 through length - 9 are visited in order and entered in their bucket
after being examined; positions inside an already emitted match are not examined.

Candidates at a position: each bucket entry whose value agrees in at least the low three bytes
with distance 1..65535, and the previous match distance when the four bytes there agree in at
least three. A candidate grows forward four bytes at a time while all four agree and the next
four lie before the input end (stopping at the first differing byte), then backward while its
start is after the pending literals, its source after the input start and the preceding bytes
agree. Gain = length - 2 (distance < 0x600), - 3 (larger) or - 1 (previous distance). A candidate
replaces the best when its gain is larger, or equal with an end more than one byte further; the
first one is taken when its gain is positive, or zero with an end past position 1.

Decisions: the best candidate becomes pending. If a match is already pending and the new one
starts before the pending one ends, the one with the larger gain (pending on ties) is emitted
and nothing stays pending; otherwise the pending one is emitted and the new one becomes pending.
With no candidate and at least 400 bytes since the pending literals began, the pending match is
emitted, or with none pending 271 literals are (0xE0 0xFF + bytes). A match pending at the end is
not emitted. The remaining literals follow (chunks of 271 as 0xE0 n-16, then 0xE0|n), then the
end marker 06 00 00 00 00 00 00 00.

Emitting a match: literals before it as 0xE0 n-16 chunks while 16 or more remain, then 0xE0|n
when 4 or more remain; the last L (0..3) literals ride in the match opcode. The first length
part is min(M, 10 - 2L). Opcodes: same distance as the previous match: 0xF0|len when L = 0,
else L<<6 | (len-3)<<3 | 6; distance <= 0x5FF: L<<6 | (len-3)<<3 | D>>8, then D & 0xFF; distance
< 0x4000 with M <= 34 and M longer than the first part: 0xA0 + (L<<3) + ((M-3)>>2), then LE16
((M-3)&3 | D<<2), covering the whole match; otherwise L<<6 | (len-3)<<3 | 7, then LE16 D. The
literals follow, then the rest of the match as 0xF0 n-16 chunks of up to 271 and a final 0xF0|n.
Writes stay below the capacity less 8: literal runs need 10 bytes to spare beyond themselves, a
match 8 after its literals; the first emission that does not fit ends the search, and the encode
fails unless all remaining literals still fit.

Stream decoding (0x900 and 0x901 alike) follows the platform's `lzvnStreamDecode` (`LZVNStreamDecoder`).
Each loop of a call copies as much input as fits into a 256 KiB input buffer, slides the 256 KiB
output buffer down (keeping 64 KiB before the decode position) once 128 KiB of it have been copied
out, decodes, copies decoded bytes out, and slides the input buffer down once 128 KiB of it are
consumed; it repeats while input was taken or output given. Input is taken even after the end of
stream (and while returning END). Decoding is `lzvnDecode`, an LZVN opcode decoder with
result codes: it records its position at the start of every opcode except end-of-stream (so a truncated
end-of-stream opcode backs up to the opcode before it), needs each opcode with its literal plus one
byte of the next opcode (`nop`: two bytes, end-of-stream: all eight), splits a literal or match at
the end of the output buffer and resumes it on the next decode (a resumed literal that is not
followed by a further input byte loses its saved remainder), checks the distance of literal-and-match
opcodes (zero or past the buffer start fails) but not of the match-only opcodes, and fails on the
undefined opcodes 0x1E, 0x26, 0x2E, 0x36, 0x3E, 0x70-0x7F and 0xD0-0xDF. A call returns END once the end of stream is
decoded and all output copied out, ERROR when a decode in it hit an undefined opcode or bad distance,
or when no progress was possible on truncated input after the stream was finalized, and OK otherwise.
Every call matches the platform for any chunking (`StreamDecodingChunkingParityTests`).

### COMPRESSION_LZFSE

Block-magic container: `bvx1` compressed v1, `bvx2` compressed v2, `bvxn` LZVN (raw size, payload
size, LZVN payload), `bvx-` stored (size, bytes), `bvx$` end. Decoding implements all block kinds.
The buffer API accepts 0x801, 0x802 and 0x891 in both directions (one stream format).

Encoder (byte-exact with the platform). Parameters: 0x801 hash 14 bits, at most 10000 matches and
40000 literals per block; 0x802: 10 bits, 2000 / 8000; 0x891: 14 bits, 3750 / 15000.
- Inputs under 4096 bytes: when the input has at least 8 bytes and the capacity at least 17, the
  LZVN encoder (11-bit hash for 0x802, 14-bit otherwise) codes it into the capacity less 16; a
  nonzero payload smaller than the input gives `bvxn` + `bvx$`. Otherwise, and whenever the
  larger-input path fails, the input is stored as `bvx-` + `bvx$` when it is at most 0x7ffffffe
  bytes and size + 12 fits; else the encode fails.
- Match search: each bucket ((v * 0x9e3779b1 mod 2^32) >> (32 - bits), v the LE32 at the position)
  keeps four positions and values, newest first, starting as position -4 * 262139, value 0.
  Positions 0 .. length - 9 are visited in order and entered after being examined; positions
  inside an emitted match are not examined. Entries with an equal value and distance <= 262139
  are measured from 4 bytes in 8-byte steps while the length is below length - position - 8 (only
  4 when that bound is under 5); the longest wins (first on ties), is capped at 235900, and grows
  backward while it stays after the pending literals with its source after the start. Then: 40 or
  more is emitted at once and any pending match dropped; else it becomes pending if none is; a
  pending match ending at or before it is emitted and it becomes pending; otherwise the longer
  (pending on ties) is emitted and nothing stays pending. With no match and 946 or more pending
  literal bytes, the pending match is emitted, or else 315 literals (as a zero-length match at
  distance 1). At the end the pending match, then the remaining literals, are emitted, the block
  is coded and `bvx$` appended (needs 4 bytes).
- Emitting: literal runs over 315 go out as runs of 315 (M 0, D 1); matches over 2359 as pieces of
  2359 (later pieces with L 0). A block holds at most max - 8 matches and needs literal count + L
  + 16 <= max literals; an emission that does not fit is undone, the block coded, and it is
  retried.
- Block (`bvx2`): literals padded with zeros to a multiple of 4; a distance equal to the previous
  one in the block becomes 0. Symbol counts normalize to 64 (L, M), 256 (D) and 1024 (literal)
  states: f = ((c * (2^31 / total) mod 2^32) >> (clz32(states) - 1) + 1) >> 1, at least 1 for a used
  symbol; the shortfall or excess goes to the first most frequent symbol when the excess is under
  a quarter of its frequency, otherwise the excess is removed from symbols above 1 in order,
  (f - 1) >> s each, for s = 3, 2, 1, ... Encoder tables: per used symbol in order, k = clz(f) -
  clz(states), threshold (f << k) - states, deltas offset - f + (states >> k) (state >= threshold,
  k bits) and offset - f + (states >> (k - 1)) (k - 1 bits). Encoding a symbol writes the low bits of
  the state and moves to delta + (state >> bits). Bits accumulate upward in a 64-bit word; a flush
  writes the whole bytes, a finish rounds up (the header records bits - (whole bytes * 8) + 7).
  The frequency tables (L, M, D, literal) follow the 32-byte header as variable-length codes
  (value 0: 2 bits 00; 1: 2 bits 10; 2: 3 bits 001; 3: 3 bits 101; 4-7: 5 bits 00011 + (v - 4) << 3;
  8-23: 8 bits 0111 + (v - 8) << 4; larger: 14 bits 1111 + (v - 24) << 4), padded to a byte. Then the
  literal payload: from the last literal backward, four at a time on states 3, 2, 1, 0 (all
  starting at 0), flushing after each four; then 8 zero bytes and the L/M/D payload: from the last
  match backward, D extra bits, D state bits, M extra, M state, L extra, L state (states starting
  at 0), flushing after each match. Room: the block needs 752 bytes free at its start, 16 before
  every literal or match step, and 8 before the L/M/D payload.

Stream decoding (0x801, 0x802 and 0x891) follows the platform's `lzfseStreamDecode`
(`LZFSEStreamDecoder`). Its state holds a 768 KiB input buffer followed by a 768 KiB output buffer.
Each loop of a call copies as much input as fits, slides the output buffer down (keeping 256 KiB
before the decode position) once 384 KiB of it have been copied out, decodes, copies decoded bytes
out, and slides the input buffer down once 384 KiB of it are consumed; it repeats while input was
taken or output given. A decode that needs more input fails the call when the call finalizes with no
input left; a decode error fails the call at once, before that loop copies anything out. END comes
once the end-of-stream block is decoded and all output copied out. Decoding is the LZFSE block
state machine (`lzfseDecode`): block headers and, for `bvx1`/`bvx2` blocks, the header plus both payloads are needed
whole before a block starts; literals are decoded up front; L/M/D symbols then run until the output
buffer is full, saving a split literal or match to resume. Checks: frequency-table sums, state
ranges, at most 10000 matches and at most the variant's literal limit per block (40000, or 15000
for 0x891), each literal run ending within that limit (reference lzfse allows 64 more), and every distance within the output
written so far (the first distance of a block must be explicit). FSE tables are rebuilt in place, so
entries a short frequency table leaves unset keep earlier blocks' values. `bvxn` blocks run the
platform LZVN opcode decoder (`LZVNOpcodeDecoder`) with the block's payload and raw sizes as limits;
its undefined-opcode and bad-distance results fail the stream, and a split literal or match is not
carried over to the next decode. `bvx-` blocks copy what input and output allow. Every call
matches the platform for any chunking (`StreamDecodingChunkingParityTests`).

This is the 27 release's behavior. In the 26 release a decode that needs more input fails every
finalizing call, whether or not the caller still holds input: one finalizing call given more than
768 KiB of an LZFSE stream takes 768 KiB, produces nothing and returns an error, where the 27
release decodes the stream. Without the finalize flag both releases decode it.

## 4. Swift overlay filters

The Swift overlay wraps the stream API in two classes. `OutputFilter` is pushed data and hands its
output to a closure; `InputFilter` pulls its input from a closure and is asked for output.

### 4.1 Types

- `Algorithm` is a `CaseIterable`, `RawRepresentable` enum over `compression_algorithm` with the
  cases `lzfse`, `zlib`, `lz4`, `lzma`, `lzbitmap` and `brotli`.
- `FilterOperation` is a `RawRepresentable` enum over `compression_stream_operation` with the cases
  `compress` and `decompress`.
- `FilterError` is an `Error` enum with the cases `invalidState` and `invalidData`.
- `OutputFilter` is a class:
  `init(_ operation: FilterOperation, using algorithm: Algorithm, bufferCapacity: Int = 65536, writingTo: @escaping (Data?) throws -> Void) throws`,
  `write<D: DataProtocol>(_ data: D?) throws`, `finalize() throws`.
- `InputFilter<D: DataProtocol>` is a class:
  `init(_ operation: FilterOperation, using algorithm: Algorithm, bufferCapacity: Int = 65536, readingFrom: @escaping (Int) throws -> D?) throws`,
  `readData(ofLength count: Int) throws -> Data?`.

### 4.2 Shared rules

- A filter owns one `compression_stream`, started by its initializer and destroyed with the filter.
- An initializer throws `FilterError.invalidState` when the stream API refuses to start a stream for
  the operation and algorithm. `Algorithm.lzbitmap` always does, for both operations, because
  LZBITMAP has no stream coder.
- An error status from the stream is thrown as `FilterError.invalidData`.
- An error thrown by the filter's closure passes through to the caller of `write`, `finalize` or
  `readData` unchanged.
- The buffer capacity is not validated. Zero is accepted by both initializers.

### 4.3 OutputFilter

- The filter allocates one output buffer of `bufferCapacity` bytes. Every stream call is given the
  whole buffer. Whatever the call wrote, if anything, is passed to the closure as one `Data` before
  the call's status is examined. Output therefore arrives in pieces of at most `bufferCapacity`
  bytes, while the input is still being written, and a decoder that fails still delivers what it
  decoded ahead of the failure before `invalidData` is thrown.
- `write` with non-empty data offers each contiguous region of the data to the stream, without the
  finalize flag, and keeps calling the stream until it has consumed the region.
- `write` with `nil` or with empty data is `finalize`.
- `finalize` calls the stream with no input and the finalize flag until the stream reports its end,
  then calls the closure once with `nil` and marks the filter finalized.
- `finalize` on a finalized filter does nothing: no closure call, no error. So does `write(nil)`.
- `write` with non-empty data on a finalized filter throws `invalidData`.
- A filter that is destroyed without having been finalized is finalized at that moment: the closure
  receives the remaining output and the closing `nil`. An error at that point, from the stream or
  from the closure, is discarded.
- When the closure throws, the piece it was given is lost and the stream keeps its position. A later
  `finalize` (or the one run at destruction) carries on from there.
- With a buffer capacity of zero no stream call can produce output; `finalize` throws
  `invalidData` and the closure is never called.
- Compressing no input produces the algorithm's encoding of empty input followed by `nil`.
  Decompressing no input throws `invalidData` from `finalize`.
- A truncated compressed stream throws `invalidData` from `finalize`, after the output decoded so
  far has been delivered. A stream that is not valid throws `invalidData` from the `write` that
  carries the invalid bytes and from every later `write` and `finalize`.
- Data written to a decoder after its stream has ended, without the filter having been finalized:
  the LZFSE and ZLIB decoders consume and ignore it, `write` returns normally, and a following
  `finalize` delivers `nil`. The LZ4, LZMA and Brotli decoders consume nothing and report the end
  again, so `write` never returns. `CompressionCompatibility.outputFilterWriteNeverReturnsPastStreamEnd27`
  (on by default) keeps that; turned off, `write` returns as soon as the stream has ended and the
  rest of the data is ignored.

### 4.4 InputFilter

- `readData(ofLength:)` requires a count above zero; zero or a negative count stops the program.
- The stream writes directly into the returned `Data`. A read keeps calling the stream until `count`
  bytes are produced or the stream reports its end, so every result holds exactly `count` bytes
  except the last one, which holds what was left (possibly zero bytes).
- Once the stream has reported its end, `readData` returns `nil` and the closure is not called
  again. Input that follows the end of a compressed stream is never looked at.
- The closure is called with `bufferCapacity` as its argument, and only when the stream has consumed
  everything the previous call returned. It may return any number of bytes.
- When the closure returns `nil` or empty data the input has ended: the closure is not called again
  and every later stream call carries the finalize flag.
- With a buffer capacity of zero the closure is still called (with `0`) and its data is used.
- Compressing no input (the first closure call returns `nil` or empty data) yields the algorithm's
  encoding of empty input.
- When the closure throws, the read throws that error and the bytes already produced by that read
  are lost with it; a later read calls the closure again and carries on.
- Once the stream has reported an error, that read and every later read throw `invalidData`, and
  the closure is not called again. This covers a stream that is not valid, a truncated stream
  (reported once the input has ended) and decompressing no input.

## 5. KCompressionCodec (Swift array entry points)

`KCompressionCodec` is this package's own Swift interface for image and rendition decoders; it is
not a platform API. It takes and returns byte arrays and throws `CompressionCodecError`
(`truncated` when the input ends early, `invalid` when it is damaged, `unsupported` for an
algorithm value it does not handle).

- `decode(_:decodedCount:algorithm:)` returns at most the first `decodedCount` bytes of the stream.
- `inflateZlib` requires the two header bytes of a zlib stream (method 8, no preset dictionary, the
  16-bit header a multiple of 31); `inflateRaw` takes the DEFLATE blocks alone. With
  `tolerateTruncation` both return what was decoded before the input ended.
- `decode` costs what the bytes asked for cost. For Brotli, LZFSE, LZ4 and LZMA it stops once
  `decodedCount` bytes are decoded: input past the point those bytes come from is neither read nor
  checked, so a stream that is cut or damaged further on still returns them, and the time and
  memory used do not grow with the rest of the stream. The stream API's Brotli decoder hands
  output over only when its ring buffer is full or its input runs out, so in one call it decodes
  up to one window of the stream however little room it has; `decode` instead gives the decoder a
  limit of `decodedCount` bytes, and the decoder stops at the first command or meta-block boundary
  at or after that many decoded bytes. The limit exists only for `decode`; the stream and buffer
  APIs never set it.
- A whole DEFLATE stream, when an output capacity is given and the stream decodes to between 1
  byte and that capacity without reading past the end of its input, is decoded by the buffer
  API's decoder. Every other DEFLATE input (one that ends early, is damaged, or does not fit) is
  decided by a second, block-by-block decoder, so the result or the error is the same whichever
  decoder produced it.
- A Brotli stream is decoded by the stream API's decoder in one call with room for `decodedCount`
  bytes and that limit. A stream that ends before the decoder stops at the limit returns its whole
  output; a decoder that fills the room returns those bytes, whether it stopped for more room or
  for more input. With `decodedCount` 0 the decoder stops at the first command of the first
  compressed meta-block, or at the first meta-block boundary after any decoded byte, and the
  result is empty. Otherwise a decoder
  that asks for more input is `truncated` and one that reports an error is `invalid`. An empty
  input is `truncated`.
- An LZFSE stream is first given to the buffer API's decoder with room for `decodedCount` + 1
  bytes. A stream that reaches its end-of-stream block in that room returns its output (at most
  `decodedCount` bytes); a decoder that stops with the room filled to its last byte returns the
  first `decodedCount` bytes. Every other LZFSE input is decided by the block-by-block decoder,
  which needs each block it decodes to be whole. The block-by-block decoder checks each block's
  declared decoded size, which the buffer API's decoder does not, so some damaged streams it
  would refuse decode to the buffer API's output.
- `CodecDecodingTests` holds the decoders to these rules on whole, cut and damaged streams at
  several capacities.
- An LZ4 frame is decoded block by block into one output. A `bv41` block's matches may copy from
  any byte already decoded, including bytes of earlier blocks (the frame encoder keeps one match
  table for the whole input, so its matches cross the 64 KiB block boundary); a match that reaches
  before the start of the output is `invalid`.
- `KCompressionBenchmark run --group codec` times each of these entry points against the buffer
  API on the same streams. Its `decode-leading` operation asks for the first 4096 bytes of a
  longer stream, against the platform filling a destination of that size.

## Private codec families

### zero_coder

`zero_coder_encode(dst, dstCapacity, src, srcSize) -> size_t` and
`zero_coder_decode(dst, dstCapacity, src, srcSize) -> size_t` — both take raw pointer plus size
pairs for destination and source and return the number of bytes written.

Format: the stream is a sequence of groups covering up to eight source bytes each. A group is one
bitmap byte followed by the nonzero bytes of the group in order. Bit i of the bitmap (bit 0 = first
byte of the group) is set when source byte i is nonzero. The final partial group sets its unused
high bits to 1; since no data bytes follow them, decoding a stream into the exact original length
terminates cleanly.

Encode semantics: fails (returns 0) when the destination capacity is less than 9, regardless of
input size. Full eight-byte groups are emitted while eight input bytes remain; after every full
group, including the last, at least nine bytes of output must remain, or the call fails (returns 0,
never a truncated stream). The trailing partial group then covers the remaining input bytes. The
output size of a group is 1 + popcount(bitmap).

Decode semantics: stops when the output buffer is full or the input is exhausted, whichever comes
first; a bit that is set with no input byte left to consume ends decoding. Clear bits produce zero
bytes without consuming input. Returns bytes written; there is no failure mode.

### LZBITMAP (buffer API, decode and encode byte-exact)

Buffer API only. The algorithm values 0x700, 0x701 and 0x702 (COMPRESSION_LZBITMAP) are encoder
levels 0, 1 and 2; all three decode the same way. Encode scratch size is 78,811 bytes at 0x700
and 545,755 at 0x701 and 0x702; decode scratch is 8,320 for all three.

**Stream.** The bytes 'Z' 'B' 'M' and a flags byte, then blocks, then an empty block (span 6,
size 0). The flags byte is at most 0xF with bit 3 set and its low two bits 0 or 1. Bit 0 selects
the block size (16 KiB when clear, 32 KiB when set); bit 2 selects 13 slots and plain mode nibbles,
otherwise 12 slots and run-length coded modes. Level 0 writes 0x0C, levels 1 and 2 write 0x09.

**Block.** A little-endian 24-bit span (header included) and 24-bit uncompressed size. A span of
size + 6 means the bytes follow verbatim. A compressed block (span at least 33) continues with
three 24-bit offsets from the block start: distances, escaped masks and modes. The literal pool
runs from byte 15 to the distances; the last 17 bytes hold the slot table. Offsets must satisfy
15 <= distances <= escapes <= modes <= span - 17.

**Rows.** A block is decoded in rows of eight bytes; it has ((size + 63) >> 3) rounded down to a
multiple of 8 rows, the last ones running past the size. Every row has a four-bit mode, packed
low nibble first. Modes 0, 1 and 2 take the row's literal mask from the next escape byte and read
a new distance of that many bytes (little-endian). Mode n >= 3 takes slot n - 3: a 10-bit code,
the mask in its low 8 bits and the distance size in its high 2 (3 is invalid). Slot i occupies
bits 10i to 10i + 9 of the slot table, least significant bit first. For each byte of the row a set
mask bit takes the next pool byte and a clear bit copies the byte `distance` back in the output,
which may reach into earlier blocks. The distance starts every block at 8.

**Mode run-length coding.** With flags bit 2 clear, the mode nibbles are run-length coded: the
value 15 repeats the previous mode 3 times plus the sum of the following count nibbles, which
continue while a count is 15. The encoder scans 14 modes at a time for the first run of four
equal values; with none, it writes the 14 and moves on. With one starting at offset t, it writes
the modes up to and including the run's first, then 15 and counts of further repeats. Scanning
reads past the end into the filler 172, 206, 172, ...; the output is trimmed by the overshoot.

**Encoder.** A stream needs at least 35 bytes of capacity, and no write may come within 31 bytes
of the capacity. Blocks of the full block size (the rest for the last) are coded in order; a
block shorter than 145 bytes, or one that would overrun, is stored instead. The stream fails
when a stored block or the end block does not fit.

Positions are hashed as the little-endian 32-bit word at the position times 0x9E3779B1, shifted
right by 32 - bits (15 bits at level 0, 18 otherwise). The table holds 16-bit positions, starts
filled with 8 for the whole stream, and has 8 spare entries. Level 2 keeps two positions per
hash: inserting moves the entry into the next one before storing.

Rows are coded 16 at a time while the batch ends at or before both the block end and the input
size minus 16. Before each batch the pool so far, plus 143, must fit. Within a batch:

- The row at input position 0 is code 0xFF: all eight bytes go to the pool and none are hashed.
- A row equal to the eight bytes `distance` back is code 0; its eight positions are inserted
  (order 1, 2, 3, 5, 6, 7, 4, 0).
- Otherwise the table entries for the eight positions are read, the positions are inserted, and
  the candidates are (position + k - entry) mod 65536 in the order k = 0, 4, 2, 3, 1, 5, 6, 7
  (at level 2 followed by the same eight from the second entries). A candidate's mask is set
  where this row's bytes differ from those `candidate` back (low 8 bits) and where the next
  row's do (high 8 bits); under 8 it counts as 0xFFFF. Its size is 2 bytes above 255, else 1.
  The key is popcount(low) + size at level 0 and 4 * (popcount(low) + size) + popcount(high)
  otherwise; the current distance costs the same without the size. The lowest key wins, the
  first on ties, and is taken only when strictly cheaper than the current distance. At level 2,
  when any candidate matches both rows exactly, the candidates are scanned in order instead:
  each one replaces the best when the best exceeds its key minus a lead, and the lead becomes
  4 after choosing an exact match and 0 after any other.
- A chosen candidate becomes the distance and is written in its size; the row code is the
  mask | size << 8, and the masked bytes go to the pool.

The remaining rows up to the block start plus the size rounded up to 64 keep the current
distance; bytes past the input end are neither literals nor compared. They must fit in the
pool's room up front.

**Slots and emission.** Codes are counted (768 possible). With more distinct codes than slots, the
entries count << 16 | code, in code order, are partially ordered by a quickselect: median of
three (first, middle, last, swapped so the first holds the median), a descending Hoare
partition, and the side holding the slot count recursed until the split lands on it. The first
slot-count entries become the slots, in that order; with fewer codes the rest are empty. A row
whose code has a slot gets mode slot + 3; any other gets mode = size and its mask in the escape
section. The block is kept only when its span is below size + 6 and every section fits; the
distances, escapes and (before run-length coding) half the row count are each checked as they
are added.

### yzip family (complete)

Thirteen exports: `yzip_image_create`, `yzip_image_create_with_payload`, `yzip_image_decode`,
`yzip_image_destroy`, `yzip_image_encode`, `yzip_image_get_descriptor`, `yzip_image_get_max_payload_size`,
`yzip_image_get_plane_descriptor`, `yzip_image_set_data`, `yzip_image_set_identifier`,
`yzip_image_set_plane_data`, `yzip_codec_create`, `yzip_codec_destroy`. Implemented in
`YZip.swift` (objects, header, slicing, API), `YZipPlaneCoder.swift` (plane coding),
`YZipPixelFormats.swift` (formats and row conversions) and `YZipBitstreams.swift`; encoding is
byte-exact with the platform (`YZipParityTests`).

Image model. `yzip_image_create(width, height, bitsPerComponent, format)` (only the low byte of
`bitsPerComponent` is validated; all 32 bits are kept, reported by the descriptor and used by
`yzip_image_get_max_payload_size`, so an image whose upper bits are set never decodes); formats 0-16 with
plane counts [1, 3, 3, 3, 2, 4, 1, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1]. Planes after the first are
half width in formats 1, 2, 7, 8, 10, 11 and half height in 1, 7, 10. Components per plane: one,
except formats 7-12 (second plane two), 13 (RGB) and 14 (RGBA). Validation: width and height
nonzero and below 65536; even width for 1, 2, 7, 8, 10, 11, 15; width multiple of 4 for 16;
even height for 1, 7, 10, 15; height multiple of 4 for 16; bits 8-16, restricted to 9-15 for
formats 6, 10, 11, 12 and to 8 for 13, 14, 16. Formats 6 and 10-12 hold samples left-justified
in 16-bit words. Plane bytes per row = components x (bits > 8 ? 2 : 1) x plane width.

Descriptors. Image (32 bytes): u64 total plane bytes, u32 width, height, bits, plane count,
format, identifier. Plane (32 bytes): data pointer, u64 plane bytes, u64 bytes per row, u32
width, height. `yzip_image_get_max_payload_size` = 18 + 10 x planes + per plane
((bits x 666 + 9580) >> 3) + ((width x height x components x (bits + 2) + 1024) >> 3).

Payload. Header: u32 total size, u16 header size (18 + 10 x planes), u16 table size, u32 magic,
u32 identifier, u8 format, u8 plane count, then per plane u16 width, height, slice width, slice
height, u8 bits, u8 components. Magic `YZP0` (59 5A 50 30) is followed by the context-table
bitstream (table size bytes, a multiple of 4) and then every plane's slices in row-major order,
each a u32 size and the slice bytes. Images whose planes total 6M samples or more use magic
`YZPM`: the tile is plane 0 halved on its longer side (height on ties) until under the
threshold; the header records it as plane 0's slice size (other planes keep full size), table
size is 0, and the body is the concatenated `YZP0` payloads (identifier 0) of row-major tiles.

Slice size. Starting from the plane size, divide the longer side by 3, then three times by 2
(height on ties, rounding up), round each side up to a multiple of 8, use 64 where that rounding
gives at most 63, and clamp to the plane size.

Internal rows. Each plane row is converted to one run of 16-bit samples: interleaved components
become consecutive per-component runs; RGB becomes G, U = (R - G) ^ 0x80, V = (B - ((G + R) >> 1))
^ 0x80 (bytes), with alpha appended for RGBA; Bayer (15) folds two rows into [row0 odd, row1
even, row1 odd, row0 even] sites; quad-Bayer (16) folds four rows into two internal rows of
column pairs. Left-justified formats are shifted down to the low bits.

Plane coding (LOCO-I style). Neighbours a (left), b (above), c (above-left), d (above-right);
the row border repeats the last sample on the right, uses the previous row's first sample as
sample -1, and the first row sees itself shifted right two samples (zeros before) as its row
above. Prediction is median(a, b, a + b - c). Gradients d - b, b - c, a - c quantize to 0, +-5
(1), +-4 (2-4), +-3 (5-11), +-2 (12-34), +-1 (35+); context = (Q(b-c) x 11 + Q(d-b)) x 11 +
Q(a-c), its magnitude (0-665) selects the table entry and a negative context negates the
residual. Context 0 with no run active reads a run length; samples inside the run equal the
prediction and the sample ending it carries a residual shifted away from zero (encoder: +1 when
negative). Run lengths use the JPEG-LS J table extended to 48 entries ([0 x4, 1 x4, 2 x4, 3 x4,
4, 4, 5, 5, 6, 6, 7, 7, 8 ... 31]): a 1 bit per full block of 2^J[index] (index increments),
then 0 and J[index] remainder bits; the index then becomes max(index + ones - 1, 0).
Residuals are reduced to the plane's bits, bias-subtracted, zigzagged and Golomb-Rice coded
with the entry's k: q = value >> k; q <= 15 writes q zero bits, a 1 bit and k low bits;
otherwise 16 zero bits and (value - (16 << k)) in escape bits, the least e with
((1 << e) + (16 << k)) >> bits nonzero.

Tables. Per plane, 666 entries fitted from that plane's residual statistics (count N, sum S,
absolute sum A): bias = ceil(S / N) for S > 0 else -floor(-S / N); k = least with N << k >= A.
The table bitstream holds, per context, a presence bit, then the bias delta (run-length coded
zigzag, J index reset per plane) and the k delta (Exp-Golomb of zigzag + 1, deltas wrapped to 3
bits at 8 bits per sample and 4 bits above) against the entry 11 contexts back (1 back for
contexts 0-10).

Slice bytes. The forward stream (residuals) is followed by the backward stream: 32-bit words
stored from the end, the last word being slice width | height << 16, the stream itself opening
with the 4-bit value bits - 1 followed by the run lengths. All bitstreams are LSB-first in
little-endian 32-bit words.

### touchpad family (complete)

Private codec-pair family for 16-bit sample grids (trackpad pressure images). Symbols:
`touchpadCodecCreate`, `touchpadCodecDestroy`, `touchpadCodecEncodeImage`,
`touchpadCodecDecodeImage`, `touchpadGetInfoWithCompressedBuffer`.

Object model: the codec is created for a fixed width, height and sample format. Width and height
must be nonzero; the only accepted format is 0x10 (16 bits per sample), and the two trailing
creation arguments must be zero. The object is 0x2a8 bytes in the platform implementation and
carries a work buffer of width times height times 2 bytes, the dimensions, the format byte, and a
frame counter. Images are passed with a row stride in bytes, which must be at least width times 2;
rows are read and written stride bytes apart, so caller buffers may carry per-row padding.
Encoding fails (returns 0) when the stride is too small, the flags argument exceeds 1, or the
destination capacity cannot hold the stream.

Bitstream: LSB-first — the first stream bit is the low bit of the first byte, and multi-bit
fields are written low bit first. Layout:

- Header: a self-delimiting encoding of `flags + 1`. Write L = floorlog2(flags + 1) in 5 bits,
  then the remainder `flags + 1 - 2^L` in L bits. When flag bit 0 is set the geometry follows:
  B = floorlog2(width | height) in 4 bits, then width and height in B + 1 bits each, then
  `format - 1` in 5 bits. First frames always carry the geometry.
- width times height entropy-coded residuals in raster order.
- A 12-bit footer checksum computed from the final adaptation state: the hash starts at zero and
  for each of the 63 contexts in order it is rotated right by 31 (equivalently rotated left by 1)
  and XORed with the context's accumulator word; the final hash is multiplied by 0x9e3779b1 and
  the top 12 bits are written. Decode reads 12 bits and must match this value.

Prediction and contexts: neighbors are a (left), b (above), c (above-left), d (above-right).
Rows above the first read as zero; the left edge initializes a, b and c to the above-row's first
sample. Three gradient differences are quantized with asymmetric thresholds. For a gradient g
with small step s and large step l the quantized value is: 0 when -2 <= g <= 1, -l when g <= -2,
+l when g > 1, overridden to -s when g < -40 and to +s when g > 40. The three gradient/step
pairs are (a - c, 25, 50), (c - b, 5, 10) and (b - d, 1, 2). The context index is the absolute
value of the sum of the three quantized gradients; the maximum index is 62, giving 63 contexts.

The prediction is the median-edge predictor clamp(a + b - c, min(a, b), max(a, b)). The raw
residual `sample - prediction` is sign-flipped first when the context sum is negative, and only
then reduced by the context bias `(run + 8) >> 4` — the ordering is observable in long streams.
The result is truncated to a signed 16-bit residual and zigzag-mapped: non-negative residuals
become `2e`, negative become `2|e| - 1`. The zigzag value is Rice-coded with the context's
parameter k: the quotient q = zz >> k in unary (q zero bits then a one bit) followed by the low
k bits. Quotients above 15 use the escape form: exactly 16 zero bits (no terminating one) then
the raw 16-bit zigzag value. Decoders distinguish the forms by counting zeros up to 16 — a run
of 16 zeros never carries a terminator.

Context adaptation per coded symbol: the symbol count increments modulo 256; positive residuals
increment the 32-bit run accumulator, negative residuals decrement it, zero residuals leave it
unchanged; the absolute residual is added to the accumulator. k then adjusts with signed 32-bit
comparisons: k rises by one when `count << k` is less than the accumulator, otherwise falls by
one (unless k is zero) when `count << k` is at least twice the accumulator. When the count
reaches 0x40 it resets to 0x20 and the accumulator is halved with an arithmetic shift. Initial
context state: accumulator 0x20, run 0, k 5, count 1.

Frames: a frame is a key frame when its flags carry bit 0 or the codec's frame counter is 0; a key
frame writes the geometry, resets the model after the header, and predicts row 0 from zeros and
later rows from the row above. Other (delta) frames predict every row from the same row of the
previous image, kept in the work buffer, while the 63 contexts keep adapting across frames.

Exports, with the platform's shapes:

- `touchpadCodecCreate(width, height, format, reserved, options)` returns NULL unless width and
  height are nonzero, format is 0x10, reserved is 0 and options is NULL (KCompression also returns
  NULL when width times height overflows 32 bits, where the platform under-allocates). The
  three-argument Swift overload forwards with reserved 0 and no options.
- `touchpadCodecEncodeImage(codec, dst, capacity, src, stride, flags)`: a stride below width times 2
  resets the model and returns 0; flags above 1 return 0 with no change; a stream that does not fit
  leaves the bytes that fit, resets the model and frame counter, and returns 0 (so the next frame is
  a key frame). Exactly the needed capacity succeeds.
- `touchpadCodecDecodeImage(codec, dst, stride, src, size)` does not check the stride; header flags
  beyond bit 0 are ignored; a key frame's 16-bit width and height must equal the codec's (so widths
  of 65536 or more never decode); a damaged stream decodes fully, reading zero bits past the end, and
  its samples and the adapted model stay even when the call returns 0. It returns the bytes the
  stream occupies.
- `touchpadGetInfoWithCompressedBuffer(info, infoSize, src, size)` requires `infoSize == 9`, fills a
  9-byte record (32-bit flags, 16-bit width, 16-bit height, 8-bit format), and returns 9, or 0 when
  the header does not parse (the record is filled either way).
- `touchpadCodecDestroy(codec)` accepts NULL; the Swift codec object is released by ARC.

Interop status: exact against the platform on return values, output bytes and codec state across
geometries from 1x1 to 128x128 and sequences of key and delta frames, with tight capacities, bad
strides and flags, and truncated, corrupted and mismatched-geometry streams (`TouchpadParityTests`).

### LZMESH (buffer API, decode and encode byte-exact)

Streams are a sequence of typed segments terminated by a 0xff byte; empty input encodes as the
terminator alone. Each segment opens with a type byte and a little-endian 32-bit uncompressed size
(read signed, at least 1). A type-0 segment is verbatim: the payload follows and may cover the
input at any size; a short source or full destination clips the copy and parsing resumes after
the bytes copied. Inputs up to 17 bytes, and incompressible inputs, encode verbatim.

A type-1 segment is an LZ77 block with separately coded sub-streams. All offsets are relative to
the type byte:

    +0  type 1        +1 LE32 uncompressed size
    +5  LE16 offA     +7 LE16 offB        (offA >= 9, offA <= offB < size)
    +9 .. offA        sub-stream bytes (literals, tokens, extensions, distance codes, in order)
    offA .. offB      side bitstream
    offB .. offB+10   LE16 modes, tokens, extension bytes, literals, distance codes
    offB+10           next segment (or the 0xff terminator)

`modes` holds a 3-bit mode per sub-stream (bits 0-2 literals, 3-5 tokens, 6-8 extensions, 9-11
distance codes): 0 raw bytes, 1 one byte repeated count times, 2 Huffman-coded in the side
bitstream. Counts must satisfy tokens >= 1, size >= tokens >= distance codes, size >= extensions,
size >= literals, and the platform's 64 KiB working area (32-byte-aligned sections of 4*d, d, e,
l and t bytes plus 0xa10) — so compressible input spans many segments, which share the match
history and the recent-distance cache.

Side bitstream: eight least-significant-bit-first lanes. The region's last byte holds k = byte>>3
(1..23); the last max(4, (7k+12)/8) bytes are a table of seven k-bit cumulative byte offsets giving
lanes 1-7's starts (lane 0 starts at the region start); lane data must fit before the table.
Consumers draw from the lanes in sequence, each resuming where the previous stopped.

Huffman sub-stream: lane 0 gives eleven 3-bit code lengths (a code over the length values
0..10), then a 32-bit mask whose bit g marks symbols 8g..8g+7 present; the present symbols'
lengths follow in that code, then the payload in the resulting code. Symbol i of any coded run is
read from lane i mod 8. Codes are canonical (sorted by length then value, assigned in that order,
read LSB-first), complete, and at most 10 bits long.

Distance code byte c: n = c>>3 extra bits read from lane j mod 8 (j = code index); distance =
((8 << n) | (c & 7)) + 8 * extra - 7 in 32-bit arithmetic.

Token byte: bits 7-6 literal count (3 means 3 + next extension byte); bit 5 set takes the next
distance with match length (bits 4-0) + 2, 31 meaning 31 + extension; bit 5 clear reuses recent
distance (bits 4-3) with length (bits 2-0) + 2, 7 meaning 7 + extension. An extension byte 0xff is
replaced by the LE32 that follows it. The recent-distance cache holds four entries, starts as all
1, and is kept in move-to-front order (a new distance enters at the front, dropping the last).
The stream's first output byte is an implicit literal taken before the first token. Each token
copies its literals, then its match (distance at most the bytes written so far, overlapping
copies repeat the pattern). A segment ends exactly at its size with no trailing literals; a full
destination ends decoding early with partial output.

Working-area rules (they decide how damaged streams decode). Every segment stages its sub-streams
in one 64 KiB area that persists across the segments of a stream: distance values as LE32 at 0,
then the distance codes, extensions, literals and tokens, each section on a 32-byte boundary
(alignment gaps keep what earlier segments left). Reads are bounded only by the end of the token
section: per token, the token and the distance-value position must be before it, the next
distance value is read even when the token reuses a recent one, the extension position must be
before it (the bytes of an extension themselves are not checked), and the literal position plus
the run must be strictly before it. Literal runs and lengths are 32-bit (an LE32 extension
wraps). Output stops at min(segment end, capacity): a literal run cut short there advances the
literal position only by the bytes written, and a match is cut the same way. Tokens running out
before that point fail. At a segment end inside the capacity, the token, extension, literal and
distance positions must each sit exactly at the end of its section; when the capacity cuts the
segment, each must merely not be past it, and decoding stops.

Algorithm values: the buffer API accepts 0xE00, 0xE01, 0xE05 and 0xE09 for both directions; the
low byte is the encoder level (decoding ignores it). Other 0xExx values fail (an empty input still
encodes to the lone terminator at any level).

Encoder. Sources of 2^31 bytes or more fail; the destination capacity is clamped to 2^31 - 1. The
first input byte is the implicit literal. Hash tables hold 32-bit positions and start zeroed: a
main table of 2^b entries, b = min(18, or 21 at level 9, bit width of (size + 1) + 4), and at levels
5 and 9 a 4096-entry table. Hashes of the little-endian 8 bytes at a position: 7-byte
(x * 0x995d97cb4c1db100) >> (64 - b), 6-byte (x * 0x5d97cb4c1db10000) >> (64 - b), 5-byte
(x * 0x97cb4c1db1000000) >> (64 - b), 3-byte ((low 32 bits * 0x3779b100) mod 2^32) >> 20.
Match lengths extend 8 bytes at a time while 8 more bytes remain before the end, then byte by
byte. Recent distances start as 1, 1, 1, 1.

  Level 0: no matching; every segment is literals only.
  Level 1: recent distance 0 is tried on 2 bytes; otherwise the 6-byte hash candidate is read,
    positions not yet inserted up to the current one are inserted (6-byte hash), the current one
    is inserted, and a 6-byte equal candidate extends from 6.
  Levels 5 and 9: recent distance 0 on 2 bytes, then recent distances 1 and 2 on 4 bytes;
    otherwise the 7-, 5- and 3-byte candidates are read, pending positions are inserted into all
    three hashes (3-byte table first, then 5-byte, then 7-byte) and the current position is
    inserted. The first of: 7 equal bytes (extends from 7), 5 (from 5), 3 (from 3) is taken; the 5-
    and 3-byte ones only when the distance is below maximumDistance[min(length, 6)] =
    0, 0, 0, 4096, 65536, 1048576, 2^31.
  Every hashed match whose position is at least distance + 8 with pending literals extends
    backwards while the preceding bytes agree (at most 7 bytes and the pending literal count) and
    is taken at once. Otherwise (levels 5/9) a match longer than 39 is taken; shorter ones with
    cost(d) = 0 for d = 0 else bit width of (d + 7) + 4 are compared: a recent-0 match one byte
    later (2-byte check) wins when (length - its length) * 4 + 4 < cost(d); at level 5 the 7-byte
    candidate one byte later (no insertion) wins when cost(its d) + (length - its length) * 4 + 4 <
    cost(d); at level 9 all three candidates one byte later (after inserting the pending positions
    through the current one and the next position itself) compete under the same rule; finally a
    recent-0 match two bytes later (3-byte check) wins when (length - its length) * 4 + 8 < cost(d).
  A miss advances to position + 1 + (position - literal start) / 256, skipping hash insertion of
    the skipped bytes.
  Tokens: a match moves its distance to the front of the recent list; literal runs above 2 and
  lengths at or above the field maximum (7, or 31 for new distances) spill (value - maximum) into
  the extension stream as one byte, or 0xff plus the LE32 value from 255 on. New distances store
  the code (bit width(d + 7) - 4) << 3 | ((d + 7) & 7) and the extra value (d + 7) >> 3.

Segments: a byte budget (literal or token 1, extension byte 1, 32-bit extension 4, new distance 5)
starts at 16384 and doubles per segment up to 62448. After each token the flush point is literal
start + remaining budget (literal start alone once 16384 tokens or extension bytes exist); when the
parse reaches it, or fewer than 9 bytes remain, the segment closes at literal start + remaining
budget (if over 39 and fewer than 16384 tokens and extensions) or at the end of input. Pending
literals then become a final token (literal count, recent distance 0, length 2) that the decoder
clips at the segment end. A segment is stored verbatim (and the recent distances revert to those
after the last compressed segment) when its size does not exceed its stream-header offset or it
does not fit the destination; if a 9-byte header or the verbatim form does not fit, or the
compressed stream would exceed the input size, the whole input is stored as one verbatim segment
(failing when that, plus the terminator, does not fit).

Sub-streams are written in the order literals, tokens, extensions, distance codes, then the
distance extra values (as (1 << n) | extra, n bits each) in lane j mod 8. A sub-stream is: mode 0
raw when empty or at most 10 bytes; mode 1 when one byte value fills it; otherwise a Huffman
attempt — 11 3-bit length-code lengths and the 32-bit group mask in lane 0, the packed lengths in
the length code, then the bytes — kept (mode 2) only when it adds fewer than 8 bits per byte;
otherwise the lane positions roll back (but not the bytes written) and it is stored raw.

Code construction (lengths at most 10, length code at most 5): symbols with nonzero counts are
radix-sorted by count, ascending and stable (byte passes from the low byte up while the OR of all
counts has higher bytes; bucket counters are 8-bit). With n symbols the depth limit is
min(bit width of n + 2, maximum); counts below (total >> limit) + 1 are raised to it. A two-queue
merge takes the lighter of the next leaf and the next merged node (the leaf on ties, with an
exhausted queue reading as 2^32 - 1); once leaves run out the remaining nodes pair up in creation
order. If any node lies at the limit depth the floor doubles and the code is rebuilt. A length code
with a single used value gets that value and value 1 (or 0) at length 1.

Lane writes: every write stores (value << (position mod 8)) over the 8 bytes from the position's
byte, keeping only the bits below the position, and advances by the coded length; Huffman symbols
are written as (length << 12) | reversed code, so the bits a write leaves above its coded length
remain in a lane's final byte. The side bitstream is the eight lanes, each ceil(bits / 8) bytes,
followed by the start table: seven lane lengths of k bits (k = bit width of the OR of all eight
lengths) in max(4, (7k + 12) / 8) zero-padded bytes whose last byte is ORed with k << 3. Lanes
are omitted entirely when no lane holds bits.

Interop status: decode and encode are byte-exact against the platform at every level, on text,
binary, random and LZ-structured input, multi-segment streams and tight capacities
(LZMeshParityTests, EncoderByteExactnessParityTests).

### LZRAVEN (buffer API, decode-complete, encode byte-exact)

Header: magic 2b 00 ca ec, then a 32-bit field whose low 26 bits are zero (the top bits are an
encoder hint decoders ignore). Blocks follow, each with an LE32 header h: h < 0x1000 ends the
stream; flags = h & 0xfff; the payload of h >> 12 bytes follows. Every block starts on a 512 KiB
output boundary below the destination capacity; output that does not fit fails the decode (no
partial output). Flag bit 0 marks a verbatim payload; otherwise the block is compressed. Flag bit
2 selects the x86 filter and bit 1 the ARM64 filter (start offset flags >> 10) for the 512 KiB
chunk the block begins.

Compressed block: the payload is LE32 words feeding eight interleaved rANS lanes (2^14 scale,
64-bit states, a lane below 2^32 shifts in the next word before each decode; each decode uses the
next lane in turn). Lane initial states: lanes 1-7 take a word as the low half and a 5-bit count n
plus n bits as the high half (1 << n) + bits; lane 0 takes the remaining header window; a final
5-bit count and bits from lane 1 give a zigzag delta to the running block-size total (persisted
across blocks; 64..0x80000). The stream's first byte is the low byte of a lane state. The last 32
bytes of every block are the low words of the eight final lane states, and the payload must be
consumed exactly.

Model (created once per stream, carried across blocks): 14 coder states with an LZMA-like
transition table; binary literal flag per (state, pos & 3) at rate 1/32; 16-symbol adaptive tables
whose entries move 1/64 (or 1/128 for plain literals and distances) toward per-index targets
(minimum frequency 32). Literals code high then low nibble, in states >= 3 conditioned on the byte
at the most recent distance. Commands (per-state table): 0-6 new-distance matches whose command is
the distance class (two distance symbols plus raw extra bits drawn from the lane state), 7 a
one-byte repeat of the most recent distance, 8-11 / 12-15 recent distance (command & 3, four
entries kept move-to-front) with short (2-17) or long (18+) lengths. Lengths use a ladder of
first symbol 0-9 direct, 10 + extension, 16 * (11..13 or 14 + wide extension) + low - 150, and 15
meaning 330.

Decoder acceptance: the source is at least 12 bytes and below 2^32; the destination capacity is
clamped to 2^32 - 1. A block header is read only when its four bytes lie inside the source, and a
payload must end inside it. A verbatim payload must fit the remaining capacity. A stream that
ends before any byte is written returns 0.

Coder arithmetic (all tables hold 16-bit values on the 2^14 scale; x is the low 14 bits of the
lane state):
- Binary flag with probability p: the bit is 1 when x >= p. For 1, start = p, width = 0x4000 - p
  and p decreases by p >> 5; for 0, start = 0, width = p and p increases by (0x4000 - p) >> 5.
  The lane state becomes (state >> 14) * width + x - start.
- 16-symbol table: entry e is the cumulative frequency at the end of symbol e (the last entry is
  0x4000). The symbol is the number of entries not above x, modulo 16; start is the previous
  entry (0 for symbol 0) and the width is the entry less start; the state update is the same as
  for a flag. Every entry then moves by (target - entry) >> rate, an arithmetic shift of the
  16-bit signed difference, where the target is 32 * (e + 1) for entries below the symbol and
  C - 32 * (15 - e) for the others, C = 0x403f at rate 6 and 0x407f at rate 7.
- Raw bits (at most 31 at a time) are the low bits of the lane state, which shifts right by the
  count. The stream's first byte is 8 raw bits, read only by the block at output position 0.
- Block-size field: the 5-bit count n and n bits b give the code b + 2^n - 1 (0 when n is 0);
  the delta is the code's zigzag value (code >> 1, negated when its low bit is set).

Model tables and their initial values:

| Table | Indexed by | Count | Rate | Initial |
| --- | --- | --- | --- | --- |
| literal flag (binary) | state, pos & 3 | 56 | 5 | 0x2000 |
| command | state | 14 | 6 | frequencies * 256: states 0-8 {17, 1 x6, 17, 17, 1 x7}; states 9-13 {17, 17, 17, 1 x13} |
| matched-literal high nibble | literal context, previous byte >> 6, matched byte >> 4 | 192 | 6 | uniform |
| matched-literal low nibble | literal context, matched byte & 15 | 48 | 6 | uniform |
| literal high nibble | pos & 3, previous byte >> 6 | 16 | 7 | uniform |
| literal low nibble | pos & 3, previous byte >> 6, high nibble | 256 | 7 | uniform |
| recent short length | pos & 3 | 4 | 6 | uniform |
| recent long length, first symbol | pos & 3 | 4 | 6 | uniform |
| recent long length, low symbol | pos & 3 | 4 | 6 | uniform |
| recent long length, extension; wide extension | none | 1 each | 6 | uniform |
| new-distance length, first symbol | command, pos & 3 | 28 | 6 | uniform |
| new-distance length, low symbol | pos & 3 | 4 | 6 | uniform |
| new-distance length, extension; wide extension | none | 1 each | 6 | uniform |
| distance, high and low symbol | command | 7 x 2 | 7 | uniform |

Rate is the adaptation shift used above. A uniform table has entry e equal to 0x400 * (e + 1).
The four recent distances start at 1, the block-size total at 0 and the coder state at 0. A
compressed block fails when a recent distance exceeds the output position at which its tokens
start.

Tokens: each position up to 32 bytes before the block end first decodes the literal flag.
- Literal in states 0-2: the high nibble from the literal high table, then the low nibble from
  the literal low table.
- Literal in states 3-13: m is the byte at the most recent distance and the literal context is
  {2, 1, 2, 1, 2, 1, 0, 0, 0, 0, 0} for states 3-13. The high nibble uses the matched-literal high
  table; the low nibble uses the matched-literal low table when the high nibble equals m >> 4 and
  the ordinary literal low table (rate 7) otherwise.
- After a literal the state becomes {0, 0, 0, 2, 3, 1, 5, 1, 7, 4, 6, 8, 6, 8} for states 0-13.
- Command 7 copies one byte from the most recent distance; the state becomes 9 from states 0-8
  and 12 from states 9-13.
- Commands 0-6: the length is 2 plus the length ladder, then the distance. Command 0 gives
  distance 16 * high + low + 1. Command c >= 1 reads k = (high >> 2) + 4c - 2 raw bits r and gives
  ((4 | high & 3) << (k + 4)) + 16r + low + 1, in 32-bit arithmetic. The distance may not exceed
  the output position; it becomes the most recent one and the oldest is dropped. The state
  becomes 11 from states 0-8 and 13 from states 9-13.
- Commands 8-11 read a short length, 2 plus one symbol; commands 12-15 read 18 plus the length
  ladder over the recent long length tables. Recent distance (command & 3) moves to the front.
  The state becomes 10 from states 0-8 and 12 from states 9-13.
- A match may not run into the last 32 bytes of the block, and the tokens must end exactly
  there.

Filters (after all blocks, per chunk of at least 64 bytes, absolute positions): x86 rewrites E8/E9
operands whose top byte is 00 or ff from a big-endian 25-bit absolute target to a little-endian
displacement from the operand; ARM64 converts BL and ADRP immediates in range from absolute to
position-relative.

Every algorithm value 0xD00-0xDFF selects LZRAVEN for both directions; the low byte has no effect.

This is the 27 release. The 26 release has no LZRAVEN codec: `compression_encode_buffer` returns 0
there for these values whatever the input, `compression_decode_buffer` returns 0 for the streams
described here, and both scratch buffer sizes are 0. The parity tests therefore compare with the
platform only on a 27 host; on an earlier host they are skipped, and a round trip through the
KCompression encoder and decoder is what runs.

Encoder (byte-exact with the platform):
- Stream: the destination capacity is clamped to 2^32 - 1 and must be at least 8; inputs above
  0xE0000000 bytes fail. Header word 1 is i << 26 for the first i below 63 with
  (4 + i % 4) << (14 + i / 4) >= input length (63 when none is). After the blocks, four zero bytes.
- Filters, per 512 KiB chunk of at least 64 bytes, decided before any block is coded: the ARM64
  phase is the word phase (offset & 3) holding the most words with (w & 0xff9ff000) == 0xd61f0000
  (first phase on ties), used only when it holds at least four. The chunk is an x86 candidate when
  at least four E8/E9 bytes have their third and fourth following bytes both 00 or both ff (the
  scan steps two bytes past every E8/E9 byte, one past others). Each candidate filter is applied
  forward to the chunk (ARM64 aligned words from the phase: BL in range becomes
  0x94000000 | sign << 25 | sign << 24 | ((w + pos / 4) & 0xffffff), ADRP in range has its page
  plus pos / 4096 re-spread into the immediate fields; x86 E8/E9 with operand top byte 00/ff:
  t = operand + its position, stored as (t & 0xff00) | t >> 16 & 0xff | (t & 0xff) << 16 with the
  top byte of the sign-folded 25-bit value; the scan resumes after the operand, or after three
  operand bytes when the top byte is not 00/ff), LZ4-framed (algorithm 0x100, same capacity) and
  undone. A filter is kept when the unfiltered LZ4 frame is more than 64 bytes larger; ARM64 is
  applied first, x86 on top of it.
- Blocks: each chunk becomes one block over the filtered input. It is compressed unless the block
  coder fails (chunk under 64 bytes, or a payload that does not leave a spare word in the
  remaining capacity) or 100 * payload >= 99 * chunk; then the filtered chunk is stored verbatim
  (flag bit 0) if it fits (else the encode fails) and the model returns to its state before the
  block. The match finder is never rolled back.
- Block coder: a forward pass codes, in decoder order, the size field (5-bit count n of
  v = zigzag(size - previous total) + 1, then the low n bits of v), the stream's first byte as 8
  raw bits, and the parser's tokens until 32 bytes before the block end, recording each field as a
  probability interval [start, end) or raw bits while updating the model. The rANS pass then runs
  the records last to first, record i on lane i & 7, each lane starting at 2^32 + the
  little-endian word i of the block's last 32 bytes: an interval of width f first emits the low
  word of the state when f <= state >> 50 (state >>= 32), then
  state = (state / f) << 14 + state % f + start; n raw bits first emit when state >> (64 - n) is
  nonzero, then state = state << n + bits. Lanes 7 down to 1 are folded into lane 0's state as the
  initial-state header the decoder reads; payload words are the folded pair followed by the
  emitted words in reverse order.
- Prices are 1/1024 bit: an interval of width w costs floor(-log2((32i + 16) / 16384) * 1024)
  with i = w >> 5 (0 for i >= 512). Length price caches, rebuilt at every block start, hold 64
  entries per row in one array: four recent-distance rows by pos & 3, then 7 x 4 new-distance rows
  (by distance class, pos & 3). Entry 0 counts down from 16 per coded length of that row and
  rebuilds the row at zero; otherwise a coded length below 64 refreshes its own entry. Prices for
  lengths over 63 read on into the following rows of the array.
- Match finder: binary tree over positions 1 .. length - 33 with a 2^23 window, depth 48 and nice
  length 64, with 2-, 3- (16-bit stored positions) and 4-byte hash heads (h = 0x97654321-based
  multiplicative hashes of the four bytes three ahead) resolved two positions ahead. A search
  reports the 2- and 3-byte head matches then strictly longer tree matches; a nice-length match is
  extended to at most 332 bytes. Positions passed over are inserted without searching.
- Parser: an optimal parse over at most 4096 positions priced with the model at its start; the
  path's tokens are then handed out one at a time. From each position it prices a literal, a
  literal then a recent-distance-0 match (when distance 0 has no match here and a literal is not
  already the best way to the next position), the four recent distances (lengths up to 348 and
  the horizon; each distance adds only lengths beyond those already priced; distance 0 first
  prices the one-byte repeat; distances 1-3 ignore one-byte matches), a recent-distance match then
  up to three literals and a recent-distance-0 match (only when the four bytes before the
  position differ at that distance), new-distance matches from the finder at lengths beyond the
  best recent length, and a new match then up to two literals and a recent-distance-0 match
  (follow-up matches at most 63 bytes). A recent or new match of at least 64 bytes ends the parse
  at that position.

Interop status: decode byte-exact against the platform on text, multi-block, LZ-structured data
and executables with both filters, capacity behavior and damaged streams; encode byte-exact on the
same inputs and at tight capacities (LZRavenParityTests); the filter trial uses the byte-exact LZ4
frame encoder.

### cosl / cosmix families (complete: training, codec files, encode, decode)

Private context-model codecs with their own C entry points, ten per family:
`model_create(level 0-5)`, `model_update(model, bytes, count)`, `model_save_codec(model, path,
id)` (writes a codec file), `model_destroy`, `codec_map(path)`, `codec_unmap`, `codec_get_id`,
`codec_get_decoded_size(codec, src, count)`, `codec_encode(codec, dst, cap, src, count)` and
`codec_decode(codec, dst, cap, src, count)`. KCompression implements map, unmap, get_id,
get_decoded_size, encode and decode, and model_create, model_update, model_save_codec and
model_destroy, for both families (ContextModelCodecAPI.swift). model_create accepts levels 0-5
(anything else, including negative values, yields nil); model_update returns nothing and
successive calls accumulate; model_save_codec returns 0 on success and -1 when the file cannot be
written. It writes the file in place (`fopen` with "wb"), as the platform does, so saving to
`/dev/null` succeeds and an existing read-only file is refused. A zero-length input to cosmix's
`codec_decode` and `codec_get_decoded_size` reads its first byte repeatedly, as the platform's does
(cosl returns 0). Six cosl argument cases stop the platform's process (an empty input to
`codec_get_decoded_size`, a zero-byte output to `codec_encode`, and codec files truncated inside
their tables passed to `codec_map`); KCompression returns 0 or NULL there
(`PrivateExportAcceptanceParityTests`).

Stream (both families): a binary arithmetic coder with 32-bit low/high bounds and window,
renormalizing a byte at a time while the bounds share their top byte (reads past the end take
byte 0 again); a bit with probability p/256 splits at low + ((high - low) * p >> 8) and a window at
or below the split decodes 1. The stream opens with the size as a Fibonacci code of equiprobable
bits (least significant first, ended by "11") and an equiprobable mode bit: 0 sends raw bytes as
eight equiprobable bits each, 1 the modelled payload. Decode writes min(size, capacity) bytes.
Bytes are modelled most significant bit first with a partial-byte value starting at 1; the
previous byte starts as a space; hashes chain as (lower-order hash + byte) * 0x9e3779b1.

cosl codec file: LE32 id, LE16 0x1000, LE16 level; ((0x40000 << level) | 0x100) 4-bit counters
(two per byte, low nibble first) indexed by (hash >> (14 - level)) + partial; a 32 KiB order-1
nibble table indexed by (previous << 8) + partial; a 64 KiB table mapping the order-1, order-2,
order-4 and case-folded word counters (16-bit index, nibbles in that order) to the probability. The
word hash folds A-Z to lower case and resets on ASCII non-letters.

cosmix codec file: LE32 id, LE16 1, LE16 level; ((1 << (20 + level)) | 0x100) one-byte slots
(counter in the high nibble, check in the low nibble; a mismatched check reads as 8) indexed by
(hash >> (12 - level)) + partial; a 64 KiB order-1 slot table (check: the partial byte); three
4 KiB tables: orders 2-4 mix, orders 5-6 + word mix, and the final table indexed by order-1
counter, first mix high nibble, second mix high nibble. The word hash resets on bytes <= 0x20.

Encoder: bounds start at 0 / 0xffffffff and emit the byte both bounds share after each bit; the
flush narrows to the wider side of any top-byte boundary it straddles, then emits (low >> 24) + 1.
The size codeword is the Zeckendorf representation over 1, 2, 3, 5, ... (least significant first)
with a terminating 1 above the highest term. The modelled stream is kept when it fits the capacity
and is at most count + (codeword bits + 9) / 8 bytes; a longer one is redone raw (failing with 0
if the raw stream does not fit). A modelled stream over capacity is redone raw by cosl but fails
with 0 in cosmix. Empty input encodes to nothing.

Interop status: decode and encode byte-exact against the platform's streams and codec files at
several levels for text, UTF-8, binary, random and one-byte input, including tight capacities.

cosl training: every slot (hashed, order-1, mixer) is a counter of ones and total, starting at 1
of 2. Counting a bit first halves a counter whose total is at least 0xffff0000 (ones and total each
become x - x / 2, and ones drops by one more if it would equal the total), then adds the bit to
ones and one to the total. Each model_update call makes two passes over its data, each starting
from fresh hashes and previous byte 0x20: the first counts every bit in the order-1 slot and the
three hashed slots the codec uses; the second quantizes those four counters and counts the bit in
the mixer slot their nibbles select (order 1, order 2, order 4, word, most significant first). A
counter quantizes to the nibble Q[((ones << 16) + total / 2) / total >> 10] with
Q = 0 1 2 2 3 3 3 3 4 4 4 4 5 5 5 5 5 5 6x6 7x8 8x8 9x6 10x6 11x4 12x4 13 13 14 15 15 (65 entries).
model_save_codec writes the header, the hashed and order-1 counters as packed nibbles, and each
mixer counter as the probability ((ones << 8) + total / 2) / total clamped to 1..255.

cosmix training is online, one pass per call. Slots are counters with a check byte: order-1 and
hashed slots start at 1 of 2, the three mixing tables at 4 of 8, all checks 0. For each bit every
slot is visited in order — order 1 (check: the partial byte), the hashed orders 2-6 and word
(check: the hash's low byte), the first mix (indexed by the order 2-4 nibbles), the second mix
(orders 5, 6 and word), then the final slot (indexed by the order-1 nibble and the two mixes'
nibbles). A visit reads the slot's nibble — T[(ones << 16) / total >> 11] when the low nibbles of
its check and the context's check agree, 8 otherwise, with T = 0 1 2 3 4 4 5 5 5 6 6 6 7 7 7 7 8 8
8 8 9 9 9 10 10 10 11 11 12 13 14 15 — then counts the bit: a total above 0xffff0000 is halved
(total - total / 2, ones / 2), ones gains 4 * bit and the total 4, and the check byte is replaced
(mixing slots keep check 0). model_save_codec writes each slot as T-nibble << 4 | (check & 15) and
each final slot as max(((ones << 16) / total) >> 8, 1).

Trained codec files are byte-identical to the platform's (ContextModelCodecParityTests).
