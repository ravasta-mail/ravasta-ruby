require "json"
require "net/http"
require "openssl"
require "timeout"
require "uri"

module Ravasta
  # HTTP transport with retries. Standard library only.
  class HttpClient
    BACKOFF_BASE = 0.5
    BACKOFF_CAP = 8.0
    MAX_RETRY_AFTER = 60.0 # a longer wait is reported to the caller, not slept through

    NETWORK_ERRORS = [
      IOError, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, EOFError,
      Net::ProtocolError
    ].freeze

    # A transport is a callable taking (method, url, headers, body, timeout)
    # and returning [status, response headers with lower-case names, body
    # String]. Connection problems must raise one of NETWORK_ERRORS.
    # Net::HTTP does not follow redirects by itself, and neither does this.
    DEFAULT_TRANSPORT = lambda do |method, url, headers, body, timeout|
      uri = URI(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.max_retries = 0 # Net::HTTP would silently repeat idempotent requests; the SDK owns retries
      http.open_timeout = http.read_timeout = http.write_timeout = timeout
      req = Net::HTTPGenericRequest.new(method, !body.nil?, true, uri.request_uri, headers)
      req.body = body if body
      res = http.start { |h| h.request(req) }
      resp_headers = {}
      res.each_header { |k, v| resp_headers[k.downcase] = v }
      [res.code.to_i, resp_headers, res.body.to_s]
    end

    def initialize(api_key, base_url, timeout, max_retries, transport, sleeper)
      @api_key = api_key # never logged, never in an exception
      @base = base_url.to_s.sub(%r{/+\z}, "") + "/v1"
      @timeout = timeout
      @max_retries = max_retries
      @transport = transport || DEFAULT_TRANSPORT
      @sleeper = sleeper || ->(seconds) { sleep(seconds) }
    end

    def inspect
      "#<#{self.class.name}>"
    end
    alias to_s inspect

    # Returns [decoded JSON envelope, response headers]. +repeatable+ says a
    # 5xx or network error may be retried: true for GETs and for sends that
    # carry an idempotency key. A 429 is retried for any request, since it was
    # refused before it ran.
    def request(method, path, query: nil, body: nil, idempotency_key: nil, repeatable: false)
      url = @base + path
      params = (query || {}).reject { |_, v| v.nil? }
      url += "?" + URI.encode_www_form(params) unless params.empty?
      headers = {
        "Authorization" => "Bearer #{@api_key}",
        "User-Agent" => "ravasta-ruby/#{VERSION}",
        "Accept" => "application/json"
      }
      payload = nil
      unless body.nil?
        payload = JSON.generate(body)
        headers["Content-Type"] = "application/json"
      end
      headers["Idempotency-Key"] = idempotency_key if idempotency_key && !idempotency_key.empty?

      (@max_retries + 1).times do |attempt|
        last = attempt >= @max_retries
        begin
          status, resp_headers, raw = @transport.call(method, url, headers, payload, @timeout)
        rescue *NETWORK_ERRORS => e
          if repeatable && !last
            @sleeper.call(backoff(attempt))
            next
          end
          raise ConnectionError, "connection failed: #{e.class.name}"
        end
        return [raw.nil? || raw.empty? ? {} : decode(raw), resp_headers] if status >= 200 && status < 300

        err = parse_error(status, resp_headers, raw)
        if !last && retry?(err, repeatable)
          @sleeper.call(err.retry_after && err.retry_after.positive? ? err.retry_after : backoff(attempt))
          next
        end
        raise err
      end
    end

    private

    def decode(raw)
      JSON.parse(raw)
    rescue JSON::ParserError
      raise ConnectionError, "connection failed: unreadable response"
    end

    def retry?(err, repeatable)
      return err.retry_after.nil? || err.retry_after <= MAX_RETRY_AFTER if err.status == 429

      err.status >= 500 && repeatable
    end

    # Exponential with full jitter, so failed clients do not retry together.
    def backoff(attempt)
      rand * [BACKOFF_CAP, BACKOFF_BASE * (2**attempt)].min
    end

    def parse_error(status, headers, raw)
      code = "unexpected_response"
      message = "HTTP #{status}"
      request_id = headers["x-request-id"]
      details = []
      resource_id = nil
      begin
        env = JSON.parse(raw.to_s)["error"]
        c = env["code"]
        m = env["message"]
        raise TypeError unless c.is_a?(String) && m.is_a?(String)

        code = c
        message = m
        request_id = env["request_id"] || request_id
        details = (env["details"] || []).map { |d| FieldError.new(d["field"], d["message"]) }
        resource_id = env["resource_id"]
      rescue JSON::ParserError, TypeError, NoMethodError
        code = "unexpected_response"
        message = "HTTP #{status}"
        details = []
      end
      retry_after = begin
        Float(headers["retry-after"])
      rescue ArgumentError, TypeError
        nil
      end
      Ravasta.error_class(status).new(
        status, code, message, request_id: request_id, details: details, resource_id: resource_id,
                               retry_after: retry_after
      )
    end
  end
end
