extends Node
class_name MapViewCache

const MAX_VIEWS := 3
const MAX_BYTES := 67108864
var _views := {}
var _order: Array[int] = []
var _queue: Array[int] = []
var _generation := 0
var _bytes := 0
var _costs := {}
var _hits := 0
var _misses := 0
var _preloads := 0
var _wanted: Array[int] = []

# Sólo IDs y coordenadas. Las vistas y su ciclo de vida siguen siendo propios
# de cada contenedor, incluso si se abre otra sesión en el mismo proceso.
static var _neighbours: Dictionary[int, Array] = {}
static var _exits: Dictionary[int, Dictionary] = {}

static func _static_init() -> void:
	var topology: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://protocol/world-topology.json"))
	for edge in topology.edges:
		if edge.kind == "teleport": continue
		var origin := int(edge.from)
		var target := int(edge.to)
		if not _neighbours.has(origin):
			var ids: Array[int] = []
			_neighbours[origin] = ids
		if not _neighbours[origin].has(target):
			_neighbours[origin].append(target)
	# Guardar sólo las salidas donde habrá que elegir qué vecino precargar.
	for edge in topology.edges:
		if edge.kind == "teleport": continue
		var origin := int(edge.from)
		if _neighbours[origin].size() <= MAX_VIEWS: continue
		if not _exits.has(origin): _exits[origin] = {}
		var target := int(edge.to)
		var cells: PackedVector2Array = _exits[origin].get(target, PackedVector2Array())
		for cell in edge.exits:
			cells.append(Vector2(cell[0], cell[1]))
		_exits[origin][target] = cells

static func are_neighbours(origin: int, target: int) -> bool:
	return _neighbours.has(origin) and _neighbours[origin].has(target)

func neighbours(map_id: int) -> Array[int]:
	var result: Array[int] = []
	if _neighbours.has(map_id): result.assign(_neighbours[map_id])
	return result

func prioritize(map_id: int, player: Vector2i) -> void:
	if not _exits.has(map_id) or not Rect2i(1, 1, 100, 100).has_point(player): return
	var wanted := neighbours(map_id)
	var distance := {}
	var position := Vector2(player)
	# Usar las salidas reales, también las de mapas plegados y bordes cortados.
	# En empates conservamos el orden de la topología.
	for id in wanted:
		var exits: PackedVector2Array = _exits[map_id][id]
		var nearest := INF
		for cell in exits:
			nearest = minf(nearest, cell.distance_squared_to(position))
		distance[id] = nearest
	var order := wanted.duplicate()
	wanted.sort_custom(func(a, b):
		return distance[a] < distance[b] if distance[a] != distance[b] else order.find(a) < order.find(b))
	wanted.resize(MAX_VIEWS)
	if wanted != _wanted: _schedule(wanted)

func schedule(map_id: int) -> void:
	_schedule(neighbours(map_id))

func _schedule(wanted: Array[int]) -> void:
	if wanted.size() > MAX_VIEWS: wanted.resize(MAX_VIEWS)
	_generation += 1
	_queue.clear()
	_wanted = wanted
	for id in _views.keys():
		if not wanted.has(id): _evict(id)
	for id in wanted:
		if not _views.has(id): _queue.append(id)

func take(map_id: int) -> Node2D:
	if not _views.has(map_id):
		_misses += 1
		return null
	_hits += 1
	var view: Node2D = _views[map_id]
	_views.erase(map_id)
	_order.erase(map_id)
	_bytes -= int(_costs.get(map_id, 0))
	_costs.erase(map_id)
	remove_child(view)
	view.visible = true
	view.position = Vector2.ZERO
	view.modulate = Color.WHITE
	view.z_index = 0
	return view

func keep(map_id: int, view: Node2D) -> void:
	if view == null: return
	if view.get_parent(): view.get_parent().remove_child(view)
	if _views.has(map_id): _evict(map_id)
	var cost := _estimate(view)
	while not _order.is_empty() and (_views.size() >= MAX_VIEWS or _bytes + cost > MAX_BYTES):
		_evict(_order.front())
	if cost > MAX_BYTES:
		# Nunca entró al árbol. No delegar su propiedad a la cola de otro frame.
		view.free()
		return
	add_child(view)
	view.hide()
	_views[map_id] = view
	_costs[map_id] = cost
	_order.append(map_id)
	_bytes += cost

func _estimate(view: Node) -> int:
	# Presupuesto conservador de nodos y datos; las texturas del Tileset se comparten.
	var total := 4096
	if view is TileMapLayer: total += view.get_used_cells().size() * 128
	for child in view.get_children(): total += _estimate(child)
	return total

func _evict(id: int) -> void:
	if not _views.has(id): return
	var view: Node = _views[id]
	_views.erase(id)
	_order.erase(id)
	_bytes -= int(_costs.get(id, 0))
	_costs.erase(id)
	remove_child(view)
	# Las vistas inactivas no ejecutan callbacks ni contienen actores. Al
	# expulsarlas, el caché termina su propiedad en este mismo frame.
	view.free()

func _process(_delta: float) -> void:
	if _queue.is_empty() or _views.size() >= MAX_VIEWS or _bytes >= MAX_BYTES: return
	var id: int = _queue.pop_front()
	var path := "res://Maps/Map%d.tscn" % id
	if not ResourceLoader.exists(path): return
	var generation := _generation
	# Los mapas comparten Tilesets/texturas con la vista activa. Cargar esos
	# recursos desde otro hilo mientras el login los usa o libera produce RIDs
	# todavía no inicializados. La precarga sigue diferida y acotada por frame.
	var scene := ResourceLoader.load(path, "PackedScene") as PackedScene
	if scene == null or generation != _generation or not is_inside_tree(): return
	keep(id, scene.instantiate())
	if _views.has(id): _preloads += 1

func snapshot() -> Dictionary:
	return {"views": _views.size(), "estimated_bytes": _bytes, "limit_views": MAX_VIEWS,
		"limit_bytes": MAX_BYTES, "hits": _hits, "misses": _misses, "preloads": _preloads}

func _exit_tree() -> void:
	_generation += 1
	_queue.clear()
	# Los hijos siguen siendo propiedad de este Node hasta su destrucción.
	# No separar mapas durante el cierre ni conservar referencias a sus nodos.
	_views.clear()
	_order.clear()
	_costs.clear()
	_bytes = 0
