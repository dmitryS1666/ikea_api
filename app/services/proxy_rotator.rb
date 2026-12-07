# Сервис для ротации прокси-серверов
class ProxyRotator
  MAX_RETRIES = 5
  
  @current_index = 0
  @mutex = Mutex.new

  class << self
    # Получить список прокси (читается динамически из ENV)
    def proxy_list
      ENV.fetch('PROXY_LIST', '').split(',').map(&:strip).reject(&:empty?)
    end

    # Получить следующий прокси (round-robin)
    def get_proxy
      list = proxy_list
      return nil if list.empty?
      
      @mutex.synchronize do
        proxy = list[@current_index]
        @current_index = (@current_index + 1) % list.length
        proxy
      end
    end

    # Выполнить запрос с ретраями через разные прокси
    def with_proxy_retry(&block)
      list = proxy_list
      
      # Если прокси нет, пробуем без прокси
      if list.empty?
        Rails.logger.warn "ProxyRotator: PROXY_LIST is empty, trying without proxy"
        begin
          return yield(nil)
        rescue => e
          Rails.logger.error "ProxyRotator: Request without proxy failed: #{e.message}"
          raise StandardError.new("Request failed and no proxies configured: #{e.message}")
        end
      end
      
      failures = []
      start_index = @mutex.synchronize { @current_index }

      list.length.times do |attempt|
        proxy_index = (start_index + attempt) % list.length
        proxy = list[proxy_index]
        endpoint = proxy_endpoint(proxy)
        Rails.logger.info "ProxyRotator: Attempt #{attempt + 1}/#{list.length} with proxy: #{endpoint}"

        begin
          result = yield(parse_proxy(proxy))
          @mutex.synchronize do
            @current_index = (proxy_index + 1) % list.length
          end
          return result
        rescue StandardError => e
          error_msg = e.message.to_s
          failures << "#{endpoint}: #{error_msg[0, 180]}"
          Rails.logger.warn "ProxyRotator: Proxy #{endpoint} failed: #{error_msg[0, 200]}"
          sleep(0.5) if attempt < list.length - 1
        end
      end

      @mutex.synchronize do
        @current_index = (start_index + 1) % list.length
      end
      message = "Ни один прокси не отвечает (#{list.length}): #{failures.join('; ')}"
      Rails.logger.error "ProxyRotator: #{message}"
      raise StandardError, message
    end

    private

    def proxy_endpoint(proxy_url)
      uri = URI.parse(proxy_url.to_s)
      return "прокси" if uri.host.to_s.empty?

      uri.port ? "#{uri.host}:#{uri.port}" : uri.host
    rescue URI::InvalidURIError
      "прокси"
    end

    def parse_proxy(proxy_url)
      return nil unless proxy_url
      
      uri = URI.parse(proxy_url)
      {
        http_proxyaddr: uri.host,
        http_proxyport: uri.port,
        http_proxyuser: uri.user,
        http_proxypass: uri.password
      }
    end
  end
end


