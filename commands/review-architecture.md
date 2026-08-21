---
description: Audit the current diff, a path, or the whole umbrella tree for bounded-context boundary and dependency violations.
argument-hint: [path, PR number, or branch — defaults to the current diff]
allowed-tools: Agent, Read, Grep, Glob, Bash, Skill
---

Use the Agent tool with `subagent_type: architecture-engineer` to review architecture for: **$ARGUMENTS** (if empty, review the current uncommitted diff; if it looks like a path, review that app/directory; if it looks like a PR number or branch, review that diff).

The subagent should load `architecture-review` and walk its full checklist against the target:

1. Circular dependencies (`mix xref graph --format cycles`)
2. Shared/duplicated domain logic across contexts
3. Direct access to another context's internals (bypassing its public API module)
4. Cross-context Ecto schema coupling
5. Inappropriate shared abstractions (business rules leaking into a "common"/"shared" app)
6. Hidden coupling (compile-time references without a declared `in_umbrella` dependency, config-based coupling)
7. Incorrect Oban usage (`oban-messaging`'s anti-pattern list)
8. Unclear ownership of data or business rules

Report findings worst-first: rule violated, concrete failure scenario, suggested fix. Separate clearly auto-fixable issues from boundary/ownership/direction decisions that need the user's confirmation before changing — do not silently rewrite dependency direction or data ownership.
