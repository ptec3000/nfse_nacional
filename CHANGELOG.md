# Changelog

## 0.11.0

- `Client.new(ambiente: :producao, api: :v2, ...)` usa `https://sefin.nfse.gov.br/v2` para consultar, emitir e cancelar. O padrão é `api: :v1` (`/SefinNacional`). As duas opções usam a mesma URL na homologação. As URLs do ADN permanecem as mesmas.
- Em produção, `emitir` e `cancelar` exigem `leiaute: :rtc` (1.02) com `api: :v2` e `leiaute: :atual` (1.00) com `api: :v1`. Usar `:rtc` em produção sem `api: :v2` agora levanta `ArgumentError` antes da assinatura. Antes, a Sefin respondia `E1235`.
- Qualquer erro de conexão do sistema (`SystemCallError`, como `ECONNABORTED`) agora volta como `Result` `:error`, com o `request_xml` do envio. Antes, os que não estavam na lista eram levantados, e quem chamava podia tomar um envio de resultado incerto por um que não saiu.
- A consulta pela `/v2` em produção foi conferida em 23/12/2026. A emissão pela `/v2` ainda não foi testada na Sefin.

## 0.10.1

- A folga do `dhEmi` e do `dhEvento` passa de 5 para 60 segundos. Em 23/12/2026, parte dos servidores da Sefin de produção estava de 6 a 7 segundos atrasada e recusava a DPS com `E0008` (data de emissão posterior à do processamento).
- Perto da meia-noite, o `dhEmi` não recua para antes do dia da competência, o que a Sefin recusa com `E0015`: ele fica em 00:00:00 desse dia.
- Quem já passa `now:` recuado (o exemplo do README fazia isso) pode passar a hora real.
- Testado na homologação em 23/12/2026: o cancelamento com `dhEvento` anterior à emissão da NFS-e foi aceito, e a DPS recusada com `E0008` foi autorizada em seguida com a mesma chave de idempotência e a hora certa.

## 0.10.0

- `Client#consultar_dfe` busca documentos fiscais do contribuinte no ADN a partir do último NSU recebido. Para começar, informe zero.
- `Client#consultar_eventos_adn` consulta os eventos de uma NFS-e pela chave de acesso. O resultado pode incluir a própria nota.
- As duas consultas usam as intermediárias do certificado A1 no TLS e devolvem `AdnResult` com os documentos descompactados. O cliente rejeita lotes inválidos e limita o XML de cada documento a 5 MiB.

## 0.9.0

- **Leiaute `:rtc` na versão 1.02** (XSD oficial de 08/12/2026, `esquemas-xsd-v1.02-20261208.zip`). Desde 08/12/2026 a homologação da Sefin recusa a DPS e o pedido de evento na 1.01 com `E1235 ... The value '1.01' is invalid according to its datatype 'TVerNFSe'`. A DPS `:rtc` sai igual, só com `versao="1.02"`.
- `Client#cancelar(..., leiaute: :rtc)` e `Cancelamento.new(..., leiaute: :rtc)` mandam o pedido na versão 1.02 e o validam no XSD de eventos 1.02; `Schema.validate_cancelamento!(xml, leiaute:)` escolhe o XSD. Sem `leiaute`, o pedido continua na 1.00. Leiaute desconhecido levanta `ArgumentError`.
- A chave de acesso das NFS-e 1.02 traz letras no fim (série da DPS + código aleatório alfanumérico). Quem guarda ou valida a chave como só números precisa aceitar `[0-9A-Z]`.
- Produção: o endpoint `/SefinNacional` usado pela gem continua na versão 1.01; o `/v2` (versão 1.02) ainda não é suportado.
- No `:rtc`, o cancelamento aceita CNPJ do autor com letras (o XSD de eventos 1.02 aceita) e a chave de idempotência do pedido leva o leiaute, para não reaproveitar a resposta de um pedido 1.00 recusado; no `:atual`, a chave é a mesma de antes.
- Testado na homologação em 14/12/2026: DPS 1.02 autorizada e cancelada com o pedido 1.02.

## 0.8.0

- Atividade de evento: `servico[:evento] = {descricao:, inicio:, fim:, codigo:}` ou `{descricao:, inicio:, fim:, endereco: {cep:, logradouro:, numero:, complemento:, bairro:}}` vai em `serv/atvEvento`, depois do `comExt` e antes do `infoCompl`, nos dois leiautes (`desc`/`id` no `:atual`, `xNome`/`idAtvEvt` no `:rtc`). A Sefin exige o grupo em serviços como o 12.09.03.
- O XSD pede o código do evento na prefeitura ou o endereço; com os dois, vai o código. As datas aceitam `Date` ou `"AAAA-MM-DD"`.
- Sem local, descrição vazia ou acima de 255 caracteres, data inválida ou fim antes do início, código acima de 30 caracteres ou endereço fora do XSD levantam `ArgumentError` ao criar a DPS. Sem `servico[:evento]`, a DPS sai igual à da 0.7.0.
- `NfseNacional::Dps.atividade_evento(evento)` confere e normaliza o evento sem montar a DPS (mesmas regras e mensagens), para quem emite recusar o pedido antes de criar a nota.
- O `cMun` do evento (só para os subitens 12.13 e 17.10 com evento fora do local da prestação) ainda não é enviado.

## 0.7.0

- Informações complementares: `servico[:informacoes_complementares]` vai em `serv/infoCompl/xInfComp`, nos dois leiautes. Os espaços das pontas são tirados; vazio ou só espaços não gera o grupo. Mais de 2000 caracteres (o limite do `TSDescInfCompl`) levanta `ArgumentError` ao criar a DPS. O DANFSe da gem `danfse` já mostra o campo como "Inf. Cont.".
- Testado na homologação em 30/11/2026: DPS com `xInfComp` autorizada (a NFS-e devolve o campo) e cancelada.

## 0.6.0

- **Leiaute `:rtc` no XSD da produção restrita de 24/11/2026** (NT 009 v1.01). Desde então a homologação da Sefin recusa a DPS anterior com `E1235 ... invalid child element 'serv' ... expected: 'indDest'`.
  - `indDest` saiu do grupo `IBSCBS` e vai no `infDPS`, logo depois do `toma` (item 2.11 da NT). É obrigatório mesmo sem o grupo `IBSCBS`, então a DPS do Simples sem IBS/CBS também o leva. A gem manda sempre `0` (o destinatário é o próprio tomador).
  - O `comExt` perdeu o `vServMoeda`: no `:rtc`, `comercio_exterior[:valor_moeda]` é ignorado (o leiaute `:atual` continua mandando).
  - O `mdPrestacao` mudou de significado: 3 agora é "Movimento Temporário de Pessoas Físicas", 4 é "Consumo no Exterior" e 5 é novo ("Consumo concomitante"). Antes, 3 era "Presença Comercial no Exterior" e 4 era "Movimento Temporário". Quem manda 3 ou 4 precisa rever o código; 1 (transfronteiriço) e 2 não mudaram.
- Testado na homologação em 30/11/2026: DPS sem `IBSCBS` e com `IBSCBS` (cIndOp 030101, CST 000, cClassTrib 000001, com NBS) autorizadas e canceladas.

## 0.5.1

- `Client#consultar_dps` manda só os 42 caracteres do Id da DPS, sem o prefixo `DPS`: desde novembro de 2026 a Sefin de homologação recusa o Id com prefixo (`E2400 - Identificador mal formado`), e a de produção aceita os dois formatos. Aceita o Id com ou sem o prefixo.

## 0.5.0

- Endereço do tomador brasileiro: com CPF/CNPJ e `endereco: {municipio_ibge:, cep:, logradouro:, numero:, complemento:, bairro:}` completo, a DPS leva `toma/end` com `endNac` (`cMun`, `CEP`), `xLgr`, `nro`, `xCpl` (opcional) e `xBairro`, nos dois leiautes. Antes, só o tomador estrangeiro levava endereço.
- Sem endereço, ou com algum campo obrigatório em branco, a DPS sai igual à da 0.4.0 (sem `<end>`).
- Endereço completo fora do XSD (CEP sem 8 dígitos, município sem 7, campo acima do tamanho máximo ou com caractere fora do `TSString`, como emoji) levanta `ArgumentError` ao criar a DPS. O CEP aceita pontuação; espaços repetidos e quebras de linha viram um espaço; aspas e travessões tipográficos (`’ “ ” –`) viram os simples; chaves em string também valem.

## 0.4.0

- **Mudança de contrato:** no leiaute `:rtc`, `ibs_cbs` nil, `{}` ou com todos os valores em branco omite o grupo `IBSCBS` (o XSD 1.01 tem `minOccurs="0"`) em vez de levantar `IbsCbsNaoConfigurado`. O Ato Conjunto RFB/CGIBS nº 7/2026 só obriga o Simples Nacional a informar IBS/CBS a partir de 2027, e a homologação da Sefin aceitou em 19/11/2026 uma DPS 1.01 de ME/EPP sem o grupo. Quem precisa do grupo confere `ibs_cbs_configured?` antes de emitir: a gem não sabe quando ele é obrigatório.
- Grupo com algum valor preenchido mas sem `CST` ou `cClassTrib` (inclusive com chaves em string) continua levantando `IbsCbsNaoConfigurado`.

## 0.3.0

- Parametrização municipal do ADN com mTLS e o mesmo certificado/ambiente do `Client`: `historico_aliquotas`, `codigos_municipais` e `codigo_municipal_existe?`. Códigos com ou sem pontuação são enviados no formato `NN.NN.NN.NNN`.
- Novo valor `NfseNacional::CodigosMunicipais`, com `exige?` e `codigos`. A sondagem consulta `.000` primeiro e depois `001..ate`, reutiliza uma conexão sem novas tentativas e respeita um prazo monotônico total; falhas e resultados incompletos devolvem `nil`.
- O histórico devolve Array no 200 e `nil` no 404; demais falhas levantam `NfseNacional::Error`. As consultas auxiliares devolvem `nil` quando desconhecidas, inclusive por timeout.

## 0.2.1

- `Certificado#cnpj` lê o CNPJ alfanumérico do CN do e-CNPJ (`NOME:12ABC34501DE35`); antes só achava CNPJ numérico e a empresa com letras tinha o certificado recusado.

## 0.2.0

- CNPJ alfanumérico (IN RFB 2.229/2024) no prestador e no tomador do leiaute `:rtc`, inclusive no Id da DPS. No leiaute `:atual` (XSD 1.00, só números), `to_xml` levanta `ArgumentError`.
- Novo `NfseNacional::Documento`: `normalizar`, `cpf?`, `cnpj?`, `alfanumerico?` e `valido?` (dígitos verificadores de CPF e CNPJ, numérico ou alfanumérico).
- A DPS recusa (`ArgumentError`) documento de tomador brasileiro que não seja CPF (11 dígitos) nem CNPJ (14 posições), em qualquer leiaute, e CNPJ alfanumérico do tomador com dígito verificador inválido (CPF e CNPJ numérico continuam sem conferência de dígito).
- Cancelamento com CNPJ alfanumérico do autor levanta `ArgumentError`: o XSD de eventos 1.00 só aceita números e a gem ainda não tem o de eventos do `:rtc`.
- A normalização do documento passa a manter letras (em maiúsculas) em vez de descartá-las: DPS, `Cancelamento` e a chave de idempotência do `Client#cancelar`. CPF e CNPJ numéricos geram o mesmo XML e a mesma chave de antes.

## 0.1.3

- `cIndOp` passa a ser opcional no grupo IBS/CBS (leiaute `:rtc`): sai do XML quando vem em branco. A homologação da Sefin recusa com E0859 o `cIndOp` em operação sem tributação IBS/CBS (ex.: exportação com CST 410 / cClassTrib 410004), testado em 22/10/2026. `CST` e `cClassTrib` continuam obrigatórios.

## 0.1.2

- Leiaute `:rtc` passa a usar os XSDs oficiais da produção restrita de 20/10/2026 (NT 009), sem alterações; sai a cópia derivada (`PATCH.md`). Origem e hash em `schemas/rtc/ORIGEM.md`.
- Teste do padrão de série do leiaute `:rtc` (aceita 49999, recusa 99999).

## 0.1.1

- Teste da margem de segurança do `dhEmi` com o relógio real, trazido do script de emissão original.
- README: seção "Origem e agradecimentos".

## 0.1.0

- Primeira versão do cliente Ruby da NFS-e Nacional.
