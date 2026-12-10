module Ravasta
  # Base class of everything this library raises.
  class Error < StandardError; end

  # No usable HTTP answer: DNS, TCP, TLS or a timeout.
  class ConnectionError < Error; end

  # One invalid input field (the envelope's +details+).
  FieldError = Struct.new(:field, :message)

  # The API answered with a non-2xx status. +code+ is the stable identifier
  # meant for programs; +request_id+ is what support needs; +retry_after+
  # (seconds) is set on 429s.
  class APIError < Error
    attr_reader :status, :code, :request_id, :details, :resource_id, :retry_after

    def initialize(status, code, message, request_id: nil, details: [], resource_id: nil, retry_after: nil)
      suffix = request_id ? " (request #{request_id})" : ""
      super("#{status} #{code}: #{message}#{suffix}")
      @status = status
      @code = code
      @api_message = message
      @request_id = request_id
      @details = details || []
      @resource_id = resource_id
      @retry_after = retry_after
    end

    # The server's message without the status prefix.
    def api_message
      @api_message
    end
  end

  class BadRequestError < APIError; end # 400
  class AuthenticationError < APIError; end # 401
  class PermissionDeniedError < APIError; end # 403
  class NotFoundError < APIError; end # 404
  class ConflictError < APIError; end # 409
  class ValidationError < APIError; end # 422
  class RateLimitError < APIError; end # 429
  class ServerError < APIError; end # 5xx

  ERROR_CLASSES = {
    400 => BadRequestError, 401 => AuthenticationError, 403 => PermissionDeniedError,
    404 => NotFoundError, 409 => ConflictError, 422 => ValidationError, 429 => RateLimitError
  }.freeze

  def self.error_class(status)
    return ServerError if status >= 500

    ERROR_CLASSES.fetch(status, APIError)
  end
end
