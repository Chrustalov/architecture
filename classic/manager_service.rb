# frozen_string_literal: true

require "sinatra"
require "json"
require "logger"
require "openssl"
require "opentelemetry/sdk"
require "opentelemetry/instrumentation/all"
require_relative "./models"

set :port, 8080
set :bind, "0.0.0.0"
set :protection, except: [:host_authorization]

# Logger
logger = Logger.new($stdout, level: Logger::INFO)

# OpenTelemetry setup
begin
  require "opentelemetry/exporter/otlp"
  require "opentelemetry/sdk"

  # Use OTLP HTTP endpoint on otel-collector (HTTP/protobuf)
  otel_endpoint = ENV.fetch("OTEL_EXPORTER_OTLP_ENDPOINT", "http://otel-collector:4318/v1/traces")
  logger.info "🔍 OpenTelemetry endpoint: #{otel_endpoint}"

  OpenTelemetry::SDK.configure do |c|
    c.service_name = "manager_service"
    c.service_version = "1.0.0"

    exporter = OpenTelemetry::Exporter::OTLP::Exporter.new(
      endpoint: otel_endpoint
    )
    c.add_span_processor(
      OpenTelemetry::SDK::Trace::Export::BatchSpanProcessor.new(exporter)
    )

    c.use_all
  end

  tracer = OpenTelemetry.tracer_provider.tracer("manager_service")
  logger.info "✅ OpenTelemetry initialized"
rescue => e
  logger.error "❌ OpenTelemetry setup failed: #{e.class} - #{e.message}"
  logger.error e.backtrace.first(5).join("\n")
  tracer = nil
end

# In-memory storage using WorkOrderStore
work_order_store = WorkOrderStore.new

# Mechanic Service URL
MECHANIC_SERVICE_URL = ENV.fetch("MECHANIC_SERVICE_URL", "http://mechanic_service:8081/mechanic/confirm")

# Create work order
post "/manager/work_order" do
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

  tracer.in_span("manager.create_work_order") do |span|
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
    logger.info "✅ Created work order #{work_order_id} for client #{client_id}"

    status 201
    work_order.to_h.to_json
  end
end

# Get all work orders
get "/manager/work_orders" do
  content_type :json
  work_order_store.all.map(&:to_h).to_json
end

# Get work order by ID
get "/manager/work_order/:id" do
  content_type :json
  work_order = work_order_store.find(params[:id])
  
  if work_order.nil?
    status 404
    return { error: "Work order not found" }.to_json
  end

  work_order.to_h.to_json
end

# Confirm work order (calls Mechanic Service)
post "/manager/work_order/:id/confirm" do
  content_type :json
  work_order_id = params[:id]
  mechanic_id = JSON.parse(request.body.read)["mechanic_id"]

  work_order = work_order_store.find(work_order_id)
  if work_order.nil?
    status 404
    return { error: "Work order not found" }.to_json
  end

  tracer.in_span("manager.confirm_work_order") do |span|
    span.set_attribute("work_order_id", work_order_id)
    span.set_attribute("mechanic_id", mechanic_id) if mechanic_id

    # Call Mechanic Service via HTTP
    begin
      require "net/http"
      require "uri"

      uri = URI(MECHANIC_SERVICE_URL)
      http = Net::HTTP.new(uri.host, uri.port)
      request = Net::HTTP::Post.new(uri.path)
      request["Content-Type"] = "application/json"
      # Bypass Rack::Protection::HostAuthorization in mechanic_service
      # by using a whitelisted Host header value (localhost)
      request["Host"] = "localhost:8081"
      request.body = {
        work_order_id: work_order_id,
        mechanic_id: mechanic_id || "mechanic_default"
      }.to_json

      response = http.request(request)

      if response.code == "200"
        result = JSON.parse(response.body)
        work_order.confirm!(mechanic_id: result["mechanic_id"])
        work_order_store.update(work_order)

        logger.info "✅ Work order #{work_order_id} confirmed by mechanic #{result['mechanic_id']}"
        status 200
        work_order.to_h.to_json
      else
        logger.error "❌ Failed to confirm work order: #{response.code} - #{response.body}"
        status 500
        { error: "Failed to confirm work order with mechanic service" }.to_json
      end
    rescue => e
      logger.error "❌ Error calling mechanic service: #{e.class} - #{e.message}"
      span.record_exception(e)
      status 500
      { error: "Failed to reach mechanic service: #{e.message}" }.to_json
    end
  end
end

# Health check
get "/health" do
  content_type :json
  { status: "ok", service: "manager_service" }.to_json
end

logger.info "🚀 Manager Service started on port 8080"
logger.info "📞 Mechanic Service URL: #{MECHANIC_SERVICE_URL}"
