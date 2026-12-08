# Personal data, secrets and erasure in an event store

An event store is an append-only, permanent copy of everything put into it, replicated into
snapshots, read models, process manager state, logs and backups. That collides with privacy
law (the GDPR right to erasure and its equivalents) and makes any secret written to it a
long-lived leak. Decide how personal data is handled before the first event is stored.
Retrofitting is a store migration.

This file is engineering guidance, not legal advice. Which data must be erased, which must be
kept (for example financial records under retention law) and for how long is a question for
the organisation's privacy or legal owner. Ask the user who that is.

## Contents

- Threat model
- Classify every field
- Strategy 1: keep personal data out of events
- Strategy 2: crypto-shredding
- Strategy 3: hard-deleting streams
- Choosing a strategy
- Erasure runbook
- Secrets
- Metadata, logs and other copies
- Authorisation and access
- Review checklist

## Threat model

What goes wrong in event-sourced systems, in rough order of how often:

1. **Personal data in events that cannot be erased.** An erasure request arrives and the data
   is in thousands of immutable events and every backup.
2. **Secrets in commands or events.** A password, token or card number is stored in plain text
   forever and readable by anyone with database or dashboard access.
3. **Personal data in metadata and logs.** The user's email as `user_id` in dispatch metadata,
   command payloads in audit logs and error reports.
4. **Leaking through integration.** Internal events published to other contexts carry fields
   those contexts should never see.
5. **Stale authorisation.** A permission check against a read model that has not caught up
   passes when it should fail.
6. **Replay side effects.** A rebuild re-sends emails or re-calls a payment API.
7. **Over-broad read access.** Everyone who can query the event store can read every
   customer's full history.

## Classify every field

For each field of each command, event and metadata key, decide:

| Class | Examples | Rule |
| --- | --- | --- |
| Secret | Password, API token, card number, session id | Never stored. Not in commands, events, metadata, job args or logs |
| Direct personal data | Name, email, phone, address, date of birth, IP address, government id | Not in events as plain text. Strategy 1 or 2 |
| Indirect personal data | Internal user id, account id, order id | Allowed. It becomes anonymous once the mapping to the person is erased |
| Sensitive free text | Notes, messages, support comments | Treat as direct personal data. People type anything |
| Business fact | Amounts, statuses, product ids, timestamps | Allowed |

Record the decision next to the event module:

```elixir
defmodule Ledger.Accounts.Events.AccountOpened do
  @moduledoc """
  Data classification: no direct personal data. `owner_id` is an opaque id whose
  mapping to a person lives in the Identity context and is erasable there.
  """
  @derive Jason.Encoder
  defstruct [:account_id, :owner_id, :opened_at, version: 1]
end
```

## Strategy 1: keep personal data out of events

The default and the simplest. Events carry only opaque ids. The personal data lives in an
ordinary mutable table owned by one context, where it can be updated and deleted.

```text
events:    AccountOpened{account_id, owner_id}            permanent, no personal data
identity:  people(id, name, email, address)               mutable, erasable
read side: join by id at query time, or copy into a read model that is rebuilt or scrubbed
```

- The event says `CustomerRegistered{customer_id}` and, if history of the personal data
  itself does not matter, nothing else.
- Erasure is then: delete or anonymise the row in the personal data table, scrub the read
  models that copied it, done. The events keep their meaning ("some customer opened an
  account") without identifying anyone.
- Cost: you lose the history of changes to the personal data ("what was the address when the
  order shipped?"). If the business needs that history, either snapshot the needed value into
  a separate erasable record keyed by the event's id, or use strategy 2.
- Watch for personal data hiding in business fields: a free-text `reference` on a payment, an
  email used as an identifier, a filename.

## Strategy 2: crypto-shredding

Store the personal data in events encrypted with a key that belongs to the data subject.
Erasing the subject means deleting the key. Every copy of the ciphertext, including the ones
in backups, becomes unreadable.

Design:

- One random 256-bit key per data subject, in a key table that is not part of the event store
  (`subject_keys(subject_id, key, inserted_at)`), ideally wrapped by a master key from a KMS
  or vault.
- Encrypt before the command is dispatched, in the context's public API. The aggregate and
  the event only ever see ciphertext, so `execute/2` stays pure.
- Decrypt on the read side: in the projector, or at query time. When the key is gone the
  reader gets an explicit erased marker.

```elixir
defmodule Identity.Shredder do
  @moduledoc "Per-subject encryption for personal data stored in events."

  @aad "identity.pii.v1"
  @erased "[erased]"

  def encrypt(subject_id, plaintext) when is_binary(plaintext) do
    with {:ok, key} <- Identity.Keys.fetch_or_create(subject_id) do
      iv = :crypto.strong_rand_bytes(12)

      {ciphertext, tag} =
        :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, plaintext, @aad, true)

      {:ok, "v1." <> Base.encode64(iv <> tag <> ciphertext)}
    end
  end

  def decrypt(subject_id, "v1." <> encoded) do
    with {:ok, key} <- Identity.Keys.fetch(subject_id),
         {:ok, <<iv::binary-12, tag::binary-16, ciphertext::binary>>} <- Base.decode64(encoded),
         plaintext when is_binary(plaintext) <-
           :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, ciphertext, @aad, tag, false) do
      plaintext
    else
      _key_deleted_or_invalid -> @erased
    end
  end

  def erase(subject_id), do: Identity.Keys.delete(subject_id)
end
```

Rules:

- Use an authenticated mode (AES-256-GCM as above) with a fresh random IV for every value.
  Never reuse an IV with the same key. Use the Erlang `:crypto` module or a maintained
  library. Do not invent a scheme.
- The event stores `subject_id` in clear next to the ciphertext so the reader knows which key
  to ask for.
- Encrypted values cannot be searched or made unique. Do those on a read model, or store a
  keyed hash (HMAC with a separate secret) beside the ciphertext for equality lookups. That
  hash is itself personal data and must be erased or made unusable with the key.
- All code that reads events must cope with `"[erased]"`: aggregates that only carry the value
  through, projectors, exports. Test it.
- The key table is now the most sensitive data in the system and the one thing that must be
  truly deletable: short backup retention, no copies in logs, restricted access, and a
  documented process for removing a key from backups or letting them expire within the legal
  deadline.
- Losing a key by accident is unrecoverable data loss. Back the key table up, with a retention
  shorter than the erasure deadline.
- Projections that hold decrypted data are plain personal data. Erasure must scrub or rebuild
  them too.
- Aggregate snapshots and process manager state contain whatever the aggregate state
  contains. Keep decrypted values out of aggregate state.

## Strategy 3: hard-deleting streams

EventStore can permanently delete a stream. It is off by default and must be enabled:

```elixir
defmodule Ledger.EventStore do
  use EventStore, otp_app: :ledger, schema: "ledger_events", enable_hard_deletes: true
end

:ok = Ledger.EventStore.delete_stream("customer-" <> customer_id, :any_version, :hard)
```

A soft delete (the default type) only marks the stream as deleted. Its events remain in the
all-events stream and in any linked stream, so it is not erasure.

Hard deletion fits only when the whole stream belongs to one data subject and nothing else
depends on it. Its limits:

- It removes the events from the store, not from anything derived from them: delete the
  aggregate's snapshot (`delete_snapshot/1`), stop the running aggregate process, scrub read
  models, and deal with process manager state.
- The same person's data in other streams (an order stream that carries the shipping address)
  is untouched.
- Projections cannot be rebuilt to the same result afterwards, and the global event sequence
  has gaps. Handlers that have not yet processed the deleted events never will.
- Backups still contain the events until they expire.
- Anything already published to other contexts or systems is out of reach.
- It is irreversible. Guard it: a dedicated code path, authorisation, an audit record of who
  requested and approved it, and no access from a console in everyday roles.

## Choosing a strategy

| Situation | Strategy |
| --- | --- |
| The personal data is not needed to make decisions or reconstruct history | 1. Keep it out |
| History of the personal data itself is a requirement (address at the time, signed contract) | 2. Crypto-shredding |
| A stream is entirely one person's and the business agrees to lose it | 3. Hard delete, plus cleanup |
| Events must be retained by law but the person must become unidentifiable | 1 or 2, never 3 |
| Personal data is already in plain text in production events | Stop writing it now (1 or 2 going forward), then plan a copy-and-transform migration of the store with the privacy owner |

Start with strategy 1. Add strategy 2 only for the specific fields that need history.

## Erasure runbook

An erasure request is a business process. Model it explicitly (a command, an event such as
`PersonalDataErased{subject_id}` that itself carries no personal data, and handlers).

1. Verify the request and the requester's identity. Record who approved it.
2. Check retention obligations that override erasure, with the privacy owner.
3. Delete or anonymise the mutable personal data record (strategy 1) and delete the subject's
   key (strategy 2).
4. Scrub read models: handlers react to `PersonalDataErased` by deleting or blanking the rows
   that hold the subject's data.
5. Delete aggregate snapshots that contain the data, and hard-delete streams where that is the
   chosen strategy.
6. Notify other contexts through an integration event so they erase their copies.
7. Erase outside the event store: Oban job args and errors still retained, search indexes,
   caches, analytics, exports, object storage, third-party processors.
8. Confirm backups expire, or are handled, within the deadline.
9. Verify: a test that registers a subject, runs the erasure, then searches every table and the
   raw event data for the subject's known values and finds none in readable form.

## Secrets

- A password is hashed in the public API before the command is built. The command and the
  event carry the hash, or better, the event carries nothing and credentials live in an
  ordinary table outside the event store.
- Tokens, API keys and card data never enter a command. Exchange them for an opaque reference
  first (a payment provider token, a vault reference).
- Any middleware or library that records commands (audit middleware, a logger with payloads,
  an error reporter with arguments) is a second store with the same problem. Filter fields
  or record command names only.
- Derive `Inspect` with `except:` on command and event structs that carry anything sensitive,
  so a crash report does not print it.

## Metadata, logs and other copies

- Dispatch metadata is stored with every event and passed to every handler. Use opaque ids
  (`"actor_id" => user.id`). Never an email, a name, an IP address or a session token.
- Correlation and causation ids are random UUIDs, not derived from user data.
- Logs: log event types, ids and stream ids. Never log event payloads at info level.
- Telemetry and tracing attributes follow the same rule.
- Oban job args created from events follow `elixir-architect:oban-messaging`: ids only.
- Integration events are designed separately and carry the minimum. Never forward a domain
  event as is.
- Backups and database replicas hold everything the primary holds. Their retention and access
  are part of the design.

## Authorisation and access

- Authorise commands before dispatch, in the public API or a router middleware, against
  current data. A read model can be stale by design, so a revoked permission may still appear
  granted there. For decisions that must be current, ask the aggregate (make the rule part of
  `execute/2`) or a strongly consistent source.
- Record the actor in metadata for the audit trail, as an opaque id.
- Query functions enforce the caller's scope like any other context: a balance query filters
  by owner or tenant. Projections are not a way around access control.
- Multi-tenant systems: put the tenant id in every event and every read model row, and filter
  on it in every query. Consider a separate event store schema per tenant when tenants must be
  isolated or erased wholesale.
- Database access: the event store's role is separate from the application's read-model role.
  Humans get read access to the event store only through an audited path, because it contains
  every customer's full history.
- The event store rejects updates and deletes with triggers. Keep the application role from
  being able to alter or drop them, and restrict who can enable hard deletes.
- Commanded's JSON serializer decodes stored keys into atoms. Only data your own code wrote
  may ever be placed in the event store. Never append externally supplied JSON as an event
  without mapping it into a known struct first.

## Review checklist

- [ ] Every event, command and metadata field has a data classification
- [ ] No secrets anywhere in commands, events, metadata, job args or logs
- [ ] Direct personal data is kept out (strategy 1) or encrypted per subject (strategy 2)
- [ ] The erasure process exists as code, is authorised and audited, and has an end-to-end test
- [ ] Read models, snapshots, process manager state and job args are covered by erasure
- [ ] Key table and backups have a retention that meets the erasure deadline
- [ ] Integration events carry no personal data beyond what consumers need
- [ ] Authorisation happens before dispatch and does not rely on a stale projection
- [ ] Hard deletes are disabled unless strategy 3 was chosen, and then guarded
- [ ] The privacy or legal owner has confirmed what must be erased and what must be retained

## References

- EventStore, deleting streams: https://hexdocs.pm/eventstore/usage.html#deleting-streams
- Daniel Lebrero, Kafka, GDPR and Event Sourcing: https://danlebrero.com/2018/04/11/kafka-gdpr-event-sourcing/
- Elixir Forum, when to hash a password in an event-sourced system: https://elixirforum.com/t/when-to-hash-password-in-event-sourced-system/22770
- Erlang `:crypto` AEAD functions: https://www.erlang.org/doc/apps/crypto/crypto.html#crypto_one_time_aead/7
- OWASP Cryptographic Storage Cheat Sheet: https://cheatsheetseries.owasp.org/cheatsheets/Cryptographic_Storage_Cheat_Sheet.html
