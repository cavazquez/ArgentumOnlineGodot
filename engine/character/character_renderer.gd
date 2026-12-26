extends Node2D
class_name CharacterRenderer

const DefaultSpriteFramePath = "uid://750ochum2vjs"

@export var _verticalAlign:bool

@export var _bodyAnimatedSprite:AnimatedSprite2D
@export var _headAnimatedSprite:AnimatedSprite2D
@export var _helmetAnimatedSprite:AnimatedSprite2D
@export var _weaponAnimatedSprite:AnimatedSprite2D
@export var _shieldAnimatedSprite:AnimatedSprite2D

@onready var _bootsAnimatedSprite: AnimatedSprite2D = $Boots
var _boots := 0
var boots: int:
	get: return _boots
	set(value):
		if _boots == value: return
		_boots = value
		animation_dirty = true
		if not is_node_ready(): return
		_update_boots()

func _ready() -> void:
	_bodyAnimatedSprite.frame_changed.connect(_sync_boots)
	_update_boots()

func _update_boots() -> void:
	_bootsAnimatedSprite.visible = _boots > 0 and _boots < BootFrames.STYLES.size() and _body != 84 and _body != 500
	if not _bootsAnimatedSprite.visible: return
	_bootsAnimatedSprite.sprite_frames = BootFrames.frames(_boots)
	_bootsAnimatedSprite.modulate = BootFrames.COLORS[_boots]
	_sync_boots()

func _sync_boots() -> void:
	if not is_node_ready() or not _bootsAnimatedSprite.visible: return
	var key: String = _bodyAnimatedSprite.animation
	if not _bootsAnimatedSprite.sprite_frames.has_animation(key) or not _bodyAnimatedSprite.sprite_frames.has_animation(key): return
	var texture := _bodyAnimatedSprite.sprite_frames.get_frame_texture(key, 0)
	if texture == null: return
	var ratio := 0.65 if texture.get_height() < 30 else 0.8
	_bootsAnimatedSprite.scale = Vector2(ratio, ratio)
	_bootsAnimatedSprite.position = Vector2(0, texture.get_height() / 2.0 - 27 * ratio)
	_bootsAnimatedSprite.animation = key
	_bootsAnimatedSprite.frame = _bodyAnimatedSprite.frame % _bootsAnimatedSprite.sprite_frames.get_frame_count(key)

var _head_base := Vector2.ZERO
var _helmet_base := Vector2.ZERO
var _alignment_ready := false

func _ensure_alignment() -> void:
	if _alignment_ready: return
	_head_base = _headAnimatedSprite.position
	_helmet_base = _helmetAnimatedSprite.position
	_alignment_ready = true

func _align_head() -> void:
	_ensure_alignment()
	var offset := Vector2.ZERO
	if _body > 0 and _body < GameAssets.BodyAnimationList.size():
		var data = GameAssets.BodyAnimationList[_body]
		offset = Vector2(data.offsetX, data.offsetY)
	# Some atlases leave padding above the collar; move head and helmet together.
	var head_offset: Vector2 = _bodyAnimatedSprite.sprite_frames.get_meta("head_offset", Vector2.ZERO)
	offset += head_offset
	_headAnimatedSprite.position = _head_base + offset
	var helmet_offset: Vector2 = _helmetAnimatedSprite.sprite_frames.get_meta("avatar_offset", Vector2.ZERO)
	_helmetAnimatedSprite.position = _helmet_base + offset + helmet_offset

var _body:int
var _head:int
var _helmet:int
var _weapon:int
var _shield:int

var animation_dirty := true
var walking := false
var heading:int = Enums.Heading.South:
	set(value):
		if heading == value: return
		heading = value
		animation_dirty = true

var body:int:
	get:
		return _body
	set(value):
		if _body == value: return
		animation_dirty = true
		_set_body(value)

var head: int:
	get:
		return _head
	set(value):
		if _head == value: return
		animation_dirty = true
		_set_head(value)

var helmet: int:
	get:
		return _helmet
	set(value):
		if _helmet == value: return
		animation_dirty = true
		_set_helmet(value)

var weapon: int:
	get:
		return _weapon
	set(value):
		if _weapon == value: return
		animation_dirty = true
		_set_weapon(value)

var shield: int:
	get:
		return _shield
	set(value):
		if _shield == value: return
		animation_dirty = true
		_set_shield(value)

func Play() -> void:
	_set_animation(true)

func Stop() -> void:
	_set_animation(false)

func _set_animation(moving: bool) -> void:
	if not animation_dirty and walking == moving: return
	walking = moving
	animation_dirty = false
	var key: String = Enums.Heading.keys()[heading].to_lower()
	var idle := "idle_" + key
	var motion := "walk_" + key if moving else idle
	_bodyAnimatedSprite.play(motion)
	_shieldAnimatedSprite.play(motion)
	_weaponAnimatedSprite.play(motion)
	_headAnimatedSprite.play(idle)
	_helmetAnimatedSprite.play(idle)
	_sync_boots()

func _set_weapon(id:int) -> void:
	_weapon = id 
	_weaponAnimatedSprite.sprite_frames = _LoadSpriteFrames("res://Resources/Character/Weapons/weapon_%d.tres" % id)

func _set_shield(id:int) -> void:
	_shield = id
	_shieldAnimatedSprite.sprite_frames = _LoadSpriteFrames("res://Resources/Character/Shields/shield_%d.tres" % id)

func _set_helmet(id:int) -> void:
	_helmet = id
	_helmetAnimatedSprite.sprite_frames = _LoadSpriteFrames("res://Resources/Character/Helmets/helmet_%d.tres" % id)
	_align_head()

func _set_head(id:int) -> void:
	_head = id
	_align_head()
	_headAnimatedSprite.sprite_frames = _LoadSpriteFrames("res://Resources/Character/Heads/head_%d.tres" % id)

func _set_body(id:int) -> void:
	_body = id
	_bodyAnimatedSprite.sprite_frames = _LoadSpriteFrames("res://Resources/Character/Bodies/body_%d.tres" % id)
	if is_node_ready(): _update_boots()
	_align_head()
	
	if _verticalAlign:
		if _bodyAnimatedSprite.sprite_frames.get_frame_count("idle_south"):
			var offset_y = _bodyAnimatedSprite \
				.sprite_frames \
				.get_frame_texture("idle_south", 0) \
				.get_height() / 2.0
			position = Vector2(position.x, -offset_y)

func _LoadSpriteFrames(path:String) -> SpriteFrames:
	if ResourceLoader.exists(path):
		return ResourceLoader.load(path)
	else:
		return ResourceLoader.load(DefaultSpriteFramePath)
