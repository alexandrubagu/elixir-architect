---
name: ddd
description: Domain-Driven Design for Elixir systems - finding and naming bounded contexts, ubiquitous language, context mapping, aggregates, entities, value objects, domain events versus integration events. Use when deciding whether something is a new bounded context, when two contexts both claim the same data or rule, when designing an aggregate and its invariants, or when translating between two contexts' models. Triggers on "where does this belong?", "is this a new context?", "who owns this?", "how big should this aggregate be?".
---

# Domain-Driven Design

This skill decides what the model is: where one bounded context ends, what sits inside it, and
how two contexts relate. It does not decide project structure. Hand the result to
`elixir-architect:modular-monolith` to place it in umbrella apps, and to
`elixir-architect:event-sourcing` if the context will be event sourced.

## How to use this skill

1. Start from behaviour, not tables. List the things that happen in the business as past-tense
   domain events (`OrderPlaced`, `PaymentCaptured`, `ShipmentDelayed`).
2. For each event, note who triggers it, which rule decides it, and which words the business
   uses around it.
3. Cluster the events where the language, the deciding rules and the people agree. Each cluster
   is a candidate bounded context.
4. Test each candidate against "Is it a bounded context?" below.
5. Describe every relationship between contexts with a context-mapping pattern.
6. Inside each context, find the aggregates from the invariants.
7. Write the result down with the context canvas at the end of this skill.

If the domain expert is the user, ask instead of guessing. Two questions resolve most boundary
arguments: "Do these two teams mean the same thing by this word?" and "Must these two facts
change together, in the same instant, or is a short delay acceptable?"

## Is it a bounded context?

A capability deserves its own context when several of these hold:

- **Language.** The same word means something different here. A `Customer` in Billing is a
  payer with a balance, in Support it is a person with a ticket history. Needing adjectives to
  disambiguate a noun ("billing customer") is the language reporting two contexts.
- **Rules and rate of change.** Its rules change for different business reasons, at the request
  of different people, than the rest.
- **Ownership.** A different team or person is accountable for it being right.
- **Consistency.** Its data must be transactionally consistent with itself, and only eventually
  consistent with everything else.

It is not a context when:

- The only reason is file size or tidiness. Use modules inside the context.
- It is a technical layer (`notifications`, `utils`, `api`). Contexts are business
  capabilities.
- It cannot do anything without a synchronous call to one particular other context, and they
  always change together. That is one context cut in half, which is worse than not cutting.

## Ubiquitous language

Inside a context one term has one meaning, and the code uses the business's words: modules,
functions, events and database columns. Across contexts the same term may mean different
things. Each context defines its own type (`Billing.Customer`, `Support.Customer`) and nothing
shares a `Customer` struct. Shared identity is an id, not a shared model.

Rename code when the business renames the concept. A translation table in people's heads is
where bugs live.

## Context mapping

Describe how two contexts relate, not only that they do. Upstream is the side whose changes
affect the other.

| Pattern | Meaning | Use when |
| --- | --- | --- |
| Open Host Service + Published Language | Upstream offers one stable, documented contract to all consumers | The default here: the context's public API module and its published integration events |
| Customer / Supplier | Upstream plans for downstream's needs | Both sides cooperate and downstream can ask for changes |
| Conformist | Downstream uses upstream's model as is | Upstream will not change and translating is not worth it |
| Anticorruption Layer | Downstream translates upstream's model into its own at the edge | Upstream's model does not fit, is unstable, or is an external system |
| Shared Kernel | Two contexts co-own a small piece of model | Rare. Only rule-free value objects, with explicit justification |
| Partnership | Two contexts evolve together by agreement | Tightly aligned teams. Check whether they are really one context |
| Separate Ways | No integration | The cost of integrating exceeds the benefit |

An anticorruption layer in Elixir is one module in the downstream context that calls upstream
and returns downstream's own types:

```elixir
defmodule Shipping.OrdersGateway do
  @moduledoc "Translates Orders' model into Shipping's language."

  alias Shipping.Consignment

  def consignment_for(order_id) do
    with {:ok, order} <- Orders.fetch_order_summary(order_id) do
      {:ok,
       %Consignment{
         reference: order.id,
         destination: order.shipping_address,
         parcels: Enum.map(order.lines, &to_parcel/1)
       }}
    end
  end

  defp to_parcel(line), do: %{sku: line.sku, quantity: line.quantity}
end
```

Nothing else in `Shipping` knows what an order looks like. When Orders changes, one module
changes.

## Aggregates

An aggregate is a consistency boundary: the set of data that one business rule needs to see and
change together, atomically.

- Find aggregates from invariants. Write the rule ("an order's total may not exceed the
  customer's credit limit at the time it is placed") and include exactly the data the rule
  needs to be true at commit time.
- Keep aggregates small. A large aggregate serialises all its writers and loads data it does
  not need. If two parts never take part in the same rule, they are two aggregates.
- One transaction changes one aggregate. Changes to other aggregates follow through a domain
  event and eventual consistency.
- Reference other aggregates by id, never by holding the struct.
- All changes go through the aggregate root. Nothing outside reaches in to update a child.
- A rule over a set (unique email, "only one active subscription") is not an aggregate
  invariant. Enforce it with a database unique constraint in the owning context, or with a
  reservation aggregate when event sourcing.

In an Ecto-backed context the aggregate is a root schema, its child schemas, and the functions
that change them through changesets inside one `Repo.transact/2`. In an event-sourced context
it is a Commanded aggregate module (see `elixir-architect:event-sourcing`).

## Entities and value objects

- **Entity**: has an identity that outlives its attributes. Compared by id.
- **Value object**: defined entirely by its attributes, immutable, no identity. Compared by
  value. Build it through a constructor that validates, so an invalid one cannot exist:

```elixir
defmodule Billing.Money do
  @enforce_keys [:amount, :currency]
  defstruct [:amount, :currency]

  def new(amount, currency) when is_integer(amount) and currency in [:eur, :usd, :gbp],
    do: {:ok, %__MODULE__{amount: amount, currency: currency}}

  def new(_amount, _currency), do: {:error, :invalid_money}

  def add(%__MODULE__{currency: c} = a, %__MODULE__{currency: c} = b),
    do: {:ok, %__MODULE__{a | amount: a.amount + b.amount}}

  def add(%__MODULE__{}, %__MODULE__{}), do: {:error, :currency_mismatch}
end
```

Store money as an integer of minor units or a `Decimal`, never a float.

## Domain events and integration events

These are two different things and conflating them is the most common coupling mistake in
event-driven systems.

| | Domain event | Integration event |
| --- | --- | --- |
| Audience | Inside the owning context | Other contexts |
| Shape | Whatever the model needs, free to change | A versioned public contract |
| Content | May carry internal detail | Minimal: ids, the fact, what consumers need |
| Stability | Refactored with the model | Changed only compatibly, or as a new version |

Rules:

- Name both in the past tense, in business language. `OrderPlaced`, not `OrderCreated`,
  `OrderUpdated` or `OrderEvent`.
- Never publish domain events to other contexts as they are. Translate to an integration event
  at the edge. Publishing internals leaks the schema and freezes the model.
- An event says what happened. A message that tells another context what to do is a command.
  Do not disguise commands as events.
- Keep personal data out of integration events where an id will do. Consumers that need the
  data ask the owner through its public API.

Delivery is covered by `elixir-architect:oban-messaging`.

## Mapping onto the target architecture

| DDD concept | In this architecture |
| --- | --- |
| Bounded context | One umbrella app (plus an optional thin `_web` app) |
| Published Language | The context's public API module and its integration-event contracts |
| Aggregate | A root Ecto schema with its children and one transaction, or a Commanded aggregate |
| Value object | A struct with a validating constructor, private to the context unless truly universal |
| Domain event | An internal fact: a Commanded event, or data passed within the context |
| Integration event | A versioned payload delivered to other contexts as Oban jobs |
| Anticorruption layer | A gateway module in the downstream context |

## Context canvas

Produce this for every new or disputed context:

```markdown
## Context: <name>

Purpose: <one sentence in business language>
Owner: <team or person>
Language: <key terms and what they mean here>
Aggregates: <name: the invariant it protects>
Owns data: <tables or streams>
Public API: <functions other contexts may call>
Publishes: <integration events, with version>
Consumes: <integration events from other contexts>
Depends on: <context: mapping pattern, sync or async>
Not responsible for: <the nearby things it deliberately does not do>
```

## Example prompts

- "We're adding refunds. Is that part of Billing, Orders, or its own context?"
- "Orders and Inventory both update stock levels. Who should own it?"
- "Design the Subscription aggregate. Which invariants does it protect?"
- "Our Shipping code is full of Orders structs. How do we decouple it?"
- "Write a context canvas for Billing."

## References

- Eric Evans, Domain-Driven Design Reference: https://www.domainlanguage.com/ddd/reference/
- DDD Crew, starter modelling process: https://github.com/ddd-crew/ddd-starter-modelling-process
- DDD Crew, bounded context canvas: https://github.com/ddd-crew/bounded-context-canvas
- Vaughn Vernon, Effective Aggregate Design: https://www.dddcommunity.org/library/vernon_2011/
- Phoenix contexts guide: https://hexdocs.pm/phoenix/contexts.html
