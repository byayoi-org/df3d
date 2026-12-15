extends SceneTree

# Compare alpha coverage across mip levels. 128 is the normal leaf cutoff
# in static_prop.gdshader, higher values approximate the near-eye fade.
const THRESHOLDS := [1, 51, 77, 102, 128, 153, 180, 225, 254]


func coverage(image: Image) -> void:
	image.convert(Image.FORMAT_RGBA8)
	var pixels := image.get_data()
	for level in image.get_mipmap_count() + 1:
		var width := maxi(1, image.get_width() >> level)
		var height := maxi(1, image.get_height() >> level)
		var start := image.get_mipmap_offset(level)
		var hist := PackedInt32Array()
		hist.resize(256)
		for i in range(start + 3, start + 4 * width * height, 4):
			hist[pixels[i]] += 1
		for i in range(254, -1, -1):
			hist[i] += hist[i + 1]
		var row := []
		for threshold in THRESHOLDS:
			row.append(snappedf(100.0 * hist[threshold] / (width * height), .1))
		print("%dx%d " % [width, height], row)


func _initialize() -> void:
	var reader := preload("res://scripts/assets.gd").new()
	reader.file = FileAccess.open("res://.local/assets.bin", FileAccess.READ)
	var info = JSON.parse_string(FileAccess.get_file_as_string("res://.local/library.json"))
	if not reader.file or not info is Dictionary or info.get("schema") != 5 or reader.file.get_length() != int(info.bytes):
		push_error("Missing or outdated local asset cache. Run tools/prepare.py")
		quit(1)
		return
	reader.info = info
	var seen := {}
	print("Coverage (%) at alpha >= ", THRESHOLDS)
	for surface in reader.info.surfaces.values():
		var ref: String = surface.channels.get("albedo", "")
		if not ref or not surface.channels.has("translucency") or seen.has(ref):
			continue
		seen[ref] = true
		print(surface.name)
		var image := reader.read_image(ref)
		if not image or (image.is_compressed() and image.decompress() != OK):
			push_error("Cannot decode texture " + ref)
			quit(1)
			return
		coverage(image)
	print("Translucent textures: ", seen.size())
	quit(int(seen.is_empty()))
