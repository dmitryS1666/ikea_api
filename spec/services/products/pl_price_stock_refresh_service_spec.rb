# frozen_string_literal: true

require "rails_helper"

RSpec.describe Products::PlPriceStockRefreshService do
  describe ".refresh!" do
    let(:category) { create(:category) }

    before do
      allow(Products::PlLocalAvailability).to receive(:for_product).and_return(quantity: 999)
    end

    context "when PL URL cannot be built" do
      it "sets quantity to 0" do
        product = create(:product, category: category, sku: "abc", url: "", item_no: nil, quantity: 999)

        result = described_class.refresh!(product)

        expect(product.reload.quantity).to eq(0)
        expect(result[:reason]).to eq(:no_pl_url)
        expect(result[:updated]).to be true
      end
    end

    context "when the PL page resolves to the catalog instead of the product" do
      it "sets quantity to 0 and does not take the catalog price or stock" do
        product = create(
          :product,
          category: category,
          sku: "40590157",
          url: "https://www.ikea.com/pl/pl/p/-40590157/",
          quantity: 999,
          price: 39
        )
        allow(PlDetailsFetcher).to receive(:shelf_snapshot).and_return(
          price: 199,
          availability: { status: "available", quantity: 999 },
          canonical_url: "https://www.ikea.com/pl/pl/cat/produkty-products/",
          is_parcel: true
        )

        result = described_class.refresh!(product)

        product.reload
        expect(product.quantity).to eq(0)
        expect(product.price.to_d).to eq(39.to_d)
        expect(product.url).to eq("https://www.ikea.com/pl/pl/p/-40590157/")
        expect(product.is_parcel).not_to be true
        expect(result[:reason]).to eq(:not_a_product_page)
        expect(result[:updated]).to be true
      end
    end

    context "when IKEA returns HTTP 404 for the PL product page" do
      it "treats as not found and sets quantity to 0" do
        product = create(:product, category: category, sku: "99999999", url: "https://www.ikea.com/pl/pl/p/-/99999999/", quantity: 999)

        allow(PlDetailsFetcher).to receive(:shelf_snapshot).and_raise(StandardError, "HTTP error: 404 Not Found")

        result = described_class.refresh!(product)

        expect(product.reload.quantity).to eq(0)
        expect(result[:reason]).to eq(:empty_snapshot)
        expect(result[:updated]).to be true
      end
    end
  end

  describe ".refresh! parcel flag" do
    let(:category) { create(:category) }

    it "stores isParcel from the PL page and recalculates delivery" do
      product = create(
        :product,
        category: category,
        sku: "30535109",
        item_no: "30535109",
        url: "https://www.ikea.com/pl/pl/p/-30535109/",
        quantity: 1,
        price: 10,
        is_parcel: nil,
        delivery_cost: 69
      )
      allow(PlDetailsFetcher).to receive(:shelf_snapshot).and_return(
        price: 499,
        availability: { "status" => "IN_STOCK" },
        canonical_url: "https://www.ikea.com/pl/pl/p/-30535109/",
        is_parcel: true
      )
      allow(IkeaDeliveryService).to receive(:quote).and_return(
        delivery_type: "gls_point",
        delivery_name: "GLS",
        delivery_reason: "parcel",
        cost_pln: BigDecimal("0")
      )
      allow(Products::PlLocalAvailability).to receive(:for_product).and_return(quantity: 999)

      described_class.refresh!(product)

      product.reload
      expect(product.is_parcel).to be true
      expect(product.delivery_cost).to eq(0)
      expect(product.delivery_type).to eq("gls_point")
    end
  end

  describe ".refresh! without card changes" do
    let(:category) { create(:category) }

    it "keeps the previous timestamps when price and stock stay the same" do
      product = create(
        :product,
        category: category,
        sku: "30535109",
        item_no: "30535109",
        url: "https://www.ikea.com/pl/pl/p/-30535109/",
        quantity: 999,
        price: 10,
        is_parcel: true,
        delivery_cost: 20,
        delivery_type: "gls_point",
        delivery_name: "GLS",
        delivery_reason: "parcel"
      )
      stamped = Time.zone.parse("2026-09-23 10:00")
      product.update_columns(updated_at: stamped, content_updated_at: stamped)
      allow(PlDetailsFetcher).to receive(:shelf_snapshot).and_return(
        price: 10,
        availability: { "status" => "HIGH_IN_STOCK" },
        canonical_url: "https://www.ikea.com/pl/pl/p/-30535109/",
        is_parcel: true
      )
      allow(IkeaDeliveryService).to receive(:quote).and_return(
        delivery_type: "gls_point",
        delivery_name: "GLS",
        delivery_reason: "parcel",
        cost_pln: BigDecimal("20")
      )
      allow(Products::PlLocalAvailability).to receive(:for_product).and_return(quantity: 999)

      result = described_class.refresh!(product)

      product.reload
      expect(result[:updated]).to be false
      expect(product.updated_at).to eq(stamped)
      expect(product.content_updated_at).to eq(stamped)
    end
  end

  describe ".refresh! local Warsaw availability" do
    let(:category) { create(:category) }

    it "sets quantity to 0 when Warsaw delivery and Targówek store are both empty" do
      product = create(
        :product,
        category: category,
        sku: "10569398",
        item_no: "10569398",
        url: "https://www.ikea.com/pl/pl/p/invallning-wozek-do-pudelek-bialy-10569398/",
        quantity: 999,
        price: 99.99
      )
      allow(PlDetailsFetcher).to receive(:shelf_snapshot).and_return(
        price: 99.99,
        availability: { status: "HIGH_IN_STOCK", quantity: 999 },
        canonical_url: product.url,
        is_parcel: false
      )
      allow(IkeaDeliveryService).to receive(:quote).and_return(
        delivery_type: "ikea_transport",
        delivery_name: "IKEA",
        delivery_reason: "standard",
        cost_pln: BigDecimal("69")
      )

      result = described_class.refresh!(product, local_stock: { quantity: 0 })

      expect(product.reload.quantity).to eq(0)
      expect(result[:updated]).to be true
    end

    it "keeps the previous quantity when the local availability API is silent" do
      product = create(
        :product,
        category: category,
        sku: "10569398",
        item_no: "10569398",
        url: "https://www.ikea.com/pl/pl/p/invallning-wozek-do-pudelek-bialy-10569398/",
        quantity: 999,
        price: 10
      )
      allow(PlDetailsFetcher).to receive(:shelf_snapshot).and_return(
        price: 10,
        availability: { status: "HIGH_IN_STOCK" },
        canonical_url: product.url,
        is_parcel: false
      )
      allow(IkeaDeliveryService).to receive(:quote).and_return(
        delivery_type: "ikea_transport",
        delivery_name: "IKEA",
        delivery_reason: "standard",
        cost_pln: BigDecimal("69")
      )

      described_class.refresh!(product, local_stock: nil)

      expect(product.reload.quantity).to eq(999)
    end
  end

  describe ".http_not_found_error?" do
    it "returns true for fetcher-style 404 messages" do
      expect(described_class.http_not_found_error?(StandardError.new("HTTP error: 404 Not Found"))).to be true
    end

    it "returns false for other errors" do
      expect(described_class.http_not_found_error?(StandardError.new("HTTP error: 500"))).to be false
    end
  end
end
