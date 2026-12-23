require_relative "nfse_nacional/version"

module NfseNacional
  # Em 23/12/2026, parte dos servidores da Sefin estava de 6 a 7 s atrasada e recusava a DPS (E0008) com folga de 5 s.
  DHEMI_SAFETY_SECONDS = 60
  AMBIENTES = {producao: "1", homologacao: "2"}.freeze
  VER_APLIC = "nfse_nacional"
  VER_APLIC_MAX = 20

  # O TSVerAplic da Sefin aceita no máximo 20 caracteres; nada além disso é validado aqui.
  def self.ver_aplic!(value)
    raise ArgumentError, "ver_aplic com mais de #{VER_APLIC_MAX} caracteres: #{value}" if value.to_s.length > VER_APLIC_MAX

    value
  end
end

require_relative "nfse_nacional/documento"
require_relative "nfse_nacional/numero"
require_relative "nfse_nacional/dps"
require_relative "nfse_nacional/schema"
require_relative "nfse_nacional/certificado"
require_relative "nfse_nacional/signer"
require_relative "nfse_nacional/error"
require_relative "nfse_nacional/result"
require_relative "nfse_nacional/adn_result"
require_relative "nfse_nacional/cancelamento"
require_relative "nfse_nacional/codigos_municipais"
require_relative "nfse_nacional/client"
