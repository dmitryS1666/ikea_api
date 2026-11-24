require "rails_helper"

RSpec.describe ReconcileAmoOrderStatusesJob, type: :job do
  it "keeps the webhook enabled and reconciles order statuses" do
    allow(Amo::WebhookSubscription).to receive(:ensure_enabled!).and_return(:already_enabled)
    allow(Amo::OrderStatusReconcileService).to receive(:call).and_return(updated: 0)

    described_class.perform_now

    expect(Amo::WebhookSubscription).to have_received(:ensure_enabled!)
    expect(Amo::OrderStatusReconcileService).to have_received(:call)
  end

  it "still reconciles statuses when enabling the webhook fails" do
    allow(Amo::WebhookSubscription).to receive(:ensure_enabled!).and_raise(CrmIntegrationService::Error, "down")
    allow(Amo::OrderStatusReconcileService).to receive(:call).and_return(updated: 1)

    expect { described_class.perform_now }.not_to raise_error
    expect(Amo::OrderStatusReconcileService).to have_received(:call)
  end
end
