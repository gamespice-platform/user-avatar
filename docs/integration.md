<p align="right"><a href="../README.md">← Back to README</a></p>

# Integration

How a player's avatar is resolved, stored on the backbone, exported for the web editor and built into nodes, and how this addon meets the others without importing any. The document itself is [document.md](document.md).

## A player with nothing stored is the GAME's default, when it has one

`resolve` hands a player with no stored avatar `schema.default_avatar()`: one document, so everybody without an avatar is the same person. Every game draws its stock characters by hashing an id and rightly prefers what the platform resolved to its own fallback, so without a hook the variety lasts exactly until GameSpice Platform admits somebody, and then the whole server is one capsule.

`GSAvatarManager.default_avatar_fn(user_key) -> GSAvatar` is the game's stock look, asked with the scoped key (so a player is the same person on every visit) and validated like anything stored.

- One that does not fit the schema falls back to the schema's default with a WARN, because a stock look is never a reason to leave somebody undrawn.
- One that answers null falls back with no line at all: null is "no opinion", which is what `GSPlatformIdentity`'s wrapper says for a game that set no stock function, and a WARN per first-time player of such a game would be a warning about a configuration nobody got wrong.

GameSpice Platform's `GSPlatformIdentity` wires the game's `stock_avatar_fn` into it.

## The site's avatar is over the site's schema, and a game translates it

A member has one avatar on the site, over its `builtin` schema (the Kenney kit's eighteen painted skins, chosen per face, top and legs), and every game has its own schema. `conform` rightly refuses a document for another schema, so without a translation every member arrives as stock in every game.

`GSAvatarManager.translate_fn(foreign) -> GSAvatar` is the game saying what the site's choices mean in its own terms ("their torso skin is my body"), and runs before conform and validate, so what it returns is held to this schema and its entitlements like anything stored. No function, or null, is the default with a DEBUG line: a document this game cannot read is a person it draws as stock, not an error. A game may still keep its own per-game choices; the translation is only the default path.

**Unsaved is no avatar.** The site answers every member, and one who never opened its editor gets the default document with `saved: false`. `GSAvatarSync.fetch` returns null for it, so the game's own per-player stock look applies instead of every such member translating to the same person.

## The backbone store, and why the wire format is not the packed one

`GSAvatarStoreBackbone` is the third store, and the one that makes an avatar follow a player between servers. It speaks three addresses (`GET`/`PUT`/`DELETE /user/{key}/avatar`) with a **server-scoped** credential; the full specification lives on the backbone at `docs/api/avatar-protocol.md`.

**It sends `GSAvatar.to_dict()`, not `GSAvatarSync.write`.** The packed format exists for the match, where a document travels to thirty peers and indices into the schema turn several hundred bytes into about twenty. A backbone is asked once per player per join, JSON is what an HTTP API elsewhere can read, and (the deciding reason) an index-based encoding requires both ends to hold the SAME schema, which a backbone serving several games does not.

**The key is a scoped derivation, never an account id.** That is the whole reason `GSAvatarKey` is only a structural check: this addon receives a key and files a document under it. Whoever mints identities does the scoping, and a server that could compute it could correlate its players against every other server's.

**`_store` compares the backbone's digest against its own and warns.** A backbone that canonicalises differently breaks cache invalidation for every client and reports nothing, so `GSAvatarSync.publish` returns the digest the SERVER reported when there is one, rather than echoing ours, which would always agree with itself. The publish still succeeds: the write happened, and failing it afterwards would be a lie about what is stored.

**Its HTTP client is parented to the root on `open` and freed on `close`.** `GSHttp` is a Node that sends through `HTTPRequest` children, which refuse with engine error 3 (Unconfigured) outside the tree, and the store is a RefCounted with no tree of its own. `_open` adds a client it built to the root deferred (open may run inside somebody's `_ready`) and awaits a frame so the first request finds it there; `_close` frees only a client it built, never one a host supplied. Because `_open` suspends, `GSAvatarStore.open()` lets one attempt run at a time and a second caller waits for it: a manager's `_ready` and its host's `setup()` both open the store.

`FakeBackboneHttp` in the demo serves the protocol from a dictionary, so the store runs through the shared store contract offline like the other two. It extends `GSHttp` rather than duck-typing it (the store's transport is typed), and overriding `request()` alone covers all three verbs because `get_json` and `put_json` are built on it. **A fake more forgiving than the real client is worse than no fake**, which is why it answers 404 for an unrecognised path, returns the real response dictionary rather than bare bytes, and refuses outside the tree as `HTTPRequest` does. The "backbone store transport" section drives the real `GSHttp` against a closed loopback port, because a fake that overrides `request()` cannot see the transport at all.

## Exporting for a web editor

`tools/export_avatar_manifest.gd` is an `EditorScript` that walks a schema, exports every part's scene to `.glb`, and writes the web manifest the website's editor consumes. It is an editor script because glTF export needs the editor's own `GLTFDocument` state, which a `--headless --script` run does not have.

Two things it deliberately refuses to guess: the **palette** (a channel count is not a set of colours, and that is the only choice a member has for such a slot) and **which parts are free** (entitlements are commerce, and commerce belongs on a backbone). Both are marked in the output.

## Building nodes: plan here, apply in GameSpice Player Char

`GSAvatarBuilder.plan()` works out which parts go where, in what order, with which colours, and which have fallen back: pure logic over ids, testable headless where a failure has one cause. It has to stay here, because a planner living in a rendering addon would be one a server had to install a rendering addon to run.

The *general* version of applying a plan (clearing a mount, instantiating a part, writing per-instance tints) lives in GameSpice Player Char as `GSPlayerModelBuilder`, written against a plain-dictionary plan, so a character's own customisation document, a class's model and a loadout's view model all share it. `plan_dicts()` is the seam and `GSPlayerModelBuilder.from_plan` is the other side of it. **Neither addon imports the other**, and `apply()` here still works and is still tested, for a game that installs only this one.

Tinting uses `set_instance_shader_parameter`, not material swaps. Two players wearing the same part share the `Resource` loaded from disk, so editing a material in place recolours both of them: a bug that only appears with more than one player in the level.

## Avatar bases: one merged mesh per look

The look v2 (spec: `~/docs/avatar-bases-gameplan.md` §2 and §5; the site's contract doc `docs/avatar-bases-api.md` was not written yet, so `GSAvatarLook` and `GSAvatarBundle` are read against the spec) is `{baseKey, parts, colours, decals, animSet?, emotes[]}` over a `tmc-avatar-bundle/v1` of bases and parts.

- **Resolution** (`GSAvatarLookResolver`): override > game > member > base defaults. The game's `GSAvatarGamePolicy` limits the bases, forces parts and turns slots off. A base's `off` slot drops a part and a `forced` one keeps its default. `pick()` walks team > member > default and ends at `none()`.
- **Merge** (`GSAvatarAssembler.merge`): the base scene's meshes, then each part. A REPLACE part hides the base meshes in its `replaces` slots and is re-bound to the base skeleton **by bone name**, so a part rigged with another bone order still fits. An ATTACH part is baked rigid at its slot's bone and offset. Surfaces are grouped per material, colours are baked into vertex colours and decals into a copied albedo. The base scene is freed only after the parts, because the parts resolve their bones through its skeleton (a freed skeleton reads as null, and every part then landed on the hips).
- **Cache** (`GSAvatarMeshCache.shared()`): by `Resolved.mesh_hash` (base, base content hash, parts, colours, decals). Every figure with that look, bots included, holds one reference, and the last one to leave frees the mesh. `max_looks` is 0 = unlimited; over it, `store` fails with CODE_QUOTA.
- **None**: a look with no base, or a base that fails to load, gives `none_node()`. That is an invisible `Node3D` with `NONE_META`, logged at info and never an error, so a game with no avatar content still runs.
- **Animation**: the base's `animOverride` and `GSAvatarGamePolicy.anim_override` must both allow it. Playing the override is GameSpice Player Char's `GSHumanoidFigure.set_anim_override` (`GSHumanoidAnimOverride`). The gun, melee, hit and death clips stay the game's, and a missing clip falls back through `GSHumanoidClipFamilies`.

- **Clothing and makeup layers** (`GSAvatarAtlas`): TEXTURE_LAYER parts (shirt, pants, jacket, shoes) and look decals are PNGs on the base's own UVs. `GSAvatarAssembler.merge` composites them at merge time into one runtime atlas per source texture: the skin tint is multiplied in first, then the layers are alpha-over in slot order. The vertex colours of the skin ranges go back to white so clothing is not tinted twice. Images come from `GSAvatarContentCache.load_image` (or `image_fn`), capped at `MAX_LAYER_PIXELS`. A base with no atlas texture notes that in `notes` and paints nothing.

On the bench (`avatar_bases.tscn`, 32 figures, headless on PH), the before layout of one node per part is 6 mesh instances and 6 surfaces per figure. The merged layout is 1 mesh instance and 3 surfaces. The first merge takes about 3.5 ms, and every later figure is a cache hit at about 0.04 ms.

## Coupling: nothing is imported

- **GameSpice Cloud** is found through `GSRegistry` as `gs_cloud_client` and duck-typed on `resolve(content_id)`. Absent, parts naming content are simply unavailable, which is correct: the game did not ship them and nothing can fetch them.
- **GameSpice User** is found as `gs_user_manager`, and only to keep the profile's avatar digest current. Best-effort: an avatar publish must not fail because a profile write did.
- **gs-net** is not mentioned anywhere. `GSAvatarSync.write`/`read` take a `Variant` writer and call its methods by name, the same way `GSTransportENet` reaches ENet, because a script that so much as mentions a missing `class_name` fails to parse and takes everything referencing it down too. `FakeWire` in the demo checks that contract without the dependency present.

## Using the plan with GameSpice Player Char

```gdscript
var steps := GSPlayerModelBuilder.from_plan(GSAvatarBuilder.plan_dicts(plan))
GSPlayerModelBuilder.apply(steps, rig, placeholder)
```
