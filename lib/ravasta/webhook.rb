require "openssl"

module Ravasta
  # The delivery is not authentic or is too old to trust.
  class WebhookVerificationError < Error; end

  # Mirrors services/core/internal/webhooks/signature.go: the MAC is
  # HMAC-SHA256 over "<unix seconds>.<raw body>" keyed with the whole secret
  # string (prefix included), sent as "Webhook-Signature: v1=<hex>".
  module WebhookSignature
    HEADER_ID = "Webhook-Id".freeze
    HEADER_TIMESTAMP = "Webhook-Timestamp".freeze
    HEADER_SIGNATURE = "Webhook-Signature".freeze
    TOLERANCE_SECONDS = 300 # five minutes, either direction

    module_function

    def sign(secret, timestamp, body)
      mac = OpenSSL::HMAC.hexdigest("SHA256", secret.to_s, "#{Integer(timestamp)}.".b + body.to_s.b)
      "v1=#{mac}"
    end

    # Raises WebhookVerificationError unless the delivery checks out. +body+
    # must be the raw request body. The signature header may list several
    # space-separated signatures (secret rotation); one match is enough.
    def verify(secret, timestamp_header, signature_header, body, tolerance: TOLERANCE_SECONDS, now: nil)
      ts = begin
        Integer(timestamp_header.to_s.strip, 10)
      rescue ArgumentError, TypeError
        raise WebhookVerificationError, "invalid timestamp"
      end
      expected = sign(secret, ts, body)
      matched = false
      signature_header.to_s.split.each do |candidate|
        # No early exit, so timing does not reveal which candidate matched.
        matched = true if secure_equal?(candidate, expected)
      end
      raise WebhookVerificationError, "signature does not match" unless matched

      current = now.nil? ? Time.now.to_f : now.to_f
      raise WebhookVerificationError, "timestamp is outside the replay window" if (current - ts).abs > tolerance

      nil
    end

    def secure_equal?(a, b)
      a = a.b
      b = b.b
      return false unless a.bytesize == b.bytesize

      if OpenSSL.respond_to?(:fixed_length_secure_compare)
        OpenSSL.fixed_length_secure_compare(a, b)
      else
        diff = 0
        a.bytes.zip(b.bytes) { |x, y| diff |= x ^ y }
        diff.zero?
      end
    end
  end

  def self.sign_webhook(secret, timestamp, body)
    WebhookSignature.sign(secret, timestamp, body)
  end

  def self.verify_webhook(secret, timestamp_header, signature_header, body, **opts)
    WebhookSignature.verify(secret, timestamp_header, signature_header, body, **opts)
  end
end
