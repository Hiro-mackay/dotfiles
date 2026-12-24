# =================
#  Docker
# =================

# Compose: lifecycle
alias dc="docker compose"
alias dcu="docker compose up"
alias dcud="docker compose up -d"
alias dcw="docker compose up --watch"
alias dcd="docker compose down"
alias dcdv="docker compose down --volumes"
alias dcr="docker compose restart"
alias dce="docker compose exec"
alias dcdry="docker compose up --dry-run"

# Compose: logs
alias dcl="docker compose logs --tail=50"
alias dclf="docker compose logs -f --tail=50"

# Status & monitoring
alias dp="docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'"
alias dpa="docker ps -a --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}'"
alias dstats="docker stats --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.NetIO}}'"

# Cleanup
alias dprune="docker system prune -f"
alias dprunea="docker system prune -af --volumes"

# fzf interactive helpers
dexec() {
  local cid
  cid=$(docker ps --format '{{.Names}}' | fzf --height=40% --reverse) || return
  docker exec -it "$cid" sh -c 'command -v bash >/dev/null && exec bash || exec sh'
}

dclz() {
  local svc
  svc=$(docker compose ps --format '{{.Service}}' | fzf --height=40% --reverse) || return
  docker compose logs -f --tail=100 "$svc"
}

dlz() {
  local cid
  cid=$(docker ps --format '{{.Names}}\t{{.Image}}\t{{.Status}}' |
    column -t -s $'\t' |
    fzf --height=40% --reverse |
    awk '{print $1}') || return
  docker logs -f --tail=100 "$cid"
}
