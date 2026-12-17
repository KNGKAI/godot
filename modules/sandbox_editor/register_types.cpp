#include "modules/modules_enabled.gen.h"
#include "register_types.h"

#include "sandbox_editor_debugger.h"
#include "sandbox_editor_dock.h"
#include "sandbox_editor_plugin.h"
#include "sandbox_export_plugin.h"
#ifdef MODULE_SANDBOX_STREAMING_ENABLED
#include "sandbox_hlod_baker.h"
#endif
#include "sandbox_inspector_plugin.h"
#ifdef MODULE_SANDBOX_NARRATIVE_ENABLED
#include "sandbox_narrative_graph_editor.h"
#endif

void initialize_sandbox_editor_module(ModuleInitializationLevel p_level) {
	if (p_level == MODULE_INITIALIZATION_LEVEL_EDITOR) {
		GDREGISTER_INTERNAL_CLASS(SandboxEditorDock);
#ifdef MODULE_SANDBOX_NARRATIVE_ENABLED
		GDREGISTER_INTERNAL_CLASS(SandboxNarrativeGraphEditor);
#endif
#ifdef MODULE_SANDBOX_STREAMING_ENABLED
		GDREGISTER_INTERNAL_CLASS(SandboxHLODBaker);
#endif
		GDREGISTER_INTERNAL_CLASS(SandboxIdPickerProperty);
		GDREGISTER_INTERNAL_CLASS(SandboxInspectorPlugin);
		GDREGISTER_INTERNAL_CLASS(SandboxExportPlugin);
		GDREGISTER_INTERNAL_CLASS(SandboxEditorDebuggerPlugin);
		GDREGISTER_INTERNAL_CLASS(SandboxEditorPlugin);
		EditorPlugins::add_by_type<SandboxEditorPlugin>();
	}
}

void uninitialize_sandbox_editor_module(ModuleInitializationLevel p_level) {
}
