# frozen_string_literal: true

require "sinatra"
require "json"
require "logger"
require "openssl"
require "opentelemetry/sdk"
require "opentelemetry/instrumentation/all"
require_relative "./models"

set :port, 8081
set :bind, "0.0.0.0"
# Disable all protection for inter-service communication
disable :protection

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
    c.service_name = "mechanic_service"
    c.service_version = "1.0.0"

    exporter = OpenTelemetry::Exporter::OTLP::Exporter.new(
      endpoint: otel_endpoint
    )
    c.add_span_processor(
      OpenTelemetry::SDK::Trace::Export::BatchSpanProcessor.new(exporter)
    )

    c.use_all
  end

  tracer = OpenTelemetry.tracer_provider.tracer("mechanic_service")
  logger.info "✅ OpenTelemetry initialized"
rescue => e
  logger.error "❌ OpenTelemetry setup failed: #{e.class} - #{e.message}"
  logger.error e.backtrace.first(5).join("\n")
  tracer = nil
end

# Default mechanic ID
MECHANIC_ID = ENV.fetch("MECHANIC_ID", "mechanic_123")

# Confirm work order
post "/mechanic/confirm" do
  content_type :json

  data = JSON.parse(request.body.read)
  work_order_id = data["work_order_id"]
  mechanic_id = data["mechanic_id"] || MECHANIC_ID

  unless work_order_id
    status 400
    return { error: "Missing work_order_id" }.to_json
  end

  tracer.in_span("mechanic.confirm_work_order") do |span|
    span.set_attribute("work_order_id", work_order_id)
    span.set_attribute("mechanic_id", mechanic_id)

    # Simulate some processing time
    sleep(0.1)

    logger.info "✅ Mechanic #{mechanic_id} confirmed work order #{work_order_id}"

    status 200
    {
      status: "confirmed",
      work_order_id: work_order_id,
      mechanic_id: mechanic_id,
      confirmed_at: Time.now.iso8601
    }.to_json
  end
end

# Get mechanic info
get "/mechanic/info" do
  content_type :json
  {
    mechanic_id: MECHANIC_ID,
    status: "available",
    service: "mechanic_service"
  }.to_json
end

# Health check
get "/health" do
  content_type :json
  { status: "ok", service: "mechanic_service" }.to_json
end

logger.info "🔧 Mechanic Service started on port 8081"
logger.info "👤 Mechanic ID: #{MECHANIC_ID}"

