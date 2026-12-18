#!/usr/bin/env python3
"""Generate AV1 OBU test inputs (temporal delimiter + sequence header + metadata).

Writes vectors/<name>.bin. Valid inputs follow the AV1 spec (section 5.5);
malformed ones are truncations, corruptions and random bytes.
"""
import os, random, sys

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "vectors")


class BW:
    def __init__(self):
        self.bits = []

    def u(self, n, v):
        assert 0 <= v < (1 << n), (n, v)
        for i in range(n - 1, -1, -1):
            self.bits.append((v >> i) & 1)

    def uvlc(self, v):
        v1 = v + 1
        n = v1.bit_length() - 1
        self.u(n, 0) if n else None
        self.u(n + 1, v1)

    def trailing(self):
        self.bits.append(1)
        while len(self.bits) % 8:
            self.bits.append(0)

    def bytes(self):
        assert len(self.bits) % 8 == 0
        return bytes(int("".join(map(str, self.bits[i:i + 8])), 2) for i in range(0, len(self.bits), 8))


def leb128(v, nbytes=0):
    out = []
    while True:
        out.append(v & 0x7F)
        v >>= 7
        if not v:
            break
    while len(out) < nbytes:
        out.append(0)
    return bytes([b | 0x80 for b in out[:-1]] + [out[-1]])


def obu(type_, payload, ext=None, has_size=True, leb_pad=0):
    h = (type_ << 3) | ((1 if ext is not None else 0) << 2) | ((1 if has_size else 0) << 1)
    out = bytes([h])
    if ext is not None:
        tid, sid = ext
        out += bytes([(tid << 5) | (sid << 3)])
    if has_size:
        out += leb128(len(payload), leb_pad)
    return out + payload


def seq_header(p):
    w = BW()
    prof = p["profile"]
    w.u(3, prof)
    w.u(1, p["still"])
    w.u(1, p["reduced"])
    if p["reduced"]:
        w.u(5, p["ops"][0]["level"])
    else:
        w.u(1, p["timing"] is not None)
        dmi = False
        if p["timing"] is not None:
            t = p["timing"]
            w.u(32, t["nuidt"]); w.u(32, t["ts"])
            w.u(1, t["epi"] is not None)
            if t["epi"] is not None:
                w.uvlc(t["epi"])
            dmi = t["dm"] is not None
            w.u(1, dmi)
            if dmi:
                d = t["dm"]
                w.u(5, d["bdl"]); w.u(32, d["nuidect"]); w.u(5, d["brtl"]); w.u(5, d["fptl"])
        w.u(1, p["idd"])
        w.u(5, len(p["ops"]) - 1)
        for op in p["ops"]:
            w.u(12, op["idc"])
            w.u(5, op["level"])
            if op["level"] > 7:
                w.u(1, op["tier"])
            if dmi:
                w.u(1, op["dm"] is not None)
                if op["dm"] is not None:
                    n = p["timing"]["dm"]["bdl"] + 1
                    w.u(n, op["dm"][0]); w.u(n, op["dm"][1]); w.u(1, op["dm"][2])
            if p["idd"]:
                w.u(1, op["iddv"] is not None)
                if op["iddv"] is not None:
                    w.u(4, op["iddv"])
    wb, hb = p["wbits"], p["hbits"]
    w.u(4, wb - 1); w.u(4, hb - 1)
    w.u(wb, p["width"] - 1); w.u(hb, p["height"] - 1)
    if not p["reduced"]:
        w.u(1, p["fid"] is not None)
        if p["fid"] is not None:
            w.u(4, p["fid"][0]); w.u(3, p["fid"][1])
    w.u(1, p["sb128"]); w.u(1, p["fi"]); w.u(1, p["ief"])
    if not p["reduced"]:
        for k in ("iic", "mc", "wm", "df"):
            w.u(1, p[k])
        w.u(1, p["oh"])
        if p["oh"]:
            w.u(1, p["jnt"]); w.u(1, p["rfmv"])
        w.u(1, p["scst_choose"])
        force = 2 if p["scst_choose"] else p["scst_force"]
        if not p["scst_choose"]:
            w.u(1, p["scst_force"])
        if force > 0:
            w.u(1, p["imv_choose"])
            if not p["imv_choose"]:
                w.u(1, p["imv_force"])
        if p["oh"]:
            w.u(3, p["ohb"])
    w.u(1, p["superres"]); w.u(1, p["cdef"]); w.u(1, p["restoration"])
    # color_config
    c = p["color"]
    w.u(1, c["hbd"])
    twelve = 0
    if prof == 2 and c["hbd"]:
        w.u(1, c["twelve"]); twelve = c["twelve"]
    mono = 0
    if prof != 1:
        w.u(1, c["mono"]); mono = c["mono"]
    w.u(1, c["desc"] is not None)
    cp, tc, mc = c["desc"] if c["desc"] is not None else (2, 2, 2)
    if c["desc"] is not None:
        w.u(8, cp); w.u(8, tc); w.u(8, mc)
    if mono:
        w.u(1, c["range"])
    elif cp == 1 and tc == 13 and mc == 0:
        pass
    else:
        w.u(1, c["range"])
        if prof == 0:
            ssx, ssy = 1, 1
        elif prof == 1:
            ssx, ssy = 0, 0
        else:
            if twelve:
                w.u(1, c["ssx"]); ssx = c["ssx"]
                if ssx:
                    w.u(1, c["ssy"]); ssy = c["ssy"]
                else:
                    ssy = 0
            else:
                ssx, ssy = 1, 0
        if ssx and ssy:
            w.u(2, c["csp"])
    if not mono:
        w.u(1, c["sep_uv"])
    w.u(1, p["film_grain"])
    w.trailing()
    return w.bytes()


def metadata_cll(maxcll, maxfall):
    w = BW(); w.u(16, maxcll); w.u(16, maxfall); w.trailing()
    return leb128(1) + w.bytes()


def metadata_mdcv(vals):
    w = BW()
    for v in vals[:8]:
        w.u(16, v)
    w.u(32, vals[8]); w.u(32, vals[9]); w.trailing()
    return leb128(2) + w.bytes()


def base_params():
    return dict(profile=0, still=0, reduced=0, timing=None, idd=0,
                ops=[dict(idc=0, level=12, tier=0, dm=None, iddv=None)],
                wbits=11, hbits=11, width=1920, height=1080, fid=None,
                sb128=0, fi=0, ief=1, iic=0, mc=0, wm=0, df=0, oh=1, jnt=0, rfmv=0,
                scst_choose=0, scst_force=0, imv_choose=1, imv_force=0, ohb=6,
                superres=0, cdef=1, restoration=0,
                color=dict(hbd=0, twelve=0, mono=0, desc=(1, 1, 1), range=0, ssx=1, ssy=1, csp=0, sep_uv=0),
                film_grain=0)


def random_params(r):
    p = base_params()
    p["profile"] = r.choice([0, 0, 0, 1, 2])
    p["reduced"] = r.random() < 0.1
    p["still"] = 1 if p["reduced"] else r.choice([0, 0, 0, 1])
    def level():
        return r.choice(list(range(0, 24)) + [31])
    if p["reduced"]:
        p["ops"] = [dict(idc=0, level=level(), tier=0, dm=None, iddv=None)]
    else:
        if r.random() < 0.5:
            p["timing"] = dict(nuidt=r.randint(1, 2**32 - 1), ts=r.randint(1, 2**32 - 1),
                               epi=r.choice([None, r.randint(0, 5), r.randint(0, 2**31)]),
                               dm=None)
            if r.random() < 0.5:
                p["timing"]["dm"] = dict(bdl=r.randint(0, 31), nuidect=r.randint(1, 2**32 - 1),
                                         brtl=r.randint(0, 31), fptl=r.randint(0, 31))
        p["idd"] = r.randint(0, 1)
        n = r.randint(1, 32) if r.random() < 0.3 else 1
        ops = []
        for i in range(n):
            dm = None
            if p["timing"] and p["timing"]["dm"] and r.random() < 0.5:
                b = p["timing"]["dm"]["bdl"] + 1
                dm = (r.randint(0, 2**b - 1), r.randint(0, 2**b - 1), r.randint(0, 1))
            ops.append(dict(idc=0 if n == 1 else r.randint(1, 4095), level=level(), tier=r.randint(0, 1),
                            dm=dm, iddv=r.randint(0, 9) if p["idd"] and r.random() < 0.5 else None))
        p["ops"] = ops
    p["wbits"] = r.randint(1, 16); p["hbits"] = r.randint(1, 16)
    p["width"] = r.randint(1, 2 ** p["wbits"]); p["height"] = r.randint(1, 2 ** p["hbits"])
    if not p["reduced"] and r.random() < 0.3:
        p["fid"] = (r.randint(0, 15), r.randint(0, 7))
    for k in ("sb128", "fi", "ief", "iic", "mc", "wm", "df", "oh", "jnt", "rfmv",
              "scst_choose", "scst_force", "imv_choose", "imv_force", "superres", "cdef",
              "restoration", "film_grain"):
        p[k] = r.randint(0, 1)
    p["ohb"] = r.randint(0, 7)
    c = p["color"]
    c["hbd"] = r.randint(0, 1)
    c["twelve"] = r.randint(0, 1) if p["profile"] == 2 and c["hbd"] else 0
    c["mono"] = r.random() < 0.15 if p["profile"] != 1 else 0
    c["mono"] = int(c["mono"])
    roll = r.random()
    if roll < 0.15:
        c["desc"] = None
    elif roll < 0.25:
        c["desc"] = (1, 13, 0)  # sRGB / identity
    elif roll < 0.5:
        c["desc"] = r.choice([(1, 1, 1), (9, 16, 9), (9, 18, 9), (6, 6, 6), (9, 14, 9), (9, 15, 9), (5, 6, 5)])
    else:
        c["desc"] = (r.randint(0, 255), r.randint(0, 255), r.randint(0, 255))
    if c["desc"] == (1, 13, 0) and p["profile"] == 0 and not c["mono"]:
        # Spec: 4:4:4 required; profile 0 can't do it. Use profile 1.
        p["profile"] = 1; c["mono"] = 0; c["twelve"] = 0
    c["range"] = r.randint(0, 1)
    c["ssx"] = r.randint(0, 1); c["ssy"] = r.randint(0, 1) if c["ssx"] else 0
    c["csp"] = r.randint(0, 3)
    c["sep_uv"] = r.randint(0, 1)
    return p


def frame_input(p, meta=(), td=True, ext=None, has_size=True, leb_pad=0, extra=b""):
    out = b""
    if td:
        out += obu(2, b"")
    out += obu(1, seq_header(p), ext=ext, has_size=has_size, leb_pad=leb_pad)
    for m in meta:
        out += obu(5, m)
    return out + extra


def main():
    os.makedirs(OUT, exist_ok=True)
    for f in os.listdir(OUT):
        os.remove(os.path.join(OUT, f))
    v = {}
    sdr = base_params()
    v["sdr_709_limited"] = frame_input(sdr)
    full = base_params(); full["color"]["range"] = 1
    v["sdr_709_full"] = frame_input(full)
    hdr = base_params(); hdr["color"].update(hbd=1, desc=(9, 16, 9), csp=2)
    hdr_meta = (metadata_cll(1000, 400),
                metadata_mdcv([13250, 34500, 7500, 3000, 34000, 16000, 15635, 16450, 10000000, 50]))
    v["hdr_pq_meta"] = frame_input(hdr, meta=hdr_meta)
    v["hdr_pq_nometa"] = frame_input(hdr)
    hlg = base_params(); hlg["color"].update(hbd=1, desc=(9, 18, 9), csp=1)
    v["hdr_hlg"] = frame_input(hlg)
    y444 = base_params(); y444["profile"] = 1
    v["yuv444_709"] = frame_input(y444)
    y444h = base_params(); y444h["profile"] = 1; y444h["color"].update(hbd=1, desc=(9, 16, 9))
    v["yuv444_hdr"] = frame_input(y444h, meta=hdr_meta)
    srgb = base_params(); srgb["profile"] = 1; srgb["color"].update(desc=(1, 13, 0), range=0)
    v["srgb_identity"] = frame_input(srgb)
    nodesc = base_params(); nodesc["color"]["desc"] = None
    v["no_color_desc"] = frame_input(nodesc)
    mono = base_params(); mono["color"].update(mono=1, range=1)
    v["mono"] = frame_input(mono)
    p12 = base_params(); p12["profile"] = 2; p12["color"].update(hbd=1, twelve=1, ssx=1, ssy=1, csp=1)
    v["pro_12bit_420"] = frame_input(p12)
    p12b = base_params(); p12b["profile"] = 2; p12b["color"].update(hbd=1, twelve=1, ssx=1, ssy=0)
    v["pro_12bit_422"] = frame_input(p12b)
    p10 = base_params(); p10["profile"] = 2; p10["color"].update(hbd=1, twelve=0)
    v["pro_10bit_422"] = frame_input(p10)
    tim = base_params()
    tim["timing"] = dict(nuidt=1001, ts=60000, epi=0, dm=dict(bdl=15, nuidect=1001, brtl=9, fptl=9))
    tim["idd"] = 1
    tim["ops"] = [dict(idc=0x101, level=15, tier=1, dm=(1234, 4321, 1), iddv=3),
                  dict(idc=0x103, level=9, tier=0, dm=None, iddv=None)]
    v["timing_dm_two_ops_tier"] = frame_input(tim)
    v["obu_ext_header"] = frame_input(sdr, ext=(0, 0))
    v["no_td"] = frame_input(sdr, td=False)
    v["no_size_field_last"] = frame_input(sdr, has_size=False)
    v["leb128_padded"] = frame_input(sdr, leb_pad=4)
    red = base_params(); red.update(reduced=1, still=1); red["ops"][0]["level"] = 5
    v["reduced_still"] = frame_input(red)
    v["padding_obu_after"] = frame_input(sdr) + obu(15, b"\x00\x00\x00")
    # Must fail
    v["bad_two_seq_headers"] = frame_input(sdr) + obu(1, seq_header(sdr))
    v["bad_no_seq_header"] = obu(2, b"") + obu(5, hdr_meta[0])
    v["bad_empty"] = b""
    v["bad_forbidden_bit"] = bytes([0x80]) + frame_input(sdr)[1:]
    good = frame_input(hdr, meta=hdr_meta)
    v["bad_size_past_end"] = obu(2, b"") + bytes([0x0A, 0x7F]) + seq_header(hdr)
    r = random.Random(20261218)
    for i in range(400):
        p = random_params(r)
        meta = ()
        if r.random() < 0.3:
            meta = (metadata_cll(r.randint(0, 65535), r.randint(0, 65535)),)
        v[f"rand_{i:03d}"] = frame_input(p, meta=meta, td=r.random() < 0.8,
                                          ext=(r.randint(0, 7), r.randint(0, 3)) if r.random() < 0.1 else None)
    # Truncations and bit flips of valid inputs
    keys = [k for k in v if not k.startswith("bad_")]
    for i in range(150):
        src = v[r.choice(keys)]
        if not src:
            continue
        if i % 2:
            v[f"trunc_{i:03d}"] = src[:r.randint(0, len(src) - 1)]
        else:
            b = bytearray(src)
            for _ in range(r.randint(1, 3)):
                j = r.randrange(len(b)); b[j] ^= 1 << r.randrange(8)
            v[f"flip_{i:03d}"] = bytes(b)
    for i in range(100):
        v[f"noise_{i:03d}"] = bytes(r.randrange(256) for _ in range(r.randint(0, 64)))
    for k, data in v.items():
        with open(os.path.join(OUT, k + ".bin"), "wb") as f:
            f.write(data)
    print(len(v), "vectors")


if __name__ == "__main__":
    main()
