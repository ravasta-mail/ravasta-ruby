require_relative "test_helper"

EV = { "email_id" => "e1", "type" => "delivered", "stream" => "transactional", "test_mode" => false,
       "occurred_at" => "2026-01-01T00:00:00Z" }.freeze

def events(*ids)
  ids.map { |i| EV.merge("id" => i) }
end

class ResourcesTest < MockCase
  def test_list_page_and_query
    srv, c = serve(ok(events("a", "b"), 200, {}, { "has_more" => true, "next_cursor" => "c2" }))
    pg = c.events.list(email_id: "e1", limit: 2)
    assert_equal [2, true, "c2"], [pg.data.size, pg.has_more, pg.next_cursor]
    assert_equal "/v1/events?email_id=e1&limit=2", srv.requests[0][:path]
    assert_equal Time.utc(2026, 1, 1), pg.data[0].occurred_at
  end

  def test_iterate_follows_cursors_lazily
    srv, c = serve(
      ok(events("a", "b"), 200, {}, { "has_more" => true, "next_cursor" => "c2" }),
      ok(events("c"), 200, {}, { "has_more" => false })
    )
    en = c.events.iterate(limit: 2)
    assert_kind_of Enumerator, en
    assert_equal 0, srv.requests.size # nothing fetched until used
    assert_equal "a", en.first.id
    assert_equal 1, srv.requests.size # the second page is not fetched for the first element
    srv, c = serve(
      ok(events("a", "b"), 200, {}, { "has_more" => true, "next_cursor" => "c2" }),
      ok(events("c"), 200, {}, { "has_more" => false })
    )
    assert_equal %w[a b c], c.events.iterate(limit: 2).map(&:id)
    assert_includes srv.requests.last[:path], "cursor=c2"
  end

  def test_iterate_raises_api_error
    _, c = serve(err(403, "insufficient_scope"))
    assert_raises(Ravasta::PermissionDeniedError) { c.events.iterate.to_a }
  end

  def test_usage_dns_webhook
    _, c = serve(ok({ "period_start" => "2026-01-01T00:00:00Z", "period_end" => "2026-02-01T00:00:00Z",
                      "emails_submitted" => 10, "emails_sent" => 9, "monthly_quota" => 1000, "remaining" => 990,
                      "credit_balance" => 40 }))
    usage = c.usage.get
    assert_equal [990, 40], [usage.remaining, usage.credit_balance]
    rec = { "purpose" => "spf", "type" => "TXT", "name" => "a.test", "value" => "v=spf1", "status" => "pending",
            "last_checked_at" => nil, "problem_code" => "not_found" }
    srv, c = serve(ok([rec]))
    r = c.domains.dns("d1")[0]
    assert_equal ["not_found", nil, "/v1/domains/d1/dns"], [r.problem_code, r.last_checked_at, srv.requests[0][:path]]
    srv, c = serve(ok({ "id" => "w1", "url" => "https://h.test/x", "description" => "", "event_types" => [],
                        "enabled" => true, "created_at" => "2026-01-01T00:00:00Z", "signing_secret" => "whsec_x" }, 201))
    w = c.webhooks.create("https://h.test/x")
    assert_equal ["whsec_x", '{"url":"https://h.test/x"}'], [w.signing_secret, srv.requests[0][:body]]
  end

  def test_domain_create_and_get_parse_times
    srv, c = serve(ok(DOMAIN_FULL, 201))
    d = c.domains.create("a.test")
    assert_equal '{"name":"a.test"}', srv.requests[0][:body]
    assert_equal [Time.utc(2026, 1, 1), 1], [d.created_at, d.dns_records.size]
  end

  DOMAIN_FULL = { "id" => "d1", "name" => "a.test", "status" => "pending", "sending_enabled" => false,
                  "created_at" => "2026-01-01T00:00:00Z", "future_field" => 1,
                  "dns_records" => [{ "purpose" => "spf", "type" => "TXT", "name" => "a", "value" => "v",
                                      "status" => "pending" }] }.freeze
end

# Vector computed with the algorithm of services/core/internal/webhooks.Sign.
class WebhookTest < Minitest::Test
  SECRET = "whsec_testsecret0123456789".freeze
  BODY = '{"id":"evt_1","type":"email.delivered"}'.freeze
  SIG = "v1=e75940b1ca99f98bdf45ae27fa0662cbc4d2baa8f2ba081779190809f71ac549".freeze
  TS = 1_700_000_000

  def test_known_vector
    assert_equal SIG, Ravasta.sign_webhook(SECRET, TS, BODY)
  end

  def test_accepts
    Ravasta.verify_webhook(SECRET, TS.to_s, SIG, BODY, now: TS + 60)
    Ravasta.verify_webhook(SECRET, TS.to_s, SIG, BODY.b, now: TS)
    Ravasta.verify_webhook(SECRET, TS.to_s, "v1=00 #{SIG}", BODY, now: TS) # rotation list
    Ravasta.verify_webhook(SECRET, TS.to_s, SIG, BODY, now: TS + 300) # edge of window
  end

  def test_rejects
    bad = {
      "wrong secret" => { secret: "whsec_other" }, "tampered body" => { body: "#{BODY} " },
      "timestamp swapped" => { ts: (TS + 1).to_s }, "garbage timestamp" => { ts: "soon" },
      "empty signature" => { sig: "" }, "too old" => { now: TS + 301 }, "too far in future" => { now: TS - 301 },
      "nil signature" => { sig: nil }
    }
    bad.each do |name, over|
      a = { secret: SECRET, ts: TS.to_s, sig: SIG, body: BODY, now: TS }.merge(over)
      assert_raises(Ravasta::WebhookVerificationError, name) do
        Ravasta.verify_webhook(a[:secret], a[:ts], a[:sig], a[:body], now: a[:now])
      end
    end
  end

  def test_error_is_ravasta_error
    assert_operator Ravasta::WebhookVerificationError, :<, Ravasta::Error
  end
end
