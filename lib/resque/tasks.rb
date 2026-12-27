# require 'resque/tasks'
# will give you the resque tasks


namespace :resque do
  task :setup

  desc "Start a Resque worker"
  task :work => [ :preload, :setup ] do
    require 'resque'

    begin
      worker = Resque::Worker.new
    rescue Resque::NoQueueError
      abort "set QUEUE env var, e.g. $ QUEUE=critical,high rake resque:work"
    end

    worker.prepare
    worker.log "Starting worker #{worker}"
    # will block until a shutdown signal is received
    worker.work(ENV["INTERVAL"],
                max_interval:     ENV['MAX_INTERVAL'],
                min_interval:     ENV['MIN_INTERVAL'],
                backoff_interval: ENV['BACKOFF_INTERVAL'])
  end

  desc "Start multiple Resque workers. Should only be used in dev mode."
  task :workers do
    count = ENV['COUNT'].to_i
    if count < 1
      abort "set COUNT env var, e.g. $ COUNT=2 rake resque:workers"
    end

    workers = []
    handlers = {}
    signals = Queue.new

    forward = lambda do |signal|
      workers.each do |worker|
        Process.kill(signal, worker.pid) if worker.alive?
      rescue Errno::ESRCH
        # The worker exited between checking and sending the signal.
      end
    end

    begin
      # Queue signals during startup so every worker gets them.
      (%w[TERM INT QUIT USR1 USR2 CONT] & Signal.list.keys).each do |signal|
        handlers[signal] = Signal.trap(signal) { signals << signal }
      end

      # Let the launcher handle Ctrl-C once, even in a foreground group.
      options = Process.respond_to?(:setpgid) ? { pgroup: true } : {}
      count.times do
        pid = Process.spawn("rake", "resque:work", options)
        workers << Process.detach(pid)
      end

      Thread.new do
        workers.each(&:join)
        signals << nil
      end

      while (signal = signals.pop)
        forward.call(signal)
      end
    ensure
      handlers.each { |signal, handler| Signal.trap(signal, handler) }
      # Clean up workers already started if a later spawn failed.
      forward.call("TERM")
      workers.each(&:join)
    end
  end

  # Defined for backwards compatibility.
  task :preload => :setup

  namespace :failures do
    desc "Sort the 'failed' queue for the redis_multi_queue failure backend"
    task :sort do
      require 'resque'
      require 'resque/failure/redis'

      warn "Sorting #{Resque::Failure.count} failures..."
      Resque::Failure.each(0, Resque::Failure.count) do |_, failure|
        data = Resque.encode(failure)
        Resque.redis.rpush(Resque::Failure.failure_queue_name(failure['queue']), data)
      end
      warn "done!"
    end
  end
end
