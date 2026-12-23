# nfse_nacional

[![CI](https://github.com/ptec3000/nfse_nacional/actions/workflows/ci.yml/badge.svg)](https://github.com/ptec3000/nfse_nacional/actions/workflows/ci.yml)

**Emite, consulta e cancela NFS-e Nacional em Ruby puro, sem Rails.**

Monta a DPS, valida nos XSDs oficiais, assina com o certificado A1 e conversa com a API da Sefin Nacional. Não gera PDF; para gerar o documento a partir do XML autorizado, use a gem [`danfse`](https://github.com/ptec3000/danfse).

> 🎲 **Testada em produção.** Emite, consulta e cancela as notas fiscais da [Acervo de Jogos](https://www.acervodejogos.com.br), plataforma para aluguel de jogos de tabuleiro.

## O que ela cobre

- Leiautes `:atual` (XSD 1.00) e `:rtc` (1.02 com IBS/CBS, NT 009, com os esquemas oficiais de 08/12/2026; origem em [`ORIGEM.md`](lib/nfse_nacional/schemas/rtc/ORIGEM.md)).
- Tomador no Brasil e no exterior, inclusive comércio exterior.
- CPF e CNPJ, inclusive o CNPJ alfanumérico (no leiaute `:rtc`).
- Simples Nacional e regime normal.
- Emissão com chave de idempotência, consulta de DPS e de NFS-e e cancelamento.
- Assinatura XMLDSig com certificado A1.

## Começo rápido

Requer Ruby 3.4 ou superior. No Gemfile:

```ruby
gem "nfse_nacional", github: "ptec3000/nfse_nacional", tag: "v0.10.0"
```

Depois, `bundle install` e:

```ruby
require "date"
require "nfse_nacional"

certificado = NfseNacional::Certificado.new(
  pfx: File.binread("certificado.pfx"), senha: ENV["SENHA"]
)

dps = NfseNacional::Dps.new(
  ambiente: :homologacao,
  prestador: {cnpj: "12345678000195", municipio_ibge: "3106200", op_simp_nac: "3", reg_ap_trib_sn: "1", reg_esp_trib: "0"},
  tomador: {documento: "12345678909", nome: "Cliente Exemplo", email: "cliente@example.com"},
  servico: {c_trib_nac: "010501", municipio_prestacao_ibge: "3106200", descricao: "Serviço de exemplo", nbs: "111032200"},
  valores: {valor: "100.00", trib_issqn: "1", tp_ret_issqn: "1", pis_cofins: nil},
  competencia: Date.new(2026, 10, 20), serie: "900", numero: "1",
  ver_aplic: "MeuApp-1"
)
# Opcional: servico[:informacoes_complementares] (até 2000 caracteres) vai em serv/infoCompl/xInfComp.
# Opcional: servico[:evento] = {descricao:, inicio: "2026-12-05", fim: "2026-12-07", codigo: "..."} (ou endereco: {cep:,
# logradouro:, numero:, complemento:, bairro:} no lugar do código) vai em serv/atvEvento; serviços como o 12.09.03 o exigem.

client = NfseNacional::Client.new(
  certificado: certificado, ambiente: :homologacao, ver_aplic: "MeuApp-1"
)
result = client.emitir(dps, idempotency_key: dps.id)

case result.status
when :issued
  File.write("nota.xml", result.nfse_xml)
  puts result.access_key
when :rejected
  warn result.errors.join("; ") # corrija os dados antes de emitir de novo
when :error
  warn result.errors.join("; ") # tente depois, com a mesma chave de idempotência
end
```

Guarde a DPS e a chave de idempotência para reutilizá-las nas novas tentativas. Para IBS/CBS, passe `ibs_cbs: {c_ind_op: "030101", cst: "000", c_class_trib: "000001"}` à DPS e `leiaute: :rtc` a `emitir`. Sem `ibs_cbs` (ou com todos os valores em branco), a DPS `:rtc` sai sem o grupo `IBSCBS`: decida no seu sistema quando ele é obrigatório (o Simples Nacional, a partir de 2027). Use dados e certificado próprios ao integrar; os valores acima são exemplos de homologação.

Em produção, use `api: :v2` para acessar `https://sefin.nfse.gov.br/v2` e `leiaute: :rtc` para emitir ou cancelar. Monte a DPS com `ambiente: :producao` para esse cliente.

```ruby
client = NfseNacional::Client.new(certificado: certificado, ambiente: :producao, api: :v2)
result = client.emitir(dps, idempotency_key: dps.id, leiaute: :rtc)
```

O padrão `api: :v1` usa `/SefinNacional` e exige `leiaute: :atual` (1.00) em produção. Emissão e cancelamento levantam `ArgumentError` se o leiaute for incompatível com a API de produção. Na homologação, as duas opções usam a mesma URL e a Sefin decide quais leiautes aceita. As URLs do ADN permanecem as mesmas.

## Consultar e cancelar

Com o mesmo `client`:

```ruby
consulta = client.consultar_dps(dps.id)

case consulta.status
when :issued
  chave = consulta.access_key
  nota = client.consultar_nfse(chave)
  case nota.status
  when :issued
    File.write("nota.xml", nota.nfse_xml)
    # Com a gem danfse instalada e require "danfse":
    # File.binwrite("nota.pdf", Danfse.render(nota.nfse_xml))
  when :not_found
    warn "NFS-e não encontrada. Confira a chave."
  when :rejected
    warn "A Sefin recusou a consulta. Isso não prova que a nota não existe; investigue e tente de novo depois."
  when :error
    warn "Falha de rede ou da Sefin. Tente de novo."
  end

  # Na homologação, o pedido precisa do leiaute :rtc (versão 1.02) desde 08/12/2026.
  cancelamento = client.cancelar(
    chave, cnpj_autor: "12345678000195",
    motivo: "Erro na emissão da nota de teste", leiaute: :rtc
  )
  warn cancelamento.errors.join("; ") unless cancelamento.status == :issued
when :not_found
  warn "A DPS/NFS-e não existe. Confira o identificador."
when :rejected
  warn "A Sefin recusou a consulta. Isso não prova que a nota não existe; investigue e tente de novo depois."
when :error
  warn "Falha de rede ou da Sefin. Tente de novo."
end
```

`consultar_nfse` devolve um resultado com `nfse_xml`, o XML autorizado que pode ser entregue à [`danfse`](https://github.com/ptec3000/danfse). Confira o `status` de cada operação antes de usar o XML ou a chave de acesso.

## Distribuição ADN para contribuintes

O mesmo cliente usa o A1 na conexão TLS mútua com a API de contribuintes do ADN. Em `:homologacao`, a base é `https://adn.producaorestrita.nfse.gov.br/contribuintes`; em `:producao`, `https://adn.nfse.gov.br/contribuintes`.

```ruby
lote = client.consultar_dfe(0)
if lote.status == :documents_found
  lote.documentos.each do |documento|
    puts "#{documento.nsu}: #{documento.tipo_documento}"
  end
end

nota = lote.documentos.find { |documento| documento.tipo_documento == "NFSE" }
eventos = client.consultar_eventos_adn(nota.chave_acesso) if nota
```

Na homologação, a consulta por eventos também pode devolver a própria NFS-e no `LoteDFe`, mesmo sem nenhum item de tipo `EVENTO`. Filtre `tipo_documento` quando precisar somente de eventos.

`consultar_dfe(nsu, lote: true, cnpj_consulta: nil)` aceita NSU inteiro não negativo. O CNPJ é opcional e deve ter 14 caracteres. O ADN valida os dígitos e a autorização por CNPJ base ou procuração. Sem CNPJ, a consulta usa o titular do certificado. O NSU informado fica fora da resposta. Use zero na primeira consulta. Com `lote: false` o ADN devolve até um documento e com `true` pode devolver vários. Guarde o maior NSU recebido depois de processar o lote inteiro. A gem não consulta páginas automaticamente nem repete requisições.

Ambos os métodos devolvem `NfseNacional::AdnResult`: `status` (`:documents_found`, `:no_documents`, `:rejected`, `:error`), `documentos`, `tipo_consulta`, `alertas`, `errors`, `http_status` e `body`. Cada documento expõe `nsu`, `chave_acesso`, `tipo_documento`, `tipo_evento`, `xml` (GZip/base64 já decodificado) e `data_hora_geracao`. O corpo original permite conferir campos novos do ADN. A gem valida o XML com parser estrito sem acesso à rede e limita cada documento descompactado a 5 MiB; lote inválido retorna `:error` sem documentos parciais. `retryable?` é verdadeiro para `:error`, inclusive HTTP 429, 408, 5xx, falha de rede ou resposta malformada.

O ADN pode responder 200 com `NENHUM_DOCUMENTO_LOCALIZADO` ou 404 com E2220/E2230/E2240: ambos viram `:no_documents`. Um 404 E2241 indica falta de autorização e vira `:rejected`. Não trate qualquer 404 como ausência de documento. A `TipoConsulta` da versão 1.1 pode ser `InscricaoCertificado`, `CnpjBase` ou `Procuracao`.

Referências: [manual oficial ADN contribuintes v1.1](https://www.gov.br/nfse/pt-br/biblioteca/documentacao-tecnica/documentacao-atual/manual-contribuintes-api-adn-snnfse-v1-1-20261103.pdf/@@download/file) e [Swagger de produção restrita](https://adn.producaorestrita.nfse.gov.br/contribuintes/docs/index.html).

## Código municipal (cTribMun)

O mesmo `client` consulta a parametrização municipal do ADN com o certificado A1 e o ambiente configurados:

```ruby
municipais = client.codigos_municipais(municipio_ibge: "3106200", c_trib_nac: "171101")
if municipais
  puts municipais.exige?  # => true; false se o serviço .000 existe
  puts municipais.codigos # => ["001", ...]; [] quando não exige cTribMun
end

existe = client.codigo_municipal_existe?(
  municipio_ibge: "3106200", c_trib_nac: "171101", c_trib_mun: "099"
) # => true (200), false (404) ou nil (desconhecido)

aliquotas = client.historico_aliquotas(
  municipio_ibge: "3106200", codigo_servico: "17.11.01.001"
) # => [{"Incidencia" => "SIM", "Aliq" => 5.0, "DtIni" => "...", "DtFim" => nil}, ...]
```

`codigos_municipais(municipio_ibge:, c_trib_nac:, ate: 10, prazo: 8)` devolve `NfseNacional::CodigosMunicipais` (com `exige?` e `codigos`) ou `nil` quando não é possível determinar. Primeiro consulta `.000`; se existir, dispensa o código municipal. Caso contrário, sonda de `001` até `ate` em ordem (`ate` deve ser inteiro entre 1 e 999). Todos os 404, falha de rede, HTTP inesperado ou prazo esgotado devolvem `nil`, sem lista parcial. A sondagem usa uma conexão, sem novas tentativas, com prazo monotônico total de `prazo` segundos e limite de até 3 segundos por operação. Respostas que chegam depois do prazo são descartadas.

A lista sondada **não é um catálogo completo**. Para conferir um código fora dela, use `codigo_municipal_existe?(municipio_ibge:, c_trib_nac:, c_trib_mun:, prazo: 8)`, que aplica os mesmos limites. Só o 404 do código exato permite considerá-lo inexistente. `nil` significa desconhecido; cabe ao app decidir como seguir. Essas duas consultas auxiliares também devolvem `nil` para entradas inválidas e não mantêm cache.

`historico_aliquotas(municipio_ibge:, codigo_servico:)` devolve o Array de alíquotas daquele código (inclusive `[]`) ou `nil` no 404. Outros HTTPs, falhas de comunicação e respostas inválidas levantam `NfseNacional::Error`, sem detalhes do certificado; entradas inválidas levantam `ArgumentError`. Essa consulta usa `open_timeout` e `read_timeout` do cliente. Diferente das operações fiscais, não devolve `Result`.

O município deve ter sete dígitos. O código nacional aceita `171101` ou `17.11.01`; o código completo do histórico aceita `171101001` ou `17.11.01.001`. O código municipal exato deve ter três dígitos (`"001"`). As requisições do histórico sempre enviam o código pontuado. O ambiente `:producao` usa `https://adn.nfse.gov.br`; `:homologacao`, `https://adn.producaorestrita.nfse.gov.br`.

## Resultado e novas tentativas

| `status` | Quando acontece | O que fazer |
| --- | --- | --- |
| `:issued` | Nota emitida, consulta achou a DPS/NFS-e, ou evento registrado. | Guarde a chave de acesso e o XML retornado (`nfse_xml` ou `event_xml`). |
| `:rejected` em emissão ou cancelamento | A Sefin recusou o conteúdo (ex.: E1235). | Corrija os dados; repetir o mesmo XML não resolve. |
| `:rejected` em consulta | A Sefin recusou a consulta (ex.: 403 E2403). | Isso **não prova** que a nota não existe: investigue o erro e deixe o usuário tentar de novo depois. |
| `:error` | Rede, 5xx, 408 ou 429. | Tente de novo; na emissão, use a mesma chave de idempotência. |
| `:not_found` | Só em consulta: a DPS/NFS-e não existe. | Confira o identificador consultado antes de decidir o próximo passo. |

`retryable?` é verdadeiro só para `:error`. O resultado também expõe `errors`, `http_status`, `body` e `request_xml` para diagnóstico.

## `ver_aplic`

Informe o nome do seu app, com até 20 caracteres, em `Dps.new` e `Client.new`. O padrão é `"nfse_nacional"`; valores maiores geram `ArgumentError`. A DPS usa esse valor na emissão e o cliente o usa no pedido de cancelamento.

## Endereço do tomador no Brasil

O tomador com CPF ou CNPJ pode levar o endereço, que sai em `toma/end/endNac`:

```ruby
tomador: {
  documento: "12345678909", nome: "Cliente Exemplo", email: "cliente@example.com",
  endereco: {municipio_ibge: "3106200", cep: "30130-010", logradouro: "Avenida Afonso Pena",
             numero: "1500", complemento: "Sala 2", bairro: "Centro"}
}
```

Município (código IBGE, 7 dígitos), CEP (8 dígitos, com ou sem pontuação), logradouro, número (use `"S/N"` quando não houver) e bairro são obrigatórios; o complemento é opcional. Com algum deles em branco, a DPS sai sem endereço, como antes. Completo mas fora do XSD (CEP ou município no formato errado, logradouro acima de 255 caracteres, número ou bairro acima de 60, complemento acima de 156, ou caractere que a Sefin não aceita, como emoji), `Dps.new` levanta `ArgumentError`. Aspas e travessões tipográficos (`’ “ ” –`) são trocados pelos simples. O tomador estrangeiro continua com `endereco: {pais:, codigo_postal:, cidade:, estado:, ...}`.

## CPF e CNPJ (inclusive alfanumérico)

A DPS aceita o documento com ou sem pontuação, em maiúsculas ou minúsculas, e envia só `[0-9A-Z]`. O CNPJ alfanumérico (IN RFB 2.229/2024: 12 posições `[0-9A-Z]` e 2 dígitos verificadores numéricos) vale para o prestador e para o tomador, mas só no leiaute `:rtc`: o XSD 1.00 aceita apenas números, e `to_xml(leiaute: :atual)` levanta `ArgumentError` ("CNPJ alfanumérico só é aceito no leiaute :rtc"). Documento de tomador que não seja CPF nem CNPJ é recusado, e o CNPJ alfanumérico do tomador precisa ter dígito verificador válido. O cancelamento ainda não aceita CNPJ alfanumérico do autor: o XSD de eventos 1.00 só admite números.

A DPS não confere os dígitos verificadores. Para isso, use `NfseNacional::Documento` antes de montá-la:

```ruby
NfseNacional::Documento.normalizar("12.abc.345/01de-35") # => "12ABC34501DE35"
NfseNacional::Documento.cnpj?("12.ABC.345/01DE-35")       # => true
NfseNacional::Documento.alfanumerico?("12ABC34501DE35")   # => true
NfseNacional::Documento.valido?("12.ABC.345/01DE-35")     # => true
NfseNacional::Documento.valido?("111.111.111-11")         # => false
```

## Quando a Sefin muda o leiaute

O leiaute `:rtc` acompanha a versão 1.02 com IBS/CBS da reforma tributária (NT 009). Os XSDs oficiais são os publicados em 08/12/2026. A origem e o hash do pacote estão em [`schemas/rtc/ORIGEM.md`](lib/nfse_nacional/schemas/rtc/ORIGEM.md). Desde 08/12/2026 a homologação só aceita a versão 1.02. Em produção, use `api: :v2` para acessar o endpoint `/v2` com esse leiaute. Para cancelar uma nota na homologação ou na produção com `api: :v2`, passe `leiaute: :rtc` a `cancelar` para gerar o pedido na versão 1.02.

Para atualizar: acrescente uma fixture com XML que a Sefin aceitou, sem dados reais de pessoas, e um teste que cubra o caso. Publique uma versão nova da gem com o ajuste e os apps passam a usar a nova tag. Assim cada app escolhe quando adotar a mudança.

## Contribuindo

```sh
bundle install
bundle exec rake test
bundle exec standardrb # estilo; não obrigatório na CI
```

Envie mudanças por pull request com versão nova: atualize o `CHANGELOG.md` e `NfseNacional::VERSION`. Inclua testes que reproduzam a mudança. Nunca coloque certificado real nem dados reais de pessoas no repositório.

## Origem e agradecimentos

A base desta gem veio do script de emissão de NFS-e escrito por **Weverson Ferreira do Santos** ([@negowfs](https://github.com/negowfs)): a montagem e a numeração da DPS, o formato do Id, a margem de segurança do `dhEmi`, a assinatura XMLDSig no perfil que a Sefin aceita em produção, o envio compactado em gzip/base64, a chave de idempotência e o primeiro conjunto de XSDs. Obrigado, Nego!

## Licenças

O código é [MIT](LICENSE). Os XSDs são publicados pela Receita Federal/Sefin Nacional; a origem está em [`lib/nfse_nacional/schemas/README.md`](lib/nfse_nacional/schemas/README.md).
