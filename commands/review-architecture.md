---
description: Review the current diff, a path, or the whole umbrella for boundary, dependency, messaging, event-sourcing and data-safety violations.
argument-hint: [path, branch or PR number - defaults to the current diff]
---

Review the architecture of: **$ARGUMENTS**

Scope rules: if nothing was given, review the uncommitted changes plus the commits on this
branch that are not on the default branch. A path means that app or directory. A branch name
or PR number means that diff. The words "all" or "everything" mean the whole umbrella.

Delegate to this plugin's `architecture-engineer` agent (`elixir-architect:architecture-engineer`
in Claude Code). If subagents are not available, do the review yourself.

Load the `elixir-architect:architecture-review` skill and follow it:

1. Collect evidence first: run its boundary check script and the `mix` commands it lists.
   Report a command that could not be run instead of skipping it silently.
2. Walk every check that applies to the scope: dependency direction and cycles, undeclared and
   hidden coupling, access to internals, data ownership, shared code, Oban and messaging,
   event sourcing, security and privacy, operability.
3. Report in the skill's format: verdict, findings worst first with `file:line`, the concrete
   failure each one causes, and the fix.

Do not change code during the review. After the report, offer to apply the mechanical fixes.
Changes to data ownership, dependency direction or stored events always need the user's
decision first.
