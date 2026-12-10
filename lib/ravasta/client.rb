module Ravasta
  DEFAULT_BASE_URL = "https://api.ravasta.com".freeze

  # Client for the Ravasta developer API.
  #
  # +base_url+ is the host only ("http://localhost:8090"); "/v1" is added.
  # +transport+ replaces the Net::HTTP layer (see HttpClient). +sleeper+ is
  # called with the seconds to wait before a retry (tests inject a recorder).
  class Client
    attr_reader :emails, :events, :usage, :domains, :webhooks

    def initialize(api_key, base_url: DEFAULT_BASE_URL, timeout: 30.0, max_retries: 2, transport: nil, sleeper: nil)
      raise ArgumentError, "api_key is required" if api_key.nil? || api_key.to_s.empty?

      http = HttpClient.new(api_key.to_s, base_url, timeout, max_retries, transport, sleeper)
      @emails = Resources::Emails.new(http)
      @events = Resources::Events.new(http)
      @usage = Resources::UsageResource.new(http)
      @domains = Resources::Domains.new(http)
      @webhooks = Resources::Webhooks.new(http)
    end

    # Build from RAVASTA_API_KEY and optionally RAVASTA_BASE_URL.
    def self.from_env(**opts)
      opts[:base_url] ||= ENV.fetch("RAVASTA_BASE_URL", DEFAULT_BASE_URL)
      new(ENV.fetch("RAVASTA_API_KEY"), **opts)
    end

    # The key must never show up in logs or dumps.
    def inspect
      "#<Ravasta::Client api_key=***>"
    end
    alias to_s inspect
  end
end
