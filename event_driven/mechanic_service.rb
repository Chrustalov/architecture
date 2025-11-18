require "sinatra"
require "json"
require "logger"
require "opentelemetry/sdk"
require "opentelemetry/instrumentation/all"
require_relative "../models"
require_relative "./config"

set :port, 8091
set :bind, "0.0.0.0"
set :protection, false

logger = Logger.new($stdout, level: Logger::INFO)

# OpenTelemetry setup
begin
  require "opentelemetry/exporter/otlp"
  require "opentelemetry/sdk"

  # Use OTLP HTTP endpoint on otel-collector (HTTP/protobuf)
  otel_endpoint = ENV.fetch("OTEL_EXPORTER_OTLP_ENDPOINT", "http://otel-collector:4318/v1/traces")
  logger.info "🔍 OpenTelemetry endpoint (event mechanic): #{otel_endpoint}"

  OpenTelemetry::SDK.configure do |c|
    c.service_name = "mechanic_service_event"
    c.service_version = "1.0.0"

    exporter = OpenTelemetry::Exporter::OTLP::Exporter.new(
      endpoint: otel_endpoint
    )
    c.add_span_processor(
      OpenTelemetry::SDK::Trace::Export::BatchSpanProcessor.new(exporter)
    )

    c.use_all
  end

  tracer = OpenTelemetry.tracer_provider.tracer("mechanic_service_event")
  logger.info "✅ OpenTelemetry (event mechanic) initialized"
rescue => e
  logger.error "❌ OpenTelemetry (event mechanic) setup failed: #{e.class} - #{e.message}"
  tracer = nil
end

MECHANIC_ID = ENV.fetch("MECHANIC_ID", "mechanic_123")

# Subscribe to "work_order.created" and publish "work_order.confirmed"
Thread.new do
  loop do
    begin
      channel = EventConfig.channel
      exchange = EventConfig.exchange

      queue = channel.queue("mechanic.work_order.created", durable: true)
      queue.bind(exchange, routing_key: "work_order.created")

      logger.info "📥 Mechanic (event) subscribed to work_order.created"

      queue.subscribe(block: true, manual_ack: true) do |delivery_info, _properties, payload|
        begin
          data = JSON.parse(payload)
          event_type = data["event_type"]
          event_data = data["data"] || {}
          work_order_id = event_data["work_order_id"]

          tracer&.in_span("mechanic_event.handle_#{event_type}") do |span|
            span.set_attribute("event_type", event_type)
            span.set_attribute("work_order_id", work_order_id)
            span.set_attribute("mechanic_id", MECHANIC_ID)

            # Simulate processing
            sleep(0.1)

            logger.info "🔧 [event] Mechanic #{MECHANIC_ID} processing work order #{work_order_id}"

            # Publish confirmation event
            confirm_event = WorkOrderEvent.new(
              event_id:   data["event_id"],
              event_type: "work_order.confirmed",
              timestamp:  Time.now,
              data: {
                work_order_id: work_order_id,
                mechanic_id:   MECHANIC_ID
              }
            )

            exchange.publish(
              confirm_event.to_h.to_json,
              routing_key: "work_order.confirmed",
              persistent: true
            )

            logger.info "📤 Published event work_order.confirmed for #{work_order_id}"
          end

          channel.ack(delivery_info.delivery_tag)
        rescue => e
          logger.error "❌ Mechanic (event) failed to process message: #{e.class} - #{e.message}"
          logger.error e.backtrace.first(5).join("\n")
          channel.nack(delivery_info.delivery_tag, false, true)
        end
      end
    rescue => e
      logger.error "❌ Mechanic (event) subscription failed: #{e.class} - #{e.message}"
      logger.error "🔄 Retrying subscription in 5 seconds..."
      sleep 5
      EventConfig.reset_connection!
    end
  end
end

get "/health" do
  content_type :json
  { status: "ok", service: "mechanic_service_event", mechanic_id: MECHANIC_ID }.to_json
end

logger.info "🔧 Mechanic Service (event-driven) started on port 8091"
logger.info "👤 Mechanic ID (event): #{MECHANIC_ID}"


