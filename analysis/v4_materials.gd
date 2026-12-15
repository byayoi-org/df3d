extends "res://scripts/world.gd"

# Dump before tonemapping. Each RGB triplet stores three consecutive components
# from CUSTOM3, COLOR, UV or UV2. Keep a separate sum pass as a cross-check.
var passes:=[14,15,16,17,18,9,4,5,6,1]
var prefix:=""


func start() -> void:
	super.start()
	if not ready:
		return
	if not lighting.history:
		push_error("Forward+ history buffers required")
		quit(1)
		return
	prefix=Lighting.option("name","weights")
	if "--displaced" in args:
		passes=[6,4,13,1]
	mode=passes.pop_front()
	output=prefix+"-"+str(mode)
	fixed=0
	stream.regional=false
	update_view()


func _process(delta:float) -> bool:
	var result:=super._process(delta)
	root.use_taa=false
	return result


func capture() -> void:
	await RenderingServer.frame_post_draw
	if root.get_texture().get_image().save_png(LOCAL+"preview/"+output+".png")!=OK:
		quit(1)
		return
	if passes.is_empty():
		quit()
		return
	mode=passes.pop_front()
	output=prefix+"-"+str(mode)
	settled=0
	update_view()

