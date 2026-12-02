LZBITMAP compressed-row oracle probes — archival index
======================================================
lzb_cap_out.txt      — uniform-fill encode vectors (zeros/ff/aa/alt at 512/4096)
lzb_bp_out.txt       — controlled bit-value probes (ones/twos/80/seq/mod4)
lzb_rows_out.txt     — distinct-row encode probes
lzb_rowmap_out.txt   — row-width probes (rowid8/rowid16/seq64rest0)
lzb_transpose_out.txt— 64-vector single-ff-row sweep (r=0..63), THE key dataset
lzb_trandiff_out.txt — byte diffs of transpose vectors vs row0
lzb_mut2_out.txt     — zeros512 stream byte-mutation decode results (bytes 4-53)
lzb_mut3_out.txt     — command-region mutation results on row0=ff variant
lzb_mut4/5/6_out.txt — altrows mutation results incl byte-level corruption
lzb_alt_full.txt     — full 121-byte altrows compressed stream
cmdcompare.txt       — command-region comparison across ff-row positions
lzb_decode_asm.txt   — scalar _lzbitmap_decode disassembly (2039 lines)
rle_decode_asm.txt   — _lzbitmap_decode_rle_unsafe disassembly
pydec/lzbitmapenc.py — byte-exact model of the encoder at levels 0-2 (0x700-0x702)

Regeneration: all vectors reproducible via compression_encode_buffer/
compression_decode_buffer with COMPRESSION_LZBITMAP per SPEC.md recipes.
