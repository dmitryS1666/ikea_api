# frozen_string_literal: true

require "rails_helper"

RSpec.describe IkeaApiService do
  describe ".categories_urls" do
    it "uses the current IKEA navigation URL first" do
      expect(described_class.categories_urls.first).to eq(
        "https://www.ikea.com/pl/pl/navigation/catalog-products-slim.json"
      )
      expect(described_class::CATEGORIES_URL).not_to include("/meta-data/navigation/")
    end
  end

  describe ".fetch_categories" do
    let(:category_tree) { [{ "id" => "st001", "name" => "Meble", "subs" => [] }] }

    before do
      allow(ProxyRotator).to receive(:with_proxy_retry).and_yield(nil)
    end

    it "loads the category tree from the current URL" do
      response = double(
        "HTTParty::Response",
        code: 200,
        success?: true,
        body: category_tree.to_json,
        message: "OK"
      )
      allow(described_class).to receive(:get).and_return(response)

      expect(described_class.fetch_categories).to eq(category_tree)
      expect(described_class).to have_received(:get).with(
        "https://www.ikea.com/pl/pl/navigation/catalog-products-slim.json",
        hash_including(:headers, :timeout)
      )
    end

    it "falls back to the legacy URL after HTTP 404" do
      missing = double(
        "HTTParty::Response",
        code: 404,
        success?: false,
        body: "Not Found",
        message: "Not Found"
      )
      found = double(
        "HTTParty::Response",
        code: 200,
        success?: true,
        body: category_tree.to_json,
        message: "OK"
      )
      allow(described_class).to receive(:get).and_return(missing, found)

      expect(described_class.fetch_categories).to eq(category_tree)
      expect(described_class).to have_received(:get).with(
        "https://www.ikea.com/pl/pl/meta-data/navigation/catalog-products-slim.json",
        hash_including(:headers, :timeout)
      )
    end

    it "raises a clear error when every category URL returns 404" do
      missing = double(
        "HTTParty::Response",
        code: 404,
        success?: false,
        body: "Not Found",
        message: "Not Found"
      )
      allow(described_class).to receive(:get).and_return(missing)

      expect { described_class.fetch_categories }.to raise_error(
        StandardError,
        /Дерево категорий IKEA не найдено \(HTTP 404\).*navigation\/catalog-products-slim\.json/
      )
    end
  end
end
