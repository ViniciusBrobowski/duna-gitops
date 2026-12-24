#!/usr/bin/env bash
# Sobe (ou completa) o ambiente de homologação no Kubernetes do Docker Desktop.
# Faz os passos do README "Recriar o ambiente do zero". Pode rodar de novo: o que já existe
# é mantido (o Secret nunca é sobrescrito).
# Requisitos: docker, kubectl, helm, openssl (no Windows, rode no Git Bash).
set -euo pipefail

ARGOCD_CHART_VERSION="10.20.12"   # ver ADR 0006
RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

for cmd in docker kubectl helm openssl; do
  command -v "$cmd" >/dev/null || { echo "erro: '$cmd' não encontrado" >&2; exit 1; }
done
kubectl get nodes >/dev/null 2>&1 || { echo "erro: cluster inacessível (Kubernetes do Docker Desktop ligado?)" >&2; exit 1; }

echo "==> 1/5 Argo CD"
if helm status argocd -n argocd >/dev/null 2>&1; then
  echo "    já instalado"
else
  helm repo add argo https://argoproj.github.io/argo-helm >/dev/null 2>&1 || true
  helm repo update argo >/dev/null
  helm install argocd argo/argo-cd --version "$ARGOCD_CHART_VERSION" \
    -n argocd --create-namespace --wait --timeout 5m >/dev/null
  echo "    instalado (chart $ARGOCD_CHART_VERSION)"
fi

echo "==> 2/5 Namespace e Secret do RabbitMQ"
kubectl get namespace duna >/dev/null 2>&1 || kubectl create namespace duna >/dev/null
if kubectl -n duna get secret rabbitmq-auth >/dev/null 2>&1; then
  echo "    Secret já existe (mantido)"
else
  # valores gerados aqui e enviados direto ao cluster; nunca são exibidos nem gravados
  kubectl -n duna create secret generic rabbitmq-auth \
    --from-literal=user=duna \
    --from-literal=password="$(openssl rand -hex 16)" \
    --from-literal=cookie="$(openssl rand -hex 24)" >/dev/null
  echo "    Secret criado"
fi

echo "==> 3/5 Imagem do canal"
REPO="$(sed -n 's/^[[:space:]]*repository:[[:space:]]*\([^[:space:]#]*\).*/\1/p' "$RAIZ/values/homolog/canal.yaml" | head -1)"
TAG="$(sed -n 's/^[[:space:]]*tag:[[:space:]]*\([^[:space:]#]*\).*/\1/p' "$RAIZ/values/homolog/canal.yaml" | head -1)"
if [[ "$REPO" == ghcr.io/* ]]; then
  echo "    vem do GHCR (público): $REPO:$TAG"
elif [[ -n "$TAG" ]] && docker image inspect "duna-channel:$TAG" >/dev/null 2>&1; then
  echo "    duna-channel:$TAG presente no Docker local"
else
  echo "    AVISO: imagem do canal ($REPO:$TAG) não encontrada; o canal ficará em ImagePullBackOff."
fi

echo "==> 4/5 Projetos e Application raiz (app-of-apps)"
kubectl apply -f "$RAIZ/bootstrap/appproject.yaml" \
              -f "$RAIZ/bootstrap/appproject-plataforma.yaml" \
              -f "$RAIZ/bootstrap/appproject-keda.yaml" \
              -f "$RAIZ/bootstrap/appproject-default.yaml" >/dev/null
# A raiz cria sozinha as Applications de apps/homolog/ (redis, rabbitmq, canal).
kubectl apply -f "$RAIZ/bootstrap/root-homolog.yaml" >/dev/null
echo "    aplicados (a raiz cuida das Applications)"

echo "==> 5/5 Aguardando Synced e Healthy (até 6 min)"
fim=$((SECONDS + 360))
while (( SECONDS < fim )); do
  saida="$(kubectl -n argocd get applications --no-headers 2>/dev/null || true)"
  total="$(echo "$saida" | grep -c . || true)"
  ok="$(echo "$saida" | awk '$2=="Synced" && $3=="Healthy"' | grep -c . || true)"
  printf '    %s/%s prontas\r' "$ok" "$total"
  if (( total >= 5 && ok == total )); then echo; echo "Pronto."; kubectl -n argocd get applications; exit 0; fi
  sleep 10
done
echo; echo "Tempo esgotado. Estado atual:" >&2
kubectl -n argocd get applications >&2
kubectl -n duna get pods >&2
exit 1
