class_name GSAvatarAtlas
extends RefCounted

## The runtime atlas compositor for clothing and makeup. A base's skin atlas and every TEXTURE_LAYER and DECAL PNG
## share one UV layout (the Blocky base's is [code]assets/blocky/atlas/layout.json[/code]), so a look is composited by
## alpha-over on the same pixels: skin tinted by the skin colour, then shirt, pants, jacket and shoes (each tinted by
## its colour target when the look sets one), then the face decal and the look's own decals. One [Image] per look hash.
## Pure image work: loads nothing, draws nothing. Costs are per look hash, never per frame.

## Layers are brought to the base's size, but no larger than this per side (0 keeps the base's size).
static var max_size := 1024


## [param skin] multiplied by [param tint] ([code]null[/code] keeps it), as a new RGBA8 image at most [member max_size] wide.
static func skin(skin_image: Image, tint: Variant) -> Image:
	var img := _rgba(skin_image)
	if img == null:
		return null
	if max_size > 0 and (img.get_width() > max_size or img.get_height() > max_size):
		img.resize(mini(img.get_width(), max_size), mini(img.get_height(), max_size), Image.INTERPOLATE_BILINEAR)
	if tint is Color:
		multiply(img, tint)
	return img


## Alpha-overs [param layer] onto [param dst] in place, scaled to its size, multiplied by [param tint] first when given.
## False when the layer holds no readable image.
static func over(dst: Image, layer: Image, tint: Variant = null) -> bool:
	var src := _rgba(layer)
	if src == null or dst == null or dst.is_empty():
		return false
	if src.get_size() != dst.get_size():
		src.resize(dst.get_width(), dst.get_height(), Image.INTERPOLATE_BILINEAR)
	if tint is Color:
		multiply(src, tint)
	dst.blend_rect(src, Rect2i(Vector2i.ZERO, src.get_size()), Vector2i.ZERO)
	return true


## Multiplies the colour channels of [param img] (RGBA8) by [param tint]; alpha is kept. White is a no-op.
static func multiply(img: Image, tint: Color) -> void:
	var r := tint.r8
	var g := tint.g8
	var b := tint.b8
	if r == 255 and g == 255 and b == 255:
		return
	var data := img.get_data()
	var n := data.size()
	var i := 0
	while i < n:
		data[i] = (data[i] * r + 127) / 255
		data[i + 1] = (data[i + 1] * g + 127) / 255
		data[i + 2] = (data[i + 2] * b + 127) / 255
		i += 4
	img.set_data(img.get_width(), img.get_height(), false, Image.FORMAT_RGBA8, data)


## Skin, then [param layers] in order: [code][{image: Image, tint: Color|null}][/code]. A null skin gives null.
static func compose(skin_image: Image, skin_tint: Variant, layers: Array) -> Image:
	var out := skin(skin_image, skin_tint)
	if out == null:
		return null
	for row: Dictionary in layers:
		var _ok := over(out, row["image"], row.get("tint"))
	return out


## An [Image] or [Texture2D] as a fresh uncompressed RGBA8 image, or null when it is neither or empty.
static func _rgba(v: Variant) -> Image:
	var img: Image = null
	if v is Image:
		img = (v as Image).duplicate()
	elif v is Texture2D:
		img = (v as Texture2D).get_image()
	if img == null or img.is_empty():
		return null
	if img.is_compressed():
		img.decompress()
	img.convert(Image.FORMAT_RGBA8)
	return img
