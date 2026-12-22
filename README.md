# duna-gitops

Estado **desejado** do Duna Cloud no Kubernetes, lido pelo Argo CD. Aqui só existem as
`Application`s e os values por ambiente: o código dos serviços e os charts próprios ficam
nos repositórios deles. Decisão registrada no
[ADR 0006](https://github.com/ViniciusBrobowski/devops-bob/blob/main/docs/adr/0006-gitops-com-argo-cd.md).

## Estrutura
```
bootstrap/appproject.yaml     # AppProject "duna" (aplicado uma vez, à mão)
apps/<ambiente>/<app>.yaml    # as Applications do Argo CD
values/<ambiente>/<app>.yaml  # o que muda por ambiente
```
Ambientes: `homolog` (Kubernetes do Docker Desktop, o notebook) agora; `prod` (a OCI) na migração (mesmas
Applications, outro destino e outros values).

| App | Fonte do chart | Observação |
|---|---|---|
| `redis` | `groundhog2k/redis` 2.5.5 | imagem fixada por digest |
| `rabbitmq` | `groundhog2k/rabbitmq` 2.3.11 | imagens fixadas por digest; usa o Secret `rabbitmq-auth` |
| `canal` | `duna-channel`, `deploy/helm/duna-channel`, **fixado por commit** | imagem `duna-channel:dev-<commit>` (Docker local) |

## Como subir do zero (homologação)
Com o Argo CD já instalado no namespace `argocd` e o namespace `duna` criado:
```bash
kubectl create namespace duna
kubectl apply -f bootstrap/appproject.yaml
kubectl apply -f apps/homolog/
```
As Applications têm **sincronização automática** com `prune` e `selfHeal`: ao aplicá-las, o
Argo CD cria tudo sozinho. O canal pode reiniciar algumas vezes até o RabbitMQ ficar pronto
(`retry` com espera crescente); estabiliza sozinho.

### Se já existem releases instalados com `helm install`
Remova-os antes da primeira sincronização, senão o Helm e o Argo CD disputam os mesmos
recursos. O Secret `rabbitmq-auth` não faz parte de nenhum release e permanece.
```bash
helm uninstall canal rabbitmq redis -n duna
```

## Segredos
Nada de segredo neste repositório. O Secret do RabbitMQ é criado à mão no cluster e o Argo
CD **não o gerencia** (o Vault entra numa fase seguinte, com ADR próprio):
```bash
kubectl -n duna create secret generic rabbitmq-auth \
  --from-literal=user=duna \
  --from-literal=password="$(openssl rand -hex 16)" \
  --from-literal=cookie="$(openssl rand -hex 24)"
```

## Interface do Argo CD
Sem exposição pública, só por `port-forward`:
```bash
kubectl -n argocd port-forward svc/argocd-server 8080:443
```
Abra `https://localhost:8080` (certificado autoassinado). Usuário `admin`; a senha inicial
está no Secret `argocd-initial-admin-secret` (`kubectl -n argocd get secret
argocd-initial-admin-secret -o jsonpath='{.data.password}'`, decodificar de base64).
Troque a senha e apague o Secret inicial depois do primeiro acesso.

## Como mudar algo
1. Edite o arquivo de values (ou a versão do chart na Application) e abra um PR.
2. Depois do merge, o Argo CD detecta a mudança e aplica sozinho (por padrão consulta o Git
   a cada ~3 minutos). Acompanhe na interface.
3. Para subir uma versão do chart do canal, troque o commit em `apps/homolog/canal.yaml`.
   Nunca use `--set`, `helm upgrade` ou `kubectl edit` à mão: o `selfHeal` desfaz a mudança.

## Regras do repositório
- Todas as GitHub Actions fixadas por hash de commit (verificado no CI).
- Nenhum segredo no repositório (gitleaks no CI).
- Trivy e Semgrep pela Action do [duna-security](https://github.com/ViniciusBrobowski/duna-security).
- Mudanças entram por Pull Request, com os checks obrigatórios verdes.
