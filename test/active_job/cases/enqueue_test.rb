# frozen_string_literal: true

require "test_helper"
require_relative "../helper"

class EnqueueTest < ActiveSupport::TestCase
  class GreetJob < ActiveJob::Base
    queue_as { arguments.first == "vip" ? :vip : :greetings }

    before_enqueue { throw :abort if arguments.first == "nobody" }

    def perform(name, greeting: "hello")
      JobBuffer.add("#{greeting} #{name}")
    end
  end

  class AsyncJob < ActiveJob::Base
    self.queue_adapter = :async
  end

  setup { Resque.redis.redis.flushall }

  test "enqueues an Active Job class on its own queue with its arguments" do
    assert_equal true, Resque.enqueue(GreetJob, "vip", greeting: "welcome")
    assert_equal true, Resque.enqueue(GreetJob, "you")

    Resque.reserve("vip").perform
    Resque.reserve("greetings").perform

    assert_equal ["welcome vip", "hello you"], JobBuffer.values
  end

  test "enqueue_to overrides the queue of an Active Job class" do
    GreetJob.stubs(:queue_name_prefix).returns("production")
    assert_equal true, Resque.enqueue_to("other", GreetJob, "you")

    assert_equal 0, Resque.size("greetings")
    assert_equal 1, Resque.size("other")
  end

  test "enqueues to Active Job's test adapter" do
    test_adapter = ActiveJob::QueueAdapters::TestAdapter.new
    AsyncJob.stubs(:queue_adapter).returns(test_adapter)

    assert_equal true, Resque.enqueue(AsyncJob)
    assert_equal 1, test_adapter.enqueued_jobs.size
  end

  test "returns nil when a callback stops an Active Job class" do
    assert_nil Resque.enqueue(GreetJob, "nobody")
    assert_equal 0, Resque.size("greetings")
  end

  test "raises when an Active Job class can't be enqueued" do
    error = assert_raises(Resque::NoQueueError) { Resque.enqueue(AsyncJob) }
    assert_match(/AsyncAdapter/, error.message)

    assert_raises(ActiveJob::SerializationError) { Resque.enqueue(GreetJob, Object.new) }

    GreetJob.queue_adapter.stubs(:enqueue).raises(ActiveJob::EnqueueError)
    assert_raises(ActiveJob::EnqueueError) { Resque.enqueue(GreetJob, "you") }
  end
end
