require 'test_helper'
require 'resque/server_helper'

describe 'Resque::ServerHelper' do
  include Resque::ServerHelper

  def exists?(key)
    if Gem::Version.new(Redis::VERSION) >= Gem::Version.new('4.2.0')
      Resque.redis.exists?(key)
    else
      Resque.redis.exists(key)
    end
  end

  describe 'failed_end_at' do
    def params
      @params || {}
    end

    it 'returns last index on last page when items do not fill the page' do
      @params = { start: '40' }
      @failed_size = 49

      assert_equal 48, failed_end_at
    end

    it 'returns last index on a full page' do
      @params = { start: '20' }
      @failed_size = 49

      assert_equal 39, failed_end_at
    end

    it 'returns last index when total equals per page' do
      @params = { start: '0' }
      @failed_size = 20

      assert_equal 19, failed_end_at
    end
  end

  describe 'page_entries_info' do
    it 'shows 1-based positions capped at the total' do
      assert_equal 'No jobs', page_entries_info(0, -1, 0, 'job')
      assert_equal 'Showing <b>1</b> job', page_entries_info(0, 0, 1, 'job')
      assert_equal 'Showing 1 to 17 of <b>17</b> jobs', page_entries_info(0, 19, 17, 'job')
      assert_equal 'Showing 21 to 40 of <b>55</b> jobs', page_entries_info(20, 39, 55, 'job')
      assert_equal 'Showing 41 to 55 of <b>55</b>', page_entries_info(40, 59, 55)
    end
  end

  describe 'redis_get_size' do
    describe 'when the data type is none' do
      it 'returns 0' do
        refute exists?('none')
        assert_equal 0, redis_get_size('none')
      end
    end

    describe 'when the data type is hash' do
      it 'returns the number of fields contained in the hash' do
        Resque.redis.hset('hash','f1', 'v1')
        Resque.redis.hset('hash','f2', 'v2')
        assert_equal 2, redis_get_size('hash')
      end
    end

    describe 'when the data type is list' do
      it 'returns the length of the list' do
        Resque.redis.rpush('list', 'v1')
        Resque.redis.rpush('list', 'v2')
        assert_equal 2, redis_get_size('list')
      end
    end

    describe 'when the data type is set' do
      it 'returns the number of elements of the set' do
        Resque.redis.sadd('set', ['v1', 'v2'])
        assert_equal 2, redis_get_size('set')
      end
    end

    describe 'when the data type is string' do
      it 'returns the length of the string' do
        Resque.redis.set('string', 'test value')
        assert_equal 'test value'.length, redis_get_size('string')
      end
    end

    describe 'when the data type is zset' do
      it 'returns the number of elements of the zset' do
        Resque.redis.zadd('zset', 1, 'v1')
        Resque.redis.zadd('zset', 2, 'v2')
        assert_equal 2, redis_get_size('zset')
      end
    end
  end

  describe 'redis_get_value_as_array' do
    describe 'when the data type is none' do
      it 'returns an empty array' do
        refute exists?('none')
        assert_equal [], redis_get_value_as_array('none')
      end
    end

    describe 'when the data type is hash' do
      it 'returns an array of 20 elements counting from `start`' do
        Resque.redis.hset('hash','f1', 'v1')
        Resque.redis.hset('hash','f2', 'v2')
        assert_equal [['f1', 'v1'], ['f2', 'v2']], redis_get_value_as_array('hash')
      end
    end

    describe 'when the data type is list' do
      it 'returns an array of 20 elements counting from `start`' do
        Resque.redis.rpush('list', 'v1')
        Resque.redis.rpush('list', 'v2')
        assert_equal ['v1', 'v2'], redis_get_value_as_array('list')
      end

      it 'returns 20 elements per page' do
        Resque.redis.rpush('list', (1..25).map(&:to_s))
        assert_equal ('1'..'20').to_a, redis_get_value_as_array('list')
        assert_equal ('21'..'25').to_a, redis_get_value_as_array('list', 20)
      end
    end

    describe 'when the data type is set' do
      it 'returns an array of 20 elements counting from `start`' do
        Resque.redis.sadd('set', ['v1', 'v2'])
        assert_equal ['v1', 'v2'], redis_get_value_as_array('set').sort
      end
    end

    describe 'when the data type is string' do
      it 'returns an array of value' do
        Resque.redis.set('string', 'test value')
        assert_equal ['test value'], redis_get_value_as_array('string')
      end
    end

    describe 'when the data type is zset' do
      it 'returns an array of 20 elements counting from `start`' do
        Resque.redis.zadd('zset', 1, 'v1')
        Resque.redis.zadd('zset', 2, 'v2')
        assert_equal ['v1', 'v2'], redis_get_value_as_array('zset')
      end
    end
  end
end
