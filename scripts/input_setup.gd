extends Node
## Registers all input actions in code, so key bindings live in one place.

const STICK_DEADZONE := 0.15


func _init() -> void:
	_action("throttle", [KEY_W, KEY_UP], [], JOY_AXIS_TRIGGER_RIGHT, 1.0)
	_action("brake", [KEY_S, KEY_DOWN], [], JOY_AXIS_TRIGGER_LEFT, 1.0)
	_action("steer_left", [KEY_A, KEY_LEFT], [], JOY_AXIS_LEFT_X, -1.0)
	_action("steer_right", [KEY_D, KEY_RIGHT], [], JOY_AXIS_LEFT_X, 1.0)
	_action("handbrake", [KEY_SPACE], [JOY_BUTTON_A])
	_action("reset_car", [KEY_R], [JOY_BUTTON_Y])
	_action("pause", [KEY_ESCAPE], [JOY_BUTTON_START])
	_action("look_back", [KEY_C], [JOY_BUTTON_RIGHT_STICK])
	_action("map", [KEY_M], [JOY_BUTTON_BACK])
	_action("mark_road", [KEY_F], [JOY_BUTTON_X])


func _action(action: StringName, keys: Array, buttons: Array, axis := -1, axis_value := 0.0) -> void:
	if InputMap.has_action(action):
		return
	InputMap.add_action(action, STICK_DEADZONE)
	for key in keys:
		var event := InputEventKey.new()
		event.physical_keycode = key
		InputMap.action_add_event(action, event)
	for button in buttons:
		var event := InputEventJoypadButton.new()
		event.device = -1
		event.button_index = button
		InputMap.action_add_event(action, event)
	if axis >= 0:
		var event := InputEventJoypadMotion.new()
		event.device = -1
		event.axis = axis
		event.axis_value = axis_value
		InputMap.action_add_event(action, event)
