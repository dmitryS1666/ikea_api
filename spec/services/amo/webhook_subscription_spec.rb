require "rails_helper"

RSpec.describe Amo::WebhookSubscription do
  let(:destination) { described_class::DEFAULT_DESTINATION }

  before do
    allow(CrmIntegrationService).to receive(:base_url).and_return("https://example.amocrm.ru")
    allow(CrmIntegrationService).to receive(:headers).and_return({ "Authorization" => "Bearer test" })
    ENV.delete("AMO_CRM_WEBHOOK_URL")
  end

  def http_response(code:, body: {})
    instance_double(
      HTTParty::Response,
      code: code,
      success?: code.to_i.between?(200, 299),
      parsed_response: body,
      body: body.to_json
    )
  end

  it "does nothing when the status webhook is already enabled" do
    allow(CrmIntegrationService).to receive(:get).and_return(
      http_response(
        code: 200,
        body: {
          "_embedded" => {
            "webhooks" => [
              { "destination" => destination, "disabled" => false, "settings" => ["status_lead"] }
            ]
          }
        }
      )
    )

    expect(CrmIntegrationService).not_to receive(:delete)
    expect(CrmIntegrationService).not_to receive(:post)

    expect(described_class.ensure_enabled!).to eq(:already_enabled)
  end

  it "recreates a disabled status webhook" do
    allow(CrmIntegrationService).to receive(:get).and_return(
      http_response(
        code: 200,
        body: {
          "_embedded" => {
            "webhooks" => [
              { "destination" => destination, "disabled" => true, "settings" => ["status_lead"] }
            ]
          }
        }
      )
    )
    allow(CrmIntegrationService).to receive(:delete).and_return(http_response(code: 204, body: {}))
    allow(CrmIntegrationService).to receive(:post).and_return(http_response(code: 201, body: {}))

    expect(described_class.ensure_enabled!).to eq(:enabled)
    expect(CrmIntegrationService).to have_received(:delete).with(
      "https://example.amocrm.ru/api/v4/webhooks",
      hash_including(body: { destination: destination }.to_json)
    )
    expect(CrmIntegrationService).to have_received(:post).with(
      "https://example.amocrm.ru/api/v4/webhooks",
      hash_including(body: { destination: destination, settings: ["status_lead"] }.to_json)
    )
  end
end
