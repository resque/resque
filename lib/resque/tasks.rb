# require 'resque/tasks'
# will give you the resque tasks

require 'resque/worker_pool'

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

    Resque::WorkerPool.on_startup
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

    Resque::WorkerPool.new.run(count)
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
