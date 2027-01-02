require 'base64'
require 'sinatra/base'
require 'tilt/erb'
require 'resque'
require 'resque/server_helper'
require 'resque/version'
require 'time'
require 'yaml'

if defined?(Encoding) && Encoding.default_external != Encoding::UTF_8
  Encoding.default_external = Encoding::UTF_8
end

module Resque
  class Server < Sinatra::Base
    dir = File.dirname(File.expand_path(__FILE__))

    set :views,  "#{dir}/server/views"

    if respond_to? :public_folder
      set :public_folder, "#{dir}/server/public"
    else
      set :public, "#{dir}/server/public"
    end

    set :static, true
    set :show_exceptions, false

    helpers do
      include Resque::ServerHelper
    end

    before do
      halt 403, 'Cross-site request rejected' if !request.safe? && cross_site_request?
    end

    def cross_site_request?
      if (fetch_site = request.env['HTTP_SEC_FETCH_SITE'])
        !%w[same-origin none].include?(fetch_site)
      elsif (origin = request.env['HTTP_ORIGIN'])
        origin != request.base_url
      else
        false
      end
    end

    # Positions shift when other failures are removed, so check that the
    # failure at this one is still the one the page showed.
    def check_failure_id(index, queue = nil)
      return unless params[:failure_id]

      failure = [Resque::Failure.all(index, 1, queue)].flatten.first
      return if failure && failure['failure_id'].to_s == params[:failure_id]

      halt 409, 'The list of failed jobs has changed. Reload the page and try again.'
    end

    def show(page, layout = true)
      response["Cache-Control"] = "max-age=0, private, must-revalidate"
      begin
        erb page.to_sym, {:layout => layout}, :resque => Resque
      rescue ::Redis::CannotConnectError
        status 503
        erb :error, {:layout => false}, :error => "Can't connect to Redis!"
      rescue Errno::ECONNREFUSED
        erb :error, {:layout => false}, :error => "Can't connect to Redis! (#{Resque.redis_id})"
      end
    end

    def show_for_polling(page)
      content_type "text/html"
      @polling = true
      show(page.to_sym, false).gsub(/\s{1,}/, ' ')
    end

    # Queue names, worker IDs and Redis keys can contain slashes. The match is
    # lazy to leave the trailing slash of a URL out of the name.
    slashes = {
      mustermann_opts: { capture: { id: /.+?/, queue: /.+?/, key: /.+?/ } }
    }

    # to make things easier on ourselves
    get "/?" do
      redirect url_path(:overview)
    end

    %w( overview workers ).each do |page|
      get "/#{page}.poll/?" do
        show_for_polling(page)
      end

      get "/#{page}/:id.poll/?", slashes do
        show_for_polling(page)
      end
    end

    %w( overview queues working workers ).each do |page|
      get "/#{page}/?" do
        show page
      end

      get "/#{page}/:id/?", slashes do
        show page
      end
    end

    post "/queues/:id/remove", slashes do
      Resque.remove_queue(params[:id])
      redirect u('queues')
    end

    post "/queues/:id/remove-job", slashes do
      begin
        # Older forms send plain JSON. Keep the exact bytes for Redis LREM.
        payload = params[:payload]
        if params.key?(:payload64)
          payload = Base64.strict_decode64(params[:payload64].to_s)
        end
        halt 400, 'Missing job payload' if payload.to_s.empty?
        Resque.decode(payload)
      rescue ArgumentError, Resque::Helpers::DecodeException
        halt 400, 'Invalid job payload'
      end

      Resque.data_store.remove_from_queue(params[:id], payload)
      redirect u("queues/#{params[:id]}")
    end

    get "/failed/?" do
      if Resque::Failure.url
        redirect Resque::Failure.url
      else
        show :failed
      end
    end

    get "/failed/:queue/?", slashes do
      if Resque::Failure.url
        redirect Resque::Failure.url
      else
        show :failed
      end
    end

    post "/failed/clear" do
      Resque::Failure.clear
      redirect u('failed')
    end

    post "/failed/clear_retried" do
      Resque::Failure.clear_retried
      redirect u('failed')
    end

    post "/failed/:queue/clear", slashes do
      Resque::Failure.clear params[:queue]
      redirect u('failed')
    end

    post "/failed/requeue/all" do
      Resque::Failure.requeue_all
      redirect u('failed')
    end

    post "/failed/:queue/requeue/all", slashes do
      Resque::Failure.requeue_queue Resque::Failure.job_queue_name(params[:queue])
      redirect url_path("/failed/#{params[:queue]}")
    end

    post "/failed/requeue/:index/?" do
      check_failure_id(params[:index])
      Resque::Failure.requeue(params[:index])
      if request.xhr?
        return Resque::Failure.all(params[:index])['retried_at']
      else
        redirect u('failed')
      end
    end

    post "/failed/:queue/requeue/:index/?", slashes do
      check_failure_id(params[:index], params[:queue])
      Resque::Failure.requeue(params[:index], params[:queue])
      if request.xhr?
        return Resque::Failure.all(params[:index],1,params[:queue])['retried_at']
      else
        redirect url_path("/failed/#{params[:queue]}")
      end
    end

    post "/failed/remove/:index/?" do
      check_failure_id(params[:index])
      Resque::Failure.remove(params[:index])
      redirect u('failed')
    end

    post "/failed/:queue/remove/:index/?", slashes do
      check_failure_id(params[:index], params[:queue])
      Resque::Failure.remove(params[:index], params[:queue])
      redirect url_path("/failed/#{params[:queue]}")
    end

    get "/stats/?" do
      redirect url_path("/stats/resque")
    end

    get "/stats/:id/?" do
      show :stats
    end

    get "/stats/keys/:key/?", slashes do
      show :stats
    end

    get "/stats.txt/?" do
      info = Resque.info

      stats = []
      stats << "resque.pending=#{info[:pending]}"
      stats << "resque.processed+=#{info[:processed]}"
      stats << "resque.failed+=#{info[:failed]}"
      stats << "resque.workers=#{info[:workers]}"
      stats << "resque.working=#{info[:working]}"

      Resque.queues.each do |queue|
        stats << "queues.#{queue}=#{Resque.size(queue)}"
      end

      content_type 'text/plain'
      stats.join "\n"
    end

    def resque
      Resque
    end

    def self.tabs
      @tabs ||= ["Overview", "Working", "Failed", "Queues", "Workers", "Stats"]
    end

    def self.url_prefix=(url_prefix)
      @url_prefix = url_prefix
    end

    def self.url_prefix
      (@url_prefix.nil? || @url_prefix.empty?) ? '' : @url_prefix + '/'
    end
  end
end
