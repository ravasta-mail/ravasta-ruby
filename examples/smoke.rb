# Send one email. Needs RAVASTA_API_KEY; RAVASTA_BASE_URL, RAVASTA_FROM, RAVASTA_TO are optional.
#   RAVASTA_API_KEY=... RAVASTA_BASE_URL=http://localhost:8090 ruby -Ilib examples/smoke.rb
require "ravasta"

abort "set RAVASTA_API_KEY" if ENV["RAVASTA_API_KEY"].to_s.empty?

client = Ravasta::Client.from_env
begin
  receipt = client.emails.send_email(
    Ravasta::SendEmailRequest.new(
      from: ENV.fetch("RAVASTA_FROM", "orders@shop.test"),
      to: ENV.fetch("RAVASTA_TO", "ann@example.org"),
      subject: "Ravasta Ruby SDK smoke test",
      text: "It works."
    )
  )
rescue Ravasta::Error => e
  abort "send failed: #{e.message}"
end
puts "queued #{receipt.id}"
