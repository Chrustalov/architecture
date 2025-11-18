require "bunny"
require "logger"

module EventConfig
  EXCHANGE_NAME = "work_orders".freeze
  MAX_RETRIES = 10
  RETRY_DELAY = 3

  def self.logger
    @logger ||= Logger.new($stdout, level: Logger::INFO)
  end

  def self.bunny_connection
    @bunny_connection ||= connect_with_retry
  end

  def self.connect_with_retry
    amqp_url = ENV.fetch("RABBITMQ_URL", "amqp://admin:admin@rabbitmq:5672")
    logger.info "🐰 Connecting to RabbitMQ at #{amqp_url}"
    
    retries = 0
    begin
      conn = Bunny.new(amqp_url)
      conn.start
      logger.info "✅ Connected to RabbitMQ"
      conn
    rescue => e
      retries += 1
      if retries < MAX_RETRIES
        logger.warn "⚠️ Failed to connect to RabbitMQ (attempt #{retries}/#{MAX_RETRIES}): #{e.message}. Retrying in #{RETRY_DELAY}s..."
        sleep RETRY_DELAY
        retry
      else
        logger.error "❌ Failed to connect to RabbitMQ after #{MAX_RETRIES} attempts"
        raise
      end
    end
  end

  def self.channel
    @channel ||= begin
      ch = bunny_connection.create_channel
      ch.prefetch(1) # Process one message at a time
      ch
    end
  end

  def self.exchange
    @exchange ||= channel.topic(EXCHANGE_NAME, durable: true)
  end

  def self.reset_connection!
    @bunny_connection&.close rescue nil
    @channel&.close rescue nil
    @bunny_connection = nil
    @channel = nil
    @exchange = nil
  end
end


