module Resque
  module Failure
    # Shared implementation for atomic retries in the Redis failure backends.
    module ClaimOnce # :nodoc:
      def self.claim(data_store, id, failed_queue)
        raw = data_store.get_item_from_failed_queue(id, failed_queue)
        return :conflict unless raw
        item = Resque.decode(raw)
        return if item['retried_at']
        return unless item['payload']['class']

        item['retried_at'] = UTF8Util.clean(
          Time.now.strftime("%Y/%m/%d %H:%M:%S %Z")
        )
        claimed = data_store.replace_item_in_failed_queue(
          id, raw, Resque.encode(item), failed_queue
        )
        unless claimed
          current = data_store.get_item_from_failed_queue(id, failed_queue)
          current = Resque.decode(current) if current
          if current.is_a?(Hash) && current['retried_at']
            original = current.reject { |key, _| key == 'retried_at' }
            expected = Resque.decode(raw)
            expected.delete('retried_at')
            return if original == expected
          end
          return :conflict
        end

        Job.create(item['queue'], item['payload']['class'],
                   *item['payload']['args'])
      end
    end
  end
end
