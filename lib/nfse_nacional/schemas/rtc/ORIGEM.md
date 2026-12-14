# XSD do leiaute `:rtc` (NT 009, versão 1.02)

Esquemas oficiais da NFS-e Nacional, sem alterações:

- Pacote: `esquemas-xsd-v1.02-20261208.zip`, publicado em
  https://www.gov.br/nfse/pt-br/biblioteca/documentacao-tecnica/documentacao-atual
  (`https://www.gov.br/nfse/pt-br/biblioteca/documentacao-tecnica/documentacao-atual/esquemas-xsd-v1.02-20261208.zip`)
- SHA-256 do pacote: `1674752917cda3f7d7ba318c4550e2dd9a1c5af93009680f24f42616db4529e3`
- Arquivos usados: `DPS_v1.02.xsd`, `pedRegEvento_v1.02.xsd`, `tiposEventos_v1.02.xsd`, `tiposComplexos_v1.02.xsd`,
  `tiposSimples_v1.02.xsd`, `xmldsig-core-schema.xsd` (igual ao anterior).

Desde 08/12/2026 a homologação (produção restrita) só aceita `versao="1.02"`, na DPS e no pedido de evento
(`E1235 ... The value '1.01' is invalid according to its datatype 'TVerNFSe'`). Na produção, o endpoint antigo
(`/SefinNacional`, versão 1.01) e o novo (`/v2`, versão 1.02) funcionam em paralelo.

Em relação ao pacote da produção restrita de 24/11/2026 (versão 1.01, SHA-256
`1ca83c1a7929f6d5684c9a17700fe3d3a375e4ea12b7ccb832bfc369768902c0`):

- `TVerNFSe` aceita só `1.02` (antes, `1.00|1.01`).
- A chave de acesso da NFS-e troca o código numérico de 9 dígitos por série da DPS (5) + código alfanumérico aleatório
  (4): `[0-9]{9}[0-9A-Z]{14}[0-9]{22}[0-9A-Z]{4}[0-9]`. As chaves antigas, só com números, continuam válidas nos eventos.
- `infDPS` ganha o grupo opcional `emitRepres` (representante do emitente); `valores/trib` passa a ser opcional;
  `gAjusteBCLocImoveis` cai de 1000 para 10 ocorrências; no desconto de condomínio, `xTpDesconto` vem antes de
  `vDesconto`. A DPS que a gem monta não usa esses grupos e é a mesma, fora a versão.
- No pedido de evento, `verAplic` passa a ser obrigatório (a gem já manda), entra o `emitRepres` opcional e o tipo do
  `Id` vira `TSIdPedRegEvt` (mesmo tamanho: `PRE` + chave + código do evento).

Testado na homologação em 14/12/2026: DPS 1.02 autorizada (chave com letras) e cancelada com o pedido 1.02.

Para atualizar: baixe o pacote novo, substitua os arquivos, atualize este arquivo e rode `bundle exec rake test`.
