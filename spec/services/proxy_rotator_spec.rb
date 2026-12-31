require 'rails_helper'

RSpec.describe ProxyRotator do
  describe '.get_proxy' do
    context 'when proxies are configured' do
      before do
        described_class.instance_variable_set(:@current_index, 0)
        allow(described_class).to receive(:proxy_list).and_return(
          ['http://user:pass@proxy1:8080', 'http://user:pass@proxy2:8080']
        )
      end

      it 'returns proxy from list' do
        proxy = ProxyRotator.get_proxy
        expect(proxy).to be_present
        expect(proxy).to match(/proxy/)
      end

      it 'rotates proxies round-robin' do
        proxy1 = ProxyRotator.get_proxy
        proxy2 = ProxyRotator.get_proxy
        proxy3 = ProxyRotator.get_proxy
        
        expect(proxy1).to eq(proxy3) # Round-robin returns to first
        expect(proxy2).not_to eq(proxy1)
      end
    end

    context 'when no proxies configured' do
      before do
        allow(described_class).to receive(:proxy_list).and_return([])
      end

      it 'returns nil' do
        expect(ProxyRotator.get_proxy).to be_nil
      end
    end
  end

  describe '.with_proxy_retry' do
    before do
      described_class.instance_variable_set(:@current_index, 0)
      allow(described_class).to receive(:sleep)
    end

    context 'when proxies are configured' do
      before do
        allow(described_class).to receive(:proxy_list).and_return(['http://user:pass@proxy1:8080'])
      end

      it 'yields proxy options' do
        ProxyRotator.with_proxy_retry do |proxy_options|
          expect(proxy_options).to be_a(Hash)
          expect(proxy_options[:http_proxyaddr]).to be_present
          expect(proxy_options[:http_proxyport]).to be_present
        end
      end

      it 'retries with next proxy on 403 error' do
        allow(described_class).to receive(:proxy_list).and_return(
          ['http://user:pass@proxy1:8080', 'http://user:pass@proxy2:8080']
        )

        hosts = []
        ProxyRotator.with_proxy_retry do |proxy_options|
          hosts << proxy_options[:http_proxyaddr]
          raise StandardError.new('403') if hosts.size == 1
          'success'
        end

        expect(hosts).to eq(%w[proxy1 proxy2])
      end

      it 'tries every proxy when the connection is refused' do
        allow(described_class).to receive(:proxy_list).and_return(
          ['http://user:secret@10.0.0.1:64520', 'http://user:secret@10.0.0.2:63556']
        )

        hosts = []
        ProxyRotator.with_proxy_retry do |proxy_options|
          hosts << proxy_options[:http_proxyaddr]
          raise Errno::ECONNREFUSED, 'Connection refused - connect(2)' if hosts.size == 1
          'success'
        end

        expect(hosts).to eq(%w[10.0.0.1 10.0.0.2])
      end

      it 'reports every dead proxy without credentials' do
        allow(described_class).to receive(:proxy_list).and_return(
          ['http://user:secret@10.0.0.1:64520', 'http://user:secret@10.0.0.2:63556']
        )

        expect {
          ProxyRotator.with_proxy_retry do |_proxy_options|
            raise Errno::ECONNREFUSED, 'Connection refused - connect(2)'
          end
        }.to raise_error(StandardError, /Ни один прокси не отвечает \(2\).*10\.0\.0\.1:64520.*10\.0\.0\.2:63556/) { |error|
          expect(error.message).not_to include('secret')
        }
      end

      it 'does not call HTTP 404 a dead proxy' do
        allow(described_class).to receive(:proxy_list).and_return(
          ['http://user:secret@10.0.0.1:64520', 'http://user:secret@10.0.0.2:63556']
        )

        expect {
          ProxyRotator.with_proxy_retry do |_proxy_options|
            raise StandardError, 'HTTP 404 - Not Found: https://www.ikea.com/pl/pl/navigation/catalog-products-slim.json'
          end
        }.to raise_error(StandardError, /Сайт ответил HTTP 404 через все 2 прокси.*Прокси доступны/) { |error|
          expect(error.message).not_to include('Ни один прокси не отвечает')
          expect(error.message).to include('10.0.0.1:64520')
          expect(error.message).to include('10.0.0.2:63556')
          expect(error.message).not_to include('secret')
        }
      end

      it 'reports mixed proxy and site errors separately' do
        allow(described_class).to receive(:proxy_list).and_return(
          ['http://user:secret@10.0.0.1:64520', 'http://user:secret@10.0.0.2:63556']
        )

        attempts = 0
        expect {
          ProxyRotator.with_proxy_retry do |_proxy_options|
            attempts += 1
            raise Errno::ECONNREFUSED, 'Connection refused - connect(2)' if attempts == 1

            raise StandardError, 'HTTP 404 - Not Found'
          end
        }.to raise_error(StandardError, /Запрос не удался через 2 прокси.*Connection refused.*HTTP 404/)
      end
    end

    context 'when no proxies configured' do
      before do
        allow(described_class).to receive(:proxy_list).and_return([])
      end

      it 'works without proxies' do
        result = ProxyRotator.with_proxy_retry do |proxy_options|
          expect(proxy_options).to be_nil
          'success'
        end
        
        expect(result).to eq('success')
      end
    end
  end
end

