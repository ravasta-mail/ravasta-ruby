# ravasta (Ruby)

Ruby 3.0+ client for the Ravasta developer API (`/v1`, API-key authenticated).
No runtime dependencies: it uses the standard library (`net/http`, `json`,
`openssl`, `securerandom`).

```
gem install ravasta
```

## Quick start

```ruby
require "ravasta"

client = Ravasta::Client.new(ENV.fetch("RAVASTA_API_KEY"))
# options: base_url (default https://api.ravasta.com), timeout (30 s per attempt), max_retries (2), transport, sleeper

receipt = client.emails.send_email(
  Ravasta::SendEmailRequest.new(from: "Shop <orders@shop.example>", to: "ann@example.org",
                                subject: "Your order", text: "Thanks!"),
  idempotency_key: "order-42"
)
puts receipt.id, receipt.status # queued
```

`base_url` is the host only; the client adds `/v1`. `Ravasta::Client.from_env`
reads `RAVASTA_API_KEY` and `RAVASTA_BASE_URL`. A plain `Hash` with the API's
field names (`"from"`, `"to"`, ...) works wherever `SendEmailRequest` does.
The send method is `send_email` because `send` is Ruby's own method call.

## Surface

| Call | Endpoint |
| --- | --- |
| `emails.send_email`, `emails.send_batch`, `emails.get` | `POST /v1/emails`, `POST /v1/emails/batch`, `GET /v1/emails/{id}` |
| `events.list`, `events.iterate` | `GET /v1/events` |
| `usage.get` | `GET /v1/usage` |
| `domains.create`, `domains.get`, `domains.dns` | `POST /v1/domains`, `GET /v1/domains/{id}`, `.../dns` |
| `webhooks.create` | `POST /v1/webhooks` |
| `Ravasta.verify_webhook`, `Ravasta.sign_webhook` | signature helpers |

The `/v1` API has no domain list, webhook list, update or delete, so the SDK
has none either. Timestamps are parsed to `Time` (UTC). Models are `Struct`s.

### Templates and attachments

```ruby
client.emails.send_email(Ravasta::SendEmailRequest.new(
  from: "shop@example.org", to: "ann@example.org",
  template_id: "tpl_123", template_data: { first_name: "Ann", fields: { plan: "pro" } }
)) # a template send carries no subject, html or text

client.emails.send_email(Ravasta::SendEmailRequest.new(
  from: "shop@example.org", to: "ann@example.org", subject: "Invoice", text: "Attached.",
  attachments: [Ravasta.attachment("invoice.pdf", File.binread("invoice.pdf"), content_type: "application/pdf")]
)) # up to 10 files, 25 MB together
```

`client.usage.get` includes `credit_balance` (0 from a server that does not send it).

## Idempotency and retries

Sends always carry an `Idempotency-Key` (yours, or `ravasta-ruby-<random>`),
reused on every retry. A replayed answer sets `receipt.replayed`. Requests are
repeated up to `max_retries` (default 2) times with exponential backoff and
full jitter on: 429 (waiting `Retry-After`; over 60 s it is raised instead),
and on 5xx and network errors for GETs and sends. `domains.create` and
`webhooks.create` are not repeated after a 5xx or network error because the
API cannot de-duplicate them; a 429 is always safe to repeat. Redirects are
not followed.

## Errors

All derive from `Ravasta::Error`. HTTP answers raise `Ravasta::APIError`
subclasses (`BadRequestError` 400, `AuthenticationError` 401,
`PermissionDeniedError` 403, `NotFoundError` 404, `ConflictError` 409,
`ValidationError` 422, `RateLimitError` 429, `ServerError` 5xx) with `status`,
`code`, `api_message`, `request_id`, `details` (a list of `FieldError`),
`resource_id` and `retry_after`. A non-JSON answer (a proxy page) gives code
`unexpected_response`. Failures with no HTTP answer raise
`Ravasta::ConnectionError`. The API key is never in errors, `inspect` or `to_s`.

```ruby
begin
  client.emails.send_email(msg)
rescue Ravasta::ValidationError => e
  e.details.each { |d| puts "#{d.field}: #{d.message}" }
end
```

## Pagination

```ruby
client.events.iterate(email_id: receipt.id).each { |event| puts event.type } # lazy Enumerator
page = client.events.list(limit: 50) # page.data, page.has_more, page.next_cursor
```

## Verifying webhooks

Use the raw request body, not re-encoded JSON:

```ruby
begin
  Ravasta.verify_webhook(secret, headers["Webhook-Timestamp"], headers["Webhook-Signature"], raw_body)
rescue Ravasta::WebhookVerificationError
  # respond 400
end
```

The tolerance is 5 minutes either way (`tolerance:` to change).

## Tests and smoke run

```
docker run --rm -v "$PWD:/work" -v ravasta-sdk-ruby-cache:/usr/local/bundle -w /work ruby:3.3-slim \
  sh -c "bundle install --quiet && bundle exec rake test"

RAVASTA_API_KEY=... RAVASTA_BASE_URL=http://localhost:8090 ruby -Ilib examples/smoke.rb
```

The tests run against a local mock server built on `TCPServer`; no network
and no real sleeping.
