require "socket"

module Resque
  # Keep the development workers under one foreground Rake task.
  class WorkerPool
    SIGNALS = %w[TERM INT QUIT USR1 USR2 CONT TSTP CHLD] & Signal.list.keys
    GROUPS = Process.respond_to?(:setpgid)
    STARTUP_FD = "RESQUE_WORKER_STARTUP_FD"

    def self.on_startup
      return unless (fd = ENV.delete(STARTUP_FD))

      # A daemon outlives the process the launcher waits for.
      return IO.for_fd(Integer(fd)).close if ENV["BACKGROUND"]

      # Only the worker should run its shutdown hooks on a group interrupt.
      Resque.after_fork.unshift(proc do
        Signal.trap("INT", "DEFAULT")
        Signal.trap("CONT", "DEFAULT")
      end)
      Resque.before_first_fork do
        # Handlers are installed. Apply queued signals before reserving work.
        IO.open(Integer(fd), "r+") do |io|
          loop do
            io.syswrite(".")
            signal = io.gets(chomp: true)
            break unless signal

            Process.kill(signal, Process.pid) if SIGNALS.include?(signal)
          end
        end
      end
    end

    def initialize
      @workers = {}
      @signals = []
      @pending = {}
    end

    def run(count)
      IO.pipe do |events, wakeup|
        with_signal_handlers(wakeup) do
          begin
            count.times { start_worker }
          ensure
            # Keep relaying interrupts during cleanup if a spawn failed.
            forward("TERM") if @workers.size < count
            wait_for_workers(events)
          end
        end
      end
    end

    private

    def with_signal_handlers(wakeup)
      handlers = {}
      SIGNALS.each do |signal|
        handlers[signal] = Signal.trap(signal) do
          @signals << signal
          wakeup.write_nonblock(".", exception: false)
        end
      end
      yield
    ensure
      handlers.each { |sig, handler| Signal.trap(sig, handler) }
    end

    def start_worker
      unless GROUPS
        @workers[Process.spawn("rake", "resque:work")] = nil
        return
      end

      parent, child = UNIXSocket.pair
      env = { STARTUP_FD => child.fileno.to_s }
      opts = { child => child, pgroup: true }
      pid = Process.spawn(env, "rake", "resque:work", opts)
      @workers[pid] = parent
    ensure
      child&.close
      parent&.close unless pid
    end

    def wait_for_workers(events)
      timeout = 0.1 unless SIGNALS.include?("CHLD")
      until @workers.empty?
        inputs = [events] + @workers.values.compact
        ready = IO.select(inputs, nil, nil, timeout)&.first || []
        if ready.include?(events)
          events.read_nonblock(4096)
          forward(@signals.shift) until @signals.empty?
        end

        # Reap here so that a PID can't be reused between checking the
        # worker and delivering its signal from another thread.
        @workers.delete_if do |pid, startup|
          if Process.waitpid(pid, Process::WNOHANG)
            @pending.delete(pid)
            startup&.close
            true
          elsif startup && ready.include?(startup)
            begin
              # Reply to one request at a time. The worker acknowledges
              # each signal before we switch to direct delivery.
              if startup.getbyte && (signal = @pending[pid]&.shift)
                startup.puts(signal)
                next
              end
            rescue Errno::EPIPE, Errno::ECONNRESET
              # The worker exited during startup.
            end
            @pending.delete(pid)
            startup.close
            @workers[pid] = nil
          end
        end
      end
    end

    def forward(signal)
      return if signal == "CHLD"

      stopping = signal == "TSTP"
      resuming = signal == "CONT" && @suspended
      # INT and TERM must work even when application setup is stuck.
      terminal = signal == "INT" || stopping || resuming
      @workers.each do |pid, startup|
        if startup && %w[QUIT USR1 USR2 CONT].include?(signal)
          (@pending[pid] ||= []) << signal
          # Wake a stopped group now, but keep CONT behind any queued USR2.
          next unless resuming
        end
        # Terminal signals also reach external commands run by a job.
        Process.kill(signal, GROUPS && terminal ? -pid : pid)
      rescue Errno::ESRCH
        # The worker exited before we reaped it.
      end

      @suspended = false if resuming
      if stopping
        @suspended = true
        Process.kill("STOP", Process.pid)
      end
    end
  end
end
