#!/usr/bin/env python3
"""External XTS-AES-256 references and TRFS v1 image interoperability tools.

crypt/nist use implementations that share no code with TRFS: pyca/cryptography
(its bundled OpenSSL) and the dependency-free Python AES-256/XTS implementation
below. `check` is a second reading of TRFS.md, not an external reference; it
only confirms the decrypted image layout and SHA-256 rules with Python's
hashlib; its expectations can require exact confined path-walk outcomes as
well as file and symbolic-link contents. `write-corpus` runs the separate
dependency-free TRFS writer in trfs_write.py and validates its fixed corpus
with that reader. The Python
implementation is generated arithmetically from FIPS 197 and is intentionally
separate from both TRFS's Swift cipher and OpenSSL.
"""
import argparse, hashlib, json, sys
from bisect import bisect_right

SECTOR = 4096


# Dependency-free AES-256. The state is FIPS 197 column-major bytes. Tables
# are generated, not copied: the S-box is inversion in GF(2^8) modulo the
# Rijndael polynomial followed by the FIPS affine transform.
def _xtime(x):
    x <<= 1
    if x & 0x100:
        x ^= 0x11b
    return x & 0xff


def _gmul(a, b):
    r = 0
    while b:
        if b & 1:
            r ^= a
        a = _xtime(a)
        b >>= 1
    return r


def _gpow(a, e):
    r = 1
    while e:
        if e & 1:
            r = _gmul(r, a)
        a = _gmul(a, a)
        e >>= 1
    return r


def _rotl8(x, n):
    return ((x << n) | (x >> (8 - n))) & 0xff


def _make_sboxes():
    sbox = []
    for x in range(256):
        inv = 0 if x == 0 else _gpow(x, 254)
        sbox.append(0x63 ^ inv ^ _rotl8(inv, 1) ^ _rotl8(inv, 2) ^
                    _rotl8(inv, 3) ^ _rotl8(inv, 4))
    inverse = [0] * 256
    for i, v in enumerate(sbox):
        inverse[v] = i
    return sbox, inverse


_SBOX, _INV_SBOX = _make_sboxes()


def _subword(w):
    return ((_SBOX[(w >> 24) & 0xff] << 24) | (_SBOX[(w >> 16) & 0xff] << 16) |
            (_SBOX[(w >> 8) & 0xff] << 8) | _SBOX[w & 0xff])


def _rotword(w):
    return ((w << 8) | (w >> 24)) & 0xffff_ffff


class _Aes256:
    def __init__(self, key):
        if len(key) != 32:
            raise ValueError("AES-256 key length")
        words = [int.from_bytes(key[4 * i:4 * i + 4], "big") for i in range(8)]
        rcon = 1
        for i in range(8, 60):
            t = words[i - 1]
            if i % 8 == 0:
                t = _subword(_rotword(t)) ^ (rcon << 24)
                rcon = _xtime(rcon)
            elif i % 8 == 4:
                t = _subword(t)
            words.append((words[i - 8] ^ t) & 0xffff_ffff)
        self.words = words

    def _add_round_key(self, state, round_number):
        for column in range(4):
            word = self.words[4 * round_number + column]
            for row in range(4):
                state[4 * column + row] ^= (word >> (24 - 8 * row)) & 0xff

    @staticmethod
    def _shift_rows(s):
        s[1], s[5], s[9], s[13] = s[5], s[9], s[13], s[1]
        s[2], s[6], s[10], s[14] = s[10], s[14], s[2], s[6]
        s[3], s[7], s[11], s[15] = s[15], s[3], s[7], s[11]

    @staticmethod
    def _inv_shift_rows(s):
        s[1], s[5], s[9], s[13] = s[13], s[1], s[5], s[9]
        s[2], s[6], s[10], s[14] = s[10], s[14], s[2], s[6]
        s[3], s[7], s[11], s[15] = s[7], s[11], s[15], s[3]

    @staticmethod
    def _mix_columns(s):
        for c in range(4):
            i = 4 * c
            a0, a1, a2, a3 = s[i:i + 4]
            s[i] = _gmul(a0, 2) ^ _gmul(a1, 3) ^ a2 ^ a3
            s[i + 1] = a0 ^ _gmul(a1, 2) ^ _gmul(a2, 3) ^ a3
            s[i + 2] = a0 ^ a1 ^ _gmul(a2, 2) ^ _gmul(a3, 3)
            s[i + 3] = _gmul(a0, 3) ^ a1 ^ a2 ^ _gmul(a3, 2)

    @staticmethod
    def _inv_mix_columns(s):
        for c in range(4):
            i = 4 * c
            a0, a1, a2, a3 = s[i:i + 4]
            s[i] = _gmul(a0, 14) ^ _gmul(a1, 11) ^ _gmul(a2, 13) ^ _gmul(a3, 9)
            s[i + 1] = _gmul(a0, 9) ^ _gmul(a1, 14) ^ _gmul(a2, 11) ^ _gmul(a3, 13)
            s[i + 2] = _gmul(a0, 13) ^ _gmul(a1, 9) ^ _gmul(a2, 14) ^ _gmul(a3, 11)
            s[i + 3] = _gmul(a0, 11) ^ _gmul(a1, 13) ^ _gmul(a2, 9) ^ _gmul(a3, 14)

    def encrypt(self, block):
        if len(block) != 16:
            raise ValueError("AES block length")
        s = list(block)
        self._add_round_key(s, 0)
        for round_number in range(1, 14):
            s[:] = [_SBOX[x] for x in s]
            self._shift_rows(s)
            self._mix_columns(s)
            self._add_round_key(s, round_number)
        s[:] = [_SBOX[x] for x in s]
        self._shift_rows(s)
        self._add_round_key(s, 14)
        return bytes(s)

    def decrypt(self, block):
        if len(block) != 16:
            raise ValueError("AES block length")
        s = list(block)
        self._add_round_key(s, 14)
        for round_number in range(13, 0, -1):
            self._inv_shift_rows(s)
            s[:] = [_INV_SBOX[x] for x in s]
            self._add_round_key(s, round_number)
            self._inv_mix_columns(s)
        self._inv_shift_rows(s)
        s[:] = [_INV_SBOX[x] for x in s]
        self._add_round_key(s, 0)
        return bytes(s)


def _xts_multiply(tweak):
    # IEEE 1619 multiplication by alpha in GF(2^128), with the data unit's
    # little-endian byte order and reduction polynomial x^128+x^7+x^2+x+1.
    value = int.from_bytes(tweak, "little")
    carry = value >> 127
    value = (value << 1) & ((1 << 128) - 1)
    if carry:
        value ^= 0x87
    return value.to_bytes(16, "little")


def _python_xts(key, tweak, data, decrypt):
    if len(key) != 64 or len(tweak) != 16 or len(data) % 16:
        raise SystemExit("python XTS accepts a 64-byte key, 16-byte tweak and whole AES blocks")
    data_cipher = _Aes256(key[:32])
    tweak_cipher = _Aes256(key[32:])
    t = tweak_cipher.encrypt(tweak)
    out = bytearray()
    for offset in range(0, len(data), 16):
        block = bytes(a ^ b for a, b in zip(data[offset:offset + 16], t))
        block = data_cipher.decrypt(block) if decrypt else data_cipher.encrypt(block)
        out += bytes(a ^ b for a, b in zip(block, t))
        t = _xts_multiply(t)
    return bytes(out)


def tweak_bytes(index, mode):
    if mode == "le":
        return index.to_bytes(16, "little")
    if mode == "be":
        return index.to_bytes(16, "big")
    if mode == "plus1":
        return (index + 1).to_bytes(16, "little")
    raise SystemExit("bad tweak mode")


def xts(impl, key, tweak, data, decrypt):
    if impl == "pyca":
        from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
        c = Cipher(algorithms.AES(key), modes.XTS(tweak))
        op = c.decryptor() if decrypt else c.encryptor()
        return op.update(data) + op.finalize()
    if impl == "python":
        return _python_xts(key, tweak, data, decrypt)
    raise SystemExit("bad impl")


def versions():
    import cryptography
    from cryptography.hazmat.backends.openssl import backend
    return {"pyca_cryptography": cryptography.__version__,
            "pyca_openssl": backend.openssl_version_text(),
            "reference_python": "arithmetically generated FIPS-197 AES-256",
            "python": sys.version.split()[0]}


def cmd_version(a):
    print(json.dumps(versions()))


def cmd_crypt(a):
    key = bytes.fromhex(a.key)
    assert len(key) == 64
    img = open(a.input, "rb").read()
    assert len(img) % SECTOR == 0
    out = bytearray()
    for i in range(len(img) // SECTOR):
        out += xts(a.impl, key, tweak_bytes(i, a.tweak), img[i * SECTOR:(i + 1) * SECTOR],
                   a.mode == "dec")
    open(a.output, "wb").write(out)


def parse_rsp(path):
    section, cur, cases = None, {}, []
    for line in open(path):
        line = line.strip()
        if line in ("[ENCRYPT]", "[DECRYPT]"):
            section = line[1:-1]
        elif " = " in line:
            k, v = line.split(" = ", 1)
            if k == "COUNT":
                cur = {"section": section}
                cases.append(cur)
            cur[k] = v
    return cases


def cmd_nist(a):
    result = {}
    for impl in ("pyca", "python"):
        ok = skipped = 0
        for c in parse_rsp(a.rsp):
            bits = int(c["DataUnitLen"])
            if bits % 8:
                skipped += 1
                continue
            key = bytes.fromhex(c["Key"])
            tw = int(c["DataUnitSeqNumber"]).to_bytes(16, "little")
            pt, ct = bytes.fromhex(c["PT"]), bytes.fromhex(c["CT"])
            if c["section"] == "ENCRYPT":
                good = xts(impl, key, tw, pt, False) == ct
            else:
                good = xts(impl, key, tw, ct, True) == pt
            if not good:
                raise SystemExit(f"{impl} disagrees with NIST {c['section']} COUNT {c['COUNT']}")
            ok += 1
        result[impl] = {"passed": ok, "not_byte_aligned_skipped": skipped}
    print(json.dumps(result))


def u64(b, o):
    return int.from_bytes(b[o:o + 8], "little")


def aliased_object_image(trfs_write):
    """Write a structurally authentic chain whose final state hard-links a file.

    TRFS v1 has no hard-link creation record.  This uses the independent
    writer's sector and index machinery so chain and tree agree exactly; only
    the namespace invariant is broken, which is why the reader must reject it
    rather than treating authentication as proof of semantic validity.
    """
    writer = trfs_write.Writer(64)
    obj = writer.create(1, b"original.bin", "file")
    post = writer.state.copy()
    trfs_write.dirent_insert(post.dirents.setdefault(1, {}), b"alias.bin", obj)
    final = trfs_write.record_spec(1, 0, obj, 1, name=b"alias.bin")
    writer.commit([], post, final)
    return writer


def unbarried_shrink_image(trfs_write):
    """Write a shrink that leaves its old mappings eligible for revival.

    The chain and index agree with each other here too: with no barrier the
    page above the new length remains live, so a later sparse growth would
    expose the old bytes again.
    """
    writer = trfs_write.Writer(64)
    obj = writer.create(1, b"shrinking.bin", "file")
    writer.write_page(obj, 0, bytes((byte * 3 + 1) & 0xff for byte in range(SECTOR)))
    writer.write_page(obj, 1, bytes((byte * 5 + 7) & 0xff for byte in range(SECTOR)))
    post = writer.state.copy()
    post.inodes[obj]["value"] = SECTOR
    final = trfs_write.record_spec(obj, 0, SECTOR, 2, subtype=1)
    writer.commit([], post, final)
    return writer


def nonzero_preallocation_image(trfs_write):
    """Write nonzero backing beyond EOF while the inode length stays fixed."""
    writer = trfs_write.Writer(64)
    obj = writer.create(1, b"preallocated.bin", "file")
    writer.write_page(obj, 0, bytes((byte * 3 + 1) & 0xff for byte in range(SECTOR)))
    sector = bytes((byte * 11 + 17) & 0xff for byte in range(SECTOR))
    position = writer.tail
    blob = (position, trfs_write.sha256(sector))
    post = writer.state.copy()
    post.pages[(obj, 1)] = blob
    pre = [
        ("raw", sector),
        ("record", trfs_write.record_spec(obj, 1, 0, 3, blob=blob)),
    ]
    final = trfs_write.record_spec(obj, 0, SECTOR, 2, subtype=1)
    writer.commit(pre, post, final)
    return writer


def partial_tail_shrink_image(trfs_write):
    """Write a shrink that leaves old bytes in its final partial page."""
    writer = trfs_write.Writer(64)
    obj = writer.create(1, b"partial.bin", "file")
    writer.write_page(obj, 0, bytes((byte * 3 + 1) & 0xff for byte in range(SECTOR)))
    post = writer.state.copy()
    post.inodes[obj]["value"] = 100
    final = trfs_write.record_spec(obj, 0, 100, 2, subtype=1)
    writer.commit([], post, final)
    return writer


def valid_partial_shrink_image(trfs_write):
    """Write a valid partial-page shrink whose new tail is zeroed."""
    writer = trfs_write.Writer(64)
    obj = writer.create(1, b"partial.bin", "file")
    writer.write_page(obj, 0, bytes((byte * 3 + 1) & 0xff for byte in range(SECTOR)))
    writer.resize(obj, 100)
    return writer


def rewritten_tail_shrink_image(trfs_write):
    """Write a shrink whose tail page was rewritten after an earlier barrier.

    The first truncation is valid.  Rewriting the tail then makes that page
    live evidence again, so a second shrink without retiring it can still
    revive bytes even though an older barrier once covered the same key.
    """
    writer = trfs_write.Writer(80)
    obj = writer.create(1, b"rewritten.bin", "file")
    writer.write_page(obj, 0, bytes((byte * 3 + 1) & 0xff for byte in range(SECTOR)))
    writer.write_page(obj, 1, bytes((byte * 5 + 7) & 0xff for byte in range(SECTOR)))
    writer.resize(obj, SECTOR)
    writer.write_page(obj, 1, bytes((byte * 7 + 13) & 0xff for byte in range(SECTOR)))
    post = writer.state.copy()
    post.inodes[obj]["value"] = SECTOR
    final = trfs_write.record_spec(obj, 0, SECTOR, 2, subtype=1)
    writer.commit([], post, final)
    return writer


def high_barrier_shrink_image(trfs_write):
    """Write a shrink whose barrier starts above the pages it must retire."""
    writer = trfs_write.Writer(64)
    obj = writer.create(1, b"shrinking.bin", "file")
    for page in range(3):
        content = bytes((byte * (2 * page + 1) + page) & 0xff for byte in range(SECTOR))
        writer.write_page(obj, page, content)
    post = writer.state.copy()
    for key in list(post.pages):
        if key[0] == obj and key[1] >= 2:
            del post.pages[key]
    post.inodes[obj]["value"] = SECTOR
    pre = [("record", trfs_write.record_spec(obj, 2, 0, 4))]
    final = trfs_write.record_spec(obj, 0, SECTOR, 2, subtype=1)
    writer.commit(pre, post, final)
    return writer


def shrinking_clone_image(trfs_write):
    """Write a valid clone whose source is shorter than its destination.

    The clone's leading barrier at key zero retires every older destination
    mapping.  That is stronger than the barrier a resize to the same length
    needs, so the smaller cloned length cannot revive the destination's old
    bytes on later growth.
    """
    writer = trfs_write.Writer(80)
    source = writer.create(1, b"source.bin", "file")
    writer.write_page(source, 0, bytes((byte * 3 + 5) & 0xff for byte in range(SECTOR)))
    destination = writer.create(1, b"destination.bin", "file")
    for page in range(3):
        writer.write_page(
            destination, page,
            bytes((byte * (2 * page + 3) + 11) & 0xff for byte in range(SECTOR)))
    writer.clone_file(source, destination)
    return writer


def expect_invalid_image(trfs_ref, label, writer):
    root = writer.root_digest().hex()
    try:
        trfs_ref.check_image(bytes(writer.data), root)
    except trfs_ref.Damage:
        return
    raise SystemExit(f"{label}: a semantically invalid image still authenticated")


def expect_valid_image(trfs_ref, label, writer):
    root = writer.root_digest().hex()
    try:
        trfs_ref.check_image(bytes(writer.data), root)
    except trfs_ref.Damage as damage:
        raise SystemExit(f"{label}: a semantically valid image was refused: {damage}")


def cmd_write_corpus(a):
    try:
        import trfs_ref
        import trfs_write
    except ImportError as error:
        raise SystemExit(str(error))
    rows = trfs_write.write_corpus(a.output)
    for row in rows:
        try:
            data = open(row["path"], "rb").read()
            retained = [(pin["sector"], pin["root"]) for pin in row.get("pinned", [])]
            generation, tail, records, image = trfs_ref.check_image(
                data, row["root"], retained_refs=retained)
            del image
        except trfs_ref.Damage as damage:
            raise SystemExit(f"{row['name']}: {damage}")
        # Validation must be negative as well as positive: one flipped byte
        # in the selected head record always breaks the head's own backward
        # authentication, whatever else the image carries.
        probe = trfs_ref.Image(data)
        head_sector = trfs_ref.anchors(probe)[2][0]
        damaged = bytearray(data)
        damaged[head_sector * SECTOR] ^= 1
        try:
            trfs_ref.check_image(bytes(damaged), row["root"], retained_refs=retained)
        except trfs_ref.Damage:
            pass
        else:
            raise SystemExit(f"{row['name']}: a corrupted head record still authenticated")
        # A retained head is boot evidence, not decoration: damaging the head
        # record of any pinned snapshot must fail validation even when that
        # chain is outside the head the last anchor selects.  The pinned
        # head's own sector is certain to sit on the retained chain, so one
        # flipped byte there always reaches the authentication.
        for sector, digest in retained:
            damaged = bytearray(data)
            damaged[sector * SECTOR] ^= 1
            try:
                trfs_ref.check_image(bytes(damaged), row["root"], retained_refs=[(sector, digest)])
            except trfs_ref.Damage:
                continue
            raise SystemExit(
                f"{row['name']}: a corrupted pinned head at sector {sector} still authenticated")
        row["generation"] = generation
        row["tail"] = tail
        row["records"] = len(records)
        del row["path"]
    expect_invalid_image(trfs_ref, "hard-linked file", aliased_object_image(trfs_write))
    expect_invalid_image(
        trfs_ref, "nonzero preallocation", nonzero_preallocation_image(trfs_write))
    expect_invalid_image(trfs_ref, "shrink without a barrier", unbarried_shrink_image(trfs_write))
    expect_invalid_image(
        trfs_ref, "partial-tail shrink", partial_tail_shrink_image(trfs_write))
    expect_invalid_image(
        trfs_ref, "rewritten tail shrink", rewritten_tail_shrink_image(trfs_write))
    expect_invalid_image(
        trfs_ref, "shrink with a high barrier", high_barrier_shrink_image(trfs_write))
    expect_valid_image(trfs_ref, "shrinking clone", shrinking_clone_image(trfs_write))
    expect_valid_image(trfs_ref, "partial shrink", valid_partial_shrink_image(trfs_write))
    print(json.dumps({"images": rows}))


def cmd_check(a):
    retained = []
    for item in a.retained:
        sector, separator, digest = item.partition(":")
        if not separator or not sector.isdecimal():
            raise SystemExit("retained roots use SECTOR:DIGEST")
        retained.append((int(sector), digest))
    try:
        import trfs_ref
        gen, tail, records, image = trfs_ref.check_image(
            open(a.image, "rb").read(), a.root, retained_refs=retained)
    except trfs_ref.Damage as damage:
        raise SystemExit(str(damage))

    def page_resolver(obj):
        # Chain order is newest first. Resolve each page key against the newest
        # exact mapping and newest barrier at or below it once, rather than
        # rescanning the whole chain for every page of a large file.
        mappings = {}
        barriers = []
        for order, record in enumerate(records):
            if record["object"] != obj:
                continue
            if record["tag"] == 3:
                if record["key"] not in mappings:
                    mappings[record["key"]] = (order, record["blob"], record["index"])
            elif record["tag"] == 4:
                barriers.append((record["key"], order))
        barriers.sort()
        barrier_keys = [key for key, _ in barriers]
        newest_barrier = []
        best = None
        for _, order in barriers:
            best = order if best is None or order < best else best
            newest_barrier.append(best)

        def page(i):
            barrier_order = None
            at = bisect_right(barrier_keys, i) - 1
            if at >= 0:
                barrier_order = newest_barrier[at]
            found = mappings.get(i)
            if found is None or (barrier_order is not None and barrier_order < found[0]):
                return None
            return image.deref(found[1], before=found[2], what="file page")[1]
        return page

    resolvers = {}
    report = []
    namespace = trfs_ref.namespace_state(records)
    for e in json.load(open(a.expect)):
        walk, node = trfs_ref.resolve_scoped_path(
            records, image, e["path"].encode(), follow_links=bool(e.get("follow", False)),
            root=int(e.get("root", 1)), state=namespace)
        expected_error = e.get("error")
        if expected_error is not None:
            if walk != expected_error:
                raise SystemExit(f"{e['path']}: walk {walk}, not {expected_error}")
            report.append({"path": e["path"], "error": walk})
            continue
        if walk != "found":
            raise SystemExit(f"{e['path']}: {walk}")
        if node == 1:
            ino = None
            kind = "directory"
        else:
            ino = namespace[1].get(node)
            if ino is None:
                raise SystemExit(f"{e['path']}: no inode")
            kind = {1: "file", 2: "directory", 3: "symlink"}[ino["subtype"]]
        if kind != e["kind"]:
            raise SystemExit(f"{e['path']}: kind {kind}")
        length = 0 if ino is None else ino["value"]
        if "sha256" in e:
            digest = hashlib.sha256()
            if kind == "file":
                # Hash the logical byte stream without joining it first: a
                # sparse file can be far larger than the checker machine's
                # memory even when its referenced pages are few.
                remaining = length
                page_index = 0
                zeros = bytes(SECTOR)
                page = resolvers.setdefault(node, page_resolver(node))
                while remaining:
                    count = min(SECTOR, remaining)
                    digest.update((page(page_index) or zeros)[:count])
                    remaining -= count
                    page_index += 1
            elif kind == "symlink":
                data = image.deref(ino["blob"], before=ino["index"], what="link target")[1][:length]
                digest.update(data)
            if digest.hexdigest() != e["sha256"]:
                raise SystemExit(f"{e['path']}: content differs")
        report.append({"path": e["path"], "kind": kind, "length": length})
    print(json.dumps({"generation": gen, "tail": tail, "records": len(records), "checked": report}))


p = argparse.ArgumentParser()
sub = p.add_subparsers(required=True)
s = sub.add_parser("version"); s.set_defaults(f=cmd_version)
s = sub.add_parser("crypt"); s.set_defaults(f=cmd_crypt)
s.add_argument("--impl", required=True, choices=["pyca", "python"])
s.add_argument("--mode", required=True, choices=["enc", "dec"])
s.add_argument("--tweak", default="le", choices=["le", "be", "plus1"])
s.add_argument("--key", required=True); s.add_argument("--input", required=True)
s.add_argument("--output", required=True)
s = sub.add_parser("nist"); s.set_defaults(f=cmd_nist); s.add_argument("rsp")
s = sub.add_parser("check"); s.set_defaults(f=cmd_check)
s.add_argument("image"); s.add_argument("--root", required=True); s.add_argument("--expect", required=True)
s.add_argument("--retained", action="append", default=[], metavar="SECTOR:DIGEST")
s = sub.add_parser("write-corpus"); s.set_defaults(f=cmd_write_corpus)
s.add_argument("--output", required=True)
a = p.parse_args(); a.f(a)
