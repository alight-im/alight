# Overlay filters

`OutputFilter` and `InputFilter`, the Swift overlay over the stream API.

## Overview

`Algorithm` cases are `lzfse`, `zlib`, `lz4`, `lzma`, `lzbitmap` and `brotli`. `FilterOperation` cases are `compress` and `decompress`. `FilterError` cases are `invalidState` and `invalidData`. A filter owns one stream, started by its initializer and destroyed with it. `Algorithm.lzbitmap` always throws `invalidState` — LZBITMAP has no stream coder. Errors thrown by the filter's closure pass through unchanged. The buffer capacity is not validated; zero is accepted.

## OutputFilter

Every stream call is given the whole `bufferCapacity` output buffer; whatever the call wrote is passed to the closure as one `Data` before the status is examined. `write` with non-empty data offers each contiguous region without finalizing; `write(nil)` or empty data is `finalize`. `finalize` drives the stream to its end, calls the closure once with `nil` and is idempotent. A filter destroyed without finalizing is finalized at that moment with errors discarded. When the closure throws, the piece is lost and the stream keeps its position. With zero capacity, `finalize` throws `invalidData` and the closure is never called.

Data written after the stream has ended: the LZFSE and ZLIB decoders consume and ignore it; the LZ4, LZMA and Brotli decoders consume nothing and report the end again, so `write` never returns — `CompressionCompatibility.outputFilterWriteNeverReturnsPastStreamEnd27` (on by default) keeps that behavior, and disabling it makes `write` return as soon as the stream has ended.

## InputFilter

`readData(ofLength:)` requires a count above zero. The stream writes directly into the returned `Data`; every result holds exactly `count` bytes except the last. Once the stream ends, `readData` returns `nil` and the closure is never called again. The closure is called with `bufferCapacity` and only when the stream consumed everything the previous call returned; a `nil` or empty return ends the input and every later stream call finalizes. When the closure throws, the read throws it and the bytes already produced by that read are lost; a later read carries on. Once the stream errors, every later read throws `invalidData`.
