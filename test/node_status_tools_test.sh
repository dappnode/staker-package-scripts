#!/bin/sh

# Tests for scripts/node_status_tools.sh
# Run from anywhere with any POSIX sh: sh test/node_status_tools_test.sh
# Needs jq. The network is stubbed by a curl function, except one test that
# calls the real curl against a closed local port.

cd "$(dirname "$0")/.." || exit 1
. ./scripts/node_status_tools.sh

PASS=0
FAIL=0
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT

# check <name> <expected> <actual>
check() {
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL: %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

# run <command...>: sets OUT (stdout) and RC (exit status), stderr is discarded
run() {
    OUT=$("$@" 2>/dev/null)
    RC=$?
}

# Stub curl: records its arguments, then fails like curl or prints STUB_REPLY.
# STUB_CURL: ok (default), refused (exit 7), timeout (exit 28), http_error (exit 22)
# shellcheck disable=SC2329 # called by the library under test
curl() {
    printf '%s\n' "$@" >"$TMP/curl_args"
    case ${STUB_CURL:-ok} in
    refused) return 7 ;;
    timeout) return 28 ;;
    http_error) return 22 ;;
    esac
    printf '%s' "$STUB_REPLY"
}

# stubbed <mode> <command...>: run with curl failing as STUB_CURL=<mode>
stubbed() {
    STUB_CURL=$1
    shift
    run "$@"
    STUB_CURL=ok
}

# Value of the argument following $1 in the last stubbed curl call
curl_arg() {
    sed -n "/^$1\$/{n;p;q;}" "$TMP/curl_args"
}

echo "ns_hex_to_dec"
run ns_hex_to_dec 0x0; check "hex zero" "0 0" "$RC $OUT"
run ns_hex_to_dec 0x1b4; check "hex small" "0 436" "$RC $OUT"
run ns_hex_to_dec 0X00FF; check "hex upper and leading zeros" "0 255" "$RC $OUT"
run ns_hex_to_dec 0x6553f100; check "hex timestamp above 2^31" "0 1700000000" "$RC $OUT"
run ns_hex_to_dec 0xffffffff; check "hex 2^32-1" "0 4294967295" "$RC $OUT"
run ns_hex_to_dec 0x1234567890abc; check "hex above 2^48" "0 320255973460668" "$RC $OUT"
run ns_hex_to_dec 0x7fffffffffffffff; check "hex 2^63-1" "0 9223372036854775807" "$RC $OUT"
run ns_hex_to_dec 0x8000000000000000; check "hex 2^63 rejected" "1 " "$RC $OUT"
run ns_hex_to_dec 0x0000000000000000001; check "hex long but small" "0 1" "$RC $OUT"
run ns_hex_to_dec 21000000; check "decimal passthrough" "0 21000000" "$RC $OUT"
run ns_hex_to_dec 007; check "decimal leading zeros" "0 7" "$RC $OUT"
run ns_hex_to_dec 000; check "decimal zeros" "0 0" "$RC $OUT"
for bad in "" 0x 0xg1 -5 1.5 abc " 12" 1e3 '"0x1"'; do
    run ns_hex_to_dec "$bad"; check "invalid '$bad'" "1 " "$RC $OUT"
done

echo "ns_json_get"
run ns_json_get '{"a":{"b":"x"},"n":null,"f":false,"z":0}' .a.b; check "string field" "0 x" "$RC $OUT"
run ns_json_get '{"a":1}' .missing; check "absent field" "0 " "$RC $OUT"
run ns_json_get '{"n":null}' .n; check "null field" "0 " "$RC $OUT"
run ns_json_get '{"f":false}' .f; check "false is kept" "0 false" "$RC $OUT"
run ns_json_get '{"z":0}' .z; check "zero is kept" "0 0" "$RC $OUT"
run ns_json_get '{"o":{"k":[1, 2]}}' .o; check "object is compact" '0 {"k":[1,2]}' "$RC $OUT"
run ns_json_get '"0x19"'; check "default filter" "0 0x19" "$RC $OUT"
run ns_json_get 'not json' .a; check "invalid json" "1" "$([ "$RC" -ne 0 ] && echo 1)$OUT"
run ns_json_get '' .a; check "empty document" "1 " "$RC $OUT"
run ns_json_get '"str"' .a; check "filter error" "1" "$([ "$RC" -ne 0 ] && echo 1)$OUT"

echo "ns_rpc"
STUB_REPLY='{"jsonrpc":"2.0","id":1,"result":"0x10d4f"}'
run ns_rpc eth_blockNumber; check "result" '0 "0x10d4f"' "$RC $OUT"
check "request body" '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' "$(curl_arg --data)"
check "url default port" "http://127.0.0.1:8545" "$(tail -n 1 "$TMP/curl_args")"
check "max time" "3" "$(curl_arg --max-time)"
check "connect timeout" "3" "$(curl_arg --connect-timeout)"
NS_RPC_PORT=8547
NS_TIMEOUT=2
run ns_rpc eth_getBlockByNumber '["latest", false]'
unset NS_RPC_PORT NS_TIMEOUT
check "url custom port" "http://127.0.0.1:8547" "$(tail -n 1 "$TMP/curl_args")"
check "custom timeout" "2" "$(curl_arg --max-time)"
check "params" '{"jsonrpc":"2.0","id":1,"method":"eth_getBlockByNumber","params":["latest",false]}' "$(curl_arg --data)"
STUB_REPLY='{"jsonrpc":"2.0","id":1,"result":false}'
run ns_rpc eth_syncing; check "false result" "0 false" "$RC $OUT"
STUB_REPLY='{"jsonrpc":"2.0","id":1,"result":null}'
run ns_rpc eth_getBlockByNumber; check "null result" "0 null" "$RC $OUT"
STUB_REPLY='{"jsonrpc":"2.0","id":1,"result":{"currentBlock":"0x1","highestBlock":"0x2"}}'
run ns_rpc eth_syncing; check "object result" '0 {"currentBlock":"0x1","highestBlock":"0x2"}' "$RC $OUT"
STUB_REPLY='{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"method not found"}}'
run ns_rpc foo; check "rpc error" "1 " "$RC $OUT"
STUB_REPLY='<html>502 Bad Gateway</html>'
run ns_rpc eth_syncing; check "not json" "1 " "$RC $OUT"
STUB_REPLY=''
run ns_rpc eth_syncing; check "empty reply" "1 " "$RC $OUT"
STUB_REPLY='{"jsonrpc":"2.0","id":1}'
run ns_rpc eth_syncing; check "reply without result" "1 " "$RC $OUT"
STUB_REPLY='{"result":1}'
stubbed refused ns_rpc eth_syncing; check "connection refused" "1 " "$RC $OUT"
stubbed timeout ns_rpc eth_syncing; check "timeout" "1 " "$RC $OUT"
stubbed http_error ns_rpc eth_syncing; check "http error" "1 " "$RC $OUT"
run ns_rpc; check "missing method" "2 " "$RC $OUT"
run ns_rpc eth_call 'not json'; check "invalid params" "2 " "$RC $OUT"

echo "ns_block_head"
STUB_REPLY='{"jsonrpc":"2.0","id":1,"result":{"number":"0x15f9a2c","timestamp":"0x6553f100","hash":"0xab"}}'
run ns_block_head; check "head" "0 height=23042604 headTime=1700000000" "$RC $OUT"
STUB_REPLY='{"jsonrpc":"2.0","id":1,"result":null}'
run ns_block_head; check "no block" "1 " "$RC $OUT"
stubbed refused ns_block_head; check "head node down" "1 " "$RC $OUT"

echo "ns_http_get"
STUB_REPLY='body line'
run ns_http_get http://127.0.0.1:5052/eth/v1/node/syncing; check "local ip" "0 body line" "$RC $OUT"
check "http get url" "http://127.0.0.1:5052/eth/v1/node/syncing" "$(tail -n 1 "$TMP/curl_args")"
check "http get timeout" "3" "$(curl_arg --max-time)"
run ns_http_get http://localhost:9090/metrics; check "localhost" "0 body line" "$RC $OUT"
run ns_http_get http://localhost; check "localhost without path" "0 body line" "$RC $OUT"
stubbed http_error ns_http_get http://127.0.0.1:5052/x; check "non-2xx" "1 " "$RC $OUT"
stubbed timeout ns_http_get http://127.0.0.1:5052/x; check "http timeout" "1 " "$RC $OUT"
for url in http://example.com/ http://127.0.0.1.evil.com/ http://localhost.evil.com:80/ \
    "http://127.0.0.1:80@evil.com/" https://127.0.0.1/ ftp://localhost/ 127.0.0.1:8545 ""; do
    rm -f "$TMP/curl_args"
    run ns_http_get "$url"
    check "refuse '$url'" "2  no-call" "$RC $OUT $([ -f "$TMP/curl_args" ] || echo no-call)"
done

echo "ns_metric"
cat >"$TMP/metrics" <<'EOF'
# HELP chain_head_block Current head block
# TYPE chain_head_block gauge
chain_head_block 2.1234567e+07
chain_head_block_extra 5
p2p_peers 25
besu_blockchain_height{network="mainnet",} 2.4E7
besu_synchronizer_fast_sync_progress{step="pivot",} 0.5
sync_stage{stage="Headers, bodies",kind="a b"} 17
sync_stage{stage="Execution",kind="a b"} 18
sync_stage{stage="Execution",kind="c"} 19
quoted{path="C:\\data",msg="say \"hi\"\n"} 3
with_ts{a="1"} 42 1700000000000
not_a_number NaN
infinite{x="1"} +Inf
neg -1.5
EOF
run ns_metric chain_head_block <"$TMP/metrics"; check "go float format" "0 21234567" "$RC $OUT"
run ns_metric p2p_peers <"$TMP/metrics"; check "plain integer" "0 25" "$RC $OUT"
run ns_metric besu_blockchain_height <"$TMP/metrics"; check "trailing comma, E notation" "0 24000000" "$RC $OUT"
run ns_metric besu_blockchain_height network=mainnet <"$TMP/metrics"; check "label match" "0 24000000" "$RC $OUT"
run ns_metric besu_blockchain_height network=hoodi <"$TMP/metrics"; check "label mismatch" "1 " "$RC $OUT"
run ns_metric besu_synchronizer_fast_sync_progress <"$TMP/metrics"; check "fraction" "0 0.5" "$RC $OUT"
run ns_metric sync_stage <"$TMP/metrics"; check "first sample" "0 17" "$RC $OUT"
run ns_metric sync_stage stage=Execution <"$TMP/metrics"; check "label with later match" "0 18" "$RC $OUT"
run ns_metric sync_stage "stage=Headers, bodies" "kind=a b" <"$TMP/metrics"; check "comma and space in value" "0 17" "$RC $OUT"
run ns_metric sync_stage stage=Execution kind=c <"$TMP/metrics"; check "two labels" "0 19" "$RC $OUT"
run ns_metric sync_stage stage=Execution kind=x <"$TMP/metrics"; check "two labels mismatch" "1 " "$RC $OUT"
run ns_metric quoted 'path=C:\data' "msg=say \"hi\"
" <"$TMP/metrics"; check "escaped label values" "0 3" "$RC $OUT"
run ns_metric with_ts <"$TMP/metrics"; check "timestamp ignored" "0 42" "$RC $OUT"
run ns_metric not_a_number <"$TMP/metrics"; check "NaN is absent" "1 " "$RC $OUT"
run ns_metric infinite <"$TMP/metrics"; check "+Inf is absent" "1 " "$RC $OUT"
run ns_metric neg <"$TMP/metrics"; check "negative" "0 -1.5" "$RC $OUT"
run ns_metric chain_head <"$TMP/metrics"; check "prefix is not a match" "1 " "$RC $OUT"
run ns_metric HELP <"$TMP/metrics"; check "comments ignored" "1 " "$RC $OUT"
run ns_metric missing <"$TMP/metrics"; check "absent" "1 " "$RC $OUT"
run ns_metric </dev/null; check "missing name" "2 " "$RC $OUT"

echo "ns_emit"
run ns_emit starting; check "minimal" '0 {"version":1,"state":"starting"}' "$RC $OUT"
run ns_emit syncing phase="Downloading state" progress=42.37 peers=0x19 height=0x15f9a2c headTime=1700000000
check "fields and hex" '0 {"version":1,"state":"syncing","phase":"Downloading state","progress":42.4,"height":23042604,"headTime":1700000000,"peers":25}' "$RC $OUT"
run ns_emit syncing position=0x10 target=200 unit=slots awaitingTarget=true background="Indexing transactions"
check "block phase" '0 {"version":1,"state":"syncing","position":16,"target":200,"unit":"slots","awaitingTarget":true,"background":"Indexing transactions"}' "$RC $OUT"
run ns_emit synced; check "synced exit" "0" "$RC"
run ns_emit error issue="Database corrupted"; check "error exit" '1 {"version":1,"state":"error","issues":["Database corrupted"]}' "$RC $OUT"
run ns_emit stalled; check "invalid state" "2 " "$RC $OUT"
run ns_emit; check "missing state" "2 " "$RC $OUT"
run ns_emit syncing phase= progress= peers= issue= detail=; check "empty values dropped" '0 {"version":1,"state":"syncing"}' "$RC $OUT"
run ns_emit syncing progress=abc peers=-1 height=1.5 target=0xzz headTime=NaN awaitingTarget=false
check "invalid numbers dropped" '0 {"version":1,"state":"syncing"}' "$RC $OUT"
run ns_emit syncing bogus=1 -n --arg=x phase=ok; check "unknown keys ignored" '0 {"version":1,"state":"syncing","phase":"ok"}' "$RC $OUT"
run ns_emit syncing peers=2.4E1 height=21000000.0; check "integral float accepted" '0 {"version":1,"state":"syncing","height":21000000,"peers":24}' "$RC $OUT"
run ns_emit syncing peers=007; check "leading zeros" '0 {"version":1,"state":"syncing","peers":7}' "$RC $OUT"
run ns_emit syncing phase=one phase=two; check "last value wins" '0 {"version":1,"state":"syncing","phase":"two"}' "$RC $OUT"

run ns_emit syncing progress=100; check "progress capped" '{"version":1,"state":"syncing","progress":99.9}' "$OUT"
run ns_emit syncing progress=99.96; check "progress rounding capped" '{"version":1,"state":"syncing","progress":99.9}' "$OUT"
run ns_emit syncing progress=150; check "progress over 100" '{"version":1,"state":"syncing","progress":99.9}' "$OUT"
run ns_emit synced progress=100; check "progress 100 when synced" '{"version":1,"state":"synced","progress":100}' "$OUT"
run ns_emit synced progress=250; check "progress clamp synced" '{"version":1,"state":"synced","progress":100}' "$OUT"
run ns_emit syncing progress=-5; check "progress negative" '{"version":1,"state":"syncing","progress":0}' "$OUT"
run ns_emit syncing progress=0.04; check "progress tiny" '{"version":1,"state":"syncing","progress":0}' "$OUT"
run ns_emit syncing progress=2.3; check "progress one decimal" '{"version":1,"state":"syncing","progress":2.3}' "$OUT"
run ns_emit syncing progress=7; check "progress integer" '{"version":1,"state":"syncing","progress":7}' "$OUT"

run ns_emit syncing phase='Say "hi" \ back
second line	tab'
check "escaping" '{"version":1,"state":"syncing","phase":"Say \"hi\" \\ back\nsecond line\ttab"}' "$OUT"
run ns_emit syncing phase="Sincronización ✓ 日本語"
check "unicode" '{"version":1,"state":"syncing","phase":"Sincronización ✓ 日本語"}' "$OUT"
check "valid json" "syncing" "$(printf '%s' "$OUT" | jq -r .state)"

long=""
i=0
while [ $i -lt 30 ]; do long="${long}ñandú"; i=$((i + 1)); done # 150 characters
run ns_emit syncing phase="$long" background="$long" unit="$long" issue="$long"
check "phase 60 chars" 60 "$(printf '%s' "$OUT" | jq '.phase | length')"
check "background 60 chars" 60 "$(printf '%s' "$OUT" | jq '.background | length')"
check "unit 20 chars" 20 "$(printf '%s' "$OUT" | jq '.unit | length')"
check "issue 120 chars" 120 "$(printf '%s' "$OUT" | jq '.issues[0] | length')"

run ns_emit syncing issue=1 issue=2 issue=3 issue=4 issue=5 issue=6 issue=7
check "max 5 issues" '["1","2","3","4","5"]' "$(printf '%s' "$OUT" | jq -c .issues)"
run ns_emit syncing detail=A:1 detail=B:2 detail=C:3 detail=D:4 detail=E:5 detail=F:6 detail=G:7 detail=H:8 detail=I:9
check "max 8 details" 8 "$(printf '%s' "$OUT" | jq '.details | length')"
run ns_emit syncing "detail=Stage:Execution: 3/12" detail=NoColon detail=:x detail=Empty: "detail=Peers in:4"
check "details" '[{"label":"Stage","value":"Execution: 3/12"},{"label":"Peers in","value":"4"}]' "$(printf '%s' "$OUT" | jq -c .details)"

# Size cap: 8 details of 40+120 multi-byte characters and 5 issues of 120 exceed 2,048 bytes
big=""
i=0
while [ $i -lt 24 ]; do big="${big}ñandú"; i=$((i + 1)); done # 120 characters
set --
for n in 1 2 3 4 5 6 7 8; do set -- "$@" "detail=Label $n:$big"; done
for n in 1 2 3 4 5; do set -- "$@" "issue=$big"; done
run ns_emit syncing phase="$long" background="$long" "$@"
size=$(printf '%s' "$OUT" | wc -c)
check "size cap" "0 ok" "$RC $([ "$size" -le 2048 ] && echo ok)"
check "details dropped first" "5" "$(printf '%s' "$OUT" | jq '.issues | length')"
kept=$(printf '%s' "$OUT" | jq '.details | length')
check "some details kept" "ok" "$([ "$kept" -gt 0 ] && [ "$kept" -lt 8 ] && echo ok)"
ctrl=$(printf '\001\002\003\004\005\006\007\010\013\014\016\017\020\021\022\023\024\025\026\027\030\031')
set --
for n in 1 2 3 4 5 6 7 8; do set -- "$@" "detail=$ctrl$ctrl:$ctrl$ctrl$ctrl$ctrl$ctrl$ctrl"; done
for n in 1 2 3 4 5; do set -- "$@" "issue=$ctrl$ctrl$ctrl$ctrl$ctrl$ctrl"; done
run ns_emit syncing phase="$ctrl$ctrl$ctrl" background="$ctrl$ctrl$ctrl" unit="$ctrl" "$@"
size=$(printf '%s' "$OUT" | wc -c)
check "size cap worst case" "0 ok" "$RC $([ "$size" -le 2048 ] && echo ok)"
check "one line" "1" "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')"
set --

echo "shell compatibility"
OUT=$(sh -c 'set -eu; . ./scripts/node_status_tools.sh; ns_emit syncing peers=1' 2>&1)
check "set -eu" '{"version":1,"state":"syncing","peers":1}' "$OUT"
OUT=$(sh -c 'set -u; . ./scripts/node_status_tools.sh; ns_hex_to_dec; ns_json_get; ns_metric </dev/null; ns_rpc; ns_http_get; echo done' 2>/dev/null)
check "set -u without arguments" "done" "$OUT"
# The release appends common_tools.sh to every script: the result must still source cleanly
{ cat scripts/node_status_tools.sh; tail -n +2 scripts/common_tools.sh; } >"$TMP/released.sh"
OUT=$(sh -c '. "$1"; ns_emit synced; to_upper_case ok' sh "$TMP/released.sh" 2>&1)
check "released file" '{"version":1,"state":"synced"}
OK' "$OUT"

echo "real curl"
unset -f curl
if command -v curl >/dev/null 2>&1; then
    NS_RPC_PORT=1
    run ns_rpc eth_syncing
    check "closed port" "1 " "$RC $OUT"
    unset NS_RPC_PORT
else
    echo "skip: curl not installed"
fi

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
