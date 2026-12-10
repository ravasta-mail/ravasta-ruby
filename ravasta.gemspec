require_relative "lib/ravasta/version"

Gem::Specification.new do |s|
  s.name = "ravasta"
  s.version = Ravasta::VERSION
  s.summary = "Ruby client for the Ravasta email API"
  s.description = "Send email, read events and usage, manage domains and webhooks, and verify webhook " \
                  "signatures with the Ravasta developer API. Standard library only."
  s.authors = ["Ravasta"]
  s.homepage = "https://ravasta.com"
  s.license = "MIT"
  s.required_ruby_version = ">= 3.0"
  s.files = Dir["lib/**/*.rb"] + ["README.md", "LICENSE"]
  s.require_paths = ["lib"]
  s.metadata = {
    "rubygems_mfa_required" => "true",
    "source_code_uri" => "https://github.com/ravasta-mail/ravasta-ruby",
    "documentation_uri" => "https://docs.ravasta.com/sdks"
  }
end
