@tool
extends EditorPlugin

func _enter_tree() -> void:
	if "--check-modules" in OS.get_cmdline_user_args():
		_check.call_deferred()


func _check() -> void:
	# Startup schedules the first filesystem scan after plugins enter the tree.
	await get_tree().create_timer(2.0).timeout
	while EditorInterface.get_resource_filesystem().is_scanning():
		await get_tree().process_frame
	var selection := OS.get_cmdline_user_args()
	var expected := ["SandboxSchemaRegistry"]
	var tabs := ["Assets"]
	if "narrative" in selection:
		expected.append_array(["MissionData", "SequenceData"])
		tabs.append("Narrative Flow")
	if "sim" in selection:
		expected.append("SimModule")
	tabs.append("Live State")
	if "streaming" in selection:
		expected.append("WorldPartitionManifest")
		tabs.append("HLOD Baker")
	tabs.append("Console")
	var base := EditorInterface.get_base_control()
	var docks := base.find_children("*", "SandboxEditorDock", true, false)
	if docks.size() != 1:
		push_error("Expected one sandbox dock")
		get_tree().quit(1)
		return
	var container: TabContainer = docks[0].find_children("*", "TabContainer", true, false)[0]
	var actual := []
	for i in container.get_tab_count():
		actual.append(container.get_tab_title(i))
	var menu: MenuButton = container.get_tab_control(0).find_children("*", "MenuButton", true, false)[0]
	var types := []
	for i in menu.get_popup().item_count:
		types.append(menu.get_popup().get_item_text(i))
	print("Sandbox tabs ", actual, " resources ", types)
	var valid := actual == tabs and types == expected
	valid = valid and not ClassDB.class_exists("TerminalDisplay3D") and not ClassDB.class_exists("TerminalParser")
	for constant in ["TYPE_WORLD_STATE", "TYPE_EVENT_BUS", "TYPE_ACTOR_COMMAND"]:
		valid = valid and not ClassDB.class_has_integer_constant("Animation", constant)
	valid = valid and not ClassDB.class_has_method("Viewport", "set_terminal_focus_viewport")
	for type in ["SandboxSchemaRegistry", "MissionData", "SequenceData", "SimModule", "WorldPartitionManifest"]:
		valid = valid and (ClassDB.class_exists(type) == expected.has(type))
	get_tree().quit(0 if valid else 1)
