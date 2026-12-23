#!/usr/bin/env bash
# launch.sh: create or reuse the run's environment: a Docker network of its own with no way out, MariaDB and a real
# Passbolt, a real Vaultwarden, the stub container (bin/stub), the Passbolt admin account, and the run's test build of foblet that every box
# installs. A second call rebuilds foblet when its source changed and restarts the stub when its source changed.
# VERIFY_APP=dev and VERIFY_APP=build run the same foblet: a Go program has no dev server. The run starts no process of its
# own, only containers, so nothing here needs bin/detach, and VERIFY_KEEP_APP leaves nothing running to keep.
set -euo pipefail
: "${VERIFY_SKILL:=$(cd "$(dirname "$0")/.." && pwd)}"
: "${VERIFY_RUN_ID:=$(cat "$VERIFY_SKILL/.cache/run-id")}"
root=$(cd "$VERIFY_SKILL/../../.." && pwd)
cache=$VERIFY_SKILL/.cache
run=$cache/run/$VERIFY_RUN_ID
prefix=verify-foblet-$VERIFY_RUN_ID
label=verify-foblet.run=$VERIFY_RUN_ID
network=$prefix
mkdir -p "$run/data/passbolt" "$run/data/vaultwarden" "$run/certs"

record() { grep -q -x -F "$*" "$run/record" 2> /dev/null || echo "$*" >> "$run/record"; }
running() { [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2> /dev/null)" == true ]]; }
hash_of() { (cd "$root" && git ls-files -co --exclude-standard -- "$@" | sort | xargs sha256sum | sha256sum | cut -c 1-16); }

image=$("$VERIFY_SKILL/bin/image")
uid_map=$(docker run --rm --label "$label" --network none --entrypoint cat "$image" /proc/self/uid_map)
read -r _ root_outside _ <<< "$uid_map"
if [[ "$root_outside" == 0 ]]; then
  echo "launch.sh: root in this Docker's containers is the machine's real root, and boxes are privileged: use rootless Docker (PROJECT.md, Isolation)" >&2
  exit 1
fi

mkdir -p "$cache/build"
exec 8> "$cache/build/.lock"
flock 8
foblet_hash=$(hash_of go.mod go.sum main.go internal ".agents/skills/verify-foblet/bin/test-build.sh")
build=$cache/build/foblet-$foblet_hash
if [[ ! -x "$build/foblet" ]]; then
  echo "building foblet $foblet_hash"
  "$VERIFY_SKILL/bin/test-build.sh" dev "$build/foblet"
fi
cmp -s "$build/foblet" "$run/foblet" 2> /dev/null || { cp "$build/foblet" "$run/foblet.new"; mv "$run/foblet.new" "$run/foblet"; }

tools_hash=$(hash_of go.mod go.sum .agents/skills/verify-foblet/tools)
tools=$cache/build/tools-$tools_hash
if [[ ! -x "$tools/vwadmin" ]]; then
  echo "building the stub tools $tools_hash"
  mkdir -p "$tools"
  (cd "$root" && CGO_ENABLED=0 go build -o "$tools/upstream.tmp" ./.agents/skills/verify-foblet/tools/upstream/{main,github}.go &&
    CGO_ENABLED=0 go build -o "$tools/pbadmin.tmp" ./.agents/skills/verify-foblet/tools/pbadmin/main.go &&
    CGO_ENABLED=0 go build -o "$tools/vwadmin.tmp" ./.agents/skills/verify-foblet/tools/vwadmin/main.go)
  cp "$VERIFY_SKILL/tools/box/stub-start.sh" "$tools/stub-start.sh"
  mv "$tools/upstream.tmp" "$tools/upstream"
  mv "$tools/pbadmin.tmp" "$tools/pbadmin"
  mv "$tools/vwadmin.tmp" "$tools/vwadmin"
fi

flock -u 8

if [[ ! -s "$run/certs/server.crt" ]]; then
  certs=$run/certs
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=verify-foblet $VERIFY_RUN_ID CA" \
    -keyout "$certs/ca.key" -out "$certs/ca.crt"
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=verify-foblet stub" \
    -keyout "$certs/server.key" -out "$certs/server.csr"
  printf 'subjectAltName=DNS:passbolt.example.com,DNS:example.com,DNS:*.example.com,DNS:*.atlassian.net,DNS:api.media.atlassian.com,DNS:github.com,DNS:*.github.com,DNS:*.githubusercontent.com,DNS:*.blob.core.windows.net\nextendedKeyUsage=serverAuth\n' > "$certs/san.ext"
  openssl x509 -req -in "$certs/server.csr" -CA "$certs/ca.crt" -CAkey "$certs/ca.key" -CAcreateserial -days 30 \
    -extfile "$certs/san.ext" -out "$certs/server.crt.tmp"
  mv "$certs/server.crt.tmp" "$certs/server.crt"
  chmod 644 "$certs/server.key"
fi

if ! docker network inspect "$network" > /dev/null 2>&1; then
  record network "$network"
  docker network create --internal --label "$label" "$network" > /dev/null
fi

fresh_passbolt=""
if ! running "$prefix-db"; then
  docker rm -f "$prefix-db" "$prefix-passbolt" > /dev/null 2>&1 || true
  rm -rf "$run/data/passbolt"
  mkdir -p "$run/data/passbolt"
  record container "$prefix-db"
  docker run -d --name "$prefix-db" --label "$label" --network "$network" --network-alias db --memory 512m \
    --tmpfs /var/lib/mysql:rw,size=512m -e MARIADB_RANDOM_ROOT_PASSWORD=1 -e MARIADB_DATABASE=passbolt \
    -e MARIADB_USER=passbolt -e MARIADB_PASSWORD=verify-db-password mariadb:11.8 \
    --innodb-buffer-pool-size=64M --performance-schema=OFF --innodb-snapshot-isolation=OFF > /dev/null
  fresh_passbolt=1
fi
deadline=$((SECONDS + 240)) # slow: first boot initializes MariaDB and installs Passbolt
until db_status=$(docker exec "$prefix-db" healthcheck.sh --connect --innodb_initialized 2>&1); do
  ((SECONDS < deadline)) || { echo "launch.sh: MariaDB did not get ready within 240 s: $db_status" >&2; docker logs --tail 20 "$prefix-db" >&2; exit 1; }
  sleep 0.5
done
if [[ -n "$fresh_passbolt" ]] || ! running "$prefix-passbolt"; then
  docker rm -f "$prefix-passbolt" > /dev/null 2>&1 || true
  record container "$prefix-passbolt"
  docker run -d --name "$prefix-passbolt" --label "$label" --network "$network" --network-alias passbolt.example.com \
    --memory 256m -v "$run/certs/server.crt:/etc/ssl/certs/certificate.crt:ro" -v "$run/certs/server.key:/etc/ssl/certs/certificate.key:ro" \
    -e APP_FULL_BASE_URL=https://passbolt.example.com -e DATASOURCES_DEFAULT_HOST=db -e DATASOURCES_DEFAULT_USERNAME=passbolt \
    -e DATASOURCES_DEFAULT_PASSWORD=verify-db-password -e DATASOURCES_DEFAULT_DATABASE=passbolt \
    -e EMAIL_TRANSPORT_DEFAULT_HOST=localhost -e EMAIL_TRANSPORT_DEFAULT_PORT=25 -e PASSBOLT_SSL_FORCE=true \
    -e PASSBOLT_PLUGINS_PASSWORD_EXPIRY_ENABLED=false passbolt/passbolt:5.18.0-3-ce > /dev/null
fi

if ! running "$prefix-vaultwarden"; then
  docker rm -f "$prefix-vaultwarden" > /dev/null 2>&1 || true
  rm -rf "$run/data/vaultwarden"
  mkdir -p "$run/data/vaultwarden"
  record container "$prefix-vaultwarden"
  docker run -d --name "$prefix-vaultwarden" --label "$label" --network "$network" --network-alias vault.example.com --memory 128m \
    --tmpfs /data:rw,size=64m -v "$run/certs:/certs:ro" -e DOMAIN=https://vault.example.com -e ROCKET_PORT=443 \
    -e 'ROCKET_TLS={certs="/certs/server.crt",key="/certs/server.key"}' -e SIGNUPS_ALLOWED=true -e SIGNUPS_VERIFY=false \
    -e I_REALLY_WANT_VOLATILE_STORAGE=true -e LOGIN_RATELIMIT_MAX_BURST=1000 -e LOGIN_RATELIMIT_SECONDS=1 \
    vaultwarden/server:1.37.5 > /dev/null
fi
vaultwarden_ip=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$network\").IPAddress}}" "$prefix-vaultwarden")

passbolt_ip=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$network\").IPAddress}}" "$prefix-passbolt")
stub_memory=512m
stub_version=$tools_hash-$stub_memory-$(sha256sum "$VERIFY_SKILL/tools/box/Dockerfile" | cut -c 1-8)-$passbolt_ip-$vaultwarden_ip
if [[ "$(docker inspect -f '{{index .Config.Labels "verify-foblet.stub"}}' "$prefix-stub" 2> /dev/null)" != "$stub_version" ]] || ! running "$prefix-stub"; then
  docker rm -f "$prefix-stub" > /dev/null 2>&1 || true
  record container "$prefix-stub"
  docker run -d --name "$prefix-stub" --label "$label" --label "verify-foblet.stub=$stub_version" --network "$network" -e "PASSBOLT_IP=$passbolt_ip" -e "VAULTWARDEN_IP=$vaultwarden_ip" \
    --memory "$stub_memory" -v "$tools:/tools:ro" -v "$run/certs:/certs:ro" -v "$run/data:/data" \
    --entrypoint /tools/stub-start.sh "$image" > /dev/null
fi
stub_ip=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$network\").IPAddress}}" "$prefix-stub")

passbolt_ready() {
  local types
  passbolt_status=$(docker exec "$prefix-stub" curl -sS --max-time 5 https://passbolt.example.com/healthcheck/status.json 2>&1) && grep -q '"body":"OK"' <<< "$passbolt_status" || return 1
  types=$(docker exec "$prefix-db" mariadb -N -upassbolt -pverify-db-password passbolt -e 'select count(*) from resource_types' 2>&1) || { passbolt_status=$types; return 1; }
  ((types > 0))
}
until passbolt_ready; do
  if ((SECONDS > deadline)); then
    echo "launch.sh: Passbolt did not finish its install within 240 s: $passbolt_status" >&2
    docker logs --tail 30 "$prefix-passbolt" 2>&1 | cut -c 1-300 >&2
    exit 1
  fi
  sleep 0.5
done
until docker exec "$prefix-stub" curl -fsS --max-time 2 -o /dev/null https://vault.example.com/alive; do
  ((SECONDS < deadline)) || { echo "launch.sh: Vaultwarden did not answer within 240 s" >&2; docker logs --tail 20 "$prefix-vaultwarden" >&2; exit 1; }
  sleep 0.5
done
until docker exec "$prefix-stub" curl -fsS --max-time 2 -o /dev/null http://127.0.0.1:8080/requests/x; do
  ((SECONDS < deadline)) || { echo "launch.sh: the stub's admin port did not answer within 240 s" >&2; docker logs --tail 20 "$prefix-stub" >&2; exit 1; }
  sleep 0.5
done

cat > "$run/env.tmp" << EOF
VERIFY_NETWORK=$network
VERIFY_PREFIX=$prefix
VERIFY_IMAGE=$image
VERIFY_STUB=$prefix-stub
VERIFY_STUB_IP=$stub_ip
VERIFY_PASSBOLT=$prefix-passbolt
VERIFY_VAULTWARDEN=$prefix-vaultwarden
VERIFY_RUN_DIR=$run
EOF
mv "$run/env.tmp" "$run/env"

if [[ ! -s "$run/data/passbolt/admin" ]]; then
  "$VERIFY_SKILL/bin/passbolt" user verify-admin@example.com admin > /dev/null
  echo verify-admin@example.com > "$run/data/passbolt/admin"
  docker exec "$prefix-stub" /tools/pbadmin enable-v5
fi

echo "launch.sh: up, foblet $foblet_hash, stub $tools_hash"
