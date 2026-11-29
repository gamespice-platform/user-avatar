#!/usr/bin/env python3
"""Software preview of the Blocky base: composes the atlas (skin/hair tint, clothing layers, face decal) and renders
parts with a z-buffer. Pure Pillow; used for README contact sheets and as a visual check without a GPU.
Run:  python3 -I tools/blocky/preview.py [--root assets/blocky] [--out assets/blocky/previews]"""
import argparse, json, math, os, struct
from PIL import Image, ImageDraw


def hexc(h): return tuple(int(h[i:i + 2], 16) for i in (1, 3, 5))


def read_glb(path):
    d = open(path, "rb").read()
    l, = struct.unpack("<I", d[12:16]); j = json.loads(d[20:20 + l]); b = d[20 + l + 8:]
    out = []
    for m in j["meshes"]:
        p = m["primitives"][0]; at = p["attributes"]
        def acc(i, fmt, n):
            a = j["accessors"][i]; bv = j["bufferViews"][a["bufferView"]]; o = bv["byteOffset"]
            return list(struct.unpack_from("<%d%s" % (a["count"] * n, fmt), b, o))
        pos = acc(at["POSITION"], "f", 3); uv = acc(at["TEXCOORD_0"], "f", 2); idx = acc(p["indices"], "H", 1)
        out.append((j["materials"][p["material"]]["name"], pos, uv, idx))
    return out


def compose(root, skin, hair, layers, tops, lay):
    S = 1024
    base = Image.open(os.path.join(root, "atlas/skin_base.png")).convert("RGBA")
    px = base.load()
    hs = lay["hairSwatch"]
    out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    tint = Image.new("RGBA", (S, S), skin + (255,))
    ht = Image.new("RGBA", (S, S), hair + (255,))
    mask = Image.new("L", (S, S), 0); ImageDraw.Draw(mask).rectangle(hs, fill=255)
    tint.paste(ht, (0, 0), mask)
    from PIL import ImageChops
    m = ImageChops.multiply(base, tint); m.putalpha(base.getchannel("A"))
    for name, col in layers:
        fn = os.path.join(root, "layers", name + ".png"); fn = fn if os.path.exists(fn) else os.path.join(root, "layers", "clothing_" + name + ".png"); im = Image.open(fn).convert("RGBA")
        if col:
            c = Image.new("RGBA", (S, S), col + (255,)); t = ImageChops.multiply(im, c); t.putalpha(im.getchannel("A")); im = t
        m = Image.alpha_composite(m, im)
    return m


def render(root, atlas, parts, size=300, yaw=28, pitch=14, crop=None):
    tex = atlas.load(); T = atlas.size[0]
    tris = []
    cy, sy, cp, sp = math.cos(math.radians(yaw)), math.sin(math.radians(yaw)), math.cos(math.radians(pitch)), math.sin(math.radians(pitch))
    def xf(p):
        x, y, z = p; x, z = x * cy + z * sy, -x * sy + z * cy
        y, z = y * cp - z * sp, y * sp + z * cp
        return x, y, z
    for mat, pos, uv, idx in parts:
        P = [xf(pos[i * 3:i * 3 + 3]) for i in range(len(pos) // 3)]
        for k in range(0, len(idx), 3):
            tris.append(([P[i] for i in idx[k:k + 3]], [(uv[i * 2], uv[i * 2 + 1]) for i in idx[k:k + 3]]))
    ymax = crop[1] if crop else 2.95; ymin = crop[0] if crop else -0.05
    sc = size / (ymax - ymin) * 0.96
    zb = {}; img = Image.new("RGBA", (size, size), (0, 0, 0, 0)); ip = img.load()
    def sp_(p): return (size / 2 + p[0] * sc, size * 0.98 - (p[1] - ymin) * sc, p[2])
    for P, UV in tris:
        Q = [sp_(p) for p in P]
        # back-face cull (screen-space winding: y flipped, so front faces are clockwise in y-down coords)
        a = (Q[1][0] - Q[0][0]) * (Q[2][1] - Q[0][1]) - (Q[1][1] - Q[0][1]) * (Q[2][0] - Q[0][0])
        if a >= 0: continue
        x0 = max(0, int(min(q[0] for q in Q))); x1 = min(size - 1, int(max(q[0] for q in Q)) + 1)
        y0 = max(0, int(min(q[1] for q in Q))); y1 = min(size - 1, int(max(q[1] for q in Q)) + 1)
        for y in range(y0, y1 + 1):
            for x in range(x0, x1 + 1):
                fx, fy = x + .5, y + .5
                w0 = ((Q[1][0] - fx) * (Q[2][1] - fy) - (Q[1][1] - fy) * (Q[2][0] - fx)) / a
                w1 = ((Q[2][0] - fx) * (Q[0][1] - fy) - (Q[2][1] - fy) * (Q[0][0] - fx)) / a
                w2 = 1 - w0 - w1
                if w0 < 0 or w1 < 0 or w2 < 0: continue
                z = w0 * Q[0][2] + w1 * Q[1][2] + w2 * Q[2][2]
                if (x, y) in zb and zb[(x, y)] >= z: continue
                u = w0 * UV[0][0] + w1 * UV[1][0] + w2 * UV[2][0]; v = w0 * UV[0][1] + w1 * UV[1][1] + w2 * UV[2][1]
                c = tex[min(T - 1, max(0, int(u * T))), min(T - 1, max(0, int(v * T)))]
                if c[3] < 8: continue
                zb[(x, y)] = z; ip[x, y] = c
    return img


def character(root, lay, head, hair, skin, hairc, layers, size=300, crop=None):
    atlas = compose(root, hexc(skin), hexc(hairc), layers, None, lay)
    parts = []
    for f in ("body/torso.glb", "body/arms.glb", "body/legs.glb", head):
        parts += read_glb(os.path.join(root, f))
    if hair: parts += read_glb(os.path.join(root, hair))
    return render(root, atlas, parts, size, crop=crop)


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--root", default="assets/blocky"); ap.add_argument("--out", default="assets/blocky/previews")
    a = ap.parse_args(); root = a.root; os.makedirs(a.out, exist_ok=True)
    lay = json.load(open(os.path.join(root, "atlas/layout.json")))
    man = json.load(open(os.path.join(root, "manifest.json")))
    skins = [hexc(p["colour"]) and p["colour"] for p in man["bases"][0]["palettes"]["skin"]]
    hairs = [p["colour"] for p in man["bases"][0]["palettes"]["hair"]]
    clo = [p["colour"] for p in man["bases"][0]["palettes"]["clothing"]]
    heads = sorted(os.listdir(os.path.join(root, "heads"))); hairl = sorted(os.listdir(os.path.join(root, "hair")))
    outfit = [("shirt_plain", hexc(clo[7])), ("pants", hexc(clo[8])), ("shoes", hexc(clo[1])), ("face_neutral", None)]
    BG = (58, 64, 74, 255)
    def sheet(name, cells, cols, cell):
        rows = (len(cells) + cols - 1) // cols
        im = Image.new("RGBA", (cols * cell, rows * cell + 0), BG)
        d = ImageDraw.Draw(im)
        for i, (c, label) in enumerate(cells):
            im.alpha_composite(c, ((i % cols) * cell, (i // cols) * cell)); d.text(((i % cols) * cell + 6, (i // cols) * cell + 4), label, fill=(235, 235, 235, 255))
        im.convert("RGB").save(os.path.join(a.out, name))
    cell = 200
    cells = [(character(root, lay, "heads/" + h, "hair/hair_02_short.glb", skins[i % len(skins)], hairs[i % 6], outfit, cell, crop=(1.6, 3.05)), h[8:-4]) for i, h in enumerate(heads)]
    sheet("heads.png", cells, 5, cell)
    cells = [(character(root, lay, "heads/head_01_classic.glb", "hair/" + h, skins[(i * 3) % 8], hairs[i % len(hairs)], outfit, cell, crop=(1.6, 3.15)), h[8:-4]) for i, h in enumerate(hairl)]
    sheet("hair.png", cells, 5, cell)
    cells = [(character(root, lay, "heads/head_01_classic.glb", "hair/hair_02_short.glb", s, hairs[1], outfit, 160), "") for s in skins]
    sheet("skins.png", cells, 6, 160)
    ol = [("full", outfit), ("jacket", [("shirt_plain", hexc(clo[0])), ("jacket", hexc(clo[2])), ("pants", hexc(clo[12])), ("shoes", hexc(clo[1])), ("face_smile", None)]),
          ("striped", [("shirt_striped", hexc(clo[5])), ("shorts", hexc(clo[10])), ("shoes", hexc(clo[9])), ("face_wide_grin", None)]),
          ("vneck", [("shirt_vneck", hexc(clo[6])), ("pants", hexc(clo[3])), ("shoes", hexc(clo[11])), ("face_happy", None), ("makeup_blush", None)])]
    cells = [(character(root, lay, "heads/" + [h for h in heads if h.endswith("_" + hn + ".glb")][0], "hair/" + [h for h in hairl if h.endswith("_" + hh + ".glb")][0], skins[sk], hairs[hc], l, 240), n)
             for i, (n, l, hn, hh, hi, sk, hc) in enumerate([("outfit a", ol[0][1], "classic", "short", 2, 2, 1), ("outfit b", ol[1][1], "wide", "long", 6, 4, 4),
                                                              ("outfit c", ol[2][1], "narrow", "ponytail", 8, 6, 5), ("outfit d", ol[3][1], "egg", "bob", 7, 1, 9)])]
    sheet("outfits.png", cells, 4, 240)
    print("previews ->", a.out)

main()
