# Sourced by run.sh.
wait_port() {
  local port=$1 name=$2 pid=$3
  python3 - "$port" "$name" "$pid" "$scratch/$name.log" <<'PY'
import os, socket, sys, time
port, name, pid, log = sys.argv[1:]
for _ in range(120):
    try:
        os.kill(int(pid), 0)
    except ProcessLookupError:
        sys.exit(f"{name} exited before opening 127.0.0.1:{port}. Log: {log}")
    try:
        with socket.create_connection(("127.0.0.1", int(port)), timeout=0.2):
            break
    except ConnectionRefusedError:
        time.sleep(0.25)
else:
    sys.exit(f"Timed out waiting for {name} on 127.0.0.1:{port}. Log: {log}")
PY
}

save() { jq . | tee "$evidence/$1"; }

rpc() {
  local url=$1 method=$2 params=${3:-'[]'} request reply safe
  request=$(jq -cn --arg method "$method" --argjson params "$params" '{jsonrpc:"2.0",id:1,$method,$params}')
  printf 'RPC %s %s\n' "$url" "$request" >&2
  reply=$(curl --noproxy '*' -fsS --max-time 10 -H 'Content-Type: application/json' --data-binary "$request" "$url") || return
  # Successful get_payment can expose a preimage. Remove it before recording any reply.
  safe=$(jq -c 'walk(if type == "object" then del(.payment_preimage) else . end)' <<< "$reply") || return
  jq -e '.jsonrpc == "2.0" and .id == 1 and has("result") and (has("error") | not)' <<< "$safe" >/dev/null ||
    { printf 'RPC %s error: %s\n' "$method" "$safe" >&2; return 1; }
  jq -c '.result' <<< "$safe"
}

poll() {
  local url=$1 method=$2 params=$3 condition=$4 result i
  for ((i=0; i<60; i++)); do
    result=$(rpc "$url" "$method" "$params") || return
    if jq -e '.status == "Failed" or any(.channels[]?; .failure_detail != null)' <<< "$result" >/dev/null; then
      printf '%s failed: %s\n' "$method" "$result" >&2
      return 1
    fi
    if jq -e "$condition" <<< "$result" >/dev/null; then
      printf '%s\n' "$result"
      return
    fi
    sleep 1
  done
  printf '%s timed out; last result: %s\n' "$method" "$result" >&2
  return 1
}

new_invoice() {
  local amount=$1 description=$2 result
  result=$(rpc "$b_url" new_invoice "$(jq -cn --arg amount "$amount" --arg description "$description" \
    '[{$amount,$description,currency:"Fibd",expiry:"0xe10"}]')") || return
  jq -e --arg amount "$amount" '.invoice.currency == "Fibd" and .invoice.amount == $amount and
    (.invoice_address | startswith("fibd"))' <<< "$result" >/dev/null ||
    { printf 'Unexpected new_invoice result: %s\n' "$result" >&2; return 1; }
  printf '%s\n' "$result"
}

verify_payment() {
  local label=$1 hash=$2 params
  params=$(jq -cn --arg payment_hash "$hash" '[{$payment_hash}]')
  poll "$a_url" get_payment "$params" '.status == "Success"' | save "$label-payment.json"
  poll "$b_url" get_invoice "$params" '.status == "Paid"' | save "$label-received.json"
  jq -e --arg hash "$hash" '.payment_hash == $hash' "$evidence/$label-payment.json" >/dev/null
  jq -e --arg hash "$hash" '.invoice.data.payment_hash == $hash' "$evidence/$label-received.json" >/dev/null
}

app_json() {
  local url=$1 reply request
  local args=(--noproxy '*' -sS --max-time 12 --write-out $'\n%{http_code}')
  if [[ $# == 2 ]]; then
    request=$(jq -c 'if has("code") then .code = "[redacted]" else . end' <<< "$2")
    printf 'HTTP POST %s %s\n' "$url" "$request" >&2
    args+=(-H 'Content-Type: application/json' --data-binary "$2")
  else
    printf 'HTTP GET %s\n' "$url" >&2
  fi
  reply=$(curl "${args[@]}" "$url") || return
  printf 'HTTP %s %s\n' "${reply##*$'\n'}" "$url" >&2
  if [[ ${reply##*$'\n'} != 2[0-9][0-9] ]]; then
    printf '%s\n' "${reply%$'\n'*}" >&2
    return 1
  fi
  printf '%s\n' "${reply%$'\n'*}"
}
