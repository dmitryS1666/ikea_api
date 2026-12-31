# frozen_string_literal: true

# Только польский сайт: цена в злотых (PLN) со страницы PL и наличие для закупки
# в Белостоке (доставка на IKEA_ZIP и магазин IKEA_STORE). Общая карточка без индекса
# не используем как остаток: она часто пишет «в наличии», когда для склада доставки нет.
# (JSON-LD: при нескольких PLN-offer цена только при однозначном оффере или совпадении sku/mpn/url с артикулом страницы; иначе — цена из hydration).
# обновление канонической ссылки на товар. В БД пишутся price, quantity, url, is_parcel.
# Если значения те же, строка не перезаписывается и дата карточки для sitemap не сдвигается.
# is_parcel берётся со страницы (homeDelivery.isParcel). После записи флага пересчитывается delivery_cost.
# Поле products.price — всегда в PLN для записей, обновлённых этим сервисом.
# Если страница PL недоступна (нет URL, 404, пустой HTML/снимок) — quantity принудительно 0.
# Редирект на каталог (/cat/ или адрес без артикула) — тоже отсутствие товара: со страницы каталога не берём цену и наличие.
# Если API наличия для индекса/магазина не ответил, прежний остаток не трогаем.
class Products::PlPriceStockRefreshService
  def self.refresh!(product, local_stock: :fetch)
    new(product, local_stock: local_stock).refresh!
  end

  def initialize(product, local_stock: :fetch)
    @product = product
    @local_stock = local_stock
  end

  def refresh!
    pl_url = pl_page_url_for(product)
    if pl_url.blank?
      return apply_not_found_on_pl!(reason: :no_pl_url)
    end

    snap = shelf_snapshot_rescue_not_found(pl_url)
    if snap.blank? || (snap[:canonical_url].blank? && snap[:price].blank? && snap[:availability].blank?)
      return apply_quantity!(normalized_quantity(nil), reason: :empty_snapshot)
    end

    canonical = self.class.ensure_pl_pl_url(snap[:canonical_url].presence || pl_url)
    unless self.class.product_page_url?(canonical, product)
      Rails.logger.info "PlPriceStockRefreshService: resolved page is not the product sku=#{product.sku} url=#{canonical}"
      return apply_not_found_on_pl!(reason: :not_a_product_page)
    end

    quantity = quantity_from_local_stock
    quantity = product.quantity.to_i if quantity.nil?

    price = self.class.normalize_price(snap[:price])

    attrs = {
      quantity: quantity,
      url: canonical
    }
    attrs[:price] = price if price.present?
    parcel_flag = snap[:is_parcel]
    attrs[:is_parcel] = parcel_flag unless parcel_flag.nil?

    price_changed = price.present? && !same_number?(product.price, price)
    parcel_changed = !parcel_flag.nil? && product.is_parcel != parcel_flag
    changed = product.quantity != quantity ||
      product.url.to_s != canonical ||
      price_changed ||
      parcel_changed

    product.update_columns(attrs.merge(updated_at: Time.current)) if changed
    product.recalculate_ikea_delivery! unless parcel_flag.nil?
    { updated: changed, price_updated: price_changed, parcel_updated: parcel_changed }
  end

  # Число в злотых (PLN), разделитель дробной части на странице PL — запятая или точка.
  def self.normalize_price(val)
    return nil if val.blank?

    p = val.is_a?(String) ? val.to_s.gsub(/[^\d,.]/, "").tr(",", ".").to_f : val.to_f
    p.positive? ? p.round(2) : nil
  end

  # HIGH_IN_STOCK / IN_STOCK / явное «в наличии» и любое положительное число со страницы → 999.
  # Нет NULL: при полном отсутствии данных — 0.
  def self.normalized_quantity(availability)
    av = availability.is_a?(Hash) ? availability.stringify_keys : {}
    status = (av["status"] || av[:status]).to_s.upcase

    return 999 if %w[HIGH_IN_STOCK IN_STOCK ONLINE_ONLY].include?(status)
    return 5 if %w[LOW_IN_STOCK LIMITED_STOCK].include?(status)
    return 0 if %w[OUT_OF_STOCK NOT_AVAILABLE UNAVAILABLE].include?(status)

    q = av["quantity"] || av[:quantity]
    if q.nil?
      st = (av["status"] || av[:status]).to_s.downcase
      return 999 if st == "available"
      return 0 if st == "unavailable"

      return 0
    end

    qi = q.to_i
    qi.positive? ? 999 : qi
  end

  # Карточка товара содержит артикул. Каталог и прочие страницы — нет.
  def self.product_page_url?(url, product)
    article = product.item_no.to_s.presence || product.sku.to_s.gsub(/\D/, "")
    return false if article.blank?

    path = url.to_s
    return false if path.match?(%r{/cat/}i)

    path.include?(article)
  end

  def self.ensure_pl_pl_url(url)
    u = url.to_s.strip
    u = "https://www.ikea.com#{u}" unless u.start_with?("http")
    return u unless u.match?(/ikea\.com/i)

    u.sub(%r{https?://www\.ikea\.com/[^/]+/[^/]+}i, "https://www.ikea.com/pl/pl")
  end

  # Страница товара отсутствует (404) — как пустой ответ: остаток 0, без изменения url/price здесь.
  def self.http_not_found_error?(error)
    error.message.to_s.match?(/\b404\b/)
  end

  private

  attr_reader :product

  def quantity_from_local_stock
    stock = @local_stock
    if stock == :fetch
      begin
        stock = Products::PlLocalAvailability.for_product(product)
      rescue StandardError => e
        Rails.logger.warn "PlPriceStockRefreshService: local availability failed sku=#{product.sku}: #{e.message}"
        return nil
      end
    end
    return nil if stock.nil?

    stock.is_a?(Hash) ? stock[:quantity].to_i : stock.to_i
  end

  def shelf_snapshot_rescue_not_found(pl_url)
    PlDetailsFetcher.shelf_snapshot(pl_url)
  rescue StandardError => e
    raise e unless self.class.http_not_found_error?(e)

    Rails.logger.info "PlPriceStockRefreshService: PL page not found for sku=#{product.sku} url=#{pl_url}: #{e.message}"
    {}
  end

  def apply_not_found_on_pl!(reason:)
    apply_quantity!(normalized_quantity(nil), reason: reason)
  end

  def apply_quantity!(qty, reason:)
    changed = product.quantity != qty
    product.update_columns(quantity: qty, updated_at: Time.current) if changed
    { updated: changed, reason: reason }
  end

  def same_number?(current, incoming)
    return false if current.nil? || incoming.nil?

    current.to_d == incoming.to_d
  rescue ArgumentError, TypeError
    false
  end

  def normalized_quantity(availability)
    self.class.normalized_quantity(availability)
  end

  def pl_page_url_for(product)
    raw = product.url.to_s.strip
    if raw.present?
      full =
        if raw.start_with?("http")
          raw
        else
          path = raw.start_with?("/") ? raw : "/#{raw}"
          "https://www.ikea.com#{path}"
        end
      return self.class.ensure_pl_pl_url(full) if full.match?(/ikea\.com/i)
    end

    article = product.item_no.to_s.presence || product.sku.to_s.gsub(/\D/, "")
    return nil if article.blank?

    "https://www.ikea.com/pl/pl/p/-#{article}/"
  end
end
