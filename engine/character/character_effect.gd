extends AnimatedSprite2D
class_name CharacterEffect
signal finished

var effect_id:int
var effect_loops:int

func _ready() -> void:
	animation_finished.connect(_on_animation_finished)


# Un destello de desaparición queda en el mapa donde se inició.
func anchor_in_place() -> void:
	if top_level or effect_id <= 0 or effect_loops == Consts.InfiniteLoops:
		return
	var origin := global_transform
	top_level = true
	global_transform = origin

func play_effect(id:int, loops:int) -> void:
	stop()
	top_level = false
	position = Vector2.ZERO
	effect_id = id
	effect_loops = loops
	
	if effect_id > 0:
		visible = true
		sprite_frames = load("res://Resources/Fxs/fx_%d.tres" % id)
		play("default")
		
		var height = sprite_frames.get_frame_texture("default", 0).get_height()
		position.y = -height / 2.0 + sprite_frames.get_meta("offset_y")
	else:
		stop_effect()
		
		
func stop_effect() -> void:
	var was_active := effect_id > 0
	stop()
	
	top_level = false
	position = Vector2.ZERO
	effect_id = 0
	effect_loops = 0
	visible = false
	if was_active:
		finished.emit()
	

func _on_animation_finished() -> void:
	if effect_loops == Consts.InfiniteLoops:
		play("default")
	else:
		effect_loops = effect_loops - 1
		if effect_loops > 0:
			play("default")
		else:
			stop_effect()
		
