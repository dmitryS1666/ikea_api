# frozen_string_literal: true

require "rails_helper"

RSpec.describe PlDetailsFetcher, "#shelf_snapshot_pln_price_from_json_ld" do
  subject(:fetcher) { described_class.new }

  let(:base_product) do
    {
      "@context" => "https://schema.org",
      "@type" => "Product",
      "name" => "Sample",
      "mpn" => "19485139"
    }
  end

  it "читает OUT_OF_STOCK из availabilityResponse и не считает страницу доступной" do
    html = %("availabilityResponse":{"valid":true,"availability":{"isOnlineSellable":false,"homeDelivery":{"isAvailable":false,"stockStatus":"OUT_OF_STOCK","isOutOfStock":true},"isSoldOutOnline":true}})
    expect(described_class.availability_from_response_html(html)).to include(quantity: 0, status: "OUT_OF_STOCK")
  end

  it "читает HIGH_IN_STOCK из availabilityResponse" do
    html = %("availabilityResponse":{"valid":true,"availability":{"isOnlineSellable":true,"homeDelivery":{"isAvailable":true,"stockStatus":"HIGH_IN_STOCK","isOutOfStock":false}}})
    expect(described_class.availability_from_response_html(html)).to include(quantity: 999, status: "HIGH_IN_STOCK")
  end

  it "читает единственный isParcel со страницы" do
    html = %("description":"Szafka","isCustomMade":false},"availabilityResponse":{"availability":{"homeDelivery":{"isParcel":true}}})
    expect(described_class.home_delivery_parcel_flag(html)).to be true
  end

  it "читает false, если страница явно говорит, что это не посылка" do
    html = %("availabilityResponse":{"availability":{"homeDelivery":{"isParcel":false}}})
    expect(described_class.home_delivery_parcel_flag(html)).to be false
  end

  it "берёт цену при единственном PLN-offer" do
    schema = base_product.merge(
      "offers" => {
        "@type" => "Offer",
        "priceCurrency" => "PLN",
        "price" => 3798
      }
    )
    expect(fetcher.shelf_snapshot_pln_price_from_json_ld(schema, page_item_token: nil)).to eq(3798)
  end

  it "при нескольких PLN-offer без токена страницы не выбирает цену" do
    schema = base_product.merge(
      "offers" => {
        "@type" => "AggregateOffer",
        "priceCurrency" => "PLN",
        "offers" => [
          { "@type" => "Offer", "priceCurrency" => "PLN", "price" => 100, "sku" => "00528940" },
          { "@type" => "Offer", "priceCurrency" => "PLN", "price" => 3798, "sku" => "19485139" }
        ]
      }
    )
    expect(fetcher.shelf_snapshot_pln_price_from_json_ld(schema, page_item_token: nil)).to be_nil
  end

  it "при нескольких PLN-offer выбирает цену по артикулу страницы (sku)" do
    schema = base_product.merge(
      "offers" => {
        "@type" => "AggregateOffer",
        "offers" => [
          { "@type" => "Offer", "priceCurrency" => "PLN", "price" => 100, "sku" => "00528940" },
          { "@type" => "Offer", "priceCurrency" => "PLN", "price" => 3798, "sku" => "19485139" }
        ]
      }
    )
    expect(fetcher.shelf_snapshot_pln_price_from_json_ld(schema, page_item_token: "19485139")).to eq(3798)
  end

  it "сопоставляет артикул страницы s… с sku без префикса s" do
    schema = base_product.merge(
      "offers" => {
        "@type" => "AggregateOffer",
        "offers" => [
          { "@type" => "Offer", "priceCurrency" => "PLN", "price" => 100, "sku" => "00528940" },
          { "@type" => "Offer", "priceCurrency" => "PLN", "price" => 3798, "sku" => "19485139" }
        ]
      }
    )
    expect(fetcher.shelf_snapshot_pln_price_from_json_ld(schema, page_item_token: "s19485139")).to eq(3798)
  end

  it "при нескольких совпадениях по токену не угадывает" do
    schema = base_product.merge(
      "offers" => {
        "@type" => "AggregateOffer",
        "offers" => [
          { "@type" => "Offer", "priceCurrency" => "PLN", "price" => 100, "sku" => "19485139" },
          { "@type" => "Offer", "priceCurrency" => "PLN", "price" => 200, "sku" => "19485139" }
        ]
      }
    )
    expect(fetcher.shelf_snapshot_pln_price_from_json_ld(schema, page_item_token: "19485139")).to be_nil
  end
end

RSpec.describe PlDetailsFetcher, "#shelf_snapshot_page_item_token" do
  subject(:fetcher) { described_class.new }

  it "достаёт артикул из хвоста URL" do
    expect(fetcher.shelf_snapshot_page_item_token("https://www.ikea.com/pl/pl/p/x-s19485139/")).to eq("s19485139")
    expect(fetcher.shelf_snapshot_page_item_token("https://www.ikea.com/pl/pl/p/foo-19485139")).to eq("19485139")
  end
end
