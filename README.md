# elixir-architect

A plugin for Claude Code and Kimi Code that makes the agent work like a Staff-level
Elixir/Phoenix architect on production modular monoliths: bounded contexts as umbrella apps,
explicit public APIs, reliable messaging with Oban, and event sourcing with Commanded where it
is justified.

It does three things a general coding agent does not do by default:

- **Decides before it codes.** Every cross-context change starts with a short architecture
  read: which context owns what, which way dependencies point, what is synchronous and what is
  asynchronous, and where access is authorised.
- **Pushes back.** Circular dependencies, cross-context queries, jobs enqueued outside the
  transaction, personal data in events: it names the rule, the failure it leads to, and the
  alternative.
- **Checks with evidence.** Reviews run a boundary check script and `mix` commands, and report
  findings with file and line.

## Target architecture

```text
            shop_web                     web layer, depends on contexts
           /    |    \
     orders  billing  ledger             bounded contexts, one umbrella app each
        \       |       /                each owns its tables and exposes one public module
         persistence                     infrastructure only: Repo, shared setup
```

- A context owns its domain logic, schemas, tables and migrations. Nobody else touches them.
- Other apps call only a context's public API module, or react to its integration events.
- Synchronous: a function call on the public API. Asynchronous: an Oban job inserted in the
  same database transaction as the change that caused it.
- Dependencies point one way. No cycles.
- Most contexts use plain Ecto. A context is event sourced only by deliberate decision.

If your project differs on purpose, say so in your `CLAUDE.md` or `AGENTS.md`. The agent reads
project documentation first and follows it.

## What is included

### Skills

Loaded on demand, when the task matches. Each one states when to use it, gives rules with the
reasons, working examples, a checklist and example prompts.

| Skill | Use it for |
| --- | --- |
| `elixir` | Idiomatic Elixir, OTP, Phoenix, Ecto and ExUnit. Choosing a process type. Security defaults. The official anti-pattern catalogue for reviews |
| `ddd` | Finding bounded contexts, context mapping, aggregates, value objects, domain versus integration events, a context canvas |
| `umbrella-architecture` | Creating apps, `in_umbrella` dependencies, shared config, running one app's tests, releases |
| `modular-monolith` | Ownership, public API design, dependency direction, sync versus async, cross-context reads, enforcement, monolith versus service |
| `oban-messaging` | Transactional enqueueing, integration events with fan-out, idempotent workers, queues per context, testing, monitoring, troubleshooting |
| `event-sourcing` | Whether to event source at all, CQRS without it, Commanded aggregates, projections, process managers, event versioning, GDPR erasure and crypto-shredding, testing and operations |
| `architecture-review` | A review checklist with commands, severity levels, a report format, a boundary check script and a CI job |

`event-sourcing` keeps its detail in five reference files that are read only when needed, so
the skill itself stays short:
`commanded-building-blocks`, `projections-and-process-managers`, `event-versioning`,
`pii-and-erasure`, `testing-and-operations`.

### Agent

`architecture-engineer` orchestrates the skills. It restates the request, finds the contexts,
loads the skills the task needs, designs dependency direction and communication, implements,
and closes with a boundary check.

### Commands

| Command | What it does |
| --- | --- |
| `/elixir-architect:design-context <feature>` | Designs where a feature goes across contexts. Read-only, stops for your confirmation |
| `/elixir-architect:create-context <name> [what it owns]` | Scaffolds a new bounded context as an umbrella app, after checking it deserves to be one |
| `/elixir-architect:review-architecture [path, branch or PR]` | Reviews the current diff, a path or the whole umbrella |
| `/elixir-architect:assess-event-sourcing <context>` | Decides whether a context should be event sourced and sketches the model. Read-only |

## Install

### Claude Code

```text
/plugin marketplace add alexandrubagu/elixir-architect
/plugin install elixir-architect@elixir-architect
```

Or from a shell:

```sh
claude plugin marketplace add alexandrubagu/elixir-architect
claude plugin install elixir-architect@elixir-architect
```

To try it from a local checkout without installing:

```sh
claude --plugin-dir /path/to/elixir-architect
```

### Kimi Code CLI

```text
/plugins install https://github.com/alexandrubagu/elixir-architect
/reload
```

In Kimi Code a plugin skill is invoked explicitly as `/skill:elixir-architect:<skill>`.

### Other agents

The skills are plain `SKILL.md` folders following the Agent Skills format. Agents that support
it can install them with:

```sh
npx skills add alexandrubagu/elixir-architect
```

## Use

### Just ask

Skills and the agent are picked up from what you ask. No command needed.

```text
When an order is placed, Billing should open an invoice and Shipping should
create a consignment. Wire it up.
```

You get an architecture read first:

```text
Architecture read
- Contexts: orders (owns the order), billing (owns invoices), shipping (owns consignments)
- Direction: billing and shipping react to orders. orders depends on neither.
- Communication: async. orders publishes orders.order_placed v1 in the same
  transaction as the order insert. One Oban job per subscriber.
- Data safety: payload carries ids and totals, no personal data. Consumers are
  idempotent on event_id.
```

Then the implementation, then a boundary check listing what was verified.

More prompts that trigger the right skill:

| You say | Skill used |
| --- | --- |
| "Should the price cache be a GenServer or ETS?" | `elixir` |
| "Is refunds part of Billing or its own context?" | `ddd` |
| "Add a `billing` app to the umbrella" | `umbrella-architecture` |
| "Billing needs the order total. Can it query the orders table?" | `modular-monolith` |
| "This job charged the customer twice" | `oban-messaging` |
| "Should Payments be event sourced?" | `event-sourcing` |
| "We need to rename a field on an event with two years of history" | `event-sourcing` |
| "A user asked for their data to be deleted" | `event-sourcing` |
| "Review this branch before I open the PR" | `architecture-review` |

### Commands

```text
/elixir-architect:design-context let support agents see a customer's order history
/elixir-architect:create-context inventory "owns stock levels and reservations"
/elixir-architect:review-architecture apps/billing
/elixir-architect:assess-event-sourcing payments
```

### The agent directly

In Claude Code: `@agent-elixir-architect:architecture-engineer`, or ask for "the architecture
engineer". In Kimi Code it is available as the `architecture-engineer` sub-agent.

### Boundary checks in CI

The review skill ships a dependency-free shell script that reads an umbrella and reports
dependency cycles, undeclared references between apps, and reaches into another context's
internal modules:

```sh
sh skills/architecture-review/scripts/boundary-check.sh --allow 'Persistence\.Repo' /path/to/umbrella
```

Copy it into your repository and run it in CI next to
`mix compile --warnings-as-errors`. The `architecture-review` skill has a ready workflow. The
script only reads files. Its matching is textual, so treat findings as leads to confirm.

## Versions

The guidance was checked against these releases in December 2026:

| Library | Version |
| --- | --- |
| Elixir | 1.20 |
| Phoenix | 1.8 |
| Ecto | 3.15 |
| Oban | 2.24 |
| Commanded | 1.4 |
| EventStore | 1.4 |
| commanded_ecto_projections | 1.4 |

The skills tell the agent to check your `mix.lock` and the library documentation before
relying on a version-specific option.

## Scope and limits

- The plugin contains guidance and one read-only script. It has no hooks, no MCP servers and
  makes no network calls. Commands do not pre-approve any tools, so your normal permission
  prompts apply.
- It assumes an umbrella project. For a single Mix application the same rules apply with
  compile-time boundaries instead of apps, and the umbrella skill says when that is the better
  choice.
- The privacy guidance in `event-sourcing` is engineering guidance, not legal advice.
- Oban Pro features are not covered.

## Layout

```text
.claude-plugin/plugin.json        Claude Code plugin manifest
.claude-plugin/marketplace.json   lets the repository be added as a marketplace
kimi.plugin.json                  Kimi Code plugin manifest
agents/architecture-engineer.md
commands/*.md
skills/<name>/SKILL.md
skills/elixir/references/anti-patterns.md
skills/event-sourcing/references/*.md
skills/architecture-review/scripts/boundary-check.sh
```

## Contributing

Issues and pull requests are welcome. For a change to a skill:

- Keep `SKILL.md` focused and move long detail into a `references/` file linked from it.
- Verify library claims against current documentation and say which version.
- Write in your own words. Do not paste text from other projects.
- Run `claude plugin validate .` before opening a pull request.

See [CHANGELOG.md](CHANGELOG.md) for what changed between versions.

## License

MIT. See [LICENSE](LICENSE).
