module NfseNacional
  class AdnResult
    Documento = Struct.new(:nsu, :chave_acesso, :tipo_documento, :tipo_evento, :xml, :data_hora_geracao) do
      def inspect
        "#<#{self.class} nsu=#{nsu} tipo_documento=#{tipo_documento.inspect}>"
      end
    end

    attr_reader :status, :documentos, :tipo_consulta, :alertas, :errors, :http_status, :body

    def initialize(status:, documentos: [], tipo_consulta: nil, alertas: [], errors: [], http_status: nil, body: nil)
      @status = status
      @documentos = documentos
      @tipo_consulta = tipo_consulta
      @alertas = alertas
      @errors = errors
      @http_status = http_status
      @body = body
    end

    def inspect
      "#<#{self.class} status=#{status.inspect} http_status=#{http_status.inspect} documentos=#{documentos.length}>"
    end

    def retryable?
      status == :error
    end
  end
end
