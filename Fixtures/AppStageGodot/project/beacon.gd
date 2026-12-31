extends Node2D

var frame := -1


func _process(_delta: float) -> void:
	frame += 1
	queue_redraw()


func _draw() -> void:
	var phase := TAU * frame / 120.0
	var sky := Gradient.new()
	sky.offsets = PackedFloat32Array([0, 0.56, 0.84, 1])
	sky.colors = PackedColorArray([Color("111c46"), Color("725c9e"), Color("ed8d89"), Color("ffcc94")])
	for row in 440:
		draw_rect(Rect2(0, row, 1280, 1), sky.sample(row / 440.0))

	var random := RandomNumberGenerator.new()
	random.seed = 67
	for star in 105:
		var point := Vector2(random.randf() * 1280, random.randf() * 290)
		draw_circle(point, random.randf_range(0.6, 1.8), Color(1, 0.94, 0.8, 0.6 + 0.3 * sin(star + phase)))

	var moon := Vector2(914, 188)
	for radius in range(180, 60, -4):
		draw_circle(moon, radius, Color(1, 0.81, 0.6, 0.014))
	draw_circle(moon, 63, Color("ffebba"), true, -1, true)
	for index in 14:
		var offset := sin(phase + index) * 18
		var point := Vector2(random.randf() * 1280 + offset, random.randf_range(212, 370))
		draw_line(point, point + Vector2(random.randf_range(40, 250), 0), Color(1, 0.75, 0.69, 0.24), 4)

	for layer in 3:
		var ridge := PackedVector2Array([Vector2(0, 480)])
		for column in range(0, 1321, 40):
			var height := sin(column * 0.008 + layer) * 32 + random.randf() * 22
			ridge.append(Vector2(column, 362 + layer * 28 + height))
		ridge.append(Vector2(1320, 480))
		draw_colored_polygon(ridge, [Color("a36183"), Color("6a5683"), Color("494875")][layer])

	for row in 280:
		draw_rect(Rect2(0, 440 + row, 1280, 1), Color("73578a").lerp(Color("121e45"), row / 280.0))
	for wave in 570:
		var depth := random.randf()
		var center := Vector2(random.randf() * 1280, 441 + depth * 280 + sin(phase + wave) * 2)
		var reflection := absf(center.x - moon.x) < 24 + random.randf() * (36 + depth * 80)
		var tint := Color("ffbf91") if reflection else Color("bc9bc4")
		tint.a = (0.6 if reflection else 0.24) * (0.75 + 0.25 * sin(phase * 2 + wave))
		var span := Vector2(random.randf_range(3, 16) * (0.5 + depth), 0)
		draw_line(center - span, center + span, tint, 1.0 + depth * 3)

	var shadow := Color("141e41")
	var rock := PackedVector2Array([Vector2(0, 362), Vector2(156, 420), Vector2(250, 398), Vector2(405, 390), Vector2(456, 425), Vector2(520, 446), Vector2(563, 523), Vector2(670, 558), Vector2(697, 599), Vector2(0, 684)])
	draw_colored_polygon(rock, shadow)
	for index in 24:
		var base := Vector2(random.randf_range(0, 265), 430)
		var height := random.randf_range(35, 83) + (270 - base.x) * 0.3
		draw_colored_polygon(PackedVector2Array([base + Vector2(-25, 0), base + Vector2(0, -height), base + Vector2(25, 0)]), shadow)
	for band in 4:
		var top := 213 + band * 45
		var half := 24 + band * 4
		draw_colored_polygon(PackedVector2Array([Vector2(350 - half, top), Vector2(350 + half, top), Vector2(354 + half, top + 45), Vector2(346 - half, top + 45)]), Color("ffe2bc") if band % 2 == 0 else Color("cf5259"))
	draw_colored_polygon(PackedVector2Array([Vector2(326, 213), Vector2(348, 213), Vector2(344, 393), Vector2(310, 393)]), Color(0.07, 0.1, 0.3, 0.44))
	draw_rect(Rect2(345, 357, 14, 36), shadow)
	draw_rect(Rect2(347, 271, 8, 16), shadow)
	draw_rect(Rect2(314, 203, 72, 11), shadow)
	draw_rect(Rect2(328, 163, 44, 40), shadow)
	draw_rect(Rect2(333, 169, 34, 29), Color("fff3b5"))
	draw_colored_polygon(PackedVector2Array([Vector2(318, 164), Vector2(350, 137), Vector2(382, 164)]), shadow)
	draw_line(Vector2(350, 120), Vector2(350, 141), shadow, 4)

	var lamp := Vector2(350, 183)
	var direction := Vector2(1, 0).rotated(0.08 + 0.21 * sin(phase))
	draw_polygon(PackedVector2Array([lamp, lamp + direction.rotated(-0.095) * 1100, lamp + direction.rotated(0.095) * 1100]), PackedColorArray([Color("fff2b8bf"), Color("ffdf9600"), Color("ffdf9600")]))
	for radius in range(84, 6, -3):
		draw_circle(lamp, radius, Color(1, 0.77, 0.32, 0.04))
	draw_circle(lamp, 9, Color("fffde4"))

	if frame == 119 and not OS.get_cmdline_user_args().is_empty():
		var metadata := FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
		metadata.store_string(JSON.stringify({
			"case": "beacon",
			"frameCount": frame + 1,
			"stillFrame": 60,
			"renderer": RenderingServer.get_current_rendering_method(),
		}))
