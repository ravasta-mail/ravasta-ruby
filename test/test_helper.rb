require "minitest/autorun"
require "json"
require "socket"
require "ravasta"

# A scripted local HTTP server on TCPServer: answers requests with queued
# steps in order. The last step repeats once the script runs out.
class Step
  attr_reader :status, :headers, :raw, :drop

  def initialize(status: 200, body: nil, headers: {}, raw: nil, drop: false)
    @status = status
    @headers = headers
    @drop = drop
    @raw = raw || JSON.generate(body || {})
  end
end

def ok(data, status = 200, headers = {}, pagination = nil)
  body = { "data" => data }
  body["pagination"] = pagination if pagination
  Step.new(status: status, body: body, headers: headers)
end

def err(status, code, message = "boom", headers: {}, details: nil)
  e = { "code" => code, "message" => message, "request_id" => "req_1" }
  e["details"] = details if details
  Step.new(status: status, body: { "error" => e }, headers: headers)
end

class MockServer
  attr_reader :requests, :url, :slept

  def initialize(*steps)
    @steps = steps
    @requests = []
    @slept = []
    @lock = Mutex.new
    @server = TCPServer.new("127.0.0.1", 0)
    @url = "http://127.0.0.1:#{@server.addr[1]}"
    @thread = Thread.new do
      loop do
        sock = @server.accept
        Thread.new(sock) { |s| serve(s) }
      end
    rescue IOError, Errno::EBADF
      nil
    end
  end

  def client(**opts)
    opts[:base_url] ||= @url
    Ravasta::Client.new("ravasta_live_secretkey", sleeper: ->(s) { @slept << s }, **opts)
  end

  def close
    @server.close
    @thread.kill
  end

  private

  def serve(sock)
    request_line = sock.gets or return
    method, path, = request_line.split(" ")
    headers = {}
    while (line = sock.gets) && line != "\r\n"
      k, v = line.chomp.split(": ", 2)
      headers[k.downcase] = v
    end
    length = headers["content-length"].to_i
    body = length.positive? ? sock.read(length) : ""
    step = @lock.synchronize do
      i = [@requests.size, @steps.size - 1].min
      @requests << { method: method, path: path, headers: headers, body: body }
      @steps[i]
    end
    if step.drop
      sock.close
      return
    end
    head = +"HTTP/1.1 #{step.status} X\r\nContent-Type: application/json\r\nContent-Length: #{step.raw.bytesize}\r\nConnection: close\r\n"
    step.headers.each { |k, v| head << "#{k}: #{v}\r\n" }
    sock.write(head << "\r\n" << step.raw)
    sock.close
  rescue IOError, SystemCallError
    nil
  end
end

class MockCase < Minitest::Test
  def serve(*steps)
    srv = MockServer.new(*steps)
    (@servers ||= []) << srv
    [srv, srv.client]
  end

  def teardown
    (@servers || []).each(&:close)
  end
end
