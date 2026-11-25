# KCompression API coverage

KCompression is a pure-Swift implementation of the Compression framework: the buffer API, the
stream API, the Swift filter overlay, and the private codec families the platform exports.
"Byte-exact" means the output equals the platform's for the same input and capacity, and that
failures (a result of 0) happen in the same cases. The formats and encoder rules are documented in
`SPEC.md`; every claim below is checked against the platform by the named tests.

## Parity status

Every export of the platform's libcompression has a KCompression counterpart. For every algorithm
value from 0 to 0x10000, each entry point accepts and refuses the same values as the platform
(`EncodingParityTests`, `BufferDecodingParityTests`). Where the platform accepts a value, the result
is one of:

- **exact**: same results, same output bytes, same statuses call by call;
- **excluded-undetermined**: inputs on which the platform reads memory the input does not determine
  (uninitialized scratch or stack, memory outside the caller's buffers) are listed and left out of
  the comparison;
- **refused-by-Apple**: the platform returns 0, NULL or ERROR, and so does KCompression.

| Export / value range | Encode | Decode | Notes |
| --- | --- | --- | --- |
| `compression_encode_buffer` / `compression_decode_buffer`, `0x100` LZ4, `0x101` LZ4 raw | exact | exact | |
| `0x200`-`0x209` raw DEFLATE (ZLIB levels 0-9) | exact | exact, excluded-undetermined | damaged streams that read Huffman or code-length table entries the platform keeps in uncleared scratch or stack |
| `0x500`-`0x509` zlib-wrapped DEFLATE | exact | exact, excluded-undetermined | as raw DEFLATE |
| `0x306` LZMA (.xz) | exact | exact | buffer decode: the platform's own .xz decoder, then liblzma's |
| `0x407` LZX | refused-by-Apple (no encoder) | exact, excluded-undetermined | chunk tables pointing past the source |
| `0x600`-`0x602` LZBITMAP fast | exact | exact | |
| `0x700`-`0x702` LZBITMAP | exact | exact | damaged mode sections read scratch the platform does not clear; compared with a zeroed scratch buffer |
| `0x801`, `0x802`, `0x891` LZFSE | exact | exact | |
| `0x8A1` LZFSE (iBoot decoder) | exact (encodes as `0x801`) | exact, excluded-undetermined | matches reaching before the destination |
| `0x900`, `0x901` LZVN | exact | exact | |
| `0xA00`-`0xAFF` LZ24 | exact (`0xA01`-`0xA1F`; the rest refused-by-Apple) | exact | encoding with a caller-provided scratch buffer that kept a previous call's state differs (the platform reuses it); a NULL scratch is exact |
| `0xB00`-`0xB09` Brotli | exact | exact | |
| `0xC00` LZNT1, `0xC10` Plain LZ77, `0xC20` LZ77+Huffman | exact | exact | other `0xC0x`-`0xC2x` values refused-by-Apple |
| `0xD00`-`0xDFF` LZRAVEN | exact | exact | |
| `0xE00`, `0xE01`, `0xE05`, `0xE09` LZMESH | exact | exact | |
| every other value | refused-by-Apple | refused-by-Apple | |
| `compression_encode_scratch_buffer_size`, `compression_decode_scratch_buffer_size` | exact | exact | every value 0-0x10000 against the 27 release; a 26 host reports other sizes for `0x200`-`0x209`, `0x500`-`0x509`, `0x8A1` and `0xD00`-`0xDFF` (listed in `SPEC.md`), which the test leaves out there |
| `compression_stream_init`, `_init_with_state_buffer`, `_reinit`, `_get_state_size`, `_get_encode_state_size`, `_get_decode_state_size` | exact | exact | every value 0-0x10000, both directions |
| `compression_stream_process`, `0x100` LZ4 | exact | exact | call for call, any chunking |
| `compression_stream_process`, `0x205` ZLIB | exact | exact, excluded-undetermined | as raw DEFLATE |
| `compression_stream_process`, `0x306` LZMA | exact | exact | encode: liblzma 5.4.3 preset 6, no check; decode: .xz, .lzma, lzip |
| `compression_stream_process`, `0x801`, `0x802`, `0x891` LZFSE | exact | exact | |
| `compression_stream_process`, `0x900`, `0x901` LZVN | exact | exact | |
| `compression_stream_process`, `0xB02` Brotli | exact | exact | |
| `compression_stream_destroy`, `_is_state_valid`, `_identify_algorithm` | exact | exact | |
| `touchpadCodecCreate`, `...Destroy`, `...EncodeImage`, `...DecodeImage`, `touchpadGetInfoWithCompressedBuffer` | exact | exact | including state carried across frames; geometries whose sample count overflows 32 bits, which the platform mishandles, return NULL |
| `yzip_*` (13 exports) | exact | exact | NULL codec or image arguments crash the platform; Swift's non-optional parameters rule them out |
| `cosl_*`, `cosmix_*` (10 exports each) | exact | exact | six cosl argument cases stop the platform's process (an empty input to `cosl_codec_get_decoded_size`, a zero-byte output to `cosl_codec_encode`, four truncated codec files to `cosl_codec_map`); KCompression returns 0 or NULL |
| `zero_coder_encode`, `zero_coder_decode` | exact | exact | |

## Buffer API (`compression_encode_buffer`, `compression_decode_buffer`)

| Algorithm values | Encode | Decode | Tests |
| --- | --- | --- | --- |
| `0x100` LZ4 (`bv41` / `bv4-` / `bv4$` frame), `0x101` LZ4 raw | Byte-exact | Matches the platform | `LZ4EncoderParityTests`, `EncodingParityTests`, `BufferDecodingParityTests` |
| `0x200`-`0x209` ZLIB levels 0-9 (`COMPRESSION_ZLIB` = `0x205`, raw DEFLATE) | Byte-exact at every level and capacity | Matches the platform (inputs that make it read uninitialized memory excluded) | `ZlibEncoderParityTests`, `EncodingParityTests`, `BufferDecodingParityTests` |
| `0x500`-`0x509` zlib-wrapped DEFLATE (RFC 1950) | Byte-exact (zlib 1.2.5, window bits 15) | Matches the platform (same exclusion) | `EncodingParityTests`, `BufferDecodingParityTests` |
| `0x306` LZMA (xz container, LZMA2 at preset 6) | Byte-exact | Matches the platform: its own .xz decoder, then liblzma's | `LZMAEncoderParityTests`, `EncodingParityTests`, `BufferDecodingParityTests` |
| `0x407` LZX (WIM-style, decode only on the platform) | No encoder (the platform has none) | Matches the platform | `BufferDecodingParityTests` (fixtures from an LZX encoder) |
| `0x600`-`0x602` LZBITMAP fast | Byte-exact at all three levels | Matches the platform | `EncodingParityTests`, `BufferDecodingParityTests` |
| `0x700`, `0x701`, `0x702` LZBITMAP levels 0-2 (`COMPRESSION_LZBITMAP` = `0x702`) | Byte-exact at all three levels | Matches the platform, including damaged streams (given a zeroed scratch buffer) | `LZBitmapEncoderParityTests`, `EncodingParityTests`, `BufferDecodingParityTests` |
| `0x801` LZFSE (`COMPRESSION_LZFSE`), `0x802`, `0x891` | Byte-exact (`bvx2`, `bvxn`, `bvx-` blocks) | Matches the platform | `LZFSEEncoderParityTests`, `EncodingParityTests`, `BufferDecodingParityTests` |
| `0x8A1` LZFSE (iBoot decoder) | Byte-exact (the `0x801` encoder) | Matches the platform (matches reaching before the destination excluded) | `EncodingParityTests`, `BufferDecodingParityTests` |
| `0x900` LZVN (`COMPRESSION_LZVN`), `0x901` | Byte-exact | Matches the platform | `LZVNEncoderParityTests`, `EncodingParityTests`, `BufferDecodingParityTests` |
| `0xA00`-`0xAFF` LZ24 | Byte-exact for `0xA01`-`0xA1F` (levels 1-31; the others return 0, as on the platform) | Matches the platform | `EncodingParityTests`, `BufferDecodingParityTests` |
| `0xB00`-`0xB09` Brotli qualities 0-9 (`COMPRESSION_BROTLI` = `0xB02`) | Byte-exact at every level (the platform's brotli 1.0.9 encoder, window 22), including the uncompressed fallback at tight capacities | Matches the platform (`BrotliDecoderDecompress`) | `BrotliEncoderParityTests`, `EncodingParityTests`, `BufferDecodingParityTests` |
| `0xC00` LZNT1, `0xC10` Plain LZ77, `0xC20` LZ77+Huffman ([MS-XCA]) | Byte-exact | Matches the platform | `EncodingParityTests`, `BufferDecodingParityTests` |
| `0xD00`-`0xDFF` LZRAVEN (level byte ignored) | Byte-exact, including the ARM64 / x86 executable filters | Matches the platform | `LZRavenParityTests`, `EncodingParityTests`, `BufferDecodingParityTests` |
| `0xE00`, `0xE01`, `0xE05`, `0xE09` LZMESH | Byte-exact at all four levels | Matches the platform | `LZMeshParityTests`, `EncodingParityTests`, `BufferDecodingParityTests` |

`EncodingParityTests` checks which of the values 0-0x10000 the buffer encoder accepts, and encodes
zeros, runs, prose, random, structured and executable inputs at generous, exact, one-short, half and
tiny capacities for every accepted family. The byte-exactness audit (`EncoderByteExactnessParityTests`)
runs the original families on 38 inputs from 1 byte to 1.2 MB.

`BufferDecodingParityTests` decodes, for every value the platform decodes, valid, truncated,
corrupted and trailing-data inputs into tight and generous destinations and requires the same result
and the same `dst[0..<result]` (`SPEC.md`, "compression_decode_buffer, per algorithm value").

`compression_encode_scratch_buffer_size` and `compression_decode_scratch_buffer_size` return the
platform's sizes for every 16-bit algorithm value (`BufferDecodingParityTests`, `StreamSPIParityTests`).

## Stream API (`compression_stream_*`)

| API | Current behavior |
| --- | --- |
| `compression_stream_init`, `_init_with_state_buffer`, `_reinit`, `_process`, `_destroy` | Implemented for ZLIB, LZ4 (`0x100`; LZ4 raw has no stream API, as on the platform), LZFSE (`0x801`, `0x802`, `0x891`), LZVN (`0x900`, `0x901`), LZMA and Brotli (`0xB02` only, as on the platform), in both directions, each family's incremental coder matching the platform's consumption, output and status on every call under any input and output chunking. Encoders: zlib 1.2.5 `deflate` (level 5), the platform's LZ4 block stager, LZVN and LZFSE window encoders, liblzma 5.4.3 (preset 6, no check) and brotli 1.0.9 (quality 2). Decoders: the platform's staged DEFLATE decoder (except damaged headers that make the platform read uninitialized memory), LZ4 block-staging decoder, buffered `lzvnDecode` and `lzfse_decode`, the liblzma 5.4.3 auto decoder (.xz with every filter and check, .lzma, lzip) and brotli 1.0.9. LZMA and Brotli are refused by `_reinit`, as on the platform. Acceptance of every value 0-0x10000 matches in both directions (`EncodingParityTests`). |
| Stream status rule | A call that reports OK without moving `src_ptr` or `dst_ptr` returns ERROR when finalizing, for every family, as on the platform. |
| `compression_stream_get_state_size`, `_get_encode_state_size`, `_get_decode_state_size`, `_is_state_valid`, `_identify_algorithm` | Match the platform (`StreamSPIParityTests`, `EncodingParityTests`). |

`StreamDecodingChunkingParityTests` and `EncodingParityTests` trace every call under eight input and
output chunkings, from one byte at a time to 4 MiB, and require identical traces and output.

## Swift overlay

| API | Current behavior |
| --- | --- |
| `Algorithm`, `FilterOperation`, `FilterError`, `InputFilter`, `OutputFilter` | Each filter drives one `compression_stream` for every stream algorithm (`lzfse`, `zlib`, `lz4`, `lzma`, `brotli`; `lzbitmap` is refused with `invalidState` as on the platform). `FilterParityTests` runs both implementations through the same calls and requires identical traces: every closure call with its size, every result and every error, for compression and decompression, finalizing twice, writing after finalizing, dropping an unfinalized filter, failing closures, truncated and damaged streams, empty input and a zero buffer capacity. Not compared: writing past the end of an LZ4, LZMA or Brotli stream to a decompressing `OutputFilter`, which never returns on the platform (kept behind `CompressionCompatibility.outputFilterWriteNeverReturnsPastStreamEnd27`), and a zero read length, which stops the program on both. `KCompressionBenchmark run --group filter` times both filters against the platform's for each stream algorithm and checks that the output is identical. |
| `KCompressionCodec` (`encode`, `decode`, `inflateZlib`, `inflateRaw`, `decodeLZFSESelfSized`) | Swift entry points used by KImageIO and KCoreUI; the zlib encode is the byte-exact level-5 encoder. `decode` with `COMPRESSION_LZMA` runs the stream API's decoder (.xz with every filter, check and any number of LZMA2 chunks, .lzma, lzip) and returns at most the first `decodedCount` bytes; input that ends early is `truncated`, damaged input is `invalid` (`LZMAParityTests`). `decode` stops once `decodedCount` bytes are decoded, so asking for the start of a long Brotli, LZFSE, LZ4 or LZMA stream does not need the rest of the stream and costs what that start costs (the Brotli decoder stops at the first command or meta-block boundary at or after `decodedCount` bytes). Brotli runs the stream API's decoder; LZFSE and whole DEFLATE streams take the buffer API's decoders and everything else the block-by-block ones, with the same outcome except for damaged LZFSE streams the buffer API's decoder follows (`CodecDecodingTests`); an LZ4 frame of several blocks decodes with matches that reach into earlier blocks. `KCompressionBenchmark run --group codec` times these entry points against the buffer API. |

## Private codec families

| API | Current behavior |
| --- | --- |
| `yzip_*` image codec (13 private exports) | Implemented in Swift for all 17 pixel formats, single (`YZP0`) and tiled (`YZPM`) payloads; encoding is byte-exact with the platform and decoding matches it (`YZipParityTests`). Every argument check matches, including bit depths whose low byte is valid but whose upper bits are not (`PrivateExportAcceptanceParityTests`). Slices are coded serially. |
| `touchpad*` codec (`touchpadCodecCreate`, `...Destroy`, `...EncodeImage`, `...DecodeImage`, `touchpadGetInfoWithCompressedBuffer`) | Implemented with the platform's C shapes: key and delta frames, the model carried across frames, every argument rule, tight capacities and damaged input match the platform (`TouchpadParityTests`). |
| `cosl_*` / `cosmix_*` context-model codecs (model training, codec files, encode, decode) | Implemented; match the platform, including every argument check and in-place codec-file writes (`ContextModelCodecParityTests`, `PrivateExportAcceptanceParityTests`). |
| `zero_coder_encode` / `zero_coder_decode` | Implemented; match the platform, including the 9-byte capacity rule (`ZeroCoderParityTests`, `PrivateExportAcceptanceParityTests`). |

## Benchmark

`KCompressionBenchmark run` times every operation above (groups `buffer`, `stream-4K`, `stream-64K`,
`codec`, `filter`, `yzip`, `cosl`, `cosmix`, `touchpad`) on 4 KiB to 16 MiB inputs and prints one CSV
line per cell. It builds and runs on every platform: its clock is the standard library's
`ContinuousClock`, and its reference side is the system's compression library where the system has
one and KCompression itself everywhere else (or with `--reference kcompression`), in which case a
cell reports KCompression's absolute speed in both columns. The `filter` group follows the same
rule: its reference is the system's Swift filters when the system library is the reference and
KCompression's own filters otherwise. Each result line is written to standard output as its cell
completes, without relying on the C library's buffering mode.
