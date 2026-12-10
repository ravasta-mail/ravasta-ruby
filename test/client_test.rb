require_relative "test_helper"

RECEIPT = { "id" => "e1", "status" => "queued", "stream" => "transactional", "test_mode" => false }.freeze
MSG = Ravasta::SendEmailRequest.new(from: "a@x.test", to: "b@y.test", subject: "Hi", text: "yo")
DOMAIN = { "id" => "d1", "name" => "a.test", "status" => "pending", "sending_enabled" => false,
           "created_at" => "2026-01-01T00:00:00Z" }.freeze

class SendTest < MockCase
  def test_send_headers_body_and_replay_flag
    srv, c = serve(ok(RECEIPT, 202, { "Idempotent-Replayed" => "true" }))
    r = c.emails.send_email(MSG)
    assert_equal ["e1", true], [r.id, r.replayed]
    req = srv.requests[0]
    assert_equal "/v1/emails", req[:path]
    assert_equal "Bearer ravasta_live_secretkey", req[:headers]["authorization"]
    assert_equal "ravasta-ruby/0.1.0", req[:headers]["user-agent"]
    assert_equal "application/json", req[:headers]["accept"]
    assert_equal "application/json", req[:headers]["content-type"]
    body = JSON.parse(req[:body])
    assert_equal({ "from" => "a@x.test", "to" => "b@y.test", "subject" => "Hi", "text" => "yo" }, body)
  end

  def test_idempotency_key_given_and_generated
    srv, c = serve(ok(RECEIPT, 202))
    c.emails.send_email(MSG, idempotency_key: "order-42")
    c.emails.send_email({ "from" => "a@x.test", "to" => ["b@y.test"], "subject" => "s", "text" => "t" })
    assert_equal "order-42", srv.requests[0][:headers]["idempotency-key"]
    assert srv.requests[1][:headers]["idempotency-key"].start_with?("ravasta-ruby-")
  end

  def test_batch_and_get
    srv, c = serve(ok([RECEIPT, RECEIPT], 202))
    assert_equal 2, c.emails.send_batch([MSG, MSG]).size
    assert_equal "/v1/emails/batch", srv.requests[0][:path]
    assert_equal 2, JSON.parse(srv.requests[0][:body])["emails"].size
    assert srv.requests[0][:headers]["idempotency-key"].start_with?("ravasta-ruby-")
    srv, c = serve(ok({
      "id" => "e1", "status" => "delivered", "stream" => "transactional", "from" => "a@x.test", "subject" => "s",
      "to" => "b@y.test", "recipient_count" => 1, "test_mode" => false, "submitted_at" => "2026-01-02T03:04:05Z",
      "recipients" => [{ "email" => "b@y.test", "type" => "to", "status" => "delivered",
                         "delivered_at" => "2026-01-02T03:04:09Z" }]
    }))
    m = c.emails.get("e1")
    assert_equal ["a@x.test", 9, nil], [m.from, m.recipients[0].delivered_at.sec, m.recipients[0].failed_at]
    assert m.submitted_at.utc?
    assert_equal "/v1/emails/e1", srv.requests[0][:path]
  end

  def test_template_send_body_and_attachment
    srv, c = serve(ok({ "id" => "e1", "status" => "queued", "stream" => "marketing", "test_mode" => false }, 202))
    data = { "first_name" => "Asha", "fields" => { "seats" => 3 } }
    c.emails.send_email(Ravasta::SendEmailRequest.new(from: "a@x.test", to: ["b@y.test"], template_id: "t1",
                                                      template_data: data,
                                                      attachments: [Ravasta.attachment("a.txt", "hi", content_type: "text/plain")]))
    assert_equal({ "from" => "a@x.test", "to" => ["b@y.test"], "template_id" => "t1", "template_data" => data,
                   "attachments" => [{ "filename" => "a.txt", "content" => "aGk=", "content_type" => "text/plain" }] },
                 JSON.parse(srv.requests[0][:body]))
  end
end

class ErrorTest < MockCase
  def test_each_error_class
    cases = [
      [400, "invalid_json", Ravasta::BadRequestError], [401, "invalid_api_key", Ravasta::AuthenticationError],
      [403, "insufficient_scope", Ravasta::PermissionDeniedError], [404, "not_found", Ravasta::NotFoundError],
      [409, "domain_exists", Ravasta::ConflictError], [422, "validation_failed", Ravasta::ValidationError],
      [429, "rate_limited", Ravasta::RateLimitError], [500, "internal_error", Ravasta::ServerError],
      [418, "teapot", Ravasta::APIError]
    ]
    cases.each do |status, code, klass|
      srv = MockServer.new(err(status, code))
      (@servers ||= []) << srv
      e = assert_raises(klass) { srv.client(max_retries: 0).usage.get }
      assert_equal [status, code, "req_1"], [e.status, e.code, e.request_id]
      assert_kind_of Ravasta::APIError, e
      assert_kind_of Ravasta::Error, e
      assert_equal klass, e.class
    end
  end

  def test_details_and_resource_id
    srv, c = serve(Step.new(status: 422, body: { "error" => { "code" => "validation_failed", "message" => "bad",
      "resource_id" => "r9", "details" => [{ "field" => "emails[3].to", "message" => "required" }] } }))
    e = assert_raises(Ravasta::ValidationError) { c.emails.send_email(MSG) }
    assert_equal ["emails[3].to", "required"], [e.details[0].field, e.details[0].message]
    assert_equal "r9", e.resource_id
    assert_equal 1, srv.requests.size
  end

  def test_non_envelope_error
    _, c = serve(Step.new(status: 400, raw: "<html>nope</html>", headers: { "X-Request-Id" => "gw-9" }))
    e = assert_raises(Ravasta::BadRequestError) { c.usage.get }
    assert_equal ["unexpected_response", "gw-9", 400], [e.code, e.request_id, e.status]
  end

  def test_connection_error_hides_key
    srv = MockServer.new(Step.new(drop: true))
    (@servers ||= []) << srv
    c = srv.client(max_retries: 1)
    e = assert_raises(Ravasta::ConnectionError) { c.usage.get }
    assert_equal 2, srv.requests.size
    refute_includes e.message + c.inspect + c.to_s, "secretkey"
  end

  def test_redirects_not_followed
    srv, c = serve(Step.new(status: 302, headers: { "Location" => "http://127.0.0.1:1/x" }, raw: ""))
    e = assert_raises(Ravasta::APIError) { c.usage.get }
    assert_equal 302, e.status
    assert_equal 1, srv.requests.size
  end
end

class RetryTest < MockCase
  USAGE = { "emails_sent" => 5, "remaining" => 1, "period_start" => "2026-01-01T00:00:00Z",
            "period_end" => "2026-02-01T00:00:00Z", "emails_submitted" => 5, "monthly_quota" => 9 }.freeze

  def test_429_honours_retry_after
    srv, c = serve(err(429, "rate_limited", headers: { "Retry-After" => "3" }), ok(USAGE))
    u = c.usage.get
    assert_equal [5, 0], [u.emails_sent, u.credit_balance]
    assert_equal [3.0], srv.slept
  end

  def test_429_longer_than_cap_is_raised
    srv, c = serve(err(429, "rate_limited", headers: { "Retry-After" => "600" }))
    e = assert_raises(Ravasta::RateLimitError) { c.usage.get }
    assert_equal [600.0, [], 1], [e.retry_after, srv.slept, srv.requests.size]
  end

  def test_5xx_retry_of_keyed_send_reuses_key
    srv, c = serve(err(503, "unavailable"), ok(RECEIPT, 202))
    c.emails.send_email(MSG)
    keys = srv.requests.map { |r| r[:headers]["idempotency-key"] }
    assert_equal 2, keys.size
    assert_equal keys[0], keys[1]
    assert_operator srv.slept[0], :<=, 0.5
  end

  def test_get_retried_on_5xx_and_network_error
    srv, c = serve(Step.new(drop: true), err(500, "internal_error"), ok(DOMAIN))
    assert_equal "d1", c.domains.get("d1").id
    assert_equal 3, srv.requests.size
    assert_equal 2, srv.slept.size
  end

  def test_unkeyed_writes_not_repeated_after_5xx_or_network_error_but_429_is
    srv, c = serve(err(500, "internal_error"), ok(DOMAIN, 201))
    assert_raises(Ravasta::ServerError) { c.domains.create("a.test") }
    assert_equal 1, srv.requests.size
    srv, c = serve(Step.new(drop: true), ok({}, 201))
    assert_raises(Ravasta::ConnectionError) { c.webhooks.create("https://h.test/x") }
    assert_equal 1, srv.requests.size
    srv, c = serve(err(429, "rate_limited"), ok(DOMAIN, 201))
    assert_equal "d1", c.domains.create("a.test").id
    assert_equal 2, srv.requests.size
    refute srv.requests[0][:headers].key?("idempotency-key")
  end

  def test_gives_up_after_max_retries
    srv, c = serve(err(503, "unavailable"))
    assert_raises(Ravasta::ServerError) { c.usage.get }
    assert_equal 3, srv.requests.size
  end

  def test_other_4xx_not_retried
    srv, c = serve(err(404, "not_found"))
    assert_raises(Ravasta::NotFoundError) { c.usage.get }
    assert_equal 1, srv.requests.size
  end
end

class SecretTest < MockCase
  def test_key_not_leaked
    srv, c = serve(err(401, "invalid_api_key"))
    e = assert_raises(Ravasta::AuthenticationError) { c.usage.get }
    dump = [e.message, e.inspect, e.to_s, c.inspect, c.to_s, c.emails.inspect, c.usage.inspect].join(" ")
    refute_includes dump, "secretkey"
    refute_includes c.instance_variable_get(:@emails).instance_variable_get(:@http).inspect, "secretkey"
    assert_equal 1, srv.requests.size
  end

  def test_requires_key
    assert_raises(ArgumentError) { Ravasta::Client.new("") }
  end
end
