require "sinatra"
require "json"
require "logger"
require "opentelemetry/sdk"
require "opentelemetry/instrumentation/all"
require_relative "../models"
require_relative "./config"

set :port, 8090
set :bind, "0.0.0.0"
set :protection, false

# Logger
logger = Logger.new($stdout, level: Logger::INFO)

# OpenTelemetry setup
begin
  require "opentelemetry/exporter/otlp"
  require "opentelemetry/sdk"

  # Use OTLP HTTP endpoint on otel-collector (HTTP/protobuf)
  otel_endpoint = ENV.fetch("OTEL_EXPORTER_OTLP_ENDPOINT", "http://otel-collector:4318/v1/traces")
  logger.info "🔍 OpenTelemetry endpoint (event manager): #{otel_endpoint}"

  OpenTelemetry::SDK.configure do |c|
    c.service_name = "manager_service_event"
    c.service_version = "1.0.0"

    exporter = OpenTelemetry::Exporter::OTLP::Exporter.new(
      endpoint: otel_endpoint
    )
    c.add_span_processor(
      OpenTelemetry::SDK::Trace::Export::BatchSpanProcessor.new(exporter)
    )

    c.use_all
  end

  tracer = OpenTelemetry.tracer_provider.tracer("manager_service_event")
  logger.info "✅ OpenTelemetry (event manager) initialized"
rescue => e
  logger.error "❌ OpenTelemetry (event manager) setup failed: #{e.class} - #{e.message}"
  tracer = nil
end

# In-memory storage
work_order_store = WorkOrderStore.new

# Subscribe to "work_order.confirmed" events from RabbitMQ in a background thread
Thread.new do
  loop do
    begin
      channel = EventConfig.channel
      exchange = EventConfig.exchange

      queue = channel.queue("manager.work_order.confirmed", durable: true)
      queue.bind(exchange, routing_key: "work_order.confirmed")

      logger.info "📥 Manager (event) subscribed to work_order.confirmed"

      queue.subscribe(block: true, manual_ack: true) do |delivery_info, _properties, payload|
        begin
          data = JSON.parse(payload)
          event_type = data["event_type"]
          event_data = data["data"] || {}

          tracer&.in_span("manager_event.handle_#{event_type}") do |span|
            span.set_attribute("event_type", event_type)
            span.set_attribute("work_order_id", event_data["work_order_id"])

            if event_type == "work_order.confirmed"
              wo = work_order_store.find(event_data["work_order_id"])
              if wo
                wo.confirm!(mechanic_id: event_data["mechanic_id"])
                work_order_store.update(wo)
                logger.info "✅ [event] Updated work order #{wo.id} to confirmed (mechanic #{event_data['mechanic_id']})"
              else
                logger.warn "⚠️ [event] Work order #{event_data['work_order_id']} not found in store"
              end
            end
          end

          channel.ack(delivery_info.delivery_tag)
        rescue => e
          logger.error "❌ Failed to process confirmed event: #{e.class} - #{e.message}"
          logger.error e.backtrace.first(5).join("\n")
          channel.nack(delivery_info.delivery_tag, false, true)
        end
      end
    rescue => e
      logger.error "❌ Manager (event) subscription failed: #{e.class} - #{e.message}"
      logger.error "🔄 Retrying subscription in 5 seconds..."
      sleep 5
      EventConfig.reset_connection!
    end
  end
end

# Create work order and publish event
post "/manager_event/work_order" do
  content_type :json

  data = JSON.parse(request.body.read)
  work_order_id = data["work_order_id"]
  client_id = data["client_id"]
  vehicle_id = data["vehicle_id"]
  service_type = data["service_type"]
  description = data["description"]

  unless work_order_id && client_id && vehicle_id && service_type && description
    status 400
    return { error: "Missing required fields" }.to_json
  end

  tracer&.in_span("manager_event.create_work_order") do |span|
    span.set_attribute("work_order_id", work_order_id)
    span.set_attribute("client_id", client_id)
    span.set_attribute("service_type", service_type)

    work_order = WorkOrder.build_new(
      id:           work_order_id,
      client_id:    client_id,
      vehicle_id:   vehicle_id,
      service_type: service_type,
      description:  description
    )

    work_order_store.add(work_order)

    # Publish event to RabbitMQ
    event = work_order.to_event("work_order.created")
    EventConfig.exchange.publish(
      event.to_h.to_json,
      routing_key: "work_order.created",
      persistent: true
    )

    logger.info "📤 Published event work_order.created for #{work_order_id}"

    status 201
    work_order.to_h.to_json
  end
end

# Query work orders (same as in classic)
get "/manager_event/work_orders" do
  content_type :json
  work_order_store.all.map(&:to_h).to_json
end

# Query single work order
get "/manager_event/work_order/:id" do
  content_type :json
  wo = work_order_store.find(params[:id])
  if wo
    wo.to_h.to_json
  else
    status 404
    { error: "Work order not found" }.to_json
  end
end

get "/health" do
  content_type :json
  { status: "ok", service: "manager_service_event" }.to_json
end

logger.info "🚀 Manager Service (event-driven) started on port 8090"


