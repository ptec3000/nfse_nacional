require "net/http"
require "timeout"
require "json"
require "zlib"
require "stringio"
require "base64"
require "digest"
require "openssl"
require "nokogiri"

module NfseNacional
  class Client
    SEFIN_URLS = {
      producao: "https://sefin.nfse.gov.br/SefinNacional",
      homologacao: "https://sefin.producaorestrita.nfse.gov.br/SefinNacional"
    }.freeze
    SEFIN_V2_URLS = {
      producao: "https://sefin.nfse.gov.br/v2",
      homologacao: SEFIN_URLS.fetch(:homologacao)
    }.freeze
    ADN_URLS = {
      producao: "https://adn.nfse.gov.br",
      homologacao: "https://adn.producaorestrita.nfse.gov.br"
    }.freeze
    ADN_CHAVE_NFSE = /\A[0-9]{9}[0-9A-Z]{14}[0-9]{22}[0-9A-Z]{4}[0-9]\z/
    ADN_XML_MAX_BYTES = 5 * 1024 * 1024
    NETWORK_ERRORS = [Timeout::Error, SocketError, OpenSSL::SSL::SSLError, IOError,
      Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::ENETUNREACH, Errno::EADDRNOTAVAIL, Errno::EHOSTUNREACH,
      Errno::ETIMEDOUT, Errno::EPIPE, Net::HTTPBadResponse, Net::ProtocolError].freeze

    def initialize(certificado:, ambiente: :homologacao, api: :v1, open_timeout: 10, read_timeout: 60,
      ver_aplic: NfseNacional::VER_APLIC)
      raise ArgumentError, "api deve ser :v1 ou :v2" unless %i[v1 v2].include?(api)

      @ver_aplic = NfseNacional.ver_aplic!(ver_aplic)
      @certificado = certificado
      @ambiente = ambiente
      @api = api
      @base_url = (api == :v2 ? SEFIN_V2_URLS : SEFIN_URLS).fetch(ambiente)
      @open_timeout = open_timeout
      @read_timeout = read_timeout
    end

    def emitir(dps, idempotency_key:, leiaute: :atual)
      validar_leiaute_sefin!(leiaute)
      xml = dps.to_xml(leiaute: leiaute)
      Schema.validate_dps!(xml, leiaute: leiaute)
      signed = Signer.new(@certificado).sign(xml, node: "infDPS")
      perform("/nfse", request_xml: signed, idempotency_key: idempotency_key,
        payload: {dpsXmlGZipB64: gzip_base64(signed)})
    end

    # A Sefin de homologação recusa o Id com o prefixo "DPS" (E2400, desde 11/2026); as duas aceitam só os 42 caracteres.
    def consultar_dps(dps_id)
      perform("/dps/#{URI.encode_uri_component(dps_id.to_s.delete_prefix("DPS"))}", lookup: true)
    end

    def consultar_nfse(access_key)
      perform("/nfse/#{URI.encode_uri_component(access_key)}", lookup: true)
    end

    def cancelar(access_key, cnpj_autor:, motivo:, codigo_motivo: "1", numero_pedido: 1, leiaute: :atual)
      validar_leiaute_sefin!(leiaute)
      xml = Cancelamento.new(access_key: access_key, ambiente: @ambiente, cnpj_autor: cnpj_autor, motivo: motivo,
        codigo_motivo: codigo_motivo, numero_pedido: numero_pedido, ver_aplic: @ver_aplic, leiaute: leiaute).to_xml
      Schema.validate_cancelamento!(xml, leiaute: leiaute)
      signed = Signer.new(@certificado).sign(xml, node: "infPedReg")
      # Exclui dhEvento para manter a mesma chave em tentativas posteriores. O leiaute :rtc entra na chave para o pedido
      # 1.02 não reaproveitar a resposta de um pedido 1.00 recusado; no :atual a chave continua a de antes.
      parts = [@ambiente, access_key, Documento.normalizar(cnpj_autor).to_s, codigo_motivo.to_s, motivo, numero_pedido.to_s]
      parts << leiaute.to_s unless leiaute == :atual
      key = Digest::SHA256.hexdigest(JSON.generate(parts))
      perform("/nfse/#{URI.encode_uri_component(access_key)}/eventos", request_xml: signed, idempotency_key: key,
        payload: {pedidoRegistroEventoXmlGZipB64: gzip_base64(signed)})
    end

    # Distribuição dos documentos do contribuinte identificado pelo A1 ou por cnpj_consulta.
    def consultar_dfe(nsu, lote: true, cnpj_consulta: nil)
      raise ArgumentError, "nsu deve ser inteiro não negativo" unless nsu.is_a?(Integer) && nsu >= 0
      raise ArgumentError, "lote deve ser booleano" unless [true, false].include?(lote)
      if cnpj_consulta && !Documento::CNPJ.match?(cnpj_consulta.to_s)
        raise ArgumentError, "cnpj_consulta deve conter CNPJ de 14 caracteres"
      end

      query = {lote: lote.to_s}
      query[:cnpjConsulta] = cnpj_consulta if cnpj_consulta
      adn_distribution("/contribuintes/DFe/#{nsu}?#{URI.encode_www_form(query)}")
    end

    def consultar_eventos_adn(chave_acesso)
      raise ArgumentError, "chave_acesso inválida" unless ADN_CHAVE_NFSE.match?(chave_acesso.to_s)

      adn_distribution("/contribuintes/NFSe/#{chave_acesso}/Eventos")
    end

    def historico_aliquotas(municipio_ibge:, codigo_servico:)
      path = adn_path(municipio_ibge, codigo_servico)
      uri = URI("#{ADN_URLS.fetch(@ambiente)}#{path}")
      http = adn_http
      http.open_timeout = @open_timeout
      http.read_timeout = @read_timeout
      response = http.request(Net::HTTP::Get.new(uri, "Accept" => "application/json"))
      return nil if response.code == "404"
      raise Error, "Resposta do ADN (HTTP #{response.code})" unless response.code == "200"

      data = JSON.parse(response.body.to_s)
      aliquotas = data.is_a?(Hash) && data["aliquotas"]
      list = aliquotas.is_a?(Hash) && aliquotas[path.split("/")[-2]]
      raise Error, "Histórico de alíquotas inválido na resposta do ADN" unless list.is_a?(Array)

      list
    rescue JSON::ParserError
      raise Error, "JSON inválido na resposta do ADN"
    rescue *NETWORK_ERRORS => error
      raise Error, "Falha de comunicação com o ADN (#{error.class})", cause: nil
    end

    def codigos_municipais(municipio_ibge:, c_trib_nac:, ate: 10, prazo: 8)
      raise ArgumentError unless ate.is_a?(Integer) && ate.between?(1, 999)

      prefix = adn_prefix(c_trib_nac)
      adn_lookup(prazo) do |http, deadline|
        if adn_exists?(http, adn_path(municipio_ibge, "#{prefix}.000"), deadline)
          CodigosMunicipais.new(exige: false, codigos: [])
        else
          codes = (1..ate).map { format("%03d", it) }.select do |code|
            adn_exists?(http, adn_path(municipio_ibge, "#{prefix}.#{code}"), deadline)
          end
          CodigosMunicipais.new(exige: true, codigos: codes) unless codes.empty?
        end
      end
    rescue
      nil
    end

    def codigo_municipal_existe?(municipio_ibge:, c_trib_nac:, c_trib_mun:, prazo: 8)
      raise ArgumentError unless c_trib_mun.to_s.match?(/\A[0-9]{3}\z/)

      path = adn_path(municipio_ibge, "#{adn_prefix(c_trib_nac)}.#{c_trib_mun}")
      adn_lookup(prazo) { |http, deadline| adn_exists?(http, path, deadline) }
    rescue
      nil
    end

    private

    def validar_leiaute_sefin!(leiaute)
      return unless @ambiente == :producao

      if @api == :v2
        raise ArgumentError, "em produção, a api :v2 só aceita o leiaute :rtc (1.02)" unless leiaute == :rtc
      else
        raise ArgumentError, "em produção, a api :v1 só aceita o leiaute :atual (1.00)" unless leiaute == :atual
      end
    end

    def adn_distribution(path)
      uri = URI("#{ADN_URLS.fetch(@ambiente)}#{path}")
      http = adn_http
      http.extra_chain_cert = @certificado.intermediarios
      http.open_timeout = @open_timeout
      http.read_timeout = @read_timeout
      response = http.request(Net::HTTP::Get.new(uri, "Accept" => "application/json"))
      adn_distribution_result(response)
    rescue *NETWORK_ERRORS => error
      AdnResult.new(status: :error, errors: ["Falha de comunicação com o ADN (#{error.class})"])
    end

    def adn_distribution_result(response)
      code = response.code.to_i
      data = JSON.parse(response.body.to_s)
      raise JSON::ParserError, "resposta não é objeto" unless data.is_a?(Hash)

      errors = adn_messages(data["Erros"])
      alerts = adn_messages(data["Alertas"])
      status = case code
      when 200
        case data["StatusProcessamento"]
        when "DOCUMENTOS_LOCALIZADOS" then :documents_found
        when "NENHUM_DOCUMENTO_LOCALIZADO" then :no_documents
        when "REJEICAO" then :rejected
        else :error
        end
      when 404
        items = data["Erros"]
        adn_only_missing_documents?(items) ? :no_documents : :rejected
      when 400, 403 then :rejected
      else :error
      end
      documentos = []
      if status == :documents_found
        lote = data["LoteDFe"]
        raise ArgumentError, "lote inválido" unless lote.is_a?(Array) && !lote.empty?
        documentos = lote.map do |item|
          raise ArgumentError, "documento inválido" unless adn_documento_valido?(item)
          xml = adn_decode_xml(item["ArquivoXml"])
          AdnResult::Documento.new(nsu: item["NSU"], chave_acesso: item["ChaveAcesso"],
            tipo_documento: item["TipoDocumento"], tipo_evento: item["TipoEvento"], xml: xml,
            data_hora_geracao: item["DataHoraGeracao"])
        end
      end
      AdnResult.new(status: status, documentos: documentos, tipo_consulta: data["TipoConsulta"],
        alertas: alerts, errors: errors, http_status: code, body: response.body)
    rescue JSON::ParserError, Zlib::Error, EOFError, ArgumentError, Nokogiri::XML::SyntaxError
      AdnResult.new(status: :error, http_status: code, body: response.body,
        errors: ["Resposta inválida do ADN"])
    end

    def adn_only_missing_documents?(items)
      items.is_a?(Array) && !items.empty? && items.all? do |item|
        item.is_a?(Hash) && %w[E2220 E2230 E2240].include?(item["Codigo"])
      end
    end

    def adn_documento_valido?(item)
      item.is_a?(Hash) && item["NSU"].is_a?(Integer) && item["NSU"] >= 0 &&
        ADN_CHAVE_NFSE.match?(item["ChaveAcesso"].to_s) &&
        item["TipoDocumento"].is_a?(String) && !item["TipoDocumento"].empty? &&
        item["ArquivoXml"].is_a?(String)
    end

    def adn_decode_xml(encoded)
      compressed = Base64.strict_decode64(encoded)
      xml = Zlib::GzipReader.wrap(StringIO.new(compressed)) { |gzip| gzip.read(ADN_XML_MAX_BYTES + 1) }
      raise ArgumentError, "XML vazio" unless xml
      raise ArgumentError, "XML excede limite" if xml.bytesize > ADN_XML_MAX_BYTES

      xml.force_encoding(Encoding::UTF_8)
      raise ArgumentError, "XML inválido" unless xml.valid_encoding?

      Nokogiri::XML(xml) { |config| config.strict.nonet }
      xml
    end

    def adn_messages(items)
      return [] unless items.is_a?(Array)

      items.filter_map do |item|
        next unless item.is_a?(Hash)
        message = [item["Codigo"], item["Descricao"]].compact.join(" - ")
        message unless message.empty?
      end
    end

    def adn_prefix(code)
      value = code.to_s
      unless value.match?(/\A(?:[0-9]{6}|[0-9]{2}\.[0-9]{2}\.[0-9]{2})\z/)
        raise ArgumentError, "c_trib_nac deve conter seis dígitos (NN.NN.NN)"
      end
      value.delete(".").scan(/../).join(".")
    end

    def adn_path(municipio_ibge, code)
      raise ArgumentError, "municipio_ibge deve conter sete dígitos" unless municipio_ibge.to_s.match?(/\A[0-9]{7}\z/)

      value = code.to_s
      unless value.match?(/\A(?:[0-9]{9}|[0-9]{2}\.[0-9]{2}\.[0-9]{2}\.[0-9]{3})\z/)
        raise ArgumentError, "codigo_servico deve conter nove dígitos (NN.NN.NN.NNN)"
      end
      digits = value.delete(".")
      dotted = "#{digits[0, 2]}.#{digits[2, 2]}.#{digits[4, 2]}.#{digits[6, 3]}"
      "/parametrizacao/#{municipio_ibge}/#{dotted}/historicoaliquotas"
    end

    def adn_http
      uri = URI(ADN_URLS.fetch(@ambiente))
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.cert = @certificado.certificate
      http.key = @certificado.key
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.max_retries = 0
      http
    end

    def adn_lookup(prazo)
      raise ArgumentError unless prazo.is_a?(Numeric) && prazo.positive? && prazo.finite?

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + prazo
      http = adn_http
      http.open_timeout = http.read_timeout = http.write_timeout = [3, adn_remaining(deadline)].min
      Timeout.timeout(adn_remaining(deadline)) do
        http.start { yield http, deadline }
      end
    end

    def adn_remaining(deadline)
      seconds = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raise Timeout::Error if seconds <= 0

      seconds
    end

    def adn_exists?(http, path, deadline)
      http.open_timeout = http.read_timeout = http.write_timeout = [3, adn_remaining(deadline)].min
      response = http.get(path, "Accept" => "application/json")
      adn_remaining(deadline)
      case response.code
      when "200" then true
      when "404" then false
      else raise Net::HTTPBadResponse, "Parametrização do ADN indisponível"
      end
    end

    def perform(path, payload: nil, request_xml: nil, idempotency_key: nil, lookup: false)
      response = request(URI("#{@base_url}#{path}"), payload: payload, idempotency_key: idempotency_key)
      result_from(response, request_xml: request_xml, lookup: lookup)
    rescue *NETWORK_ERRORS => error
      Result.new(status: :error, request_xml: request_xml, errors: ["Falha de comunicação com a Sefin (#{error.class})"])
    end

    def request(uri, payload: nil, idempotency_key: nil)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.cert = @certificado.certificate
      http.key = @certificado.key
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.open_timeout = @open_timeout
      http.read_timeout = @read_timeout
      http.max_retries = 0
      req = payload ? Net::HTTP::Post.new(uri) : Net::HTTP::Get.new(uri)
      req["Accept"] = "application/json"
      if payload
        raise ArgumentError, "Idempotency-Key obrigatório" if idempotency_key.to_s.strip.empty?
        req["Content-Type"] = "application/json"
        req["Idempotency-Key"] = idempotency_key
        req.body = JSON.generate(payload)
      end
      http.request(req)
    end

    def result_from(response, request_xml:, lookup:)
      code = response.code.to_i
      status = if lookup
        if code == 200
          :issued
        elsif code == 404
          :not_found
        elsif code.between?(400, 499) && ![408, 429].include?(code)
          :rejected
        else
          :error
        end
      elsif code.between?(200, 299)
        :issued
      elsif code.between?(400, 499) && ![408, 429].include?(code)
        :rejected
      else
        :error
      end
      data = begin
        JSON.parse(response.body.to_s)
      rescue JSON::ParserError
        nil
      end
      if status == :issued && !data.is_a?(Hash)
        return Result.new(status: :error, request_xml: request_xml, http_status: code, body: response.body,
          errors: ["JSON inválido na resposta da Sefin"])
      end
      data = {} unless data.is_a?(Hash)
      error_items = data["erros"].is_a?(Array) ? data["erros"] : [data["erro"]]
      errors = error_items.filter_map do |error|
        next unless error.is_a?(Hash)

        # A Sefin devolve "Codigo"/"Descricao"; a documentação mostra em minúsculas.
        error = error.transform_keys { |key| key.to_s.downcase }
        message = [error["codigo"], error["descricao"] || error["mensagem"]].compact.join(" - ")
        complemento = error["complemento"]
        if complemento && !complemento.to_s.empty?
          message = message.empty? ? "(#{complemento})" : "#{message} (#{complemento})"
        end
        message unless message.empty?
      end
      errors << "Certificado recusado pela Sefin (403)" if code == 403
      errors << "Resposta da Sefin (HTTP #{code})" if errors.empty? && %i[error rejected].include?(status)
      nfse_xml = nil
      event_xml = nil
      if status == :issued && data["nfseXmlGZipB64"]
        nfse_xml = Zlib::GzipReader.wrap(StringIO.new(Base64.strict_decode64(data["nfseXmlGZipB64"])), &:read)
      end
      if status == :issued && data["eventoXmlGZipB64"]
        event_xml = Zlib::GzipReader.wrap(StringIO.new(Base64.strict_decode64(data["eventoXmlGZipB64"])), &:read)
      end
      Result.new(status: status, access_key: (data["chaveAcesso"] if status == :issued), nfse_xml: nfse_xml,
        event_xml: event_xml, request_xml: request_xml, http_status: code, body: response.body, errors: errors)
    rescue Zlib::Error, ArgumentError, EOFError
      Result.new(status: :error, request_xml: request_xml, http_status: code, body: response.body,
        errors: ["XML compactado inválido na resposta da Sefin"])
    end

    def gzip_base64(xml)
      output = StringIO.new("".b)
      Zlib::GzipWriter.wrap(output) { |gzip| gzip.write(xml) }
      Base64.strict_encode64(output.string)
    end
  end
end
