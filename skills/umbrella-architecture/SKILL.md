---
name: umbrella-architecture
description: Elixir umbrella project mechanics - apps/ layout, creating a child app, in_umbrella dependencies, the shared config, build, deps and lockfile, compiling and testing one app, and defining releases. Use when creating a new umbrella app, wiring a dependency between apps in mix.exs, placing configuration, running tests for a single app, setting up mix release for an umbrella, or debugging "module is not available" warnings between apps.
---

# Umbrella projects

Mechanics only. What an app should be responsible for is decided by `elixir-architect:ddd` and
`elixir-architect:modular-monolith`. This skill wires the decision correctly.

Checked against Elixir 1.20 and Mix (December 2026). The umbrella guide was last published
with the Elixir 1.18 docs: https://hexdocs.pm/elixir/1.18.4/dependencies-and-umbrella-projects.html

## Layout

```text
shop_umbrella/
├── apps/
│   ├── persistence/     # infrastructure: Repo, migrations runner
│   ├── orders/          # bounded context
│   ├── billing/         # bounded context
│   └── shop_web/        # Phoenix endpoint, depends on the contexts
├── config/
│   ├── config.exs       # compile-time, all apps
│   ├── dev.exs / test.exs / prod.exs
│   └── runtime.exs      # runtime, secrets from the environment
├── mix.exs              # apps_path: "apps", releases
└── mix.lock             # one lockfile for every app
```

## Creating an app

Run generators from inside `apps/`. Mix detects the umbrella and writes the shared paths for
you.

```sh
cd apps
mix new orders --sup        # --sup when the app has its own supervision tree
mix phx.new.web shop_web    # a Phoenix web app with no Ecto of its own
mix phx.new.ecto catalog    # an Ecto app with no web layer
```

Each child `mix.exs` then points at the shared umbrella paths:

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

If these four paths are missing, the app compiles into its own `_build` and resolves its own
dependencies, and the umbrella silently stops being one project. Check them whenever an app was
created by hand or moved in from another repository.

## Dependencies between apps

```elixir
# apps/billing/mix.exs
defp deps do
  [
    {:persistence, in_umbrella: true},
    {:orders, in_umbrella: true},
    {:oban, "~> 2.24"}
  ]
end
```

- `in_umbrella: true` makes the sibling a dependency and guarantees it is started first.
- Mix refuses cyclic `in_umbrella` dependencies. A cycle means the two apps are one context, or
  one direction should be asynchronous.
- Declare every app you reference. Since Elixir 1.15 Mix prunes the code path to an app's
  declared dependencies, so a call into an undeclared sibling produces a warning such as
  `Billing.charge/1 is undefined (module Billing is not available ...)`. Make that fatal in CI
  with `mix compile --warnings-as-errors`.
- The compiler cannot see a module name used only as data: an atom or string passed as an Oban
  `worker:`, a module name in config, a `Module.concat/2`. Those undeclared dependencies
  compile cleanly and are found only by review (see `elixir-architect:architecture-review`).
- A third-party dependency must have the same version requirement in every app that lists it.
  There is one lockfile.

## Configuration is shared

Every app is compiled and started with the same `config/*.exs`. There is no per-app isolation,
only namespacing by application name:

```elixir
# config/config.exs
import Config

config :persistence, ecto_repos: [Persistence.Repo]

config :orders, Orders.Oban,
  repo: Persistence.Repo,
  queues: [orders_default: 10]

config :billing, Billing.Oban,
  repo: Persistence.Repo,
  queues: [billing_default: 10, billing_events: 5]

import_config "#{config_env()}.exs"
```

```elixir
# config/runtime.exs
import Config

if config_env() == :prod do
  config :persistence, Persistence.Repo,
    url: System.fetch_env!("DATABASE_URL"),
    pool_size: String.to_integer(System.get_env("POOL_SIZE", "10"))
end
```

- An app reads only its own keys (`Application.fetch_env!(:orders, ...)`). Reading another
  app's config is hidden coupling: config is not a contract.
- Secrets live in `runtime.exs` and come from the environment. Nothing secret in files that are
  committed.
- Do not put child-specific config files under `apps/*/config`. Mix reads the root config.

## Working day to day

```sh
mix compile                       # all apps, in dependency order
mix test                          # all apps
mix do --app orders test          # one app, from the root
mix do --app orders --app billing test
cd apps/orders && mix test        # one app, isolated: only its declared deps are loaded
mix test apps/orders/test/orders/checkout_test.exs:42   # one test, from the root
```

Running an app's tests from its own directory is the cheapest check that its declared
dependencies are complete. Do it in CI for every context app.

One Ecto repo and one migrations directory in the infrastructure app keeps migration order
global. Each context still owns its tables. If contexts need independent migration histories,
give each its own `priv/repo/migrations` path and list them all in the release migrator.

## Releases

An umbrella has no default release. Define each one in the root `mix.exs` and list the
applications it starts:

```elixir
def project do
  [
    apps_path: "apps",
    version: "0.1.0",
    deps: deps(),
    releases: [
      shop: [
        applications: [
          shop_web: :permanent,
          orders: :permanent,
          billing: :permanent
        ]
      ]
    ]
  ]
end
```

- Dependencies of the listed applications are included automatically.
- The modular monolith ships as one release. Defining a second release with a subset (for
  example a `worker` release that runs the contexts but not the endpoint) is how you scale
  parts differently without splitting the codebase.
- Run migrations in a release with a small module called through `bin/shop eval`, because Mix
  is not available there.

## When an umbrella is the wrong tool

Umbrella apps are not fully decoupled: they share configuration, dependencies and a lockfile.
The Elixir guide's advice is that when two apps need different versions of a dependency, or
different configuration for the same dependency, the codebase has outgrown the umbrella: move
the app out of `apps/` into a path dependency, its own repository or a private Hex package.

A single Mix application with compile-time boundaries (the `boundary` library) gives most of
the same enforcement with less ceremony. Prefer it when the team is small and the contexts do
not need separate supervision trees or separate releases. This plugin's target architecture is
the umbrella, so say so explicitly before recommending the alternative.

## Checklist for a new app

- [ ] Created from inside `apps/`, with the four shared paths in `mix.exs`
- [ ] `--sup` if it starts processes, with its children in `Application.start/2`
- [ ] Only the `in_umbrella` dependencies it calls, no cycle
- [ ] Its config keys under its own application name, secrets in `runtime.exs`
- [ ] `cd apps/<app> && mix test` passes on its own
- [ ] Added to the `applications` of every release that should run it

## Example prompts

- "Create a `billing` app in this umbrella."
- "Billing needs to call Orders. What do I add to mix.exs?"
- "Why do I get 'module Orders is not available' when compiling billing?"
- "Set up a release that runs the web app and all contexts."
- "Run only the orders tests."

## References

- Umbrella projects (Elixir 1.18 guide): https://hexdocs.pm/elixir/1.18.4/dependencies-and-umbrella-projects.html
- `mix new`: https://hexdocs.pm/mix/Mix.Tasks.New.html
- `mix do --app`: https://hexdocs.pm/mix/Mix.Tasks.Do.html
- `mix release`, umbrellas section: https://hexdocs.pm/mix/Mix.Tasks.Release.html#module-umbrellas
- Releases guide: https://hexdocs.pm/elixir/releases.html
