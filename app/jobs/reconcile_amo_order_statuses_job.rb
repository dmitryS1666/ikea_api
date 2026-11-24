class ReconcileAmoOrderStatusesJob < ApplicationJob
  queue_as :default

  def perform
    begin
      Amo::WebhookSubscription.ensure_enabled!
    rescue StandardError => e
      Rails.logger.error("[AmoCRM] webhook ensure failed: #{e.class} #{e.message}")
    end

    Amo::OrderStatusReconcileService.call
  end
end
