# Подтягивает статус открытых заказов из AmoCRM.
# Вебхук status_lead AMO периодически не доставляет, поэтому это запасной канал.
# Статус двигаем только вперёд по воронке (и в «Отменён»): опрос не должен
# откатить заказ, который сайт только что протолкнул в AMO, например после оплаты.
module Amo
  class OrderStatusReconcileService
    BATCH_SIZE = 100
    PIPELINE = %w[
      created
      processing
      confirmed
      paid
      purchased
      received_poland
      preparing_for_shipment
      export_eu
      customs_poland
      on_border
      customs_belarus
      shipped
      arrived_pvz
      handed_to_courier
      handed_to_courier_ikeya
      completed
    ].freeze
    TERMINAL_STATUSES = %w[completed cancelled].freeze

    def self.call(scope: nil, pause: 0.2)
      new(scope: scope, pause: pause).call
    end

    def initialize(scope: nil, pause: 0.2)
      @scope = scope
      @pause = pause
    end

    def call
      stats = { checked: 0, updated: 0, unchanged: 0, skipped_regression: 0, unmapped: 0, missing: 0, changes: [] }
      batches = 0

      order_scope.find_in_batches(batch_size: BATCH_SIZE) do |orders|
        sleep(@pause) if batches.positive? && @pause.to_f.positive?
        batches += 1
        leads = fetch_leads(orders)
        leads_by_id = leads.index_by { |lead| lead["id"].to_s }

        orders.each do |order|
          stats[:checked] += 1
          lead = leads_by_id[order.crm_external_id.to_s]
          if lead.nil?
            stats[:missing] += 1
            next
          end

          apply_lead_status!(order, lead, stats)
        end
      end

      Rails.logger.info("[AmoCRM] status reconcile #{stats.inspect}")
      stats
    end

    private

    def order_scope
      return @scope if @scope

      Order.where(checkout_draft: false)
           .where.not(crm_external_id: [nil, ""])
           .where.not(status: Order.statuses.values_at(*TERMINAL_STATUSES))
    end

    def fetch_leads(orders)
      ids = orders.filter_map { |order| Integer(order.crm_external_id, exception: false) }
      ids.select!(&:positive?)
      return [] if ids.empty?

      response = CrmIntegrationService.get(
        "#{CrmIntegrationService.base_url}/api/v4/leads",
        headers: CrmIntegrationService.headers,
        query: leads_query(ids)
      )
      return [] if response.code.to_i == 204
      unless response.success?
        raise CrmIntegrationService::Error, "Amo leads fetch failed: HTTP #{response.code}"
      end

      Array(response.parsed_response&.dig("_embedded", "leads"))
    end

    def leads_query(ids)
      query = { limit: ids.size }
      ids.each_with_index { |id, index| query[:"filter[id][#{index}]"] = id }
      query
    end

    def apply_lead_status!(order, lead, stats)
      status_id = lead["status_id"].to_i
      new_status = Order.statuses.key(status_id)
      if new_status.blank?
        stats[:unmapped] += 1
        Rails.logger.warn(
          "[AmoCRM] status reconcile unmapped status_id=#{status_id} " \
          "order=#{order.public_uid} lead=#{lead['id']}"
        )
        return
      end

      if new_status == order.status
        stats[:unchanged] += 1
        return
      end

      unless forward_or_cancel?(order.status, new_status)
        stats[:skipped_regression] += 1
        Rails.logger.info(
          "[AmoCRM] status reconcile skip regression order=#{order.public_uid} " \
          "#{order.status} -> #{new_status}"
        )
        return
      end

      previous_status = order.status
      order.status_change_source = "amo_poll"
      order.status_changed_at = Time.current
      order.status_change_raw_payload = {
        "lead_id" => lead["id"],
        "status_id" => status_id,
        "previous_status" => previous_status
      }
      order.update!(status: new_status)
      stats[:updated] += 1
      stats[:changes] << "#{order.public_uid} #{previous_status} -> #{new_status}"
      Rails.logger.info("[AmoCRM] status reconcile order=#{order.public_uid} #{previous_status} -> #{new_status}")
    end

    def forward_or_cancel?(current_status, new_status)
      return true if new_status == "cancelled"
      return false if current_status == "cancelled"

      current_rank = PIPELINE.index(current_status.to_s)
      new_rank = PIPELINE.index(new_status.to_s)
      return false if current_rank.nil? || new_rank.nil?

      new_rank > current_rank
    end
  end
end
