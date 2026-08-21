---
name: architecture-review
description: Architecture-review checklist and detection techniques for this Umbrella modular monolith — circular dependencies, shared/duplicated domain logic, cross-context Ecto schema coupling, direct access to another context's internals, hidden coupling, incorrect Oban usage, unclear ownership. Use before merging a design or diff, after implementing a cross-context feature, or whenever asked to review/audit the architecture.
---

# Architecture review

Detection-oriented counterpart to `modular-monolith` (which is prevention/design-time). Run this checklist over a diff, a design, or the whole tree.

## 1. Circular dependencies

Run `mix xref graph --format cycles` from the umbrella root. Any cycle between two context apps is a hard fail. Per the umbrella docs, apps aren't fully decoupled even without a cycle — but an actual cycle almost always means two contexts should merge, or one direction of the relationship should move to `oban-messaging` instead of a live call. Wire this into CI so a cycle fails the build the moment it lands, not whenever someone next remembers to run it by hand.

## 2. Shared/duplicated domain logic

Grep each context's domain folders (not `_web`) for near-duplicate business-rule functions/modules across apps — repeated validation, pricing, or state-machine logic in two contexts usually means a context is missing, or a "shared" app has quietly absorbed business rules it shouldn't own (see `modular-monolith`'s stance on shared abstractions).

## 3. Direct access to another context's internals

Any call from app X into app Y that isn't Y's single public API module is a violation — `Y.Internal.*`, `Y.Schemas.*`, query modules, or workers not documented as part of Y's public contract. Only Y's top-level context module (and any Oban worker explicitly documented as public, per `oban-messaging`) may be called cross-app.

## 4. Cross-context Ecto schema coupling

Grep for `Ecto.Query`, `Repo.get`, `Repo.all`, `alias`/`import` referencing a schema module defined in a different app, or a schema effectively used from two apps' code paths. Each schema/table belongs to exactly one app and one `Repo`.

## 5. Inappropriate shared abstractions

Inspect any `shared`/`common`/`core`-style app. It should contain zero business rules — only truly universal, rule-free value objects/utilities. If it has grown `case`/`if` branches keyed on which context is calling it, or validation that's really one context's rule, it's become a dumping ground; split the logic back into its owning context.

## 6. Hidden coupling

Look for compile-time symbol references (module or atom names) to another context's modules that aren't backed by an explicit `{:other_app, in_umbrella: true}` dependency in `mix.exs` — this compiles in an umbrella regardless (shared `_build`), so it won't show up as a build error. This is exactly the `AppA.Worker` → `AppB.Worker` situation in the reference repo (github.com/alexandrubagu/oban_test_umbrella) — flag it the same way there. Also check for:
- config-based coupling (`config :app_a` reading/assuming values that only make sense in terms of `app_b`'s internals)
- shared ETS tables, process names, or PubSub topics whose naming/shape crosses context lines without being a documented contract

## 7. Incorrect Oban usage

Cross-check against `oban-messaging`'s anti-pattern list: job args that are internal structs instead of plain data, non-idempotent workers, one shared Oban instance/queue serving every context, a job used where a synchronous public-API call was the right choice, or a direct job handoff to another context's worker without a declared dependency and documented contract.

## 8. Unclear ownership

For every new table, schema, or business rule introduced by the change, confirm exactly one context app claims it. If two apps' changes both want to own the same table or the same rule, that's a modeling gap — resolve it with `ddd` (context mapping) before proceeding, don't let both land.

## Reporting findings

Structure findings worst-first: **rule violated → concrete failure scenario → suggested fix**. Distinguish:
- **Auto-fixable** (naming, an obviously missing `in_umbrella` dep, a stray `alias`) — fix directly.
- **Boundary/ownership/direction decisions** — surface to the user as a decision with the tradeoff stated; don't silently rewrite someone's dependency direction or data ownership without confirmation.

## References

- Modular monolith paradigm (architectural fitness functions enforced in CI): https://github.com/athola/claude-night-market/blob/master/plugins/archetypes/skills/architecture-paradigm-modular-monolith/SKILL.md
