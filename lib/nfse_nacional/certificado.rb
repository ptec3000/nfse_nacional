require "openssl"

module NfseNacional
  class Certificado
    class Invalid < StandardError; end

    attr_reader :certificate, :key, :intermediarios

    def initialize(pfx:, senha:)
      pkcs12 = parse_pkcs12(pfx, senha)
      @certificate = pkcs12.certificate
      @key = pkcs12.key
      raise Invalid, "Certificado A1 deve conter certificado e chave RSA" unless certificate && key.is_a?(OpenSSL::PKey::RSA)
      raise Invalid, "o certificado e a chave do arquivo não combinam" unless certificate.check_private_key(key)
      @intermediarios = cadeia_intermediaria(pkcs12.ca_certs || []).freeze
    end

    def cnpj
      common_name = certificate.subject.to_a.find { |name, _value, _type| name == "CN" }&.at(1)
      # e-CNPJ ICP-Brasil: "NOME:CNPJ". O CNPJ alfanumérico (IN RFB 2.229/2024) tem 12 posições [0-9A-Z] e 2 dígitos.
      common_name&.match(/:([0-9A-Z]{12}\d{2})\z/)&.[](1)
    end

    def valid_until
      certificate.not_after
    end

    def expired?(at = Time.now)
      at >= valid_until
    end

    private

    def cadeia_intermediaria(candidatos)
      cadeia = []
      atual = certificate
      loop do
        emissor = candidatos.find do |candidate|
          candidate.subject == atual.issuer && candidate.to_der != atual.to_der && atual.verify(candidate.public_key)
        end
        break unless emissor && emissor.subject != emissor.issuer && !cadeia.any? { |item| item.to_der == emissor.to_der }

        cadeia << emissor
        atual = emissor
      end
      cadeia
    end

    def parse_pkcs12(pfx, senha)
      retried = false
      begin
        OpenSSL::PKCS12.new(pfx, senha)
      rescue OpenSSL::PKCS12::PKCS12Error => error
        unless error.message.downcase.include?("unsupported")
          raise Invalid, "Não foi possível abrir o certificado A1: arquivo inválido ou senha incorreta"
        end
        raise Invalid, legacy_format_message if retried

        retried = true
        load_legacy_providers
        retry
      end
    end

    def load_legacy_providers
      # A1 antigos usam RC2/3DES; o Ruby do mise pode não incluir legacy.so,
      # embora o módulo esteja instalado pelo sistema. Preserve a configuração explícita.
      unless ENV.key?("OPENSSL_MODULES")
        directory = %w[
          /usr/lib/x86_64-linux-gnu/ossl-modules
          /usr/lib/aarch64-linux-gnu/ossl-modules
          /usr/lib/ossl-modules
          /usr/local/lib/ossl-modules
        ].find { |path| File.file?(File.join(path, "legacy.so")) }
        ENV["OPENSSL_MODULES"] = directory if directory
      end
      OpenSSL::Provider.load("legacy")
      OpenSSL::Provider.load("default")
    rescue OpenSSL::Provider::ProviderError
      raise Invalid, legacy_format_message
    end

    def legacy_format_message
      "Certificado em formato antigo (RC2/3DES) que este servidor não consegue abrir. Reexporte o .pfx com criptografia AES ou fale com o suporte."
    end
  end
end
