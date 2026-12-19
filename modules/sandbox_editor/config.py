def can_build(env, platform):
    env.module_add_dependencies("sandbox_editor", ["sandbox_core"])
    env.module_add_dependencies("sandbox_editor", ["sandbox_narrative", "sandbox_sim", "sandbox_streaming"], optional=True)
    return env["target"] == "editor"


def configure(env):
    pass
