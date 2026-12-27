require "rake"
require "test_helper"
require "mocha"
require "open3"
require "timeout"
require "tmpdir"

describe "rake tasks" do
  before do
    Rake.application.rake_require "tasks/resque"
  end

  after do
    ENV['QUEUES'] = nil
    ENV['VVERBOSE'] = nil
    ENV['VERBOSE'] = nil
  end

  describe 'resque:work' do

    it "requires QUEUE environment variable" do
      assert_system_exit("set QUEUE env var, e.g. $ QUEUE=critical,high rake resque:work") do
        run_rake_task("resque:work")
      end
    end

    it "works when multiple queues specified" do
      ENV["QUEUES"] = "high,low"
      Resque::Worker.any_instance.expects(:work)
      run_rake_task("resque:work")
    end

    describe 'log output' do
      let(:messages) { StringIO.new }

      before do
        Resque.logger = Logger.new(messages)
        Resque.logger.level = Logger::ERROR
        Resque.enqueue_to(:jobs, SomeJob, 20, '/tmp')
        Resque::Worker.any_instance.stubs(:shutdown?).returns(false, true) # Process one job and then quit
      end

      it "triggers DEBUG level logging when VVERBOSE is set to 1" do
        ENV['VVERBOSE'] = '1'
        ENV['QUEUES'] = 'jobs'
        run_rake_task("resque:work")
        assert_includes messages.string, 'Starting worker' # Include an info level statement
        assert_includes messages.string, 'Registered signals' # Includes a debug level statement
      end

      it "triggers INFO level logging when VERBOSE is set to 1" do
        ENV['VERBOSE'] = '1'
        ENV['QUEUES'] = 'jobs'
        run_rake_task("resque:work")
        assert_includes messages.string, 'Starting worker' # Include an info level statement
        refute_includes messages.string, 'Registered signals' # Does not a debug level statement
      end
    end

  end

  describe 'resque:workers' do

    it 'requires COUNT environment variable' do
      assert_system_exit("set COUNT env var, e.g. $ COUNT=2 rake resque:workers") do
        run_rake_task("resque:workers")
      end
    end

    it 'forwards pause and resume to both workers' do
      with_workers do |launcher, events, workers|
        Process.kill("USR2", launcher)
        assert_equal workers, worker_events(events, "before_pause")
        Process.kill("CONT", launcher)
        assert_equal workers, worker_events(events, "after_pause")
        Process.kill("QUIT", launcher)
      end
    end

    it 'waits for both workers and exits successfully on TERM' do
      with_workers { |launcher| Process.kill("TERM", launcher) }
    end

    it 'shuts down each worker once on a foreground interrupt' do
      with_workers { |launcher| Process.kill("INT", -launcher) }
    end

    def worker_events(events, name)
      2.times.map do
        event, pid = events.readline.split
        assert_equal name, event
        pid
      end.sort
    end

    def with_workers
      skip unless Process.respond_to?(:setpgid)

      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "Rakefile"), <<~'RAKE')
          require "resque"
          require "resque/tasks"
          Resque.redis = "localhost:9736"

          # Stop any remaining workers if the test closes the input pipe.
          Resque.before_first_fork { Thread.new { STDIN.read; exit! } }
          hooks = %i[before_first_fork before_pause after_pause shutdown
                     worker_exit]
          hooks.each do |hook|
            Resque.public_send(hook) do
              STDOUT.syswrite("#{hook} #{Process.pid}\n")
            end
          end
        RAKE

        env = { "COUNT" => "2", "QUEUE" => "test", "INTERVAL" => "0.05" }
        opts = { chdir: dir, pgroup: true }
        Open3.popen2(env, "rake", "resque:workers", opts) do |_, io, launcher|
          Timeout.timeout(15) do
            workers = worker_events(io, "before_first_fork")
            assert_equal 2, workers.uniq.size
            yield launcher.pid, io, workers
            assert_predicate launcher.value, :success?
            expected = %w[shutdown worker_exit].product(workers)
            assert_equal expected.sort, io.readlines.map(&:split).sort
          end
        ensure
          Process.kill("KILL", -launcher.pid) if launcher.alive?
        end
      end
    end

  end

  def run_rake_task(name)
    Rake::Task[name].reenable
    Rake.application.invoke_task(name)
  end

  def assert_system_exit(expected_message)
    begin
      capture_io { yield }
      fail 'Expected task to abort'
    rescue Exception => e
      assert_equal e.message, expected_message
      assert_equal e.class, SystemExit
    end
  end

end
