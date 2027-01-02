require 'test_helper'
require 'rack/test'
require 'resque/server'
require 'resque/failure/redis_multi_queue'

describe "Resque web" do
  include Rack::Test::Methods

  def app
    Resque::Server.new
  end

  def default_host
    'localhost'
  end

  def create_failure
    Resque::Failure.create(exception: StandardError.new('boom'), worker: Resque::Worker.new(:jobs),
                           queue: 'jobs', payload: { 'class' => 'SomeJob', 'args' => [] })
  end

  it "reports failures across queues in the stats feed" do
    with_failure_backend Resque::Failure::RedisMultiQueue do
      %w[mail jobs].each do |queue|
        Resque::Failure.create(
          exception: StandardError.new("boom"),
          worker: Resque::Worker.new(queue),
          queue: queue, payload: { "class" => "SomeJob", "args" => [] }
        )
      end

      assert_equal 2, Resque::Failure.count
      get "/stats.txt"
      assert_includes last_response.body.lines.map(&:chomp), "resque.failed+=2"
    end
  end

  it "shows full queue names with colons on both worker pages" do
    worker = Resque::Worker.new("jobs:urgent", "jobs:low")
    worker.register_worker

    ["/workers/all", "/workers/#{Rack::Utils.escape_path(worker.to_s)}"].each do |path|
      get path
      assert last_response.ok?, last_response.errors
      assert_includes last_response.body, ">jobs:urgent</a>"
      assert_includes last_response.body, ">jobs:low</a>"
    end
  end

  it "shows the outage page when Redis is unavailable" do
    Resque.stubs(:queues).raises(::Redis::CannotConnectError)

    ["/overview", "/overview.poll"].each do |path|
      get path
      assert_equal 503, last_response.status, path
      assert_includes CGI.unescapeHTML(last_response.body),
                      "Can't connect to Redis!"
    end
  end

  # Root path test
  describe "on GET to /" do
    before { get "/" }

    it "redirect to overview" do
      follow_redirect!
    end
  end

  # Global overview
  describe "on GET to /overview" do
    before { get "/overview" }

    it "should at least display 'queues'" do
      assert last_response.body.include?('Queues')
    end
  end

  describe "With append-prefix option on GET to /overview" do
    reverse_proxy_prefix = 'proxy_site/resque'

    before do
      Resque::Server.url_prefix = reverse_proxy_prefix
      get "/overview"
    end

    after { Resque::Server.url_prefix = nil }

    it "should contain reverse proxy prefix for asset urls and links" do
      assert CGI.unescapeHTML(last_response.body).include?(reverse_proxy_prefix)
    end
  end

  describe "on a state-changing request" do
    before do
      Resque::Job.create(:jobs, 'SomeJob')
      create_failure
    end

    it "rejects cross-site browser requests" do
      [
        { 'HTTP_SEC_FETCH_SITE' => 'cross-site' },
        { 'HTTP_SEC_FETCH_SITE' => 'same-site' },
        { 'HTTP_SEC_FETCH_SITE' => 'cross-site', 'HTTP_ORIGIN' => 'http://localhost' },
        { 'HTTP_ORIGIN' => 'http://evil.example' },
        { 'HTTP_ORIGIN' => 'https://localhost' },
        { 'HTTP_ORIGIN' => 'http://localhost:8080' },
        { 'HTTP_ORIGIN' => 'null' }
      ].each do |headers|
        post "/failed/clear", {}, headers
        assert_equal 403, last_response.status, headers.inspect

        post "/queues/jobs/remove", {}, headers
        assert_equal 403, last_response.status, headers.inspect
      end

      assert_equal 1, Resque::Failure.count
      assert_equal 1, Resque.size(:jobs)
    end

    it "allows same-origin and non-browser requests" do
      [
        { 'HTTP_SEC_FETCH_SITE' => 'same-origin' },
        { 'HTTP_SEC_FETCH_SITE' => 'none' },
        { 'HTTP_ORIGIN' => 'http://localhost' },
        { 'HTTP_ORIGIN' => 'https://localhost', 'HTTP_X_FORWARDED_PROTO' => 'https' },
        { 'HTTP_ORIGIN' => 'http://localhost:8080', 'HTTP_HOST' => 'localhost:8080' },
        {}
      ].each do |headers|
        create_failure
        post "/failed/clear", {}, headers

        assert_equal 302, last_response.status, headers.inspect
        assert_equal 0, Resque::Failure.count, headers.inspect
      end
    end
  end

  describe "on an unhandled error in development" do
    before { Resque::Server.stubs(:environment).returns(:development) }

    it "returns a plain 500 without exception details" do
      Resque.stubs(:info).raises(RuntimeError, 'secret detail')

      get "/stats.txt"

      assert_equal 500, last_response.status
      assert_equal '<h1>Internal Server Error</h1>', last_response.body
    end
  end

  # Working jobs
  describe "on GET to /working" do
    before { get "/working" }

    it "should respond with success" do
      assert last_response.ok?, last_response.errors
    end
  end

  # Queues
  describe "on POST to /queues/:id/remove-job" do
    before do
      Resque::Job.create(:jobs, 'SomeJob', 20, '/tmp')
      Resque::Job.create(:jobs, 'SomeJob', 30, '/tmp')
      Resque::Job.create(:jobs, 'OtherJob')
      Resque::Job.create(:jobs, 'OtherJob')
    end

    def payload_for(klass, *args)
      Resque.encode('class' => klass, 'args' => args)
    end

    def delete_last_job
      get "/queues/jobs"
      field = /name="(payload(?:64)?)"\s+value="([^"]*)"/
      fields = last_response.body.scan(field)
      name, value = fields.last
      # Browsers normalize line breaks when submitting form fields.
      value = CGI.unescapeHTML(value).gsub(/\r\n?|\n/, "\r\n")
      post "/queues/jobs/remove-job", name => value
      assert last_response.redirect?
    end

    it "removes only the selected encoding of the same job" do
      raw = '{"class": "SomeJob", "args": [20, "/tmp"]}'
      Resque.data_store.push_to_queue(:jobs, raw)
      delete_last_job

      remaining = Resque.data_store.peek_in_queue(:jobs, 0, 20)
      assert_equal 4, remaining.size
      refute_includes remaining, raw
      assert_includes remaining, payload_for('SomeJob', 20, '/tmp')
    end

    it "removes a multiline job without normalizing its line breaks" do
      raw = %Q({\n  "class": "MailJob",\n  "args": []\n})
      Resque.data_store.push_to_queue(:jobs, raw)
      delete_last_job

      assert_equal 4, Resque.size(:jobs)
    end

    it "rejects malformed encoded payloads" do
      post "/queues/jobs/remove-job", :payload64 => "not base64"
      assert_equal 400, last_response.status
      assert_equal 4, Resque.size(:jobs)
    end

    it "removes only the job whose payload was submitted" do
      post "/queues/jobs/remove-job", :payload => payload_for('SomeJob', 20, '/tmp')

      follow_redirect!
      assert last_response.ok?, last_response.errors
      assert_equal 3, Resque.size(:jobs)
      assert_equal [30, '/tmp'], Resque.peek(:jobs)['args']
    end

    it "does not take sibling jobs of the same class with it" do
      post "/queues/jobs/remove-job", :payload => payload_for('OtherJob')

      assert_equal 2, Resque.size(:jobs)
      remaining = Resque.peek(:jobs, 0, 2).map { |job| job['class'] }
      assert_equal ['SomeJob', 'SomeJob'], remaining
    end

    it "rejects a payload that is not valid JSON" do
      post "/queues/jobs/remove-job", :payload => 'not json'

      assert_equal 400, last_response.status
      assert_equal 4, Resque.size(:jobs)
    end

    it "rejects a missing payload" do
      post "/queues/jobs/remove-job"

      assert_equal 400, last_response.status
      assert_equal 4, Resque.size(:jobs)
    end
  end

  describe "on GET to /queues" do
    before { Resque::Failure.stubs(:count).returns(1) }

    describe "with Resque::Failure::RedisMultiQueue backend enabled" do
      it "should display failed queues" do
        with_failure_backend Resque::Failure::RedisMultiQueue do
          Resque::Failure.stubs(:queues).returns(
            [:queue1_failed, :queue2_failed]
          )

          get "/queues"
        end

        assert last_response.body.include?('queue1_failed')
        assert last_response.body.include?('queue2_failed')
      end

      it "should respond with success when no failed queues exists" do
        with_failure_backend Resque::Failure::RedisMultiQueue do
          Resque::Failure.stubs(:queues).returns([])

          get "/queues"
        end

        assert last_response.ok?, last_response.errors
      end
    end

    describe "Without Resque::Failure::RedisMultiQueue backend enabled" do
      it "should display queues when there are more than 1 failed queue" do
        Resque::Failure.stubs(:queues).returns(
          [:queue1_failed, :queue2_failed]
        )
        get "/queues"

        assert last_response.body.include?('queue1_failed')
        assert last_response.body.include?('queue2_failed')
      end

      it "should display 'failed' queue when there is 1 failed queue" do
        Resque::Failure.stubs(:queues).returns([:queue1])
        get "/queues"

        assert !last_response.body.include?('queue1')
        assert last_response.body.include?('failed')
      end

      it "should respond with success when no failed queues exists" do
        Resque::Failure.stubs(:queues).returns([])
        get "/queues"

        assert last_response.ok?, last_response.errors
      end
    end
  end

  describe "with a slash in the queue name" do
    def submit(action, params = {})
      get last_request.path
      assert_includes CGI.unescapeHTML(last_response.body), %(action="#{action}")
      post action, params
      assert last_response.redirect?, "POST #{action} gave #{last_response.status}"
      follow_redirect!
      follow_redirect! if last_response.redirect?
      assert last_response.ok?, last_response.errors
    end

    it "shows the queue and removes a job and the queue" do
      Resque.push("mail/urgent", class: "SomeJob", args: [1])
      Resque.push("mail/urgent", class: "OtherJob", args: [2])
      Resque.push("mail", class: "SomeJob", args: [3])

      get "/queues"
      assert_includes CGI.unescapeHTML(last_response.body), 'href="/queues/mail/urgent"'

      ["/queues/mail/urgent", "/queues/mail/urgent/", "/queues/mail%2Furgent"].each do |path|
        get path
        assert last_response.ok?, path
        assert_includes CGI.unescapeHTML(last_response.body), "Pending jobs on <span class='hl'>mail/urgent</span>"
      end

      submit "/queues/mail/urgent/remove-job", payload: Resque.encode(class: "SomeJob", args: [1])
      assert_equal "OtherJob", Resque.peek("mail/urgent")["class"]
      assert_equal 1, Resque.size("mail/urgent")

      submit "/queues/mail/urgent/remove"
      assert_equal ["mail"], Resque.queues
      assert_equal 1, Resque.size("mail")
    end

    it "shows, retries, removes and clears its failures" do
      with_failure_backend Resque::Failure::RedisMultiQueue do
        3.times do
          Resque::Failure.create(exception: StandardError.new("boom"), worker: Resque::Worker.new("mail/urgent"),
                                 queue: "mail/urgent", payload: { "class" => "SomeJob", "args" => [] })
        end
        path = "/failed/mail/urgent_failed"

        get path
        assert last_response.ok?, last_response.errors
        assert_includes CGI.unescapeHTML(last_response.body), "Failed Jobs on 'mail/urgent_failed'"

        submit "#{path}/requeue/0"
        assert_equal 1, Resque.size("mail/urgent")

        submit "#{path}/requeue/all"
        assert_equal 4, Resque.size("mail/urgent")

        submit "#{path}/remove/0"
        assert_equal 2, Resque::Failure.count("mail/urgent_failed")

        submit "#{path}/clear"
        assert_equal 0, Resque::Failure.count("mail/urgent_failed")
      end
    end

    it "shows the worker and the Redis key" do
      worker = Resque::Worker.new("mail/urgent")
      worker.register_worker
      Resque.push("mail/urgent", class: "SomeJob", args: [])

      ["/workers/#{worker}", "/workers/#{worker}.poll", "/working/#{worker}", "/stats/keys/queue:mail/urgent"].each do |path|
        get path
        assert last_response.ok?, path
      end
      assert_includes last_response.body, "SomeJob"
    end
  end

  # Failed
  describe "on GET to /failed" do
    before { get "/failed" }

    it "should respond with success" do
      assert last_response.ok?, last_response.errors
    end
  end

  describe "on a failed job" do
    before do
      create_failure
    end

    it "renders Retry and Remove as POST forms" do
      get "/failed"
      body = CGI.unescapeHTML(last_response.body)

      assert_includes body, %(<form method="POST" action="/failed/requeue/0" class="retry">)
      assert_includes body, %(<form method="POST" action="/failed/remove/0">)
    end

    it "retries over POST" do
      post "/failed/requeue/0", {}, 'HTTP_X_REQUESTED_WITH' => 'XMLHttpRequest'

      assert_equal Resque::Failure.all(0)['retried_at'], last_response.body
      assert_equal 1, Resque.size(:jobs)
    end

    it "removes over POST" do
      post "/failed/remove/0"

      assert_equal 302, last_response.status
      assert_equal 0, Resque::Failure.count
    end

    it "only acts on the failure that was shown" do
      get "/failed"
      failure_id = last_response.body[/name="failure_id" value="([^"]+)"/, 1]
      assert_equal Resque::Failure.all(0)['failure_id'], failure_id

      create_failure
      ["/failed", "/failed/failed"].each do |path|
        ["requeue", "remove"].each do |action|
          post "#{path}/#{action}/1", failure_id: failure_id
          assert_equal 409, last_response.status
          post "#{path}/#{action}/2", failure_id: failure_id
          assert_equal 409, last_response.status
        end
      end
      assert_equal 0, Resque.size(:jobs)
      assert_equal 2, Resque::Failure.count

      post "/failed/requeue/0", failure_id: failure_id
      post "/failed/remove/0", failure_id: failure_id
      assert_equal 1, Resque.size(:jobs)
      refute_equal failure_id, Resque::Failure.all(0)['failure_id']
    end

    it "accepts an ID that isn't a string" do
      Resque::Failure.clear
      Resque::Failure.create(exception: StandardError.new('boom'), worker: Resque::Worker.new(:jobs),
                             queue: 'jobs', payload: { 'class' => 'SomeJob', 'args' => [] }, failure_id: 42)

      post "/failed/remove/0", failure_id: "42"
      assert_equal 0, Resque::Failure.count
    end

    it "goes by position for a failure without an ID" do
      Resque::Failure.clear
      with_failure_id_generation(false) { create_failure }

      get "/failed"
      assert_includes CGI.unescapeHTML(last_response.body), "/failed/remove/0"
      refute_includes last_response.body, 'name="failure_id"'
    end
  end

  describe "on every page" do
    before do
      Resque.push(:jobs, 'class' => 'SomeJob', 'args' => [])
      create_failure
    end

    %w(/overview /queues /queues/jobs /working /workers /failed /stats/resque /stats/redis /stats/keys).each do |path|
      it "renders #{path} without inline event handlers" do
        get path

        assert last_response.ok?, last_response.errors
        refute_match(/\son[a-z]+\s*=/i, last_response.body)
      end
    end
  end

  # Stats
  describe "on GET to /stats/resque" do
    before { get "/stats/resque" }

    it "should respond with success" do
      assert last_response.ok?, last_response.errors
    end
  end

  describe "on GET to /stats/redis" do
    before { get "/stats/redis" }

    it "should respond with success" do
      assert last_response.ok?, last_response.errors
    end
  end

  describe "on GET to /stats/resque" do
    before { get "/stats/keys" }

    it "should respond with success" do
      assert last_response.ok?, last_response.errors
    end
  end

  describe "also works with slash at the end" do
    before { get "/working/" }

    it "should respond with success" do
      assert last_response.ok?, last_response.errors
    end
  end

end
