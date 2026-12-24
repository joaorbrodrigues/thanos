# Thanos

App Salesforce para expurgo de dados: exclui registros antigos por objeto, tempo de retenção e filtros, com simulação e aprovação antes de qualquer exclusão.

## Como funciona

1. **Configurar:** escolha o objeto, a retenção em dias e os filtros, e salve a política.
2. **Simular:** o app conta os registros e mostra uma amostra. Nada é excluído.
3. **Aprovar:** um aprovador confirma a exclusão, que roda em lotes (Batch Apex). Os registros vão para a Lixeira.
4. **Automatizar (opcional):** um aprovador ativa a execução diária da política, que passa a excluir sem nova aprovação.

## Proteções

- Só é possível expurgar objetos cadastrados em `PurgeAllowedObject__mdt`, cada um com retenção mínima.
- A simulação expira após o prazo configurado.
- Em produção, quem simulou não pode aprovar.
- Alterar a regra de uma política desativa a execução diária.
- Execuções e políticas só podem ser alteradas pelo app.

## Instalação

```sh
sf project deploy start -x manifest/thanos-package.xml -o <org> --test-level RunSpecifiedTests --tests PurgeTest
sf org assign permset -n Purge_Operator -o <org>
sf org assign permset -n Purge_Approver -o <org>
```

Os registros de `customMetadata/` são um exemplo: ajuste os objetos permitidos à sua org antes de instalar. O deploy sobrescreve a configuração `PurgeSetting.Default` da org.

## Configuração

Em Setup > Custom Metadata Types:

| Tipo | Uso |
| --- | --- |
| Objeto Permitido para Expurgo | Objetos liberados e retenção mínima de cada um |
| Configuração de Expurgo | Hora da execução diária (0 a 23) e prazo para aprovação (1 a 168 horas) |

## Desenvolvimento

```sh
npm install
npm run lint
npm test
```
