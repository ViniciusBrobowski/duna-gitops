# duna-gitops

Estado **desejado** do Duna Cloud no Kubernetes, lido pelo Argo CD. Aqui só existem as
`Application`s e os values por ambiente: o código dos serviços e os charts próprios ficam
nos repositórios deles. Decisão registrada no
[ADR 0006](https://github.com/ViniciusBrobowski/devops-bob/blob/main/docs/adr/0006-gitops-com-argo-cd.md).

## Estrutura
```
bootstrap/                    # aplicado UMA vez, à mão: projetos e a Application raiz
  appproject.yaml             #   projeto "duna" (redis, rabbitmq, canal)
  appproject-plataforma.yaml  #   projeto da raiz (só cria Applications)
  appproject-keda.yaml        #   projeto do KEDA (recursos de cluster só do que o chart cria)
  appproject-default.yaml     #   tranca o projeto "default"
  root-homolog.yaml           #   Application raiz (app-of-apps) da homologação
apps/<ambiente>/<app>.yaml    # as Applications do Argo CD
values/<ambiente>/<app>.yaml  # o que muda por ambiente
```
Ambientes: `homolog` (Kubernetes do Docker Desktop, o notebook) agora; `prod` (a OCI) na migração (mesmas
Applications, outro destino e outros values).

| App | Fonte do chart | Observação |
|---|---|---|
| `redis` | `groundhog2k/redis` 2.5.5 | imagem fixada por digest |
| `rabbitmq` | `groundhog2k/rabbitmq` 2.3.11 | imagens fixadas por digest; usa o Secret `rabbitmq-auth` |
| `canal` | `duna-channel`, `deploy/helm/duna-channel`, **fixado por commit** | imagem do GHCR, tag atualizada pelo Image Updater |

## Recriar o ambiente do zero (homologação)
Vale para cluster novo ou Docker Desktop resetado. **Se só desligou o notebook**, nada disso
é preciso: abra o Docker Desktop, espere o Kubernetes ficar verde e confira
`kubectl -n argocd get applications` (Redis e RabbitMQ não têm persistência: os dados dos
testes somem).

**Atalho:** `bash scripts/subir-homologacao.sh` (no Git Bash) faz os cinco passos abaixo e
espera as Applications ficarem prontas. Pode rodar de novo: o que já existe é mantido e o
Secret nunca é sobrescrito. Os passos a seguir explicam o que ele faz.

Ferramentas: Docker Desktop com Kubernetes, `kubectl`, `helm` e (para o Secret) `openssl`
(vem no Git Bash). Execute **nesta ordem**:

1. **Instalar o Argo CD** (versão fixada, ver ADR 0006):
   ```bash
   helm repo add argo https://argoproj.github.io/argo-helm
   helm repo update
   helm install argocd argo/argo-cd --version 10.20.12 -n argocd --create-namespace --wait
   ```
2. **Criar o namespace e o Secret do RabbitMQ**, antes das Applications (o RabbitMQ lê este
   Secret ao subir; veja a seção Segredos):
   ```bash
   kubectl create namespace duna
   kubectl -n duna create secret generic rabbitmq-auth \
     --from-literal=user=duna \
     --from-literal=password="$(openssl rand -hex 16)" \
     --from-literal=cookie="$(openssl rand -hex 24)"
   ```
3. **Imagem do canal.** O `values/homolog/canal.yaml` aponta para o GHCR (pacote público,
   publicado pelo CI do `duna-channel`): o cluster puxa sozinho, sem build local. Se alguém
   voltar o `values` para uma imagem local (`duna-channel:dev-<commit>`), reconstrua-a no
   `duna-channel` (`git checkout <commit>` e `docker build -t duna-channel:dev-<commit> .`).
4. **Aplicar o projeto e as Applications**:
   ```bash
   kubectl apply -f bootstrap/appproject.yaml -f bootstrap/appproject-plataforma.yaml -f bootstrap/appproject-keda.yaml -f bootstrap/appproject-default.yaml
   kubectl apply -f bootstrap/root-homolog.yaml
   ```
5. **Conferir.** Em alguns minutos as três Applications devem ficar `Synced` e `Healthy`:
   ```bash
   kubectl -n argocd get applications
   kubectl -n duna get pods
   ```
As Applications têm **sincronização automática** com `prune` e `selfHeal`: o Argo CD cria
tudo sozinho. O canal pode reiniciar algumas vezes até o RabbitMQ ficar pronto (`retry` com
espera crescente); estabiliza sozinho.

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
3. Para subir uma versão do chart do canal, troque o commit em `apps/homolog/canal.yaml`
   (a Application raiz `apps-homolog` aplica a mudança, sem `kubectl apply`).
   Nunca use `--set`, `helm upgrade` ou `kubectl edit` à mão: o `selfHeal` desfaz a mudança.

## Regras do repositório
- Todas as GitHub Actions fixadas por hash de commit (verificado no CI).
- Nenhum segredo no repositório (gitleaks no CI).
- Trivy e Semgrep pela Action do [duna-security](https://github.com/ViniciusBrobowski/duna-security).
- Mudanças entram por Pull Request, com os checks obrigatórios verdes.

## Argo CD Image Updater (homologação)
Atualiza a tag da imagem do canal sozinho: observa o GHCR e **abre um PR** neste repositório
quando surge uma tag `sha-<commit>` mais nova (ADR 0007). Só no cluster de homologação;
produção nunca é atualizada automaticamente.
```bash
# 1. Secret com o token (fine-grained, SÓ este repositório; Contents e Pull requests: leitura e escrita)
kubectl -n argocd create secret generic git-creds \
  --from-literal=username=<seu-usuario-github> --from-literal=password=<token>
# 2. Instalar o Image Updater
helm install image-updater argo/argocd-image-updater --version 1.5.4 -n argocd \
  -f bootstrap/image-updater/values.yaml --wait
# 3. Dizer o que observar
kubectl apply -f bootstrap/image-updater/canal.yaml
```
O token nunca entra no Git.

### Auto-merge em homologação
O PR de tag aberto pelo Image Updater é mergeado sozinho quando os checks obrigatórios passam
(`.github/workflows/auto-merge-homologacao.yml`). Só vale para uma branch `image-updater-*`
**deste** repositório que altere apenas a linha `tag: sha-<7 hex>` de
`values/homolog/canal.yaml` (conferido por `scripts/validar-pr-imagem.sh`); qualquer outro PR
segue para revisão humana. **Produção nunca é auto-mergeada** (ADR 0007). Depende do ruleset
da `main` exigir os checks: sem ele, o auto-merge mergearia na hora.

### Application raiz (app-of-apps)
`bootstrap/root-homolog.yaml` cria sozinha as Applications de `apps/homolog/`. Por isso mudar o
commit do chart ou qualquer Application é só um PR. Decisões de segurança:
- **Projeto próprio (`plataforma`)**: a raiz só pode criar objetos `Application`, lendo só
  deste repositório; não cria Deployment, Secret nem nada de escopo de cluster.
- **Projeto `default` trancado**: sem isso, quem mergeasse em `apps/` poderia criar uma
  Application no projeto `default` (aberto) e escapar das regras do projeto `duna`.
- **`prune: false` na raiz**: apagar o arquivo de uma Application **não** a apaga do cluster
  (levaria junto o que ela criou; Redis e RabbitMQ não têm persistência). Remover um app é
  deliberado: `kubectl -n argocd delete application <nome>`.
- Os próprios projetos e a raiz continuam aplicados à mão (galinha e ovo: alguém precisa criar
  a raiz). Mudanças neles exigem `kubectl apply -f bootstrap/...`.
