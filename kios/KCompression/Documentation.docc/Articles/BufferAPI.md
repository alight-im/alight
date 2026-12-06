# Buffer API

One-shot compression and decompression with `compression_encode_buffer` and `compression_decode_buffer`.

## Overview

```
func compression_encode_buffer(_ dst: UnsafeMutablePointer<UInt8>, _ dst_size: Int,
    _ src: UnsafePointer<UInt8>, _ src_size: Int,
    _ scratch: UnsafeMutableRawPointer?, _ algorithm: compression_algorithm) -> Int
```

Both functions process the complete source into the destination and return the number of bytes written, or 0 on failure: unsupported algorithm, `dst_size == 0`, or the output not fitting. No partial output is produced on failure. The scratch pointer may be nil; when non-nil it must point to at least the algorithm's scratch size.

## Decoding families

`compression_decode_buffer` reproduces the platform for every value the platform decodes:

| Values | Format |
| --- | --- |
| 0x100 | LZ4 frame — `bv41` compressed blocks, `bv4-` stored blocks, `bv4$` end marker |
| 0x101 | raw LZ4 block |
| 0x200-0x209, 0x500-0x509 | DEFLATE, raw or zlib-wrapped |
| 0x306 | xz: a narrow single-stream LZMA2 decoder first, then liblzma's `lzma_stream_buffer_decode` when that returns 0 |
| 0x407 | LZX (decode only): 32 KiB chunks, verbatim, aligned-offset and uncompressed blocks, E8 translation |
| 0x600-0x602 | LZBITMAP fast |
| 0x700-0x702 | LZBITMAP |
| 0x801, 0x802, 0x891 | LZFSE |
| 0x8A1 | LZFSE, iBoot variant |
| 0x900, 0x901 | LZVN |
| 0xA00-0xAFF | LZ24 |
| 0xB00-0xB09 | Brotli (RFC 7932) |
| 0xC00 / 0xC10 / 0xC20 | LZNT1 / Plain LZ77 / LZ77+Huffman (MS-XCA) |
| 0xD00-0xDFF | LZRAVEN |
| 0xE00, 0xE01, 0xE05, 0xE09 | LZMESH |

Every other value returns 0. Bytes past the result are scratch: wide copies and failed decodes leave unspecified data there. A few damaged inputs make the platform read memory the input does not determine; KCompression reads those as zero and reports them through `compressionStreamReadUndefinedPlatformMemory`.

## Encoding families

`compression_encode_buffer` is byte-exact for every value the platform encodes. Notable exactness details: zlib-wrapped DEFLATE (0x500-0x509) is zlib 1.2.5 `deflate` in one `Z_FINISH` call and may fill the destination exactly, unlike raw DEFLATE, which needs one spare byte; LZFSE 0x8A1 encodes exactly as 0x801; LZ24 uses hash chains and a minimum-cost parse whose per-token penalty is binary-searched per block.
