extends Control

## Radians of rotation per pixel dragged in the preview.
const ROTATION_SENSITIVITY: float = 0.01

@export var cube: MeshInstance3D
@export var sphere: MeshInstance3D

var dragging: bool = false

@onready var initial_cube_basis: Basis = cube.basis
@onready var initial_sphere_basis: Basis = sphere.basis


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		dragging = event.pressed
		accept_event()
	elif event is InputEventMouseMotion and dragging:
		# Also stop if the button was released while the window was unfocused.
		if not event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			dragging = false
			return

		# The camera faces along -Z, so its screen axes match the meshes' parent axes.
		var yaw := Basis(Vector3.UP, event.relative.x * ROTATION_SENSITIVITY)
		var pitch := Basis(Vector3.RIGHT, event.relative.y * ROTATION_SENSITIVITY)
		var rotation_delta := pitch * yaw
		# Rotate both meshes so switching shapes keeps the same drag adjustments.
		cube.basis = (rotation_delta * cube.basis).orthonormalized()
		sphere.basis = (rotation_delta * sphere.basis).orthonormalized()
		accept_event()


func reset_view() -> void:
	dragging = false
	cube.basis = initial_cube_basis
	sphere.basis = initial_sphere_basis
