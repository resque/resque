require 'test_helper'
require 'tempfile'
require 'rack/test'
require 'resque/server'
require 'resque/web_runner'

describe 'Resque::WebRunner' do
  def get_rackup_or_rack_handler
    Resque::WebRunner.get_rackup_or_rack_handler
  end

  def web_runner(*args)
    Resque::WebRunner.any_instance.stubs(:daemonize!).once

    rack_server = Resque::JRUBY ? 'webrick' : 'puma'
    get_rackup_or_rack_handler.get(rack_server).stubs(:run).once

    @runner = Resque::WebRunner.new(*args)
  end

  before do
    ENV['RESQUECONFIG'] = 'examples/resque_config.rb'

    FileUtils.rm_rf(File.join(File.dirname(__FILE__), 'tmp'))
    @log = StringIO.new
    Resque::WebRunner.logger = Logger.new(@log)
  end

  describe 'creating an instance' do

    describe 'basic usage' do
      before do
        Resque::WebRunner.any_instance.expects(:system).once
        web_runner("route","--debug", sessions: true)
      end

      it "sets app" do
        assert_equal @runner.app, Resque::Server
      end

      it "sets app name" do
        assert_equal @runner.app_name, 'resque-web'
        assert_equal @runner.filesystem_friendly_app_name, 'resque_web'
      end

      it "stores options" do
        assert @runner.options[:sessions]
      end

      it "puts unparsed args into args" do
        assert_equal @runner.args, ["route"]
      end

      it "parses options into @options" do
        assert @runner.options[:debug]
      end

      it "writes the app dir" do
        assert File.exist?(@runner.app_dir)
      end

      it "treats a port that answers with an HTTP error as in use" do
        @runner.stubs(:uri_open).raises(OpenURI::HTTPError.new('404 Not Found', StringIO.new))
        refute @runner.port_open?
      end

      it "gives up when no port in range is open" do
        @runner.stubs(:port_open?).returns(false)
        error = assert_raises(SystemExit) { @runner.start }
        assert_equal 1, error.status
        assert_includes @log.string, "no open port found"
      end

      it "writes a url with the port" do
        assert File.exist?(@runner.url_file)
        assert File.read(@runner.url_file).match(/localhost\:#{@runner.port}/)
      end

      it "knows where to find the pid file" do
        assert_equal @runner.pid_file, \
          File.join(@runner.app_dir, @runner.filesystem_friendly_app_name + ".pid")
        # assert File.exist?(@runner.pid_file), "#{@runner.pid_file} not found."
      end
    end

    describe 'with a sinatra app using an explicit server setting' do
      def web_runner(*args)
        Resque::WebRunner.any_instance.stubs(:daemonize!).once
        get_rackup_or_rack_handler.get('webrick').stubs(:run).once
        @runner = Resque::WebRunner.new(*args)
      end

      before do
        Resque::Server.set :server, "webrick"
        get_rackup_or_rack_handler.get('webrick').stubs(:run)
        web_runner("route","--debug", skip_launch: true, sessions: true)
      end
      after do
        Resque::Server.set :server, false
      end

      it 'sets the rack handler automatically' do
        assert_equal @runner.rack_handler, get_rackup_or_rack_handler.get('webrick')
      end
    end

    describe 'with a sinatra app without an explicit server setting' do
      def web_runner(*args)
        Resque::WebRunner.any_instance.stubs(:daemonize!).once
        get_rackup_or_rack_handler.get('webrick').stubs(:run).once
        @runner = Resque::WebRunner.new(*args)
      end

      before do
        Resque::Server.set :server, ["invalid", "webrick", "puma"]
        get_rackup_or_rack_handler.get('webrick').stubs(:run)
        web_runner("route", "--debug", skip_launch: true, sessions: true)
      end

      after do
        Resque::Server.set :server, false
      end

      it 'sets the first valid rack handler' do
        assert_equal @runner.rack_handler, get_rackup_or_rack_handler.get('webrick')
      end
    end

    describe 'with a sinatra app without available server settings' do
      before do
        Resque::Server.set :server, ["invalid"]
      end

      after do
        Resque::Server.set :server, false
      end

      it 'raises an error indicating that no available Rack handler was found' do
        err = assert_raises StandardError do
          Resque::WebRunner.new(skip_launch: true, sessions: true)
        end
        assert_match('No available Rack handler (e.g. WEBrick, Puma, etc.) was found.', err.message)
      end
    end

    describe 'with a simple rack app' do
      before do
        web_runner(skip_launch: true, sessions: true)
      end

      it "sets default rack handler to puma when in ruby and WEBrick when in jruby" do
        if Resque::JRUBY
          assert_equal @runner.rack_handler, get_rackup_or_rack_handler.get('webrick')
        else
          assert_equal @runner.rack_handler, get_rackup_or_rack_handler.get('puma')
        end
      end
    end

    describe 'with a launch path specified as a proc' do
      it 'evaluates the proc in the context of the runner' do
        Resque::WebRunner.any_instance.expects(:system).once.with {|*argv| argv.last =~ /\?search\=blah$/ }
        web_runner("--debug", "blah", launch_path: Proc.new {|r| "?search=#{r.args.first}" })
        assert @runner.options[:launch_path].is_a?(Proc)
      end
    end

    describe 'with a launch path specified as string' do
      it 'launches to the specific path' do
        Resque::WebRunner.any_instance.expects(:system).once.with {|*argv| argv.last =~ /\?search\=blah$/ }
        web_runner("--debug", "blah", launch_path: "?search=blah")
        assert_equal @runner.options[:launch_path], "?search=blah"
      end
    end

    describe 'with a launch path containing shell metacharacters' do
      it 'hands the url to the browser as its own argument' do
        injection = "?search=; touch pwned"
        Resque::WebRunner.any_instance.expects(:system).once.with do |*argv|
          argv.length > 1 && argv.last.end_with?(injection)
        end
        web_runner("--debug", launch_path: injection)
      end
    end

    describe 'pid and log files' do
      before do
        @app_dir = Dir.mktmpdir
        @umask = File.umask(0o022)
        web_runner(skip_launch: true, app_dir: @app_dir)
      end

      after do
        File.umask(@umask)
        FileUtils.rm_rf(@app_dir)
      end

      it 'creates them without group or world write access' do
        [STDIN, STDOUT, STDERR].each { |io| io.stubs(:reopen) }
        @runner.stubs(:at_exit)
        @runner.daemon_execute

        [@runner.pid_file, @runner.log_file].each do |file|
          assert_equal 0, File.stat(file).mode & 0o022, file
        end
        assert_equal 0o022, File.umask
      end

      it 'refuses to kill when the pid file does not hold a valid pid' do
        Process.expects(:kill).never
        ["", "0", "1", "-1", "abc", "123abc"].each do |contents|
          File.write(@runner.pid_file, contents)
          @runner.kill!
        end
        assert_equal 6, @log.string.scan("Refusing to kill").size
      end

      it 'kills the pid in the pid file' do
        File.write(@runner.pid_file, "12345\n")
        Process.expects(:kill).with(:INT, 12345)
        @runner.kill!
      end
    end

    describe 'with a redis connection' do
      before { @redis = Resque.redis }
      after { Resque.redis = @redis }

      it 'logs a url connection without its credentials' do
        Resque.stubs(:redis=)
        [
          "redis://user:s3cr3t@127.0.0.1:6379/0",
          "redis://s3cr3t@127.0.0.1:6379/0",
          "redis://:s3cr@t@127.0.0.1:6379/0",
          "redis://:s3cr\net@127.0.0.1:6379/0"
        ].each { |url| web_runner("-r", url, skip_launch: true) }

        assert_equal 4, @log.string.scan("Using Redis connection 'redis://REDACTED@127.0.0.1:6379/0'").size
        refute_includes @log.string, "s3cr"
      end

      it 'logs a host:port connection as given' do
        web_runner("-r", "localhost:6379:2", skip_launch: true)
        assert_includes @log.string, "Using Redis connection 'localhost:6379:2'"
      end
    end

    describe 'answering to hostnames in development' do
      def status_for(hostname)
        Rack::MockRequest.new(Resque::Server.new).get("/stats.txt", "HTTP_HOST" => "#{hostname}:5678").status
      end

      before { Resque::Server.stubs(:environment).returns(:development) }

      after do
        # Back to the default, which Resque::Server inherits from Sinatra.
        [:host_authorization, :host_authorization=].each do |name|
          next unless Resque::Server.singleton_methods(false).include?(name)

          Resque::Server.singleton_class.send(:remove_method, name)
        end
      end

      it 'answers to any hostname when listening on other interfaces' do
        web_runner("-o", "0.0.0.0", skip_launch: true)

        assert_equal 200, status_for("resque.example.com")
        assert_equal 200, status_for("localhost")
      end

      it 'keeps the host check when listening locally' do
        skip "Sinatra #{Sinatra::VERSION} has no host check" unless Sinatra::Base.respond_to?(:host_authorization)

        [[], ["-o", "localhost"], ["-o", "127.0.0.1"], ["-o", "::1"]].each do |args|
          web_runner(*args, skip_launch: true)

          assert_equal 403, status_for("resque.example.com"), args.inspect
          assert_equal 200, status_for("localhost"), args.inspect
        end
      end

      it 'leaves the last word to the config file' do
        skip "Sinatra #{Sinatra::VERSION} has no host check" unless Sinatra::Base.respond_to?(:host_authorization)

        config = Tempfile.new("resque_config")
        config.write("set :host_authorization, permitted_hosts: ['resque.example.com']")
        config.close
        ENV['RESQUECONFIG'] = config.path
        web_runner("-o", "0.0.0.0", skip_launch: true)

        assert_equal 200, status_for("resque.example.com")
        assert_equal 403, status_for("other.example.com")
      end
    end

    describe 'without environment' do

      before do
        @home = ENV.delete('HOME')
        @app_dir = './test/tmp'
      end

      after { ENV['HOME'] = @home }

      it 'should be ok with --app-dir' do
        web_runner(skip_launch: true, app_dir: @app_dir)
        assert_equal @runner.app_dir, @app_dir
      end

      it 'should raise an exception without --app-dir' do
        success = false
        begin
          Resque::WebRunner.new(skip_launch: true)
        rescue ArgumentError
          success = true
        end
        assert success, "ArgumentError not raised."
      end

    end

  end

end
