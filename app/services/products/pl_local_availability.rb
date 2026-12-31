# frozen_string_literal: true

# Наличие для закупки в Польше: доставка на складской индекс IKEA_ZIP
# и самовывоз/выдача в магазине IKEA_STORE (по умолчанию Białystok, 15-399 / 1322).
# Общая карточка PL без индекса часто пишет HIGH_IN_STOCK, хотя для склада
# доставки уже нет — так витрина оставляла позиции, которых нет в закупке.
class Products::PlLocalAvailability
  CIA_URL = "https://api.ingka.ikea.com/cia/availabilities/ru/pl"
  SEED_PAGE = "https://www.ikea.com/pl/pl/p/tannforsen-szafka-wiszaca-jasnoszary-30535109/"
  IN_STOCK_STATUSES = %w[HIGH_IN_STOCK IN_STOCK ONLINE_ONLY].freeze
  LOW_STOCK_STATUSES = %w[LOW_IN_STOCK LIMITED_STOCK].freeze
  OUT_STATUSES = %w[OUT_OF_STOCK NOT_AVAILABLE UNAVAILABLE].freeze

  class FetchError < StandardError; end

  def self.for_product(product)
    item_no = item_no_for(product)
    return { quantity: 0, reason: :no_item_no } if item_no.blank?

    fetch_many([item_no])[item_no]
  end

  def self.fetch_many(item_nos)
    new.fetch_many(item_nos)
  end

  def self.item_no_for(product)
    raw = product.item_no.presence || product.sku
    digits = raw.to_s.gsub(/\D/, "")
    digits.match?(/\A\d{8}\z/) ? digits : nil
  end

  def fetch_many(item_nos)
    ids = Array(item_nos).map { |n| n.to_s.gsub(/\D/, "") }.select { |n| n.match?(/\A\d{8}\z/) }.uniq
    return {} if ids.empty?

    zip_rows = fetch_rows(ids, zip: zip_code)
    store_rows = fetch_rows(ids, expand: "StoresList")

    ids.each_with_object({}) do |item_no, memo|
      memo[item_no] = quantity_from_rows(zip_rows[item_no], store_rows[item_no])
    end
  end

  private

  def zip_code
    ENV.fetch("IKEA_ZIP", "15-399")
  end

  def store_code
    ENV.fetch("IKEA_STORE", "1322")
  end

  def fetch_rows(item_nos, zip: nil, expand: nil)
    query = { "itemNos" => item_nos.join(",") }
    query["zip"] = zip if zip.present?
    query["expand"] = expand if expand.present?
    url = "#{CIA_URL}?#{URI.encode_www_form(query)}"

    response = nil
    ProxyRotator.with_proxy_retry do |proxy_options|
      response = IkeaApiService.get(
        url,
        headers: {
          "x-client-id" => client_id,
          "Accept" => "application/json;version=2"
        },
        timeout: 30,
        **(proxy_options || {})
      )
    end

    unless response.code.to_i.between?(200, 299)
      raise FetchError, "IKEA availability HTTP #{response.code} for #{item_nos.size} items"
    end

    rows = {}
    Array(response.parsed_response["availabilities"]).each do |row|
      item_no = row.dig("itemKey", "itemNo").to_s
      next if item_no.blank?

      type = row.dig("classUnitKey", "classUnitType").to_s
      code = row.dig("classUnitKey", "classUnitCode").to_s
      if zip.present?
        rows[item_no] = row if type == "RU"
      elsif type == "STO" && code == store_code
        rows[item_no] = row
      end
    end
    rows
  end

  def quantity_from_rows(zip_row, store_row)
    hd_status = zip_row&.dig("buyingOption", "homeDelivery", "availability", "probability", "thisDay", "messageType").to_s.upcase
    hd_available = zip_row && zip_row["availableForHomeDelivery"] == true && !OUT_STATUSES.include?(hd_status)

    store_qty = store_row&.dig("buyingOption", "cashCarry", "availability", "quantity")
    store_status = store_row&.dig("buyingOption", "cashCarry", "availability", "probability", "thisDay", "messageType").to_s.upcase
    store_cash = store_row && store_row["availableForCashCarry"] == true
    store_click = store_row && store_row["availableForClickCollect"] == true
    store_available = store_cash || store_click || store_qty.to_i.positive? || IN_STOCK_STATUSES.include?(store_status) || LOW_STOCK_STATUSES.include?(store_status)

    if IN_STOCK_STATUSES.include?(hd_status) || (store_available && IN_STOCK_STATUSES.include?(store_status))
      return { quantity: 999, home_delivery: hd_status.presence, store: store_status.presence, store_qty: store_qty }
    end

    if hd_available || store_available
      qty = LOW_STOCK_STATUSES.include?(hd_status) || LOW_STOCK_STATUSES.include?(store_status) ? 5 : 999
      qty = 5 if store_qty.to_i.positive? && store_qty.to_i <= 5 && !hd_available
      return { quantity: qty, home_delivery: hd_status.presence, store: store_status.presence, store_qty: store_qty }
    end

    { quantity: 0, home_delivery: hd_status.presence, store: store_status.presence, store_qty: store_qty }
  end

  def client_id
    ENV["IKEA_CLIENT_ID"].presence || self.class.cached_client_id
  end

  def self.cached_client_id
    @client_id_mutex ||= Mutex.new
    @client_id_mutex.synchronize do
      return @client_id if @client_id.present?

      html = PlDetailsFetcher.new.send(:fetch_with_proxy, SEED_PAGE).to_s
      key = html[/ciaApiClientKey":"([^"]+)"/, 1]
      raise FetchError, "IKEA client id is missing" if key.blank?

      @client_id = key
    end
  end
end
