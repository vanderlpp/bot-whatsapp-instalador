#!/usr/bin/env bash
# Instalador do bot de atendimento por WhatsApp: OpenWA oficial + bot + painel web, em Docker,
# com Chatwoot (atendimento humano), Easy!Appointments (agenda) e Caddy (HTTPS) opcionais.
# Público e sem segredos. Ubuntu 22.04+ ou Debian 12+, amd64 ou arm64.
#
#   Instalar:         curl -fsSL <endereço>/install.sh | sudo bash                          (última versão)
#   Instalar outra:   curl -fsSL <endereço>/install.sh | sudo bash -s -- --versao 1.0.0
#   Atualizar:        sudo bash /opt/bot-<nome>/install.sh --atualizar --versao 1.1.0
#   Voltar:           sudo bash /opt/bot-<nome>/install.sh --voltar
#   Backup:           sudo bash /opt/bot-<nome>/install.sh --backup
#   Diagnóstico:      sudo bash /opt/bot-<nome>/install.sh --diagnostico
#   Conectar (QR):    sudo bash /opt/bot-<nome>/install.sh --conectar
#   Chave do OpenWA:  sudo bash /opt/bot-<nome>/install.sh --mostrar-chave
#   Estado:           sudo bash /opt/bot-<nome>/install.sh --estado
#
# Todas as perguntas vêm antes de instalar e ficam em respostas.env. Se uma etapa falhar, rodar de novo
# retoma de onde parou, sem perguntar de novo. As perguntas leem de /dev/tty (funciona com curl | bash).
set -Eeuo pipefail
umask 077

INSTALADOR_VERSAO=2
IMAGEM_BOT="ghcr.io/vanderlpp/bot-whatsapp"
OPENWA_VERSAO_PADRAO="0.32.1"   # só para a pré-checagem; a versão usada vem do versoes.env da imagem
# última versão liberada, lida na instalação nova sem --versao (arquivo versao.txt do repositório do instalador)
URL_ULTIMA_VERSAO="${BOT_URL_VERSAO:-https://raw.githubusercontent.com/vanderlpp/bot-whatsapp-instalador/main/versao.txt}"
BOT_UID=10001   # dono de data/ no servidor; não é usuário de pessoa
BOT_GID=10001
LISTEN_PORT=8090
NTP_BR="a.ntp.br b.ntp.br c.ntp.br"

# ------------------------------------------------------------------ saída
# Acentos: o console do Linux (tela da VM) e terminais sem UTF-8 mostram "Ã¡" no lugar de "á". Nem o idioma nem o
# TERM dizem isso com certeza, então o instalador pergunta ao próprio terminal: escreve um "é" e pede a posição do
# cursor (ESC [ 6 n). Se o cursor andou 1 coluna, o terminal entende UTF-8 e a saída leva acentos; se andou 2, ou se
# o terminal não responde, a saída vai sem acentos. Sem terminal (saída redirecionada), vale o idioma do sistema.
# Forçar: BOT_ACENTOS=sim ou BOT_ACENTOS=nao, ou as opções --com-acentos / --sem-acentos.
SEM_ACENTO=0
sonda_utf8() { # 0 = o terminal entende UTF-8; 1 = não entende; 2 = não deu para saber
  local ant resp="" col
  [ -r /dev/tty ] && [ -w /dev/tty ] || return 2
  ant="$(stty -g </dev/tty 2>/dev/null)" || return 2
  stty -echo -icanon </dev/tty 2>/dev/null || return 2
  printf '\r\xc3\xa9\033[6n' >/dev/tty 2>/dev/null || true
  IFS= read -rs -t 2 -d R resp </dev/tty 2>/dev/null || true
  stty "$ant" </dev/tty 2>/dev/null || true
  printf '\r\033[K' >/dev/tty 2>/dev/null || true
  col="${resp##*;}"
  case "$col" in 2) return 0 ;; 3) return 1 ;; *) return 2 ;; esac
}
decide_acentos() {
  case "${BOT_ACENTOS:-}" in sim) SEM_ACENTO=0; return 0 ;; nao) SEM_ACENTO=1; return 0 ;; esac
  local r=2 cm
  if [ -t 2 ]; then
    if sonda_utf8; then r=0; else r=$?; fi
    [ "$r" = 0 ] && SEM_ACENTO=0 || SEM_ACENTO=1
  else
    cm="$(locale charmap 2>/dev/null || true)"
    case "${cm^^}" in UTF-8|UTF8) SEM_ACENTO=0 ;; *) SEM_ACENTO=1 ;; esac
  fi
  return 0
}
SA_SED='s/á\|à\|â\|ã\|ä/a/g;s/Á\|À\|Â\|Ã\|Ä/A/g;s/é\|è\|ê\|ë/e/g;s/É\|È\|Ê\|Ë/E/g;s/í\|ì\|î\|ï/i/g;s/Í\|Ì\|Î\|Ï/I/g;s/ó\|ò\|ô\|õ\|ö/o/g;s/Ó\|Ò\|Ô\|Õ\|Ö/O/g;s/ú\|ù\|û\|ü/u/g;s/Ú\|Ù\|Û\|Ü/U/g;s/ç/c/g;s/Ç/C/g;s/ñ/n/g;s/Ñ/N/g;s/º/o/g;s/ª/a/g'
sa() { if [ "$SEM_ACENTO" = 1 ]; then printf '%s' "$1" | LC_ALL=C sed "$SA_SED"; else printf '%s' "$1"; fi; }   # texto
sa_filtro() { if [ "$SEM_ACENTO" = 1 ]; then LC_ALL=C sed "$SA_SED"; else cat; fi; }                           # entrada padrão
limpa_entrada() { # resposta digitada: aplica Backspace (^H e DEL) e tira CR, ESC e sequências de teclas
  printf '%s' "$1" | LC_ALL=C sed -E ':a; s/[^\x08\x7f][\x08\x7f]//; ta; s/\x1b\[[0-9;?]*[A-Za-z~]//g; s/\x1b[()][0-9A-Za-z]//g' | LC_ALL=C tr -d '\000-\037\177'
}
# Lê uma linha do terminal para RESPOSTA. Usa o readline (read -e), que apaga com Backspace tanto ^H quanto DEL e
# aceita setas; o "read" simples deixava o byte do Backspace na resposta (o teclado manda ^H, o terminal espera DEL).
leitura() { # leitura "prompt" [secreta]
  local r="" opts=(-e -r)
  if [ "${2:-}" = secreta ]; then opts+=(-s); fi
  IFS= read "${opts[@]}" -p "$1" r <"$TTY" 2>"$TTY" || true
  RESPOSTA="$(limpa_entrada "$r")"
}
decide_acentos
if [ -t 2 ]; then C_OK=$'\e[32m'; C_AV=$'\e[33m'; C_ER=$'\e[31m'; C_T=$'\e[1m'; C_0=$'\e[0m'; else C_OK=; C_AV=; C_ER=; C_T=; C_0=; fi
titulo() { printf '\n%s== %s%s\n' "$C_T" "$(sa "$*")" "$C_0" >&2; }
info()   { printf '   %s\n' "$(sa "$*")" >&2; }
ok()     { printf '%s ok%s %s\n' "$C_OK" "$C_0" "$(sa "$*")" >&2; }
aviso()  { printf '%s aviso:%s %s\n' "$C_AV" "$C_0" "$(sa "$*")" >&2; }
erro()   { printf '%s erro:%s %s\n' "$C_ER" "$C_0" "$(sa "$*")" >&2; exit 1; }
trap 'printf "%s erro:%s falhou na linha %s: %s\n" "$C_ER" "$C_0" "$LINENO" "$BASH_COMMAND" >&2' ERR

ajuda() {
  sa_filtro >&2 <<'EOF'
Uso: install.sh [ação] [opções]

Ações (sem ação = instalação nova, ou retomada de uma instalação que parou no meio):
  --atualizar            troca a versão do pacote; faz backup antes e guarda a versão anterior
  --voltar               volta para a versão anterior E restaura o backup feito pelo último --atualizar
  --backup               cópia da instalação em backups/ (para os serviços por alguns segundos)
  --desinstalar          para e apaga a instalação; pede a licença e a confirmação APAGAR; backup em /var/backups
  --diagnostico          gera um arquivo com serviços, healthchecks e logs, sem segredos e com telefones mascarados
  --conectar             mostra o QR Code (ou o código de pareamento) para ligar o WhatsApp
  --mostrar-chave        mostra a chave de administrador do OpenWA
  --estado               mostra os serviços e o status da sessão do WhatsApp

Opções:
  --versao X             versão do pacote, ex.: 1.0.0 (sem ela, a instalação nova usa a última
                         liberada; no --atualizar é obrigatória)
  --openwa-versao Y      força outra versão do OpenWA (normalmente vem fixa com o pacote)
  --pasta DIR            pasta da instalação (padrão: a pasta deste script, ou /opt/bot-<nome>)
  --token-arquivo F      lê o token do GHCR de um arquivo (no lugar de perguntar)
  --sem-login            não faz login no GHCR (a imagem já está no Docker desta máquina)
  --sem-parar            no --backup, copia sem parar os serviços
  --nao-mostrar-segredos não mostra senhas nem chaves no fim
  --sem-acentos          escreve sem acentos (padrão quando o terminal não prova que entende UTF-8)
  --com-acentos          escreve com acentos mesmo assim (só se o terminal for UTF-8)
  -y, --sim             não pergunta: usa as variáveis abaixo (e os padrões)
  -h, --ajuda            esta ajuda

Variáveis para instalar sem perguntas (com -y):
  BOT_NOME, BOT_PASTA, BOT_PAINEL_PORTA, BOT_ACESSO (local|dominio|servidor), BOT_LAN_IP, BOT_LAN_REDE,
  BOT_DOMINIO, BOT_MOTOR (baileys|whatsapp-web.js), BOT_TZ, BOT_NUMERO_TESTE, BOT_AVISOS, BOT_MARCA,
  BOT_CHATWOOT (sim|nao), BOT_CW_DOMINIO, BOT_CW_NOME, BOT_CW_EMAIL, BOT_CW_AGENTES ("Nome <email>; ..."),
  BOT_AGENDA (sim|nao), BOT_AG_DOMINIO, BOT_AG_SERVICO, BOT_AG_DURACAO, BOT_AG_ATENDENTE, BOT_AG_EMAIL,
  BOT_AG_DIAS (seg-sex|seg-sab), BOT_AG_HORARIO (09:00-18:00), BOT_AG_PAUSA (12:00-13:00 ou vazio),
  BOT_SMTP_HOST (vazio = sem e-mail), BOT_SMTP_PORTA, BOT_SMTP_SEG (starttls|ssl|none), BOT_SMTP_USUARIO,
  BOT_SMTP_SENHA, BOT_SMTP_REMETENTE, BOT_ADMIN_EMAIL, BOT_LI_AVISO (sim), BOT_RELOGIO (sim|nao),
  BOT_GHCR_USUARIO, BOT_CONECTAR (qr|codigo|depois), BOT_TESTE_WHATSAPP (sim|nao)
EOF
}

# ------------------------------------------------------------------ argumentos
ACAO=instalar; VERSAO=""; OPENWA_FORCA=""; PASTA_ARG=""; TOKEN_ARQ=""; SEM_LOGIN=0; SEM_PARAR=0
SEM_SEGREDOS=0; SIM=0
while [ $# -gt 0 ]; do
  case "$1" in
    --atualizar) ACAO=atualizar ;;
    --voltar) ACAO=voltar ;;
    --backup) ACAO=backup ;;
    --desinstalar) ACAO=desinstalar ;;
    --diagnostico) ACAO=diagnostico ;;
    --conectar) ACAO=conectar ;;
    --mostrar-chave) ACAO=chave ;;
    --estado) ACAO=estado ;;
    --versao) VERSAO="${2:-}"; shift ;;
    --versao=*) VERSAO="${1#*=}" ;;
    --openwa-versao) OPENWA_FORCA="${2:-}"; shift ;;
    --openwa-versao=*) OPENWA_FORCA="${1#*=}" ;;
    --pasta) PASTA_ARG="${2:-}"; shift ;;
    --pasta=*) PASTA_ARG="${1#*=}" ;;
    --token-arquivo) TOKEN_ARQ="${2:-}"; shift ;;
    --sem-login) SEM_LOGIN=1 ;;
    --sem-parar) SEM_PARAR=1 ;;
    --sem-acentos) BOT_ACENTOS=nao; decide_acentos ;;
    --com-acentos) BOT_ACENTOS=sim; decide_acentos ;;
    --nao-mostrar-segredos) SEM_SEGREDOS=1 ;;
    -y|--sim) SIM=1 ;;
    -h|--ajuda|--help) ajuda; exit 0 ;;
    *) ajuda; erro "opção desconhecida: $1" ;;
  esac
  shift
done
VERSAO="${VERSAO#v}"; OPENWA_FORCA="${OPENWA_FORCA#v}"
valida_versao() { [[ "$1" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?([.-][A-Za-z0-9.-]+)?$|^main$|^sha-[0-9a-f]{7}$ ]]; }

# ------------------------------------------------------------------ perguntas (de /dev/tty)
TTY=""
if [ -r /dev/tty ] && [ -w /dev/tty ] && { : </dev/tty; } 2>/dev/null; then TTY=/dev/tty; fi
SAIDA_TTY="${TTY:-/dev/stderr}"

pergunta() { # pergunta VAR "texto" "padrão"   (variável já preenchida = não pergunta)
  local var="$1" texto="$2" padrao="${3:-}" resp
  if [ -n "${!var:-}" ]; then return 0; fi
  if [ "$SIM" = 1 ] || [ -z "$TTY" ]; then
    [ -n "$padrao" ] || [ "${PODE_VAZIO:-0}" = 1 ] || erro "falta $var (sem terminal para perguntar; use a variável $var)"
    printf -v "$var" '%s' "$padrao"; return 0
  fi
  if [ -n "$padrao" ]; then leitura "$(sa "$texto") [$(sa "$padrao")]: "; else leitura "$(sa "$texto"): "; fi
  resp="$RESPOSTA"
  printf -v "$var" '%s' "${resp:-$padrao}"
}
pergunta_vazio() { PODE_VAZIO=1 pergunta "$@"; }
pergunta_secreta() { # pergunta_secreta VAR "texto"
  local var="$1" texto="$2"
  if [ -n "${!var:-}" ]; then return 0; fi
  [ -n "$TTY" ] || erro "sem terminal para pedir: $texto"
  leitura "$(sa "$texto"): " secreta
  printf '\n' >"$TTY"
  printf -v "$var" '%s' "$RESPOSTA"
}
confirma() { # confirma "texto" [padrão s|n]
  local r padrao="${2:-s}"
  if [ "$SIM" = 1 ] || [ -z "$TTY" ]; then [ "$padrao" = s ]; return; fi
  if [ "$padrao" = s ]; then leitura "$(sa "$1") [S/n]: "; else leitura "$(sa "$1") [s/N]: "; fi
  r="$RESPOSTA"
  if [ "$padrao" = s ]; then [[ ! "$r" =~ ^[nN] ]]; else [[ "$r" =~ ^[sSyY] ]]; fi
}
pergunta_valida() { # pergunta_valida VAR "texto" "padrão" "regex" "mensagem": pergunta de novo até a resposta servir
  local var="$1" texto="$2" padrao="$3" re="$4" msg="$5"
  while :; do
    pergunta "$var" "$texto" "$padrao"
    [[ "${!var}" =~ $re ]] && return 0
    if [ "$SIM" = 1 ] || [ -z "$TTY" ]; then erro "$msg: ${!var}"; fi
    aviso "$msg: ${!var}"; printf -v "$var" '%s' ""
  done
}
sim_nao() { case "${1,,}" in s|sim|y|yes|1) echo sim ;; *) echo nao ;; esac; }

# ------------------------------------------------------------------ utilidades
precisa_root() { [ "${EUID:-$(id -u)}" -eq 0 ] || erro "rode como root (sudo)."; }
porta_livre() { ! ss -Hltn "sport = :$1" 2>/dev/null | grep -q .; }
porta_livre_de() { local p="$1"; while ! porta_livre "$p" || [[ " ${PORTAS_USADAS:-} " == *" $p "* ]]; do p=$((p + 1)); done; PORTAS_USADAS="${PORTAS_USADAS:-} $p"; echo "$p"; }
aleatorio() { openssl rand -hex "$1"; }
senha_forte() { printf '%s%s' "$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-16)" 'Aa1!'; }
grava_arquivo() { # grava_arquivo caminho modo dono < conteúdo (escrita atômica)
  local dst="$1" modo="$2" dono="$3" tmp
  tmp="$(mktemp "$(dirname "$dst")/.tmp.XXXXXX")"
  cat >"$tmp"
  chmod "$modo" "$tmp"; chown "$dono" "$tmp"
  mv -f "$tmp" "$dst"
}
env_get() { # env_get CHAVE (do .env da pasta)
  local v
  v="$(grep -E "^$1=" "$PASTA/.env" 2>/dev/null | tail -n1 | cut -d= -f2-)" || true
  printf '%s' "$v"
}
env_set() { # env_set CHAVE valor (troca ou acrescenta no .env)
  local k="$1" v="$2" tmp
  tmp="$(mktemp "$PASTA/.env.XXXXXX")"
  if grep -qE "^$k=" "$PASTA/.env"; then
    awk -v k="$k" -v v="$v" 'BEGIN{FS=OFS="="} $1==k{print k"="v; next} {print}' "$PASTA/.env" >"$tmp"
  else
    cat "$PASTA/.env" >"$tmp"; printf '%s=%s\n' "$k" "$v" >>"$tmp"
  fi
  chmod 600 "$tmp"; mv -f "$tmp" "$PASTA/.env"
}
aplica_versoes() { # copia deploy/versoes.env (da imagem) para o .env
  local arq="$PASTA/versoes.env" k v
  [ -f "$arq" ] || { aviso "versoes.env ausente; mantendo as versões atuais"; return 0; }
  while IFS='=' read -r k v; do
    [[ "$k" =~ ^[A-Z0-9_]+$ ]] || continue
    if [ "$k" = OPENWA_VERSAO ] && [ -n "$OPENWA_FORCA" ]; then v="$OPENWA_FORCA"; fi
    env_set "$k" "$v"
  done <"$arq"
}
dc() { docker compose --project-directory "$PASTA" -f "$PASTA/docker-compose.yml" --env-file "$PASTA/.env" "$@"; }
mascara() { # tira segredos e mascara telefones de um texto (stdin)
  sed -E \
    -e 's/(owa_k1_)[A-Za-z0-9_.-]+/\1***/g' \
    -e 's#(/hook/|/chatwoot/|/ingress/[^/ ]+/)[A-Za-z0-9_./-]+#\1***#g' \
    -e 's/([Kk]ey|KEY|[Tt]oken|TOKEN|[Ss]ecret|SECRET|[Ss]enha|SENHA|[Pp]assword|PASSWORD)([" ]*[:=][" ]*)[^ ",}]+/\1\2***/g' \
    -e 's/[0-9a-fA-F]{32,}/***/g' \
    -e 's/([0-9]{4})[0-9]{2,7}([0-9]{4})/\1****\2/g'
}

# ------------------------------------------------------------------ licença (serial)
# Conferência no servidor de licença (licenca/servidor.py). O serial vai no corpo da requisição, nunca na URL,
# e não aparece na lista de processos. Sem endereço configurado, a etapa só avisa e não bloqueia.
# Com endereço, é obrigatória: sem licença válida (ou sem resposta do servidor), a instalação para.
LICENCA_URL_PADRAO="https://lic.vpr.net.br"   # servidor de licença (sem pastas: o bot acrescenta /api/v1/conferir)
url_licenca() { local u="${LICENCA_URL_PADRAO:-${BOT_LICENCA_URL:-}}"; printf '%s' "${u%/}"; }
licenca_url_ok() { # https sempre; http só para endereço interno (teste)
  case "$1" in https://?*) return 0 ;; esac
  [[ "$1" =~ ^http://(localhost|127\.[0-9.]+|10\.[0-9.]+|192\.168\.[0-9.]+|172\.(1[6-9]|2[0-9]|3[01])\.[0-9.]+|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9.]+)(:[0-9]+)?(/.*)?$ ]]
}
id_instalacao() { # identifica o servidor sem expor o machine-id
  local m; m="$(cat "${MACHINE_ID_ARQ:-/etc/machine-id}" 2>/dev/null)"; [ -n "$m" ] || return 1
  printf 'bot-whatsapp:%s' "$m" | sha256sum | cut -d' ' -f1
}
normaliza_serial() { # tira o que não é letra nem número (CR, espaços invisíveis, travessão, marcas de colagem) e refaz XXXX-XXXX-XXXX-XXXX
  local s
  s="$(printf '%s' "$1" | sed -E 's/\x1b\[[0-9;?]*[A-Za-z~]//g' | tr -cd 'A-Za-z0-9' | tr 'a-z' 'A-Z')"
  if [ "${#s}" -eq 16 ]; then printf '%s-%s-%s-%s' "${s:0:4}" "${s:4:4}" "${s:8:4}" "${s:12:4}"; else printf '%s' "$1"; fi
}
licenca_confere() {
  titulo "Licença"
  local url inst resp cod corpo motivo tentativa=0
  url="$(url_licenca)"
  if [ -z "$url" ]; then
    if [ -z "${BOT_SERIAL:-}" ]; then aviso "sem serial informado: a instalação segue sem licença."
    else aviso "serial registrado, mas a conferência online ainda não está configurada: nada foi verificado."; fi
    return 0
  fi
  licenca_url_ok "$url" || erro "o servidor de licença precisa de HTTPS (HTTP só é aceito em rede interna)."
  inst="$(id_instalacao)" || erro "não consegui identificar este servidor (/etc/machine-id)."
  while :; do
    BOT_SERIAL="$(normaliza_serial "${BOT_SERIAL:-}")"
    if [[ "${BOT_SERIAL:-}" =~ ^[A-Z0-9]{4}(-[A-Z0-9]{4}){3}$ ]]; then
      resp="$(printf '{"serial":"%s","instalacao":"%s","servidor":"%s","versao":"%s"}' "$BOT_SERIAL" "$inst" \
                "$(hostname | tr -cd 'A-Za-z0-9._-')" "$(printf '%s' "${VERSAO:-}" | tr -cd 'A-Za-z0-9._-')" |
              curl -s -m 20 -H 'Content-Type: application/json' --data-binary @- -w '\n%{http_code}' "$url/api/v1/conferir")" || resp=$'\n000'
      cod="${resp##*$'\n'}"; corpo="${resp%$'\n'*}"
      if [ "$cod" = 200 ] && grep -Eq '"ok": ?true' <<<"$corpo"; then
        # recursos do plano: decidem o que o questionário pergunta (Chatwoot e agenda)
        LIC_CONHECIDO=1
        # grep sai com 1 quando o recurso não está no plano; com pipefail isso derrubava o instalador
        LIC_AGENDA=$({ grep -Eo '"agenda": ?true' <<<"$corpo" || true; } | wc -l)
        LIC_CHATWOOT=$({ grep -Eo '"chatwoot": ?true' <<<"$corpo" || true; } | wc -l)
        # token do GHCR: entregue só para esta instalação com serial válido (sem eco, sem arquivo)
        GHCR_TOKEN_DIRETO="$(curl -s -m 20 -H 'Content-Type: application/json' \
          --data-binary "{\"serial\":\"$BOT_SERIAL\",\"instalacao\":\"$inst\"}" "$url/api/v1/baixar" \
          | sed -nE 's/.*"ghcr_token": ?"([^"]+)".*/\1/p')"
        local plano; plano="$(sed -nE 's/.*"plano": ?"([^"]*)".*/\1/p' <<<"$corpo")"
        ok "licença válida${plano:+ (plano $plano)}"; return 0
      fi
      motivo="$(sed -nE 's/.*"motivo": ?"([a-z_]+)".*/\1/p' <<<"$corpo")"
      case "$motivo" in
        invalida) aviso "serial não encontrado." ;;
        bloqueada) aviso "esta licença está bloqueada. Fale com o fornecedor." ;;
        vencida) aviso "esta licença está vencida. Fale com o fornecedor para renovar." ;;
        outro_servidor) aviso "este serial já está em uso em outro servidor. O fornecedor pode liberar." ;;
        limite) erro "muitas tentativas deste endereço. Espere 15 minutos e rode de novo." ;;
        *) erro "o servidor de licença não respondeu como esperado (HTTP ${cod:-000}). Nada foi instalado; rode de novo mais tarde." ;;
      esac
    else
      aviso "informe um serial no formato XXXX-XXXX-XXXX-XXXX."
      if [ -n "${BOT_SERIAL:-}" ]; then # só contagens, nunca o serial: ajuda a achar caractere invisível
        aviso "recebi ${#BOT_SERIAL} caracteres, dos quais $(printf '%s' "$BOT_SERIAL" | tr -cd 'A-Za-z0-9' | wc -c) são letras ou números (o serial tem 16 letras/números e 3 hifens)."
      fi
    fi
    tentativa=$((tentativa + 1))
    if [ "${SIM:-0}" = 1 ] || [ -z "${TTY:-}" ] || [ "$tentativa" -ge 3 ]; then erro "instalação parada: sem licença válida."; fi
    BOT_SERIAL=""
    pergunta_vazio BOT_SERIAL "Serial de licença" ""
    BOT_SERIAL="$(normaliza_serial "$BOT_SERIAL")"
    [ "${LICENCA_SEM_GRAVAR:-0}" = 1 ] || grava_respostas
  done
}
grava_licenca() { # data/licenca.json: com ele o bot passa a conferir a licença enquanto funciona
  local url; url="$(url_licenca)"
  { [ -n "$url" ] && [ -n "${BOT_SERIAL:-}" ]; } || return 0
  # o serial vai pelo ambiente, para não aparecer na lista de processos
  LIC_S="$BOT_SERIAL" LIC_U="$url" LIC_I="$(id_instalacao)" jq -n '{url: env.LIC_U, serial: env.LIC_S, instalacao: env.LIC_I}' |
    grava_arquivo "$PASTA/data/licenca.json" 600 "$BOT_UID:$BOT_GID"
}
licenca_da_atualizacao() { # confere antes de mexer em qualquer coisa; sem servidor de licença, não faz nada
  local arq="$PASTA/data/licenca.json" url_arq=""
  if [ -f "$arq" ]; then
    url_arq="$(jq -r '.url // empty' "$arq")"
    BOT_SERIAL="${BOT_SERIAL:-$(jq -r '.serial // empty' "$arq")}"
  fi
  local BOT_LICENCA_URL="${BOT_LICENCA_URL:-$url_arq}"
  [ -n "$(url_licenca)" ] || return 0
  LICENCA_SEM_GRAVAR=1 licenca_confere
  grava_licenca
}

# ------------------------------------------------------------------ respostas e etapas (retomada)
RESP_VARS=(VERSAO BOT_NOME BOT_PASTA BOT_PAINEL_PORTA BOT_ACESSO BOT_LAN_IP BOT_LAN_REDE BOT_DOMINIO BOT_MOTOR BOT_TZ
  BOT_NUMERO_TESTE NUM_TESTE NOTIFY BOT_MARCA BOT_CHATWOOT BOT_CW_DOMINIO BOT_CW_NOME BOT_CW_EMAIL BOT_CW_AGENTES
  BOT_AGENDA BOT_AG_DOMINIO BOT_AG_SERVICO BOT_AG_DURACAO BOT_AG_ATENDENTE BOT_AG_EMAIL BOT_AG_DIAS BOT_AG_HORARIO
  BOT_AG_PAUSA BOT_SMTP_HOST BOT_SMTP_PORTA BOT_SMTP_SEG BOT_SMTP_USUARIO BOT_SMTP_SENHA BOT_SMTP_REMETENTE
  BOT_ADMIN_EMAIL BOT_LI_AVISO BOT_LI_AVISO_EM OPENWA_PORTA CHATWOOT_PORTA AGENDA_PORTA BOT_SERIAL)
grava_respostas() {
  local v
  { echo "# Respostas do questionário (instalação de $(date '+%d/%m/%Y %H:%M')). Contém a senha do SMTP, se houver."
    for v in "${RESP_VARS[@]}"; do printf '%s=%q\n' "$v" "${!v:-}"; done; } | grava_arquivo "$PASTA/respostas.env" 600 root:root
}
carrega_respostas() {
  # shellcheck disable=SC1090
  . "$PASTA/respostas.env"
  # sem senha do SMTP no arquivo depois da instalação: pergunta de novo só se ainda for preciso
}
etapa_feita() { grep -qx "$1" "$PASTA/.etapas" 2>/dev/null; }
marca_etapa() { echo "$1" >>"$PASTA/.etapas"; chmod 600 "$PASTA/.etapas"; }
# ------------------------------------------------------------------ progresso
declare -A ETAPA_NOME=(
  [licenca]="Licença" [relogio]="Relógio (NTP.br)" [dependencias]="Docker e dependências"
  [imagem]="Imagem do bot (GHCR)" [deploy]="Arquivos de instalação" [configuracao]="Configuração"
  [openwa]="OpenWA (WhatsApp)" [openwa_api]="Sessão e webhook do OpenWA" [firewall]="Firewall"
  [chatwoot]="Chatwoot (atendimento)" [agenda]="Agenda (Easy!Appointments)" [smtp]="E-mail (SMTP)"
  [painel]="Painel" [whatsapp]="Conexão do WhatsApp" [teste_whatsapp]="Teste do WhatsApp"
  [teste_email]="Teste do e-mail")
ETAPAS_PLANO=()
monta_plano() { # monta_plano chatwoot(sim|nao) agenda(sim|nao): lista só as etapas que esta instalação usa
  ETAPAS_PLANO=(licenca relogio dependencias imagem deploy configuracao openwa openwa_api firewall)
  [ "$1" != sim ] || ETAPAS_PLANO+=(chatwoot)
  [ "$2" != sim ] || ETAPAS_PLANO+=(agenda)
  ETAPAS_PLANO+=(smtp painel whatsapp teste_whatsapp teste_email)
}
barra() { # barra feitas total  ->  [####----] 40%
  local f="$1" t="$2" w=30 n
  [ "$t" -gt 0 ] || t=1
  n=$((f * w / t))
  printf '[%s%s] %3d%%' "$(printf '%*s' "$n" '' | tr ' ' '#')" "$(printf '%*s' "$((w - n))" '' | tr ' ' '-')" $((f * 100 / t))
}
feitas_do_plano() { local e c=0; for e in "${ETAPAS_PLANO[@]}"; do etapa_feita "$e" && c=$((c + 1)); done; echo "$c"; }
etapa() { # etapa nome função  (mostra a barra e a fase; pula se já feita; marca quando termina)
  local n="$1"; shift
  local nome="${ETAPA_NOME[$n]:-$n}" pos=0 i total="${#ETAPAS_PLANO[@]}"
  for i in "${!ETAPAS_PLANO[@]}"; do [ "${ETAPAS_PLANO[$i]}" = "$n" ] && pos=$((i + 1)); done
  if etapa_feita "$n"; then info "$(barra "$(feitas_do_plano)" "$total")  $nome: já feita"; return 0; fi
  printf '\n%s%s  %s (%s de %s)%s\n' "$C_T" "$(barra "$(feitas_do_plano)" "$total")" "$(sa "$nome")" "$pos" "$total" "$C_0" >&2
  "$@"
  marca_etapa "$n"
}
acha_retomada() { # instalação pela metade (respostas.env sem a etapa "fim")
  local c cands=()
  if [ -n "$PASTA_ARG" ]; then cands=("$PASTA_ARG/respostas.env")
  elif [ -n "${BOT_PASTA:-}" ]; then cands=("$BOT_PASTA/respostas.env")
  else cands=(/opt/bot-*/respostas.env); fi
  for c in "${cands[@]}"; do
    [ -f "$c" ] || continue
    grep -qx fim "$(dirname "$c")/.etapas" 2>/dev/null && continue
    printf '%s' "$(dirname "$c")"; return 0
  done
  return 1
}

# ------------------------------------------------------------------ API do OpenWA (porta local)
# A chave vai por arquivo de configuração do curl (não aparece no ps).
OW_RESP=""; OW_COD=""
ow() { # ow MÉTODO /api/... [json]
  local metodo="$1" rota="$2" corpo="${3:-}" porta chave
  porta="$(env_get OPENWA_PORTA)"; chave="$(env_get OPENWA_MASTER_KEY)"
  OW_RESP="$(mktemp)"
  local args=(-sS -o "$OW_RESP" -w '%{http_code}' -X "$metodo" -H 'Content-Type: application/json' --max-time 120)
  [ -n "$corpo" ] && args+=(--data-binary "$corpo")
  OW_COD="$(printf 'header = "X-API-Key: %s"\n' "$chave" | curl -K - "${args[@]}" "http://127.0.0.1:${porta}${rota}" 2>/dev/null || true)"
  OW_COD="${OW_COD:-000}"
}
ow_json() { jq -r "$1" <"$OW_RESP" 2>/dev/null || true; }
ow_fim() { rm -f "$OW_RESP"; }
JQ_LISTA='(if type == "array" then . else (.data // .items // []) end)'

espera_saude() { # espera_saude serviço segundos
  local svc="$1" lim="$2" t=0 cid st
  while [ "$t" -lt "$lim" ]; do
    cid="$(dc ps -q "$svc" 2>/dev/null || true)"
    if [ -n "$cid" ]; then
      st="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$cid" 2>/dev/null || true)"
      [ "$st" = healthy ] && return 0
    fi
    sleep 3; t=$((t + 3))
  done
  return 1
}
mostra_log_falha() { # mostra_log_falha serviço...
  local s
  for s in "$@"; do
    printf '\n--- %s ---\n' "$(sa "últimas linhas do log de $s (mascarado)")" >&2
    dc logs --no-color --tail 30 "$s" 2>&1 | mascara >&2 || true
  done
}

# ------------------------------------------------------------------ requisitos (antes de qualquer pergunta)
# Dois patamares. Abaixo do mínimo, a instalação para. Entre os dois, segue só com o bot básico.
REQ_MIN_CPU=2;   REQ_MIN_RAM=2000; REQ_MIN_DISCO=20000
REQ_FULL_CPU=4;  REQ_FULL_RAM=4000; REQ_FULL_DISCO=40000
REQ_NIVEL=""
requisitos_minimos() {
  titulo "Requisitos da máquina"
  local cpu ok_min=1 ok_full=1
  cpu="$(nproc 2>/dev/null || echo 1)"
  { [ "$cpu" -ge "$REQ_MIN_CPU" ] && [ "$MEM_MB" -ge "$REQ_MIN_RAM" ] && [ "$DISCO_MB" -ge "$REQ_MIN_DISCO" ]; } || ok_min=0
  { [ "$cpu" -ge "$REQ_FULL_CPU" ] && [ "$MEM_MB" -ge "$REQ_FULL_RAM" ] && [ "$DISCO_MB" -ge "$REQ_FULL_DISCO" ]; } || ok_full=0
  info "esta máquina: ${cpu} CPU(s), ${MEM_MB} MB de RAM, ${DISCO_MB} MB livres em /"
  info "mínimo (bot + OpenWA + painel): ${REQ_MIN_CPU} CPUs, ${REQ_MIN_RAM} MB de RAM, ${REQ_MIN_DISCO} MB de disco"
  info "completo (com Chatwoot e agenda): ${REQ_FULL_CPU} CPUs, ${REQ_FULL_RAM} MB de RAM, ${REQ_FULL_DISCO} MB de disco"
  if [ "$ok_min" = 0 ]; then
    erro "esta máquina não atende nem o patamar mínimo. Aumente CPU, RAM ou disco e rode de novo."
  fi
  if [ "$ok_full" = 1 ]; then REQ_NIVEL=completo; ok "atende o patamar completo"
  else REQ_NIVEL=minimo; aviso "atende só o patamar mínimo. Chatwoot e agenda pedem o completo."; fi
}

# ------------------------------------------------------------------ sistema
confere_sistema() {
  titulo "Sistema"
  [ -r /etc/os-release ] || erro "não achei /etc/os-release"
  # shellcheck disable=SC1091
  . /etc/os-release
  OS_ID="${ID:-}"; OS_VER="${VERSION_ID:-0}"; OS_COD="${VERSION_CODENAME:-}"
  case "$OS_ID" in
    ubuntu) dpkg --compare-versions "$OS_VER" ge 22.04 || erro "Ubuntu $OS_VER: precisa ser 22.04 ou mais novo." ;;
    debian) dpkg --compare-versions "$OS_VER" ge 12 || erro "Debian $OS_VER: precisa ser 12 ou mais novo." ;;
    *) erro "sistema $OS_ID não suportado (use Ubuntu 22.04+ ou Debian 12+)." ;;
  esac
  case "$(uname -m)" in x86_64|aarch64) ;; *) erro "arquitetura $(uname -m) não suportada (amd64 ou arm64)." ;; esac
  MEM_MB=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)
  DISCO_MB=$(df -Pm / | awk 'NR==2{print $4}')
  ok "${PRETTY_NAME:-$OS_ID $OS_VER}, $(uname -m), ${MEM_MB} MB de RAM, ${DISCO_MB} MB livres em /"
}

garante_basicos() { # o que o questionário e a pré-checagem usam
  local falta=() p
  for p in curl ca-certificates iproute2; do dpkg -s "$p" >/dev/null 2>&1 || falta+=("$p"); done
  [ "${#falta[@]}" -eq 0 ] && return 0
  info "instalando: ${falta[*]}"
  DEBIAN_FRONTEND=noninteractive apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${falta[@]}" >/dev/null
}

usa_ultima_versao() { # preenche VERSAO com a última liberada; sem conseguir ler, para (não adivinha)
  local texto="" v
  texto="$(curl -fsSL --max-time 20 --retry 2 "$URL_ULTIMA_VERSAO" 2>/dev/null)" || texto=""
  v="${texto%%$'\n'*}"; v="${v//[[:space:]]/}"; v="${v#v}"
  [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || erro "não consegui descobrir a última versão do pacote. Rode de novo informando a versão: --versao X (ex.: curl ... | sudo bash -s -- --versao 1.0.0)"
  VERSAO="$v"
  info "sem --versao: instalando a última versão liberada, $VERSAO"
}

# ------------------------------------------------------------------ questionário (tudo antes de instalar)
AVISO_BAN='
=====================================================================
 AVISO IMPORTANTE: RISCO DE BLOQUEIO OU BANIMENTO DO NÚMERO
=====================================================================
 Este bot usa o WhatsApp por automação não oficial (OpenWA). O WhatsApp
 pode limitar, bloquear ou banir números que usam automação.

 Para reduzir o risco:
  - use um número secundário, não o número principal da empresa;
  - comece devagar: poucas conversas por dia nas primeiras semanas;
  - não use para disparo em massa nem para mensagens não solicitadas;
  - responda só a quem escreveu primeiro.

 TERMO: o uso é por conta e risco de quem instala. O script e a empresa
 que fornece este pacote não se responsabilizam por bloqueio ou
 banimento do número, nem por perda de mensagens, contatos ou dados.
=====================================================================
'

questionario() {
  titulo "Questionário (nada é instalado antes do fim)"
  local m="" esc=""
  while :; do
    pergunta BOT_NOME "Nome do cliente (letras minúsculas, números e -)" ""
    [[ "$BOT_NOME" =~ ^[a-z0-9][a-z0-9-]{1,29}$ ]] && break
    aviso "nome inválido: use de 2 a 30 caracteres a-z, 0-9 e -."
    [ -z "$BOT_NOME" ] || aviso "bytes recebidos (hexadecimal): $(printf '%s' "$BOT_NOME" | od -An -tx1 | tr -s ' \n' ' ')"
    [ "$SIM" = 1 ] && exit 1; BOT_NOME=""
  done
  pergunta BOT_PASTA "Pasta da instalação" "/opt/bot-$BOT_NOME"
  PASTA="$BOT_PASTA"
  if [ -f "$PASTA/.env" ] && grep -qx fim "$PASTA/.etapas" 2>/dev/null; then
    erro "já existe uma instalação em $PASTA. Para atualizar: sudo bash $PASTA/install.sh --atualizar --versao X"
  fi
  [ ! -f "$PASTA/.env" ] || [ -f "$PASTA/respostas.env" ] || erro "$PASTA já tem um .env de outra instalação."

  while :; do
    pergunta BOT_PAINEL_PORTA "Porta do painel" "8093"
    if [[ "$BOT_PAINEL_PORTA" =~ ^[0-9]+$ ]] && [ "$BOT_PAINEL_PORTA" -ge 1024 ] && [ "$BOT_PAINEL_PORTA" -le 65535 ]; then
      porta_livre "$BOT_PAINEL_PORTA" && break
      aviso "a porta $BOT_PAINEL_PORTA já está em uso."
    else
      aviso "porta inválida (1024 a 65535)."
    fi
    [ "$SIM" = 1 ] && exit 1; BOT_PAINEL_PORTA=""
  done
  PORTAS_USADAS=" $BOT_PAINEL_PORTA "

  if [ -z "${BOT_ACESSO:-}" ]; then
    sa_filtro >"$SAIDA_TTY" <<'EOF'

Como o painel (e o Chatwoot e a agenda, se houver) vai ser acessado?
  1) Rede local, com firewall (padrão)
     + simples, sem domínio, nada exposto na internet
     - sem HTTPS: a senha passa sem criptografia na rede local; só abre de dentro da rede;
       o Chatwoot não liga ao WhatsApp (o adaptador do OpenWA exige HTTPS público)
  2) Domínio com HTTPS (Caddy, certificado automático)
     + abre de qualquer lugar, com HTTPS e renovação automática
     - precisa de domínio apontando para este servidor e das portas 80 e 443 abertas na internet;
       fica exposto na internet (use senhas fortes)
  3) Só neste servidor (acesso por túnel SSH)
     + o mais fechado
     - pouco prático para quem não usa SSH
EOF
    pergunta esc "Escolha" "1"
    case "$esc" in 2) BOT_ACESSO=dominio ;; 3) BOT_ACESSO=servidor ;; *) BOT_ACESSO=local ;; esac
  fi
  case "$BOT_ACESSO" in
    local)
      local ipd redd
      ipd="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')"
      pergunta BOT_LAN_IP "IP deste servidor na rede local" "$ipd"
      redd="$(ip -4 -o addr show | awk -v ip="$BOT_LAN_IP" '{split($4,a,"/"); if(a[1]==ip){print $4; exit}}')"
      [ -n "$redd" ] || erro "o IP $BOT_LAN_IP não está em nenhuma interface desta máquina."
      redd="$(python3 -c 'import ipaddress,sys;print(ipaddress.ip_interface(sys.argv[1]).network)' "$redd" 2>/dev/null || echo "$redd")"
      pergunta BOT_LAN_REDE "Rede local que pode abrir o painel" "$redd" ;;
    dominio)
      pergunta_valida BOT_DOMINIO "Domínio do painel (ex.: painel.cliente.com.br)" "" '^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$' "domínio inválido" ;;
    servidor) ;;
    *) erro "BOT_ACESSO inválido: $BOT_ACESSO (local, dominio ou servidor)" ;;
  esac

  if [ -z "${BOT_MOTOR:-}" ]; then
    sa_filtro >"$SAIDA_TTY" <<'EOF'

Motor do WhatsApp no OpenWA:
  1) Baileys (padrão)   leve, sem navegador (recomendado)
  2) whatsapp-web.js    padrão do OpenWA; abre um Chromium (pede mais memória e processador)
EOF
    pergunta m "Escolha" "1"
    case "$m" in 2) BOT_MOTOR=whatsapp-web.js ;; *) BOT_MOTOR=baileys ;; esac
  fi
  case "$BOT_MOTOR" in baileys|whatsapp-web.js) ;; *) erro "BOT_MOTOR inválido: $BOT_MOTOR" ;; esac

  pergunta BOT_TZ "Fuso horário (TZ) dos serviços" "America/Sao_Paulo"
  [ -f "/usr/share/zoneinfo/$BOT_TZ" ] || [ "$BOT_TZ" = America/Sao_Paulo ] || aviso "fuso $BOT_TZ não encontrado neste sistema; confira o nome."

  echo >"$SAIDA_TTY"
  info "Até o fluxo e os textos serem ajustados, o bot só atende UM número (o de teste)."
  while :; do
    pergunta BOT_NUMERO_TESTE "Número de teste, com DDD (ex.: 21 98765-4321)" ""
    NUM_TESTE="$(printf '%s' "$BOT_NUMERO_TESTE" | tr -cd '0-9')"
    { [ "${#NUM_TESTE}" -eq 10 ] || [ "${#NUM_TESTE}" -eq 11 ]; } && NUM_TESTE="55$NUM_TESTE"
    [ "${#NUM_TESTE}" -ge 12 ] && [ "${#NUM_TESTE}" -le 15 ] && break
    aviso "número inválido."; [ "$SIM" = 1 ] && exit 1; BOT_NUMERO_TESTE=""
  done
  while :; do
    pergunta BOT_AVISOS "Para onde vão os avisos à equipe (número com DDD ou ID de grupo ...@g.us)" "$NUM_TESTE"
    case "$BOT_AVISOS" in
      *@g.us|*@c.us) NOTIFY="$BOT_AVISOS"; break ;;
      *) local na; na="$(printf '%s' "$BOT_AVISOS" | tr -cd '0-9')"
         { [ "${#na}" -eq 10 ] || [ "${#na}" -eq 11 ]; } && na="55$na"
         if [ "${#na}" -ge 12 ]; then NOTIFY="$na@c.us"; break; fi ;;
    esac
    aviso "destino dos avisos inválido: $BOT_AVISOS"; [ "$SIM" = 1 ] && exit 1; BOT_AVISOS=""
  done
  pergunta BOT_MARCA "Nome do bot (aparece no painel e nas mensagens)" "$BOT_NOME"

  # ---- licença (serial). A conferência online ainda não existe: ver licenca_confere.
  pergunta_vazio BOT_SERIAL "Serial de licença (formato XXXX-XXXX-XXXX-XXXX, vazio se ainda não tiver)" ""
  BOT_SERIAL="$(normaliza_serial "$BOT_SERIAL")"
  if [ -n "$BOT_SERIAL" ] && ! [[ "$BOT_SERIAL" =~ ^[A-Z0-9]{4}(-[A-Z0-9]{4}){3}$ ]]; then
    aviso "serial fora do formato XXXX-XXXX-XXXX-XXXX."; [ "$SIM" = 1 ] && exit 1; BOT_SERIAL=""
  fi

  # ---- módulos
  echo >"$SAIDA_TTY"
  # o plano do serial decide o que pode ser instalado: recurso fora do plano nem é perguntado
  if [ "${LIC_CONHECIDO:-0}" = 1 ] && [ "${LIC_CHATWOOT:-0}" != 1 ]; then
    BOT_CHATWOOT=nao; info "Chatwoot: não faz parte do plano desta licença."
  else
  info "Chatwoot: atendimento humano num painel de conversas (pesado: pede de 2 a 4 GB de RAM a mais)."
  [ "$BOT_ACESSO" = dominio ] || info "Sem domínio com HTTPS, o Chatwoot sobe, mas não recebe as conversas do WhatsApp."
  local cw_r=""; [ -n "${BOT_CHATWOOT:-}" ] && cw_r="$BOT_CHATWOOT"
  pergunta cw_r "Instalar o Chatwoot? (s/n)" "n"; BOT_CHATWOOT="$(sim_nao "$cw_r")"
  fi
  if [ "$BOT_CHATWOOT" = sim ]; then
    [ "$BOT_ACESSO" != dominio ] || pergunta BOT_CW_DOMINIO "Domínio do Chatwoot (ex.: atendimento.cliente.com.br)" ""
    pergunta BOT_CW_NOME "Nome do administrador do Chatwoot" "Administrador"
    while :; do
      pergunta BOT_CW_EMAIL "E-mail do administrador do Chatwoot (é o login)" ""
      [[ "$BOT_CW_EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] && break
      aviso "e-mail inválido."; [ "$SIM" = 1 ] && exit 1; BOT_CW_EMAIL=""
    done
    pergunta_vazio BOT_CW_AGENTES "Outros atendentes (Nome <email>; Nome <email>), vazio = nenhum" ""
  fi
  if [ "${LIC_CONHECIDO:-0}" = 1 ] && [ "${LIC_AGENDA:-0}" != 1 ]; then
    BOT_AGENDA=nao; info "Agenda: não faz parte do plano desta licença."
  else
    local ag_r=""; [ -n "${BOT_AGENDA:-}" ] && ag_r="$BOT_AGENDA"
    pergunta ag_r "Instalar a agenda (Easy!Appointments)? (s/n)" "n"; BOT_AGENDA="$(sim_nao "$ag_r")"
  fi
  if [ "$BOT_AGENDA" = sim ]; then
    [ "$BOT_ACESSO" != dominio ] || pergunta BOT_AG_DOMINIO "Domínio da agenda (ex.: agenda.cliente.com.br)" ""
    pergunta BOT_AG_SERVICO "Nome do serviço agendado" "Atendimento"
    pergunta_valida BOT_AG_DURACAO "Duração de cada horário (minutos)" "30" '^[0-9]+$' "duração inválida"
    pergunta BOT_AG_ATENDENTE "Nome de quem atende" "Atendente"
    pergunta BOT_AG_EMAIL "E-mail de quem atende" "${BOT_CW_EMAIL:-atendente@exemplo.com.br}"
    pergunta BOT_AG_DIAS "Dias de atendimento (seg-sex ou seg-sab)" "seg-sex"
    pergunta_valida BOT_AG_HORARIO "Horário (início-fim)" "09:00-18:00" '^[0-2][0-9]:[0-5][0-9]-[0-2][0-9]:[0-5][0-9]$' "horário inválido"
    pergunta_vazio BOT_AG_PAUSA "Intervalo (início-fim), vazio = sem intervalo" "12:00-13:00"
  fi

  # ---- e-mail (opcional)
  echo >"$SAIDA_TTY"
  info "E-mail (opcional): recuperação de senha do painel por e-mail e teste de envio."
  pergunta_vazio BOT_SMTP_HOST "Servidor SMTP (vazio = sem e-mail)" ""
  if [ -n "$BOT_SMTP_HOST" ]; then
    pergunta BOT_SMTP_PORTA "Porta SMTP" "587"
    pergunta_valida BOT_SMTP_SEG "Segurança (starttls, ssl ou none)" "starttls" '^(starttls|ssl|none)$' "segurança SMTP inválida"
    pergunta_vazio BOT_SMTP_USUARIO "Usuário SMTP (vazio = sem login)" ""
    [ -z "$BOT_SMTP_USUARIO" ] || pergunta_secreta BOT_SMTP_SENHA "Senha SMTP (não aparece na tela)"
    pergunta BOT_SMTP_REMETENTE "Remetente (ex.: Painel <painel@cliente.com.br>)" ""
    pergunta BOT_ADMIN_EMAIL "E-mail do administrador (recebe o e-mail de teste)" "${BOT_CW_EMAIL:-}"
  fi

  # ---- aviso de banimento (não impede a instalação)
  printf '%s\n' "$AVISO_BAN" | sa_filtro >"$SAIDA_TTY"
  if [ "$SIM" = 1 ] || [ -z "$TTY" ]; then
    if [ "$(sim_nao "${BOT_LI_AVISO:-}")" = sim ]; then BOT_LI_AVISO=sim
    else BOT_LI_AVISO=nao; aviso "instalação sem perguntas: leitura do aviso não confirmada (BOT_LI_AVISO=sim confirma)."; fi
  else
    local li=""
    leitura "$(sa 'Digite "li" para confirmar que leu o aviso e o termo: ')"; li="$RESPOSTA"
    if [[ "${li,,}" =~ ^li$|^sim$|^s$ ]]; then BOT_LI_AVISO=sim; else BOT_LI_AVISO=nao; aviso "leitura não confirmada; a instalação continua."; fi
  fi
  BOT_LI_AVISO_EM="$(date '+%d/%m/%Y %H:%M')"

  # ---- portas automáticas
  OPENWA_PORTA="$(porta_livre_de 2785)"
  CHATWOOT_PORTA=""; AGENDA_PORTA=""
  [ "$BOT_CHATWOOT" = sim ] && CHATWOOT_PORTA="$(porta_livre_de 8095)"
  [ "$BOT_AGENDA" = sim ] && AGENDA_PORTA="$(porta_livre_de 8096)"

  titulo "Resumo"
  info "cliente: $BOT_NOME   pasta: $PASTA   pacote: $VERSAO   motor: $BOT_MOTOR   fuso: $BOT_TZ"
  case "$BOT_ACESSO" in
    local) info "painel: http://$BOT_LAN_IP:$BOT_PAINEL_PORTA/admin (só a rede $BOT_LAN_REDE)" ;;
    dominio) info "painel: https://$BOT_DOMINIO/admin" ;;
    servidor) info "painel: http://127.0.0.1:$BOT_PAINEL_PORTA/admin (túnel SSH)" ;;
  esac
  info "número de teste (o único atendido): +$NUM_TESTE   avisos: $NOTIFY"
  info "Chatwoot: $BOT_CHATWOOT   agenda: $BOT_AGENDA   e-mail: $([ -n "$BOT_SMTP_HOST" ] && echo "$BOT_SMTP_HOST" || echo não)"
  confirma "Instalar assim?" || erro "cancelado. Nada foi instalado."
}

# ------------------------------------------------------------------ pré-checagem
pre_checagem() {
  titulo "Pré-checagem"
  local falhas=0
  # RAM, CPU e disco já foram conferidos em requisitos_minimos (no início). Aqui: módulos x patamar.
  if [ "${REQ_NIVEL:-}" = minimo ] && { [ "$BOT_CHATWOOT" = sim ] || [ "$BOT_AGENDA" = sim ]; }; then
    aviso "Chatwoot e agenda pedem o patamar completo, e esta máquina só atende o mínimo."
    confirma "Instalar mesmo assim (pode ficar lento ou travar)?" || erro "cancelado. Nada foi instalado."
  fi
  ok "arquitetura: $(uname -m)"
  if ! etapa_feita painel; then
    porta_livre "$BOT_PAINEL_PORTA" || { aviso "a porta $BOT_PAINEL_PORTA do painel ficou ocupada."; falhas=1; }
    if [ "$BOT_ACESSO" = dominio ]; then
      porta_livre 80 || { aviso "a porta 80 está em uso (o Caddy precisa dela para o certificado)."; falhas=1; }
      porta_livre 443 || { aviso "a porta 443 está em uso."; falhas=1; }
      [ "$falhas" = 1 ] || ok "portas 80 e 443 livres"
    fi
  fi
  local cod
  cod="$(curl -s -o /dev/null -m 10 -w '%{http_code}' https://ghcr.io/v2/ || true)"
  case "$cod" in 200|401) ok "saída para o GHCR (ghcr.io)" ;; *) aviso "sem saída para o GHCR (ghcr.io): HTTP ${cod:-000}"; falhas=1 ;; esac
  cod="$(curl -s -o /dev/null -m 10 -w '%{http_code}' https://registry-1.docker.io/v2/ || true)"
  case "$cod" in 200|401) ok "saída para o Docker Hub" ;; *) aviso "sem saída para o Docker Hub: HTTP ${cod:-000}"; falhas=1 ;; esac
  local d ips; ips=" $(hostname -I 2>/dev/null) "
  for d in "${BOT_DOMINIO:-}" "${BOT_CW_DOMINIO:-}" "${BOT_AG_DOMINIO:-}"; do
    [ -n "$d" ] || continue
    local r; r="$(getent ahostsv4 "$d" | awk 'NR==1{print $1}')" || true
    if [ -z "$r" ]; then aviso "DNS: $d ainda não resolve. O certificado só sai depois que ele apontar para este servidor."
    elif [[ "$ips" == *" $r "* ]]; then ok "DNS: $d aponta para $r (este servidor)"
    else aviso "DNS: $d aponta para $r, que não é um IP desta máquina (pode estar certo se houver NAT; confira)."; fi
  done
  [ "$falhas" = 0 ] || erro "pré-checagem com problema (veja acima). Corrija e rode de novo: as respostas ficam guardadas."
}

# ------------------------------------------------------------------ relógio (NTP.br)
ajusta_relogio() {
  titulo "Relógio"
  local sinc ntp dt rem agora dif
  sinc="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo no)"
  # o "sincronizado" do kernel demora a cair depois que o NTP é desligado: exige também o serviço de NTP ligado
  ntp="$(timedatectl show -p NTP --value 2>/dev/null || echo no)"
  if [ "$ntp" != yes ] && ! systemctl is-active --quiet chrony 2>/dev/null && ! systemctl is-active --quiet chronyd 2>/dev/null; then sinc=no; fi
  dt="$(curl -sI -m 10 https://ghcr.io/ 2>/dev/null | awk -F': ' 'tolower($1)=="date"{print $2}' | tr -d '\r')" || true
  dif=0
  if [ -n "$dt" ] && rem="$(date -d "$dt" +%s 2>/dev/null)"; then agora="$(date +%s)"; dif=$((agora - rem)); dif=${dif#-}; fi
  if [ "$sinc" = yes ] && [ "$dif" -le 60 ]; then
    ok "relógio sincronizado e certo (diferença de ${dif}s); mantido como está"; return 0
  fi
  aviso "relógio: sincronizado=$sinc, diferença de ~${dif}s. Assinaturas de webhook (Chatwoot) e o WhatsApp precisam da hora certa."
  local r="${BOT_RELOGIO:-}"
  if [ -n "$r" ]; then [ "$(sim_nao "$r")" = sim ] || { aviso "ajuste do relógio recusado (BOT_RELOGIO)"; return 0; }
  else confirma "Configurar o relógio pelo NTP.br ($NTP_BR)?" || { aviso "relógio não alterado"; return 0; }; fi
  if systemctl is-active --quiet chrony 2>/dev/null || systemctl is-active --quiet chronyd 2>/dev/null; then
    install -d -m 755 /etc/chrony/sources.d
    printf 'server %s iburst\n' $NTP_BR | grava_arquivo /etc/chrony/sources.d/ntp-br.sources 644 root:root
    chronyc reload sources >/dev/null 2>&1 || systemctl restart chrony 2>/dev/null || systemctl restart chronyd
    ok "chrony usando o NTP.br"
  else
    dpkg -s systemd-timesyncd >/dev/null 2>&1 || DEBIAN_FRONTEND=noninteractive apt-get install -y -qq systemd-timesyncd >/dev/null
    install -d -m 755 /etc/systemd/timesyncd.conf.d   # umask 077: sem isso a pasta fica 700 e o timesyncd não lê
    printf '[Time]\nNTP=%s\n' "$NTP_BR" | grava_arquivo /etc/systemd/timesyncd.conf.d/ntp-br.conf 644 root:root
    timedatectl set-ntp true >/dev/null 2>&1 || true
    systemctl restart systemd-timesyncd
    local t=0; while [ "$t" -lt 30 ]; do [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ] && break; sleep 3; t=$((t + 3)); done
    ok "systemd-timesyncd usando o NTP.br (sincronizado: $(timedatectl show -p NTPSynchronized --value 2>/dev/null))"
  fi
}

# ------------------------------------------------------------------ dependências e imagem
instala_dependencias() {
  titulo "Dependências"
  local falta=() p
  for p in curl ca-certificates jq openssl qrencode zbar-tools iproute2 gnupg iptables; do
    dpkg -s "$p" >/dev/null 2>&1 || falta+=("$p")
  done
  if [ "${#falta[@]}" -gt 0 ]; then
    info "instalando: ${falta[*]}"
    DEBIAN_FRONTEND=noninteractive apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${falta[@]}" >/dev/null
  fi
  if ! command -v docker >/dev/null 2>&1; then
    info "instalando o Docker Engine e o Compose (repositório oficial da Docker)"
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL "https://download.docker.com/linux/$OS_ID/gpg" -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/%s %s stable\n' \
      "$(dpkg --print-architecture)" "$OS_ID" "$OS_COD" >/etc/apt/sources.list.d/docker.list
    DEBIAN_FRONTEND=noninteractive apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin >/dev/null
  fi
  if ! docker compose version >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker-compose-plugin >/dev/null 2>&1 \
      || erro "o Docker está instalado, mas sem o plugin 'docker compose'. Instale o docker-compose-plugin."
  fi
  systemctl enable --now docker >/dev/null 2>&1 || true
  docker info >/dev/null 2>&1 || erro "o Docker não respondeu (systemctl status docker)."
  ok "$(docker --version | cut -d, -f1), compose $(docker compose version --short)"
}

obtem_imagem() { # obtem_imagem imagem   (token só leitura, sem eco; docker logout logo depois do pull)
  local img="$1" tok="" usuario
  if docker image inspect "$img" >/dev/null 2>&1; then ok "imagem $img já está nesta máquina"; return 0; fi
  [ "$SEM_LOGIN" != 1 ] || erro "a imagem $img não está nesta máquina (e --sem-login foi pedido)."
  titulo "Acesso à imagem privada (GHCR)"
  info "A imagem do bot é privada. Use um token *classic* do GitHub só com 'read:packages'."
  info "O token não é gravado: o login é desfeito (docker logout) logo depois do download."
  usuario="${BOT_GHCR_USUARIO:-}"
  if [ -z "${GHCR_TOKEN_DIRETO:-}" ]; then
    pergunta usuario "Usuário do GitHub dono do token" "vanderlpp"
    # erro comum: colar o token no campo de usuário. Nunca mostrar o valor na tela ou no log.
    if [[ "$usuario" == ghp_* || "$usuario" == github_pat_* || "${#usuario}" -gt 39 ]]; then
      erro "isso parece um token, e o campo pede o nome de usuário do GitHub. Revogue esse token em github.com/settings/tokens (ele apareceu na tela)."
    fi
  fi
  if [ -n "${GHCR_TOKEN_DIRETO:-}" ]; then
    # token entregue pelo servidor de licença (serial válido): nada é perguntado
    tok="$GHCR_TOKEN_DIRETO"; usuario="${BOT_GHCR_USUARIO:-vanderlpp}"
    ok "token do GHCR recebido pela licença"
  elif [ -n "$TOKEN_ARQ" ]; then
    [ -r "$TOKEN_ARQ" ] || erro "não consigo ler $TOKEN_ARQ"
    tok="$(tr -d '\r\n ' <"$TOKEN_ARQ")"
  else
    pergunta_secreta tok "Token do GHCR (não aparece na tela)"
  fi
  [ -n "$tok" ] || erro "token vazio."
  printf '%s' "$tok" | docker login ghcr.io -u "$usuario" --password-stdin >/dev/null 2>&1 \
    || { tok=""; erro "o GHCR recusou o login (token errado, vencido ou sem read:packages)."; }
  tok=""
  if ! docker pull -q "$img" >/dev/null 2>&1; then
    docker logout ghcr.io >/dev/null 2>&1 || true
    erro "login feito, mas o token não tem acesso a $img (ou a versão não existe)."
  fi
  docker logout ghcr.io >/dev/null 2>&1 || true
  ok "imagem $img baixada; login no GHCR desfeito"
}

extrai_deploy() { # extrai_deploy imagem destino
  local img="$1" dst="$2" cid
  mkdir -p "$dst"
  cid="$(docker create "$img")"
  docker cp "$cid:/app/deploy/." "$dst/" >/dev/null
  docker rm "$cid" >/dev/null
  [ -s "$dst/docker-compose.yml" ] || erro "a imagem $img não trouxe o docker-compose.yml"
  chmod 700 "$dst/install.sh" 2>/dev/null || true
  chmod 600 "$dst/docker-compose.yml" "$dst/versoes.env" "$dst/Caddyfile" 2>/dev/null || true
}

# ------------------------------------------------------------------ configuração
grava_configuracao() {
  titulo "Configuração"
  mkdir -p "$PASTA/data" "$PASTA/openwa" "$PASTA/backups" "$PASTA/segredos"
  chmod 700 "$PASTA" "$PASTA/data" "$PASTA/backups" "$PASTA/segredos"
  chown "$BOT_UID:$BOT_GID" "$PASTA/data"
  local mk tok cookie perfis="" painel_ip cw_ip ag_ip cw_url="" ag_url=""
  mk="$(aleatorio 24)"; tok="$(aleatorio 24)"
  cookie="bot_$(printf '%s' "$BOT_NOME" | tr -c 'a-z0-9\n' '_')"
  case "$BOT_ACESSO" in local) painel_ip="$BOT_LAN_IP" ;; *) painel_ip=127.0.0.1 ;; esac
  cw_ip="$painel_ip"; ag_ip="$painel_ip"
  [ "$BOT_ACESSO" = dominio ] && perfis="https"
  if [ "$BOT_CHATWOOT" = sim ]; then
    perfis="${perfis:+$perfis,}chatwoot"; mkdir -p "$PASTA/chatwoot/storage" "$PASTA/chatwoot/postgres" "$PASTA/chatwoot/redis"
    case "$BOT_ACESSO" in dominio) cw_url="https://$BOT_CW_DOMINIO" ;; *) cw_url="http://$painel_ip:$CHATWOOT_PORTA" ;; esac
  fi
  if [ "$BOT_AGENDA" = sim ]; then
    perfis="${perfis:+$perfis,}agenda"; mkdir -p "$PASTA/agenda/mysql"
    case "$BOT_ACESSO" in dominio) ag_url="https://$BOT_AG_DOMINIO" ;; *) ag_url="http://$painel_ip:$AGENDA_PORTA" ;; esac
  fi
  grava_arquivo "$PASTA/.env" 600 root:root <<EOF
# Instalação do bot de WhatsApp. Gerado pelo instalador em $(date '+%d/%m/%Y %H:%M'). Contém segredos: não copie para fora.
PROJETO=bot-$BOT_NOME
PASTA=$PASTA
BOT_VERSAO=$VERSAO
TZ=$BOT_TZ
ENGINE_TYPE=$BOT_MOTOR
OPENWA_MASTER_KEY=$mk
OPENWA_PORTA=$OPENWA_PORTA
PAINEL_IP=$painel_ip
PAINEL_PORTA=$BOT_PAINEL_PORTA
ADMIN_COOKIE=$cookie
BOT_UID=$BOT_UID
BOT_GID=$BOT_GID
DOMINIO=${BOT_DOMINIO:-}
COMPOSE_PROFILES=$perfis
ACESSO=$BOT_ACESSO
LAN_REDE=${BOT_LAN_REDE:-}
CHATWOOT=$BOT_CHATWOOT
CHATWOOT_IP=$cw_ip
CHATWOOT_PORTA=${CHATWOOT_PORTA:-8095}
CHATWOOT_URL=$cw_url
DOMINIO_CHATWOOT=${BOT_CW_DOMINIO:-}
CHATWOOT_SECRET_KEY_BASE=$(aleatorio 64)
CHATWOOT_DB_SENHA=$(aleatorio 20)
CHATWOOT_REDIS_SENHA=$(aleatorio 20)
AGENDA=$BOT_AGENDA
AGENDA_IP=$ag_ip
AGENDA_PORTA=${AGENDA_PORTA:-8096}
AGENDA_URL=$ag_url
DOMINIO_AGENDA=${BOT_AG_DOMINIO:-}
AGENDA_DB_SENHA=$(aleatorio 20)
AGENDA_DB_ROOT_SENHA=$(aleatorio 20)
INSTALADOR_VERSAO=$INSTALADOR_VERSAO
EOF
  aplica_versoes
  # config.json do bot: a chave e a sessão entram depois de criadas no OpenWA
  local cw_inst=false; [ "$BOT_CHATWOOT" = sim ] && cw_inst=true
  jq -n --arg tok "$tok" --arg notify "$NOTIFY" --arg brand "$BOT_MARCA" --arg engine "$BOT_MOTOR" --argjson port "$LISTEN_PORT" \
    --argjson chatwoot "$cw_inst" \
    '{base_url: "http://openwa:2785", api_key: "", session_id: "", token: $tok, listen_host: "0.0.0.0",
      listen_port: $port, notify_chat: $notify, brand: $brand, stale_seconds: 900, engine: $engine, chatwoot: $chatwoot}' \
    | grava_arquivo "$PASTA/data/config.json" 600 "$BOT_UID:$BOT_GID"
  # trava de um único número: lista geral preenchida = só ele é atendido
  jq -n --arg n "$NUM_TESTE" '{geral: [$n]}' | grava_arquivo "$PASTA/data/access.json" 600 "$BOT_UID:$BOT_GID"
  # fluxo inicial de exemplo (mostra cada tipo de bloco); só se ainda não houver fluxo.json (não sobrescreve)
  if [ ! -f "$PASTA/data/fluxo.json" ] && [ -f "$PASTA/fluxo-exemplo.json" ]; then
    grava_arquivo "$PASTA/data/fluxo.json" 600 "$BOT_UID:$BOT_GID" <"$PASTA/fluxo-exemplo.json"
    ok "fluxo de exemplo gravado em data/fluxo.json (troque os textos pelo painel)"
  fi
  [ "$BOT_ACESSO" != dominio ] || gera_caddyfile
  grava_licenca
  ok ".env, data/config.json e data/access.json gravados (600); só o número de teste é atendido"
}

gera_caddyfile() {
  { echo "# Gerado pelo instalador. Certificados automáticos (Let's Encrypt)."
    for par in "$(env_get DOMINIO) painel:8093" "$(env_get DOMINIO_CHATWOOT) chatwoot:3000" "$(env_get DOMINIO_AGENDA) agenda:80"; do
      set -- $par
      [ -n "${2:-}" ] || continue
      printf '%s {\n\tencode gzip\n\treverse_proxy %s\n\theader {\n\t\tStrict-Transport-Security "max-age=31536000"\n\t\tX-Content-Type-Options nosniff\n\t\t-Server\n\t}\n}\n\n' "$1" "$2"
    done; } | grava_arquivo "$PASTA/Caddyfile" 644 root:root
}

firewall_local() {
  # Portas publicadas pelo Docker passam por fora do ufw. As regras vão na cadeia DOCKER-USER:
  # só a rede local chega às portas do painel, do Chatwoot e da agenda. Um serviço do systemd recoloca a cada boot.
  [ "$(env_get ACESSO)" = local ] || return 0
  local rede portas svc
  svc="$(env_get PROJETO)-firewall"
  rede="$(env_get LAN_REDE)"; portas="$(env_get PAINEL_PORTA)"
  [ "$(env_get CHATWOOT)" = sim ] && portas="$portas $(env_get CHATWOOT_PORTA)"
  [ "$(env_get AGENDA)" = sim ] && portas="$portas $(env_get AGENDA_PORTA)"
  grava_arquivo "$PASTA/firewall.sh" 700 root:root <<EOF
#!/bin/sh
# Só a rede $rede abre as portas $portas. Gerado pelo instalador.
iptables -N DOCKER-USER 2>/dev/null || true
for p in $portas; do
  while iptables -D DOCKER-USER -p tcp -m conntrack --ctorigdstport \$p --ctdir ORIGINAL ! -s $rede -j DROP 2>/dev/null; do :; done
  [ "\${1:-}" = parar ] || iptables -I DOCKER-USER -p tcp -m conntrack --ctorigdstport \$p --ctdir ORIGINAL ! -s $rede -j DROP
done
EOF
  grava_arquivo "/etc/systemd/system/$svc.service" 644 root:root <<EOF
[Unit]
Description=Firewall do painel do bot ($PASTA)
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$PASTA/firewall.sh
ExecStop=$PASTA/firewall.sh parar

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable "$svc" >/dev/null 2>&1
  systemctl restart "$svc"
  ok "firewall: portas $portas só para $rede (serviço $svc)"
}

# ------------------------------------------------------------------ OpenWA e bot
sobe_openwa() {
  titulo "Subindo OpenWA e bot"
  dc up -d --pull missing openwa bot >/dev/null 2>&1 || dc up -d --pull missing openwa bot
  espera_saude openwa 300 || { mostra_log_falha openwa; erro "o OpenWA não ficou saudável."; }
  ok "OpenWA saudável"
  espera_saude bot 120 || { mostra_log_falha bot; erro "o bot não ficou saudável."; }
  ok "bot saudável"
}

cria_no_openwa() {
  titulo "OpenWA: sessão, chave do bot e webhook"
  local nome sid="" key cfg
  nome="$(env_get PROJETO)"
  ow POST /api/sessions "$(jq -nc --arg n "$nome" '{name: $n}')"
  case "$OW_COD" in
    201|200) sid="$(ow_json .id)" ;;
    409) ow_fim; ow GET /api/sessions
         sid="$(jq -r --arg n "$nome" "$JQ_LISTA"' | .[] | select(.name == $n) | .id' <"$OW_RESP" 2>/dev/null | head -n1)" ;;
    *) local m; m="$(ow_json .message)"; ow_fim; erro "o OpenWA recusou criar a sessão (HTTP $OW_COD): $m" ;;
  esac
  ow_fim
  [ -n "$sid" ] && [ "$sid" != null ] || erro "não consegui o ID da sessão."
  ok "sessão $nome ($sid)"
  cfg="$PASTA/data/config.json"
  if [ -z "$(jq -r '.api_key // ""' "$cfg")" ]; then
    ow POST /api/auth/api-keys "$(jq -nc --arg n "$nome-bot" --arg s "$sid" '{name: $n, role: "operator", allowedSessions: [$s]}')"
    [ "$OW_COD" = 201 ] || [ "$OW_COD" = 200 ] || { local m; m="$(ow_json .message)"; ow_fim; erro "o OpenWA recusou criar a chave do bot (HTTP $OW_COD): $m"; }
    key="$(ow_json .apiKey)"; ow_fim
    [ -n "$key" ] && [ "$key" != null ] || erro "o OpenWA não devolveu a chave do bot."
    jq --arg k "$key" --arg s "$sid" '.api_key = $k | .session_id = $s' "$cfg" | grava_arquivo "$cfg" 600 "$BOT_UID:$BOT_GID"
    key=""
    ok "chave operator do bot criada (só esta sessão) e gravada em data/config.json"
  else
    jq --arg s "$sid" '.session_id = $s' "$cfg" | grava_arquivo "$cfg" 600 "$BOT_UID:$BOT_GID"
  fi
  dc restart bot >/dev/null 2>&1
  espera_saude bot 120 || { mostra_log_falha bot; erro "o bot não ficou saudável."; }
  webhook_confere "$sid" corrige
}

webhook_confere() { # webhook_confere sessão [corrige]
  local sid="$1" corrige="${2:-}" tok url eventos wid ativos
  tok="$(jq -r .token "$PASTA/data/config.json")"
  url="http://bot:${LISTEN_PORT}/hook/${tok}"
  eventos='["message.received","message.sent","poll.vote"]'
  ow GET "/api/sessions/$sid/webhooks"
  [ "$OW_COD" = 200 ] || { ow_fim; aviso "não consegui listar os webhooks (HTTP $OW_COD)."; return 1; }
  wid="$(jq -r --arg u "$url" "$JQ_LISTA"' | [.[] | select(.url == $u)][0].id // ""' <"$OW_RESP")"
  ativos="$(jq -r --arg u "$url" "$JQ_LISTA"' | [.[] | select(.url == $u)][0] | ((.active // false) and ((.events // []) as $e | ["message.received","message.sent","poll.vote"] | all(. as $x | $e | index($x))))' <"$OW_RESP")"
  ow_fim
  if [ -n "$wid" ] && [ "$ativos" = true ]; then ok "webhook do bot ativo, com os 3 eventos"; return 0; fi
  [ -n "$corrige" ] || { aviso "webhook do bot ausente ou incompleto"; return 1; }
  if [ -n "$wid" ]; then
    ow PUT "/api/sessions/$sid/webhooks/$wid" "$(jq -nc --argjson e "$eventos" '{events: $e, active: true}')"
  else
    ow POST "/api/sessions/$sid/webhooks" "$(jq -nc --arg u "$url" --argjson e "$eventos" '{url: $u, events: $e, retryCount: 3}')"
  fi
  case "$OW_COD" in 200|201) ow_fim; ok "webhook do bot criado (message.received, message.sent, poll.vote)" ;;
    *) local m; m="$(ow_json .message)"; ow_fim; erro "o OpenWA recusou o webhook (HTTP $OW_COD): $m" ;; esac
}

sobe_painel() {
  titulo "Painel"
  dc up -d --pull missing >/dev/null 2>&1 || dc up -d --pull missing
  espera_saude painel 120 || { mostra_log_falha painel; erro "o painel não ficou saudável."; }
  ok "painel saudável"
}

# ------------------------------------------------------------------ Chatwoot
chatwoot_instala() {
  titulo "Chatwoot"
  local senha arq res sid conta caixa agentes_json="[]" a nome email
  dc up -d --pull missing chatwoot-db chatwoot-redis >/dev/null 2>&1 || dc up -d --pull missing chatwoot-db chatwoot-redis
  espera_saude chatwoot-db 180 || { mostra_log_falha chatwoot-db; erro "o banco do Chatwoot não subiu."; }
  espera_saude chatwoot-redis 120 || { mostra_log_falha chatwoot-redis; erro "o Redis do Chatwoot não subiu."; }
  info "preparando o banco do Chatwoot (pode levar alguns minutos)"
  dc run --rm -T chatwoot bundle exec rails db:chatwoot_prepare >/dev/null 2>"$PASTA/.chatwoot-prepare.log" \
    || { mascara <"$PASTA/.chatwoot-prepare.log" | tail -n 20 >&2; erro "falhou o db:chatwoot_prepare do Chatwoot."; }
  rm -f "$PASTA/.chatwoot-prepare.log"
  dc up -d chatwoot chatwoot-sidekiq >/dev/null 2>&1 || dc up -d chatwoot chatwoot-sidekiq
  espera_saude chatwoot 420 || { mostra_log_falha chatwoot; erro "o Chatwoot não ficou saudável."; }
  ok "Chatwoot no ar"

  # administrador, agentes, caixa de entrada API e webhooks (pelo rails runner, dentro do container)
  arq="$PASTA/segredos/chatwoot_admin.txt"
  if [ -f "$arq" ]; then senha="$(awk -F': ' '/^senha:/{print $2; exit}' "$arq")"; else senha="$(senha_forte)"; fi
  local linhas="usuário: $BOT_CW_EMAIL"$'\n'"senha: $senha"
  if [ -n "${BOT_CW_AGENTES:-}" ]; then
    IFS=';' read -ra lista <<<"$BOT_CW_AGENTES"
    for a in "${lista[@]}"; do
      nome="$(printf '%s' "$a" | sed -E 's/<.*//; s/^ +| +$//g')"; email="$(printf '%s' "$a" | sed -nE 's/.*<([^>]+)>.*/\1/p')"
      [ -n "$email" ] || continue
      local sa=""; [ ! -f "$arq" ] || sa="$(awk -v e="$email" -F': ' '$1=="agente "e{print $2; exit}' "$arq" 2>/dev/null || true)"
      [ -n "$sa" ] || sa="$(senha_forte)"
      agentes_json="$(jq -c --arg n "${nome:-$email}" --arg e "$email" --arg s "$sa" '. + [{nome: $n, email: $e, senha: $s}]' <<<"$agentes_json")"
      linhas="$linhas"$'\n'"agente $email: $sa"
    done
  fi
  printf 'Chatwoot (%s)\n%s\n' "$(env_get CHATWOOT_URL)" "$linhas" | grava_arquivo "$arq" 600 root:root
  local tok; tok="$(jq -r .token "$PASTA/data/config.json")"
  jq -n --arg conta "$BOT_MARCA" --arg nome "$BOT_CW_NOME" --arg email "$BOT_CW_EMAIL" --arg senha "$senha" \
        --arg caixa "WhatsApp" --argjson agentes "$agentes_json" \
        --arg url_bot "http://bot:${LISTEN_PORT}/chatwoot/${tok}" \
        --arg url_openwa "http://openwa:2785/api/ingress/chatwoot-adapter/main/chatwoot" \
        '{conta: $conta, nome: $nome, email: $email, senha: $senha, caixa: $caixa, agentes: $agentes, url_bot: $url_bot, url_openwa: $url_openwa}' \
    | grava_arquivo "$PASTA/chatwoot/storage/.bot-setup.json" 600 root:root
  cat >"$PASTA/chatwoot/storage/.bot-setup.rb" <<'RUBY'
require 'json'
p = JSON.parse(File.read('/app/storage/.bot-setup.json'))
acc = Account.find_by(name: p['conta']) || Account.create!(name: p['conta'], locale: 'pt_BR')
def usuario(acc, nome, email, senha, papel, superadmin)
  u = User.find_by(email: email)
  if u.nil?
    klass = superadmin ? SuperAdmin : User
    u = klass.new(name: nome, email: email, password: senha, password_confirmation: senha)
    u.skip_confirmation!
    u.save!
  end
  AccountUser.find_or_create_by!(account_id: acc.id, user_id: u.id) { |au| au.role = papel }
  u
end
adm = usuario(acc, p['nome'], p['email'], p['senha'], :administrator, true)
inbox = acc.inboxes.find_by(name: p['caixa'])
if inbox.nil?
  ch = Channel::Api.create!(account: acc)
  inbox = acc.inboxes.create!(name: p['caixa'], channel: ch)
end
membros = [adm] + (p['agentes'] || []).map { |a| usuario(acc, a['nome'], a['email'], a['senha'], :agent, false) }
membros.each { |u| InboxMember.find_or_create_by!(inbox_id: inbox.id, user_id: u.id) }
def gancho(acc, url, eventos)
  acc.webhooks.find_by(url: url) || acc.webhooks.create!(url: url, subscriptions: eventos)
end
wb = gancho(acc, p['url_bot'], %w[conversation_updated conversation_status_changed message_created])
wo = gancho(acc, p['url_openwa'], %w[message_created conversation_updated conversation_status_changed])
puts 'RESULTADO_JSON:' + { account_id: acc.id, inbox_id: inbox.id, token: adm.access_token.token,
                           secret_bot: wb.secret, secret_openwa: wo.secret }.to_json
RUBY
  chmod 600 "$PASTA/chatwoot/storage/.bot-setup.rb"
  res="$(dc exec -T chatwoot bundle exec rails runner /app/storage/.bot-setup.rb 2>/dev/null | sed -n 's/^RESULTADO_JSON://p' | tail -n1)" || true
  rm -f "$PASTA/chatwoot/storage/.bot-setup.rb" "$PASTA/chatwoot/storage/.bot-setup.json"
  [ -n "$res" ] || { mostra_log_falha chatwoot; erro "não consegui configurar o Chatwoot (conta, usuário, caixa e webhooks)."; }
  # o segredo do webhook do bot vai para o config.json (o bot confere a assinatura)
  local cfg="$PASTA/data/config.json"
  jq --arg s "$(jq -r .secret_bot <<<"$res")" '.chatwoot_secret = $s' "$cfg" | grava_arquivo "$cfg" 600 "$BOT_UID:$BOT_GID"
  jq '{account_id, inbox_id}' <<<"$res" | grava_arquivo "$PASTA/segredos/chatwoot_ids.json" 600 root:root
  ok "Chatwoot: conta, administrador, caixa de entrada API e webhooks (bot e OpenWA) configurados"
  dc restart bot >/dev/null 2>&1; espera_saude bot 120 || true

  # ligação com o WhatsApp: adaptador oficial do OpenWA (exige Chatwoot em HTTPS público)
  local url; url="$(env_get CHATWOOT_URL)"
  if [[ "$url" != https://* ]]; then
    aviso "o adaptador Chatwoot do OpenWA exige o Chatwoot em domínio público com HTTPS; sem isso as conversas do WhatsApp não chegam ao Chatwoot."
    echo "nao_ligado: Chatwoot sem HTTPS publico" | grava_arquivo "$PASTA/segredos/chatwoot_adaptador.txt" 600 root:root
    return 0
  fi
  sid="$(sessao_id)"
  local zip="https://github.com/rmyndharis/OpenWA-plugins/releases/download/chatwoot-adapter-v$(env_get CHATWOOT_ADAPTADOR_VERSAO)/chatwoot-adapter.zip#sha256=$(env_get CHATWOOT_ADAPTADOR_SHA256)"
  ow POST /api/plugins/install-url "$(jq -nc --arg u "$zip" '{url: $u}')"
  case "$OW_COD" in 200|201|409) ow_fim ;; *) local m; m="$(ow_json .message)"; ow_fim; erro "o OpenWA não instalou o adaptador Chatwoot (HTTP $OW_COD): $m" ;; esac
  ow POST /api/plugins/chatwoot-adapter/enable; ow_fim
  ow POST /api/integration/plugins/chatwoot-adapter/instances "$(jq -nc --arg s "$sid" --arg sec "$(jq -r .secret_openwa <<<"$res")" \
      --arg u "$url" --argjson a "$(jq .account_id <<<"$res")" --argjson i "$(jq .inbox_id <<<"$res")" --arg t "$(jq -r .token <<<"$res")" \
      '{instanceId: "main", sessionScope: $s, secret: $sec, config: {baseUrl: $u, apiToken: $t, accountId: $a, inboxId: $i}}')"
  case "$OW_COD" in
    200|201) ow_fim; echo "ligado" | grava_arquivo "$PASTA/segredos/chatwoot_adaptador.txt" 600 root:root
             ok "adaptador Chatwoot do OpenWA ligado (instância main)" ;;
    409) ow_fim; ok "adaptador Chatwoot do OpenWA já estava ligado" ;;
    *) local m; m="$(ow_json .message)"; ow_fim; aviso "o OpenWA recusou a instância do adaptador (HTTP $OW_COD): $m" ;;
  esac
}

# ------------------------------------------------------------------ agenda (Easy!Appointments)
ea_api() { # ea_api MÉTODO rota [json]  (Basic com o administrador, pela porta local)
  local metodo="$1" rota="$2" corpo="${3:-}" u s
  u="$(awk -F': ' '/^usuário:/{print $2; exit}' "$PASTA/segredos/agenda_admin.txt")"
  s="$(awk -F': ' '/^senha:/{print $2; exit}' "$PASTA/segredos/agenda_admin.txt")"
  OW_RESP="$(mktemp)"
  local args=(-sS -o "$OW_RESP" -w '%{http_code}' -X "$metodo" -H 'Content-Type: application/json' --max-time 60)
  [ -n "$corpo" ] && args+=(--data-binary "$corpo")
  OW_COD="$(printf 'user = "%s:%s"\n' "$u" "$s" | curl -K - "${args[@]}" "http://$(env_get AGENDA_IP):$(env_get AGENDA_PORTA)/index.php/api/v1$rota" 2>/dev/null || true)"
  OW_COD="${OW_COD:-000}"
}

agenda_instala() {
  titulo "Agenda (Easy!Appointments)"
  local arq="$PASTA/segredos/agenda_admin.txt" saida senha tok sid pid dias ini fim pi pf plano
  dc up -d --pull missing agenda-db >/dev/null 2>&1 || dc up -d --pull missing agenda-db
  # o MySQL demora alguns minutos na primeira subida (inicialização do banco), sobretudo em VM pequena
  espera_saude agenda-db 600 || { mostra_log_falha agenda-db; erro "o banco da agenda não subiu."; }
  dc up -d agenda >/dev/null 2>&1 || dc up -d agenda
  espera_saude agenda 600 || { mostra_log_falha agenda; erro "a agenda não ficou saudável."; }
  if [ ! -f "$arq" ]; then
    saida="$(dc exec -T agenda php index.php console install 2>&1)" || { printf '%s\n' "$saida" | mascara | tail -n 15 >&2; erro "a instalação do Easy!Appointments falhou."; }
    senha="$(printf '%s' "$saida" | sed -nE 's/.*"administrator" \/ "([^"]+)".*/\1/p' | head -n1)"
    [ -n "$senha" ] || { printf '%s\n' "$saida" | mascara | tail -n 15 >&2; erro "não achei a senha do administrador do Easy!Appointments na saída da instalação."; }
    printf 'Easy!Appointments (%s)\nusuário: administrator\nsenha: %s\n' "$(env_get AGENDA_URL)" "$senha" | grava_arquivo "$arq" 600 root:root
    senha=""
  fi
  ok "Easy!Appointments instalado (administrador em segredos/agenda_admin.txt)"
  # token da API para o bot
  tok="$(aleatorio 24)"
  ea_api PUT /settings/api_token "$(jq -nc --arg v "$tok" '{name: "api_token", value: $v}')"
  case "$OW_COD" in 200|201) ow_fim ;; *) local m; m="$(head -c 300 "$OW_RESP" | mascara)"; ow_fim; erro "o Easy!Appointments não aceitou o token da API (HTTP $OW_COD): $m" ;; esac
  # serviço e atendente (tira os exemplos da instalação)
  ea_api GET '/services?length=100'; sid="$(jq -r --arg n "$BOT_AG_SERVICO" '[.[] | select(.name == $n)][0].id // ""' <"$OW_RESP" 2>/dev/null)"; ow_fim
  if [ -z "$sid" ]; then
    ea_api POST /services "$(jq -nc --arg n "$BOT_AG_SERVICO" --argjson d "$BOT_AG_DURACAO" \
      '{name: $n, duration: $d, price: 0, currency: "BRL", availabilitiesType: "flexible", attendantsNumber: 1}')"
    sid="$(ow_json .id)"; local c1="$OW_COD"; ow_fim
    [ -n "$sid" ] && [ "$sid" != null ] || erro "o Easy!Appointments não criou o serviço (HTTP $c1)."
  fi
  ini="${BOT_AG_HORARIO%-*}"; fim="${BOT_AG_HORARIO#*-}"
  local pausas='[]'
  if [ -n "${BOT_AG_PAUSA:-}" ]; then pi="${BOT_AG_PAUSA%-*}"; pf="${BOT_AG_PAUSA#*-}"; pausas="$(jq -nc --arg a "$pi" --arg b "$pf" '[{start: $a, end: $b}]')"; fi
  dias='["monday","tuesday","wednesday","thursday","friday"]'; [ "$BOT_AG_DIAS" = seg-sab ] && dias='["monday","tuesday","wednesday","thursday","friday","saturday"]'
  plano="$(jq -nc --argjson d "$dias" --arg i "$ini" --arg f "$fim" --argjson p "$pausas" \
    '["monday","tuesday","wednesday","thursday","friday","saturday","sunday"] | map({(.): (if (. as $x | $d | index($x)) then {start: $i, end: $f, breaks: $p} else null end)}) | add')"
  ea_api GET '/providers?length=100'; pid="$(jq -r --arg e "$BOT_AG_EMAIL" '[.[] | select(.email == $e)][0].id // ""' <"$OW_RESP" 2>/dev/null)"; ow_fim
  if [ -z "$pid" ]; then
    local nm="${BOT_AG_ATENDENTE% *}" sb="${BOT_AG_ATENDENTE##* }"; [ "$nm" != "$BOT_AG_ATENDENTE" ] || sb="."
    ea_api POST /providers "$(jq -nc --arg fn "$nm" --arg ln "$sb" --arg e "$BOT_AG_EMAIL" --argjson s "$sid" --argjson wp "$plano" \
      --arg u "atendente$(aleatorio 3)" --arg pw "$(senha_forte)" --arg tz "$BOT_TZ" \
      '{firstName: $fn, lastName: $ln, email: $e, phone: "0000000000", services: [$s], timezone: $tz,
        settings: {username: $u, password: $pw, workingPlan: $wp, notifications: false, googleSync: false,
                   syncPastDays: 30, syncFutureDays: 90, calendarView: "default"}}')"
    pid="$(ow_json .id)"; local c2="$OW_COD" m2; m2="$(head -c 300 "$OW_RESP" | mascara)"; ow_fim
    [ -n "$pid" ] && [ "$pid" != null ] || erro "o Easy!Appointments não criou o atendente (HTTP $c2): $m2"
  fi
  # exemplos criados pela instalação do Easy (Jane Doe, Service, James Doe)
  ea_api GET '/providers?length=100'; for x in $(jq -r '.[] | select(.email == "jane@example.org") | .id' <"$OW_RESP" 2>/dev/null); do ow_fim; ea_api DELETE "/providers/$x"; done; ow_fim
  ea_api GET '/services?length=100'; for x in $(jq -r --arg n "$BOT_AG_SERVICO" '.[] | select(.name == "Service" and $n != "Service") | .id' <"$OW_RESP" 2>/dev/null); do ow_fim; ea_api DELETE "/services/$x"; done; ow_fim
  ea_api GET '/customers?length=100'; for x in $(jq -r '.[] | select(.email == "james@example.org") | .id' <"$OW_RESP" 2>/dev/null); do ow_fim; ea_api DELETE "/customers/$x"; done; ow_fim
  # ea.json do bot (o agendamento aparece no menu quando o fluxo tiver a opção de agenda)
  jq -n --arg t "$tok" --argjson p "$pid" --argjson s "$sid" \
    '{enabled: true, base_url: "http://agenda/index.php/api/v1", auth: "token", token: $t, provider_id: $p, service_id: $s,
      timeout: 20, tz_offset: -3, max_days: 60, noon_start: 12, afternoon_start: 14, page_size: 8}' \
    | grava_arquivo "$PASTA/data/ea.json" 600 "$BOT_UID:$BOT_GID"
  tok=""
  ok "agenda: serviço \"$BOT_AG_SERVICO\" ($BOT_AG_DURACAO min), atendente $BOT_AG_ATENDENTE, $BOT_AG_DIAS $BOT_AG_HORARIO; data/ea.json do bot gravado"
}

# ------------------------------------------------------------------ e-mail
grava_smtp() {
  [ -n "${BOT_SMTP_HOST:-}" ] || return 0
  if [ -n "${BOT_SMTP_USUARIO:-}" ] && [ -z "${BOT_SMTP_SENHA:-}" ]; then
    [ "$SIM" != 1 ] || erro "falta BOT_SMTP_SENHA"
    pergunta_secreta BOT_SMTP_SENHA "Senha SMTP (não aparece na tela)"
  fi
  jq -n --arg h "$BOT_SMTP_HOST" --argjson p "${BOT_SMTP_PORTA:-587}" --arg s "${BOT_SMTP_SEG:-starttls}" \
        --arg u "${BOT_SMTP_USUARIO:-}" --arg pw "${BOT_SMTP_SENHA:-}" --arg f "$BOT_SMTP_REMETENTE" \
        '{host: $h, port: $p, security: $s, user: $u, password: $pw, from: $f}' \
    | grava_arquivo "$PASTA/data/smtp.json" 600 "$BOT_UID:$BOT_GID"
  ok "SMTP gravado em data/smtp.json (600)"
}

# ------------------------------------------------------------------ QR Code / pareamento
sessao_id() { jq -r '.session_id // ""' "$PASTA/data/config.json"; }
sessao_status() { ow GET "/api/sessions/$1"; local s; s="$(ow_json .status)"; ow_fim; printf '%s' "$s"; }

# O QR Code só cabe como blocos UTF-8 (meia altura): n módulos = n colunas e (n+1)/2 linhas, mais ~5 linhas de texto.
# Em modo só com cores (ANSI) seriam 2n colunas e n linhas, o que não cabe em tela nenhuma comum. Terminal sem
# UTF-8 (acentos trocados) mostra os blocos quebrados. Nesses casos o caminho é o código de 8 letras.
QR_MOTIVO=""
tela_cabe_qr() { # tela_cabe_qr [módulos]  (sem o número, usa 65, o maior QR do WhatsApp)
  local n="${1:-65}" lin="" col="" nl nc
  QR_MOTIVO=""
  if [ "$SEM_ACENTO" = 1 ]; then QR_MOTIVO="este terminal não mostra direito os blocos do QR Code"; return 1; fi
  read -r lin col < <(stty size </dev/tty 2>/dev/null) || true
  if [[ "$lin" =~ ^[0-9]+$ ]] && [[ "$col" =~ ^[0-9]+$ ]]; then
    nl=$(( (n + 1) / 2 + 5 )); nc=$n
    if [ "$lin" -lt "$nl" ] || [ "$col" -lt "$nc" ]; then
      QR_MOTIVO="o QR Code precisa de $nl linhas por $nc colunas e esta tela tem $lin por $col"; return 1
    fi
  fi
  return 0
}

conectar_whatsapp() {
  local sid modo st t=0 ultimo="" qr png avisou_qr=0
  sid="$(sessao_id)"; [ -n "$sid" ] || erro "sessão não encontrada no config.json."
  titulo "Conectar o WhatsApp"
  st="$(sessao_status "$sid")"
  if [ "$st" = ready ]; then ok "o WhatsApp já está conectado."; return 0; fi
  modo="${BOT_CONECTAR:-}"
  if [ -z "$modo" ]; then
    if [ "$SIM" = 1 ] || [ -z "$TTY" ]; then modo=depois; else
      local pe=1
      if ! tela_cabe_qr; then pe=2; aviso "$QR_MOTIVO. Por isso o padrão passou para a opção 2, o código de 8 letras, que funciona em qualquer tela."; fi
      sa_filtro >"$TTY" <<'EOF'
Como ligar o número do WhatsApp ao bot?
  1) QR Code aqui no terminal: WhatsApp > Aparelhos conectados > Conectar aparelho
  2) Código de 8 letras: WhatsApp > Aparelhos conectados > Conectar com número de telefone
  3) Depois (sudo bash install.sh --conectar)
EOF
      local e=""; pergunta e "Escolha" "$pe"
      case "$e" in 2) modo=codigo ;; 3) modo=depois ;; *) modo=qr ;; esac
    fi
  fi
  if [ "$modo" = depois ]; then info "Para conectar depois: sudo bash $PASTA/install.sh --conectar"; return 0; fi
  ow POST "/api/sessions/$sid/start"; ow_fim   # 400 = já iniciada: tudo bem
  if [ "$modo" = codigo ]; then
    local fone=""; pergunta fone "Número do WhatsApp que será o do bot, com DDD" ""
    fone="$(printf '%s' "$fone" | tr -cd '0-9')"; { [ "${#fone}" -eq 10 ] || [ "${#fone}" -eq 11 ]; } && fone="55$fone"
    while [ "$t" -lt 60 ]; do st="$(sessao_status "$sid")"; [ "$st" = qr_ready ] && break; sleep 3; t=$((t + 3)); done
    ow POST "/api/sessions/$sid/pairing-code" "$(jq -nc --arg p "$fone" '{phoneNumber: $p}')"
    local cod; cod="$(ow_json .pairingCode)"; local c2="$OW_COD"; ow_fim
    [ "$c2" = 201 ] || [ "$c2" = 200 ] || erro "o OpenWA não gerou o código (HTTP $c2). Tente o QR: --conectar"
    printf '\n   %s: %s%s%s\n\n' "$(sa "Código de pareamento")" "$C_T" "$cod" "$C_0" >"$SAIDA_TTY"
  fi
  t=0
  while [ "$t" -lt 300 ]; do
    st="$(sessao_status "$sid")"
    case "$st" in
      ready) printf '\n' >&2; ok "WhatsApp conectado."; return 0 ;;
      failed|action_required) mostra_log_falha openwa; erro "a sessão ficou '$st'." ;;
      qr_ready)
        if [ "$modo" = qr ]; then
          ow GET "/api/sessions/$sid/qr"; qr="$(ow_json .qrCode)"; ow_fim
          if [ -n "$qr" ] && [ "$qr" != null ] && [ "$qr" != "$ultimo" ]; then
            ultimo="$qr"; png="$PASTA/qr.png"
            printf '%s' "${qr#data:image/png;base64,}" | base64 -d >"$png" 2>/dev/null || true
            local txt; txt="$(zbarimg -q --raw "$png" 2>/dev/null | head -n1)" || true
            if [ -n "$txt" ]; then
              if tela_cabe_qr "$(qrencode -t ASCII -m 2 "$txt" 2>/dev/null | wc -l)"; then
                printf '\e[2J\e[H' >"$SAIDA_TTY"
                printf 'Escaneie com o WhatsApp do número do bot (Aparelhos conectados > Conectar aparelho).\nO código muda sozinho a cada ~20 s. Esperando a conexão...\n\n' | sa_filtro >"$SAIDA_TTY"
                qrencode -t ANSIUTF8 -m 2 "$txt" >"$SAIDA_TTY"
              elif [ "$avisou_qr" = 0 ]; then
                avisou_qr=1
                aviso "não vou desenhar o QR Code: $QR_MOTIVO."
                info "Para ligar o WhatsApp: rode  sudo bash $PASTA/install.sh --conectar  e escolha a opção 2 (código de 8 letras),"
                info "ou abra um terminal maior (por SSH, por exemplo) e escolha a opção 1."
                rm -f "$png"; return 0
              fi
              rm -f "$png"
            else
              aviso "não consegui desenhar o QR no terminal; a imagem está em $png"
            fi
          fi
        fi ;;
    esac
    sleep 4; t=$((t + 4))
  done
  rm -f "$PASTA/qr.png"
  aviso "tempo esgotado sem conexão. Para tentar de novo: sudo bash $PASTA/install.sh --conectar"
}

# ------------------------------------------------------------------ testes de fumaça
# Espera o bot registrar uma mensagem recebida do número de teste e uma resposta enviada (qualquer texto serve),
# só nas linhas novas do events.jsonl (depois de n0). Uma sessão recém-conectada pode demorar vários minutos para
# entregar as mensagens enquanto o OpenWA sincroniza o histórico, por isso a espera é longa e mostra o andamento.
ESPERA_REC=""; ESPERA_ENV=""
espera_oi() { # espera_oi arquivo máscara n0 segundos   (ESPERA_PASSO = segundos entre as conferências, padrão 3)
  local ev="$1" mask="$2" n0="$3" lim="$4" passo="${ESPERA_PASSO:-3}" t=0
  ESPERA_REC=""; ESPERA_ENV=""
  while [ "$t" -lt "$lim" ]; do
    if [ -f "$ev" ]; then
      ESPERA_REC="$(tail -n +"$((n0 + 1))" "$ev" | jq -c --arg c "$mask" 'select(.c == $c and .k == "recebida")' 2>/dev/null | head -n1)"
      ESPERA_ENV="$(tail -n +"$((n0 + 1))" "$ev" | jq -c --arg c "$mask" 'select(.c == $c and .k == "enviada" and (.status == 200 or .status == 201))' 2>/dev/null | head -n1)"
      [ -n "$ESPERA_REC" ] && [ -n "$ESPERA_ENV" ] && return 0
    fi
    sleep "$passo"; t=$((t + passo))
    if [ "$((t % 60))" -lt "$passo" ]; then
      if [ -n "$ESPERA_REC" ]; then info "o bot já recebeu a mensagem; esperando a resposta ($((t / 60)) de $((lim / 60)) min)..."
      else info "ainda esperando a mensagem ($((t / 60)) de $((lim / 60)) min); na primeira conexão o OpenWA pode demorar a sincronizar..."; fi
    fi
  done
  return 1
}

fumaca_whatsapp() {
  local sid st num mask ev n0
  sid="$(sessao_id)"; st="$(sessao_status "$sid")"
  [ "$st" = ready ] || { info "teste do WhatsApp pulado: a sessão não está conectada ($st)."; return 0; }
  num="$(jq -r '.geral[0] // ""' "$PASTA/data/access.json")"
  titulo "Teste de fumaça do WhatsApp"
  info "Mande \"oi\" (ou qualquer mensagem) do número de teste (+$num) para o número do bot."
  info "O bot responde com mensagens REAIS (saudação e menu) para esse número."
  info "Logo depois de conectar, o WhatsApp pode levar alguns minutos para entregar as mensagens ao bot."
  local r="${BOT_TESTE_WHATSAPP:-}"
  if [ -n "$r" ]; then [ "$(sim_nao "$r")" = sim ] || { info "teste do WhatsApp não feito (BOT_TESTE_WHATSAPP)"; return 0; }
  elif [ "$SIM" = 1 ] || [ -z "$TTY" ]; then info "teste do WhatsApp não feito (instalação sem perguntas)"; return 0
  else confirma "Fazer o teste agora?" || { info "teste do WhatsApp não feito"; return 0; }; fi
  mask="${num:0:4}$(printf '%*s' $((${#num} - 8)) '' | tr ' ' '*')${num: -4}"
  ev="$PASTA/data/events.jsonl"; n0="$( [ -f "$ev" ] && wc -l <"$ev" || echo 0)"
  local lim="${BOT_TESTE_ESPERA:-600}"
  [[ "$lim" =~ ^[0-9]+$ ]] || lim=600
  info "esperando a mensagem (até $((lim / 60)) minutos; termina assim que o bot responder)..."
  if espera_oi "$ev" "$mask" "$n0" "$lim"; then ok "WhatsApp: o bot recebeu a mensagem e respondeu"; return 0; fi
  if [ -z "$ESPERA_REC" ]; then
    aviso "WhatsApp: nenhuma mensagem do número de teste chegou ao bot em $((lim / 60)) minutos."
    info "Confira se mandou do número +$num para o número do bot. Se mandou, o OpenWA pode ainda estar sincronizando:"
    info "o bot responde sozinho quando a mensagem chegar. Para repetir o teste: sudo bash $PASTA/install.sh --conectar"
    mostra_log_falha openwa bot
  else
    aviso "WhatsApp: a mensagem chegou ao bot, mas a resposta não saiu."; mostra_log_falha bot openwa
  fi
  return 0
}

fumaca_email() {
  [ -f "$PASTA/data/smtp.json" ] || return 0
  [ -n "${BOT_ADMIN_EMAIL:-}" ] || { info "teste de e-mail pulado: sem e-mail do administrador."; return 0; }
  titulo "Teste de fumaça do e-mail"
  local saida
  if saida="$(dc exec -T painel python -c 'import sys, users
users.send_email(sys.argv[1], "Teste do bot de WhatsApp", "E-mail de teste da instalação do bot. Se chegou, o SMTP do painel funciona.")' "$BOT_ADMIN_EMAIL" 2>&1)"; then
    ok "e-mail de teste enviado para $BOT_ADMIN_EMAIL (confira a caixa de entrada)"
  else
    aviso "o e-mail de teste falhou:"; printf '%s\n' "$saida" | tail -n 3 | mascara >&2
  fi
  return 0
}

# ------------------------------------------------------------------ INSTALACAO.md
gera_instalacao_md() {
  local ac pp painel cw ag
  ac="$(env_get ACESSO)"; pp="$(env_get PAINEL_PORTA)"
  case "$ac" in
    local) painel="http://$(env_get PAINEL_IP):$pp/admin" ;;
    dominio) painel="https://$(env_get DOMINIO)/admin" ;;
    *) painel="http://127.0.0.1:$pp/admin (túnel: ssh -L $pp:127.0.0.1:$pp <servidor>)" ;;
  esac
  {
    echo "# Instalação do bot de WhatsApp: $(env_get PROJETO)"
    echo
    echo "Gerado pelo instalador em $(date '+%d/%m/%Y %H:%M'). **Não tem senhas nem chaves**: diz onde elas ficam no servidor."
    echo
    echo "## Versões"
    echo "- Pacote (bot e painel): \`$(env_get BOT_VERSAO)\`"
    echo "- OpenWA: \`$(env_get OPENWA_VERSAO)\` (motor \`$(env_get ENGINE_TYPE)\`)"
    [ "$(env_get CHATWOOT)" != sim ] || echo "- Chatwoot: \`$(env_get CHATWOOT_VERSAO)\`"
    [ "$(env_get AGENDA)" != sim ] || echo "- Easy!Appointments: \`$(env_get AGENDA_VERSAO)\`"
    echo "- Fuso: \`$(env_get TZ)\`"
    echo
    echo "## Endereços"
    echo "- Painel do bot: $painel"
    echo "- OpenWA (painel e API): \`http://127.0.0.1:$(env_get OPENWA_PORTA)\`, só no servidor (túnel: \`ssh -L 2785:127.0.0.1:$(env_get OPENWA_PORTA) <servidor>\`)"
    if [ "$(env_get CHATWOOT)" = sim ]; then
      echo "- Chatwoot: $(env_get CHATWOOT_URL)"
      echo "- Ligação Chatwoot ↔ WhatsApp (adaptador do OpenWA): $(cat "$PASTA/segredos/chatwoot_adaptador.txt" 2>/dev/null || echo 'não configurada')"
    fi
    [ "$(env_get AGENDA)" != sim ] || echo "- Agenda (Easy!Appointments): $(env_get AGENDA_URL)"
    [ "$ac" != local ] || echo "- Acesso: só a rede \`$(env_get LAN_REDE)\` abre as portas (firewall \`$(env_get PROJETO)-firewall\`)."
    echo
    echo "## Onde ficam as chaves e senhas (no servidor, só root)"
    echo "- \`$PASTA/.env\`: chave de administrador do OpenWA (OPENWA_MASTER_KEY) e as senhas dos bancos. Ver a chave: \`sudo bash $PASTA/install.sh --mostrar-chave\`."
    echo "- \`$PASTA/data/config.json\`: chave do bot no OpenWA (operator, só esta sessão) e token do webhook."
    echo "- \`$PASTA/data/admin_initial.txt\`: senha provisória do usuário \`admin\` do painel (troque no primeiro acesso e apague o arquivo)."
    [ ! -f "$PASTA/data/smtp.json" ] || echo "- \`$PASTA/data/smtp.json\`: SMTP do painel (com a senha)."
    [ "$(env_get CHATWOOT)" != sim ] || echo "- \`$PASTA/segredos/chatwoot_admin.txt\`: login e senha do administrador e dos atendentes do Chatwoot."
    [ "$(env_get AGENDA)" != sim ] || echo "- \`$PASTA/segredos/agenda_admin.txt\`: login e senha do administrador do Easy!Appointments; o token da API do bot fica em \`data/ea.json\`."
    echo "- O token do GHCR **não** fica guardado: o login é desfeito depois do download. Ele é pedido de novo a cada \`--atualizar\`."
    echo
    echo "## Comandos (no servidor, como root)"
    echo "- Estado: \`sudo bash $PASTA/install.sh --estado\`"
    echo "- Conectar o WhatsApp (QR): \`sudo bash $PASTA/install.sh --conectar\`"
    echo "- Atualizar: \`sudo bash $PASTA/install.sh --atualizar --versao X\` (faz backup antes)"
    echo "- Voltar a versão anterior e o backup: \`sudo bash $PASTA/install.sh --voltar\`"
    echo "- Backup: \`sudo bash $PASTA/install.sh --backup\` (arquivos em \`$PASTA/backups/\`; são segredo)"
    echo "- Diagnóstico (sem segredos): \`sudo bash $PASTA/install.sh --diagnostico\`"
    echo "- Logs: \`sudo docker compose --project-directory $PASTA logs -f bot\`"
    echo
    echo "## Quem o bot atende"
    echo "- Enquanto o fluxo e os textos não estão prontos, só o número de teste. Para liberar: painel, aba Acesso, \"Todos os menus (geral)\", botão \"Liberar o bot para todos\" (só administrador)."
    echo
    echo "## Risco de banimento"
    echo "- Use número secundário, comece devagar e não faça disparo em massa. O uso é por conta e risco de quem instala (aviso lido em: ${BOT_LI_AVISO_EM:-?}, confirmado: ${BOT_LI_AVISO:-?})."
  } >"$PASTA/.instalacao.tmp"
  grava_arquivo "$PASTA/INSTALACAO.md" 600 root:root <"$PASTA/.instalacao.tmp"
  grava_arquivo "$PASTA/data/INSTALACAO.md" 600 "$BOT_UID:$BOT_GID" <"$PASTA/.instalacao.tmp"
  rm -f "$PASTA/.instalacao.tmp"
  ok "INSTALACAO.md gerado (também na aba Ajuda do painel, para administradores)"
}

# ------------------------------------------------------------------ resumo
mostra_resumo() {
  local senha=""
  titulo "Pronto"
  info "Resumo da instalação: $PASTA/INSTALACAO.md (também no painel, aba Ajuda)"
  grep -E '^- (Painel do bot:|Chatwoot: http|Agenda \(Easy)' "$PASTA/INSTALACAO.md" | sed 's/^- /   /' | sa_filtro >&2 || true
  if [ -f "$PASTA/data/admin_initial.txt" ]; then
    senha="$(awk -F': ' '/^senha:/{print $2}' "$PASTA/data/admin_initial.txt")"
    if [ "$SEM_SEGREDOS" = 1 ]; then info "Painel: usuário admin, senha provisória em $PASTA/data/admin_initial.txt"
    else info "Painel: usuário admin, senha provisória: $senha (troque no primeiro acesso)"; fi
  fi
  if [ "$SEM_SEGREDOS" != 1 ]; then
    [ ! -f "$PASTA/segredos/chatwoot_admin.txt" ] || { info "Chatwoot:"; sed 's/^/     /' "$PASTA/segredos/chatwoot_admin.txt" | sa_filtro >&2; }
    [ ! -f "$PASTA/segredos/agenda_admin.txt" ] || { info "Agenda:"; sed 's/^/     /' "$PASTA/segredos/agenda_admin.txt" | sa_filtro >&2; }
    info "Chave admin do OpenWA: $(env_get OPENWA_MASTER_KEY)   (de novo: --mostrar-chave)"
  else
    if [ "$(env_get CHATWOOT)" = sim ] || [ "$(env_get AGENDA)" = sim ]; then info "Senhas do Chatwoot e da agenda: $PASTA/segredos/"; fi
    info "Chave do OpenWA: sudo bash $PASTA/install.sh --mostrar-chave"
  fi
  info "Número atendido: só +$(jq -r '.geral[0] // "?"' "$PASTA/data/access.json")"
}

# ------------------------------------------------------------------ instalação nova (ou retomada)
instalar() {
  precisa_root
  confere_sistema
  requisitos_minimos
  local ret=""
  if ret="$(acha_retomada)"; then
    PASTA="$ret"
    titulo "Retomando a instalação em $PASTA"
    info "parou depois da etapa: $(tail -n1 "$PASTA/.etapas" 2>/dev/null || echo 'nenhuma')"
    if [ "$SIM" != 1 ] && [ -n "$TTY" ] && ! confirma "Retomar de onde parou, sem perguntar de novo?"; then
      erro "cancelado. Para começar do zero, apague $PASTA (não há nada em uso) e rode de novo."
    fi
    local versao_pedida="$VERSAO"
    carrega_respostas
    [ -z "$versao_pedida" ] || VERSAO="$versao_pedida"
  else
    [ -z "$VERSAO" ] || valida_versao "$VERSAO" || erro "versão inválida: $VERSAO"
    garante_basicos
    [ -n "$VERSAO" ] || usa_ultima_versao
    # o serial vem antes de todas as perguntas: sem licença válida, a instalação para aqui
    if [ -n "$(url_licenca)" ]; then
      LICENCA_SEM_GRAVAR=1 licenca_confere
    fi
    questionario
    mkdir -p "$PASTA"; chmod 700 "$PASTA"
    grava_respostas
    marca_etapa questionario
  fi
  pre_checagem
  monta_plano "$BOT_CHATWOOT" "$BOT_AGENDA"
  etapa licenca licenca_confere
  etapa relogio ajusta_relogio
  etapa dependencias instala_dependencias
  etapa imagem obtem_imagem "$IMAGEM_BOT:$VERSAO"
  etapa deploy extrai_deploy "$IMAGEM_BOT:$VERSAO" "$PASTA"
  etapa configuracao grava_configuracao
  etapa openwa sobe_openwa
  etapa openwa_api cria_no_openwa
  etapa firewall firewall_local
  [ "$BOT_CHATWOOT" != sim ] || etapa chatwoot chatwoot_instala
  [ "$BOT_AGENDA" != sim ] || etapa agenda agenda_instala
  etapa smtp grava_smtp
  etapa painel sobe_painel
  etapa whatsapp conectar_whatsapp
  etapa teste_whatsapp fumaca_whatsapp
  etapa teste_email fumaca_email
  gera_instalacao_md
  # a senha do SMTP já está em data/smtp.json: não precisa ficar também nas respostas
  BOT_SMTP_SENHA=""; grava_respostas
  info "instalação concluída: $(barra "${#ETAPAS_PLANO[@]}" "${#ETAPAS_PLANO[@]}")"
  marca_etapa fim
  mostra_resumo
}

# ------------------------------------------------------------------ instalação existente
acha_pasta() {
  if [ -n "$PASTA_ARG" ]; then PASTA="$PASTA_ARG"
  else
    local aqui; aqui="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || true)"
    if [ -n "$aqui" ] && [ -f "$aqui/.env" ]; then PASTA="$aqui"
    else
      local achadas=(/opt/bot-*/.env)
      [ -e "${achadas[0]}" ] || erro "não achei instalação. Use --pasta /opt/bot-<nome>."
      [ "${#achadas[@]}" -eq 1 ] || erro "há mais de uma instalação em /opt; use --pasta."
      PASTA="$(dirname "${achadas[0]}")"
    fi
  fi
  [ -f "$PASTA/.env" ] && [ -f "$PASTA/docker-compose.yml" ] || erro "$PASTA não tem uma instalação do bot."
}

fazer_backup() { # fazer_backup  -> deixa o caminho em BACKUP_ARQ
  BACKUP_ARQ="$PASTA/backups/$(env_get PROJETO)-$(date +%Y%m%d-%H%M%S).tar.gz"
  BACKUP_DATA="$(date '+%d/%m/%Y %H:%M')"
  titulo "Backup"
  if [ "$SEM_PARAR" != 1 ]; then
    info "parando os serviços por alguns segundos, para a cópia ficar consistente"
    dc stop >/dev/null 2>&1 || true
  fi
  if ! tar -C "$PASTA" --exclude=./backups -czf "$BACKUP_ARQ" . 2>/dev/null; then
    [ "$SEM_PARAR" = 1 ] || dc up -d >/dev/null 2>&1 || true
    erro "o tar falhou."
  fi
  chmod 600 "$BACKUP_ARQ"
  if [ "$SEM_PARAR" != 1 ]; then dc up -d >/dev/null 2>&1 || dc up -d; fi
  ok "backup: $BACKUP_ARQ ($(du -h "$BACKUP_ARQ" | cut -f1)). Tem as chaves e a sessão do WhatsApp: guarde como segredo."
}

espera_tudo() { # espera os serviços ativos ficarem saudáveis
  espera_saude openwa 300 && espera_saude bot 120 && espera_saude painel 120 || return 1
  [ "$(env_get CHATWOOT)" != sim ] || espera_saude chatwoot 420 || return 1
  [ "$(env_get AGENDA)" != sim ] || espera_saude agenda 240 || return 1
}

atualizar() {
  precisa_root; acha_pasta
  [ -n "$VERSAO" ] || erro "informe a versão: --versao X"
  valida_versao "$VERSAO" || erro "versão inválida: $VERSAO"
  [ -z "$OPENWA_FORCA" ] || valida_versao "$OPENWA_FORCA" || erro "versão do OpenWA inválida: $OPENWA_FORCA"
  local antiga tmp
  antiga="$(env_get BOT_VERSAO)"
  titulo "Atualizar $(env_get PROJETO): pacote $antiga -> $VERSAO"
  licenca_da_atualizacao
  obtem_imagem "$IMAGEM_BOT:$VERSAO"
  fazer_backup
  # guarda o que precisa para o --voltar
  { printf 'ANTIGA=%s\nNOVA=%s\nBACKUP=%s\nDATA=%q\n' "$antiga" "$VERSAO" "$BACKUP_ARQ" "$BACKUP_DATA"; } \
    | grava_arquivo "$PASTA/backups/ultima-atualizacao.env" 600 root:root
  tmp="$(mktemp -d)"
  extrai_deploy "$IMAGEM_BOT:$VERSAO" "$tmp"
  # o install.sh que está rodando não pode ser sobrescrito no lugar (o bash lê o script aos poucos):
  # o novo entra por renomeação, como um arquivo novo
  install -m 700 "$tmp/install.sh" "$PASTA/.install.sh.novo" && mv -f "$PASTA/.install.sh.novo" "$PASTA/install.sh"
  rm -f "$tmp/install.sh"
  cp -a "$tmp/." "$PASTA/"; rm -rf "$tmp"
  env_set BOT_VERSAO "$VERSAO"
  aplica_versoes
  [ "$(env_get ACESSO)" != dominio ] || gera_caddyfile
  if dc up -d --pull missing >/dev/null 2>&1 && espera_tudo; then
    ok "atualizado: pacote $VERSAO, OpenWA $(env_get OPENWA_VERSAO)"
    local sid; sid="$(sessao_id)"; [ -z "$sid" ] || webhook_confere "$sid" corrige || true
    gera_instalacao_md
    info "para voltar: sudo bash $PASTA/install.sh --voltar"
    return 0
  fi
  aviso "a versão nova não ficou saudável; voltando sozinho para $antiga"
  SIM=1 voltar_para_backup
  erro "atualização desfeita (voltou para $antiga). Veja: sudo bash $PASTA/install.sh --diagnostico"
}

voltar_para_backup() { # restaura o backup da última atualização (versão anterior + dados)
  local meta="$PASTA/backups/ultima-atualizacao.env" ANTIGA NOVA BACKUP DATA descarte
  [ -f "$meta" ] || erro "não há atualização para desfazer (falta backups/ultima-atualizacao.env)."
  # shellcheck disable=SC1090
  . "$meta"
  [ -f "$BACKUP" ] || erro "o backup $BACKUP não existe mais."
  titulo "Voltar para $ANTIGA (backup de $DATA)"
  info "A versão $NOVA sai, e os dados voltam a ser os do backup. O que mudou depois de $DATA se perde"
  info "(conversas em andamento, textos editados, usuários). Os dados atuais ficam guardados em backups/."
  confirma "Voltar agora?" || erro "cancelado."
  dc down >/dev/null 2>&1 || true
  descarte="$PASTA/backups/descartado-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$descarte"; chmod 700 "$descarte"
  local item
  for item in "$PASTA"/* "$PASTA"/.env "$PASTA"/.etapas; do
    [ -e "$item" ] || continue
    [ "$(basename "$item")" = backups ] && continue
    mv "$item" "$descarte/"
  done
  tar -C "$PASTA" -xzf "$BACKUP"
  [ -f "$PASTA/install.sh" ] || cp -a "$descarte/install.sh" "$PASTA/" 2>/dev/null || true
  rm -f "$meta"
  dc up -d --pull missing >/dev/null 2>&1 || dc up -d --pull missing
  espera_tudo || { aviso "depois de voltar, algum serviço não ficou saudável"; mostra_log_falha openwa bot painel; return 1; }
  ok "voltou para $(env_get BOT_VERSAO) com o backup de $DATA. Dados anteriores à volta: $descarte"
  firewall_local || true
}

diagnostico() {
  precisa_root; acha_pasta
  local arq="$PASTA/backups/diagnostico-$(date +%Y%m%d-%H%M%S).txt" s sid
  titulo "Diagnóstico"
  {
    echo "Diagnóstico de $(env_get PROJETO) em $(date '+%d/%m/%Y %H:%M:%S %Z'). Sem segredos; telefones mascarados."
    echo; echo "== Sistema"
    . /etc/os-release 2>/dev/null; echo "$PRETTY_NAME, $(uname -r), $(uname -m)"
    free -m | sed -n '1,2p'; df -h / | tail -n1
    timedatectl 2>/dev/null | grep -E 'Local time|synchronized|NTP' || true
    docker --version; docker compose version
    echo; echo "== .env (só os nomes e os valores que não são segredo)"
    sed -E 's/^([A-Z0-9_]*(KEY|SENHA|SECRET|TOKEN|PASS)[A-Z0-9_]*)=.*/\1=***/' "$PASTA/.env"
    echo; echo "== Serviços"
    dc ps -a --format 'table {{.Service}}\t{{.Image}}\t{{.State}}\t{{.Status}}'
    echo; echo "== Healthchecks (último resultado)"
    for s in $(dc ps --services 2>/dev/null); do
      local cid; cid="$(dc ps -q "$s")"; [ -n "$cid" ] || continue
      printf '%s: %s\n' "$s" "$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}} | {{with (index .State.Health.Log (len .State.Health.Log | add -1))}}{{.Output}}{{end}}{{else}}sem healthcheck ({{.State.Status}}){{end}}' "$cid" 2>/dev/null | tr '\n' ' ' | cut -c1-300)"
    done
    echo; echo "== WhatsApp"
    sid="$(sessao_id)"
    if [ -n "$sid" ]; then echo "sessão: $(sessao_status "$sid")"; webhook_confere "$sid" 2>&1 || true; fi
    echo; echo "== config.json (sem segredos)"
    jq 'with_entries(if (.key|test("key|token|secret|password";"i")) then .value = "***" else . end)' "$PASTA/data/config.json" 2>/dev/null || true
    echo "access.json: $(jq -c '{geral: ((.geral // []) | length | tostring + " número(s)")}' "$PASTA/data/access.json" 2>/dev/null)"
    for s in $(dc ps --services 2>/dev/null); do
      echo; echo "== Log: $s (últimas 150 linhas)"
      dc logs --no-color --tail 150 "$s" 2>&1 || true
    done
  } 2>&1 | mascara >"$PASTA/.diag.tmp"
  grava_arquivo "$arq" 600 root:root <"$PASTA/.diag.tmp"; rm -f "$PASTA/.diag.tmp"
  ok "diagnóstico: $arq ($(du -h "$arq" | cut -f1)). Revise antes de enviar a alguém."
}

mostrar_chave() {
  precisa_root; acha_pasta
  printf 'Chave admin do OpenWA: %s\n' "$(env_get OPENWA_MASTER_KEY)"
  printf 'Painel do OpenWA: http://127.0.0.1:%s (neste servidor; de fora: ssh -L 2785:127.0.0.1:%s <servidor>)\n' \
    "$(env_get OPENWA_PORTA)" "$(env_get OPENWA_PORTA)"
}

estado() {
  precisa_root; acha_pasta
  titulo "$(env_get PROJETO): pacote $(env_get BOT_VERSAO), OpenWA $(env_get OPENWA_VERSAO) ($(env_get ENGINE_TYPE))"
  # fase da instalação (as etapas são gravadas em .etapas, uma por linha)
  monta_plano "$(env_get CHATWOOT)" "$(env_get AGENDA)"
  local e prox=""
  for e in "${ETAPAS_PLANO[@]}"; do etapa_feita "$e" || { prox="$e"; break; }; done
  info "instalação: $(barra "$(feitas_do_plano)" "${#ETAPAS_PLANO[@]}")"
  if [ -n "$prox" ]; then info "fase atual: parada em \"${ETAPA_NOME[$prox]}\" (rode o instalador de novo para retomar)"
  else info "fase atual: instalação concluída"; fi
  [ ! -f "$PASTA/data/licenca.json" ] ||
    info "licença: $(dc exec -T bot python licenca_cliente.py estado 2>/dev/null || echo 'não consegui consultar o bot')"
  info "serviços agora:"
  dc ps --format 'table {{.Service}}\t{{.State}}\t{{.Status}}'
  local sid; sid="$(sessao_id)"
  if [ -n "$sid" ]; then
    info "sessão do WhatsApp: $(sessao_status "$sid")"
    webhook_confere "$sid" || true
  fi
}

# ------------------------------------------------------------------ desinstalar
# Só com a licença digitada (quando há servidor de licença) e a confirmação "APAGAR". O backup vai para
# /var/backups, FORA da pasta da instalação, para não ser apagado junto.
desinstalar() {
  precisa_root; acha_pasta
  [ -n "${TTY:-}" ] || erro "desinstalar pede a licença e a confirmação no terminal; não roda sem perguntas."
  local nome serial_guardado digitado backup_dir backup
  nome="$(env_get PROJETO)"
  titulo "Desinstalar $nome"
  if [ -f "$PASTA/data/licenca.json" ]; then
    serial_guardado="$(jq -r '.serial // empty' "$PASTA/data/licenca.json")"
    pergunta digitado "Digite a licença (serial) desta instalação" ""
    digitado="$(printf '%s' "$digitado" | tr -d ' ' | tr 'a-z' 'A-Z')"
    [ -n "$serial_guardado" ] && [ "$digitado" = "$serial_guardado" ] \
      || erro "a licença digitada não confere. Nada foi alterado."
  else
    info "Esta instalação não tem servidor de licença; confirme pelo nome do projeto."
    pergunta digitado "Digite o nome do projeto ($nome) para continuar" ""
    [ "$digitado" = "$nome" ] || erro "o nome não confere. Nada foi alterado."
  fi
  info "Isto para os serviços e APAGA a pasta $PASTA (conversas, chave do OpenWA, configurações)."
  info "Um backup completo fica em /var/backups/."
  local conf; pergunta conf "Para confirmar, digite APAGAR" ""
  [ "$conf" = APAGAR ] || erro "não confirmado. Nada foi alterado."
  backup_dir=/var/backups/bot-whatsapp; install -d -m 700 "$backup_dir"
  backup="$backup_dir/$nome-$(date +%Y%m%d-%H%M%S).tar.gz"
  tar -czf "$backup" -C "$(dirname "$PASTA")" "$(basename "$PASTA")" 2>/dev/null \
    || erro "não consegui fazer o backup em $backup. Nada foi apagado."
  chmod 600 "$backup"
  ok "backup completo: $backup"
  [ ! -x "$PASTA/firewall.sh" ] || "$PASTA/firewall.sh" parar >/dev/null 2>&1 || true
  dc down >/dev/null 2>&1 || true
  systemctl disable --now "$nome-firewall" >/dev/null 2>&1 || true
  rm -f "/etc/systemd/system/$nome-firewall.service"; systemctl daemon-reload >/dev/null 2>&1 || true
  rm -rf "$PASTA"
  ok "$nome desinstalado. O backup está em $backup (guarde ou apague, conforme o cliente decidir)."
}

case "$ACAO" in
  desinstalar) desinstalar ;;
  instalar) instalar ;;
  atualizar) atualizar ;;
  voltar) precisa_root; acha_pasta; voltar_para_backup ;;
  backup) precisa_root; acha_pasta; fazer_backup ;;
  diagnostico) diagnostico ;;
  conectar) precisa_root; acha_pasta; conectar_whatsapp; fumaca_whatsapp ;;
  chave) mostrar_chave ;;
  estado) estado ;;
esac
