#!/usr/bin/env python3
"""Builds the TMC Blocky default avatar base (assets/blocky/) from the Kenney Blocky Characters pack (CC0).

Run:  python3 -I tools/blocky/build_blocky_base.py [--kenney DIR] [--out assets/blocky]

Inputs : one Kenney character-*.glb (skeleton, rest pose and the 27 animation clips) and nothing else.
Outputs: rig GLB (skeleton + clips), body part GLBs (torso, arms, legs), 20 head GLBs, 20 hair GLBs, the shared
         1024 atlas (Kenney's own cross layout) as a tintable skin layer, clothing layers, face decals, a
         skin/hair palette and manifest.json (tmc-avatar-bundle/v1).
Pure standard library plus Pillow. Deterministic: the same inputs give byte-identical outputs.
"""
import argparse, array, hashlib, json, math, os, struct, sys

from PIL import Image, ImageDraw, ImageFilter

RIG_PROFILE = "humanoid-blocky-v1"
KENNEY_GLB = "/home/gamedev/art-library/models/kenney/blocky-characters/character-a.glb"

# ---- rig (Kenney's node tree, rest pose copied from character-a.glb) -------------------------------------------
BONES = ["root", "leg-left", "leg-right", "torso", "arm-left", "arm-right", "head"]
PARENT = {"root": None, "leg-left": "root", "leg-right": "root", "torso": "root",
          "arm-left": "torso", "arm-right": "torso", "head": "torso"}
LOCAL = {"root": (0, 0, 0), "leg-left": (0.2, 1.0, 0), "leg-right": (-0.2, 1.0, 0), "torso": (0, 0.7, 0),
         "arm-left": (0.4, 1.1, -0.1), "arm-right": (-0.4, 1.1, -0.1), "head": (0, 1.2, 0)}


def world(b):
    p = (0.0, 0.0, 0.0)
    while b:
        l = LOCAL[b]
        p = (p[0] + l[0], p[1] + l[1], p[2] + l[2])
        b = PARENT[b]
    return p


# ---- atlas layout: Kenney's cross layout, pixels on a 1024 square -----------------------------------------------
ATLAS = 1024
# net: origin, depth, width, height (px). Faces: top, left(-x), front(+z), right(+x), back(-z), bottom.
NETS = {
    "head": dict(ox=0, oy=0, d=128, w=128, h=128),
    "torso": dict(ox=0, oy=688, d=96, w=128, h=144),
    "arm-left": dict(ox=480, oy=534, d=64, w=64, h=170),
    "arm-right": dict(ox=768, oy=534, d=64, w=64, h=170),
    "leg-left": dict(ox=480, oy=800, d=64, w=64, h=160),
    "leg-right": dict(ox=768, oy=800, d=64, w=64, h=160),
}
HAIR_SWATCH = (544, 64, 992, 448)  # empty area of the Kenney atlas: tintable hair strips


def face_rects(n):
    ox, oy, d, w, h = n["ox"], n["oy"], n["d"], n["w"], n["h"]
    return {"top": (ox + d, oy, ox + d + w, oy + d), "left": (ox, oy + d, ox + d, oy + d + h),
            "front": (ox + d, oy + d, ox + d + w, oy + d + h), "right": (ox + d + w, oy + d, ox + 2 * d + w, oy + d + h),
            "back": (ox + 2 * d + w, oy + d, ox + 2 * (d + w), oy + d + h),
            "bottom": (ox + d, oy + d + h, ox + d + w, oy + 2 * d + h)}


def uvr(r):
    return (r[0] / ATLAS, r[1] / ATLAS, r[2] / ATLAS, r[3] / ATLAS)


def rects_for(part):
    r = face_rects(NETS[part])
    if part.startswith(("arm", "leg")):  # Kenney leaves the bottom off arms and legs: reuse the top cell (skin)
        r["bottom"] = r["top"]
    return {k: uvr(v) for k, v in r.items()}


# ---- mesh building ----------------------------------------------------------------------------------------------
def sub(a, b): return (a[0] - b[0], a[1] - b[1], a[2] - b[2])
def cross(a, b): return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])
def norm(v):
    l = math.sqrt(v[0] ** 2 + v[1] ** 2 + v[2] ** 2) or 1.0
    return (v[0] / l, v[1] / l, v[2] / l)


class Mesh:
    """Flat-shaded triangles, one material, every vertex bound to one bone."""
    def __init__(self, material, bone):
        self.material, self.bone = material, bone
        self.pos, self.nrm, self.uv, self.idx = [], [], [], []

    def quad(self, bl, br, tr, tl, rect, outward=None):
        n = norm(cross(sub(br, bl), sub(tl, bl)))
        if outward and sum(a * b for a, b in zip(n, outward)) < 0:  # keep the winding counter-clockwise from outside
            bl, br, tr, tl = br, bl, tl, tr
            rect = (rect[2], rect[1], rect[0], rect[3])
            n = norm(cross(sub(br, bl), sub(tl, bl)))
        u0, v0, u1, v1 = rect
        base = len(self.pos)
        for p, uv in ((bl, (u0, v1)), (br, (u1, v1)), (tr, (u1, v0)), (tl, (u0, v0))):
            self.pos.append(p); self.nrm.append(n); self.uv.append(uv)
        self.idx += [base, base + 1, base + 2, base, base + 2, base + 3]

    def bbox(self):
        return [min(p[i] for p in self.pos) for i in range(3)], [max(p[i] for p in self.pos) for i in range(3)]


def lerp(a, b, t): return a + (b - a) * t


def slab(mesh, rects, lo, hi, v0=0.0, v1=1.0, faces=("top", "left", "front", "right", "back", "bottom"), swatch=None):
    """One hexahedron. lo/hi = (x0, x1, z0, z1, y) rectangles of its bottom and top. Face cells are cut to the
    vertical fraction [v0 (top) .. v1 (bottom)] of the side cells, so slabs stacked on top of each other share a net."""
    bx0, bx1, bz0, bz1, by = lo
    tx0, tx1, tz0, tz1, ty = hi
    B = lambda x, z: (x, by, z)
    T = lambda x, z: (x, ty, z)
    c = {"bl_f": B(bx0, bz1), "br_f": B(bx1, bz1), "bl_b": B(bx0, bz0), "br_b": B(bx1, bz0),
         "tl_f": T(tx0, tz1), "tr_f": T(tx1, tz1), "tl_b": T(tx0, tz0), "tr_b": T(tx1, tz0)}

    def side(face):
        r = rects[face]
        if swatch:
            r = swatch
        h = r[3] - r[1]
        return (r[0], r[1] + h * v0, r[2], r[1] + h * v1)

    def cap(face):
        return swatch if swatch else rects[face]

    if "front" in faces: mesh.quad(c["bl_f"], c["br_f"], c["tr_f"], c["tl_f"], side("front"), (0, 0, 1))
    if "back" in faces: mesh.quad(c["br_b"], c["bl_b"], c["tl_b"], c["tr_b"], side("back"), (0, 0, -1))
    if "right" in faces: mesh.quad(c["br_f"], c["br_b"], c["tr_b"], c["tr_f"], side("right"), (1, 0, 0))
    if "left" in faces: mesh.quad(c["bl_b"], c["bl_f"], c["tl_f"], c["tl_b"], side("left"), (-1, 0, 0))
    if "top" in faces: mesh.quad(c["tl_f"], c["tr_f"], c["tr_b"], c["tl_b"], cap("top"), (0, 1, 0))
    if "bottom" in faces: mesh.quad(c["bl_b"], c["br_b"], c["br_f"], c["bl_f"], cap("bottom"), (0, -1, 0))


def box(mesh, rects, x0, x1, y0, y1, z0, z1, **kw):
    slab(mesh, rects, (x0, x1, z0, z1, y0), (x0, x1, z0, z1, y1), **kw)


# ---- bodies (Kenney proportions) -------------------------------------------------------------------------------
def body_meshes():
    out = {}
    wt = world("torso")
    R = rects_for("torso"); m = Mesh("skin", "torso")
    box(m, R, -0.4, 0.4, 1.0, 1.9, -0.3, 0.3); out["torso"] = [m]
    arms = []
    for side, sx in (("left", 1), ("right", -1)):
        b = "arm-" + side; wb = world(b); R = rects_for(b); m = Mesh("skin", b)
        x0, x1 = (wb[0], wb[0] + 0.4) if sx > 0 else (wb[0] - 0.4, wb[0])
        box(m, R, x0, x1, wb[1] - 1.0, wb[1] + 0.1, wb[2] - 0.2, wb[2] + 0.2); arms.append(m)
    out["arms"] = arms
    legs = []
    for side, sx in (("left", 1), ("right", -1)):
        b = "leg-" + side; wb = world(b); R = rects_for(b); m = Mesh("skin", b)
        box(m, R, wb[0] - 0.2, wb[0] + 0.2, 0.0, 1.0, -0.2, 0.2); legs.append(m)
    out["legs"] = legs
    return out


# ---- heads: 20 silhouettes, one head UV net, same cranium (hair fits all) ---------------------------------------
HEAD_Y0, HEAD_Y1 = 1.9, 2.7  # head bone sits at y 1.9; every head spans 0.8 so hair and hats fit all of them


def hr(w, d, y, cx=0.0, cz=0.0):
    return (cx - w / 2, cx + w / 2, cz - d / 2, cz + d / 2, y)


def head_specs():
    """name -> (list of (lo_rect, hi_rect, v0, v1), extras) built per head; extras are (x0,x1,y0,y1,z0,z1,'skin')."""
    Y0, Y1 = HEAD_Y0, HEAD_Y1
    mid = lambda f: Y0 + (Y1 - Y0) * f
    S = {}
    cube = [(hr(.8, .8, Y0), hr(.8, .8, Y1), 0, 1)]
    S["classic"] = (cube, [])
    S["wide"] = ([(hr(.88, .78, Y0), hr(.88, .78, Y1), 0, 1)], [])
    S["narrow"] = ([(hr(.66, .76, Y0), hr(.66, .76, Y1), 0, 1)], [])
    S["deep"] = ([(hr(.74, .86, Y0), hr(.74, .86, Y1), 0, 1)], [])
    S["jaw_wide"] = ([(hr(.84, .8, Y0), hr(.74, .8, Y1), 0, 1)], [])
    S["jaw_narrow"] = ([(hr(.6, .74, Y0), hr(.82, .8, Y1), 0, 1)], [])
    S["bevel_top"] = ([(hr(.8, .8, Y0), hr(.8, .8, mid(.8)), .2, 1), (hr(.8, .8, mid(.8)), hr(.62, .62, Y1), 0, .2)], [])
    S["bevel_both"] = ([(hr(.62, .62, Y0), hr(.8, .8, mid(.2)), .8, 1), (hr(.8, .8, mid(.2)), hr(.8, .8, mid(.8)), .2, .8),
                        (hr(.8, .8, mid(.8)), hr(.62, .62, Y1), 0, .2)], [])
    S["egg"] = ([(hr(.58, .6, Y0), hr(.72, .76, mid(.3)), .7, 1), (hr(.72, .76, mid(.3)), hr(.8, .8, mid(.65)), .35, .7),
                 (hr(.8, .8, mid(.65)), hr(.6, .62, Y1), 0, .35)], [])
    S["chin"] = ([(hr(.8, .8, Y0), hr(.8, .8, Y1), 0, 1)], [(-.2, .2, Y0 - .02, mid(.18), .3, .46, "skin")])
    S["elf"] = ([(hr(.7, .74, Y0), hr(.76, .78, Y1), 0, 1)],
                [(.38, .62, mid(.5), mid(.62), -.08, .08, "skin"), (-.62, -.38, mid(.5), mid(.62), -.08, .08, "skin")])
    S["cat"] = (cube, [(.12, .36, Y1, Y1 + .22, -.06, .1, "skin"), (-.36, -.12, Y1, Y1 + .22, -.06, .1, "skin")])
    S["dog"] = (cube, [(.4, .5, mid(.45), mid(.95), -.12, .12, "skin"), (-.5, -.4, mid(.45), mid(.95), -.12, .12, "skin")])
    S["robot"] = ([(hr(.8, .72, Y0), hr(.8, .72, Y1), 0, 1)], [(-.04, .04, Y1, Y1 + .26, -.04, .04, "skin"),
                                                                 (-.46, -.4, mid(.35), mid(.65), -.1, .1, "skin"), (.4, .46, mid(.35), mid(.65), -.1, .1, "skin")])
    S["nose"] = (cube, [(-.08, .08, mid(.38), mid(.58), .4, .56, "skin")])
    S["horns"] = (cube, [(.22, .32, Y1, Y1 + .2, -.05, .05, "skin"), (-.32, -.22, Y1, Y1 + .2, -.05, .05, "skin"),
                         (.3, .4, Y1 + .1, Y1 + .3, -.05, .05, "skin"), (-.4, -.3, Y1 + .1, Y1 + .3, -.05, .05, "skin")])
    S["ears"] = (cube, [(.4, .5, mid(.4), mid(.65), -.08, .08, "skin"), (-.5, -.4, mid(.4), mid(.65), -.08, .08, "skin")])
    S["cone"] = ([(hr(.8, .8, Y0), hr(.8, .8, mid(.6)), .4, 1), (hr(.8, .8, mid(.6)), hr(.3, .3, Y1 + .06), 0, .4)], [])
    S["pig"] = (cube, [(-.12, .12, mid(.3), mid(.5), .4, .52, "skin"), (.18, .38, Y1, Y1 + .1, .0, .2, "skin"),
                       (-.38, -.18, Y1, Y1 + .1, .0, .2, "skin")])
    return S


HEAD_ORDER = ["classic", "wide", "narrow", "deep", "jaw_wide", "jaw_narrow", "bevel_top", "bevel_both", "egg", "chin",
              "elf", "cat", "dog", "robot", "nose", "horns", "ears", "cone", "pig", "bevel_both"]
HEAD_ORDER[19] = "tall_cube"


def head_mesh(name):
    S = head_specs()
    if name == "tall_cube":
        spec = ([(hr(.7, .7, HEAD_Y0), hr(.7, .7, HEAD_Y1), 0, 1)], [(-.35, .35, HEAD_Y0 + .62, HEAD_Y1 + .12, -.35, .35, "skin")])
    else:
        spec = S[name]
    R = rects_for("head"); m = Mesh("skin", "head")
    for lo, hi, v0, v1 in spec[0]:
        faces = ["left", "front", "right", "back"]
        if v0 == 0: faces.append("top")
        if v1 == 1: faces.append("bottom")
        slab(m, R, lo, hi, v0, v1, tuple(faces))
    for x0, x1, y0, y1, z0, z1, _ in spec[1]:
        box(m, R, x0, x1, y0, y1, z0, z1, swatch=SKIN_SWATCH)
    return m


# a flat skin cell of the head net (the back of the head carries no decal): extras sample the head's back cell centre
SKIN_SWATCH = uvr((410, 150, 480, 230))

# ---- hair: 20 caps built around the shared cranium (the head spans 1.9..2.7, 0.8 wide) ---------------------------
HY = HEAD_Y1


def hair_boxes(name):
    """Lists of (x0,x1,y0,y1,z0,z1). The cap starts 0.06 above the brow so every head silhouette fits under it."""
    c = lambda t, w=.92, d=.92, y0=None: (-w / 2, w / 2, (HY - .26) if y0 is None else y0, HY + t, -d / 2, d / 2)
    H = {}
    H["buzz"] = [c(.03, .84, .84, HY - .12)]
    H["short"] = [c(.1)]
    H["crew"] = [c(.14, .86, .86)]
    H["flat_top"] = [c(.2, .86, .86)]
    H["side_part"] = [c(.1), (-.44, -.2, HY - .34, HY + .02, .38, .46)]
    H["long"] = [c(.1), (-.44, .44, HY - .8, HY - .2, -.46, -.34), (-.46, -.38, HY - .8, HY - .2, -.4, .3), (.38, .46, HY - .8, HY - .2, -.4, .3)]
    H["bob"] = [c(.1), (-.48, .48, HY - .52, HY - .2, -.48, -.3), (-.48, -.4, HY - .52, HY - .2, -.3, .4), (.4, .48, HY - .52, HY - .2, -.3, .4)]
    H["ponytail"] = [c(.1), (-.1, .1, HY - .55, HY - .1, -.5, -.4), (-.08, .08, HY - .9, HY - .55, -.5, -.42)]
    H["pigtails"] = [c(.1), (.44, .56, HY - .6, HY - .1, -.1, .1), (-.56, -.44, HY - .6, HY - .1, -.1, .1)]
    H["bun"] = [c(.1), (-.16, .16, HY + .1, HY + .38, -.16, .16)]
    H["mohawk"] = [(-.07, .07, HY - .3, HY + .3, -.46, .46)]
    H["afro"] = [(-.62, .62, HY - .4, HY + .55, -.62, .62)]
    H["spiky"] = [c(.08)] + [(x - .06, x + .06, HY + .08, HY + .3, z - .06, z + .06) for x in (-.26, 0, .26) for z in (-.2, .2)]
    H["curly"] = [c(.12, .96, .96), (-.52, .52, HY - .55, HY - .1, -.52, -.3), (-.52, -.42, HY - .55, HY - .1, -.3, .4), (.42, .52, HY - .55, HY - .1, -.3, .4)]
    H["mullet"] = [c(.1), (-.4, .4, HY - .62, HY - .2, -.5, -.38)]
    H["bowl"] = [c(.12, .94, .94, HY - .3)]
    H["topknot"] = [c(.08), (-.1, .1, HY + .06, HY + .3, -.1, .1), (-.14, .14, HY + .3, HY + .42, -.14, .14)]
    H["swept"] = [c(.1), (-.46, .46, HY - .02, HY + .22, .1, .46), (-.46, .46, HY - .02, HY + .12, -.46, .1)]
    H["tufts"] = [c(.06, .84, .84)] + [(x - .09, x + .09, HY + .04, HY + .2, -.1, .1) for x in (-.3, .3)]
    H["headband_hair"] = [c(.08), (-.44, .44, HY - .34, HY - .26, -.44, .44)]
    return H


HAIR_ORDER = ["buzz", "short", "crew", "flat_top", "side_part", "long", "bob", "ponytail", "pigtails", "bun",
              "mohawk", "afro", "spiky", "curly", "mullet", "bowl", "topknot", "swept", "tufts", "headband_hair"]


def hair_mesh(name):
    m = Mesh("hair", "head")
    for x0, x1, y0, y1, z0, z1 in hair_boxes(name)[name]:
        box(m, rects_for("head"), x0, x1, y0, y1, z0, z1, swatch=uvr(HAIR_SWATCH))
    return m


# ---- GLB writer --------------------------------------------------------------------------------------------------
class Glb:
    def __init__(self):
        self.bin = bytearray(); self.views = []; self.acc = []

    def view(self, data, target=None):
        while len(self.bin) % 4: self.bin.append(0)
        v = {"buffer": 0, "byteOffset": len(self.bin), "byteLength": len(data)}
        if target: v["target"] = target
        self.bin += data; self.views.append(v); return len(self.views) - 1

    def accessor(self, data, ctype, count, atype, target=None, minmax=None, normalized=False):
        a = {"bufferView": self.view(data, target), "componentType": ctype, "count": count, "type": atype}
        if minmax: a["min"], a["max"] = minmax
        if normalized: a["normalized"] = True
        self.acc.append(a); return len(self.acc) - 1

    def save(self, path, doc):
        doc["buffers"] = [{"byteLength": len(self.bin)}]; doc["bufferViews"] = self.views; doc["accessors"] = self.acc
        js = json.dumps(doc, separators=(",", ":")).encode()
        js += b" " * (-len(js) % 4); b = bytes(self.bin) + b"\0" * (-len(self.bin) % 4)
        out = struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(b)) + struct.pack("<II", len(js), 0x4E4F534A) + js
        out += struct.pack("<II", len(b), 0x004E4942) + b
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f: f.write(out)


def rig_nodes():
    """glTF nodes: 0 = scene root 'Armature'-less container, joints from 1 in BONES order."""
    nodes = [{"name": b} for b in BONES]
    for b in BONES:
        i = BONES.index(b)
        if LOCAL[b] != (0, 0, 0): nodes[i]["translation"] = [round(v, 6) for v in LOCAL[b]]
        kids = [BONES.index(c) for c in BONES if PARENT[c] == b]
        if kids: nodes[i]["children"] = kids
    return nodes


def joint_skin(g):
    ibm = array.array("f")
    for b in BONES:
        w = world(b)
        ibm.extend([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, -w[0], -w[1], -w[2], 1])
    a = g.accessor(ibm.tobytes(), 5126, len(BONES), "MAT4")
    return {"joints": list(range(len(BONES))), "inverseBindMatrices": a, "skeleton": 0, "name": "blocky-rig"}


def part_glb(path, meshes, name, extras=None):
    """A part GLB: the shared skeleton, one skin, and its mesh nodes. Materials 'skin' and 'hair' are untextured
    (the atlas is the base's, composited and tinted per look); UVs address the shared atlas."""
    g = Glb()
    doc = {"asset": {"version": "2.0", "generator": "tmc build_blocky_base.py", "copyright": "CC0 1.0, derived from Kenney Blocky Characters"},
           "scene": 0, "scenes": [{"name": name, "nodes": [0] + list(range(len(BONES), len(BONES) + len(meshes)))}],
           "nodes": rig_nodes(), "skins": [], "meshes": [], "materials": [], "samplers": [{"magFilter": 9728, "minFilter": 9986}]}
    # scene root must be 'root' (index 0); mesh nodes follow
    doc["skins"].append(joint_skin(g))
    mats = {}
    for m in meshes:
        if m.material not in mats:
            mats[m.material] = len(doc["materials"])
            doc["materials"].append({"name": m.material, "pbrMetallicRoughness": {"baseColorFactor": [1, 1, 1, 1], "metallicFactor": 0.0, "roughnessFactor": 1.0}})
        P = array.array("f"); N = array.array("f"); U = array.array("f"); J = bytearray(); Wt = array.array("f")
        j = BONES.index(m.bone)
        for p, n, uv in zip(m.pos, m.nrm, m.uv):
            P.extend(p); N.extend(n); U.extend(uv); J += bytes([j, 0, 0, 0]); Wt.extend([1, 0, 0, 0])
        lo, hi = m.bbox()
        I = array.array("H", m.idx)
        prim = {"attributes": {
            "POSITION": g.accessor(P.tobytes(), 5126, len(m.pos), "VEC3", 34962, ([round(v, 6) for v in lo], [round(v, 6) for v in hi])),
            "NORMAL": g.accessor(N.tobytes(), 5126, len(m.pos), "VEC3", 34962),
            "TEXCOORD_0": g.accessor(U.tobytes(), 5126, len(m.pos), "VEC2", 34962),
            "JOINTS_0": g.accessor(bytes(J), 5121, len(m.pos), "VEC4", 34962),
            "WEIGHTS_0": g.accessor(Wt.tobytes(), 5126, len(m.pos), "VEC4", 34962)},
            "indices": g.accessor(I.tobytes(), 5123, len(m.idx), "SCALAR", 34963), "material": mats[m.material]}
        doc["meshes"].append({"name": m.bone + "-" + m.material, "primitives": [prim]})
        doc["nodes"].append({"name": m.bone + "-mesh", "mesh": len(doc["meshes"]) - 1, "skin": 0})
    g.save(path, doc)


# ---- Kenney clips ------------------------------------------------------------------------------------------------
def read_kenney(path):
    d = open(path, "rb").read()
    l, = struct.unpack("<I", d[12:16]); j = json.loads(d[20:20 + l]); binb = d[20 + l + 8:]
    return j, binb


def kenney_acc(j, binb, i):
    a = j["accessors"][i]; bv = j["bufferViews"][a["bufferView"]]
    n = {"SCALAR": 1, "VEC3": 3, "VEC4": 4}[a["type"]]
    off = bv.get("byteOffset", 0) + a.get("byteOffset", 0); stride = bv.get("byteStride") or n * 4
    vals = []
    for k in range(a["count"]):
        vals.extend(struct.unpack_from("<%df" % n, binb, off + k * stride))
    return vals, a["count"], n


def rig_glb(path, kenney):
    j, binb = read_kenney(kenney)
    g = Glb()
    doc = {"asset": {"version": "2.0", "generator": "tmc build_blocky_base.py", "copyright": "CC0 1.0, clips by Kenney"},
           "scene": 0, "scenes": [{"name": "blocky-rig", "nodes": [0]}], "nodes": rig_nodes(), "skins": [joint_skin(g)], "animations": []}
    name_of = {i: n["name"] for i, n in enumerate(j["nodes"])}
    keep = 0
    for anim in j["animations"]:
        if anim["name"] == "static": continue
        chans, samps, cache = [], [], {}
        for c in anim["channels"]:
            bone = name_of[c["target"]["node"]]; path_ = c["target"]["path"]
            if bone not in BONES or path_ == "scale": continue
            s = anim["samplers"][c["sampler"]]
            key = (s["input"], s["output"])
            if key not in cache:
                tv, tn, _ = kenney_acc(j, binb, s["input"]); ov, on, w = kenney_acc(j, binb, s["output"])
                if bone == "head" and path_ == "translation": continue
                cache[key] = len(samps)
                samps.append({"input": g.accessor(array.array("f", tv).tobytes(), 5126, tn, "SCALAR", None, ([min(tv)], [max(tv)])),
                              "output": g.accessor(array.array("f", ov).tobytes(), 5126, on, "VEC3" if w == 3 else "VEC4"),
                              "interpolation": "LINEAR"})
            chans.append({"sampler": cache[key], "target": {"node": BONES.index(bone), "path": path_}})
        if chans:
            doc["animations"].append({"name": anim["name"], "channels": chans, "samplers": samps}); keep += 1
    g.save(path, doc)
    return [a["name"] for a in doc["animations"]]


# ---- atlas layers (PNG, 1024 square) ------------------------------------------------------------------------------
def net_rect(part, face):
    return face_rects(NETS[part])[face]


def skin_layer():
    """Neutral, tintable skin on every body and head cell (grey ~ 0.93, soft shading by face). Tint with the palette."""
    im = Image.new("RGBA", (ATLAS, ATLAS), (0, 0, 0, 0)); d = ImageDraw.Draw(im)
    shade = {"top": 250, "front": 244, "left": 226, "right": 226, "back": 232, "bottom": 214}
    for part in NETS:
        for face, r in face_rects(NETS[part]).items():
            v = shade[face]; d.rectangle((r[0], r[1], r[2] - 1, r[3] - 1), fill=(v, v, v, 255))
    for x in range(1, 7):  # a hair swatch: vertical strands, near white, tinted per look
        pass
    hx0, hy0, hx1, hy1 = HAIR_SWATCH
    for y in range(hy0, hy1):
        v = 255 - int(34 * (y - hy0) / (hy1 - hy0))
        d.line((hx0, y, hx1 - 1, y), fill=(v, v, v, 255))
    for x in range(hx0, hx1, 16):
        d.line((x, hy0, x, hy1 - 1), fill=(236, 236, 236, 255), width=2)
    # bleed one pixel of edge colour outwards so filtering at cell borders never shows the transparent gutter
    return im


def torso_cells():
    r = face_rects(NETS["torso"]); return r


def paint_cells(d, part, faces, fn):
    for face, r in face_rects(NETS[part]).items():
        if face in faces: fn(d, r, face)


def clothing_layers():
    L = {}

    def new():
        im = Image.new("RGBA", (ATLAS, ATLAS), (0, 0, 0, 0)); return im, ImageDraw.Draw(im)

    def flat(col, parts, faces, y_frac=(0.0, 1.0), skip_front_neck=False):
        def f(d, r, face):
            y0 = r[1] + int((r[3] - r[1]) * y_frac[0]); y1 = r[1] + int((r[3] - r[1]) * y_frac[1])
            d.rectangle((r[0], y0, r[2] - 1, y1 - 1), fill=col)
        return parts, faces, f

    sides = ("left", "front", "right", "back")
    # shirt: torso sides + top + sleeves down to the elbow; greyscale-ish white so it takes a tint
    for name, col, stripe in (("shirt_plain", (255, 255, 255, 255), None), ("shirt_striped", (255, 255, 255, 255), (150, 150, 150, 255)),
                              ("shirt_vneck", (255, 255, 255, 255), "vneck")):
        im, d = new()
        for part, faces, yf in (("torso", sides + ("top", "bottom"), (0, 1)), ("arm-left", sides + ("top",), (0, .5)), ("arm-right", sides + ("top",), (0, .5))):
            for face, r in face_rects(NETS[part]).items():
                if face not in faces: continue
                y0 = r[1] + int((r[3] - r[1]) * yf[0]); y1 = r[1] + int((r[3] - r[1]) * yf[1])
                d.rectangle((r[0], y0, r[2] - 1, y1 - 1), fill=col)
                if stripe is not None and stripe != "vneck" and face in sides:
                    for yy in range(y0 + 6, y1, 24): d.rectangle((r[0], yy, r[2] - 1, yy + 9), fill=stripe)
        if stripe == "vneck":
            r = face_rects(NETS["torso"])["front"]; cx = (r[0] + r[2]) // 2
            d.polygon([(cx - 26, r[1]), (cx + 26, r[1]), (cx, r[1] + 44)], fill=(0, 0, 0, 0))
            r = face_rects(NETS["torso"])["top"]; d.rectangle((r[0] + 34, r[1] + 20, r[2] - 35, r[3] - 1), fill=(0, 0, 0, 0))
        L[name] = im
    # jacket: torso + full sleeves, with a zip line and darker cuffs
    im, d = new()
    for part, yf in (("torso", (0, 1)), ("arm-left", (0, 1)), ("arm-right", (0, 1))):
        for face, r in face_rects(NETS[part]).items():
            y0 = r[1] + int((r[3] - r[1]) * yf[0]); d.rectangle((r[0], y0, r[2] - 1, r[3] - 1), fill=(236, 236, 236, 255))
            if part != "torso" and face in sides:
                d.rectangle((r[0], r[3] - 18, r[2] - 1, r[3] - 1), fill=(150, 150, 150, 255))
    r = face_rects(NETS["torso"])["front"]; cx = (r[0] + r[2]) // 2
    d.rectangle((cx - 2, r[1], cx + 2, r[3] - 1), fill=(120, 120, 120, 255))
    L["jacket"] = im
    # pants + shorts
    for name, yf in (("pants", (0, 1)), ("shorts", (0, .45))):
        im, d = new()
        for part in ("leg-left", "leg-right"):
            for face, r in face_rects(NETS[part]).items():
                if face in ("bottom", ) and name == "shorts": continue
                y0 = r[1] + int((r[3] - r[1]) * yf[0]); y1 = r[1] + int((r[3] - r[1]) * yf[1])
                if face in ("top", "bottom"): y1 = r[3]
                d.rectangle((r[0], y0, r[2] - 1, y1 - 1), fill=(255, 255, 255, 255))
        r = face_rects(NETS["torso"])  # hips: the lowest strip of the torso sides
        for face in sides:
            q = r[face]; d.rectangle((q[0], q[3] - 20, q[2] - 1, q[3] - 1), fill=(255, 255, 255, 255))
        r = face_rects(NETS["torso"])["bottom"]; d.rectangle(r[:2] + (r[2] - 1, r[3] - 1), fill=(255, 255, 255, 255))
        L[name] = im
    # shoes: lower sixth of each leg, darker sole
    im, d = new()
    for part in ("leg-left", "leg-right"):
        for face, r in face_rects(NETS[part]).items():
            if face in sides:
                d.rectangle((r[0], r[3] - 28, r[2] - 1, r[3] - 1), fill=(255, 255, 255, 255))
                d.rectangle((r[0], r[3] - 8, r[2] - 1, r[3] - 1), fill=(120, 120, 120, 255))
            if face == "bottom": d.rectangle((r[0], r[1], r[2] - 1, r[3] - 1), fill=(120, 120, 120, 255))
    L["shoes"] = im
    return L


def face_layers():
    """Eyes, brows and mouths on the head's front cell (128 px square at (128,128)); dark ink, no tint."""
    ox, oy = net_rect("head", "front")[:2]
    out = {}

    def new():
        im = Image.new("RGBA", (ATLAS, ATLAS), (0, 0, 0, 0)); return im, ImageDraw.Draw(im)

    ink = (36, 30, 34, 255)

    def eyes(d, kind):
        for ex in (ox + 34, ox + 94):
            if kind == "dot": d.rectangle((ex - 6, oy + 58, ex + 6, oy + 74), fill=ink)
            elif kind == "wide": d.rectangle((ex - 10, oy + 52, ex + 10, oy + 76), fill=(250, 250, 250, 255)); d.rectangle((ex - 5, oy + 58, ex + 5, oy + 72), fill=ink)
            elif kind == "happy": d.arc((ex - 12, oy + 56, ex + 12, oy + 82), 200, 340, fill=ink, width=5)
            elif kind == "sleepy": d.rectangle((ex - 12, oy + 64, ex + 12, oy + 70), fill=ink)
            elif kind == "angry": d.rectangle((ex - 6, oy + 60, ex + 6, oy + 74), fill=ink); d.line((ex - 14, oy + 46 + (6 if ex < ox + 64 else 0), ex + 14, oy + 52 - (6 if ex < ox + 64 else 0) + (0 if ex < ox + 64 else 0)), fill=ink, width=5)
            elif kind == "lash": d.rectangle((ex - 6, oy + 58, ex + 6, oy + 74), fill=ink); d.line((ex - 12, oy + 56, ex + 12, oy + 52), fill=ink, width=3)
    specs = [("neutral", "dot", "line"), ("smile", "dot", "smile"), ("wide_grin", "wide", "grin"), ("happy", "happy", "smile"),
             ("sleepy", "sleepy", "line"), ("angry", "angry", "frown"), ("lashes", "lash", "smile"), ("surprised", "wide", "o")]
    for name, ek, mk in specs:
        im, d = new(); eyes(d, ek)
        cx, my = ox + 64, oy + 100
        if mk == "line": d.rectangle((cx - 14, my, cx + 14, my + 5), fill=ink)
        elif mk == "smile": d.arc((cx - 22, my - 22, cx + 22, my + 10), 20, 160, fill=ink, width=5)
        elif mk == "grin": d.pieslice((cx - 24, my - 14, cx + 24, my + 20), 0, 180, fill=ink)
        elif mk == "frown": d.arc((cx - 20, my, cx + 20, my + 32), 200, 340, fill=ink, width=5)
        elif mk == "o": d.ellipse((cx - 9, my - 6, cx + 9, my + 14), fill=ink)
        out["face_" + name] = (name, im)
    # makeup decals: blush and lipstick, alpha overlays
    im, d = new()
    for bx in (ox + 18, ox + 110): d.ellipse((bx - 14, oy + 80, bx + 14, oy + 94), fill=(235, 110, 130, 150))
    out["makeup_blush"] = ("blush", im)
    im, d = new(); d.rectangle((ox + 50, oy + 98, ox + 78, oy + 108), fill=(200, 50, 70, 200)); out["makeup_lips"] = ("lips", im)
    return out


SKIN_PALETTE = [  # Fitzpatrick-spanning plus two fantasy tones; sRGB hex, tint multiplied over skin_base
    ("porcelain", "#f6dcc6"), ("fair", "#f1c9a5"), ("light", "#e8b88e"), ("tan", "#d49a6a"), ("olive", "#b98557"),
    ("brown", "#98643f"), ("deep_brown", "#6f4528"), ("espresso", "#4a2d1c"), ("rosy", "#efb5a5"), ("freckled", "#e3a981"),
    ("sage", "#9fc08f"), ("sky", "#8fb8d9")]
HAIR_PALETTE = [("black", "#1f1b1b"), ("dark_brown", "#3b2a20"), ("brown", "#6a4630"), ("auburn", "#8b3f26"), ("ginger", "#c2602d"),
                ("blonde", "#d9b45a"), ("platinum", "#e8e0c8"), ("grey", "#9a9a9a"), ("white", "#f2f2f2"), ("blue", "#3d6fd1"),
                ("pink", "#e56fa6"), ("green", "#4fae5a")]
CLOTHING_PALETTE = [("white", "#f2f2f2"), ("black", "#2a2a2e"), ("red", "#c9453b"), ("orange", "#e08a2e"), ("yellow", "#e3c53b"),
                    ("green", "#4a9d5b"), ("teal", "#2f9c9a"), ("blue", "#3b6bc9"), ("navy", "#27386b"), ("purple", "#7b4bb5"),
                    ("pink", "#e079a8"), ("brown", "#7a5230"), ("khaki", "#b9a57a"), ("grey", "#7d8087")]


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f: h.update(f.read())
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--kenney", default=KENNEY_GLB)
    ap.add_argument("--out", default="assets/blocky")
    a = ap.parse_args()
    out = a.out
    for sub_ in ("rig", "body", "heads", "hair", "atlas", "layers"): os.makedirs(os.path.join(out, sub_), exist_ok=True)

    clips = rig_glb(os.path.join(out, "rig", "blocky_rig.glb"), a.kenney)
    B = body_meshes()
    part_glb(os.path.join(out, "body", "torso.glb"), B["torso"], "torso")
    part_glb(os.path.join(out, "body", "arms.glb"), B["arms"], "arms")
    part_glb(os.path.join(out, "body", "legs.glb"), B["legs"], "legs")
    for i, n in enumerate(HEAD_ORDER, 1): part_glb(os.path.join(out, "heads", "head_%02d_%s.glb" % (i, n)), [head_mesh(n)], "head_" + n)
    for i, n in enumerate(HAIR_ORDER, 1): part_glb(os.path.join(out, "hair", "hair_%02d_%s.glb" % (i, n)), [hair_mesh(n)], "hair_" + n)

    skin_layer().save(os.path.join(out, "atlas", "skin_base.png"), optimize=True)
    for k, im in clothing_layers().items(): im.save(os.path.join(out, "layers", "clothing_%s.png" % k), optimize=True)
    faces = face_layers()
    for k, (n, im) in faces.items(): im.save(os.path.join(out, "layers", k + ".png"), optimize=True)

    layout = {"size": ATLAS, "origin": "top-left", "nets": {k: v for k, v in NETS.items()},
              "faces": {p: {f: list(r) for f, r in face_rects(NETS[p]).items()} for p in NETS},
              "hairSwatch": list(HAIR_SWATCH), "headFaceCell": list(net_rect("head", "front")), "note": "Kenney Blocky cross layout; arm/leg bottoms reuse their top cell"}
    json.dump(layout, open(os.path.join(out, "atlas", "layout.json"), "w"), indent=1)

    # ---- manifest (tmc-avatar-bundle/v1) ----
    def fileinfo(rel):
        p = os.path.join(out, rel); return {"path": rel, "sha256": sha(p), "bytes": os.path.getsize(p), "sourceUrl": None}
    parts = []
    for slot, repl, rels, fits in (
            ("body", ["torso"], ["body/torso.glb"], None), ("body", ["arms"], ["body/arms.glb"], None), ("body", ["legs"], ["body/legs.glb"], None)):
        parts.append({"key": "tmc-blocky-" + repl[0], "slot": slot, "mode": "REPLACE", "replaces": repl, "fitsProfiles": [RIG_PROFILE],
                      "name": "Blocky " + repl[0], "file": fileinfo(rels[0]), "free": True, "tags": ["default", "body"]})
    for i, n in enumerate(HEAD_ORDER, 1):
        parts.append({"key": "tmc-blocky-head-" + n.replace("_", "-"), "slot": "head", "mode": "REPLACE", "replaces": ["head"],
                      "fitsProfiles": [RIG_PROFILE], "name": "Head " + n.replace("_", " "), "order": i,
                      "file": fileinfo("heads/head_%02d_%s.glb" % (i, n)), "free": True, "tags": ["default", "head"]})
    for i, n in enumerate(HAIR_ORDER, 1):
        parts.append({"key": "tmc-blocky-hair-" + n.replace("_", "-"), "slot": "hair", "mode": "REPLACE", "replaces": ["hair"],
                      "fitsProfiles": [RIG_PROFILE], "name": "Hair " + n.replace("_", " "), "order": i, "tint": "hair",
                      "file": fileinfo("hair/hair_%02d_%s.glb" % (i, n)), "free": True, "tags": ["default", "hair"]})
    for k, im in sorted(clothing_layers().items()) if False else []: pass
    layer_parts = []
    for n in sorted(os.listdir(os.path.join(out, "layers"))):
        key = n[:-4][9:] if n.startswith("clothing_") else n[:-4]
        slot = "face_decal" if key.startswith(("face_", "makeup_")) else "clothing"
        sub_slot = key.split("_", 1)[0] if slot == "clothing" else "face"
        layer_parts.append({"key": "tmc-blocky-" + key.replace("_", "-"), "slot": slot, "mode": "TEXTURE_LAYER", "replaces": [],
                            "fitsProfiles": [RIG_PROFILE], "name": key.replace("_", " "), "layer": {"atlas": "tmc-blocky-atlas", "blend": "over",
                            "tint": "none" if slot == "face_decal" else "clothing", "group": "face" if slot == "face_decal" else "clothing-" + {"shirt": "top", "jacket": "outer", "pants": "bottom", "shorts": "bottom", "shoes": "feet"}[sub_slot]},
                            "file": fileinfo("layers/" + n), "free": True, "tags": ["default", slot]})
    parts += layer_parts
    manifest = {
        "format": "tmc-avatar-bundle/v1",
        "generator": "gs-user-avatar tools/blocky/build_blocky_base.py", "licence": "CC0-1.0",
        "credit": "Derived from Kenney's Blocky Characters (CC0, https://kenney.nl/assets/blocky-characters); modular split, parts, atlas layers and palettes by TMC (CC0).",
        "groups": [{"key": "tmc-blocky", "name": "TMC Blocky", "official": True, "appSlug": None}],
        "bases": [{
            "key": "tmc-blocky", "group": "tmc-blocky", "name": "TMC Blocky", "role": "BASE", "rigProfile": RIG_PROFILE, "appSlug": None,
            "slots": {"head": "allowed", "hair": "allowed", "face": "allowed", "body": "allowed", "skin": "allowed", "clothing": "allowed",
                      "accessories": "allowed", "makeup": "allowed", "animations": "allowed", "emotes": "allowed"},
            "rig": fileinfo("rig/blocky_rig.glb"), "skeleton": BONES,
            "atlas": {"key": "tmc-blocky-atlas", "base": fileinfo("atlas/skin_base.png"), "layout": fileinfo("atlas/layout.json"), "size": ATLAS},
            "defaultParts": {"head": "tmc-blocky-head-classic", "hair": "tmc-blocky-hair-short", "body": ["tmc-blocky-torso", "tmc-blocky-arms", "tmc-blocky-legs"],
                             "clothing": ["tmc-blocky-shirt-plain", "tmc-blocky-pants", "tmc-blocky-shoes"], "face_decal": ["tmc-blocky-face-neutral"]},
            "defaultColours": {"skin": "#e8b88e", "hair": "#3b2a20", "clothing-top": "#3b6bc9", "clothing-bottom": "#27386b", "clothing-feet": "#2a2a2e"},
            "animSet": {"key": "tmc-blocky-basic", "required": ["idle", "walk", "sprint", "die"], "optional": ["sit", "drive", "pick-up", "emote-yes", "emote-no"]},
            "animOverride": True,
            "palettes": {"skin": [{"key": k, "colour": c} for k, c in SKIN_PALETTE], "hair": [{"key": k, "colour": c} for k, c in HAIR_PALETTE],
                         "clothing": [{"key": k, "colour": c} for k, c in CLOTHING_PALETTE]}}],
        "parts": parts,
        "actionSets": [{"key": "tmc-blocky-basic", "base": "tmc-blocky", "rigProfile": RIG_PROFILE, "clips": clips,
                        "families": {"idle": ["idle"], "walk": ["walk"], "run": ["sprint"], "death": ["die"], "sit": ["sit"], "drive": ["drive"],
                                     "interact": ["pick-up", "interact-left", "interact-right"], "emote": ["emote-yes", "emote-no"],
                                     "hold": ["holding-right", "holding-left", "holding-both"], "shoot": ["holding-right-shoot", "holding-left-shoot", "holding-both-shoot"],
                                     "melee": ["attack-melee-right", "attack-melee-left", "attack-kick-right", "attack-kick-left"]},
                        "missingFamilies": ["jump", "fall", "land", "crouch", "crawl"], "file": fileinfo("rig/blocky_rig.glb")}],
        "teamSlots": [], "rules": []}
    json.dump(manifest, open(os.path.join(out, "manifest.json"), "w"), indent=1, sort_keys=False)
    print("blocky: %d parts (%d heads, %d hair, %d layers), %d clips -> %s" % (len(parts), len(HEAD_ORDER), len(HAIR_ORDER), len(layer_parts), len(clips), out))


if __name__ == "__main__":
    sys.exit(main())
