[![User Avatar - GameSpice addon](https://raw.githubusercontent.com/gamespice-platform/user-avatar/main/docs/banner.png)](https://moddingcommunity.com/a/9-gs-user-avatar)

Player avatars as data, so a dedicated server can check one without ever loading a mesh. An avatar is a schema id, a set of part ids and a set of colours: a few dozen bytes. The server validates it against the schema and the player's entitlements, and a client resolves the part ids to real assets.

This is a GameSpice addon, MIT, built with Claude Code, tested headless with `examples/avatar_demo.tscn`. The games in [Zee's Games](https://zeesgames.com) are built on GameSpice addons and run on live servers, and avatars are validated by this code there. Bug reports go to the [issue tracker](https://github.com/gamespice-platform/user-avatar/issues).

## Install

1. Get [Godot 4.7](https://godotengine.org/download).
2. Either use [GameSpice Bootstrap](https://github.com/gamespice-platform/bootstrap), which clones every project and links the addons, or copy `addons/gs_user_avatar/` and [GameSpice Core](https://github.com/gamespice-platform/core)'s `addons/gs_core/` into your project and enable both in *Project > Project Settings > Plugins*.

GameSpice Core and [GameSpice Save](https://github.com/gamespice-platform/save) (copy its `addons/gs_save/` beside `gs_core`) are the dependencies. [GameSpice User](https://github.com/gamespice-platform/user), [GameSpice Cloud](https://github.com/gamespice-platform/cloud), [GameSpice Net](https://github.com/gamespice-platform/net) and [GameSpice Server](https://github.com/gamespice-platform/server) work with it, and none is imported.

## Use

```gdscript
var avatars := GSAvatarManager.new()
avatars.schema = preload("res://avatars/humanoid.tres")
add_child(avatars)

# Server: what should this player look like?
var resolved := await avatars.resolve(user_key, entitlements)

# Server: a client sent us a new one.
var published := await avatars.publish(user_key, incoming, entitlements)
if not published.ok:
    print(published.error)   # "You do not have that item."
```

An avatar names its parts rather than embedding them:

```gdscript
var a := GSAvatar.make(&"humanoid")
a.set_part(&"hair", &"hair_long")
a.set_colour(&"hair", 0, Color("6b4423"))
```

Validation answers four questions from ids alone: does the slot exist, does the part exist and fit that slot, is the player entitled to it, and are the colours within the part's channel count. Nothing is loaded.

## What is in it

| Class | What it is |
| --- | --- |
| `GSAvatar` | The document: versioned, with a stable digest. |
| `GSAvatarSchema` | Slots, parts, and the `validate` and `conform` pair. |
| `GSAvatarSlot`, `GSAvatarPart` | What a game defines: layers, defaults, fallbacks, entitlement. |
| `GSAvatarEntitlements` | What one player may wear. Owns nothing by default. |
| `GSAvatarCatalogue` | Part id to content, through GameSpice Cloud when it is installed. |
| `GSAvatarBuilder` | Plan (pure) and apply (touches nodes). |
| `GSAvatarSync` | Bit-packed wire format and the back end endpoints. |
| `GSAvatarStore` | Where documents live: memory, JSON files or a back end. |
| `GSAvatarActions`, `GSAvatarActionInput` | A player's equipped emotes, poses and gestures, a starter set, and the keys (`,` `;` `/` by default, rebindable) and console commands that play them. |
| `GSAvatarContentCache` | Uploaded avatar and action GLBs, kept by content id after a size and hash check. |
| `GSAvatarManager` | Resolve, conform, validate, publish, cache, rate-limit. |

## Avatars that follow a player between servers

Set the backend to `backbone` and documents live on a web back end instead of the server's disk.

```gdscript
manager.config.backend = "backbone"
manager.config.backbone_url = "https://moddingcommunity.com/api/integration/v1"
manager.config.backbone_token = OS.get_environment("AVATAR_TOKEN")
manager.config.read_only = true    # most servers should read and never publish
```

The protocol is `GET`, `PUT` and `DELETE /user/{key}/avatar`, plus a public `GET /api/avatar/v1/schema`. It is open and anyone can implement their own; the spec is at [docs/api/avatar-protocol.md](https://moddingcommunity.com/docs/api/avatar-protocol.md).

- The server holds its own credential, never the player's.
- `{key}` is a scoped derivation, not an account id, so no two operators can compare logs and follow a player across servers (see GameSpice User).

## When things go wrong

- **Cosmetics not downloaded.** The player must still be visible. Parts declare a `fallback_id`, the catalogue walks the chain, and the plan reports what was substituted or missing so the game can show a placeholder.
- **Schema changes.** `conform()` repairs old documents instead of refusing them: it drops what no longer exists, fills required slots from defaults, and reports what changed.

## Entitlements

`GSAvatarEntitlements` is a set of part ids. Where they come from (a purchase, a season pass, a site group) is the game's business. A player owns nothing by default; a part is wearable only if it is marked free or is in the set. `enforce_entitlements` can be turned off for a creator sandbox, and warns loudly at startup when it is.

## Testing

Import the project once, then run `examples/avatar_demo.tscn` headless with Godot. It exits non-zero on failure. One `ERR avatar.store an avatar was not saved` line on stderr is expected, because the suite fails a back end write on purpose.

## Used by

### Zee's Games

Zee's Games is a collection of games I made on GameSpice, for demonstration and for fun. They show what the platform can do, and they run on live servers you can join. Anybody can create games on GameSpice, and each addon is its own repository and can be used separately from the games and from the rest of GameSpice.

These games vendor this addon:

- [Fatal Contact](https://zeesgames.com/fatal-contact)
- [Airdrift](https://zeesgames.com/airdrift)
- [Playlot](https://zeesgames.com/playlot)
- [Hungario](https://zeesgames.com/hungario)
- [Buses From Hell](https://zeesgames.com/buses-from-hell)
- [Smash Copter](https://zeesgames.com/smash-copter)
- [Zombie Zone](https://zeesgames.com/zombie-zone)
- [Hide n Seek](https://zeesgames.com/hide-n-seek)
- [Prop Hunt](https://zeesgames.com/prop-hunt)
- [Murder Mystery](https://zeesgames.com/murder-mystery)
- [Deathrun](https://zeesgames.com/deathrun)
- [Wipeout](https://zeesgames.com/wipeout)
- [Dangerous Delivery](https://zeesgames.com/dangerous-delivery)
- [Look At Me](https://zeesgames.com/look-at-me)

The whole collection is at [zeesgames.com](https://zeesgames.com).

## Licence

MIT licence, see [LICENSE](LICENSE). The only closed part of the [**GameSpice**](https://gamespice.net) platform is the web back end; you can use your own instead of GameSpice's.

## Status: work in progress

GameSpice is large and still a big work in progress, in active development. A lot of it works, but it is not ready for general use yet. APIs, addon versions and layouts can change, so expect rough edges and breaking changes. No dates are promised.

It is also a very large codebase: 94 public repositories in this organisation, many addons and many games built on them, and about 7,100 lines of code in this repo. That size is a big part of why things take time to finish and polish.

- Works today: Player avatars as data, so a dedicated server can check one without ever loading a mesh.
- Tested: headless suite `avatar_demo.tscn`.
- In use: games in Zee's Games run it on live servers.
- Not ready: the API is still moving; the latest tag is `v0.1.14` and any tag can still bring breaking changes.
- Problems and plans: [issue tracker](https://github.com/gamespice-platform/user-avatar/issues).
