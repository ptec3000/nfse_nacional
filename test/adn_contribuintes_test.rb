require_relative "test_helper"
require "webmock/minitest"
require "zlib"
require "stringio"

class AdnContribuintesTest < NfseNacional::TestCase
  BASE = "https://adn.producaorestrita.nfse.gov.br/contribuintes"
  KEY = "1" * 50

  setup do
    certificate = NfseNacional::Certificado.new(pfx: NfseTestCertificate.pfx, senha: "teste")
    @client = NfseNacional::Client.new(certificado: certificate)
  end

  test "envia cadeia somente na distribuição ADN" do
    certificate = NfseNacional::Certificado.new(pfx: NfseTestCertificate.pfx, senha: "teste")
    intermediary = OpenSSL::X509::Certificate.new(certificate.certificate.to_der)
    certificate.stub(:intermediarios, [intermediary]) do
      client = NfseNacional::Client.new(certificado: certificate)
      captured = []
      original = Net::HTTP.method(:new)
      Net::HTTP.stub(:new, ->(*args) { original.call(*args).tap { |http| captured << http } }) do
        stub_request(:get, "#{BASE}/DFe/1?lote=true").to_return(status: 200,
          body: JSON.generate(StatusProcessamento: "NENHUM_DOCUMENTO_LOCALIZADO", LoteDFe: []))
        assert_equal :no_documents, client.consultar_dfe(1).status
        assert_equal [intermediary], captured.last.extra_chain_cert
      end
    end
  end

  test "consulta lote por NSU e CNPJ com XML descompactado" do
    body = {StatusProcessamento: "DOCUMENTOS_LOCALIZADOS", TipoConsulta: "CnpjBase", LoteDFe: [
      {NSU: 12, ChaveAcesso: KEY, TipoDocumento: "NFSE", ArquivoXml: pack("<NFSe/>")},
      {NSU: 13, ChaveAcesso: KEY, TipoDocumento: "EVENTO", TipoEvento: "CANCELAMENTO", ArquivoXml: pack("<evento/>")}
    ]}
    request = stub_request(:get, "#{BASE}/DFe/11?cnpjConsulta=12345678000195&lote=true")
      .with(headers: {"Accept" => "application/json"}).to_return(status: 200, body: JSON.generate(body))
    result = @client.consultar_dfe(11, cnpj_consulta: "12345678000195")
    assert_equal :documents_found, result.status
    assert_equal "CnpjBase", result.tipo_consulta
    assert_equal [12, 13], result.documentos.map(&:nsu)
    assert_equal ["<NFSe/>", "<evento/>"], result.documentos.map(&:xml)
    assert_equal "CANCELAMENTO", result.documentos.last.tipo_evento
    assert_requested request
  end

  test "consulta eventos pode retornar a própria NFSe sem evento" do
    stub_request(:get, "#{BASE}/NFSe/#{KEY}/Eventos").to_return(status: 200,
      body: JSON.generate(StatusProcessamento: "DOCUMENTOS_LOCALIZADOS", LoteDFe: [
        {NSU: 1, ChaveAcesso: KEY, TipoDocumento: "NFSE", ArquivoXml: pack("<NFSe/>")}
      ]))
    result = @client.consultar_eventos_adn(KEY)
    assert_equal :documents_found, result.status
    assert_equal ["NFSE"], result.documentos.map(&:tipo_documento)
    assert_equal 200, result.http_status
  end

  test "404 sem documentos difere de 404 sem permissão" do
    {"E2220" => :no_documents, "E2230" => :no_documents, "E2241" => :rejected}.each do |code, status|
      stub_request(:get, "#{BASE}/DFe/1?lote=false").to_return(status: 404,
        body: JSON.generate(StatusProcessamento: "REJEICAO", Erros: [{Codigo: code, Descricao: "Mensagem"}]))
      result = @client.consultar_dfe(1, lote: false)
      assert_equal status, result.status
      assert_equal ["#{code} - Mensagem"], result.errors
    end
  end

  test "429 e resposta corrompida são erros retentáveis" do
    stub_request(:get, "#{BASE}/DFe/1?lote=true").to_return(status: 429, body: "")
    assert @client.consultar_dfe(1).retryable?
    stub_request(:get, "#{BASE}/DFe/1?lote=true").to_return(status: 200,
      body: JSON.generate(StatusProcessamento: "DOCUMENTOS_LOCALIZADOS", LoteDFe: [{NSU: 1, ArquivoXml: "invalid"}]))
    assert @client.consultar_dfe(1).retryable?
  end

  test "aceita CNPJ e chave alfanuméricos conforme schema" do
    cnpj = "A2345678901234"
    chave = "1" * 9 + cnpj + "1" * 22 + "A123" + "1"
    stub_request(:get, "#{BASE}/DFe/0?cnpjConsulta=#{cnpj}&lote=true").to_return(status: 200,
      body: JSON.generate(StatusProcessamento: "NENHUM_DOCUMENTO_LOCALIZADO", LoteDFe: []))
    stub_request(:get, "#{BASE}/NFSe/#{chave}/Eventos").to_return(status: 200,
      body: JSON.generate(StatusProcessamento: "NENHUM_DOCUMENTO_LOCALIZADO", LoteDFe: []))
    assert_equal :no_documents, @client.consultar_dfe(0, cnpj_consulta: cnpj).status
    assert_equal :no_documents, @client.consultar_eventos_adn(chave).status
  end

  test "lote vazio ou incompleto não avança cursor" do
    [[], [{NSU: 1, TipoDocumento: "NFSE", ArquivoXml: pack("<NFSe/>")}],
      [{NSU: 1, ChaveAcesso: KEY, ArquivoXml: pack("<NFSe/>")}]].each do |lote|
      stub_request(:get, "#{BASE}/DFe/1?lote=true").to_return(status: 200,
        body: JSON.generate(StatusProcessamento: "DOCUMENTOS_LOCALIZADOS", LoteDFe: lote))
      result = @client.consultar_dfe(1)
      assert_equal :error, result.status
      assert_empty result.documentos
    end
  end

  test "404 com erro misto não sinaliza ausência" do
    stub_request(:get, "#{BASE}/DFe/1?lote=true").to_return(status: 404,
      body: JSON.generate(Erros: [{Codigo: "E2220"}, {Codigo: "E2241"}]))
    assert_equal :rejected, @client.consultar_dfe(1).status
  end

  test "XML UTF-8 preserva bytes e inspect não exibe conteúdo" do
    xml = "<NFSe>ação</NFSe>"
    stub_request(:get, "#{BASE}/DFe/1?lote=true").to_return(status: 200,
      body: JSON.generate(StatusProcessamento: "DOCUMENTOS_LOCALIZADOS", LoteDFe: [
        {NSU: 1, ChaveAcesso: KEY, TipoDocumento: "NFSE", ArquivoXml: pack(xml)}
      ]))
    result = @client.consultar_dfe(1)
    assert_equal xml.bytes, result.documentos.first.xml.bytes
    assert_equal Encoding::UTF_8, result.documentos.first.xml.encoding
    assert_not_includes result.inspect, xml
    assert_not_includes result.documentos.first.inspect, xml
  end

  test "XML malformado e documento inválido não são entregues" do
    invalid_items = [
      {NSU: 1, ChaveAcesso: KEY, TipoDocumento: "NFSE", ArquivoXml: pack("")},
      {NSU: 1, ChaveAcesso: KEY, TipoDocumento: "NFSE", ArquivoXml: pack("<NFSe>")},
      {NSU: -1, ChaveAcesso: KEY, TipoDocumento: "NFSE", ArquivoXml: pack("<NFSe/>")},
      {NSU: 1, ChaveAcesso: "invalid", TipoDocumento: "NFSE", ArquivoXml: pack("<NFSe/>")}
    ]
    invalid_items.each do |item|
      stub_request(:get, "#{BASE}/DFe/1?lote=true").to_return(status: 200,
        body: JSON.generate(StatusProcessamento: "DOCUMENTOS_LOCALIZADOS", LoteDFe: [item]))
      result = @client.consultar_dfe(1)
      assert_equal :error, result.status
      assert_empty result.documentos
    end
  end

  test "XML maior que 5 MiB é recusado após leitura limitada" do
    xml = "<NFSe>#{"a" * (5 * 1024 * 1024)}</NFSe>"
    stub_request(:get, "#{BASE}/DFe/1?lote=true").to_return(status: 200,
      body: JSON.generate(StatusProcessamento: "DOCUMENTOS_LOCALIZADOS", LoteDFe: [
        {NSU: 1, ChaveAcesso: KEY, TipoDocumento: "NFSE", ArquivoXml: pack(xml)}
      ]))
    result = @client.consultar_dfe(1)
    assert_equal :error, result.status
    assert_empty result.documentos
  end

  test "parâmetros inválidos não fazem requisição" do
    assert_raises(ArgumentError) { @client.consultar_dfe(-1) }
    assert_raises(ArgumentError) { @client.consultar_dfe(1, lote: :yes) }
    assert_raises(ArgumentError) { @client.consultar_dfe(1, cnpj_consulta: "123") }
    assert_raises(ArgumentError) { @client.consultar_eventos_adn("invalid") }
  end

  private

  def pack(xml)
    output = StringIO.new
    Zlib::GzipWriter.wrap(output) { |gzip| gzip.write(xml) }
    Base64.strict_encode64(output.string)
  end
end
