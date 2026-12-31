module Resque
  module Failure
    # A Failure backend that uses multiple backends
    # delegates all queries to the first backend
    class Multiple < Base
      class BackendError < StandardError
        attr_reader :original_errors

        def initialize(original_errors = {})
          @original_errors = original_errors
          message = "Some backends raise error: " + @original_errors.map{|backend, e|
            "#{backend}:#{e.class}:#{e.message.inspect}"
          }.join("; ")
          super(message)
        end
      end

      class << self
        attr_accessor :classes
      end

      def self.configure
        yield self
        Resque::Failure.backend = self
      end

      def initialize(*args)
        super
        @backends = self.class.classes.map {|klass| klass.new(*args)}
      end

      def save
        errors = {}

        @backends.each do |backend|
          backend.failure_id = failure_id if backend.respond_to?(:failure_id=)
          backend.save
        rescue
          errors[backend.class] = $!
        end

        unless errors.empty?
          raise BackendError.new(errors)
        end
      end

      # The number of failures.
      def self.count(*args)
        classes.first.count(*args)
      end

      # Returns an array of all available failure queues
      def self.queues
        classes.first.queues
      end

      # Returns a paginated array of failure objects.
      def self.all(*args)
        classes.first.all(*args)
      end

      # Iterate across failed objects
      def self.each(*args, &block)
        classes.first.each(*args, &block)
      end

      # A URL where someone can go to view failures.
      def self.url
        classes.first.url
      end

      # Clear all failure objects
      def self.clear(*args)
        classes.first.clear(*args)
      end

      def self.requeue(*args)
        classes.first.requeue(*args)
      end

      # Requeues a failure through the first backend if it has not been retried.
      def self.requeue_once(id, queue = nil)
        first = classes.first
        if first.respond_to?(:requeue_once)
          first.requeue_once(id, queue)
        else
          item = first.all(id, 1, queue)
          return if item.is_a?(Hash) && item['retried_at']
          first.requeue(id, queue)
        end
      end

      def self.requeue_all
        classes.first.requeue_all
      end

      def self.requeue_queue(queue)
        classes.first.requeue_queue(queue)
      end

      def self.remove(index, queue = nil)
        classes.each { |klass| klass.remove(index, queue) }
      end
    end
  end
end
