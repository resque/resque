require 'test_helper'
require 'rack/test'
require 'resque/server'

# Regression tests for HTML escaping in resque-web. Every value below is
# attacker-controlled: either reflected straight off the request, or read back
# out of Redis after being written by anyone able to enqueue a job.
describe "Resque web escaping" do
  include Rack::Test::Methods

  # Breaks out of both a double-quoted attribute and a text node.
  PAYLOAD = %q{"><svg onload=alert(1)>}

  # A literal apostrophe survives a URL path untouched by browsers, so it is
  # what actually reaches PATH_INFO and breaks out of a single-quoted attribute.
  PATH_PAYLOAD = "x'onmouseover='alert(1)"

  def app
    Resque::Server.new
  end

  def default_host
    'localhost'
  end

  # Rack 2 and Rack 3 spell some entities differently (&#x27; vs &#39;), so
  # compare against whatever escape_html the app itself is running.
  def assert_escaped(body, payload = PAYLOAD)
    refute_includes body, payload
    assert_includes body, Rack::Utils.escape_html(payload)
  end

  describe "the request path reflected into links" do
    it "escapes the path in the live poll link" do
      get "/overview/#{PATH_PAYLOAD}"

      assert last_response.ok?, last_response.errors
      assert_escaped last_response.body, PATH_PAYLOAD
    end
  end

  describe "the mount point" do
    it "escapes SCRIPT_NAME in asset tags and links" do
      script_name = %q{/t"><i x=}
      worker = Resque::Worker.new('jobs')
      other_host = Resque::Worker.new('jobs')
      other_host.to_s = 'other-host:1:jobs'
      [worker, other_host].each { |w| Resque.data_store.register_worker(w) }
      Resque.data_store.set_worker_payload(
        worker, Resque.encode('queue' => 'jobs', 'run_at' => Time.now.to_s,
                              'payload' => { 'class' => 'SomeJob', 'args' => [] })
      )
      Resque::Failure.create(:payload => { 'class' => 'SomeJob', 'args' => [] },
                             :exception => StandardError.new, :worker => worker, :queue => 'jobs')

      ["/overview", "/queues", "/failed", "/workers", "/working/#{worker}"].each do |path|
        get path, {}, 'SCRIPT_NAME' => script_name

        assert last_response.ok?, last_response.errors
        assert_escaped last_response.body, script_name
      end
    ensure
      Resque::Failure.clear
      [worker, other_host].each { |w| Resque.data_store.unregister_worker(w) { } }
    end
  end

  describe "queue names" do
    it "escapes them in the queue listing" do
      Resque.push(PAYLOAD, 'class' => 'SomeJob', 'args' => [])

      get "/queues"

      assert last_response.ok?, last_response.errors
      assert_escaped last_response.body
    end

    it "escapes them on a queue's own page" do
      get "/queues/#{Rack::Utils.escape_path(PAYLOAD)}"

      assert last_response.ok?, last_response.errors
      assert_escaped last_response.body
    end
  end

  describe "worker identifiers" do
    before do
      @worker = Resque::Worker.new(PAYLOAD)
      @worker.hostname = PAYLOAD
      @worker.to_s = "#{PAYLOAD}:1:#{PAYLOAD}"
      Resque.data_store.register_worker(@worker)
    end

    after { Resque.data_store.unregister_worker(@worker) { } }

    it "escapes them in the worker listing" do
      get "/workers/all"

      assert last_response.ok?, last_response.errors
      assert_escaped last_response.body
    end

    it "escapes them on a worker's own page" do
      get "/workers/#{Rack::Utils.escape_path(@worker.to_s)}"

      assert last_response.ok?, last_response.errors
      assert_escaped last_response.body
    end
  end

  describe "job payloads" do
    it "escapes the job class in a queue listing" do
      Resque.push('jobs', 'class' => PAYLOAD, 'args' => [])

      get "/queues/jobs"

      assert last_response.ok?, last_response.errors
      assert_escaped last_response.body
    end

    it "escapes the job a worker is processing" do
      worker = Resque::Worker.new('jobs')
      Resque.data_store.register_worker(worker)
      Resque.data_store.set_worker_payload(
        worker,
        Resque.encode('queue' => 'jobs', 'run_at' => PAYLOAD,
                      'payload' => { 'class' => PAYLOAD, 'args' => [] })
      )

      get "/working"

      assert last_response.ok?, last_response.errors
      assert_escaped last_response.body
    ensure
      Resque.data_store.unregister_worker(worker) { }
    end
  end

  describe "failed jobs" do
    before do
      worker = Resque::Worker.new(PAYLOAD)
      worker.to_s = "#{PAYLOAD}:1:#{PAYLOAD}"
      exception = begin
        raise PAYLOAD
      rescue => e
        e
      end
      Resque::Failure.create(:payload => { 'class' => PAYLOAD, 'args' => [] },
                             :exception => exception, :worker => worker,
                             :queue => PAYLOAD)
    end

    after { Resque::Failure.clear }

    it "escapes the worker, queue and exception on the failed list" do
      get "/failed"

      assert last_response.ok?, last_response.errors
      assert_escaped last_response.body
    end
  end

  describe "Redis keys and values" do
    before do
      Resque.redis.set(PAYLOAD, PAYLOAD)
      Resque.redis.rpush("list#{PAYLOAD}", PAYLOAD)
    end

    after do
      Resque.redis.del(PAYLOAD)
      Resque.redis.del("list#{PAYLOAD}")
    end

    it "escapes key names in the key listing" do
      get "/stats/keys"

      assert last_response.ok?, last_response.errors
      assert_escaped last_response.body
    end

    it "escapes a string key's value" do
      get "/stats/keys?key=#{Rack::Utils.escape(PAYLOAD)}"

      assert last_response.ok?, last_response.errors
      assert_escaped last_response.body
    end

    it "escapes a list key's values" do
      get "/stats/keys?key=#{Rack::Utils.escape("list#{PAYLOAD}")}"

      assert last_response.ok?, last_response.errors
      assert_escaped last_response.body
    end
  end

  describe "the stats.txt metrics feed" do
    it "is served as text/plain so queue names cannot execute" do
      Resque.push(PAYLOAD, 'class' => 'SomeJob', 'args' => [])

      get "/stats.txt"

      assert last_response.ok?, last_response.errors
      assert_includes last_response.headers['content-type'], 'text/plain'
      refute_includes last_response.headers['content-type'], 'text/html'
    end
  end
end
