require 'test_helper'

describe "Resque::Job before_perform" do
  include PerformJob

  class ::BeforePerformJob
    def self.before_perform_record_history(history)
      history << :before_perform
    end

    def self.perform(history)
      history << :perform
    end
  end

  it "it runs before_perform before perform" do
    result = perform_job(BeforePerformJob, history=[])
    assert_equal true, result, "perform returned true"
    assert_equal history, [:before_perform, :perform]
  end

  class ::BeforePerformJobFails
    def self.before_perform_fail_job(history)
      history << :before_perform
      raise StandardError
    end
    def self.perform(history)
      history << :perform
    end
  end

  it "raises an error and does not perform if before_perform fails" do
    history = []
    assert_raises StandardError do
      perform_job(BeforePerformJobFails, history)
    end
    assert_equal history, [:before_perform], "Only before_perform was run"
  end

  class ::BeforePerformJobAborts
    def self.before_perform_abort(history)
      history << :before_perform
      raise Resque::Job::DontPerform
    end
    def self.perform(history)
      history << :perform
    end
  end

  it "does not perform if before_perform raises Resque::Job::DontPerform" do
    result = perform_job(BeforePerformJobAborts, history=[])
    assert_equal false, result, "perform returned false"
    assert_equal history, [:before_perform], "Only before_perform was run"
  end
end

describe "Resque::Job after_perform" do
  include PerformJob

  class ::AfterPerformJob
    def self.perform(history)
      history << :perform
    end
    def self.after_perform_record_history(history)
      history << :after_perform
    end
  end

  it "it runs after_perform after perform" do
    result = perform_job(AfterPerformJob, history=[])
    assert_equal true, result, "perform returned true"
    assert_equal history, [:perform, :after_perform]
  end

  class ::AfterPerformJobFails
    def self.perform(history)
      history << :perform
    end
    def self.after_perform_fail_job(history)
      history << :after_perform
      raise StandardError
    end
  end

  it "raises an error but has already performed if after_perform fails" do
    history = []
    assert_raises StandardError do
      perform_job(AfterPerformJobFails, history)
    end
    assert_equal history, [:perform, :after_perform], "Only after_perform was run"
  end
end

describe "Resque::Job around_perform" do
  include PerformJob

  class ::AroundPerformJob
    def self.perform(history)
      history << :perform
    end
    def self.around_perform_record_history(history)
      history << :start_around_perform
      yield
      history << :finish_around_perform
    end
  end

  it "it runs around_perform then yields in order to perform" do
    result = perform_job(AroundPerformJob, history=[])
    assert_equal true, result, "perform returned true"
    assert_equal history, [:start_around_perform, :perform, :finish_around_perform]
  end

  class ::AroundPerformJobFailsBeforePerforming
    def self.perform(history)
      history << :perform
    end
    def self.around_perform_fail(history)
      history << :start_around_perform
      raise StandardError
      yield
      history << :finish_around_perform
    end
  end

  it "raises an error and does not perform if around_perform fails before yielding" do
    history = []
    assert_raises StandardError do
      perform_job(AroundPerformJobFailsBeforePerforming, history)
    end
    assert_equal history, [:start_around_perform], "Only part of around_perform was run"
  end

  class ::AroundPerformJobFailsWhilePerforming
    def self.perform(history)
      history << :perform
      raise StandardError
    end
    def self.around_perform_fail_in_yield(history)
      history << :start_around_perform
      begin
        yield
      ensure
        history << :ensure_around_perform
      end
      history << :finish_around_perform
    end
  end

  it "raises an error but may handle exceptions if perform fails" do
    history = []
    assert_raises StandardError do
      perform_job(AroundPerformJobFailsWhilePerforming, history)
    end
    assert_equal history, [:start_around_perform, :perform, :ensure_around_perform], "Only part of around_perform was run"
  end

  class ::AroundPerformJobDoesNotHaveToYield
    def self.perform(history)
      history << :perform
    end
    def self.around_perform_dont_yield(history)
      history << :start_around_perform
      history << :finish_around_perform
    end
  end

  it "around_perform is not required to yield" do
    history = []
    result = perform_job(AroundPerformJobDoesNotHaveToYield, history)
    assert_equal false, result, "perform returns false"
    assert_equal history, [:start_around_perform, :finish_around_perform], "perform was not run"
  end
end

describe "Resque::Job on_failure" do
  include PerformJob

  class ::FailureJobThatDoesNotFail
    def self.perform(history)
      history << :perform
    end
    def self.on_failure_record_failure(exception, history)
      history << exception.message
    end
  end

  it "it does not call on_failure if no failures occur" do
    result = perform_job(FailureJobThatDoesNotFail, history=[])
    assert_equal true, result, "perform returned true"
    assert_equal history, [:perform]
  end

  class ::FailureJobThatFails
    def self.perform(history)
      history << :perform
      raise StandardError, "oh no"
    end
    def self.on_failure_record_failure(exception, history)
      history << exception.message
    end
  end

  it "it calls on_failure with the exception and then re-raises the exception" do
    history = []
    assert_raises StandardError do
      perform_job(FailureJobThatFails, history)
    end
    assert_equal history, [:perform, "oh no"]
  end

  class ::FailureJobThatFailsBadly
    def self.perform(history)
      history << :perform
      raise SyntaxError, "oh no"
    end
    def self.on_failure_record_failure(exception, history)
      history << exception.message
    end
  end

  it "it calls on_failure even with bad exceptions" do
    history = []
    assert_raises SyntaxError do
      perform_job(FailureJobThatFailsBadly, history)
    end
    assert_equal history, [:perform, "oh no"]
  end

  it "throws errors with helpful messages if failure occurs during on_failure hooks" do
    err = assert_raises RuntimeError do
      perform_job(BadJobWithOnFailureHookFail)
    end
    assert_match('Additional error (RuntimeError: This job is just so bad!)', err.message)
    assert_match('occurred in running failure hooks', err.message)
    assert_match('for job (Job{testqueue} | BadJobWithOnFailureHookFail | [])', err.message)
    assert_match('Original error that caused job failure was RuntimeError: SyntaxError: Extra Bad job!', err.message)
  end
end

describe "Resque::Job always" do
  include PerformJob
  class ::AlwaysJobThatDoesNotFail
    def self.perform(history)
      history << :perform
    end
    def self.always_track_history(history)
      history << :always_track_history
    end
  end

  it "it calls always if it does not fail" do
    result = perform_job(AlwaysJobThatDoesNotFail, history=[])
    assert_equal true, result, "perform returned true"
    assert_equal history, [:perform, :always_track_history]
  end

  class ::AlwaysJobThatFails
    def self.perform(history)
      history << :perform
      raise StandardError, "oh no"
    end
    def self.on_failure_record_failure(exception, history)
      history << exception.message
    end

    def self.always_record_history(history)
      history << :always_record_history
    end
  end

  it "it calls always after on_failure and allows exception to re-raise" do
    history = []
    assert_raises StandardError do
      perform_job(AlwaysJobThatFails, history)
    end
    assert_equal history, [:perform, "oh no", :always_record_history]
  end

  class ::AlwaysJobThatFailsBadly
    def self.perform(history)
      history << :perform
      raise SyntaxError, "oh no"
    end
    def self.always_record_history(history)
      history << :always_record_history
    end
  end

  it "it calls always even with bad exceptions" do
    history = []
    assert_raises SyntaxError do
      perform_job(AlwaysJobThatFailsBadly, history)
    end
    assert_equal history, [:perform, :always_record_history]
  end

  class AlwaysHookFailure < StandardError; end
  class GoodJobWithAlwaysHookFail < GoodJob
    def self.always_hook(*_args)
      raise AlwaysHookFailure.new("Your ensure block has failed")
    end
  end

  it "propagates error from within the always hook if the only failure occurs during the always hooks" do
    err = assert_raises AlwaysHookFailure do
      perform_job(GoodJobWithAlwaysHookFail, 'my good job')
    end
    assert_match('Your ensure block has failed', err.message)
  end

  class BadJobWithAlwaysHookFail < BadJobWithSyntaxError
    def self.always_hook(*_args)
      raise AlwaysHookFailure.new("Your ensure block has failed")
    end
  end

  it "throws errors with helpful messages if failure occurs during always hooks and perform" do
    err = assert_raises RuntimeError do
      perform_job(BadJobWithAlwaysHookFail)
    end
    assert_match('Additional error (AlwaysHookFailure: Your ensure block has failed)', err.message)
    assert_match('occurred in running always hooks', err.message)
    assert_match('for job (Job{testqueue} | BadJobWithAlwaysHookFail | [])', err.message)
    assert_match('Original error that caused job failure was AlwaysHookFailure: SyntaxError: Extra Bad job!', err.message)
  end

  class BadJobEverythingFails < BadJobWithOnFailureHookFail
    def self.always_hook(*_args)
      raise AlwaysHookFailure.new("Your ensure block has failed")
    end
  end

  it "throws errors with helpful messages if failure occurs during always hooks, on_failure hooks and perform" do
    err = assert_raises RuntimeError do
      perform_job(BadJobEverythingFails)
    end
    assert_match('Additional error (AlwaysHookFailure: Your ensure block has failed', err.message)
    assert_match('occurred in running always hooks', err.message)
    assert_match('for job (Job{testqueue} | BadJobEverythingFails | [])', err.message)
    assert_match('Original error that caused job failure was AlwaysHookFailure: RuntimeError: Additional error', err.message)
    assert_match('(RuntimeError: This job is just so bad!) occurred in running failure hooks', err.message)
    assert_match('Original error that caused job failure was RuntimeError: SyntaxError: Extra Bad job!', err.message)
  end

  class ::AlwaysJobSucceedsHookRescuesInternally
    class InternalDetail < StandardError; end
    class HookFailure < StandardError; end

    def self.perform(history)
      history << :perform
    end

    def self.always_hook(history)
      begin
        raise InternalDetail, 'internal detail'
      rescue InternalDetail
        raise HookFailure, 'hook blew up'
      end
    end
  end

  it "does not blame the job when only the always hook fails" do
    history = []
    err = assert_raises AlwaysJobSucceedsHookRescuesInternally::HookFailure do
      perform_job(AlwaysJobSucceedsHookRescuesInternally, history)
    end

    assert_equal 'hook blew up', err.message
    assert_equal [:perform], history
  end

  class ::AlwaysJobThatDoesNotPerform
    def self.before_perform_dont(history)
      raise Resque::Job::DontPerform
    end
    def self.perform(history)
      history << :perform
    end
    def self.always_track_history(history)
      history << :always_track_history
    end
  end

  it "it calls always when before_perform aborts the job with DontPerform" do
    result = perform_job(AlwaysJobThatDoesNotPerform, history=[])
    assert_equal false, result, "perform returned false"
    assert_equal history, [:always_track_history]
  end
end

describe "Resque::Job after_enqueue" do
  include PerformJob

  class ::AfterEnqueueJob
    @queue = :jobs
    def self.after_enqueue_record_history(history)
      history << :after_enqueue
    end

    def self.perform(history)
    end
  end

  it "the after enqueue hook should run" do
    history = []
    @worker = Resque::Worker.new(:jobs)
    Resque.enqueue(AfterEnqueueJob, history)
    @worker.work(0)
    assert_equal history, [:after_enqueue], "after_enqueue was not run"
  end
end


describe "Resque::Job before_enqueue" do
  include PerformJob

  class ::BeforeEnqueueJob
    @queue = :jobs
    def self.before_enqueue_record_history(history)
      history << :before_enqueue
    end

    def self.perform(history)
    end
  end

  class ::BeforeEnqueueJobAbort
    @queue = :jobs
    def self.before_enqueue_abort(history)
      false
    end

    def self.perform(history)
    end
  end

  it "the before enqueue hook should run" do
    history = []
    @worker = Resque::Worker.new(:jobs)
    assert Resque.enqueue(BeforeEnqueueJob, history)
    @worker.work(0)
    assert_equal history, [:before_enqueue], "before_enqueue was not run"
  end

  it "a before enqueue hook that returns false should prevent the job from getting queued" do
    Resque.remove_queue(:jobs)
    history = []
    @worker = Resque::Worker.new(:jobs)
    assert_nil Resque.enqueue(BeforeEnqueueJobAbort, history)
    assert_equal 0, Resque.size(:jobs)
  end
end

describe "Resque::Job after_dequeue" do
  include PerformJob

  class ::AfterDequeueJob
    @queue = :jobs
    def self.after_dequeue_record_history(history)
      history << :after_dequeue
    end

    def self.perform(history)
    end
  end

  it "the after dequeue hook should run" do
    history = []
    @worker = Resque::Worker.new(:jobs)
    Resque.dequeue(AfterDequeueJob, history)
    @worker.work(0)
    assert_equal history, [:after_dequeue], "after_dequeue was not run"
  end
end


describe "Resque::Job before_dequeue" do
  include PerformJob

  class ::BeforeDequeueJob
    @queue = :jobs
    def self.before_dequeue_record_history(history)
      history << :before_dequeue
    end

    def self.perform(history)
    end
  end

  class ::BeforeDequeueJobAbort
    @queue = :jobs
    def self.before_dequeue_abort(history)
      false
    end

    def self.perform(history)
    end
  end

  it "the before dequeue hook should run" do
    history = []
    @worker = Resque::Worker.new(:jobs)
    Resque.dequeue(BeforeDequeueJob, history)
    @worker.work(0)
    assert_equal history, [:before_dequeue], "before_dequeue was not run"
  end

  it "a before dequeue hook that returns false should prevent the job from getting dequeued" do
    history = []
    assert_nil Resque.dequeue(BeforeDequeueJobAbort, history)
  end
end

describe "Resque::Job all hooks" do
  include PerformJob

  class ::VeryHookyJob
    def self.before_perform_record_history(history)
      history << :before_perform
    end
    def self.around_perform_record_history(history)
      history << :start_around_perform
      yield
      history << :finish_around_perform
    end
    def self.perform(history)
      history << :perform
    end
    def self.after_perform_record_history(history)
      history << :after_perform
    end
    def self.on_failure_record_history(exception, history)
      history << exception.message
    end
  end

  it "the complete hook order" do
    result = perform_job(VeryHookyJob, history=[])
    assert_equal true, result, "perform returned true"
    assert_equal history, [
      :before_perform,
      :start_around_perform,
      :perform,
      :finish_around_perform,
      :after_perform
    ]
  end

  class ::VeryHookyJobThatFails
    def self.before_perform_record_history(history)
      history << :before_perform
    end
    def self.around_perform_record_history(history)
      history << :start_around_perform
      yield
      history << :finish_around_perform
    end
    def self.perform(history)
      history << :perform
    end
    def self.after_perform_record_history(history)
      history << :after_perform
      raise StandardError, "oh no"
    end
    def self.on_failure_record_history(exception, history)
      history << exception.message
    end
  end

  it "the complete hook order with a failure at the last minute" do
    history = []
    assert_raises StandardError do
      perform_job(VeryHookyJobThatFails, history)
    end
    assert_equal history, [
      :before_perform,
      :start_around_perform,
      :perform,
      :finish_around_perform,
      :after_perform,
      "oh no"
    ]
  end

  class ::CallbacksInline
    @queue = :callbacks_inline

    def self.before_perform_record_history(history, count)
      history << :before_perform
      count['count'] += 1
    end

    def self.after_perform_record_history(history, count)
      history << :after_perform
      count['count'] += 1
    end

    def self.around_perform_record_history(history, count)
      history << :start_around_perform
      count['count'] += 1
      yield
      history << :finish_around_perform
      count['count'] += 1
    end

    def self.perform(history, count)
      history << :perform
      $history = history
      $count = count
    end
  end

  it "it runs callbacks when inline is true" do
    begin
      Resque.inline = true
      # Sending down two parameters that can be passed and updated by reference
      result = Resque.enqueue(CallbacksInline, [], {'count' => 0})
      assert_equal true, result, "perform returned true"
      assert_equal $history, [:before_perform, :start_around_perform, :perform, :finish_around_perform, :after_perform]
      assert_equal 4, $count['count']
    ensure
      Resque.inline = false
    end
  end
end

describe "Resque.dup_job_args" do
  include PerformJob

  module RecordArgs
    def before_perform_change_args(options)
      options['before'] = true
      options.default = 'fallback'
    end

    def after_perform_record_args(options)
      options['seen_by'] = 'after_perform'
    end

    def on_failure_record_args(_exception, options)
      options['seen_by'] = 'on_failure'
    end
  end

  class ::ArgChangingJob
    extend RecordArgs

    def self.perform(options)
      raise "before_perform changes are missing" unless options['before'] && options['missing'] == 'fallback'

      options.delete('id')
      options['tags'].first << '!'
      raise options['error'] if options.key?('error')
    end
  end

  class ::ArgChangingJobWithAroundHook < ArgChangingJob
    def self.around_perform_yield(_options)
      yield
    end
  end

  after { Resque.dup_job_args = nil }

  it "keeps changes made by perform out of the hooks' arguments" do
    Resque.dup_job_args = true

    [ArgChangingJob, ArgChangingJobWithAroundHook].each do |job|
      options = { 'id' => 1, 'tags' => ['a'.dup] }
      perform_job(job, options)
      assert_equal({ 'id' => 1, 'tags' => ['a'], 'before' => true, 'seen_by' => 'after_perform' }, options)

      options = { 'id' => 1, 'tags' => ['a'.dup], 'error' => 'oh no' }
      assert_raises(RuntimeError) { perform_job(job, options) }
      assert_equal({ 'id' => 1, 'tags' => ['a'], 'error' => 'oh no', 'before' => true, 'seen_by' => 'on_failure' }, options)
    end
  end

  it "is off by default" do
    options = { 'id' => 1, 'tags' => ['a'.dup] }
    perform_job(ArgChangingJob, options)

    assert_equal({ 'tags' => ['a!'], 'before' => true, 'seen_by' => 'after_perform' }, options)
  end
end
