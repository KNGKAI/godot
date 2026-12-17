def can_build(env, platform):
    env.module_add_dependencies("sandbox_narrative", ["sandbox_core"])
    return True


def configure(env):
    pass
