require "nokogiri"

module NfseNacional
  class Cancelamento
    VERSOES = {atual: "1.00", rtc: "1.02"}.freeze

    def initialize(access_key:, ambiente:, cnpj_autor:, motivo:, codigo_motivo: "1", numero_pedido: 1,
      ver_aplic: NfseNacional::VER_APLIC, now: Time.now, leiaute: :atual)
      # O pedido vai na versão do leiaute: 1.00 no :atual, 1.02 no :rtc (a Sefin de homologação só aceita 1.02 desde 08/12/2026).
      @versao = VERSOES.fetch(leiaute) { raise ArgumentError, "Leiaute desconhecido: #{leiaute.inspect}" }
      # Nem o 1.00 (TSIdPedRefEvt) nem o 1.02 (TSIdPedRegEvt) admitem sequência no Id do pedido.
      raise ArgumentError, "O pedido de cancelamento suporta apenas numero_pedido 1" unless numero_pedido.to_s == "1"
      @access_key = access_key
      @ambiente = AMBIENTES.fetch(ambiente)
      @cnpj_autor = Documento.normalizar(cnpj_autor).to_s
      if leiaute == :atual && Documento.alfanumerico?(@cnpj_autor)
        raise ArgumentError, "Cancelamento com CNPJ alfanumérico só no leiaute :rtc: o XSD de eventos 1.00 só admite números"
      end
      @motivo = motivo
      @codigo_motivo = codigo_motivo
      @ver_aplic = NfseNacional.ver_aplic!(ver_aplic)
      @now = now
    end

    def to_xml
      Nokogiri::XML::Builder.new(encoding: "UTF-8") do |xml|
        xml.pedRegEvento("xmlns" => "http://www.sped.fazenda.gov.br/nfse", "versao" => @versao) do
          xml.infPedReg("Id" => "PRE#{@access_key}101101") do
            xml.tpAmb @ambiente
            xml.verAplic @ver_aplic
            xml.dhEvento (@now - DHEMI_SAFETY_SECONDS).strftime("%Y-%m-%dT%H:%M:%S%:z")
            xml.CNPJAutor @cnpj_autor
            xml.chNFSe @access_key
            xml.e101101 do
              xml.xDesc "Cancelamento de NFS-e"
              xml.cMotivo @codigo_motivo
              xml.xMotivo @motivo
            end
          end
        end
      end.to_xml(save_with: Nokogiri::XML::Node::SaveOptions::AS_XML)
    end
  end
end
