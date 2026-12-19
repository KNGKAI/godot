# Technical Review & Implementation Scope (v1.2): Modular 3D Sandbox Engine Framework

[Phase 9-19 plan](#4-implementation-plan-for-phases-9-19) | [Gate criteria](SPEC.md#7-planned-requirements-and-gates-9-19) | [Progress](STATUS.md)

Sections 1-3 preserve the audit and consolidated Phase 1-8 baseline. Section 4 describes proposed work, beginning with runtime reliability.

## 1. Cross-Reference Review: Draft v1.2 Specification vs. Local Codebase

We reviewed the updated Draft v1.2 specification ([SPEC.md](./SPEC.md)) against the **Godot Engine 4 Systems Capabilities Review** and the local C++ source tree.

### 1.1 Summary of Draft v1.2 Architectural Expansions
Compared to Draft v1.0, Draft v1.2 ([SPEC.md](./SPEC.md)) expands the framework from bounded 3D levels to **systemic open worlds and dense urban sandboxes** while overhauling **visual narrative authoring and schema-validated editor tooling**:

| v1.2 Expansion Area | Key Components Added / Upgraded | Verified Godot C++ Engine Primitives |
| :--- | :--- | :--- |
| **Schema Registry & Save Envelope v2 (`modules/sandbox_core`)** | `SandboxSchemaRegistry` `.tres` manifest + dynamic discovery merge; Schema v2 saves with `world_origin_64`, `streaming_cell_diffs`, and pre-save hydration flush. | `Resource`, `ProjectSettings`, `StreamPeerBuffer`, `JSON` (`core/io/resource_loader.h`). |
| **Spatial Partitioning, Per-LOD Streaming, HLOD, & Floating Origin (`modules/sandbox_streaming`)** | Opt-in `StreamingServer`, `WorldPartitionGrid` (Macro/Meso/Micro), 5-state async per-LOD loader, $\le 2.0\text{ ms}$ time-sliced activation (Jolt colliders first), dithered HLOD swapper, `OriginShifter` (`WorldPos64` / `REAL_T_IS_DOUBLE`). | `ResourceLoader::load_threaded_request` (`core/io/resource_loader.h`), `RS::instance_geometry_set_shader_parameter` (`servers/rendering/rendering_server.h`), `Node3D::reset_physics_interpolation` (`scene/3d/node_3d.h`). |
| **Simulation-to-Node Actor Hydration Bubble (`modules/sandbox_bubble`)** | Opt-in `HydrationBubble` (Tier 0 SoA $\leftrightarrow$ Tier 1 `MultiMesh` proxy ring $\leftrightarrow$ Tier 2 pooled `Node3D`), hysteresis ($R_{\text{in}} < R_{\text{out}}$), velocity-biased ellipsoid, `ActorNodePool`, `HydratableActor`, `HYDRATION_PIN`. | `RS::multimesh_set_buffer`, `RS::multimesh_set_visible_instances`, `RS::multimesh_instances_reset_physics_interpolation` (`servers/rendering/rendering_server.h`). |
| **Branching Mission & Sequence Graph Model (`modules/sandbox_narrative`)** | `MissionTransition` graph edges, `SequenceData` step DAG (sequential awaits, parallel forks, join barriers, conditional branches), `CondNot`, `ActionBranchCondition`, `_editor_graph_meta`. | `Tween::tween_await` (`scene/animation/tween.h`), standard `Animation` value and method tracks (`scene/resources/animation.h`). |
| **Visual Narrative `GraphEdit`, Schema Pickers, & HLOD Baker (`modules/sandbox_editor`)** | 5-tab `EditorDock`, `GraphEdit` + `GraphNode` + `GraphFrame` canvas with live `sandbox:narrative_trace` highlighting, `SandboxIdPickerProperty` (`EditorInspectorPlugin` + 3D viewport eyedropper), `EditorExportPlugin` metadata stripper & strict schema gate, offline HLOD baker. | `GraphEdit`, `GraphEdit::arrange_nodes`, `GraphEdit::set_connection_activity` (`scene/gui/graph_edit.h`), `GraphNode` (`scene/gui/graph_node.h`), `EditorInspectorPlugin`, `EditorProperty` (`editor/inspector/editor_inspector.h`), `EditorExportPlugin` (`editor/export/editor_export_plugin.h`). |

---

### 1.2 Critical Technical Findings & Implementation Constraints for Draft v1.2

The v1.0 audit included findings (baseline version `4.8.0-beta` vs `4.7.2`, `AnimationMixer::_update_caches()` node-resolution bypass, `AnimationTrackEdit` fixed `type_icons[9]` bounds, `WorldState` dual SoA layout, `sim_clock` spiral-of-death cap, and pre-handshake HTTP `403` validation on `SandboxDebugServer`). The animation patches have since been retired. Our codebase audit for **Draft v1.2** surfaced **5 new architectural constraints**:

> [!IMPORTANT]
> **Finding 7 (`sandbox_streaming`): Single-Subthread Scene Loading & True VRAM Unloading**
> 1. **ResourceLoader Thread Mode:** Because concurrent off-tree scene instantiation across multiple threads is unsafe due to shared global `Resource` mutation, `StreamingServer` must invoke `ResourceLoader::load_threaded_request(path, "", /*p_use_sub_threads=*/false, ResourceFormatLoader::CACHE_MODE_REUSE)` and perform `PackedScene::instantiate()` during the time-sliced `STAGED` $\rightarrow$ `ACTIVE_ATTACHED` main-thread phase.
> 2. **Strict Path-Only Manifests for VRAM Reclamation:** Godot's `ResourceCache` releases `Mesh` and `Texture2D` RIDs from `RenderingServer` only when the last `Ref<Resource>` drops to zero. `WorldPartitionManifest` and `WorldPartitionCell` must store strictly `String` paths (never cached `Ref<PackedScene>` properties on the manifest) and normalize/validate every path via `simplify_path()` to enforce `res://` prefixing and reject `..` or `user://` scripts (Security §5 & Gate #5).

> [!IMPORTANT]
> **Finding 8 (`sandbox_streaming` + `sandbox_bubble`): `MultiMesh` Physics Interpolation Reset on Origin Shift**
> When `OriginShifter` executes an atomic shift $-\Delta \vec{O}$ at the start of the physics tick (§3.8.5), calling `Node3D::reset_physics_interpolation()` on shifted scene nodes is necessary but not sufficient when `sandbox_bubble` is active: Tier 1 `MultiMesh` proxy instances are managed directly via `RenderingServer` RIDs without `Node3D` wrappers. `OriginShifter` must therefore also translate active Tier 1 `MultiMesh` buffers and invoke `RenderingServer::get_singleton()->multimesh_instances_reset_physics_interpolation(mm_rid)` so distant traffic and crowds do not streak across the frame during an origin shift.

> [!NOTE]
> **Finding 9** — Inspector property hints and 3D eyedropper
> 1. Apply the schema picker to hint-bearing properties of nodes and resources.
> 2. **3D Eyedropper Input Forwarding:** To pick a `SandboxActor` or `Marker3D` from the 3D Editor viewport in one click (§3.7.3), `SandboxEditorPlugin` calls `set_input_event_forwarding_always_enabled()` (`editor/plugins/editor_plugin.h`) and intercepts mouse clicks in `forward_3d_gui_input(Camera3D *, Ref<InputEvent>)` only while an eyedropper session is armed.

> [!CAUTION]
> **Finding 10 (`sandbox_editor`): `EditorExportPlugin::_customize_resource()` Must Duplicate Before Stripping `_editor_graph_meta`**
> In `editor/export/editor_export_plugin.h`, `_customize_resource(const Ref<Resource> &p_resource, const String &p_path)` passes the live `Resource` instance currently open in the Editor. Mutating `p_resource` in-place to strip `_editor_graph_meta` during an export would wipe the designer's in-memory node layout in the active Editor session. `SandboxExportPlugin::_customize_resource()` must call `p_resource->duplicate(false)`, clear `_editor_graph_meta` on the duplicate, and return the duplicate.

---

## 2. Updated Architecture & Component Dependency Graph (v1.2)

```mermaid
flowchart TD
    subgraph Tier1["Tier 1: Minimal Core Patches (main/, scene/, editor/)"]
        MainLoop["main/main.cpp\nSandboxClock + OriginShifter Physics-Start Hook"]
    end

    subgraph Tier2["Tier 2: Static Engine Modules (modules/)"]
        CoreMod["modules/sandbox_core/\nSandboxClock, WorldState (SoA), EventBus,\nCommandBus, SandboxSerializer (Schema v2),\nSandboxSchemaRegistry, SandboxDebugServer"]
        SimMod["modules/sandbox_sim/\nSimulationServer (RID_Owner + WorkerThreadPool),\nSimModule Resource, RingBuffer Rewind Snapshots"]
        StreamMod["modules/sandbox_streaming/ (Opt-In)\nStreamingServer, WorldPartitionGrid, Per-LOD Async Loader,\nTime-Sliced Activator, HLOD Swapper, OriginShifter"]
        BubbleMod["modules/sandbox_bubble/ (Opt-In)\nHydrationBubble, ActorNodePool, MultiMesh Proxy Ring,\nHydratableActor, HYDRATION_PIN & Pre-Save Flush"]
        NarrMod["modules/sandbox_narrative/\nSandboxActor, ActorRegistry, MissionRunner,\nSequenceDirector, MissionData/SequenceData DAG"]
    end

    subgraph Tier3["Tier 3: Editor tools"]
        EdMod["modules/sandbox_editor/ (#ifdef TOOLS_ENABLED)\nAdaptive SandboxEditorDock, GraphEdit Narrative Editor,\nSandboxIdPickerProperty (EditorInspectorPlugin + 3D Eyedropper),\nHLOD Baker, SandboxExportPlugin, EditorDebuggerPlugin"]
    end

    subgraph Tier4["Tier 4: Verification Gates & Host Harnesses"]
        CppTests["modules/sandbox_*/tests/\ndoctest Suites for Gates 1–8"]
        Harnesses["tests/sandbox_harnesses/\n1st-Person + RTS Domain Proof, 16x16km Streaming World,\n2,000-Agent Hydration District, 15-Node Graph Mission"]
    end

    MainLoop --> CoreMod
    SimMod --> CoreMod
    StreamMod --> CoreMod
    BubbleMod --> CoreMod
    BubbleMod --> SimMod
    BubbleMod --> StreamMod
    NarrMod --> CoreMod
    EdMod --> CoreMod
    EdMod -. optional .-> SimMod
    EdMod -. optional .-> StreamMod
    EdMod -. optional .-> NarrMod
    CppTests --> Tier2
    CppTests --> Tier3
    Harnesses --> Tier3
```

---

## 3. Rescoped 8-Phase Implementation Plan (Work Breakdown Structure)

### Current implementation map

The table identifies the code to maintain after consolidation. The historical checklist in STATUS.md records what originally shipped. Phases 3 and 6 now use the replacements below.

| Phase | Current implementation and boundary | Regression coverage |
| --- | --- | --- |
| 1. Core | `main/main.cpp` advances `sandbox_clock`. Core owns `world_state`, event and command routing, schemas and serialization. Preserve clock isolation and object-free deserialization. | Gates 1 and 5. Run `clock/` and `security/` plus core tests. |
| 2. Simulation | `simulation_server` schedules `sim_module` ticks and rewind. Preserve fixed structural sizes during parallel work, await every task, forbid nested waits and defer scene changes. | Gate 2. Use `test_simulation_server.h` and `threading/`. |
| 3. Narrative | `mission_runner` and `sequence_director` resolve actors, actions and conditions. Project callbacks and stock method/value tracks carry cues. | Gate 3. Run `test_domain_agnosticism.h` and both `domains/` hosts. |
| 4. Streaming | `world_partition_manifest`, `streaming_server`, `cell_residency` and `origin_shifter` manage validated project paths, activation and origin changes. | Gates 5 and 6. Test invalid paths, movement, unloading and shifts in `streaming/`. |
| 5. Hydration | `hydration_bubble`, `actor_node_pool` and `hydration_proxy_batch` manage representations, pre-save flush and restoration. Requires simulation and streaming. | Gate 7. Run `test_hydration_bubble.h` and `hydration/` with prewarmed pools. |
| 6. Modularity | Core owns `sandbox_runtime_debugger`. Keep editor dependencies conditional in `config.py`, registration, dock, Inspector, export and tests. | Gate 4. Follow the [module matrix](tests/sandbox_harnesses/modules/README.md) and restore the full build. |
| 7. Authoring | `sandbox_editor` owns the dock, graph, Inspector, debugger, conditional HLOD baker and strict export. Retain undo and source layout. | Gate 8. Exercise `narrative_editor/`, `editor_picker/`, `editor_bridge/` and baker tests. |
| 8. Integration | Run the tests-enabled editor and release probes separately. Associate each result with its build, workload and fixture version. | Gates 1–8. Distinguish current results from historical hardware measurements and retired fixtures. |

### Original work breakdown with consolidation changes

### Phase 1: `modules/sandbox_core` & Tier 1 `SandboxClock` Main-Loop Hook
Establishes the core singletons, multi-clock scheduler, SoA state storage, `SandboxSchemaRegistry`, command/event routing, Schema v2 hardened serialization, and local debug server.

* **Files to Create (`modules/sandbox_core/`):**
  * `config.py`, `SCsub`, `register_types.{h,cpp}`
  * `sandbox_clock.{h,cpp}` — Decoupled `sim_clock` (pause, `step(n)`, $0\times\text{–}100\times$ speed, per-frame spiral-of-death budget), `physics_clock`, and `narrative_ui_clock` (unscaled real time).
  * `world_state.{h,cpp}` — Dual SoA storage:
    1. **Named Scalar SoA Channel Bank:** `AHashMap<StringName, uint32_t>` mapping keys (`&"weather.rain_intensity"`) to dense typed `LocalVector` columns (`double`, `int64_t`, `uint8_t`, `String`) for zero-boxing worker-thread access and timeline interpolation.
    2. **Entity SoA Tables:** `RID`-indexed multi-column contiguous buffers with `lock_structure()` during parallel `WorkerThreadPool` execution and single-threaded `commit_structural_changes()` post-tick.
  * `sandbox_schema_registry.{h,cpp}` — `SandboxSchemaRegistry : public Resource` loaded from `GLOBAL_GET("sandbox/schema/registry_path")`:
    * Stores typed descriptors for **WorldState Keys** (`key`, `value_type`, `default_value`, `range_hint`, `deprecated`, `description`), **EventBus Events** (`event_id`, `payload_schema`, `deprecated`, `description`), and **Actor / Tag / Archetype Catalogs**.
    * Implements `merge_dynamic_discovery()` (merges `SimModule::get_declared_schema()` and active scene `SandboxActor` / `Marker3D` IDs in editor builds) and `validate_reference(category, id, expected_type)`.
  * `event_bus.{h,cpp}` — Typed pub-sub router with thread-aware `emit()` (automatically routes off-main-thread calls into the mutex-guarded `dispatch_deferred` ring buffer), main-thread `flush_deferred()`, and inspection history ring buffer.
  * `command_bus.{h,cpp}` — Permission-tiered (`GUEST`, `USER`, `ADMIN`, `DEV` guarded by `#ifdef DEBUG_ENABLED`), type-checked command router with rate-limiting, 512-byte buffer cap, autocomplete metadata, and audit log.
  * `sandbox_serializer.{h,cpp}` — **Schema Envelope v2** (`.sbsav` binary via `StreamPeerBuffer` and `.json` structured text):
    * Enforces `allow_objects = false` across all deserializers; bans `ResourceLoader`/`ResourceSaver` for save files.
    * Serializes `schema_version = 2`, `world_origin_64`, `world_state`, `sim_modules` primitive blobs, `streaming_cell_diffs` sparse bitmasks, and `missions` progress.
    * Invokes `HydrationBubble::flush_active_actors_to_soa()` prior to saving so snapshots are independent of which actors are currently hydrated.
  * `sandbox_debug_server.{h,cpp}` — `#ifdef DEBUG_ENABLED` local `127.0.0.1` `TCPServer` inspecting raw HTTP upgrade requests for `Host` (blocking `0.0.0.0/8`), `Origin` allowlist, and per-session `CryptoCore::RandomGenerator` Bearer token before upgrading; terminates unauthorized handshakes with `HTTP/1.1 403 Forbidden`.
* **Tier 1 Patch (`main/main.cpp`):**
  * Hook `OriginShifter::check_and_shift()` at the start of the physics tick (prior to `iteration_prepare()`).
  * Hook `SandboxClock::advance(process_step)` to drive `SimulationServer::step(sim_delta)`, followed by main-thread `EventBus::flush_deferred()`, `HydrationBubble::update()`, and `StreamingServer::update()`.

---

### Phase 2: `modules/sandbox_sim` (`SimulationServer`, `SimModule`, & Rewind Ring Buffer)
Implements the multi-threaded simulation server and deterministic rewind snapshots.

* **Files to Create (`modules/sandbox_sim/`):**
  * `config.py`, `SCsub`, `register_types.{h,cpp}`
  * `sim_module.{h,cpp}` — Abstract `SimModule : public Resource` (`module_id`, `tick_rate_hz`, `priority`, `thread_safe_tick`, `on_init`, `on_tick`, `on_snapshot_write`, `on_snapshot_read`, optional `get_declared_schema()`).
  * `simulation_server.{h,cpp}` — Thread-safe `RID_Alloc<SimModuleInstance, true>` and `RID_Alloc<SimAgentSoA, true>`:
    * Dispatches `thread_safe_tick == true` modules across `WorkerThreadPool` by priority bucket; awaits every `TaskID`/`GroupID` before exiting the bucket (Invariant #1); forbids nested waits via `thread_local` guard (Invariant #2); locks SoA container sizing during parallel ticks (Invariant #3); flushes deferred events on the main thread (Invariant #4).
    * Built-in contiguous **Agent SoA Table** (`pos64`, `vel`, `rot`, `archetype_id`, `state_flags`, `health`, `hydration_tier`, `pin_mask`, `custom_blob`) shared with `HydrationBubble` for high-throughput traffic/crowd simulation.
    * Ring buffer of compressed `.sbsav` snapshots every $N$ ticks; `sim.rewind <ticks>` restores `WorldState` + `SimModule` blobs, triggers `HydrationBubble::resync_active_actors_from_soa()`, and emits `&"world_state_restored"`.

---

### Phase 3 — Narrative and stock animation
Use project-owned method and value tracks for actor actions, events and state interpolation.

* **Files to Create (`modules/sandbox_narrative/`):**
  * `config.py`, `SCsub`, `register_types.{h,cpp}`
  * `sandbox_actor.{h,cpp}` & `actor_registry.{h,cpp}` — `SandboxActor : public Node` (`actor_id`, `tags`, `control_lock_requested`, `teleport_requested`, `action_requested`), auto-registering with `ActorRegistry`.
  * `sandbox_condition.{h,cpp}` — `SandboxCondition : public Resource` (`evaluate()`) + built-ins: `CondStateEquals`, `CondStateRange`, `CondEventFired`, `CondAll`, `CondAny`, `CondNot` (using schema picker property hints).
  * `sequence_action.{h,cpp}`, `sequence_data.{h,cpp}`, & `sequence_director.{h,cpp}`:
    * `SequenceStep` / `SequenceAction` (`step_uuid`, `wait_for_completion`, `next_steps: PackedStringArray`, `branch_true_steps`, `branch_false_steps`).
    * Built-in actions: `ActionPlayAnimation`, `ActionSetState`, `ActionEmitEvent`, `ActionRunCommand`, `ActionLockActor`, `ActionBranchCondition`, `ActionWaitEvent`, `ActionBlendCamera`.
    * `SequenceData : public Resource` holding `sequence_id`, `entry_step_uuid`, `steps: TypedArray<SequenceAction>`, and `_editor_graph_meta: Dictionary`.
    * `SequenceDirector : public Node` executing the step DAG across sequential awaits, parallel forks, join barriers, and conditional branches using `SandboxClock` narrative delta and `Tween::tween_await()`, streaming live step states over `EngineDebugger` (`sandbox:narrative_trace`).
  * `mission_data.{h,cpp}` & `mission_runner.{h,cpp}`:
    * `ObjectiveData : public Resource` (`objective_id`, `title`, `required`, `complete_condition`, `fail_condition`).
    * `MissionTransition : public Resource` (`from_objective_id`, `to_objective_id`, `on_fail: bool`, `condition: Ref<SandboxCondition>`).
    * `MissionData : public Resource` (`mission_id`, `objectives`, `transitions`, `on_start_sequence`, `on_complete_sequence`, `_editor_graph_meta: Dictionary`).
    * `MissionRunner` singleton evaluating active mission DAGs on `EventBus` / `WorldState` updates and emitting `sandbox:narrative_trace` debugger packets.

---

### Phase 4: `modules/sandbox_streaming` (Opt-In Spatial Partitioning, Per-LOD Async Loader, HLOD, & `OriginShifter`)
Implements open-world streaming, VRAM reclamation, time-sliced activation, HLOD cross-fading, and floating-origin coordinate management.

* **Files to Create (`modules/sandbox_streaming/`):**
  * `config.py`, `SCsub`, `register_types.{h,cpp}`
  * `world_partition_manifest.{h,cpp}` — `WorldPartitionLayer` (Macro $512\text{ m}$, Meso $128\text{ m}$, Micro $32\text{ m}$, `load_radius`, `evict_radius`) and `WorldPartitionCell` (`cell_id`, `layer`, `grid_coords`, `hlod_impostor_path`, `mid_mesh_path`, `high_scene_path`, `collision_bundle_path`).
    * Strictly validates all paths on registration: must normalize to `res://` with no `..`, `user://`, or script extensions (returns `ERR_INVALID_DATA` on violation).
  * `streaming_invoker.{h,cpp}` — `StreamingInvoker : public Node3D` tracking smoothed velocity $\vec{v}$ and lookahead horizon $\Delta t_{\text{lookahead}}$ ($2.0\text{ s}\text{–}4.0\text{ s}$).
  * `streaming_server.{h,cpp}` — Opt-in singleton (`set_enabled(bool)`):
    * Evaluates active invokers + cutscene pins against `WorldPartitionGrid`.
    * Manages the 5-state per-cell machine: `UNLOADED` $\leftrightarrow$ `LOADING_ASYNC` $\leftrightarrow$ `STAGED` $\leftrightarrow$ `ACTIVE_ATTACHED` $\leftrightarrow$ `EVICTING`.
    * Schedules async loads via `ResourceLoader::load_threaded_request(..., false)` ordered by the priority formula:
      $$\text{Priority} = w_1 \cdot \frac{1}{\max(d, 1.0)} + w_2 \cdot \max(0, \hat{f} \cdot \hat{d}_{\text{cell}}) + w_3 \cdot \text{PinWeight}$$
    * **Time-Sliced Main-Thread Activator ($B_{\text{stream}} \le 2.0\text{ ms}$):** Unpacks `STAGED` cells across frames within `budget_usec`: (1) Jolt static collision shapes first, (2) visual `Node3D` sub-batches, (3) dithered HLOD cross-fade (`hlod_fade` instance shader parameter over $0.2\text{ s}\text{–}0.35\text{ s}$), (4) emits `&"stream_cell_activated"`.
    * **True RAM/VRAM Eviction:** Detaches cell nodes, frees Jolt bodies, drops all `Ref<Resource>` handles so `RenderingServer` frees mesh/texture RIDs, and records sparse cell diffs (`streaming_cell_diffs` bitmasks for destroyed/mutated props).
    * Registers `CommandBus` commands: `stream.stats`, `stream.budget`, `stream.pin`, `stream.unpin`, `stream.hlod_force`.
  * `origin_shifter.{h,cpp}` — `OriginShifter` singleton:
    * Stores 64-bit authoritative `WorldPos64` (`Vector3i` $512\text{ m}$ sector + `Vector3` local offset, or `double[3]`).
    * When compiled with `precision=single` (`#ifndef REAL_T_IS_DOUBLE`) and the primary invoker drifts beyond $R_{\text{shift}}$ ($2048\text{ m}$), executes an atomic grid-snapped shift $-\Delta \vec{O}$ at the start of the physics tick: translates registered root `Node3D`s, active streamed cells, and `HydrationBubble` Tier 1/2 entities, calls `reset_physics_interpolation()` on all shifted `Node3D`s and `RS::multimesh_instances_reset_physics_interpolation()` on Tier 1 `MultiMesh` RIDs, and emits `&"origin_shifted"`.
    * Automatically acts as a no-op pass-through when compiled with `precision=double` (`#ifdef REAL_T_IS_DOUBLE`).

---

### Phase 5: `modules/sandbox_bubble` (Opt-In Simulation-to-Node Actor Hydration Bubble)
Bridges `SimulationServer` SoA agents with pooled `SceneTree` actors and `MultiMesh` GPU proxies.

* **Files to Create (`modules/sandbox_bubble/`):**
  * `config.py`, `SCsub`, `register_types.{h,cpp}`
  * `hydratable_actor.{h,cpp}` — `HydratableActor : public Node` (`archetype_id`, `hydrate_radius = 140.0`, `dehydrate_radius = 165.0`, `bound_rid`, signals `hydrated(rid, initial_state)` and `dehydrating(rid, out_state)`, `set_pinned(pinned, reason)`).
  * `actor_node_pool.{h,cpp}` — `ActorNodePool`:
    * Pre-warms configurable counts of inactive `Node3D` prefabs per `archetype_id` at startup (`PROCESS_MODE_DISABLED`, hidden, detached from Jolt space).
    * Zero runtime `instantiate()` or `queue_free()` calls during steady-state traversal; supports configurable pool-exhaustion overflow policy (`KEEP_TIER1_PROXY` vs. `RECYCLE_FARTHEST_UNPINNED`).
  * `hydration_bubble.{h,cpp}` — Opt-in `HydrationBubble` singleton:
    * Evaluates agent distances against velocity-biased invoker ellipsoids with hysteresis ($R_{\text{in}} < R_{\text{out}}$).
    * **Tier 0 (Abstract SoA, $d > R_{\text{proxy}}$):** Pure C++ SoA struct ticked in `SimulationServer`.
    * **Tier 1 (Batched Proxy Ring, $R_{\text{out}} < d \le R_{\text{proxy}}$):** Packs local 32-bit transforms into per-archetype float buffers and uploads directly via `RenderingServer::get_singleton()->multimesh_set_buffer()` and `multimesh_set_visible_instances()`.
    * **Tier 2 (Hydrated Live Actor, $d \le R_{\text{in}}$):** Time-sliced main-thread hydration/dehydration budget (max $4$ hydrations and $6$ dehydrations or $\le 1.5\text{ ms}$/frame); claims/returns `ActorNodePool` nodes, calls `reset_physics_interpolation()`, performs lossless SoA state round-trip (transform, velocity, health, damage, custom byte blob), and respects `HYDRATION_PIN`.
    * Implements `flush_active_actors_to_soa()` (for pre-save snapshot flush) and `resync_active_actors_from_soa()` (for `sim.rewind` and save loading).
    * Registers `CommandBus` commands: `bubble.stats`, `bubble.radius`, `bubble.pin`, `bubble.unpin`.

---

### Phase 6 — Modular builds (replaces retired terminal work)
The debugger lives in core. Narrative, simulation and streaming depend on core. Hydration needs simulation agent data and streaming invokers. The editor depends on core and conditionally exposes the other services.
---

### Phase 7: `modules/sandbox_editor` (Adaptive `EditorDock`, `GraphEdit` Narrative Canvas, Schema ID Pickers, HLOD Baker, & Export Plugin)
Implements the complete visual authoring, schema validation, baking, and live debugging suite.

* **Files to Create (`modules/sandbox_editor/`):**
  * `config.py`, `SCsub`, `register_types.{h,cpp}`
  * `sandbox_editor_dock.{h,cpp}` — `SandboxEditorDock : public EditorDock` hosting 5 tabs:
    1. **Asset Browser Tab:** Scans `res://` for `SimModule`, `MissionData`, `SequenceData`, `SandboxSchemaRegistry`, and `WorldPartitionManifest` `.tres` assets.
    2. **Narrative Flow Graph Tab (`sandbox_narrative_graph_editor.{h,cpp}`):**
       * Native `GraphEdit` canvas directly bound to the inspected `MissionData` or `SequenceData` `.tres` resource.
       * Enforces typed ports via `add_valid_connection_type()`: Port `0` (Execution Flow — White/Blue), Port `1` (Condition Logic — Amber), Port `2` (Sequence Reference — Purple).
       * Custom `GraphNode`s: `MissionEntryNode`, `ObjectiveNode`, `ConditionNode`, `CombinatorNode` (`ALL`/`ANY`/`NOT`), auto-discovered `SequenceActionNode`s (solid blocking wire vs. dashed parallel wire), `WaitEventNode`, `BranchNode`, and `CommentFrameNode` (`GraphFrame`).
       * Full `EditorUndoRedoManager` integration, deterministic `_editor_graph_meta` layout dictionary sorted by UUID, **Auto-Arrange (Layered DAG)** button (`GraphEdit::arrange_nodes()`), and live runtime execution highlighting (`green` active, `amber` awaiting, `cyan` completed, `red` failed) driven by `sandbox:narrative_trace`.
    3. **Live WorldState & Streaming Inspector Tab:** Displays real-time SoA variables, active missions, `SimModule` tick timings (`usec/tick`), loaded cell heatmaps, VRAM residency, and `HydrationBubble` Tier 0/1/2 counts.
    4. **HLOD Baker Utility Tab (`sandbox_hlod_baker.{h,cpp}`):** Uses **Option A (Combined 3D Proxy Mesh + Texture Atlas)**: partitions tagged static scene geometry into `WorldPartitionCell` `.scn` bundles and merges static cell geometry on the CPU via `SurfaceTool` / `ArrayMesh` paired with a rect-packed `Image` albedo/normal/ORM texture atlas (reducing per-cell static draw calls to 1 without requiring 2D billboard impostor snapshot passes).
    5. **Command Console Tab:** Interactive CLI with `CommandBus` autocomplete executing commands over `sandbox:cmd`.
  * `sandbox_inspector_plugin.{h,cpp}` — `SandboxInspectorPlugin : public EditorInspectorPlugin` & `SandboxIdPickerProperty : public EditorProperty`:
    * Intercepts schema hints on node and resource properties.
    * Renders searchable fuzzy dropdown (`PopupPanel` + `LineEdit` + namespace-grouped `Tree` with `Variant.Type` badges and tooltips), inline validation badges (missing key, `deprecated`, or type mismatch), **"Add to Schema Registry"** button in Permissive mode, and inline **Pick from 3D Scene (Eyedropper)** + **Focus in 3D Viewport** buttons for actor/marker IDs.
  * `sandbox_export_plugin.{h,cpp}` — `SandboxExportPlugin : public EditorExportPlugin`:
    * In `_customize_resource()`, duplicates `MissionData` and `SequenceData` resources and strips `_editor_graph_meta` on release exports.
    * In `_export_begin()`, when `GLOBAL_GET("sandbox/schema/strict_mode")` is enabled, audits all `MissionData` and `SequenceData` `.tres` files against `SandboxSchemaRegistry` and aborts export if broken references exist.
  * `sandbox_editor_debugger.{h,cpp}` — `SandboxEditorDebuggerPlugin : public EditorDebuggerPlugin` paired with runtime `EngineDebugger` capture (`sandbox:cmd`, `sandbox:telemetry`, `sandbox:narrative_trace`).
  * `sandbox_editor_plugin.{h,cpp}` — Registers the 5-tab `EditorDock`, `SandboxInspectorPlugin`, `SandboxExportPlugin`, `SandboxEditorDebuggerPlugin`, and 3D viewport eyedropper input forwarding.

---

### Phase 8: Verification Gates & Test Harnesses (All 8 Acceptance Criteria in §6)
Implements automated C++ `doctest` suites under `modules/sandbox_*/tests/` and test harness scenes verifying all 8 gates:

| Gate | Verification Target | Automated Test Suite & Acceptance Criteria Checked |
| :--- | :--- | :--- |
| **Gate 1** | **Multi-Clock Isolation Test** | `modules/sandbox_core/tests/test_sandbox_clock.h`: `sim_clock` at $50\times$ and $0\times$ (paused); verifies Jolt 60 Hz stability, audio playback scale $1.0$, and LineEdit input latency $< 16.6\text{ ms}$. |
| **Gate 2** | **Thread Safety & Leak Audit** | `modules/sandbox_sim/tests/test_simulation_server.h`: $10,000$ consecutive `SimulationServer` ticks across $8$ concurrent `SimModule`s on `WorkerThreadPool` with zero data races, zero `ERR_BUSY` aborts, and zero leaked task handles. |
| **Gate 3** | **Domain agnosticism** | Run shared missions with stock value and method tracks in two hosts. |
| **Gate 4** | **Modular builds** | Check core-only editor, narrative editor and full editor configurations. |
| **Gate 5** | **Security Verification** | `modules/sandbox_core/tests/test_sandbox_security.h`: Rejects crafted `Object`-payload save files (`ERR_INVALID_DATA`); rejects `WorldPartitionManifest` paths with `../` or `user://` scripts; terminates unauthenticated/mismatched-`Origin` WebSocket handshakes with HTTP `403 Forbidden`; verifies `#ifndef DEBUG_ENABLED` strips debug sockets and `DEV` commands. |
| **Gate 6** | **High-Speed Open-World Streaming & Floating Origin Gate** | `modules/sandbox_streaming/tests/test_streaming_server.h`: Traverses a $16\text{ km} \times 16\text{ km}$ partitioned world at $90\text{ m/s}$ across $\ge 4$ `OriginShifter` thresholds ($R_{\text{shift}} = 2048\text{ m}$); verifies activation $\le 2.0\text{ ms/frame}$, VRAM reclamation on cell eviction, gapless HLOD cross-fades, and `reset_physics_interpolation()` on origin shifts. |
| **Gate 7** | **Hydration Bubble SoA-to-Node Stress Gate** | `modules/sandbox_bubble/tests/test_hydration_bubble.h`: Simulates $2,000$ SoA agents while moving an invoker through a dense district; verifies $100\%$ `ActorNodePool` reuse (zero runtime `instantiate()`/`queue_free()`), zero $R_{\text{in}}/R_{\text{out}}$ boundary oscillation, intact state round-trip (damage, health, velocity, `HYDRATION_PIN`) across $500$ cycles, and lossless save/load after pre-save hydration flush. |
| **Gate 8** | **Visual Authoring & Schema Validation Gate** | `modules/sandbox_editor/tests/test_sandbox_editor.h`: Authors a $15$-node branching `MissionData` + `SequenceData` graph via `GraphEdit` (`CondAll`/`CondAny`/`CondNot`, parallel `SequenceAction` forks, fail transitions); verifies `EditorUndoRedoManager` rollback, `_editor_graph_meta` stripping on release export, live `sandbox:narrative_trace` highlighting, `SandboxIdPickerProperty` fuzzy search/badges, strict-mode export gate failure on broken keys, and 3D eyedropper picking. |

## 4. Implementation plan for Phases 9-19

Phase numbers give the recommended delivery order. Dependencies identify the earlier work each phase uses. Keep optional services behind build guards. Start with the corresponding [acceptance criteria](SPEC.md#7-planned-requirements-and-gates-9-19). At phase close, rebuild the tests-enabled editor, run headless doctest and the phase-specific checks, and record the configuration, results and outstanding gaps in [STATUS.md](STATUS.md).

### Implementation conventions

- File stems refer to the corresponding `.h` and `.cpp` files under `modules/sandbox_<owner>/`. Names for new resources, tests and fixtures are proposals. Register new exposed types in the owning module’s `register_types.cpp` and document script-facing APIs.
- Put doctest cases in the owning module’s `tests/` directory. Harness paths are relative to `tests/sandbox_harnesses/`. Keep test-only code and fixtures out of release packages.
- Each numbered item is a separately reviewable change. Pair behavior changes with regression tests. The final item collects phase-level evidence. Link the evidence in STATUS.md before changing the corresponding gate result.
- Run `scons platform=windows target=editor arch=x86_64 tests=yes` and `.\bin\godot.windows.editor.x86_64.exe --headless --test` at each phase close. Record any SDK-related build overrides. Repeat Gate 4 when changing dependencies or registration and Gate 5 when changing debug, persistence or export boundaries.
- Parallel work is possible after Phase 11. Phase 13 can proceed alongside Phase 12. Phase 15 can start after Phase 12 while sequence preview work continues. Phase 16 uses the Phase 13 action lifecycle for resumable project actions.

### Phase 9 - Runtime reliability

**Owner** Core and narrative

**Prerequisites** Baseline

**Exit check** [Gate 9](SPEC.md#gate-9---runtime-reliability)

Split the work into independent narrative and persistence changes. Land the reproducing tests with each fix.

- [ ] **9.1** Give each run of `SequenceDirector` a unique ID. In `sandbox_actor` and `actor_registry`, record lock owners, preserve an outer lock and reject duplicate live IDs. Route stop, failure, replacement and tree exit through one idempotent cleanup path in `mission_runner` and `sequence_director`.
- [ ] **9.2** In `sequence_action`, observe actual `AnimationPlayer` completion. Disconnect on interruption. Report missing targets and require an explicit exit for looping clips. Replace the redundant camera timer with a host completion callback or an explicit duration.
- [ ] **9.3** Filter event waits by optional source and run ID. Expose separate timeout and failure outcomes. Distinguish an all-input parallel join from convergence of exclusive branches. Validate ambiguous legacy graphs in `sequence_data` and the graph editor before playback.
- [ ] **9.4** In `sandbox_serializer`, validate every section before applying any, stage replacements beside the destination, check write and rename errors, and restore prior state on apply failure. Test existing `4.7.2-sandbox` saves before changing how the producer version is written. Keep schema versioning independent.
- [ ] **9.5** **Verify.** Add `test_sequence_lifecycle.h` and `test_save_atomicity.h`. Cover nested locks, late signals, two same-name waits, exclusive joins, damaged final sections, unsupported extensions and injected write failures. Compare state and file bytes before and after rejection.

**Handoff.** Phases 10, 11 and 13 reuse execution identity and cleanup. Phase 16 extends the validated save transaction.

### Phase 10 - Event expansion and rule engine

**Owner** Core event delivery, optional narrative runtime and editor

**Prerequisites** 9

**Exit check** [Gate 10](SPEC.md#gate-10---event-expansion-and-rule-engine)

Deliver an independent event-condition-action workflow inside the existing modules. Projects define domain events and responses. Preserve the existing mission evaluation path.

- [ ] **10.1** Extend `event_bus` and `world_state` with compatible source and cause metadata, deferred delivery and committed key-change notifications. Cover reentrant publication and unchanged writes in core tests.
- [ ] **10.2** Add `sandbox_rule`, `sandbox_rule_set` and `rule_engine` in `sandbox_narrative`. Register script-facing resources and owner-scoped instances. Reuse conditions, action dispatch and Phase 9 cancellation without constructing a mission.
- [ ] **10.3** Index triggers, implement edge and interval policies, track per-entity eligibility and resolve priority groups deterministically. Bound chained reactions and retain decision reasons for inspection.
- [ ] **10.4** Add a conditional Rules view to `sandbox_editor_dock`. Integrate schema hints, undo, validation, dry runs and debug traces. Extend `sandbox_export_plugin` to audit rule references and strip editor metadata. Update the module probe for the additional tab and resource types.
- [ ] **10.5** **Verify.** Add `test_rule_engine.h` and a `rules/` host. Test standalone operation, payload filters, competing rules, cooldowns, recursion limits, teardown, dry runs and editor round trips. Run core-only, narrative and full editor checks.

**Handoff.** Phase 11 binds owners to context lifetimes. Phase 13 exposes project-defined triggers and asynchronous actions. Phase 16 persists rule state. Phase 18 adds rule breakpoints.

### Phase 11 - Gameplay contexts

**Owner** Narrative with project callbacks

**Prerequisites** 9, 10

**Exit check** [Gate 11](SPEC.md#gate-11---gameplay-contexts)

First support a local scene with simulation and streaming disabled.

- [ ] **11.1** Add `gameplay_context` for authored scene references, required bindings, clock overrides and entry/exit sequences. Keep runtime handles, parent state and ownership in a separate `context_director` instance. Register context-owned rule sets on activation and release them on exit.
- [ ] **11.2** Implement push, replace, pop, restart and cancel. Resolve dependencies before activation. Stage replacement while the previous context remains recoverable. Serialize competing transitions and ignore callbacks from obsolete runs.
- [ ] **11.3** Acquire host input and camera ownership through callbacks. Track only the changes the context makes. On failure or exit, release in reverse order and restore the parent’s previous clock, camera and scene configuration.
- [ ] **11.4** **Verify.** Add `test_context_director.h` and a `contexts/` host. Inject failure before and after acquisition, cancel during entry and exit, and restart twice. Compare parent state and signal counts with a clean run in narrative-only and full builds.

**Handoff.** Expose a context ID, lifecycle notifications and a readiness callback for later bindings, streaming and tracing.

### Phase 12 - Visual scene authoring

**Owner** Narrative bindings and editor viewport

**Prerequisites** 11

**Exit check** [Gate 12](SPEC.md#gate-12---visual-scene-authoring)

Use ordinary Godot scene nodes and keep visual editing local to the edited scene.

- [ ] **12.1** Add `scene_binding` resources with stable role IDs and scene-relative paths. Resolve paths against each instantiated scene root. Validate node class, missing targets and duplicate roles without writing instance IDs into resources.
- [ ] **12.2** Extend `sandbox_editor_plugin` and `sandbox_inspector_plugin` to pick markers, volumes, paths and cameras. Support drag-and-drop, graph-to-scene framing and reverse lookup from a node to referencing steps.
- [ ] **12.3** Draw selectable overlays and expose named layer visibility. Keep temporary isolation separate from saved activation. Group binding, rename and layer changes into undoable operations and restore visibility on scene switch.
- [ ] **12.4** **Verify.** Extend `editor_picker/` and `test_sandbox_editor_schema.h`. Instance one reusable scene twice, bind both, rename and delete targets, undo/redo, reopen and compare saved resources. Verify isolation leaves the source scene untouched.

**Handoff.** Share the same binding resolver and diagnostic locations with the graph, preview and checkpoint code.

### Phase 13 - Project extensibility

**Owner** Narrative and editor

**Prerequisites** 9, 11

**Exit check** [Gate 13](SPEC.md#gate-13---project-extensibility)

Keep existing synchronous script actions and conditions working unchanged.

- [ ] **13.1** Extend `sequence_action` with an optional per-invocation completion handle. Keep `_execute` as the synchronous fallback and `_evaluate` as the condition hook. Never store mutable execution data on a shared resource.
- [ ] **13.2** Route success, failure and cancellation back to the originating run once. Invalidate expired handles and deliver scene callbacks on the main thread. Define opt-in preview behavior with cleanup. Allow project triggers to publish through the same bounded rule queue.
- [ ] **13.3** Extend script discovery in `sandbox_narrative_graph_editor` with searchable labels, categories, icon fallback and typed ports. Reuse Inspector hints and strict export validation for declared references. Surface unavailable scripts without discarding their serialized values.
- [ ] **13.4** **Verify.** Add a script-only fixture to `narrative_editor/` and runtime cases to `test_sequence_lifecycle.h`. Load an old synchronous action, run two instances of one async resource, cancel one and deliver its callback late. Verify port mismatch feedback and save/reopen behavior.

**Handoff.** Phase 14 consumes preview callbacks. Phase 17 reuses validation messages and metadata.

### Phase 14 - Sequence and cinematic authoring

**Owner** Narrative and editor

**Prerequisites** 11–13

**Exit check** [Gate 14](SPEC.md#gate-14---sequence-and-cinematic-authoring)

Use standard animation resources, the existing animation editor and project-owned method callbacks.

- [ ] **14.1** Add a sequence preview controller to `sandbox_editor`. Open a selected graph step at its clip and time. Resolve actor and camera roles through Phase 12 and visualize audio, event markers and nested sequence ranges. Detect recursive references.
- [ ] **14.2** Sample value and transform tracks against a disposable preview scene. Suppress method calls, command dispatch and persistent writes during seek. Run only explicitly previewable script actions. Restore camera, audio and selection on stop, undo, scene close or error.
- [ ] **14.3** Define runtime skip behavior separately from preview. Apply declared end state once, stop outstanding playback and return control through Phase 11. Normal playback retains ordered event delivery.
- [ ] **14.4** **Verify.** Add `sequence_preview/` with two cameras, an audio cue, a nested clip and a counter action. Start mid-clip, scrub backward, rebind, cancel and skip. Compare source hashes, world variables, event counts and camera ownership with normal playback.

**Handoff.** Provide a reusable preview session and restoration checks for scenario testing.

### Phase 15 - Streaming and scene coordination

**Owner** Streaming with an optional context adapter

**Prerequisites** 11, 12

**Exit check** [Gate 15](SPEC.md#gate-15---streaming-and-scene-coordination)

Preserve the local-scene path when streaming is absent.

- [ ] **15.1** Add a `region_request` handle in `sandbox_streaming` for required cells, readiness level, owner, timeout and cancellation. In `streaming_server`, retain per-owner references alongside explicit pins so releasing one request cannot evict another owner’s cells.
- [ ] **15.2** In `cell_residency`, distinguish visible content, active collision and project readiness. Finish on the main thread after activation. Reprioritize pending work on reversal and discard stale completions across relocation or origin shifts.
- [ ] **15.3** Connect the Phase 11 readiness callback through an optional adapter. Retain the source scene until destination activation succeeds. Release reservations on timeout, cancellation or failed handoff and expose blocked cells in debug telemetry.
- [ ] **15.4** **Verify.** Extend `test_streaming_server.h`, `test_cell_residency.h` and `streaming/`. Use delayed collision, overlapping cameras, a reversal at 90 m/s, teleport and an origin shift. Record readiness order, leaked reservations and Gate 6 frame and memory measurements.

**Handoff.** Phase 16 waits for this readiness contract before rebinding restored actors.

### Phase 16 - Checkpoints and restoration

**Owner** Core persistence with optional subsystem providers

**Prerequisites** 9, 10, 11, 13, 15

**Exit check** [Gate 16](SPEC.md#gate-16---checkpoints-and-restoration)

Separate named context checkpoints from whole-world saves and simulation rewind.

- [ ] **16.1** Extend `sandbox_serializer` with registered, versioned providers for capture, validation, staged apply and rollback. Store context identity and declared state ownership. Reject unsupported required sections before mutation. Keep objects disabled when decoding. Restore rule eligibility, edge history and remaining cooldowns without replaying past events.
- [ ] **16.2** Update `mission_runner` and `sequence_director` to persist stable step IDs, active branches, pending waits and elapsed time. Actions without safe resume support declare a restart boundary. Never serialize live callbacks, object IDs or task handles.
- [ ] **16.3** Validate first, prepare destination scenes, resolve actors, apply scoped changes and reconnect waits once. Resynchronize optional simulation and hydration after commit. Roll back prepared scenes and data together on any failure.
- [ ] **16.4** **Verify.** Add `checkpoints/` and extend `test_save_atomicity.h`. Save during an event wait, reload, complete once, retry twice and verify unrelated progress. Inject provider and binding failures. Exercise old saves and both local and streamed destinations.

**Handoff.** Expose repeatable starting snapshots for Phase 18 without accessing player save slots.

### Phase 17 - Unified editor experience

**Owner** Editor

**Prerequisites** 12–14, 16

**Exit check** [Gate 17](SPEC.md#gate-17---unified-editor-experience)

Design the shortest path from an empty scene to a tested scenario.

- [ ] **17.1** Update `sandbox_editor_dock` to show available creation actions, a clear empty state, recent resources and contextual help. Preserve the core-only workflow. Explain missing optional capabilities and hide unusable controls.
- [ ] **17.2** Unify graph, Inspector and export diagnostics around resource path, step ID, property, severity and suggested repair. Route selection to the offending graph node or scene target. Keep strict export and interactive validation consistent.
- [ ] **17.3** Add keyboard navigation, focus restoration and text descriptions for status indicators. Cover scanning, missing dependencies, partial bindings, successful repair and undo. Document the workflow with one authored example.
- [ ] **17.4** **Verify.** Extend `modules/`, `editor_picker/` and `narrative_editor/` probes. Have a first-time designer create, bind, run and repair a scenario without source edits. Record time, help requests, errors and unresolved obstacles separately from automation results.

**Handoff.** Phase 18 reuses the selected resource and diagnostic navigation for launch and breakpoint controls.

### Phase 18 - Testing and debugging

**Owner** Core debugger, narrative and editor

**Prerequisites** 10, 11, 16, 17

**Exit check** [Gate 18](SPEC.md#gate-18---testing-and-debugging)

Use the existing editor debugger transport and isolate every test run.

- [ ] **18.1** Add editor test presets for a scene location, context, mission objective or graph step. Validate prerequisites and require an explicit starting state when earlier actions have side effects. Clone the preset into a separate temporary profile.
- [ ] **18.2** Extend `sandbox_runtime_debugger` and `sandbox_editor_debugger` with run-scoped messages for breakpoints, stepping, active waits and ownership. Pause at safe dispatch boundaries. Keep UI responsive and bound trace history. Show rule decisions and support breakpoints before action dispatch.
- [ ] **18.3** Release test contexts, preview state and breakpoints on stop, disconnect or failed launch. Guard runtime controls with `DEBUG_ENABLED` and keep test presets and metadata out of shipping exports.
- [ ] **18.4** **Verify.** Extend `editor_bridge/` and `security/`. Compare two runs of a preset, interrupt a wait, single-step and disconnect. Verify project and player-save hashes are unchanged. Repeat Gate 5 on an actual release template.

**Handoff.** Provide reproducible launch profiles, trace capture and a clean shutdown path for the showcase.

### Phase 19 - Integrated showcase

**Owner** One host project and integration harness

**Prerequisites** 9–18

**Exit check** [Gate 19](SPEC.md#gate-19---integrated-showcase)

Deliver one original, editor-authored project in `demos/` with gameplay behavior in project scripts.

- [ ] **19.1** Create a persistent hub, two alternative routes, a streamed destination and a bounded scene. Author shared bindings, project actions and context transitions in the editor. Check in editable scenes and resources as the source of truth.
- [ ] **19.2** Connect a two-camera sequence, an interruptible activity and a named checkpoint. Include a persistent world change and a temporary override so restoration is observable. Document controls, expected outcomes and how to change the route in the editor. Include a standalone rule that reacts to a world change outside the mission.
- [ ] **19.3** Add `integrated_showcase/` to drive both routes, skip and cancel playback, retry the activity, reload and return to the hub. Compare event counts, world changes, camera ownership and reservations in editor and exported runs.
- [ ] **19.4** **Verify.** Retain run logs, build configuration, package hash and a gate-by-gate regression record. Repeat the existing demos, reduced editor configurations and relevant hardware workloads. Identify any checks not run and why.

**Handoff.** Record the final evidence and remaining limitations in STATUS.md. Keep game-specific behavior in the showcase.
