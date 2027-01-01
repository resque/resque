require 'test_helper'
require 'resque/failure/redis_multi_queue'

describe "Resque::Failure::RedisMultiQueue" do
  let(:bad_string) { [39, 52, 127, 86, 93, 95, 39].map { |c| c.chr }.join }
  let(:exception)  { StandardError.exception(bad_string) }
  let(:worker)     { Resque::Worker.new(:test) }
  let(:queue)      { 'queue' }
  let(:payload)    { { "class" => "Object", "args" => 3 } }

  before do
    Resque::Failure::RedisMultiQueue.clear
    @redis_backend = Resque::Failure::RedisMultiQueue.new(exception, worker, queue, payload)
  end

  it 'cleans up bad strings before saving the failure, in order to prevent errors on the resque UI' do
    # test assumption: the bad string should not be able to round trip though JSON
    @redis_backend.save
    Resque::Failure::RedisMultiQueue.all # should not raise an error
  end

  it 'keeps the whole backtrace when it has no resque job frame' do
    backtrace = ["app/jobs/foo.rb:10:in `perform'", "app/runner.rb:5:in `<main>'"]
    exception.set_backtrace(backtrace)
    @redis_backend.save
    failure = Resque::Failure::RedisMultiQueue.all(0, 1, Resque::Failure.failure_queue_name(queue))
    assert_equal backtrace, failure['backtrace']
  end

  it '.each iterates correctly (does nothing) for no failures' do
    assert_equal 0, Resque::Failure::RedisMultiQueue.count
    Resque::Failure::RedisMultiQueue.each do |id, item|
      raise "Should not get here"
    end
  end

  it '.each iterates thru a single hash if there is a single failure' do
    @redis_backend.save
    count = Resque::Failure::RedisMultiQueue.count
    assert_equal 1, count
    num_iterations = 0
    queue = Resque::Failure.failure_queue_name('queue')

    Resque::Failure::RedisMultiQueue.each(0, count, queue) do |_id, item|
      num_iterations += 1
      assert_equal Hash, item.class
    end
    assert_equal count, num_iterations
  end

  it '.each iterates thru hashes if there is are multiple failures' do
    @redis_backend.save
    @redis_backend.save
    count = Resque::Failure::RedisMultiQueue.count
    assert_equal 2, count
    num_iterations = 0
    queue = Resque::Failure.failure_queue_name('queue')

    Resque::Failure::RedisMultiQueue.each(0, count, queue) do |_id, item|
      num_iterations += 1
      assert_equal Hash, item.class
    end
    assert_equal count, num_iterations
  end

  it '.each should limit based on the class_name when class_name is specified' do
    num_iterations = 0
    class_one = 'Foo'
    class_two = 'Bar'
    [ class_one,
      class_two,
      class_one,
      class_two,
      class_one,
      class_two
    ].each do |class_name|
      Resque::Failure::RedisMultiQueue.new(exception, worker, queue, payload.merge({ "class" => class_name })).save
    end
    # ensure that there are 6 failed jobs in total as configured
    count = Resque::Failure::RedisMultiQueue.count
    queue = Resque::Failure.failure_queue_name('queue')
    assert_equal 6, count
    Resque::Failure::RedisMultiQueue.each 0, 3, queue, class_one do |_id, item|
      num_iterations += 1
      # ensure it iterates only jobs with the specified class name (it was not
      # which cause we only got 1 job with class=Foo since it iterates all the
      # jobs and limit already reached)
      assert_equal class_one, item['payload']['class']
    end
    # ensure only iterates max up to the limit specified
    assert_equal 2, num_iterations
  end

  it '.each should limit normally when class_name is not specified' do
    num_iterations = 0
    class_one = 'Foo'
    class_two = 'Bar'
    [ class_one,
      class_two,
      class_one,
      class_two,
      class_one,
      class_two
    ].each do |class_name|
      Resque::Failure::RedisMultiQueue.new(exception, worker, queue, payload.merge({ "class" => class_name })).save
    end
    # ensure that there are 6 failed jobs in total as configured
    count = Resque::Failure::RedisMultiQueue.count
    queue = Resque::Failure.failure_queue_name('queue')
    assert_equal 6, count
    Resque::Failure::RedisMultiQueue.each 0, 5, queue do |id, item|
      num_iterations += 1
      assert_equal Hash, item.class
    end
    # ensure only iterates max up to the limit specified
    assert_equal 5, num_iterations
  end

  it '.each should yield the correct indices when the offset is 0 and the order is descending' do
    50.times { @redis_backend.save }
    queue = Resque::Failure.failure_queue_name('queue')
    count = Resque::Failure::RedisMultiQueue.count
    queue = Resque::Failure.failure_queue_name('queue')
    assert_equal 50, count

    offset = 0
    limit = 20
    ids = []
    expected_ids = (offset...limit).to_a.reverse

    Resque::Failure::RedisMultiQueue.each offset, limit, queue do |id, _item|
      ids << id
    end

    assert_equal expected_ids, ids
  end

  it '.each should yield the correct indices when the offset is 0 and the order is ascending' do
    50.times { @redis_backend.save }
    queue = Resque::Failure.failure_queue_name('queue')
    count = Resque::Failure::RedisMultiQueue.count
    queue = Resque::Failure.failure_queue_name('queue')
    assert_equal 50, count

    offset = 0
    limit = 20
    ids = []
    expected_ids = (offset...limit).to_a

    Resque::Failure::RedisMultiQueue.each offset, limit, queue, nil, 'asc' do |id, _item|
      ids << id
    end

    assert_equal expected_ids, ids
  end

  it '.each should yield the correct indices when the offset isn\'t 0 and the order is descending' do
    50.times { @redis_backend.save }
    queue = Resque::Failure.failure_queue_name('queue')
    count = Resque::Failure::RedisMultiQueue.count
    queue = Resque::Failure.failure_queue_name('queue')
    assert_equal 50, count

    offset = 20
    limit = 20
    ids = []
    expected_ids = (offset...offset + limit).to_a.reverse

    Resque::Failure::RedisMultiQueue.each offset, limit, queue do |id, _item|
      ids << id
    end

    assert_equal expected_ids, ids
  end

  it '.each should yield the correct indices when the offset isn\'t 0 and the order is ascending' do
    50.times { @redis_backend.save }
    queue = Resque::Failure.failure_queue_name('queue')
    count = Resque::Failure::RedisMultiQueue.count
    queue = Resque::Failure.failure_queue_name('queue')
    assert_equal 50, count

    offset = 20
    limit = 20
    ids = []
    expected_ids = (offset...offset + limit).to_a

    Resque::Failure::RedisMultiQueue.each offset, limit, queue, nil, 'asc' do |id, _item|
      ids << id
    end

    assert_equal expected_ids, ids
  end

  it 'rejects queues that are not registered failure queues' do
    Resque.redis.rpush('echoes', Resque.encode('queue' => 'default', 'payload' => payload))

    assert_raises(ArgumentError) { Resque::Failure::RedisMultiQueue.count('echoes') }
    assert_raises(ArgumentError) { Resque::Failure::RedisMultiQueue.all(0, 1, 'echoes') }
    assert_raises(ArgumentError) { Resque::Failure::RedisMultiQueue.requeue(0, 'echoes') }
    assert_raises(ArgumentError) { Resque::Failure::RedisMultiQueue.remove(0, 'echoes') }
    assert_raises(ArgumentError) { Resque::Failure::RedisMultiQueue.clear('echoes') }
    Resque::Failure::RedisMultiQueue.requeue_queue('echoes')
    Resque::Failure::RedisMultiQueue.remove_queue('echoes')

    assert_equal 1, Resque.redis.llen('echoes')
    assert_equal 0, Resque.size('default')
    assert_empty Resque::Failure::RedisMultiQueue.queues
  end

  it 'acts on a registered failure queue after it has been emptied' do
    failure_queue = Resque::Failure.failure_queue_name(queue)
    @redis_backend.save
    Resque::Failure::RedisMultiQueue.clear(failure_queue)
    @redis_backend.save

    Resque::Failure::RedisMultiQueue.requeue_queue(queue)
    assert_equal 1, Resque.size(queue)

    Resque::Failure::RedisMultiQueue.remove_queue(queue)
    assert_equal 0, Resque::Failure::RedisMultiQueue.count(failure_queue)
    assert_includes Resque::Failure::RedisMultiQueue.queues, failure_queue
  end

  it 'includes the time zone in retried_at' do
    failure_queue = Resque::Failure.failure_queue_name(queue)
    @redis_backend.save
    Resque::Failure::RedisMultiQueue.requeue(0, failure_queue)

    retried_at = Resque::Failure::RedisMultiQueue.all(0, 1, failure_queue)['retried_at']
    assert_equal Time.now.strftime('%Z'), retried_at.split.last
  end

  it 'stores the failure_id assigned by Resque::Failure.create' do
    with_failure_backend Resque::Failure::RedisMultiQueue do
      Resque::Failure.create(:exception => exception, :worker => worker,
                             :queue => queue, :payload => payload)
    end

    failure = Resque::Failure::RedisMultiQueue.all(0, 1, Resque::Failure.failure_queue_name(queue))
    refute_nil failure['failure_id']
    assert_match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/, failure['failure_id'])
  end

  it 'stores no failure_id at all when generation is disabled' do
    with_failure_id_generation false do
      with_failure_backend Resque::Failure::RedisMultiQueue do
        Resque::Failure.create(:exception => exception, :worker => worker,
                               :queue => queue, :payload => payload)
      end
    end

    failure = Resque::Failure::RedisMultiQueue.all(0, 1, Resque::Failure.failure_queue_name(queue))
    assert_equal %w(failed_at payload exception error backtrace worker queue), failure.keys
  end
end
