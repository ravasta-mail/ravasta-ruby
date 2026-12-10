require "time"

module Ravasta
  # Plain value objects built from the API's JSON. Unknown fields are ignored
  # so a newer server never breaks an older client. Timestamps are Time (UTC).
  module Parse
    module_function

    def time(value)
      value.nil? ? nil : Time.iso8601(value).utc
    end

    def pick(struct, hash)
      struct.members.each_with_object({}) { |m, out| out[m] = hash[m.to_s] if hash.key?(m.to_s) }
    end
  end

  # One message. Give +subject+ with +html+, +text+ or both; or give
  # +template_id+ alone, which sends that template's published version with
  # its merge tags filled from +template_data+ (first_name, last_name, email,
  # fields). +to+, +cc+, +bcc+ and +reply_to+ take a string or an array.
  # +attachments+: up to 10 files, 25 MB together, each a Hash with filename,
  # content (base64; see Ravasta.attachment) and optionally content_type and
  # content_id. A plain Hash with the API's field names works wherever a
  # SendEmailRequest does.
  SendEmailRequest = Struct.new(
    :from, :to, :subject, :cc, :bcc, :reply_to, :html, :text, :headers, :tags,
    :stream, :template_id, :template_data, :attachments,
    keyword_init: true
  ) do
    def to_h
      each_pair.each_with_object({}) do |(k, v), out|
        next if v.nil?

        out[k.to_s] = %i[to cc bcc reply_to].include?(k) && !v.is_a?(String) ? v.to_a : v
      end
    end
  end

  # Build an attachment entry from raw bytes.
  def self.attachment(filename, data, content_type: nil, content_id: nil)
    out = { "filename" => filename, "content" => [data.to_s.b].pack("m0") }
    out["content_type"] = content_type if content_type
    out["content_id"] = content_id if content_id
    out
  end

  # +replayed+ is true when the Idempotent-Replayed header was set.
  EmailReceipt = Struct.new(:id, :status, :stream, :test_mode, :replayed, keyword_init: true) do
    def self.from_hash(h, replayed: false)
      new(**Parse.pick(self, h), replayed: replayed)
    end
  end

  MessageRecipient = Struct.new(
    :email, :type, :status, :reason, :accepted_at, :delivered_at, :hard_bounced_at,
    :soft_bounced_at, :complained_at, :cancelled_at, :failed_at, keyword_init: true
  ) do
    def self.from_hash(h)
      data = Parse.pick(self, h)
      data.each_key { |k| data[k] = Parse.time(data[k]) if k.to_s.end_with?("_at") }
      new(**data)
    end
  end

  Message = Struct.new(
    :id, :status, :stream, :from, :subject, :to, :recipient_count, :test_mode,
    :submitted_at, :reason, :recipients, keyword_init: true
  ) do
    def self.from_hash(h)
      data = Parse.pick(self, h)
      data[:submitted_at] = Parse.time(h["submitted_at"])
      data[:recipients] = (h["recipients"] || []).map { |r| MessageRecipient.from_hash(r) }
      new(**data)
    end
  end

  Event = Struct.new(:id, :email_id, :type, :stream, :test_mode, :occurred_at, :recipient, :detail, keyword_init: true) do
    def self.from_hash(h)
      data = Parse.pick(self, h)
      data[:occurred_at] = Parse.time(h["occurred_at"])
      new(**data)
    end
  end

  # One page of a list. +next_cursor+ is nil when +has_more+ is false.
  Page = Struct.new(:data, :has_more, :next_cursor, keyword_init: true)

  # +credit_balance+: prepaid credits that can be spent now; +remaining+
  # already includes them. Reads as 0 from a server that does not send it.
  Usage = Struct.new(
    :period_start, :period_end, :emails_submitted, :emails_sent, :monthly_quota, :remaining, :credit_balance,
    keyword_init: true
  ) do
    def self.from_hash(h)
      data = Parse.pick(self, h)
      data[:period_start] = Parse.time(h["period_start"])
      data[:period_end] = Parse.time(h["period_end"])
      data[:credit_balance] = h["credit_balance"] || 0
      new(**data)
    end
  end

  DnsRecord = Struct.new(
    :purpose, :type, :name, :value, :status, :last_checked_at, :priority, :problem, :problem_code,
    keyword_init: true
  ) do
    def self.from_hash(h)
      data = Parse.pick(self, h)
      data[:last_checked_at] = Parse.time(h["last_checked_at"])
      new(**data)
    end
  end

  Domain = Struct.new(
    :id, :name, :status, :sending_enabled, :created_at, :verified_at, :last_checked_at, :dns_records,
    keyword_init: true
  ) do
    def self.from_hash(h)
      data = Parse.pick(self, h)
      %w[created_at verified_at last_checked_at].each { |k| data[k.to_sym] = Parse.time(h[k]) }
      data[:dns_records] = (h["dns_records"] || []).map { |r| DnsRecord.from_hash(r) }
      new(**data)
    end
  end

  # +signing_secret+ is present only in the response to creating it.
  Webhook = Struct.new(
    :id, :url, :description, :event_types, :enabled, :created_at, :last_event_status, :signing_secret,
    keyword_init: true
  ) do
    def self.from_hash(h)
      data = Parse.pick(self, h)
      data[:created_at] = Parse.time(h["created_at"])
      new(**data)
    end
  end
end
