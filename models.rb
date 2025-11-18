# frozen_string_literal: true

# Прості об'єктні моделі для системи автосервісу
# Без Rails, без БД – чистий Ruby

require "securerandom"
require "time"

# Клієнт автосервісу
class Client
  attr_accessor :id, :name, :phone, :email

  def initialize(id:, name:, phone:, email:)
    @id    = id
    @name  = name
    @phone = phone
    @email = email
  end
end

# Автомобіль клієнта
class Vehicle
  attr_accessor :id, :client_id, :plate_number, :model

  def initialize(id:, client_id:, plate_number:, model:)
    @id           = id
    @client_id    = client_id
    @plate_number = plate_number
    @model        = model
  end
end

# Механік (майстер), який виконує замовлення
class Mechanic
  attr_accessor :id, :name

  def initialize(id:, name:)
    @id   = id
    @name = name
  end
end

# Тип послуги (ТО, діагностика, ремонт і т.д.)
class ServiceType
  attr_accessor :id, :code, :name, :description

  def initialize(id:, code:, name:, description: nil)
    @id          = id
    @code        = code
    @name        = name
    @description = description
  end
end

# Робоче замовлення (Work Order)
class WorkOrder
  STATUSES = %i[new confirmed in_progress completed cancelled].freeze

  attr_accessor :id,
                :client_id,
                :vehicle_id,
                :service_type,
                :description,
                :status,
                :mechanic_id,
                :created_at,
                :updated_at

  def self.build_new(id:, client_id:, vehicle_id:, service_type:, description:)
    now = Time.now
    new(
      id:           id,
      client_id:    client_id,
      vehicle_id:   vehicle_id,
      service_type: service_type,
      description:  description,
      status:       :new,
      mechanic_id:  nil,
      created_at:   now,
      updated_at:   now
    )
  end

  def initialize(id:, client_id:, vehicle_id:, service_type:, description:, status:, mechanic_id:, created_at:, updated_at:)
    @id           = id
    @client_id    = client_id
    @vehicle_id   = vehicle_id
    @service_type = service_type
    @description  = description
    @status       = status
    @mechanic_id  = mechanic_id
    @created_at   = created_at
    @updated_at   = updated_at
  end

  def confirm!(mechanic_id:)
    @status      = :confirmed
    @mechanic_id = mechanic_id
    touch!
  end

  def start!
    @status = :in_progress
    touch!
  end

  def complete!
    @status = :completed
    touch!
  end

  def cancel!
    @status = :cancelled
    touch!
  end

  # event_type: "work_order.created", "work_order.confirmed" і т.д.
  def to_event(event_type)
    WorkOrderEvent.new(
      event_id:   SecureRandom.uuid,
      event_type: event_type,
      timestamp:  Time.now,
      data: {
        work_order_id: id,
        customer_id:   client_id,
        vehicle_id:    vehicle_id,
        service_type:  service_type,
        description:   description,
        status:        status,
        mechanic_id:   mechanic_id
      }
    )
  end

  def to_h
    {
      id:           id,
      client_id:    client_id,
      vehicle_id:   vehicle_id,
      service_type: service_type,
      description:  description,
      status:       status.to_s,
      mechanic_id:  mechanic_id,
      created_at:   created_at.iso8601,
      updated_at:   updated_at.iso8601
    }
  end

  private

  def touch!
    @updated_at = Time.now
  end
end

# Узагальнена модель події, яка відправляється через RabbitMQ
class WorkOrderEvent
  attr_accessor :event_id, :event_type, :timestamp, :data

  # event_type: "work_order.created", "work_order.confirmed", ...
  # data: Hash з деталями замовлення
  def initialize(event_id:, event_type:, timestamp:, data:)
    @event_id   = event_id
    @event_type = event_type
    @timestamp  = timestamp.is_a?(Time) ? timestamp : Time.parse(timestamp.to_s)
    @data       = data
  end

  # Серіалізація в Hash (зручно для JSON.dump)
  def to_h
    {
      event_id:   event_id,
      event_type: event_type,
      timestamp:  timestamp.iso8601,
      data:       data
    }
  end
end

# Дуже проста in-memory "репа" для WorkOrder,
# яку може використовувати Manager Service / Mechanic Service
class WorkOrderStore
  def initialize
    @items = {} # { id => WorkOrder }
  end

  def add(work_order)
    @items[work_order.id] = work_order
  end

  def find(id)
    @items[id]
  end

  def all
    @items.values
  end

  def update(work_order)
    @items[work_order.id] = work_order
  end
end
