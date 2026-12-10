require "securerandom"
require "cgi"

module Ravasta
  module Resources
    # Shared plumbing: each resource is a thin wrapper over HttpClient.
    class Base
      def initialize(http)
        @http = http
      end

      private

      def path_id(value)
        CGI.escape(value.to_s).gsub("+", "%20")
      end

      def body_of(email)
        email.is_a?(SendEmailRequest) ? email.to_h : email
      end

      def new_key
        "ravasta-ruby-#{SecureRandom.hex(16)}"
      end

      def replayed?(headers)
        headers["idempotent-replayed"] == "true"
      end
    end

    class Emails < Base
      # Queue one email. Without +idempotency_key+ a random one is generated:
      # the API replays the stored answer for a repeated key, so an automatic
      # retry can never send the message twice.
      def send_email(email, idempotency_key: nil)
        data, headers = @http.request(
          "POST", "/emails", body: body_of(email), idempotency_key: idempotency_key || new_key, repeatable: true
        )
        EmailReceipt.from_hash(data["data"], replayed: replayed?(headers))
      end

      # Queue up to 100 emails, all or nothing; one receipt each, in order.
      def send_batch(emails, idempotency_key: nil)
        data, headers = @http.request(
          "POST", "/emails/batch", body: { "emails" => emails.map { |e| body_of(e) } },
                                   idempotency_key: idempotency_key || new_key, repeatable: true
        )
        replayed = replayed?(headers)
        data["data"].map { |r| EmailReceipt.from_hash(r, replayed: replayed) }
      end

      def get(email_id)
        data, = @http.request("GET", "/emails/#{path_id(email_id)}", repeatable: true)
        Message.from_hash(data["data"])
      end
    end

    class Events < Base
      # One page of events, newest first (limit 1 to 100, default 25).
      def list(email_id: nil, limit: nil, cursor: nil)
        data, = @http.request(
          "GET", "/events", query: { "email_id" => email_id, "limit" => limit, "cursor" => cursor }, repeatable: true
        )
        pg = data["pagination"] || {}
        Page.new(data: data["data"].map { |e| Event.from_hash(e) }, has_more: pg["has_more"] ? true : false,
                 next_cursor: pg["next_cursor"])
      end

      # Every event across pages as a lazy Enumerator: a page is fetched only
      # when the previous one is used up. An API error is raised from the
      # iteration.
      def iterate(email_id: nil, limit: nil, cursor: nil)
        Enumerator.new do |yielder|
          cur = cursor
          loop do
            page = list(email_id: email_id, limit: limit, cursor: cur)
            page.data.each { |e| yielder << e }
            break if !page.has_more || page.next_cursor.nil? || page.next_cursor.empty?

            cur = page.next_cursor
          end
        end
      end
    end

    class UsageResource < Base
      def get
        data, = @http.request("GET", "/usage", repeatable: true)
        Usage.from_hash(data["data"])
      end
    end

    class Domains < Base
      # Register a domain. Not retried after a 5xx: the API cannot de-duplicate it.
      def create(name)
        data, = @http.request("POST", "/domains", body: { "name" => name })
        Domain.from_hash(data["data"])
      end

      def get(domain_id)
        data, = @http.request("GET", "/domains/#{path_id(domain_id)}", repeatable: true)
        Domain.from_hash(data["data"])
      end

      def dns(domain_id)
        data, = @http.request("GET", "/domains/#{path_id(domain_id)}/dns", repeatable: true)
        data["data"].map { |r| DnsRecord.from_hash(r) }
      end
    end

    class Webhooks < Base
      # Register an endpoint. +signing_secret+ on the result is shown once.
      def create(url, description: nil, event_types: nil)
        body = { "url" => url }
        body["description"] = description if description && !description.empty?
        body["event_types"] = event_types.to_a if event_types && !event_types.to_a.empty?
        data, = @http.request("POST", "/webhooks", body: body)
        Webhook.from_hash(data["data"])
      end
    end
  end
end
