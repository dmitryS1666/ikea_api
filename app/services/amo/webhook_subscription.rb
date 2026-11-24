# Держит подписку AmoCRM на смену статуса сделки включённой.
# AMO гасит вебхук после серии ошибок и сам его не поднимает.
module Amo
  class WebhookSubscription
    DEFAULT_DESTINATION = "https://ikeya.by/api/v1/webhooks/amo_crm"
    SETTINGS = ["status_lead"].freeze

    def self.ensure_enabled!
      new.ensure_enabled!
    end

    def ensure_enabled!
      destination = ENV["AMO_CRM_WEBHOOK_URL"].presence || DEFAULT_DESTINATION
      current = list_hooks.find { |hook| hook["destination"] == destination }

      if enabled_status_hook?(current)
        Rails.logger.info("[AmoCRM] status webhook already enabled dest=#{destination}")
        return :already_enabled
      end

      delete_hook(destination) if current
      create_hook(destination)
      Rails.logger.info("[AmoCRM] status webhook enabled dest=#{destination}")
      :enabled
    end

    private

    def enabled_status_hook?(hook)
      return false if hook.blank?
      return false if hook["disabled"] == true

      Array(hook["settings"]).include?("status_lead")
    end

    def list_hooks
      response = request(:get, "/api/v4/webhooks")
      return [] if response.code.to_i == 204
      unless response.success?
        raise CrmIntegrationService::Error, "Amo webhooks list failed: HTTP #{response.code}"
      end

      Array(response.parsed_response&.dig("_embedded", "webhooks"))
    end

    def delete_hook(destination)
      response = request(:delete, "/api/v4/webhooks", body: { destination: destination }.to_json)
      return if response.success? || response.code.to_i == 204

      raise CrmIntegrationService::Error, "Amo webhook delete failed: HTTP #{response.code}"
    end

    def create_hook(destination)
      response = request(
        :post,
        "/api/v4/webhooks",
        body: { destination: destination, settings: SETTINGS }.to_json
      )
      return if response.success?

      raise CrmIntegrationService::Error, "Amo webhook create failed: HTTP #{response.code} #{response.body.to_s[0, 300]}"
    end

    def request(method, path, body: nil)
      options = { headers: CrmIntegrationService.headers }
      options[:body] = body if body
      CrmIntegrationService.public_send(method, "#{CrmIntegrationService.base_url}#{path}", options)
    end
  end
end
