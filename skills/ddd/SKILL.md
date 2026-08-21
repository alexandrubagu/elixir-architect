---
name: ddd
description: Domain-Driven Design strategic and tactical patterns — bounded contexts, ubiquitous language, context mapping, aggregates, entities, value objects, domain events. Use when identifying or naming a bounded context, resolving a modeling/ownership disagreement between contexts, or defining aggregate/entity/value-object boundaries.
---

# Domain-Driven Design

This skill is about *modeling the domain* — where one bounded context ends and another begins, and what belongs inside one. Pair it with `modular-monolith` to translate the modeling decision into umbrella-app structure.

## Identifying a bounded context

A new bounded context is warranted when a capability has its own:

- **Ubiquitous language** — the same word means something different here than elsewhere (e.g. "Customer" in Billing is a payer with a balance; "Customer" in Support is a person with a ticket history). If you're reaching for adjectives to disambiguate the same noun across two areas of the code, that's the language telling you there are two contexts.
- **Rate of change** — logic that changes for different business reasons, on a different cadence, from a different stakeholder, shouldn't be forced to change together.
- **Ownership** — a different team, or a different person accountable for correctness, is a strong signal for a boundary.
- **Consistency/transaction needs** — data that must be transactionally consistent together belongs together; data that only needs to be *eventually* consistent with the rest is a hint for a separate context connected asynchronously.

Don't split a context just because a file got long. Splitting without one of the above reasons creates chatty, tightly-coupled "contexts" that are really just one domain cut into pieces — worse than not splitting at all.

## Ubiquitous language

Within a bounded context, one term has exactly one meaning, matching how domain experts actually talk. Across contexts, the same term is allowed — expected — to mean different things, as long as each context is explicit about its own definition (usually via distinct module/struct names, e.g. `Billing.Customer` vs `Support.Customer`, never a single shared `Customer` struct passed across the boundary as-is).

## Context mapping patterns

Use these to describe *how* two contexts relate, not just that they do:

| Pattern | Meaning | When to use |
|---|---|---|
| **Shared Kernel** | Both contexts share a small, jointly-owned piece of model | Rare; only for something both teams truly co-own and change together. Tends to rot into a dumping ground — see `modular-monolith`'s stance on shared abstractions. |
| **Customer/Supplier** | Upstream context's team accounts for downstream's needs in its planning | Two contexts, clear upstream/downstream, cooperating teams. |
| **Conformist** | Downstream just accepts upstream's model as-is, no translation | Upstream won't change for you (e.g. a legacy or third-party-shaped context) and translating isn't worth it. |
| **Anticorruption Layer (ACL)** | Downstream translates upstream's model into its own at the boundary | Upstream's model doesn't fit downstream's language, or upstream is unstable/external. |
| **Open Host Service / Published Language** | Upstream exposes a stable, documented protocol/contract for many consumers | One context serves several other contexts (a good fit for a context's public API module, or a documented Oban job-args contract). |
| **Partnership** | Two contexts evolve together by mutual agreement | Tightly related contexts with aligned teams and roadmaps. |

In this architecture, the default is **Open Host Service / Published Language**: every context's public API module (and every Oban worker it exposes for cross-context use) *is* its published contract. Reach for an ACL when consuming a context whose model doesn't match your language; reach for Shared Kernel only with explicit, stated justification.

## Tactical patterns

- **Aggregate** — a cluster of entities/value objects treated as one consistency boundary; changes to an aggregate are saved atomically (one `Ecto.Multi`/transaction, one Repo). Reference other aggregates by id, never by embedding/holding a live struct across an aggregate boundary.
- **Entity** — has identity that persists across changes (an id that outlives any particular attribute value).
- **Value Object** — defined entirely by its attributes, immutable, no identity (e.g. `Money`, `EmailAddress`, `Address`). Safe to share the *type* across contexts if it's truly universal and rule-free; not safe to let it accumulate context-specific behavior.
- **Domain Event** — a fact about something that already happened, named in the past tense (`OrderPlaced`, `PaymentCaptured`), immutable, carrying only the data observers need. In this architecture, a domain event is typically the payload of an Oban job or a broadcast — see `oban-messaging`.

## Mapping onto the target architecture

- Bounded context → one umbrella app (occasionally a small family, e.g. `orders` + `orders_web`).
- Aggregate → one or a few Ecto schemas owned exclusively by that app; one transaction per aggregate save.
- Domain event → an Oban job payload or pub/sub broadcast published by the owning context.
- Published Language → the context's public API module's function signatures, and the documented `args` shape of any Oban worker meant for cross-context use.
