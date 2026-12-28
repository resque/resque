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

    it 'defers a pause sent during setup until both workers can handle it' do
      with_workers(pause: true) do |launcher, events, workers|
        Process.kill("CONT", launcher)
        assert_equal workers, worker_events(events, "after_pause")
        Process.kill("QUIT", launcher)
      end
    end

    it 'resumes a pending pause when brought to the foreground during setup' do
      with_workers(pause: :suspend) { |pid| Process.kill("QUIT", pid) }
    end

    it 'waits for both workers and exits successfully on TERM' do
      with_workers { |launcher| Process.kill("TERM", launcher) }
    end

    it 'stops workers on TERM even when application setup is blocked' do
      with_workers(start: false) { |launcher| Process.kill("TERM", launcher) }
    end

    it 'interrupts job subprocesses and shuts down each worker once' do
      skip unless Process.respond_to?(:fork)

      with_workers do |launcher, events, _, expected|
        2.times { Resque.enqueue_to(:test, "RunCommand") }
        commands = worker_events(events, "command")
        expected.concat(["interrupted"].product(commands))
        Process.kill("INT", -launcher)
      end
    end

    def worker_events(events, name)
      2.times.map do
        event, pid = events.readline.split
        assert_equal name, event
        pid
      end.sort
    end

    def with_workers(start: true, pause: false)
      skip unless Process.respond_to?(:setpgid)

      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "Rakefile"), <<~'RAKE')
          require "resque"
          require "resque/tasks"
          Resque.redis = "localhost:9736"

          def wait_for_start
            STDOUT.syswrite("setup #{Process.pid}\n")
            sleep 0.01 until File.exist?("start")
          end

          task "resque:setup" do
            # Exit if the test closes the pipe, even during setup.
            Thread.new { STDIN.read; exit! }
            wait_for_start unless ENV["WAIT_IN_HOOK"]
          end

          # Exercise a terminal resume with signal handlers already installed.
          Resque.before_first_fork { wait_for_start } if ENV["WAIT_IN_HOOK"]

          class RunCommand
            def self.perform
              system(RbConfig.ruby, "-e", <<~'SCRIPT')
                trap("INT") do
                  STDOUT.syswrite("interrupted #{Process.pid}\n")
                  exit!
                end
                STDOUT.syswrite("command #{Process.pid}\n")
                STDIN.read
              SCRIPT
            end
          end

          hooks = %i[before_first_fork before_pause after_pause shutdown
                     worker_exit]
          hooks.each do |hook|
            Resque.public_send(hook) do
              STDOUT.syswrite("#{hook} #{Process.pid}\n")
            end
          end
        RAKE

        env = { "COUNT" => "2", "QUEUE" => "test", "INTERVAL" => "0.05" }
        env["WAIT_IN_HOOK"] = "1" if pause == :suspend
        opts = { chdir: dir, pgroup: true }
        # Rake reports the expected SIGTERM during blocked setup on stderr.
        opts[:err] = File::NULL unless start
        Open3.popen2(env, "rake", "resque:workers", opts) do |_, io, launcher|
          workers = []
          Timeout.timeout(15) do
            workers = worker_events(io, "setup")
            assert_equal 2, workers.uniq.size
            expected = []
            if start
              Process.kill("USR2", launcher.pid) if pause
              if pause == :suspend
                Process.kill("TSTP", launcher.pid)
                _, status = Process.waitpid2(launcher.pid, Process::WUNTRACED)
                assert_predicate status, :stopped?
                Process.kill("CONT", launcher.pid)
              end
              File.write(File.join(dir, "start"), "")
              hooks = ["before_first_fork"]
              hooks << "before_pause" if pause
              hooks << "after_pause" if pause == :suspend
              received = Array.new(hooks.size * workers.size) do
                io.readline.split
              end
              workers.each do |pid|
                assert_equal hooks, received.filter_map { |h, p| h if p == pid }
              end

              expected = %w[shutdown worker_exit].product(workers)
            end
            yield launcher.pid, io, workers, expected
            assert_predicate launcher.value, :success?
            assert_equal expected.sort, io.readlines.map(&:split).sort
          end
        ensure
          if launcher.alive?
            # Stopped workers can't detect EOF on stdin until resumed.
            [*workers, launcher.pid].each do |pid|
              Process.kill("KILL", -Integer(pid))
            rescue Errno::ESRCH
              # This process group already exited.
            end
          end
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
