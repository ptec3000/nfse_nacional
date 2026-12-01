require "bigdecimal"
require_relative "test_helper"

class NfseNacionalDpsAtividadeEventoTest < NfseNacional::TestCase
  NS = {"n" => "http://www.sped.fazenda.gov.br/nfse"}.freeze
  ENDERECO = {cep: "70.040-010", logradouro: "SCS Quadra 2", numero: "S/N", complemento: "Bloco C", bairro: "Asa Sul"}.freeze
  EVENTO = {descricao: "Festival de jogos de tabuleiro", inicio: "2026-12-05", fim: DateTime.new(2026, 12, 7, 18, 0, 0),
            endereco: ENDERECO}.freeze
  IBS_CBS = {c_ind_op: "030101", cst: "000", c_class_trib: "000001"}.freeze

  setup do
    @attributes = {
      ambiente: :homologacao,
      prestador: {cnpj: "12345678000195", im: "123", nome: "Empresa Exemplo Ltda", municipio_ibge: "5300108",
                  op_simp_nac: "3", reg_ap_trib_sn: "1", reg_esp_trib: "0"},
      tomador: {documento: "12345678909", nome: "Cliente", email: "c@example.test"},
      servico: {c_trib_nac: "120903", nbs: "125011000", descricao: "Ingresso", municipio_prestacao_ibge: "5300108",
                informacoes_complementares: "Mesa 4"},
      valores: {valor: BigDecimal("80.00"), trib_issqn: "1", tp_ret_issqn: "1", pis_cofins: nil, p_tot_trib_sn: "6.00"},
      competencia: Date.new(2026, 12, 1), serie: "900", numero: "1", ver_aplic: "NotaApp-1",
      now: Time.new(2026, 12, 1, 12, 30, 0, "-03:00")
    }
  end

  test "evento com endereço vai em serv/atvEvento antes do infoCompl e valida nos dois leiautes" do
    {atual: nil, rtc: IBS_CBS}.each do |leiaute, ibs_cbs|
      xml = dps(EVENTO, ibs_cbs: ibs_cbs).to_xml(leiaute: leiaute)
      NfseNacional::Schema.validate_dps!(xml, leiaute: leiaute)

      serv = Nokogiri::XML(xml).at_xpath("//n:serv", NS)
      assert_equal %w[locPrest cServ atvEvento infoCompl], serv.element_children.map(&:name)
      event = serv.at_xpath("n:atvEvento", NS)
      name = (leiaute == :rtc) ? "xNome" : "desc"
      assert_equal [name, "dtIni", "dtFim", "end"], event.element_children.map(&:name)
      assert_equal "Festival de jogos de tabuleiro", event.at_xpath("n:#{name}", NS).text
      assert_equal "2026-12-05", event.at_xpath("n:dtIni", NS).text
      assert_equal "2026-12-07", event.at_xpath("n:dtFim", NS).text
      address = event.at_xpath("n:end", NS)
      assert_equal %w[CEP xLgr nro xCpl xBairro], address.element_children.map(&:name)
      assert_equal "70040010", address.at_xpath("n:CEP", NS).text
      assert_equal "Asa Sul", address.at_xpath("n:xBairro", NS).text
    end
  end

  test "evento com código da prefeitura leva id no 1.00 e idAtvEvt no rtc, e o código vence o endereço" do
    evento = EVENTO.merge(codigo: " EVT-2026-123 ")
    {atual: "id", rtc: "idAtvEvt"}.each do |leiaute, element|
      xml = dps(evento).to_xml(leiaute: leiaute)
      NfseNacional::Schema.validate_dps!(xml, leiaute: leiaute)

      event = Nokogiri::XML(xml).at_xpath("//n:atvEvento", NS)
      assert_equal element, event.element_children.last.name
      assert_equal "EVT-2026-123", event.element_children.last.text
      assert_nil event.at_xpath("n:end", NS)
    end
  end

  test "evento de um dia só e endereço sem complemento" do
    xml = dps(EVENTO.merge(fim: "2026-12-05", endereco: ENDERECO.merge(complemento: " "))).to_xml(leiaute: :rtc)
    NfseNacional::Schema.validate_dps!(xml, leiaute: :rtc)
    assert_equal %w[CEP xLgr nro xBairro], Nokogiri::XML(xml).at_xpath("//n:atvEvento/n:end", NS).element_children.map(&:name)
  end

  test "sem evento a DPS sai igual à de antes" do
    [:atual, :rtc].each do |leiaute|
      assert_nil Nokogiri::XML(dps(nil).to_xml(leiaute: leiaute)).at_xpath("//n:atvEvento", NS)
    end
  end

  test "chaves em string também valem" do
    evento = EVENTO.transform_keys(&:to_s).merge("endereco" => ENDERECO.transform_keys(&:to_s))
    xml = dps(evento).to_xml(leiaute: :rtc)
    assert_equal "70040010", Nokogiri::XML(xml).at_xpath("//n:atvEvento/n:end/n:CEP", NS).text
  end

  test "evento incompleto ou fora do XSD levanta erro claro ao criar a DPS" do
    {
      EVENTO.merge(descricao: " ") => "Informe a descrição do evento",
      EVENTO.merge(descricao: "a" * 256) => "A descrição do evento passa de 255 caracteres",
      EVENTO.merge(descricao: "Show 🎸") => "A descrição do evento tem caractere não aceito pela Sefin: Show 🎸",
      EVENTO.merge(inicio: nil) => "Data de início do evento inválida: informe AAAA-MM-DD",
      EVENTO.merge(fim: "07/12/2026") => "Data de fim do evento inválida: informe AAAA-MM-DD",
      EVENTO.merge(inicio: "1999-12-31") => "Data de início do evento inválida: informe AAAA-MM-DD",
      EVENTO.merge(fim: "2026-12-04") => "A data de fim do evento é anterior à de início",
      EVENTO.merge(codigo: "a" * 31) => "O código do evento passa de 30 caracteres",
      EVENTO.except(:endereco) => "Evento sem local: informe o código do evento na prefeitura ou o endereço com CEP, " \
        "logradouro, número e bairro",
      EVENTO.merge(endereco: ENDERECO.merge(bairro: "")) => "Evento sem local: informe o código do evento na prefeitura " \
        "ou o endereço com CEP, logradouro, número e bairro",
      EVENTO.merge(endereco: ENDERECO.merge(cep: "7004")) => "CEP do evento inválido: informe 8 dígitos",
      EVENTO.merge(endereco: ENDERECO.merge(logradouro: "a" * 256)) => "O logradouro do evento passa de 255 caracteres",
      "festival" => "Evento inválido: informe descrição, datas e código ou endereço"
    }.each do |evento, message|
      error = assert_raises(ArgumentError, evento.inspect) { dps(evento) }
      assert_equal message, error.message
    end
  end

  test "mensagens do endereço do tomador não mudaram" do
    tomador = @attributes[:tomador].merge(endereco: {municipio_ibge: "530010", cep: "70040010", logradouro: "Rua",
                                                     numero: "1", bairro: "Centro"})
    error = assert_raises(ArgumentError) { NfseNacional::Dps.new(**@attributes.merge(tomador: tomador)) }
    assert_equal "Código IBGE do município do tomador inválido: informe 7 dígitos", error.message
  end

  test "Dps.atividade_evento confere o evento sem montar a DPS, para quem emite recusar o pedido antes" do
    evento = NfseNacional::Dps.atividade_evento("descricao" => " Torneio  de\nbilhar ", "inicio" => "2026-12-05",
      "fim" => "2026-12-05", "codigo" => "", "endereco" => ENDERECO)
    assert_equal "Torneio de bilhar", evento[:descricao]
    assert_equal Date.new(2026, 12, 5), evento[:inicio]
    assert_nil evento[:codigo]
    assert_equal "70040010", evento[:endereco][:cep]

    error = assert_raises(ArgumentError) { NfseNacional::Dps.atividade_evento(EVENTO.except(:endereco)) }
    assert_match "Evento sem local", error.message
  end

  def dps(evento, **overrides)
    servico = evento ? @attributes[:servico].merge(evento: evento) : @attributes[:servico]
    NfseNacional::Dps.new(**@attributes.merge(servico: servico).merge(overrides))
  end
end
