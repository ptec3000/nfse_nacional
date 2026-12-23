require "date"
require "bigdecimal"
require "nokogiri"

module NfseNacional
  class Dps
    LEIAUTES = %i[atual rtc].freeze
    IBS_CBS_KEYS = %i[c_ind_op cst c_class_trib].freeze
    # cIndOp é opcional no XSD 1.01; a Sefin recusa (E0859) quando a operação não tem tributação IBS/CBS (ex.: CST 410, exportação).
    IBS_CBS_REQUIRED_KEYS = %i[cst c_class_trib].freeze
    # xInfComp (TSDescInfCompl): até 2000 caracteres nos dois leiautes.
    INFORMACOES_COMPLEMENTARES_MAX = 2000

    def initialize(ambiente:, prestador:, tomador:, servico:, valores:, competencia:, serie:, numero:,
      versao: "1.00", ver_aplic: NfseNacional::VER_APLIC, tp_emit: "1", now: Time.now, ibs_cbs: nil)
      @ambiente = AMBIENTES.fetch(ambiente)
      @prestador = prestador
      @tomador = tomador
      @servico = servico
      @valores = valores
      @competencia = competencia
      @serie = serie
      @numero = numero
      @versao = versao
      @ver_aplic = NfseNacional.ver_aplic!(ver_aplic)
      @tp_emit = tp_emit
      @now = now
      @ibs_cbs = ibs_cbs
      @informacoes_complementares = servico[:informacoes_complementares].to_s.strip
      if @informacoes_complementares.length > INFORMACOES_COMPLEMENTARES_MAX
        raise ArgumentError, "As informações complementares passam de #{INFORMACOES_COMPLEMENTARES_MAX} caracteres"
      end

      if foreign_tomador? && blank_string?(tomador[:nome])
        raise ArgumentError, "Tomador incompleto: informe o nome do tomador estrangeiro"
      end
      if Documento.normalizar(tomador&.[](:documento)) && blank_string?(tomador[:nome])
        raise ArgumentError, "Tomador incompleto: informe o nome quando houver CPF/CNPJ"
      end
      # Sem isto, "CPF: 529..." viraria um "CNPJ" de 14 posições que o XSD do :rtc aceita.
      document = Documento.normalizar(tomador&.[](:documento))
      if document && !foreign_tomador?
        unless Documento.cpf?(document) || Documento.cnpj?(document)
          raise ArgumentError, "Documento do tomador inválido: informe um CPF (11 dígitos) ou um CNPJ (14 posições)"
        end
        # Só o CNPJ alfanumérico tem o dígito conferido: antes as letras eram descartadas, então nada depende disso.
        if Documento.alfanumerico?(document) && !Documento.valido?(document)
          raise ArgumentError, "CNPJ alfanumérico do tomador com dígito verificador inválido"
        end
        @national_address = national_address(tomador[:endereco])
      end
      @event = event(servico[:evento]) if servico[:evento]
    end

    # Não depende do leiaute: com CNPJ alfanumérico o Id só casa com o TSIdDPS do :rtc,
    # e o to_xml(leiaute: :atual) recusa esse CNPJ antes de chegar aqui.
    def id
      document = Documento.normalizar(@prestador[:cnpj]).to_s
      inscription_type = (document.length == 14) ? "2" : "1"
      municipality = @prestador[:municipio_ibge].to_s.gsub(/\D/, "").rjust(7, "0")
      series = @serie.to_s.gsub(/\D/, "").rjust(5, "0")
      number = @numero.to_s.gsub(/\D/, "").rjust(15, "0")
      "DPS#{municipality}#{inscription_type}#{document.rjust(14, "0")}#{series}#{number}"
    end

    def ibs_cbs_configured? = IBS_CBS_REQUIRED_KEYS.all? { |key| !@ibs_cbs.to_h[key].to_s.strip.empty? }

    # Sem nenhum valor preenchido o grupo IBSCBS sai do XML (minOccurs=0): o Simples só é obrigado a informá-lo a partir
    # de 2027 (Ato Conjunto RFB/CGIBS nº 7/2026). Quem decide se ele é obrigatório é quem emite.
    def ibs_cbs_blank? = @ibs_cbs.to_h.values.all? { |value| value.to_s.strip.empty? }

    # :rtc é o leiaute da NT 009, versão 1.02 (XSD oficial de 08/12/2026: finNFSe, indDest no infDPS, IBSCBS);
    # :atual é o de produção até ela virar.
    def to_xml(leiaute: :atual)
      raise ArgumentError, "Leiaute desconhecido: #{leiaute.inspect}" unless LEIAUTES.include?(leiaute)

      rtc = leiaute == :rtc
      ibs_cbs = rtc && !ibs_cbs_blank?
      raise IbsCbsNaoConfigurado if ibs_cbs && !ibs_cbs_configured?
      if !rtc && alphanumeric_cnpj?
        raise ArgumentError, "CNPJ alfanumérico só é aceito no leiaute :rtc"
      end

      service_value = format_decimal(@valores[:valor])

      builder = Nokogiri::XML::Builder.new(encoding: "UTF-8") do |xml|
        xml.DPS("xmlns" => "http://www.sped.fazenda.gov.br/nfse", "versao" => rtc ? "1.02" : @versao) do
          xml.infDPS("Id" => id) do
            xml.tpAmb @ambiente
            xml.dhEmi dh_emi.strftime("%Y-%m-%dT%H:%M:%S%:z")
            xml.verAplic @ver_aplic
            xml.serie @serie.to_s
            xml.nDPS @numero.to_s
            xml.dCompet @competencia.strftime("%Y-%m-%d")
            xml.tpEmit @tp_emit
            xml.finNFSe "0" if rtc
            xml.cLocEmi @prestador[:municipio_ibge]
            xml.prest do
              xml.CNPJ Documento.normalizar(@prestador[:cnpj])
              xml.IM @prestador[:im] if @prestador[:im]
              xml.xNome @prestador[:nome] if @prestador[:nome] && @tp_emit.to_s != "1"
              xml.regTrib do
                xml.opSimpNac @prestador[:op_simp_nac]
                xml.regApTribSN @prestador[:reg_ap_trib_sn] if @prestador[:op_simp_nac].to_s == "3" && @prestador[:reg_ap_trib_sn]
                xml.regEspTrib @prestador[:reg_esp_trib]
              end
            end
            if foreign_tomador?
              xml.toma do
                if blank_string?(@tomador[:nif])
                  xml.cNaoNIF @tomador[:nao_nif] || "2"
                else
                  xml.NIF @tomador[:nif].to_s.strip
                end
                xml.xNome @tomador[:nome].to_s.strip
                address = @tomador.fetch(:endereco)
                xml.end_ do
                  xml.endExt do
                    xml.cPais address[:pais]
                    xml.cEndPost address[:codigo_postal]
                    xml.xCidade address[:cidade]
                    xml.xEstProvReg address[:estado]
                  end
                  xml.xLgr address[:logradouro]
                  xml.nro address[:numero]
                  xml.xCpl address[:complemento] unless blank_string?(address[:complemento])
                  xml.xBairro blank_string?(address[:bairro]) ? address[:estado] : address[:bairro]
                end
                xml.email @tomador[:email].to_s.strip unless blank_string?(@tomador[:email])
              end
            elsif (document = Documento.normalizar(@tomador&.[](:documento)))
              xml.toma do
                if document.length == 11
                  xml.CPF document
                else
                  xml.CNPJ document
                end
                xml.xNome @tomador[:nome].to_s.strip
                if (address = @national_address)
                  xml.end_ do
                    xml.endNac do
                      xml.cMun address[:municipio_ibge]
                      xml.CEP address[:cep]
                    end
                    xml.xLgr address[:logradouro]
                    xml.nro address[:numero]
                    xml.xCpl address[:complemento] if address[:complemento]
                    xml.xBairro address[:bairro]
                  end
                end
                xml.email @tomador[:email].to_s.strip unless blank_string?(@tomador[:email])
              end
            end
            # NT 009 v1.01, item 2.11 (XSD de 24/11/2026): indDest saiu do IBSCBS para o infDPS, logo depois do
            # tomador, e é obrigatório mesmo sem o grupo IBSCBS. 0 = o destinatário é o próprio tomador.
            xml.indDest "0" if rtc
            xml.serv do
              xml.locPrest do
                if @servico[:pais_prestacao]
                  xml.cPaisPrestacao @servico[:pais_prestacao]
                elsif @servico[:municipio_prestacao_ibge]
                  xml.cLocPrestacao @servico[:municipio_prestacao_ibge]
                end
              end
              xml.cServ do
                xml.cTribNac @servico[:c_trib_nac]
                municipal_code = @servico[:c_trib_mun].to_s.gsub(/\D/, "")
                xml.cTribMun municipal_code if municipal_code.match?(/^\d{3}$/)
                # No leiaute rtc (XSD oficial de 20/10/2026) o NBS vem antes da descrição; no 1.00, depois.
                xml.cNBS @servico[:nbs] if rtc && @servico[:nbs]
                xml.xDescServ @servico[:descricao]
                xml.cNBS @servico[:nbs] if !rtc && @servico[:nbs]
              end
              if (ext = @servico[:comercio_exterior])
                xml.comExt do
                  xml.mdPrestacao ext[:modo_prestacao]
                  xml.vincPrest ext[:vinculo]
                  xml.tpMoeda ext[:moeda]
                  # O XSD de 24/11/2026 tirou o vServMoeda do comExt (o valor vai só em vServ, em reais).
                  xml.vServMoeda format_decimal(ext[:valor_moeda]) unless rtc
                  xml.mecAFComexP ext[:mec_prestador]
                  xml.mecAFComexT ext[:mec_tomador]
                  xml.movTempBens ext[:mov_temp_bens]
                  xml.mdic ext[:mdic]
                end
              end
              # Os dois XSDs têm o mesmo grupo com nomes diferentes: desc/id no 1.00, xNome/idAtvEvt no 1.01.
              if (event = @event)
                xml.atvEvento do
                  rtc ? xml.xNome(event[:descricao]) : xml.desc(event[:descricao])
                  xml.dtIni event[:inicio].iso8601
                  xml.dtFim event[:fim].iso8601
                  if event[:codigo]
                    rtc ? xml.idAtvEvt(event[:codigo]) : xml.id_(event[:codigo])
                  else
                    address = event[:endereco]
                    xml.end_ do
                      xml.CEP address[:cep]
                      xml.xLgr address[:logradouro]
                      xml.nro address[:numero]
                      xml.xCpl address[:complemento] if address[:complemento]
                      xml.xBairro address[:bairro]
                    end
                  end
                end
              end
              unless @informacoes_complementares.empty?
                xml.infoCompl do
                  xml.xInfComp @informacoes_complementares
                end
              end
            end
            xml.valores do
              xml.vServPrest do
                xml.vServ service_value
              end
              xml.trib do
                xml.tribMun do
                  xml.tribISSQN @valores[:trib_issqn]
                  xml.cPaisResult @valores[:pais_resultado] if @valores[:pais_resultado]
                  xml.tpRetISSQN @valores[:tp_ret_issqn]
                end
                if (pis_cofins = @valores.fetch(:pis_cofins))
                  base = format_decimal(pis_cofins[:base] || service_value)
                  pis_rate = format_decimal(pis_cofins[:aliq_pis] || "0.65")
                  cofins_rate = format_decimal(pis_cofins[:aliq_cofins] || "3.00")
                  pis_value = format_decimal(BigDecimal(base) * BigDecimal(pis_rate) / 100)
                  cofins_value = format_decimal(BigDecimal(base) * BigDecimal(cofins_rate) / 100)

                  xml.tribFed do
                    xml.piscofins do
                      xml.CST pis_cofins[:cst]
                      xml.vBCPisCofins base
                      xml.pAliqPis pis_rate
                      xml.pAliqCofins cofins_rate
                      xml.vPis pis_value
                      xml.vCofins cofins_value
                      xml.tpRetPisCofins pis_cofins[:tp_ret]
                    end
                  end
                end
                xml.totTrib do
                  if (percentages = @valores[:tot_trib_percentual])
                    xml.pTotTrib do
                      xml.pTotTribFed format_decimal(percentages[:fed])
                      xml.pTotTribEst format_decimal(percentages[:est])
                      xml.pTotTribMun format_decimal(percentages[:mun])
                    end
                  elsif (tot_trib = @valores[:tot_trib])
                    if tot_trib.key?(:ind_tot_trib)
                      xml.indTotTrib tot_trib[:ind_tot_trib]
                    else
                      xml.pTotTribSN format_decimal(tot_trib[:p_tot_trib_sn])
                    end
                  else
                    xml.pTotTribSN format_decimal(@valores[:p_tot_trib_sn] || "6.00")
                  end
                end
              end
            end
            if ibs_cbs
              xml.IBSCBS do
                c_ind_op = @ibs_cbs[:c_ind_op].to_s.strip
                xml.cIndOp c_ind_op unless c_ind_op.empty?
                xml.valores do
                  xml.trib do
                    xml.CST @ibs_cbs[:cst].to_s
                    xml.cClassTrib @ibs_cbs[:c_class_trib].to_s
                  end
                end
              end
            end
          end
        end
      end
      builder.to_xml(save_with: Nokogiri::XML::Node::SaveOptions::AS_XML)
    end

    private

    # A folga não pode levar o dhEmi para a véspera da competência: a Sefin recusa a DPS (E0015).
    def dh_emi
      backdated = @now - DHEMI_SAFETY_SECONDS
      competence_start = Time.new(@competencia.year, @competencia.month, @competencia.day, 0, 0, 0, @now.utc_offset)
      competence_start.between?(backdated, @now) ? competence_start : backdated
    end

    def blank_string?(value)
      value.to_s.strip.empty?
    end

    NATIONAL_ADDRESS_REQUIRED = %i[municipio_ibge cep logradouro numero bairro].freeze
    # Tamanho máximo de cada campo no XSD (TSLogradouro, TSNumeroEndereco, TSComplementoEndereco, TSBairro), com o nome
    # que aparece na mensagem de erro.
    NATIONAL_ADDRESS_LIMITS = {logradouro: ["logradouro", 255], numero: ["número", 60],
                               complemento: ["complemento", 156], bairro: ["bairro", 60]}.freeze

    # TSString do XSD: só os caracteres de "!" a "ÿ", com espaço apenas no meio.
    XSD_TEXT = /\A[!-ÿ](?:[ -ÿ]*[!-ÿ])?\z/
    # Aspas e travessões do teclado do celular e do Word, que o TSString recusa, viram os equivalentes simples.
    TYPOGRAPHIC = {"‘" => "'", "’" => "'", "“" => '"', "”" => '"', "–" => "-", "—" => "-"}.freeze

    # O endereço do tomador brasileiro vai só completo: o XSD exige cMun, CEP, xLgr, nro e xBairro juntos, e um cadastro
    # pela metade sai como antes, sem <end>. Completo e fora do formato do XSD, recusa antes de chegar à Sefin.
    def national_address(address)
      self.class.address_values(address, required: NATIONAL_ADDRESS_REQUIRED, owner: "do tomador")
    end

    def event(evento) = self.class.atividade_evento(evento)

    # Endereço de um lugar no Brasil, sem município (TCEnderecoSimples com CEP): o do evento.
    SIMPLE_ADDRESS_REQUIRED = %i[cep logradouro numero bairro].freeze
    # TSDesc255 e TSIdeEvento.
    EVENT_DESCRIPTION_MAX = 255
    EVENT_CODE_MAX = 30

    class << self
      # Confere e normaliza servico[:evento] como a DPS o leva em serv/atvEvento, para quem emite recusar o pedido antes
      # de montar a nota: {descricao:, inicio:, fim:, codigo:} ou {descricao:, inicio:, fim:, endereco: {cep:,
      # logradouro:, numero:, complemento:, bairro:}}. O XSD exige o código do evento na prefeitura ou o endereço; com os
      # dois, vai o código. Fora do XSD, levanta ArgumentError com a mensagem para o usuário.
      def atividade_evento(evento)
        raise ArgumentError, "Evento inválido: informe descrição, datas e código ou endereço" unless evento.is_a?(Hash)

        evento = evento.transform_keys(&:to_sym)
        description = xsd_text(evento[:descricao])
        raise ArgumentError, "Informe a descrição do evento" if description.empty?
        if description.length > EVENT_DESCRIPTION_MAX
          raise ArgumentError, "A descrição do evento passa de #{EVENT_DESCRIPTION_MAX} caracteres"
        end
        unless description.match?(XSD_TEXT)
          raise ArgumentError, "A descrição do evento tem caractere não aceito pela Sefin: #{description}"
        end

        starts_on = event_date(evento[:inicio], "início")
        ends_on = event_date(evento[:fim], "fim")
        raise ArgumentError, "A data de fim do evento é anterior à de início" if ends_on < starts_on

        code = xsd_text(evento[:codigo])
        raise ArgumentError, "O código do evento passa de #{EVENT_CODE_MAX} caracteres" if code.length > EVENT_CODE_MAX
        if code.empty?
          address = address_values(evento[:endereco], required: SIMPLE_ADDRESS_REQUIRED, owner: "do evento")
          unless address
            raise ArgumentError, "Evento sem local: informe o código do evento na prefeitura ou o endereço com CEP, " \
              "logradouro, número e bairro"
          end
        end

        {descricao: description, inicio: starts_on, fim: ends_on, codigo: (code unless code.empty?), endereco: address}
      end

      # Uso interno. Devolve nil quando falta um campo obrigatório; completo e fora do formato do XSD, levanta
      # ArgumentError.
      def address_values(address, required:, owner:) # :nodoc:
        return unless address.is_a?(Hash)

        address = address.transform_keys(&:to_sym)
        values = [*required, :complemento].to_h { |key| [key, xsd_text(address[key])] }
        return if required.any? { |key| values[key].empty? }

        values[:cep] = values[:cep].gsub(/\D/, "")
        raise ArgumentError, "CEP #{owner} inválido: informe 8 dígitos" unless values[:cep].match?(/\A\d{8}\z/)
        if values.key?(:municipio_ibge) && !values[:municipio_ibge].match?(/\A\d{7}\z/)
          raise ArgumentError, "Código IBGE do município #{owner} inválido: informe 7 dígitos"
        end
        NATIONAL_ADDRESS_LIMITS.each do |key, (label, limit)|
          next if values[key].empty?
          raise ArgumentError, "O #{label} #{owner} passa de #{limit} caracteres" if values[key].length > limit
          unless values[key].match?(XSD_TEXT)
            raise ArgumentError, "O #{label} #{owner} tem caractere não aceito pela Sefin: #{values[key]}"
          end
        end
        values[:complemento] = nil if values[:complemento].empty?
        values
      end

      private

      def xsd_text(value)
        value.to_s.gsub(/[‘’“”–—]/, TYPOGRAPHIC).gsub(/[[:space:]]+/, " ").strip
      end

      # TSData: AAAA-MM-DD, de 2000 a 2099.
      def event_date(value, label)
        date = value.is_a?(Date) ? value.to_date : Date.iso8601(value.to_s)
        raise Date::Error unless (2000..2099).cover?(date.year)
        date
      rescue Date::Error
        raise ArgumentError, "Data de #{label} do evento inválida: informe AAAA-MM-DD"
      end
    end

    def foreign_tomador?
      country = @tomador&.dig(:endereco, :pais).to_s.upcase
      !country.empty? && country != "BR"
    end

    # O XSD 1.00 (TSCNPJ = [0-9]{14}) não aceita letras; o do :rtc (NT 009) aceita.
    def alphanumeric_cnpj?
      Documento.alfanumerico?(@prestador[:cnpj]) ||
        (!foreign_tomador? && Documento.alfanumerico?(@tomador&.[](:documento)))
    end

    def format_decimal(value)
      format("%.2f", BigDecimal(value.to_s).round(2))
    end
  end
end
