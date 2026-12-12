#!/usr/bin/env python3
"""Generate deterministic synthetic checkpoints (valid and malformed) for loader tests.

Dev-only tool. Writes <out_dir>/*.bin plus manifest.tsv with one line per file:
    name <TAB> expected_status_code <TAB> expected stderr message fragment
Valid files have status 0 and message "-". The real stories15M checkpoint (argv[1])
is used to derive truncated/trailing variants of a realistic file.

usage: gen_test_models.py <stories15M.bin> <out_dir>
"""
import random
import struct
import sys
from pathlib import Path

E = dict(OK=0, TOO_SMALL=4, FORMAT=5, BAD_VALUE=6, HEADS=7, KV_HEADS=8, HEAD_ODD=9,
         OVERFLOW=10, TRUNCATED=11, TRAILING=12)
MSG = {
    0: "-",
    4: "file is too small to contain a header",
    5: "unsupported checkpoint format",
    6: "invalid config: every dimension must be a positive 32-bit value",
    7: "invalid config: dim is not divisible by n_heads",
    8: "invalid config: n_kv_heads must divide n_heads",
    9: "invalid config: head_size must be even for RoPE",
    10: "invalid config: tensor sizes overflow 64-bit arithmetic",
    11: "file is truncated",
    12: "file has trailing data",
}
INT32_MIN = -(2 ** 31)


def header(dim, hidden, layers, heads, kv_heads, vocab, seq):
    return struct.pack("<7i", dim, hidden, layers, heads, kv_heads, vocab, seq)


def n_floats(dim, hidden, layers, heads, kv_heads, vocab, seq):
    """Float count after the header, following run.c memory_map_weights."""
    head = dim // heads
    kv_dim = kv_heads * head
    v = abs(vocab)
    n = v * dim
    n += layers * dim                      # rms_att
    n += layers * dim * dim                # wq
    n += 2 * layers * dim * kv_dim         # wk, wv
    n += layers * dim * dim                # wo
    n += layers * dim                      # rms_ffn
    n += 3 * layers * dim * hidden         # w1, w2, w3
    n += dim                               # rms_final
    n += 2 * (seq * head // 2)             # legacy freq_cis_real/imag
    if vocab < 0:
        n += v * dim                       # wcls
    return n


def model_bytes(cfg, seed):
    rng = random.Random(seed)
    count = n_floats(*cfg)
    data = struct.pack(f"<{count}f", *(rng.uniform(-1.0, 1.0) for _ in range(count)))
    return header(*cfg) + data


def main():
    real_model, out = Path(sys.argv[1]), Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    files = {}  # name -> (bytes, status)

    gqa = (64, 96, 2, 8, 2, -50, 16)       # grouped-query attention, unshared classifier
    mqa = (32, 48, 1, 4, 1, 20, 8)         # multi-query attention, shared classifier
    gqa_bytes = model_bytes(gqa, 1)
    mqa_bytes = model_bytes(mqa, 2)
    files["valid_gqa_unshared.bin"] = (gqa_bytes, E["OK"])
    files["valid_mqa_shared.bin"] = (mqa_bytes, E["OK"])
    # head_size 150 RoPE shape from reviews/milestone-02.md M02-01 (weights irrelevant)
    files["rope_hs150.bin"] = (model_bytes((150, 1, 1, 1, 1, 1, 112), 3), E["OK"])

    pad = bytes(64)
    files["empty.bin"] = (b"", E["TOO_SMALL"])
    files["short_header.bin"] = (gqa_bytes[:27], E["TOO_SMALL"])
    files["header_only.bin"] = (gqa_bytes[:28], E["TRUNCATED"])
    files["ak42_format.bin"] = (struct.pack("<Ii", 0x616B3432, 1) + bytes(248), E["FORMAT"])
    files["zero_dim.bin"] = (header(0, 96, 2, 8, 2, 50, 16) + pad, E["BAD_VALUE"])
    files["negative_layers.bin"] = (header(64, 96, -2, 8, 2, 50, 16) + pad, E["BAD_VALUE"])
    files["zero_seq_len.bin"] = (header(64, 96, 2, 8, 2, 50, 0) + pad, E["BAD_VALUE"])
    files["zero_vocab.bin"] = (header(64, 96, 2, 8, 2, 0, 16) + pad, E["BAD_VALUE"])
    files["vocab_int32_min.bin"] = (header(64, 96, 2, 8, 2, INT32_MIN, 16) + pad, E["BAD_VALUE"])
    files["heads_not_divisor.bin"] = (header(10, 96, 2, 3, 3, 50, 16) + pad, E["HEADS"])
    files["kv_heads_gt_heads.bin"] = (header(64, 96, 2, 2, 4, 50, 16) + pad, E["KV_HEADS"])
    files["kv_heads_not_divisor.bin"] = (header(24, 96, 2, 6, 4, 50, 16) + pad, E["KV_HEADS"])
    files["odd_head_size.bin"] = (header(12, 96, 2, 4, 4, 50, 16) + pad, E["HEAD_ODD"])
    files["mul_overflow.bin"] = (header(2 ** 30, 1, 2 ** 30, 1, 1, 1, 1) + pad, E["OVERFLOW"])
    files["add_overflow.bin"] = (header(2 ** 20, 2 ** 21, 2 ** 20, 2 ** 19, 2 ** 19, 1, 1) + pad,
                                 E["OVERFLOW"])
    files["truncated_by_4.bin"] = (gqa_bytes[:-4], E["TRUNCATED"])
    files["truncated_by_1.bin"] = (gqa_bytes[:-1], E["TRUNCATED"])
    files["trailing_4.bin"] = (gqa_bytes + bytes(4), E["TRAILING"])
    files["trailing_1.bin"] = (gqa_bytes + bytes(1), E["TRAILING"])
    unshared_hdr = header(*mqa[:5], -mqa[5], mqa[6])
    files["unshared_missing_wcls.bin"] = (unshared_hdr + mqa_bytes[28:], E["TRUNCATED"])

    real = real_model.read_bytes()
    files["real_truncated_by_4.bin"] = (real[:-4], E["TRUNCATED"])
    files["real_trailing_1.bin"] = (real + b"\0", E["TRAILING"])

    with open(out / "manifest.tsv", "w", newline="\n") as manifest:
        for name, (blob, status) in files.items():
            (out / name).write_bytes(blob)
            manifest.write(f"{name}\t{status}\t{MSG[status]}\n")
    print(f"wrote {len(files)} test models to {out}")
    write_tokenizers(real_model.parent / "llama2.c" / "tokenizer.bin", out)


TOK_E = dict(OK=0, TOO_SMALL=4, TRUNCATED=11, TRAILING=12, HEADER=18, LEN=19, NUL=20, DUP=21)
TOK_MSG = {0: "-", 4: "file is too small to contain a header", 11: "file is truncated",
           12: "file has trailing data", 18: "invalid header: max_token_length must be 1..65535",
           19: "token length out of range", 20: "token string contains a NUL byte",
           21: "two tokens have the same string"}


def tok_bytes(max_len, entries):
    out = bytearray(struct.pack("<i", max_len))
    for score, b in entries:
        out += struct.pack("<fi", score, len(b)) + b
    return bytes(out)


def write_tokenizers(real_path, out):
    """Tokenizer corpus: malformed variants of the real tokenizer (vocab 32000) and two
    small synthetic tokenizers for the synthetic models. tok_manifest.tsv lists
    name, vocab, expected status and message."""
    data = real_path.read_bytes()
    max_len, = struct.unpack_from("<i", data, 0)
    off, real = 4, []
    for _ in range(32000):
        score, n = struct.unpack_from("<fi", data, off)
        real.append((score, data[off + 8:off + 8 + n]))
        off += 8 + n
    files = {}

    def variant(i, b):
        e = list(real)
        e[i] = (e[i][0], b)
        return tok_bytes(max_len, e)

    files["tok_empty.bin"] = (b"", 32000, TOK_E["TOO_SMALL"])
    files["tok_short.bin"] = (data[:3], 32000, TOK_E["TOO_SMALL"])
    files["tok_header_only.bin"] = (data[:4], 32000, TOK_E["TRUNCATED"])
    files["tok_truncated.bin"] = (data[:-3], 32000, TOK_E["TRUNCATED"])
    files["tok_trailing.bin"] = (data + b"\x00", 32000, TOK_E["TRAILING"])
    files["tok_maxlen0.bin"] = (struct.pack("<i", 0) + data[4:], 32000, TOK_E["HEADER"])
    files["tok_maxlen_neg.bin"] = (struct.pack("<i", -1) + data[4:], 32000, TOK_E["HEADER"])
    files["tok_maxlen_big.bin"] = (struct.pack("<i", 70000) + data[4:], 32000, TOK_E["HEADER"])
    files["tok_len_over.bin"] = (variant(1000, b"q" * (max_len + 1)), 32000, TOK_E["LEN"])
    neg = bytearray(tok_bytes(max_len, real[:100]))
    struct.pack_into("<i", neg, len(neg) - 8 - len(real[99][1]) + 4, -1)
    files["tok_len_neg.bin"] = (bytes(neg) + tok_bytes(max_len, real[100:])[4:], 32000, TOK_E["LEN"])
    b500 = bytearray(real[500][1]); b500[len(b500) // 2] = 0
    files["tok_nul.bin"] = (variant(500, bytes(b500)), 32000, TOK_E["NUL"])
    files["tok_dup.bin"] = (variant(1001, real[1000][1]), 32000, TOK_E["DUP"])
    present = {b for _, b in real}
    lone = next(bytes([c]) for c in range(1, 256) if bytes([c]) not in present)
    files["tok_nospace.bin"] = (variant(real.index(next(e for e in real if e[1] == b" ")), lone),
                                32000, TOK_E["OK"])
    files["tok_wrong_vocab.bin"] = (data, 50, TOK_E["TRAILING"])  # 32000 records for a 50-token model

    rng = random.Random(7)
    odd = [b"<unk>", b"\n<s>\n", b"\n</s>\n", b" ", b"a", b"b", b"ab", b" a", b" b", b"<0x41>",
           b"<0x4", b"<0x", b"<0xZZ>", b"<0x1>", b"<0xab>", b"<0x0A>", b"<0xA", b"<1x41>",
           b"<0X41>", b"<0x41", b"\xc3\xa9", b"\xe4\xb8\xad", b"\xf0\x9f\x90\xb1", b"z" * 27]
    for n, name in ((50, "tok_gqa50.bin"), (20, "tok_mqa20.bin")):
        toks = (odd + [b"w%02d" % i for i in range(n)])[:n]
        files[name] = (tok_bytes(27, [(rng.uniform(-10, 0), t) for t in toks]), n, TOK_E["OK"])
    # Two tokens: BOS (id 1) exists, EOS (id 2) and every byte fallback do not.
    files["tok_v2.bin"] = (tok_bytes(5, [(0.0, b"<unk>"), (0.0, b" ")]), 2, TOK_E["OK"])

    with open(out / "tok_manifest.tsv", "w", newline="\n") as m:
        for name, (blob, vocab, status) in files.items():
            (out / name).write_bytes(blob)
            m.write(f"{name}\t{vocab}\t{status}\t{TOK_MSG[status]}\n")
    print(f"wrote {len(files)} test tokenizers to {out}")


if __name__ == "__main__":
    main()
