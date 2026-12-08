---
name: event-sourcing
description: Event sourcing and CQRS in Elixir with Commanded and EventStore - deciding whether a context should be event sourced at all, aggregates, commands and events, routers and middleware, projections and read models, process managers (sagas), event versioning and upcasting, snapshots, GDPR erasure and crypto-shredding, keeping personal data and secrets out of events, testing and operations. Use when designing or reviewing an event-sourced bounded context, adding a command, event, projector or process manager, changing an existing event's shape, handling a right-to-erasure request, or asked "should we use event sourcing here?", "how do I rebuild this projection?", "do we need CQRS?".
---

# Event sourcing and CQRS with Commanded

In an event-sourced context the source of truth is an append-only log of domain events. Current
state is derived by replaying them. CQRS separates the model that decides (commands, aggregates)
from the models that answer queries (projections).

Checked against Commanded 1.4, EventStore 1.4, commanded_eventstore_adapter 1.4 and
commanded_ecto_projections 1.4 (December 2026). Check `mix.lock`, and read
https://hexdocs.pm/commanded before using an option you have not seen in this skill.

## Decide first

Event sourcing is a per-context decision, never a system-wide one. Its own author's warning is
that a whole system built on it is an anti-pattern. Most contexts in a modular monolith should
stay on plain Ecto.

Event source a context when several of these hold:

- The history is the product: ledgers, audit-critical workflows, anything where "how did we
  get here?" must be answerable and provable.
- The business thinks in events and state transitions, and rules depend on what happened
  before, not only on current values.
- You need temporal queries, or to build new read models later from past facts.
- The domain is the complex core of the system and worth the investment.

Do not event source when:

- The context is CRUD: forms over data, few rules, no interest in history. An `updated_at`
  column and an audit table are enough.
- The team has not run an event-sourced system and the deadline is close. The costs arrive
  late: versioning, replays, eventual consistency, erasure.
- You need read-your-own-writes everywhere and cannot accept a stale read model.
- The main need is integration. Publishing integration events needs an outbox
  (`elixir-architect:oban-messaging`), not an event store.

State the decision and the reasons to the user before writing code. If it is "no", say so and
offer the alternative below.

### CQRS without event sourcing

You can have separate read models without an event store, and it is often the right amount:

- Writes go through normal Ecto aggregates in one transaction.
- In the same transaction, enqueue an Oban job or publish an integration event.
- A worker updates a denormalised read table, a search index or a cache.

Use this when queries need a different shape than the write model (dashboards, search,
cross-context reports) and history is not a requirement. Everything in
`elixir-architect:modular-monolith` under "Getting data across contexts" applies.

## The model in one screen

```text
command --> router --> aggregate.execute(state, command) --> event(s)
                                                              |
                          appended to the aggregate's stream  v
                                                         event store
                                                              |
            +------------------------+------------------------+
            v                        v                        v
   aggregate.apply/2          projector               process manager
   (rebuild state)        (read model tables)     (dispatch next command)
                                                              |
                                            event handler --> Oban job
                                                  (integration events, email)
```

- **Command**: a request to do something. May be rejected.
- **Aggregate**: decides. `execute/2` is a pure function from state and command to events or an
  error. `apply/2` is a pure function from state and event to state and must never fail.
- **Event**: a fact that happened. Immutable, stored forever.
- **Projector**: builds a query-optimised read model from events.
- **Process manager**: coordinates several aggregates by reacting to events with commands.
- **Event handler**: any other reaction to an event.

## Placement in the modular monolith

- One event-sourced context is one umbrella app with its own `Commanded.Application` and its
  own `EventStore`, in its own Postgres schema (`use EventStore, otp_app: :ledger, schema: "ledger_events"`).
  No context reads another context's event store.
- The context still exposes one public API module. Callers never dispatch commands, never see
  aggregates, and never subscribe to its events. They call `Ledger.open_account/2` and query
  `Ledger.get_balance/2`, exactly as for an Ecto-backed context.
- Domain events stay inside. To tell other contexts, an event handler translates a domain
  event into an integration event and enqueues it through Oban (see "Integration" below).

```text
apps/ledger/lib/ledger/
├── ledger.ex                 # public API: dispatches commands, runs queries
├── app.ex                    # use Commanded.Application
├── event_store.ex            # use EventStore
├── router.ex                 # command routing and middleware
├── accounts/
│   ├── account.ex            # aggregate
│   ├── commands/             # OpenAccount, DepositMoney ...
│   └── events/               # AccountOpened, MoneyDeposited ...
├── projections/              # Ecto schemas of the read model
├── projectors/               # Commanded.Projections.Ecto modules
├── process_managers/
└── handlers/                 # integration publishing, notifications
```

## Rules that keep an event-sourced context healthy

1. **Events are a permanent contract with your future self.** Once in production an event is
   never edited or removed and its module is never renamed. Change by adding (see
   [references/event-versioning.md](references/event-versioning.md)).
2. **`execute/2` is pure.** No `Repo`, no HTTP, no clock, no random. Put what the decision
   needs into the command before dispatch.
3. **`apply/2` never fails and never decides.** It only copies facts into state.
4. **Aggregate state holds only what decisions need.** Everything for display belongs in a
   read model.
5. **No personal data or secrets in events, commands or metadata** unless it is a recorded
   decision with an erasure strategy
   ([references/pii-and-erasure.md](references/pii-and-erasure.md)). The store is a permanent
   copy of everything.
6. **Every handler is idempotent and replay-safe.** Delivery is at least once. A handler that
   sends email or charges money must survive a redelivery and must not fire during a rebuild.
7. **Read models are disposable.** You can drop and rebuild any projection from the events. If
   you cannot, it is not a projection.
8. **Handler and projector names are permanent.** The name is the subscription's identity.
   Renaming one replays every event from the start.
9. **Read models are stale by design.** Never take an authorisation or money decision from a
   projection. Decide in the aggregate.
10. **Validate and authorise before the aggregate.** Shape validation and permission checks
    happen in the public API or router middleware. The aggregate enforces business invariants.

## Workflow: adding a behaviour

1. Name the fact in business language, past tense: `MoneyDeposited`.
2. Name the command that asks for it: `DepositMoney`. List why it could be refused.
3. Decide which aggregate owns the decision and what state it needs to decide.
4. Write the aggregate test first: given past events, when the command, then events or error.
5. Implement `execute/2` and `apply/2`. Register the command in the router.
6. Add a function to the context's public API that builds the command and dispatches it.
7. Update or add projectors for the queries that should see the change. Choose the consistency
   each caller needs.
8. If the fact matters to another aggregate, add a process manager step. If it matters to
   another context, add the integration event handler.
9. Run the checklist at the end of this skill.

Code for each step is in
[references/commanded-building-blocks.md](references/commanded-building-blocks.md).

## Consistency

Commands are strongly consistent within one aggregate. Everything downstream is eventual by
default.

| Caller needs | Use |
| --- | --- |
| The command accepted or rejected | `dispatch/2` returns `:ok` or `{:error, reason}` |
| To read the result immediately (POST then redirect) | `dispatch(command, consistency: [TheProjector])` with that projector declared `consistency: :strong` |
| Data from the events just produced | `dispatch(command, include_execution_result: true)` |
| Nothing right now | Default `:eventual` |

`consistency: :strong` waits for every strongly consistent handler and can time out. Prefer
naming the one projector you need. Keep side-effect handlers eventual.

## Integration with other contexts

```elixir
defmodule Ledger.Handlers.PublishIntegrationEvents do
  use Commanded.Event.Handler,
    application: Ledger.App,
    name: "Ledger.Handlers.PublishIntegrationEvents",
    start_from: :current

  alias Ledger.Accounts.Events.AccountOpened

  @impl Commanded.Event.Handler
  def handle(%AccountOpened{} = event, %{event_id: event_id, correlation_id: correlation_id}) do
    Ledger.IntegrationEvents.publish_account_opened(event, event_id, correlation_id)
  end
end
```

- The integration event reuses the domain event's `event_id`, so a redelivered domain event
  produces the same integration event and consumers deduplicate it.
- The handler returns `:ok` only after the Oban insert succeeded, so nothing is lost. It may
  publish twice, which is why consumers are idempotent.
- The integration payload is designed separately and is smaller than the domain event.
- Incoming: a consumer worker in this context turns another context's integration event into a
  command and dispatches it. Commands must then be idempotent, usually by a deterministic id.

## When things go wrong

| Symptom | Where to look |
| --- | --- |
| Read model is behind or wrong | Projections reference: rebuild procedure |
| A handler crashes in a loop and takes the app down | Projections reference: error handling and `:backoff` |
| Old events no longer deserialise after a refactor | Versioning reference: renamed module or changed field |
| Emails were re-sent after a deploy | Projections reference: replay safety, `start_from` |
| An aggregate takes seconds to load | Building blocks reference: snapshots and lifespan |
| "Delete this user's data" | PII reference: erasure options |
| Tests are flaky | Testing reference: strong consistency and waiting for events |

## Reference files

Load the one that matches the task. Each is self-contained.

- [references/commanded-building-blocks.md](references/commanded-building-blocks.md): setup,
  application, event store, router, commands, aggregates, dispatch, middleware, snapshots,
  lifespan, uniqueness across aggregates.
- [references/projections-and-process-managers.md](references/projections-and-process-managers.md):
  event handlers, Ecto projectors, consistency, rebuilding, error handling, process managers
  and when to use Oban instead.
- [references/event-versioning.md](references/event-versioning.md): how to change events
  safely, upcasting, type names, snapshot versions.
- [references/pii-and-erasure.md](references/pii-and-erasure.md): threat model, keeping
  personal data out, crypto-shredding, hard deletes, secrets, authorisation.
- [references/testing-and-operations.md](references/testing-and-operations.md): aggregate,
  projector and process manager tests, deployment, migrations, monitoring, runbooks.

## Checklist before merging

- [ ] The decision to event source this context is written down with its reasons
- [ ] Events are past tense, in business language, with `@derive Jason.Encoder`
- [ ] No personal data, credentials or tokens in events, commands or dispatch metadata, or the
      erasure strategy is implemented and tested
- [ ] `execute/2` has no side effects and `apply/2` cannot fail
- [ ] Every command has tests for the accepted case and each rejection
- [ ] Changed event shapes are additive or have an upcaster with a test on stored JSON
- [ ] `snapshot_version` was bumped if aggregate state changed
- [ ] New handlers and projectors have permanent names and are supervised
- [ ] Side-effect handlers use `start_from: :current` and are idempotent
- [ ] Each projection can be rebuilt, and the rebuild was tried
- [ ] No other context reads this context's event store, streams or projections tables
- [ ] Authorisation happens before dispatch and never from a projection

## Example prompts

- "Should the Payments context be event sourced?"
- "Design the Subscription aggregate with commands and events."
- "Add a `SuspendAccount` command to the Account aggregate."
- "Build a projector for the account statement page."
- "We need to rename a field on `OrderPlaced`. There are two years of events."
- "A user asked for their data to be deleted. What do we do with their events?"
- "Coordinate a money transfer between two accounts."
- "The balance projection is wrong. Rebuild it."

## References

- Commanded guides: https://hexdocs.pm/commanded
- EventStore guides: https://hexdocs.pm/eventstore
- Ecto projections: https://hexdocs.pm/commanded_ecto_projections
- Martin Fowler, What do you mean by "Event-Driven"?: https://martinfowler.com/articles/201701-event-driven.html
- Greg Young, CQRS Documents: https://cqrs.wordpress.com/wp-content/uploads/2010/11/cqrs_documents.pdf
- Greg Young, Versioning in an Event Sourced System: https://leanpub.com/esversioning
- Chris Kiehl, Event Sourcing is Hard: https://chriskiehl.com/article/event-sourcing-is-hard
- Greg Young on not event sourcing a whole system: https://www.infoq.com/news/2016/04/event-sourcing-anti-pattern/
