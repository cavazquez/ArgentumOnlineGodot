extends Node

func samples(operation: Callable, loops := 100) -> Dictionary:
	var values: Array[float] = []
	for repeat in range(31):
		var start := Time.get_ticks_usec()
		for index in range(loops): operation.call()
		values.append(float(Time.get_ticks_usec() - start) / loops)
	values.sort()
	return {"unit": "microseconds_per_operation", "p50": values[15], "p95": values[29], "p99": values[30], "samples": 31, "loops": loops}

func _ready() -> void:
	_run.call_deferred()

func _run() -> void:
	Engine.max_fps = 120
	var report := {"engine": Engine.get_version_info(), "os": OS.get_name(), "entities": [], "limitations": ["Only the entities section uses synthetic Character nodes without renderer children or textures. No section simulates a network", "Memory monitors are process observations, not additive object sizes", "Map cache estimated bytes are not measured RSS or VRAM", "Wall clock samples are not CI capacity gates"]}
	for count in [100, 1000, 5000]:
		var before := Performance.get_monitor(Performance.MEMORY_STATIC)
		var world := MapContainer.new()
		var by_id := {}
		var by_position := {}
		var setup_started := Time.get_ticks_usec()
		for index in range(count):
			var actor := Character.new()
			actor.instanceId = index + 1
			actor.gridPosition = Vector2i(index % 100 + 1, index / 100 + 1)
			world._TrackCharacter(actor)
			by_id[actor.instanceId] = actor
			by_position[actor.gridPosition] = actor
		assert(world.GetCharacter(count) == by_id[count])
		assert(world.GetCharacter(-1) == null)
		var last_position: Vector2i = by_id[count].gridPosition
		var setup_usec := Time.get_ticks_usec() - setup_started
		var last_actor: Character = by_id[count]
		report.entities.append({"count": count,
			"setup_usec_including_reference_dictionaries": setup_usec,
			"character_last_current": samples(func(): return world.GetCharacter(count)),
			"character_missing_current": samples(func(): return world.GetCharacter(-1)),
			"character_id_dictionary": samples(func(): return by_id.get(count)),
			"position_current": samples(func(): return world.GetCharacterAt(last_position.x, last_position.y)),
			"position_dictionary": samples(func(): return by_position.get(last_position)),
			"move_to_other_cell_and_back": samples(func():
				last_actor.gridPosition = Vector2i(100, 100)
				last_actor.gridPosition = last_position),
			"unregister_and_register_current": samples(func():
				world._UntrackCharacter(last_actor)
				world._TrackCharacter(last_actor)),
			"static_memory_delta_bytes_including_prototypes": Performance.get_monitor(Performance.MEMORY_STATIC) - before})
		for actor in world._characterCollection.duplicate(): actor.free()
		assert(world._characters_by_id.is_empty() and world._characters_by_position.is_empty())
		world.free()
	var data := MapData.new()
	report.map_packed_payload_bytes = data.layer1.size() * 4 + data.layer2.size() * 4 + data.flags.size()
	assert(report.map_packed_payload_bytes == 90000)
	if DisplayServer.get_name() != "headless":
		var container := SubViewportContainer.new()
		container.size = Vector2(544, 416)
		var viewport := SubViewport.new()
		viewport.size = Vector2i(544, 416)
		viewport.world_2d = World2D.new()
		viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		container.add_child(viewport)
		var world: MapContainer = load("res://engine/map_container.tscn").instantiate()
		viewport.add_child(world)
		var camera := Camera2D.new()
		camera.position = Vector2(1600, 1600)
		viewport.add_child(camera)
		add_child(container)
		var changes := []
		for cycle in range(4):
			for map_id in [1, 2, 34, 1]:
				var begin := Time.get_ticks_usec()
				assert(world.LoadMap(map_id))
				var load_usec := Time.get_ticks_usec() - begin
				await get_tree().process_frame
				await RenderingServer.frame_post_draw
				var cache := world._cache.snapshot()
				assert(cache.views <= cache.limit_views and cache.estimated_bytes <= cache.limit_bytes)
				changes.append({"map": map_id, "cycle":cycle, "load_call_usec":load_usec, "through_next_draw_usec": Time.get_ticks_usec() - begin, "cache":cache, "static_memory":Performance.get_monitor(Performance.MEMORY_STATIC), "video_memory":Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED)})
		report.graphical_map_changes = changes
		container.size = Vector2(1024, 768)
		viewport.size = Vector2i(1024, 768)
		report.graphics = {"adapter": RenderingServer.get_video_adapter_name(),
			"renderer": RenderingServer.get_current_rendering_method(), "viewport": [1024, 768]}
		report.rendered_characters = []
		for count in [100, 250, 500]:
			report.rendered_characters.append(await _render_population(world, viewport, count))
		container.queue_free()
		await get_tree().process_frame
	var output := OS.get_environment("PYAO_STRUCTURE_OUTPUT")
	if not output.is_empty():
		var file := FileAccess.open(output, FileAccess.WRITE)
		file.store_string(JSON.stringify(report, "  ") + "\n")
	print("STRUCTURE_BENCHMARK: ", JSON.stringify(report))
	get_tree().quit(0)

# Escena completa, seis capas y nombres de más de una casilla para incluir
# el coste de distribuir las etiquetas sobre el mapa. Sin red ni audio.
func _render_population(world: MapContainer, viewport: SubViewport, count: int) -> Dictionary:
	var actors: Array[Character] = []
	var before := Performance.get_monitor(Performance.MEMORY_STATIC)
	for i in count:
		var actor: Character = GameWorld.CharacterScene.instantiate()
		actor.instanceId = i + 1
		actor.gridPosition = Vector2i(38 + i % 25, 41 + i / 25)
		actor.position = Vector2(actor.gridPosition * Consts.TileSize)
		world.AddCharacter(actor)
		actor.SetCharacterName("Prueba%03d" % i)
		actor.renderer.body = 1
		actor.renderer.head = 1
		actor.renderer.helmet = 1
		actor.renderer.shield = 1
		actor.renderer.weapon = 1
		actor.renderer.boots = 1
		actors.append(actor)
	var report := {"count": count}
	for moving in [false, true]:
		var times: Array[int] = []
		for frame in 39:
			var start := Time.get_ticks_usec()
			if moving:
				for actor in actors:
					if actor.isMoving: continue
					var east := actor.renderer.heading != Enums.Heading.East
					actor.renderer.heading = Enums.Heading.East if east else Enums.Heading.West
					actor.gridPosition += Vector2i.RIGHT if east else Vector2i.LEFT
					actor.MoveTo(actor.renderer.heading)
			await get_tree().process_frame
			await RenderingServer.frame_post_draw
			if frame >= 8: times.append(Time.get_ticks_usec() - start)
		for actor in actors:
			assert(actor.renderer._bodyAnimatedSprite.is_visible_in_tree())
			assert(actor._nameLabel.is_visible_in_tree() and actor.name_extent.x > 0)
			assert(viewport.get_visible_rect().has_point(actor.get_global_transform_with_canvas().origin))
		times.sort()
		report["moving" if moving else "idle"] = {
			"samples": times.size(), "p50_usec": times[15], "p95_usec": times[29],
			"static_memory": Performance.get_monitor(Performance.MEMORY_STATIC),
			"video_memory": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED),
			"draw_calls": viewport.get_render_info(Viewport.RENDER_INFO_TYPE_CANVAS, Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME)}
	report.layout_labels = samples(world._layout_names, 1)
	for actor in actors: world.DeleteCharacter(actor.instanceId)
	actors.clear()
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	assert(world._characters_by_id.is_empty() and world._characters_by_position.is_empty())
	report.static_delta_after_free = Performance.get_monitor(Performance.MEMORY_STATIC) - before
	return report
