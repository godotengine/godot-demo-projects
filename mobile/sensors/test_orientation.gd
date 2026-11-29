extends SceneTree

## Headless regression checks for the sensor orientation helpers in main.gd.
##
## Run from the repository root with:
##   godot --headless --path mobile/sensors --script test_orientation.gd

const Main := preload("res://main.gd")

func _init() -> void:
	var failures := 0
	var main := Main.new()

	# Gravity points down. The magnetometer points north with a downward tilt
	# (northern hemisphere); in this demo's coordinate convention its raw
	# horizontal component points south.
	var grav := Vector3(0.0, -1.0, 0.0)
	var mag := Vector3(0.0, -0.5, 1.0).normalized()
	var north := main.calc_north(grav, mag)

	if absf(north.length() - 1.0) >= 0.0001:
		push_error("calc_north() must return a unit vector")
		failures += 1
	if absf(north.dot(grav)) >= 0.0001:
		push_error("calc_north() must be horizontal")
		failures += 1
	if north.distance_to(Vector3(0.0, 0.0, -1.0)) >= 0.0001:
		push_error("north arrow must point north, not south")
		failures += 1

	# The cube's orientation must agree with the north arrow.
	var basis := main.orientate_by_mag_and_grav(mag, grav).orthonormalized()
	if basis.z.distance_to(north) >= 0.0001:
		push_error("cube orientation must match the north arrow")
		failures += 1

	# The double cross product must not depend on the sign of the gravity vector.
	var north_upside_down := main.calc_north(-grav, mag)
	if north_upside_down.distance_to(north) >= 0.0001:
		push_error("north must not depend on gravity's sign")
		failures += 1

	if failures == 0:
		print("Sensors demo orientation tests passed.")
	else:
		push_error("%d sensor orientation check(s) failed" % failures)
	main.free()
	quit(1 if failures > 0 else 0)
