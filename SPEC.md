# Technical Specification: Modular 3D Sandbox Engine Framework

[Phases 1–8](#phase-contracts-for-the-consolidated-baseline) | [Gates 1–8](#acceptance-gates-18) | [Phases 9–19](#7-planned-requirements-and-gates-9-19) | [Implementation scope](SCOPE.md) | [Status](STATUS.md)

| Attribute | Value |
| :--- | :--- |
| **Document Status** | Draft v1.2 baseline with a proposed Phase 9-19 addendum |
| **Implementation baseline** | Godot **4.8.0-beta** per [version.py](version.py). The original specification targeted 4.7.2. |
| **Rendering Targets** | Forward+ / Mobile (Direct3D 12 default on Windows, Vulkan, Metal) |
| **Physics Baseline** | Jolt Physics (3D Rigid-Body) decoupled from custom deterministic World Simulation |
| **Primary Scope** | Reusable engine-level infrastructure scaling from linear cinematic levels to systemic open worlds and dense urban sandboxes, featuring live simulations, dynamic events, visual mission/sequence authoring, schema-validated inspector tooling, spatial streaming, actor hydration, and editor debugging |

## 1. Purpose & Scope Boundaries

This specification defines a reusable, domain-agnostic 3D sandbox framework for Godot 4. The framework provides high-performance simulation scheduling, decoupled state and event routing, authored narrative/cutscene execution, visual node-graph mission authoring, schema-driven editor pickers, opt-in open-world spatial streaming, SoA-to-Node actor hydration, and editor inspection and project-defined controls.

To ensure the framework remains reusable across radically different genres—from bounded linear shooters to systemic open worlds, dense urban sandboxes, colony builders, and industrial simulators—strict ownership boundaries apply:

### Ownership Matrix

| Domain | Framework Ownership (`main/`, `scene/`, `modules/sandbox_*/`) | Host Project Ownership (`res://game/`) |
| :--- | :--- | :--- |
| **State & Routing** | `WorldState`, `EventBus`, `CommandBus`, binary/JSON save serialization | Domain key namespaces, event payload schemas |
| **Simulation** | `SimulationServer` (RIDs, `WorkerThreadPool` scheduling, clocks, snapshots) | Concrete `SimModule` logic (e.g., Economy, Weather, Power Grid, Fire, Traffic Math) |
| **World Streaming & Precision** | `StreamingServer`, `WorldPartitionGrid`, per-LOD VRAM unloading, HLOD swapper, `OriginShifter` / LWC bridge | Terrain & city art, cell budgets, HLOD bake profiles, biome/district definitions |
| **Entity Hydration & Crowds** | `HydrationBubble`, `ActorNodePool`, `MultiMesh` proxy feeder, SoA-to-Node lifecycle bridge | Vehicle/NPC prefabs, pool sizes, traffic splines, crowd AI, damage & ragdoll logic |
| **Characters & World** | `SandboxActor` adapter node, `ActorRegistry` | Character controllers (FPS, 3rd-person, RTS, Vehicle), combat AI, 3D assets, Jolt rigid bodies |
| **Narrative & Cutscenes** | `MissionRunner`, `SequenceDirector`, base conditions and actions | Project sequences, animation adapters and dialogue integration |
| **Editor** | Resource browser, graph, Inspector pickers, debugger and conditional HLOD baker | Project widgets, in-world interfaces, input routing and schema entries |

**Explicit Non-Goals:** The framework will never bundle a default character controller, inventory system, combat/ballistics system, vehicle physics model, dialogue tree editor, or genre-specific simulation rules.

## 2. Engine Baseline & Build Architecture

The current checkout uses Godot 4.8.0-beta APIs. The [serializer](modules/sandbox_core/sandbox_serializer.cpp) still writes the legacy label `4.7.2-sandbox` shown in section 4. Phase 9 will address save compatibility. C++ customizations are partitioned across four tiers to minimize merge conflicts during upstream engine upgrades.

### 2.1 Four-Tier Architecture

1. **Tier 1 — Engine integration** uses the main loop for clock updates and export error propagation for strict validation. Viewport and animation APIs remain upstream.
2. **Tier 2 — Static C++ Engine Modules (`modules/sandbox_*/`):** Self-contained C++ modules compiled via `SCsub` and `register_types.{h,cpp}`. Chosen over GDExtension for core subsystems because they require unexposed C++ headers (`RID_Owner`, internal containers, direct `RenderingServer` batching) and avoid GDExtension's `ClassDB` ceiling, ABI coupling, and singleton lifecycle limitations. `sandbox_streaming` and `sandbox_bubble` are strictly **opt-in** at runtime so bounded linear games incur zero open-world overhead.
3. **Tier 3 — Authoring** uses `sandbox_editor` with `sandbox_core`. Compile the narrative graph, simulation schema discovery and streaming tools only when their respective modules are enabled.
4. **Tier 4 — Host project layer** uses project scripts, resources and optional extensions for controllers, gameplay rules, presentation and custom actions.

### 2.2 Repository Layout

```text
godot-sandbox-fork/
├── main/
│   └── main.cpp                      # Tier 1: SandboxClock multi-clock iteration hook
└── modules/
    ├── sandbox_core/                 # Tier 2: WorldState, EventBus, CommandBus, Serialization, SchemaRegistry
    ├── sandbox_sim/                  # Tier 2: SimulationServer (RID + WorkerThreadPool), SimModule
    ├── sandbox_streaming/            # Tier 2 (Opt-In): WorldPartitionGrid, Per-LOD Async Loader, HLOD, OriginShifter
    ├── sandbox_bubble/               # Tier 2 (Opt-In): HydrationBubble, ActorNodePool, MultiMesh Proxy Bridge
    ├── sandbox_narrative/            # Tier 2: MissionRunner, SequenceDirector, SandboxActor
    └── sandbox_editor/               # Tier 3: EditorDock, GraphEdit Narrative Editor, Inspector ID Pickers,
                                      #         EditorDebuggerPlugin and optional HLOD baker
```

### 2.3 SCons Build Targets & Compilation Guards

All developer instrumentation, live network bridges, and debug-tier commands must obey Godot's canonical SCons build definitions:

| SCons Target | Preprocessor Defines | Framework Behavior |
| :--- | :--- | :--- |
| `target=editor` | `TOOLS_ENABLED`, `DEBUG_ENABLED` | Full `EditorDock` suite, `GraphEdit` narrative editor, `EditorInspectorPlugin` pickers, HLOD cell baker, `EditorDebuggerPlugin`, `DEV` command permissions, local debug `CommandBus` listener. |
| `target=template_debug` | `DEBUG_ENABLED` | Runtime `EngineDebugger` bridge (including live narrative graph trace), streaming/hydration telemetry overlays, `DEV` command permissions, opt-in hardened local `CommandBus` listener. |
| `target=template_release` | None | **Production hardened.** All remote debug listeners, `DEV` permission tiers, editor-only graph layout metadata, and editor hooks are stripped/compiled out via `#ifdef DEBUG_ENABLED` and `EditorExportPlugin`. |

**Coordinate Precision Build Option:** Default builds use standard `precision=single` paired with `OriginShifter` (Section 3.8.5) for optimal SIMD/GPU throughput. Projects opting for native Large World Coordinates may compile with `precision=double` (`REAL_T_IS_DOUBLE`), which automatically places `OriginShifter` into pass-through mode.

## 3. Core Subsystem Specifications

### 3.1 Multi-Clock Main Loop & Physics Determinism Boundary

Stock Godot's `Engine.time_scale` modifies `delta` globally without changing the real-time physics tick rate (causing collision precision loss when $\text{time\_scale} > 1.0$) and leaves audio unaffected. Furthermore, Godot's default **Jolt Physics** integration does **not** guarantee bit-exact or cross-platform determinism.

#### Specification

* **Tier 1 Patch (`main/main.cpp`):** Introduce three decoupled clocks managed by a C++ `SandboxClock` singleton:
  1. **Simulation Clock (`sim_clock`):** Drives `SimulationServer` at configurable fixed steps. Supports pause, single-step (`step(n)`), and high-speed fast-forward (up to $100\times$ simulated time) without altering 3D rigid-body physics or camera responsiveness.
  2. **Physics & World Clock:** Standard Godot `MainTimerSync` driving Jolt 3D physics and `_physics_process()`. Projects requiring smooth high-refresh rendering must enable **Physics Interpolation** and set `Engine.physics_jitter_fix = 0` when synchronizing with networked or deterministic systems.
  3. **Narrative & UI Clock:** Runs at unscaled real time (or independent cutscene scale) so diegetic project controls, HUDs, and cinematics remain responsive at locked display refresh rates even when `sim_clock` is paused or fast-forwarding.
* **Determinism Boundary:** Deterministic state lives exclusively inside `SimulationServer` (pure math/data simulations). Jolt 3D physics is treated strictly as a visual/interactive physical representation layer, never as the authoritative source of deterministic simulation truth.

### 3.2 `SimulationServer`, `WorldState`, & Concurrency (`modules/sandbox_core`, `sandbox_sim`)

Because Godot's active `SceneTree` is strictly single-threaded—and concurrent off-tree scene instantiation across multiple threads is unsafe due to shared global `Resource` loading—all high-frequency simulation logic runs outside the `SceneTree` using Godot's native **Server Pattern**.

#### `SimulationServer` Architecture

* **Handle Management:** Allocates simulation entities and modules via opaque `RID` handles managed by Godot's internal `RID_Owner` configured with `THREAD_SAFE` locking.
* **Memory Layout:** Simulation data is stored in contiguous C++ Structure-of-Arrays (SoA) blocks inside `WorldState` rather than boxed `Variant` dictionaries. Typed GDScript/C# getters and setters expose read/write access across `ClassDB`.
* **Execution Model:** `SimulationServer::step(double sim_delta)` dispatches independent `SimModule` workloads across Godot's `WorkerThreadPool` (`add_task()` / `add_group_task()`).

#### Mandatory Concurrency Invariants

Every C++ module and host-project `SimModule` executing on `WorkerThreadPool` must enforce four non-negotiable rules:

1. **Strict Task Completion:** Every task ID returned by `add_task()` or `add_group_task()` must be awaited via `wait_for_task_completion()` or `wait_for_group_task_completion()` before the simulation step concludes to prevent internal allocation leaks.
2. **Zero Nested Waits:** Worker tasks must never call `wait_for_*` on other worker tasks (prevents pool deadlock and `@GlobalScope.ERR_BUSY` aborts).
3. **Immutable Container Sizing:** No shared array or SoA buffer may be resized, appended, or shrunk during parallel worker execution; structural mutations are batched into a single-threaded commit phase at the end of the sim tick.
4. **Deferred SceneTree Crossing:** Worker threads must never mutate active `SceneTree` nodes directly. State deltas and threshold events are queued in a mutex-guarded ring buffer and flushed on the main thread via `EventBus` signals or `call_deferred()` / `call_thread_safe()`.

#### Host Project `SimModule` Interface

Host projects extend an abstract `SimModule` resource (in GDScript, C#, or C++) to plug custom simulations into the runner:

```gdscript
# Exposed contract for host-project simulations
@abstract
class_name SimModule
extends Resource

@export var module_id: StringName
@export var tick_rate_hz: float = 2.0
@export var priority: int = 0
@export var thread_safe_tick: bool = false # Opt-in for WorkerThreadPool execution

func on_init(state: WorldState, events: EventBus) -> void: pass
func on_tick(delta_sim: float, state: WorldState, events: EventBus) -> void: pass
func on_snapshot_write() -> PackedByteArray: return PackedByteArray()
func on_snapshot_read(data: PackedByteArray) -> void: pass
```

### 3.3 `EventBus` & `CommandBus` (`modules/sandbox_core`)

#### `EventBus` (C++ Singleton)

* Typed, decoupled publish-subscribe router bridging `SimulationServer`, `StreamingServer`, `HydrationBubble`, `MissionRunner`, 3D world props, and project interfaces.
* Supports main-thread deferred dispatch (`dispatch_deferred(event_id, payload)`) for events originating from background simulation or streaming threads, plus structured ring-buffer logging for Editor inspection.

#### `CommandBus` (C++ Singleton)

* Single mutation entry point shared identically by project scripts, the Godot Editor dock, automated test harnesses, and debug remote consoles.
* **Command Schema:** Every registered command defines:
  * `name: StringName` (namespaced, e.g., `sim.pause`, `state.set`, `event.fire`, `mission.start`, `stream.stats`, `bubble.pin`)
  * `min_permission: PermissionLevel` (`GUEST`, `USER`, `ADMIN`, `DEV`)
  * `arg_signature: Array[Variant.Type]` (strictly validated prior to execution)
  * `handler: Callable`
  * `help_text: String` (powers command autocomplete and `help` output)
* **Audit Logging:** Every execution returns a structured `CommandResult` (`ok: bool`, `output: String`, `error_code: Error`) and logs `(timestamp, caller_id, permission_level, command_string)`.

### 3.4 Domain-Agnostic Actor Contract (`SandboxActor` & `ActorRegistry`)

To keep cutscenes, missions, hydration pools, and project interfaces completely decoupled from host-project character controllers, any controllable entity (FPS player, 3rd-person rig, vehicle, RTS camera, NPC) attaches a `SandboxActor` child node.

```gdscript
# C++ Node exposed by modules/sandbox_narrative/
class_name SandboxActor
extends Node

@export var actor_id: StringName      # Unique ID, e.g., &"player", &"drone_04"
@export var tags: Array[StringName]   # Group targeting, e.g., [&"civilian", &"sector_a"]

# Signals consumed by the host project's controller
signal control_lock_requested(locked: bool, reason: StringName)
signal teleport_requested(target_transform: Transform3D)
signal action_requested(action_id: StringName, payload: Dictionary)
```

* **Physics Interpolation Requirement:** Host controllers responding to `teleport_requested` (or `OriginShifter` world shifts) must invoke `reset_physics_interpolation()` on their root `Node3D` immediately after updating `global_transform` to prevent visual streaking between physics ticks.
* **Lifecycle:** `SandboxActor` auto-registers with `ActorRegistry` on `_enter_tree()` and unregisters on `_exit_tree()`.

### 3.5 Authored Sequences, Cutscenes, & Missions (`modules/sandbox_narrative`)

#### Layer A — Standard Godot animation
Use stock value tracks for interpolation and method tracks for project-owned callbacks that emit events or request actor actions. Existing custom tracks must be converted before opening legacy projects. The schema audit covers typed resource hints, excluding arbitrary method arguments.

#### Layer B: `SequenceDirector` & `MissionRunner` (Tier 2 C++ Module)

For branching cinematics, dynamic mission objectives, and runtime conditions where linear timelines are too rigid:

* **`MissionData` (Resource):** Holds `mission_id`, `objectives: Array[ObjectiveData]`, `transitions: Array[MissionTransition]` (supporting linear chains, optional side objectives, fail branches, and converging paths), `on_start_sequence`, and `on_complete_sequence`.
* **`SequenceData` (Resource)** stores `sequence_id`, `steps: Array[SequenceAction]`, an entry step UUID, the first-step fallback setting and optional `_editor_graph_meta` stripped on release export.
* **`SandboxCondition` (Abstract Resource):** `evaluate(state, event_id, payload)` returning `bool`. Framework ships generics (`CondStateEquals`, `CondStateRange`, `CondEventFired`, `CondAll`, `CondAny`, `CondNot`); host projects subclass for domain checks.
* **`SequenceAction` (Resource)** supplies a step UUID, successors, a wait flag and duration. The current director schedules durations and event waits. Built-in actions include `ActionPlayAnimation`, `ActionSetState`, `ActionEmitEvent`, `ActionRunCommand`, `ActionLockActor`, `ActionBranchCondition`, `ActionWaitEvent`, `ActionJoin` and `ActionBlendCamera`. See Gate 9 for proposed completion semantics.
* **Camera Interop:** Camera blending remains decoupled from the core module; host projects may bind `ActionBlendCamera` to standard `Camera3D` tweens or community addons such as **Phantom Camera**.

### 3.6 Project interfaces
Host projects own interactive surfaces and controls. The editor uses the debug-only EngineDebugger bridge registered by sandbox_core. Its telemetry includes only compiled services.
### 3.7 Godot Editor Integration & Authoring Tooling (`modules/sandbox_editor`)

To eliminate Inspector fatigue on multi-branch missions and prevent silent typo bugs when wiring systemic events, `modules/sandbox_editor` provides a unified authoring suite built on native Godot 4.7 editor APIs.

#### 3.7.1 Modern Dock Architecture (`EditorDock`)

The movable `EditorDock` exposes up to five tabs. The [Phase 6 build matrix](#phase-6--independent-module-configurations) defines their availability. Asset creation and telemetry use the compiled services.

* **Asset Browser Tab:** Scans `res://` for `SimModule`, `MissionData`, `SequenceData`, `SandboxSchemaRegistry`, and `WorldPartitionManifest` `.tres` assets for rapid inspection and creation.
* **Narrative Flow Graph Tab:** Visual `GraphEdit` canvas for authoring `MissionData` and `SequenceData` assets (detailed in Section 3.7.2).
* **Live WorldState & Streaming Inspector:** Displays real-time SoA variables, active missions, `SimModule` tick timings (microseconds per tick), loaded cell heatmaps, VRAM residency, and hydration bubble counts.
* **HLOD Baker Utility:** Editor-side tool to partition open-world scenes into `WorldPartitionCell` `.scn` bundles and bake merged static HLOD proxy meshes plus texture atlases.
* **Command Console:** Executes `CommandBus` commands directly against the running game instance with full autocomplete backed by `CommandBus` help metadata.

#### 3.7.2 Visual Mission & Sequence Editor (`GraphEdit` Tab)

Stock Inspector arrays become difficult to read once a `MissionData` or `SequenceData` resource exceeds $8\text{–}10$ steps or nests boolean condition combinators (`CondAll`/`CondAny`). The **Narrative Flow Graph** tab wraps Godot's native `GraphEdit` and `GraphNode` controls to provide direct visual editing over `.tres` resources with **zero separate compilation step**.

* **Single Source of Truth:** Opening any `MissionData` or `SequenceData` `.tres` file in the FileSystem dock or Inspector binds the `GraphEdit` canvas directly to that live `Resource` instance. Adding nodes, rewiring ports, or editing inline fields mutates the underlying resource directly.
* **Typed Port System & Node Palette:** Ports enforce connection type safety via `GraphEdit::add_valid_connection_type(from_type, to_type)`:
  * *Port Type `0` (Execution Flow — White/Blue):* Connects sequential steps, mission entry points, objective completion/failure transitions, and parallel fork/join barriers.
  * *Port Type `1` (Condition Logic — Amber):* Connects `SandboxCondition` leaf nodes into `CondAll`, `CondAny`, or `CondNot` combinator nodes and feeds into `ObjectiveNode` or `BranchNode` gates.
  * *Port Type `2` (Sequence Reference — Purple):* Links `MissionData` lifecycle hooks (`on_start_sequence`, `on_complete_sequence`) to reusable `SequenceData` sub-assets.
* **Standard Node Types:**
  * `MissionEntryNode`: Entry root exposing `mission_id`, prerequisite conditions, and `On Start` / `First Objective` outputs.
  * `ObjectiveNode`: Displays objective title, `Required` vs. `Optional` toggle, Condition Logic input port, and `On Complete` / `On Fail` execution outputs.
  * `ConditionNode` / `CombinatorNode`: Renders inline schema-picked `WorldState` or `EventBus` condition summaries (`power.sector_a_load > 90.0`) or boolean gates (`ALL`, `ANY`, `NOT`).
  * `SequenceActionNode`: Auto-discovered via `ClassDB` for every engine and host-project `SequenceAction` subclass. Visually distinguishes blocking steps (`wait_for_completion = true`, solid execution wire) from fire-and-forget parallel actions (`wait_for_completion = false`, dashed side-branch wire).
  * `WaitEventNode` / `BranchNode`: Pauses sequence flow until a schema-selected `EventBus` trigger fires or routes execution across `True` / `False` branches based on a connected condition.
  * `CommentFrameNode` (`GraphFrame`): Groups related mission beats or set-piece phases for readability.
* **Editor Integration & Version-Control Hygiene:**
  * **Undo/Redo Parity:** Every graph mutation (add/delete node, connect/disconnect port, drag move, property change) registers an atomic action on `EditorUndoRedoManager`, keeping the `GraphEdit` canvas and the Godot Inspector 100% synchronized.
  * **Clean Git Diffs & Auto-Layout:** Node 2D canvas positions (`Vector2`) and `GraphFrame` rectangles are stored in a dedicated `_editor_graph_meta: Dictionary` keyed by stable node UUIDs (sorted deterministically on save to minimize Git merge conflicts) and stripped automatically from exported builds via an `EditorExportPlugin`. An **Auto-Arrange (Layered DAG)** toolbar button cleanly lays out `.tres` resources authored manually in the Inspector or via external scripts.
* **Live Runtime Execution Highlighting:** During an active debug session, `MissionRunner` and `SequenceDirector` stream lightweight state transitions over `EngineDebugger` (`sandbox:narrative_trace`). The `GraphEdit` canvas highlights currently active objectives in **green**, awaiting/blocked `SequenceAction` steps in **amber**, completed paths in **dimmed cyan**, and failed branches in **red**, allowing designers to watch live systemic missions execute in real time.

#### 3.7.3 Schema-Driven `EditorInspectorPlugin` & Searchable ID Pickers

Manually typing raw `StringName` keys (`&"power.sector_a_load"`, `&"npc_guard_01"`) into Inspector fields is error-prone and produces silent runtime mismatches. `modules/sandbox_editor` registers a native C++ `EditorInspectorPlugin` backed by a project-wide **`SandboxSchemaRegistry`**.

* **`SandboxSchemaRegistry` (`modules/sandbox_core/`):**
  * A project-configured `.tres` manifest (referenced via `ProjectSettings`: `sandbox/schema/registry_path`) storing typed descriptors for:
    * **WorldState Keys:** `key: StringName`, `value_type: Variant.Type`, `default_value: Variant`, `range_hint: Vector2` (optional min/max), `deprecated: bool`, `description: String`.
    * **EventBus Events:** `event_id: StringName`, `payload_schema: Dictionary` (`field_name -> Variant.Type`), `deprecated: bool`, `description: String`.
    * **Actor & Tag Catalog:** Known global `actor_id`s, `SandboxActor` group `tags`, and `HydratableActor` `archetype_id`s.
  * **Dynamic Discovery Merge:** In the Editor, `SandboxSchemaRegistry` merges static manifest entries with auto-discovered keys declared by loaded `SimModule` scripts (`get_declared_schema()`) and all `SandboxActor` / `Marker3D` nodes present in the currently open 3D scene.
* **Property Hint Interception Contract:** Any engine C++ class or host-project GDScript/C# `Resource` or `Node` opts into the picker via standardized export annotations:

```gdscript
# Host-project or engine resource using custom Inspector pickers
@export_custom(PROPERTY_HINT_NONE, "sandbox_world_state_key:float") var target_key: StringName
@export_custom(PROPERTY_HINT_NONE, "sandbox_event_id") var trigger_event: StringName
@export_custom(PROPERTY_HINT_NONE, "sandbox_actor_id") var target_actor: StringName
@export_custom(PROPERTY_HINT_NONE, "sandbox_marker_id") var camera_anchor: StringName
```

* **Searchable `EditorProperty` Dropdown Control:**
  * Replace ID fields carrying sandbox property hints in the Inspector with a custom `SandboxIdPickerProperty`.
  * Clicking the field opens a lightweight fuzzy-searchable popup (`PopupPanel` + `LineEdit` filter + `Tree`) grouped hierarchically by dot-namespace (e.g., `weather` $\rightarrow$ `weather.rain_intensity`, `power` $\rightarrow$ `power.sector_a_load`).
  * Displays each entry's `Variant.Type` badge, documentation tooltip, and optional type-filter enforcement (e.g., `sandbox_world_state_key:float` surfaces numeric keys first and warns if a `String` key is bound to a numeric range condition).
  * **Inline Validation Badges:** Renders a subtle warning/error icon directly on the Inspector row if a referenced key is missing from `SandboxSchemaRegistry`, marked `deprecated`, or fails a `Variant.Type` compatibility check.
* **3D Scene Picking & Focus Navigation:**
  * For `sandbox_actor_id` and `sandbox_marker_id` fields, `SandboxIdPickerProperty` renders two compact inline icon buttons beside the dropdown:
    1. **Pick from 3D Scene (Eyedropper):** Enters a one-click viewport picking mode (or opens a filtered list of `SandboxActor` / `Marker3D` nodes in the active scene tree) to populate the ID without switching tabs or copy-pasting strings.
    2. **Focus in 3D Viewport:** Selects and frames the matching `SandboxActor` or `Marker3D` in the active 3D Editor viewport if present.
* **Strict vs. Permissive Authoring Mode:** Configurable via `ProjectSettings` (`sandbox/schema/strict_mode`):
  * *Permissive (Default during prototyping):* Designers may type ad-hoc unregistered keys directly into the picker search box (displaying a soft yellow warning badge and a one-click **"Add to Schema Registry"** button).
  * *Strict (Production / CI Gate):* Disallows unregistered keys and runs an automated pre-export schema audit across all `MissionData` and `SequenceData` `.tres` files, failing export if broken references exist.

#### 3.7.4 Bidirectional Runtime IPC (`EditorDebuggerPlugin`)

Uses `EditorDebuggerPlugin` (Editor side) paired with `EngineDebugger` (Game side):

* *Editor to Game:* Commands are sent via `EditorDebuggerSession.send_message("sandbox:cmd", [raw_cmd])` and received via `EngineDebugger.register_message_capture("sandbox", ...)`.
* **Game to editor.** The debug bridge answers `sandbox:snapshot` with `sandbox:telemetry`. It reports state, recent events and metrics from available services. Sequence execution uses the separate `sandbox:narrative_trace` message.

### 3.8 Spatial Partitioning, Per-LOD Async Streaming, HLOD, & Floating Origin (`modules/sandbox_streaming`)

Stock Godot 4.7 lacks built-in world partitioning, and its native Auto-LOD system only toggles mesh visibility while keeping all LOD levels, textures, and Jolt collision shapes resident in RAM and VRAM. Furthermore, single-precision floating-point coordinates degrade visibly beyond $\approx 4\text{ km}$ from the world origin. `modules/sandbox_streaming` is an opt-in C++ engine module that solves these limitations for systemic open worlds and dense urban sandboxes.

#### 3.8.1 Hierarchical Spatial Grid (`WorldPartitionGrid`)

* **Multi-Tier Cell Layers:** Worlds are indexed by a `WorldPartitionManifest` resource defining one or more spatial grid layers tailored to content density:
  * *Macro Layer (e.g., $512\text{ m} \times 512\text{ m}$ cells):* Terrain patches, skyline landmarks, major highway segments, HLOD1 proxies.
  * *Meso Layer (e.g., $128\text{ m} \times 128\text{ m}$ cells):* City blocks, outposts, building exteriors, HLOD0 proxies.
  * *Micro Layer (e.g., $32\text{ m} \times 32\text{ m}$ cells):* Interiors, dense street clutter, destructible props, detailed Jolt static colliders.
* **Streaming Invokers:** Cells are requested by one or more registered `StreamingInvoker` anchors (typically the active camera/player, plus temporary pins from `SequenceDirector` for cutscenes or sniper scopes).
* **Velocity-Predictive Lookahead:** Each invoker shifts its streaming evaluation frustum and radius forward along its smoothed velocity vector $\vec{v}$ by a configurable lookahead horizon $\Delta t_{\text{lookahead}}$ (e.g., $2.0\text{ s}$–$4.0\text{ s}$), ensuring cells ahead of high-speed vehicles or aircraft begin loading well before visual pop-in.

#### 3.8.2 True Per-LOD Asynchronous Resource Streaming

* **Residency Decoupled from Visibility:** Instead of packing all LOD tiers into one monolithic scene, each cell manifest references discrete per-LOD resource bundles (`hlod_impostor_path`, `mid_mesh_path`, `high_scene_path`, `collision_bundle_path`).
* **State Machine per Cell:** Each cell transitions cleanly across five explicit residency states:
  `UNLOADED` $\leftrightarrow$ `LOADING_ASYNC` $\leftrightarrow$ `STAGED` $\leftrightarrow$ `ACTIVE_ATTACHED` $\leftrightarrow$ `EVICTING`
* **True RAM/VRAM Reclamation:** When a cell leaves its eviction radius (with hysteresis margin $R_{\text{evict}} > R_{\text{load}}$ to prevent boundary thrashing), `StreamingServer` detaches the cell's nodes, unregisters its Jolt collision shapes, drops all internal `Ref<Resource>` handles, and triggers deferred VRAM cleanup so distant high-detail assets do not exhaust memory budgets.
* **Priority Queue:** Async load requests (`ResourceLoader::load_threaded_request`) are strictly prioritized by:
  $$\text{Priority} = w_1 \cdot \frac{1}{\max(d, 1.0)} + w_2 \cdot \max(0, \hat{f} \cdot \hat{d}_{\text{cell}}) + w_3 \cdot \text{PinWeight}$$
  where $d$ is distance to the nearest invoker and $\hat{f} \cdot \hat{d}_{\text{cell}}$ biases cells directly in front of the camera or velocity heading.

#### 3.8.3 Time-Sliced Main-Thread Activation Budget

Because Godot's `SceneTree` attachment and Jolt body insertion must execute on the main thread, bulk-activating a dense city block in a single frame causes severe frame hitches.

* **Hard Frame Budget:** `StreamingServer` enforces a configurable main-thread time budget (default $B_{\text{stream}} \le 2.0\text{ ms}$ per frame, dynamically reducible under heavy GPU/CPU load).
* **Incremental Staged Activation:** Loaded scenes in the `STAGED` queue are unpacked incrementally across multiple frames:
  1. Register static Jolt collision shapes (prioritized first so fast-moving players never fall through streamed ground).
  2. Attach visual `Node3D` sub-batches and warm PSO/shader caches.
  3. Notify `EventBus` via `&"stream_cell_activated"` (`{cell_id, layer}`) once complete.

#### 3.8.4 HLOD (Hierarchical Level of Detail) Mesh Merging & Swapping

* **Offline Bake Pipeline (`sandbox_editor`):** Designers tag static architecture and terrain props per cell. The Editor HLOD baker merges static geometry within each Meso/Macro cell into a single combined 3D proxy mesh (`SurfaceTool` / `ArrayMesh`) with a rect-packed albedo/normal/ORM texture atlas (`Image`), reducing hundreds of draw calls per city block to **1 draw call** while preserving real 3D lighting and shadows from all viewing angles.
* **Seamless Runtime Transition:**
  * Beyond the Meso load distance, only the baked HLOD proxy is resident and visible.
  * When the live Meso cell completes `ACTIVE_ATTACHED`, `StreamingServer` runs a brief dithered cross-fade ($0.2\text{ s}$–$0.35\text{ s}$ via shader instance uniform `hlod_fade`) before disabling and optionally unloading the HLOD proxy, eliminating sudden pop-in or visual gaps.

#### 3.8.5 Large-World Precision: Floating Origin vs. Double Precision

To eliminate floating-point transform jitter, Z-fighting, and Jolt physics instability on maps larger than $4\text{ km} \times 4\text{ km}$:

* **Default Strategy (`precision=single` + `OriginShifter`):**
  * `WorldState`, `SimulationServer`, and `WorldPartitionGrid` store authoritative entity/cell coordinates in **64-bit double precision** (`WorldPos64` = `Vector3d` or `Vector3i` sector + local `Vector3`).
  * Active `SceneTree` rendering and Jolt physics operate in fast 32-bit local coordinates relative to `current_origin_world`.
  * When the primary invoker drifts farther than a configurable threshold $R_{\text{shift}}$ (default $2048\text{ m}$) from `(0, 0, 0)`, `OriginShifter` executes an atomic shift at the start of the physics tick:
    1. Snaps the shift delta $\Delta \vec{O}$ to a clean integer grid multiple (e.g., $512\text{ m}$) to keep texel and shadow-cascade alignment deterministic.
    2. Translates all registered world-root nodes, active Jolt bodies, navigation maps, particles, and active camera offsets by $-\Delta \vec{O}$.
    3. Immediately calls `reset_physics_interpolation()` on all shifted `Node3D`s to prevent 1-frame motion blur or interpolation streaking.
    4. Emits `EventBus` signal `&"origin_shifted"` with `{"delta": delta_vec3, "new_origin_64": origin_64}` so host-project VFX or custom shaders can adjust.
* **Alternative Strategy (`precision=double`):** Supported cleanly via SCons `precision=double` (`REAL_T_IS_DOUBLE`). When enabled, `OriginShifter` acts as a no-op pass-through; shaders still rely on Godot's camera-relative view matrices to keep GPU vertex math within 32-bit precision.

#### 3.8.6 Streaming `CommandBus` Surface

`sandbox_streaming` automatically registers diagnostic and control commands:
* `stream.stats` — Outputs resident cell count, async queue depth, main-thread activation ms, and estimated VRAM budget.
* `stream.budget <ms>` — Adjusts the per-frame main-thread activation budget live.
* `stream.pin <layer> <x> <z>` / `stream.unpin <layer> <x> <z>` — Pins or releases a specific cell (useful for cutscenes and testing).
* `stream.hlod_force <0|1|auto>` — Forces HLOD proxies on/off for visual inspection.

### 3.9 Simulation-to-Node Actor Hydration Bubble (`modules/sandbox_bubble`)

In dense urban sandboxes (hundreds of cars, thousands of pedestrians) or large systemic worlds (roaming patrols, wildlife herds, convoys), instantiating full `Node3D` + Jolt rigid-body hierarchies across the entire map destroys frame rates. `modules/sandbox_bubble` bridges `SimulationServer`'s contiguous SoA memory with Godot's live `SceneTree` via a pooled, distance-tiered **Hydration Bubble**.

#### 3.9.1 Three-Tier Entity Representation

Every hydratable agent registered with `SimulationServer` transitions seamlessly across three fidelity tiers based on distance to active invokers:

| Tier | Typical Range | Representation | CPU / Physics Cost | Visuals |
| :--- | :--- | :--- | :--- | :--- |
| **Tier 0: Abstract SoA** | $d > R_{\text{proxy}}$ (e.g., $> 400\text{ m}$) | Contiguous C++ structs in `SimulationServer` (`pos64`, `vel`, `rot`, `archetype_id`, `state_flags`, `health`, `spline_cursor`) | Ticked on `WorkerThreadPool` at $1\text{–}5\text{ Hz}$; zero `SceneTree` nodes, zero Jolt bodies | None (outside draw distance or occluded) |
| **Tier 1: Batched Proxy Ring** | $R_{\text{out}} < d \le R_{\text{proxy}}$ (e.g., $165\text{ m}\text{–}400\text{ m}$) | Same SoA struct + direct GPU transform upload via `RenderingServer::multimesh_set_buffer()` | Zero `SceneTree` nodes, zero Jolt bodies; flat memcpy/transform pack per archetype | Low-LOD `MultiMeshInstance3D` (distant traffic silhouettes, headlights, marching patrols) |
| **Tier 2: Hydrated Live Actor** | $d \le R_{\text{in}}$ (e.g., $\le 140\text{ m}$) | Pre-warmed `Node3D` hierarchy claimed from `ActorNodePool` and bound to the entity's `RID` | Full Jolt physics, `SandboxActor` signals, skeletal animation, audio, host-project AI/vehicle controllers | Full-detail rigged meshes, dynamic lights, physics collisions |

#### 3.9.2 Bubble Geometry, Hysteresis, & Velocity Bias

* **Hysteresis Dead-Zone:** To prevent entities near the bubble edge from rapidly oscillating between Tier 1 and Tier 2, hydration enforces distinct enter and exit radii:
  $$R_{\text{in}} < R_{\text{out}} \quad (\text{default: } R_{\text{in}} = 140\text{ m},\ R_{\text{out}} = 165\text{ m})$$
* **Velocity-Biased Ellipsoid:** When an invoker moves at speed $v$, the bubble center shifts forward along $\vec{v}$ by $\min(v \cdot t_{\text{lead}}, d_{\text{max}})$, prioritizing ahead-of-travel traffic and encounters while accelerating behind-camera dehydration.
* **Archetype-Specific Radii:** Host projects may configure custom radii per archetype (e.g., helicopters hydrate at $350\text{ m}$; street pedestrians hydrate at $90\text{ m}$).

#### 3.9.3 `ActorNodePool` & Time-Sliced Hydration Budget

Runtime `PackedScene.instantiate()` and `queue_free()` calls are major sources of GC/allocator hitching.

* **Pre-Warmed Pools:** On world startup, `ActorNodePool` pre-instantiates a configurable pool of inactive `Node3D` shells per `archetype_id` (e.g., 40 sedan rigs, 80 pedestrian rigs, 12 patrol vehicles). Inactive pooled nodes remain detached from physics processing (`PROCESS_MODE_DISABLED`, Jolt bodies sleeping/disabled in collision layers `0`).
* **Per-Frame Cap:** `HydrationBubble` enforces a strict per-frame budget (default: max $4$ hydrations and $6$ dehydrations per frame, or $\le 1.5\text{ ms}$ total main-thread time). Closest and in-frustum candidates are hydrated first.
* **Pool Exhaustion Policy:** If an archetype pool reaches $100\%$ capacity inside a dense crowd, `HydrationBubble` either (a) keeps excess distant candidates in Tier 1 `MultiMesh` proxy mode or (b) recycles the farthest behind-camera non-pinned Tier 2 actor, depending on the archetype's configured overflow policy.

#### 3.9.4 Authoritative State Round-Trip & Pinning

State must never be lost when an entity crosses the bubble boundary (e.g., a damaged police car driving out of range and returning 10 seconds later must remain damaged).

* **Hydration (Tier 0/1 to Tier 2):**
  1. Claim pooled node for `archetype_id` and bind `entity_rid`.
  2. Convert `pos64` to local floating-origin `Transform3D` and set `global_transform`.
  3. Invoke `reset_physics_interpolation()` on the pooled root node.
  4. Copy SoA payload (velocity, health, fuel, faction, AI intent, custom byte blob) via `on_hydrate(rid, soa_data)`.
  5. Re-enable physics/processing and clear the entity's Tier 1 `MultiMesh` slot.
* **Dehydration (Tier 2 to Tier 1/0):**
  1. Check `HYDRATION_PIN` bitmask. Entities pinned by `MissionRunner`, `SequenceDirector`, active player occupancy (e.g., player driving the car), or active combat lock are **exempt** from dehydration until unpinned.
  2. Invoke `on_dehydrate(rid) -> PackedByteArray` to flush live transform (converted back to `pos64`), velocity, damage, and state flags back into `SimulationServer` SoA memory.
  3. Disable Jolt bodies/processing and return the node cleanly to `ActorNodePool`.
* **Host Project Contract (`HydratableActor`):**

```gdscript
# Exposed C++ Node/Component paired with SandboxActor on pooled prefabs
class_name HydratableActor
extends Node

@export var archetype_id: StringName
@export var hydrate_radius: float = 140.0
@export var dehydrate_radius: float = 165.0

var bound_rid: RID

# Overridden or connected by host project prefabs
signal hydrated(entity_rid: RID, initial_state: Dictionary)
signal dehydrating(entity_rid: RID, out_state: Dictionary)

func set_pinned(pinned: bool, reason: StringName) -> void:
	HydrationBubble.set_entity_pin(bound_rid, pinned, reason)
```

#### 3.9.5 Hydration `CommandBus` Surface

* `bubble.stats` — Displays entity counts across Tier 0 (SoA), Tier 1 (`MultiMesh`), and Tier 2 (Hydrated), plus per-archetype pool utilization.
* `bubble.radius <archetype> <in_m> <out_m>` — Live-tunes hydration radii for performance profiling.
* `bubble.pin <rid>` / `bubble.unpin <rid>` — Locks or unlocks an entity in Tier 2 for debugging.

## 4. Serialization, Save/Load, & Time-Scrubbing

Godot's native `.tres`/`.res` formats (`ResourceSaver`) can embed executable scripts, and binary deserializers with `allow_objects = true` permit arbitrary code execution. **Using `ResourceSaver` or object deserialization for player save files is strictly prohibited.**

### 4.1 Hardened Save Format Specification

* **Pre-Save Hydration Flush:** Before capturing any save snapshot, `HydrationBubble` performs a synchronous read-only state flush from all currently active Tier 2 hydrated actors into `SimulationServer` SoA memory. This guarantees that save files are 100% independent of which nodes happened to be hydrated at the moment of saving.
* **Sparse Cell Diffs:** `StreamingServer` persists only mutated world-cell state (e.g., destroyed props, opened gates, burned foliage bitmasks) as compact per-cell sparse diffs rather than serializing static geometry.
* **Allowed Formats:**
  * **Binary Snapshot (`.sbsav`):** Used for rapid autosaves, network sync, and in-memory rewind ring buffers. Encoded via custom C++ `StreamPeerBuffer` writing strictly primitive types, fixed headers, 64-bit world origin coordinates, and `PackedByteArray` blobs from `SimulationServer` SoA memory.
  * **Structured JSON (`.json`):** Used for human-readable exports, modding, or bug reports.
* **Deserializer Guardrail:** All calls to `bytes_to_var()`, `FileAccess.get_var()`, `PacketPeer.get_var()`, `StreamPeer.get_var()`, and `Marshalls.base64_to_variant()` across the entire codebase must strictly enforce `allow_objects = false`.
* **Schema Envelope:**

```json
{
  "schema_version": 2,
  "engine_version": "4.7.2-sandbox",
  "sim_tick_index": 14820,
  "sim_time_elapsed": 7410.0,
  "world_origin_64": [4096.0, 0.0, -2048.0],
  "world_state": {
    "weather.rain_intensity": 0.42,
    "power.sector_a_load": 88.5
  },
  "sim_modules": {
    "economy": "<base64_primitive_blob>",
    "traffic_soa": "<base64_primitive_blob>"
  },
  "streaming_cell_diffs": {
    "meso_8_-4": "<base64_destroyed_prop_bitmask>"
  },
  "missions": {
    "active": ["heist_01"],
    "completed": ["intro_00"],
    "objective_progress": {}
  }
}
```

### 4.2 Deterministic Simulation Rewind (Optional Debug/Gameplay Feature)

Because `SimulationServer` stores state in contiguous C++ SoA arrays, the server maintains an optional ring buffer of compressed binary snapshots taken every $N$ simulation ticks. Commands such as `sim.rewind <ticks>` restore `WorldState`, force `HydrationBubble` to resync active Tier 2 actors from the restored SoA state (calling `reset_physics_interpolation()`), and emit a `world_state_restored` event on `EventBus`.

## 5. Security & Hardening Specification

| Threat Vector | Affected Component | Mandatory Mitigation |
| :--- | :--- | :--- |
| **Deserialization RCE** | Save/Load, Modding, Network Sync | Ban `ResourceSaver`/`ResourceLoader` for untrusted saves; enforce `allow_objects = false` on all Godot Variant deserializers; validate schema versions and numeric bounds before applying state. |
| **Chunk Manifest Path Traversal** | `StreamingServer` (`WorldPartitionManifest`) | Restrict all streamed cell and HLOD resource paths strictly to normalized `res://` or signed/mounted PCK paths; reject `..` traversal, `user://` executable scripts, and absolute filesystem paths. |
| **Cross-Site WebSocket Hijacking (CSWSH)** | Local Debug `CommandBus` Server (TCP/WS) | Strictly validate HTTP `Origin` header against an explicit allowlist (reject browser origins); require a cryptographically random per-session Bearer token/nonce generated at engine startup and passed out-of-band. |
| **DNS Rebinding & `0.0.0.0` Bypass** | Local Debug `CommandBus` Server | Bind strictly to `127.0.0.1` / `::1`; validate `Host` header strictly against `localhost` or `127.0.0.1`; explicitly reject `0.0.0.0/8` requests. |
| **Debug Surface Leakage in Shipping Builds** | `CommandBus` Server, `DEV` commands | Wrap all remote debug server code and `DEV` command registrations inside `#ifdef DEBUG_ENABLED`. Verify zero symbols/listeners exist in `target=template_release` binaries via automated CI checks. |
| **Command input** | CommandBus | Retain caller permission checks, namespace restrictions and input bounds for project commands. |

## 6. Verification & Acceptance Criteria

### Phase contracts for the consolidated baseline

These contracts describe the responsibilities retained after consolidation. Gate numbers follow the original verification scheme, so they differ from the phase numbers here. See the [implementation map](SCOPE.md#current-implementation-map) for files and test locations. Historical results in [STATUS.md](STATUS.md) apply to the builds and workloads recorded there.

#### Phase 1 — Core state and clocks

- **Time sources.** Sample the unscaled frame delta once. UI time advances independently of simulation pause. Narrative time applies its own pause and scale. Simulation accumulates scaled time and consumes fixed steps up to the frame limits. Physics time advances on physics callbacks. Reaching the simulation budget may limit catch-up, so callers must count delivered ticks when measuring progress.
- **Data ownership.** The host declares typed state keys and command handlers. WorldState holds shared values, EventBus delivers notifications and CommandBus checks caller permissions before dispatch. The UI reads the last published state even when no simulation step runs.
- **Gates 1 and 5.** Capture expected and delivered ticks, physics callbacks, audio progression and LineEdit input latency in both accelerated and paused runs. Verify rejected commands do not invoke handlers and object-bearing saves fail decoding.

#### Phase 2 — Simulation scheduling and rewind

- **Tick boundary.** A module registration returns an RID. Determine due modules from their rates, group them by ascending priority and finish each group before exposing its writes to the next. Equal-priority parallel modules must own disjoint writes. Express ordering dependencies through different priorities.
- **Thread boundary.** Freeze structural sizes for the parallel tick. Only worker-safe work runs on the pool. Await every task and group handle without nested waits. Transfer scene changes to the main thread after the barrier. Release references before unregistering a module that may still be in use.
- **Gate 2.** Compare delivered module deltas, final values and outstanding task counts under sequential and parallel scheduling. Check rewind against a known snapshot of simulation data. Physics playback and resumable narrative checkpoints require separate evidence.

#### Phase 3 — Missions, actors and stock animation

- **Resource boundary.** MissionData describes objectives and transitions. MissionRunner owns per-mission status and active, completed and failed objective sets. SequenceData describes steps and edges. SequenceDirector owns running steps, waits and join progress. Scene actors register their IDs and translate requested actions into host behavior.
- **Playback.** Resolve the explicit entry UUID first. Use the first step only when the resource allows that fallback. A stock value track can interpolate a project property, and a method track can issue an actor request or emit a cue. Project scripts own those methods. The present director uses event waits and durations. Completion-aware playback and interruption cleanup belong to Phase 9.
- **Gate 3.** Run identical authored resources in first-person and overhead hosts. Compare the interpolated value, ordered action and event IDs, final objective set and count of completion callbacks. Allow the host cameras to respond differently to the same request.

#### Phase 4 — Streaming and precision

- **Residency.** Address a cell by manifest, layer and coordinates. Track the requested, active and pending levels of detail independently. The normal load path is `UNLOADED → LOADING_ASYNC → STAGED → ACTIVE_ATTACHED`. Eviction passes through `EVICTING`. Resource completion alone cannot authorize a scene-tree attachment from a worker.
- **Frame boundary.** Validate normalized resource paths before use. Activate staged content on the main thread within the shared budget. Keep authoritative coordinates separate from local transforms. Rebase registered roots and proxy data consistently and reset interpolation on discontinuities.
- **Gates 5 and 6.** Reject invalid paths before loading. Record activation cost, frame percentiles, origin crossings, visible continuity and memory after eviction. An attached representation is insufficient proof of the collision readiness specified in Phase 14.

#### Phase 5 — Actor representation

- **Identity.** A simulation entity retains its identity while represented as data, a batched proxy or a pooled actor. A pool slot can be reused. Project code must discard references to a released shell. Use separate entry and exit radii to avoid oscillation.
- **State transfer.** Initialize a shell from authoritative data before it becomes interactive. Flush live changes before release or snapshot capture. Clear transient ownership and project state before reuse. A pin prevents ordinary distance-based release. After restoration, refresh active representations from the restored data.
- **Gate 7.** Track one entity across repeated promotions, pinning, release and reacquisition. Compare state by entity identity and check that reused shells carry no previous occupant’s state. Report pool growth and allocation counts separately from frame cost.

#### Phase 6 — Independent module configurations

| Sandbox modules available | Dock tabs in order | Resource creation |
| --- | --- | --- |
| Core and editor | Assets, Live State, Console | SandboxSchemaRegistry |
| Add narrative | Assets, Narrative Flow, Live State, Console | Also MissionData and SequenceData |
| Full configuration | Assets, Narrative Flow, Live State, HLOD Baker, Console | Also SimModule and WorldPartitionManifest |

Simulation independently supplies module discovery. Streaming supplies manifest tools, the heatmap and baker. Hydration depends on simulation and streaming. Debug telemetry omits services absent from a build. Projects provide interactive surfaces and focus routing.

**Gate 4.** Use the [module probe](tests/sandbox_harnesses/modules/README.md) to compare registered classes, menu entries and actual tabs. Require an observation and clean exit for each build. Confirm the removed terminal classes, viewport method and three native animation constants remain absent.

#### Phase 7 — Editor authoring and export

- **Edit cycle.** Selecting an authored graph resource opens the relevant graph. One user operation groups resource changes and layout changes into one undo action. After undo, redo or reopen, the graph and Inspector must describe the same resource. Enable viewport picking only while armed.
- **Validation.** Merge loaded declarations into a working copy of the project schema. Preserve the source manifest. Identify invalid references by resource and property path. Strict export must fail before replacing an existing good package. Release customization strips editor layout from the exported copy while preserving shared gameplay resources.
- **Gate 8.** Compare authored and exported resources, test broken references and exercise actor and marker picking on hinted properties. Treat debugger session switching as a boundary that clears previous traces and telemetry.

#### Phase 8 — Integrated verification

- **Evidence.** Record revision, build flags, binary identity, fixture version, invocation and outcome. Include hardware and renderer for performance claims. Separate automated results, manual observations, skipped tests and unavailable workloads.
- **Build coverage.** Exercise the editor, debug runtime and release template as distinct targets. Run the applicable gates above and read authored resources back from the exported package. For a rejected export, compare the last successful package before and after.
- **Regression policy.** A changed fixture needs fresh evidence for the behavior it now measures. Retain historical terminal and custom-track results only as provenance. Report outstanding release or hardware checks explicitly even when headless tests pass.

### Acceptance Gates 1–8

Before a framework milestone is marked production-ready, it must pass the following automated and manual verification gates:

1. **Multi-Clock Isolation Test:** Run `sim_clock` at $50\times$ speed and paused ($0\times$) while verifying that Jolt 3D physics maintains $60\text{ Hz}$ stability, audio playback speed remains $1.0$, and LineEdit input latency stays below $16.6\text{ ms}$.
2. **Thread Safety & Leak Audit:** Execute $10,000$ consecutive `SimulationServer` ticks across $8$ concurrent `SimModule`s on `WorkerThreadPool` under AddressSanitizer / ThreadSanitizer with zero data races, zero `ERR_BUSY` aborts, and zero leaked task handles.
3. **Domain Agnosticism Proof** runs the shared mission and stock animation in first-person and overhead hosts. Verify state interpolation, actor actions, cue delivery and completion.
4. **Modular build gate** replaces the retired terminal gate. Build the editor with core alone, with core and narrative, and with all runtime modules. Verify available panels and resource types match the build.
5. **Security Verification:**
   * Attempt to load a crafted save file containing an embedded GDScript `Object` payload; confirm safe rejection with `ERR_INVALID_DATA`.
   * Attempt to register a `WorldPartitionManifest` containing `../` or `user://` script paths; confirm immediate rejection.
   * Attempt an unauthenticated or mismatched-`Origin` WebSocket handshake against the debug `CommandBus` port; confirm termination with HTTP `403 Forbidden`.
   * Audit `target=template_release` export; confirm no listening debug sockets open and `DEV` commands return `ERR_UNAUTHORIZED` / `Unknown command`.
6. **High-Speed Open-World Streaming & Floating Origin Gate (`sandbox_streaming`):**
   * Traverse a $16\text{ km} \times 16\text{ km}$ partitioned test world at $90\text{ m/s}$ ($324\text{ km/h}$) across at least $4$ `OriginShifter` thresholds ($R_{\text{shift}} = 2048\text{ m}$).
   * Verify 99th-percentile frame time remains within target budget ($\le 16.6\text{ ms}$ at 60 FPS), main-thread streaming activation stays $\le 2.0\text{ ms/frame}$, VRAM returns to baseline after leaving dense sectors (confirming true per-LOD unloading), HLOD cross-fades exhibit zero missing-geometry frames, and origin shifts produce zero physics interpolation streaks.
7. **Hydration Bubble SoA-to-Node Stress Gate (`sandbox_bubble`):**
   * Simulate $2,000$ active SoA traffic/pedestrian agents in `SimulationServer` while moving a streaming invoker through a dense district.
   * Verify zero runtime `instantiate()` / `queue_free()` calls during steady-state traversal (100% pool reuse), zero oscillation/thrashing at the $R_{\text{in}} / R_{\text{out}}$ boundary, intact state round-trip fidelity (damage, health, velocity, and `HYDRATION_PIN` preservation) across $500$ hydrate/dehydrate cycles, and lossless save/load restoration after a pre-save hydration flush.
8. **Visual Authoring & Schema Validation Gate (`sandbox_editor`):**
   * Author a $15$-node branching `MissionData` + `SequenceData` graph (including `CondAll`/`CondAny` combinators, parallel `SequenceAction` forks, and fail transitions) purely inside the `GraphEdit` tab without manually editing Inspector arrays.
   * Verify atomic `EditorUndoRedoManager` rollback across node/port edits, real-time synchronization with the Inspector, automatic stripping of `_editor_graph_meta` in `target=template_release` exports, and live node-state highlighting over `EditorDebuggerPlugin` during gameplay.
   * Verify `EditorInspectorPlugin` fuzzy search, namespace grouping, `Variant.Type` mismatch / missing-key badges, strict-mode pre-export audit failure on broken references, and 3D viewport eyedropper picking for `SandboxActor` and `Marker3D` IDs in the Inspector.

## 7. Planned requirements and Gates 9-19

These are future acceptance criteria. [STATUS.md](STATUS.md) records what has actually run. Reuse the six existing modules and stock Godot animation and viewport APIs. Projects own controllers, vehicle physics, combat, stealth, factions, races, scoring, dialogue and other gameplay rules. The framework coordinates execution and exposes authoring tools.

Use the [current implementation map](SCOPE.md#current-implementation-map) for Phases 1-8 and the [numbered implementation tasks](SCOPE.md#4-implementation-plan-for-phases-9-19) for Phases 9-19. The [phase tracker](STATUS.md#planned-implementation-and-verification) records implementation progress separately from gate evidence.

### Gate 9 - Runtime reliability

[Phase 9 implementation tasks](SCOPE.md#phase-9---runtime-reliability)

**9.1 — Run ownership.** Allocate a new run ID on each play or replacement. Give every active step an invocation ID. Associate locks, signal connections and pending callbacks with that pair. On stop, failure, replacement or tree exit, invalidate callbacks before releasing owned resources in reverse order. Repeated cleanup has no effect. Reject a second live actor with the same ID and identify both scene paths.

**9.2 — Playback.** A blocking animation step advances only when its selected clip finishes. Missing targets and clips fail with the step ID. A replacement clip interrupts the old step. A looping clip needs an authored exit event or timeout. Nonblocking steps can start ordinary successors immediately but deliver join completion only when the operation finishes. A camera request has one completion source, either the host response or an authored timer.

**9.3 — Routing.** Match waits by event ID and any declared source or run filters. Preserve unfiltered broadcast behavior for existing resources. Detach matches before dispatching successors. Exactly one outcome wins when an event and timeout coincide. Expose timeout and failure separately. A parallel join consumes one completion per activated input. An exclusive merge accepts the selected path. Flag ambiguous legacy joins at validation time.

**9.4 — Save integrity.** Validate extension, format, schema and all subsystem sections before committing. Decode with objects disabled. Stage writes beside the destination and verify write and replacement errors. On failure, retain the previous file and restore any applied sections before publishing a notification. Read legacy saves by schema version. Treat the producer label as metadata and retain a legacy fixture.

**9.5 — Evidence.** Log terminal outcomes by invocation and compare control owners, state and destination hashes before and after each injected fault.

Sequence cancellation must release only the controls it owns. Wait for real animation completion, distinguish interruption and timeout, scope events to their source, and validate joins and duplicate actor IDs. Rejected loads and failed writes must preserve existing data.

**Verification.** Cancel Lock → Wait → Unlock during failure, replacement and scene exit. Check an outer lock survives. Run two same-name waits with distinct sources. Exercise exclusive branches, missing or looping clips and duplicate actors. Reject malformed late save sections and unsupported paths without changing live state or destination bytes.

### Gate 10 - Event expansion and rule engine

[Phase 10 implementation tasks](SCOPE.md#phase-10---event-expansion-and-rule-engine)

A designer can author a reaction without starting a mission. For example, when `location.entered` fires, check that power is available and the introduction has not played, then start the introduction sequence. The project supplies the event and gameplay behavior.

**10.1 — Event delivery.** Keep existing EventBus subscriptions, event IDs and payloads compatible. Attach source, optional owner, delivery ID and cause to rule notifications without adding reserved keys to project payloads. Publish state changes only for committed value changes. Deliver deferred notifications on the main thread. Suppress intermediate writes during restoration.

**10.2 — Rule definitions and lifetime.** A `SandboxRuleSet` groups rules with stable IDs. Each `SandboxRule` declares a trigger, optional source and payload filters, a `SandboxCondition`, ordered `SequenceAction` resources, priority and execution policy. Keep mutable counters, previous truth values, cooldown deadlines and pending actions in instances scoped to the registering owner. Unregistering cancels outstanding work and removes subscriptions. Neither a mission nor a streamed world is required.

**10.3 — Evaluation.** Index candidates by event ID, changed key, clock deadline or explicit invocation. Support repeat, once per owner or entity, cooldown, threshold crossings and rising or falling edges. Sample the initial value without firing an edge. Use the selected clock for intervals and cooldowns. Evaluate candidates against the same pre-action state, order by descending priority then stable ID and admit at most one winner per exclusive group. Reserve eligibility before dispatch. Queue resulting triggers for a later pass. Bound each causal chain and report the offending rule IDs when the limit is reached.

**10.4 — Authoring and inspection.** Provide a Rules view with When, If, Then and policy controls when narrative is compiled. Reuse schema pickers, undo, condition composition and project actions. Validate references, types and duplicate IDs. A dry run explains matched and failed conditions, expected and actual values, disabled rules and cooldown suppression without executing actions or consuming eligibility. Mark unsafe project callbacks as unavailable for preview.

**10.5 — Evidence.** Compare ordered decision traces, action counts, owner state and outstanding subscriptions. Keep rule evaluation out of core-only builds and preserve ordinary event delivery there.

**Verification.** Run a rule with no active mission. Deliver matching and unrelated events, cross a threshold in both directions, pause the chosen clock, compete for one group and trigger a cycle. Confirm bounded dispatch, deterministic winners, isolated owners, clean teardown and a side-effect-free preview. Save and reopen the rule set and repeat Gate 4.

### Gate 11 - Gameplay contexts

[Phase 11 implementation tasks](SCOPE.md#phase-11---gameplay-contexts)

**11.1 — Definition and instance.** A reusable context declares an ID, required scenes and role bindings, optional clock overrides and entry and exit sequences. Each activation has its own instance ID, parent, lifecycle state and acquired handles. Two uses of one definition cannot share mutable state.

**11.2 — Transition rules.**

| Operation | Commit point | Failure behavior |
| --- | --- | --- |
| Push | Required scenes, roles and entry actions are ready | Discard staged changes and retain the parent |
| Replace | New entry succeeds while the old instance is recoverable | Keep the old instance active |
| Pop | Exit completes and owned changes are released | Report the failure and still unwind owned changes |
| Restart | A fresh instance takes over at its declared starting state | Ignore callbacks from the prior attempt |
| Cancel | Outstanding work is invalidated and ownership is released | Repeated cancellation is harmless |

**11.3 — Host boundary.** Serialize transitions per stack. Input and camera adapters return releasable ownership handles. Save prior clock and layer values only for settings this context changes. Preserve changes to unrelated project variables. Local scenes can satisfy readiness without any streaming service. Context entry and exit attach and detach owner-scoped rules exactly once.

**11.4 — Evidence.** Capture the ordered instance stack, active scene set, input and camera owners and clock settings at each transition. Compare them with the expected parent after each exit path.

A nested context can temporarily control input, camera, clocks and scene activation. The project defines gameplay rules. Completion, failure, cancellation and restart must restore the parent’s state.

**Verification.** Run exploration → directed section → cinematic → return. Interrupt at each boundary, including a failed entry. Compare ownership, clock values and active scenes before and after. Repeat without streaming or simulation.

### Gate 12 - Visual scene authoring

[Phase 12 implementation tasks](SCOPE.md#phase-12---visual-scene-authoring)

**12.1 — Binding identity.** Store a role ID, expected node class and path relative to the authored scene root. Resolve against the active instance. A missing, incompatible or ambiguous target produces a diagnostic containing the role and expected class. Never select an arbitrary same-name node in another instance.

**12.2 — Authoring.** Support viewport picking and drag-and-drop from the scene tree. Preview the proposed target before commit. Escape cancels without dirtying the resource. Selecting a bound graph step frames the target. Selecting a node lists referring resources and steps, including multiple uses.

**12.3 — Layers and undo.** Use stock markers, volumes, paths and cameras. Keep overlay visibility and temporary isolation in editor state. Persist only explicitly authored activation settings. A rename or rebind updates affected references in one undo operation. Restore temporary visibility when the scene closes or changes.

**12.4 — Evidence.** Compare two instances of the same subscene before and after binding, rename, deletion, undo and reopen. Check the reusable source and unrelated instance remain unchanged.

Designers can bind spatial references, isolate scene layers and navigate between a graph and its scene objects. Use existing Godot nodes and preserve reusable subscenes.

**Verification.** Place a marker, volume and path in the 3D editor. Bind each, navigate both directions, undo and redo, save and reopen. Remove one target and verify the editor identifies the broken reference.

### Gate 13 - Project extensibility

[Phase 13 implementation tasks](SCOPE.md#phase-13---project-extensibility)

**13.1 — Execution contract.** Preserve existing synchronous `_execute` actions and `_evaluate` conditions. An opt-in asynchronous action receives a per-invocation handle carrying run identity, resolved bindings and completion operations. The resource stores authored parameters only.

**13.2 — Completion.** Accept the first valid success, failure or cancellation. Ignore stale and duplicate callbacks. Marshal scene-facing work to the main thread. Run cleanup once even if the target disappears. Conditions return a boolean without starting asynchronous work. Preview requires an explicit reversible callback.

**13.3 — Discovery.** Project scripts may supply a display name, category, icon, port types, Inspector hints and validation messages. Fall back to the class name and a generic icon. Reject incompatible links with both port types in the diagnostic. Preserve serialized values when a script is temporarily unavailable and flag unresolved required references during strict export.

**13.4 — Evidence.** Run two invocations of the same resource concurrently. Deliver a late success after cancelling one and verify that only the other invocation can advance. Include a synchronous legacy resource in the same graph.

Project scripts can supply asynchronous actions, conditions, metadata, typed connections and validation. Each execution has its own completion, failure and cancellation state.

**Verification.** Register a script action and condition without rebuilding Godot. Run the action twice concurrently, cancel one instance, and verify a late callback cannot advance the other. Reopen the graph and validate a bad binding.

### Gate 14 - Sequence and cinematic authoring

[Phase 14 implementation tasks](SCOPE.md#phase-14---sequence-and-cinematic-authoring)

**14.1 — Time and bindings.** A sequence step references a stock animation clip, a time range and actor or camera roles. Opening it selects the corresponding clip and time in the animation editor. Resolve nested ranges relative to the parent clip and reject recursive references. Show audio and event markers alongside camera changes.

**14.2 — Preview isolation.** Sample values and transforms on disposable scene instances. Scrubbing suppresses method calls, command dispatch and persistent state changes. Preview audio only during deliberate playback. Save and restore camera, audio and selection on stop, undo, scene close and error. Report steps without safe preview support.

**14.3 — Runtime handoff.** Normal playback emits ordered cues once per traversal. Skip applies only the declared final effects once and stops outstanding playback. Cancellation unwinds temporary changes without applying completion effects. Phase 11 restores control to the previous owner.

**14.4 — Evidence.** Compare forward playback, a mid-clip start, backward seek, rebind, skip and cancellation. Record event counts, final poses, camera owner and hashes of authored files.

Coordinate cameras, sound, animation, events and subsequences with stock Godot tracks. Preview and scrubbing must avoid persistent gameplay side effects.

**Verification.** Preview a two-camera sequence from the middle, seek backward, skip and cancel. Verify scene properties and input ownership return to their prior values and gameplay events fire exactly once during normal playback.

### Gate 15 - Streaming and scene coordination

[Phase 15 implementation tasks](SCOPE.md#phase-15---streaming-and-scene-coordination)

**15.1 — Request identity.** A request records the owner, manifest generation, cell set, required detail, readiness criteria and timeout. Multiple callers may reserve the same cell. Retain the strongest active demand and any explicit pin. Releasing one handle cannot invalidate another.

**15.2 — Readiness.** Report visual attachment, active collision and project acknowledgement separately. A request succeeds once all requested criteria hold for every required cell. The main thread publishes success after activation. Discard late completions from obsolete requests. On rebase, preserve authoritative destinations and recompute local placement.

**15.3 — Transfer.** Reprioritize pending work on direction changes. Keep the source playable while the destination is staged. On timeout, cancellation or load failure, report the blocking cell and criterion, release the request and restore the source. The context layer must still support ordinary local scenes when streaming is excluded.

**15.4 — Evidence.** Log request times, readiness order, ownership counts and cancellation outcomes. Repeat Gate 6 under a second viewpoint and compare activation time, frame percentiles and memory after release.

A destination request distinguishes visual availability from collision and gameplay readiness. Contexts release only their own reservations. Local scenes remain usable without streaming.

**Verification.** Approach at 90 m/s, reverse, then relocate with a second camera active. Delay collision loading and cancel a request. Check that entry waits for readiness, failure restores the source and shared cells stay available until the last release.

### Gate 16 - Checkpoints and restoration

[Phase 16 implementation tasks](SCOPE.md#phase-16---checkpoints-and-restoration)

**16.1 — Checkpoint envelope.** Identify the checkpoint, owning context, scope, schema version and provider sections. Each section declares its provider ID, version, required flag and object-free payload. Validate provider availability and supported versions before applying changes. Fail closed on an unknown required provider. Preserve unrelated world keys and optional sections.

**16.2 — Resume state.** Store stable resource and step IDs, active branches, consumed join inputs, pending event filters and remaining time in the original clock domain. A project action declares a safe resume payload or a restart boundary. Reject a missing boundary before mutating the world. Never persist live nodes, callbacks, RIDs or task handles. Restore rule counters, edge history and remaining cooldowns without re-firing actions.

**16.3 — Restore order.** Validate and stage all sections, prepare destination scenes, rebind actors, apply scoped values and reconnect each wait once under a fresh run ID. On failure unwind providers and staged scenes in reverse order. After commit resynchronize simulation and hydration when present, then publish one restoration notification.

**16.4 — Evidence.** Record provider versions and outcomes, restored waits and the unchanged keys outside the checkpoint. Demonstrate one completion after loading a pending wait and no duplicate effects after two retries.

Named checkpoints restore scoped state, actor bindings and project data without resetting unrelated world progress. A running sequence needs an explicit resume point or a safe restart boundary.

**Verification.** Save during an event wait, reload and finish once. Restart a temporary activity twice while preserving unrelated world changes. Reject an invalid provider section without partial restoration.

### Gate 17 - Unified editor experience

[Phase 17 implementation tasks](SCOPE.md#phase-17---unified-editor-experience)

**17.1 — Entry points.** The dock presents create, open and recent-resource actions appropriate to the current build. Show why a selected resource needs an unavailable module. During scanning, report progress and preserve selection. An empty project must offer a valid first action.

**17.2 — Diagnostic format.** Share a stable diagnostic code, severity, resource path, optional step UUID, property or role, explanation and suggested repair across graph, Inspector and export. Selecting a diagnostic opens the nearest valid owner even if its target is missing. Revalidate after repair and undo.

**17.3 — Interaction.** Keyboard users can create, search, select, bind and cancel. Return focus to the initiating control after dismissal. Pair color and icons with text. Preserve the distinction between a warning that permits editing and an error that blocks strict export.

**17.4 — Evidence.** Give a first-time designer an empty project and a short goal. Observe creation, binding, play and repair of a deliberately broken reference. Record completion, elapsed time, help requests and blockers separately from automated keyboard and build checks.

The editor exposes relevant tools for each build, plain-language help, resource creation, cross-references and actionable validation. Errors lead to the affected node or property.

**Verification.** Have a first-time designer create, bind, run and repair a small scenario using editor help. Record time, mistakes and assistance. Repeat Gate 4 and the keyboard and Inspector checks.

### Gate 18 - Testing and debugging

[Phase 18 implementation tasks](SCOPE.md#phase-18---testing-and-debugging)

**18.1 — Test starting state.** A preset identifies a project scene and one starting location, context, objective or step. Include the required bindings, variable overrides and optional checkpoint. Reject an entry that skips required effects without explicit initial state. Run from an isolated profile with its own save location.

**18.2 — Debug session.** Use the existing debugger transport. Tag messages with session, run and step identity. A breakpoint pauses at a completed dispatch boundary with no outstanding worker wait. A step advances one eligible action and reports the other pending branches. Expose wait criteria, ownership and a bounded trace with dropped-entry counts. Allow a breakpoint on a rule decision before its actions run.

**18.3 — Cleanup.** Stop, disconnect and failed launch release test handles and discard temporary state. Ignore late packets from a previous run. Compile runtime controls only under `DEBUG_ENABLED`. Exclude presets and editor metadata from release packages.

**18.4 — Evidence.** Compare two runs using the same preset and inputs. Normalize transient IDs before comparing order. Verify source and player-save hashes, inspect the exported package and repeat Gate 5 on the release executable.

Designers can start from a location, context, objective or graph node using explicit initial state. Stepping and tracing expose active owners and waits. Stopping a test restores the editing session.

**Verification.** Run the same preset twice and compare initial state and execution order. Break at an event wait, inspect ownership, step, stop and verify the authored files and live save are unchanged. Confirm release builds exclude debug controls.

### Gate 19 - Integrated showcase

[Phase 19 implementation tasks](SCOPE.md#phase-19---integrated-showcase)

**19.1 — Deliverable.** Supply a single editable project with a persistent hub, two alternative authored routes, a streamed destination and a bounded scene. Keep the saved scenes and resources authoritative. Document which project scripts supply actions, conditions and input.

**19.2 — Observable scenario.** Both routes converge on a shared outcome. Enter a two-camera sequence, start a temporary activity and retry from a named checkpoint. Give the scenario a permanent completion flag and a temporary camera or clock override. On return, the flag survives reload and the override is gone.

**19.3 — Run matrix.** Exercise each route in editor and exported builds. Include normal completion, interrupted playback, skip, retry and delayed destination readiness. Record objective IDs, cue counts, restored owners and remaining reservations. Compare equivalent outcomes across builds while allowing route-specific events. Demonstrate a standalone world rule before and after the activity.

**19.4 — Evidence.** Retain the project revision, export preset, package digest, scenario traces and a regression ledger for Gates 1–18. Include the existing demos, reduced editor builds and applicable hardware workloads. Name any missing observation and its consequence for sign-off.

One original project demonstrates open exploration, alternate routes, directed scenes, fast travel, checkpoint recovery and persistent changes. Gameplay rules stay in project scripts.

**Verification.** Play both routes, interrupt a cinematic, retry an activity and return to exploration. Verify persistent changes survive reload and temporary state is released. Repeat on an exported build and record applicable regression gates.
