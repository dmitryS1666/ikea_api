# frozen_string_literal: true

require "rails_helper"

RSpec.describe Products::PlLocalAvailability do
  def zip_row(item_no, hd_available:, status:)
    {
      "availableForHomeDelivery" => hd_available,
      "classUnitKey" => { "classUnitType" => "RU", "classUnitCode" => "PL" },
      "itemKey" => { "itemNo" => item_no },
      "buyingOption" => {
        "homeDelivery" => {
          "availability" => {
            "probability" => { "thisDay" => { "messageType" => status } }
          }
        }
      }
    }
  end

  def store_row(item_no, cash:, click:, qty:, status:)
    {
      "availableForCashCarry" => cash,
      "availableForClickCollect" => click,
      "classUnitKey" => { "classUnitType" => "STO", "classUnitCode" => "307" },
      "itemKey" => { "itemNo" => item_no },
      "buyingOption" => {
        "cashCarry" => {
          "availability" => {
            "quantity" => qty,
            "probability" => { "thisDay" => { "messageType" => status } }
          }
        }
      }
    }
  end

  before do
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("IKEA_ZIP", "01-106").and_return("01-106")
    allow(ENV).to receive(:fetch).with("IKEA_STORE", "307").and_return("307")
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("IKEA_CLIENT_ID").and_return("test-client")
    allow(ProxyRotator).to receive(:with_proxy_retry).and_yield({})
  end

  it "marks the item out of stock when Warsaw delivery and store 307 are empty" do
    zip_response = instance_double(
      HTTParty::Response,
      code: 200,
      parsed_response: { "availabilities" => [zip_row("10569398", hd_available: false, status: "OUT_OF_STOCK")] }
    )
    store_response = instance_double(
      HTTParty::Response,
      code: 200,
      parsed_response: { "availabilities" => [store_row("10569398", cash: false, click: false, qty: 0, status: "OUT_OF_STOCK")] }
    )
    allow(IkeaApiService).to receive(:get).and_return(zip_response, store_response)

    result = described_class.fetch_many(["10569398"])

    expect(result["10569398"][:quantity]).to eq(0)
  end

  it "keeps a store-only item in stock when Targówek still has pieces" do
    zip_response = instance_double(
      HTTParty::Response,
      code: 200,
      parsed_response: { "availabilities" => [zip_row("70234562", hd_available: false, status: nil)] }
    )
    store_response = instance_double(
      HTTParty::Response,
      code: 200,
      parsed_response: { "availabilities" => [store_row("70234562", cash: true, click: true, qty: 116, status: "HIGH_IN_STOCK")] }
    )
    allow(IkeaApiService).to receive(:get).and_return(zip_response, store_response)

    result = described_class.fetch_many(["70234562"])

    expect(result["70234562"][:quantity]).to eq(999)
  end
end
