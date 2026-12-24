#!/usr/bin/env bash
# Confere se um PR é uma atualização "pura" de tag de imagem em homologação.
# Sai com 0 só se: (1) o único arquivo alterado é values/homolog/canal.yaml e
# (2) as únicas linhas alteradas são "  tag: sha-<7 hex>". Qualquer outra coisa: sai com 1
# e o PR segue para revisão humana. Usado pelo workflow de auto-merge (ADR 0007).
# Uso: validar-pr-imagem.sh <numero-do-pr> [owner/repo]
set -euo pipefail
PR="${1:?uso: validar-pr-imagem.sh <pr> [owner/repo]}"
REPO_ARG=()
[[ -n "${2:-}" ]] && REPO_ARG=(--repo "$2")

arquivos="$(gh pr diff "$PR" "${REPO_ARG[@]}" --name-only)"
if [[ "$arquivos" != "values/homolog/canal.yaml" ]]; then
  echo "não é atualização pura de tag: arquivos alterados = $(echo "$arquivos" | tr '\n' ' ')" >&2
  exit 1
fi

# linhas de conteúdo alteradas (ignora os cabeçalhos +++ e ---)
alteradas="$(gh pr diff "$PR" "${REPO_ARG[@]}" | grep -E '^[+-]' | grep -vE '^(\+\+\+|---) ' || true)"
if [[ -z "$alteradas" ]]; then
  echo "PR sem alteração de conteúdo" >&2
  exit 1
fi
if echo "$alteradas" | grep -qvE '^[+-][[:space:]]+tag:[[:space:]]+sha-[0-9a-f]{7}[[:space:]]*$'; then
  echo "há linhas alteradas além de 'tag: sha-<7 hex>':" >&2
  echo "$alteradas" >&2
  exit 1
fi
echo "ok: só a tag da imagem mudou em values/homolog/canal.yaml"
