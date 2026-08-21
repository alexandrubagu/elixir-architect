---
name: umbrella-architecture
description: Elixir Umbrella project mechanics — apps/ layout, mix.exs and in_umbrella dependency declarations, shared config/build/deps paths, compilation and recompilation behavior, releases. Use when creating a new umbrella app, wiring a mix.exs dependency between apps, configuring config.exs, or setting up a mix release for the umbrella.
---

# Elixir Umbrella projects

Mechanics only — this skill doesn't decide *what* an app should be responsible for (that's `modular-monolith`/`ddd`), only how to wire it correctly once you've decided. Primary reference: https://elixir.hexdocs.pm/1.18.1/dependencies-and-umbrella-projects.html

## Layout

```
my_umbrella/
├── apps/
│   ├── orders/
│   ├── billing/
│   └── persistence/
├── config/
│   ├── config.exs
│   ├── dev.exs
│   └── test.exs
└── mix.exs        # apps_path: "apps"
```

The root `mix.exs` just declares `apps_path: "apps"` — it has no deps of its own beyond umbrella-wide tooling.

## Creating a new app

From the umbrella root: `mix new apps/orders --sup` (use `--sup` whenever the app needs its own supervision tree, e.g. it will host an Oban instance or GenServers; skip it for a pure library app).

Every child app's `mix.exs` points back at the shared umbrella paths:

```elixir
def project do
  [
    app: :orders,
    version: "0.1.0",
    build_path: "../../_build",
    config_path: "../../config/config.exs",
    deps_path: "../../deps",
    lockfile: "../../mix.lock",
    elixir: "~> 1.18",
    start_permanent: Mix.env() == :prod,
    deps: deps()
  ]
end
```

## Declaring inter-app dependencies

```elixir
defp deps do
  [
    {:persistence, in_umbrella: true},
    {:oban, "~> 2.14"}
  ]
end
```

`in_umbrella: true` makes the sibling app available as a dependency and ensures it's started before the depending app. **Every** compile-time reference from one context app to another (calling its modules, matching on its structs/atoms) must be backed by a declared `in_umbrella: true` dependency — never rely on the fact that umbrella apps share one `_build` directory and will happen to compile without it. See the "hidden coupling" pitfall below.

## Config is shared, not per-app

All apps in an umbrella compile with the *same* `config/config.exs`, `_build`, `deps`, and `mix.lock`. There's no per-app config isolation — you namespace within the one file:

```elixir
# config/config.exs
config :persistence, ecto_repos: [Persistence.Repo]

config :orders, Oban,
  name: Orders.Oban,
  repo: Persistence.Repo,
  queues: [default: 10]

config :billing, Oban,
  name: Billing.Oban,
  repo: Persistence.Repo,
  queues: [default: 10]
```

(This is exactly the pattern used in the reference implementation at github.com/alexandrubagu/oban_test_umbrella/blob/main/config/config.exs, just with two contexts instead of `app_a`/`app_b`.)

## The pitfall: apps are not fully decoupled

The official docs are explicit about this: *"All configuration and dependencies are shared across all projects in an umbrella, and it is not per application,"* and *"those applications are not fully decoupled."* In practice this means code in one app can reference another app's modules even **without** a declared `in_umbrella: true` dependency, because everything compiles into the same `_build` path — the reference repo's `AppA.Worker` names `AppB.Worker` directly as an `Oban.Job` `:worker` value even though `app_a`'s `mix.exs` never declares a dependency on `:app_b`. It compiles. It's still a bug: an undeclared, invisible dependency that `mix xref` and a new contributor reading `mix.exs` will never see. Always declare the dependency explicitly, even when Elixir wouldn't force you to. `architecture-review` covers how to detect this after the fact.

If two apps' configuration or dependency needs genuinely diverge (different library versions, incompatible config), the umbrella has outlived its usefulness *for those two apps* — the docs' own recommendation is to extract one as a separate repo/Hex package rather than fighting the shared config.

## Compilation, testing, releases

- `mix compile` / `mix test` from the umbrella root run across every app; `cd apps/orders && mix test` runs just that app in isolation for fast local iteration.
- Avoid cyclic `in_umbrella` dependencies — Mix will refuse to compile them, and it usually means two apps should be one, or the relationship should be inverted or made asynchronous.
- `mix release` at the umbrella root assembles one release containing every app's code — the natural fit for a modular monolith's single deployable. You can still choose, per environment/config, which supervisors actually start if you ever need to run a subset of contexts separately (without giving up the shared codebase).
