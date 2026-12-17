# Modular editor check

Build the editor with the indicated SCons options and run the probe with the matching arguments. The probe compares the registered classes, resource menu and panel titles with the requested build. Keep the editor language set to English for this test.

| Configuration | Additional SCons options | Arguments after `--check-modules` |
| --- | --- | --- |
| Core and editor | `module_sandbox_bubble_enabled=no module_sandbox_streaming_enabled=no module_sandbox_sim_enabled=no module_sandbox_narrative_enabled=no` | None |
| Narrative | `module_sandbox_bubble_enabled=no module_sandbox_streaming_enabled=no module_sandbox_sim_enabled=no` | `narrative` |
| Full | Defaults | `narrative sim streaming` |

Example for the full build

```powershell
.\bin\godot.windows.editor.x86_64.console.exe --headless --editor --language en --path tests/sandbox_harnesses/modules --quit-after 600 -- --check-modules narrative sim streaming
```

Require both a zero exit code and the `Sandbox tabs` observation. A timeout without the observation is inconclusive.
