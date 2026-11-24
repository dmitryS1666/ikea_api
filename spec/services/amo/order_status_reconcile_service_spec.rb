require "rails_helper"

RSpec.describe Amo::OrderStatusReconcileService do
  let(:headers) { { "Authorization" => "Bearer test" } }

  before do
    allow(OrderNotificationService).to receive(:call)
    allow(CrmIntegrationService).to receive(:base_url).and_return("https://example.amocrm.ru")
    allow(CrmIntegrationService).to receive(:headers).and_return(headers)
  end

  def stub_leads(leads)
    response = instance_double(
      HTTParty::Response,
      code: 200,
      success?: true,
      parsed_response: { "_embedded" => { "leads" => leads } }
    )
    allow(CrmIntegrationService).to receive(:get).and_return(response)
    response
  end

  it "moves an open order forward to the AMO status" do
    order = create(:order, status: :paid, crm_external_id: "31773361", checkout_draft: false)
    stub_leads([{ "id" => 31_773_361, "status_id" => Order.statuses[:preparing_for_shipment] }])

    stats = described_class.call(pause: 0)

    expect(stats[:updated]).to eq(1)
    expect(order.reload.status).to eq("preparing_for_shipment")
    expect(order.order_status_events.last.source).to eq("amo_poll")
  end

  it "does not roll a local status backwards" do
    order = create(:order, status: :paid, crm_external_id: "100", checkout_draft: false)
    stub_leads([{ "id" => 100, "status_id" => Order.statuses[:processing] }])

    stats = described_class.call(pause: 0)

    expect(stats[:skipped_regression]).to eq(1)
    expect(order.reload.status).to eq("paid")
  end

  it "applies cancellation from any open status" do
    order = create(:order, status: :paid, crm_external_id: "101", checkout_draft: false)
    stub_leads([{ "id" => 101, "status_id" => Order.statuses[:cancelled] }])

    described_class.call(pause: 0)

    expect(order.reload.status).to eq("cancelled")
  end

  it "leaves the order unchanged when AMO status is unknown or the lead is missing" do
    unmapped = create(:order, status: :paid, crm_external_id: "102", checkout_draft: false)
    missing = create(:order, status: :paid, crm_external_id: "103", checkout_draft: false)
    stub_leads([{ "id" => 102, "status_id" => 1 }])

    stats = described_class.call(pause: 0)

    expect(stats[:unmapped]).to eq(1)
    expect(stats[:missing]).to eq(1)
    expect(unmapped.reload.status).to eq("paid")
    expect(missing.reload.status).to eq("paid")
  end

  it "does not ask AMO about completed orders" do
    create(:order, status: :completed, crm_external_id: "104", checkout_draft: false)
    open_order = create(:order, status: :paid, crm_external_id: "105", checkout_draft: false)
    stub_leads([{ "id" => 105, "status_id" => Order.statuses[:paid] }])

    described_class.call(pause: 0)

    expect(CrmIntegrationService).to have_received(:get).with(
      "https://example.amocrm.ru/api/v4/leads",
      headers: headers,
      query: { limit: 1, "filter[id][0]": open_order.crm_external_id.to_i }
    )
  end

  it "raises when AMO does not return the leads" do
    create(:order, status: :paid, crm_external_id: "106", checkout_draft: false)
    response = instance_double(HTTParty::Response, code: 401, success?: false, parsed_response: {})
    allow(CrmIntegrationService).to receive(:get).and_return(response)

    expect { described_class.call(pause: 0) }.to raise_error(CrmIntegrationService::Error, /HTTP 401/)
  end
end
