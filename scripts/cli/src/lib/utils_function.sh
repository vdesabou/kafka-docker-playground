function verbose_begin () {
  # Check if set -x is currently active
  if [[ $- = *x* ]]
  then
    # Disable set -x
    set +x
    was_x_set=1
  else
    was_x_set=0
  fi
}

function verbose_end () {
  return_code="$?"
  # If set -x was initially active, re-enable it
  if [[ $was_x_set -eq 1 ]]
  then
    set -x
  fi
  return $return_code
}

function log() {
  if [ ! -z $PG_LOG_LEVEL ]
  then
    case "${PG_LOG_LEVEL}" in
      WARN|ERROR)
        return
      ;;
    esac
  fi

  verbose_begin
  YELLOW='\033[0;33m'
  NC='\033[0m' # No Color
  # PG_LOG_TO_STDERR (set for every command run with --json): stdout only holds the result
  local log_fd=1
  [ -n "$PG_LOG_TO_STDERR" ] && log_fd=2
  echo -e "$YELLOW$(date +"%H:%M:%S") ℹ️ $@$NC" >&$log_fd
  verbose_end
}

function logerror() {
  verbose_begin
  RED='\033[0;31m'
  NC='\033[0m' # No Color
  local log_fd=1
  [ -n "$PG_LOG_TO_STDERR" ] && log_fd=2
  echo -e "$RED$(date +"%H:%M:%S") 🔥 $@$NC" >&$log_fd
  verbose_end
}

function logwarn() {
  if [ ! -z $PG_LOG_LEVEL ]
  then
    case "${PG_LOG_LEVEL}" in
      INFO)
        return
      ;;
    esac
  fi
  verbose_begin
  PURPLE='\033[0;35m'
  NC='\033[0m' # No Color
  local log_fd=1
  [ -n "$PG_LOG_TO_STDERR" ] && log_fd=2
  echo -e "$PURPLE`date +"%H:%M:%S"` ❗ $@$NC" >&$log_fd
  verbose_end
}

function urlencode() {
  # https://gist.github.com/cdown/1163649
  # urlencode <string>

  # the unreserved characters are listed rather than as ranges, so that the result doesn't depend on the locale;
  # changing LC_COLLATE instead made bash warn "setlocale: LC_COLLATE: cannot change locale ()" when LANG is
  # not set (Alfred)
  local length="${#1}"
  for (( i = 0; i < length; i++ )); do
      local c="${1:$i:1}"
      case $c in
          [abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.~_-]) printf '%s' "$c" ;;
          *) printf '%%%02X' "'$c" ;;
      esac
  done
}

function base64() {
  docker run -i --rm ddev/ddev-utilities:latest base64 -w 0 "$@"
}

function jq() {
  verbose_begin
  if [[ $(type -f jq 2>&1) =~ "not found" ]]
  then
    docker run --quiet --rm -i imega/jq "$@"
  else
    $(type -f jq | awk '{print $3}') "$@"
  fi
  verbose_end
}

function yq() {
  verbose_begin
  if [[ $(type -f yq 2>&1) =~ "not found" ]]
  then
    # no yq on the host (a codespace, a Linux box): the files it reads or edits in place (yq -i) must be visible in the
    # container at the same path, so the current folder and the folder of each file argument are mounted as they are
    # and the variables the expression reads with env(NAME) / strenv(NAME) (PROPS=... yq '... strenv(PROPS)') are
    # passed to the container, which does not inherit the environment
    local yq_mounts=(-v "${PLAYGROUND_HOST_TMP_DIR}:/tmp" -v "${PWD}:${PWD}") yq_arg yq_dir yq_var
    for yq_arg in "$@"
    do
      if [ -f "$yq_arg" ]
      then
        yq_dir="$(cd "$(dirname "$yq_arg")" && pwd)"
        yq_mounts+=(-v "${yq_dir}:${yq_dir}")
      fi
      for yq_var in $(printf '%s' "$yq_arg" | grep -oE 'env\([A-Za-z_][A-Za-z0-9_]*\)' | sed -E 's/^env\((.*)\)$/\1/' | sort -u)
      do
        yq_mounts+=(-e "$yq_var")
      done
    done
    docker run --quiet -u0 "${yq_mounts[@]}" -w "${PWD}" --rm -i mikefarah/yq "$@"
  else
    $(type -f yq | awk '{print $3}') "$@"
  fi
  verbose_end
}

# Apache Kafka version of the java clients that some examples build (mvn -Dkafka.client.tag=$KAFKA_CLIENT_TAG): derived
# from the CP version (CP 5.y = AK 2.y, 6.y = 2.(y+6), 7.y = 3.y, 8.y = 4.y…), so a new CP version needs no change here.
# A new CP release can come before its AK release on Maven Central: then the newest published X.Y.0 below is used.
# CLIENT_VERSION (playground run --client-version) wins over all of this
function set_kafka_client_tag()
{
    local cp_major cp_minor ak_major ak_minor
    # playground run --client-version (or CLIENT_VERSION exported): the exact version asked for (a patch version like
    # 3.7.1, or a version that differs from the brokers), no derivation and no fallback
    if [ -n "$CLIENT_VERSION" ]
    then
      export KAFKA_CLIENT_TAG="$CLIENT_VERSION"
      return
    fi
    cp_major=$(echo "$TAG_BASE" | cut -d '.' -f 1)
    cp_minor=$(echo "$TAG_BASE" | cut -d '.' -f 2)
    if ! [[ "$cp_major" =~ ^[0-9]+$ ]] || ! [[ "$cp_minor" =~ ^[0-9]+$ ]] || [ "$cp_major" -lt 5 ]
    then
      return
    fi
    case "$cp_major" in
      5) ak_major=2; ak_minor=$cp_minor ;;
      6) ak_major=2; ak_minor=$((cp_minor + 6)) ;;
      *) ak_major=$((cp_major - 4)); ak_minor=$cp_minor ;;
    esac
    export KAFKA_CLIENT_TAG="$ak_major.$ak_minor.0"

    # list of published versions, cached for a day: no network call once the version is in it
    local versions_file="${TMPDIR:-/tmp}/playground-kafka-clients-versions.txt"
    if grep -qx "$KAFKA_CLIENT_TAG" "$versions_file" 2> /dev/null
    then
      return
    fi
    if [ -z "$(find "$versions_file" -mtime -1 2> /dev/null)" ]
    then
      curl -s --max-time 5 https://repo1.maven.org/maven2/org/apache/kafka/kafka-clients/maven-metadata.xml 2> /dev/null | sed -n 's|.*<version>\([0-9]*\.[0-9]*\.0\)</version>.*|\1|p' > "$versions_file.tmp" 2> /dev/null
      if [ -s "$versions_file.tmp" ]
      then
        mv "$versions_file.tmp" "$versions_file"
      else
        # offline: keep the derived version
        rm -f "$versions_file.tmp"
        return
      fi
      if grep -qx "$KAFKA_CLIENT_TAG" "$versions_file"
      then
        return
      fi
    fi
    local version fallback=""
    for version in $(cat "$versions_file" 2> /dev/null)
    do
      if ! version_gt "$version" "$KAFKA_CLIENT_TAG" && { [ -z "$fallback" ] || version_gt "$version" "$fallback"; }
      then
        fallback="$version"
      fi
    done
    if [ -n "$fallback" ]
    then
      export KAFKA_CLIENT_TAG="$fallback"
    fi
}

function displaytime {
  local T=$1
  local D=$((T/60/60/24))
  local H=$((T/60/60%24))
  local M=$((T/60%60))
  local S=$((T%60))
  (( $D > 0 )) && printf '%d days ' $D
  (( $H > 0 )) && printf '%d hours ' $H
  (( $M > 0 )) && printf '%d minutes ' $M
  (( $D > 0 || $H > 0 || $M > 0 )) && printf 'and '
  printf '%d seconds\n' $S
}

function choosejar()
{
  log "☕ Select the jar to replace:"
  select jar
  do
    # Check the selected menu jar number
    if [ 1 -le "$REPLY" ] && [ "$REPLY" -le $# ];
    then
      break;
    else
      logwarn "Wrong selection: select any number from 1-$#"
    fi
  done
}


function verify_installed()
{
  local cmd="$1"
  if [[ $(type $cmd 2>&1) =~ "not found" ]]; then
    logerror "❌ the script requires $cmd. Please install $cmd and run again"
    exit 1
  fi
}

function maybe_create_image()
{
  if [ ! -z "$DOCKER_COMPOSE_FILE_UPDATE_VERSION" ]
  then
    return
  fi
  # set below once the image is known to contain the tools: skips the docker run checks (~0.5s, utils.sh is
  # sourced twice per run). A new pull of the tag drops the label
  local tools_label="io.confluent.playground.tools"
  if [ "$(docker image inspect -f "{{ index .Config.Labels \"$tools_label\" }}" ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG} 2> /dev/null)" == "1" ]
  then
    return
  fi
  local tools_ok="false"
  set +e
    if version_gt $TAG_BASE "8.2.99"
  then
    docker run --quiet --rm ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG} type microdnf > /dev/null 2>&1
    if [ $? != 0 ]
    then
      log "🛠️ Restoring ubi minimal into ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG}"
      pm_tmp_dir=$(mktemp -d -t pg-pm-XXXXXXXXXX)
      cat << EOF > $pm_tmp_dir/Dockerfile
FROM redhat/ubi9-minimal:latest AS pm
RUN rm -f /etc/passwd /etc/group /etc/shadow /etc/gshadow /etc/subuid /etc/subgid

FROM ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG}
USER root
COPY --from=pm / /
RUN ldconfig
USER appuser
EOF
      (export_docker_config_without_cred_helpers; DOCKER_BUILDKIT=0 docker build -t ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG} $pm_tmp_dir)
      rm -rf $pm_tmp_dir
    fi
  fi
  log "🧰 Checking if Docker image ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG} contains additional tools"
  log "⏳ it can take a while if image is downloaded for the first time"
  docker run --quiet --rm ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG} type unzip > /dev/null 2>&1
  if [ $? == 0 ]
  then
    tools_ok="true"
  else
    if [[ "$TAG" == *ubi8 ]] || version_gt $TAG_BASE "5.9.0"
    then
      export CONNECT_USER="appuser"
      if [ "$(uname -m)" = "arm64" ]
      then
        if version_gt $TAG_BASE "8.0.99"
        then
          CONNECT_3RDPARTY_INSTALL="if [ ! -f /tmp/done ]; then microdnf -y install bind-utils openssl unzip findutils net-tools nc jq which iptables libmnl krb5-workstation krb5-libs vim && microdnf clean all  && touch /tmp/done; fi"
        elif version_gt $TAG_BASE "7.9.99"
        then
          CONNECT_3RDPARTY_INSTALL="if [ ! -f /tmp/done ]; then yum -y install bind-utils openssl unzip findutils net-tools nc jq which iptables libmnl krb5-workstation krb5-libs vim && yum clean all && rm -rf /var/cache/yum && rpm -i --nosignature https://yum.oracle.com/repo/OracleLinux/OL9/appstream/aarch64/getPackage/tcpdump-4.99.0-9.el9.aarch64.rpm && touch /tmp/done; fi"
        else
          CONNECT_3RDPARTY_INSTALL="if [ ! -f /tmp/done ]; then yum -y install --disablerepo='Confluent*' bind-utils openssl unzip findutils net-tools nc jq which iptables libmnl krb5-workstation krb5-libs vim && yum clean all && rm -rf /var/cache/yum && rpm -i --nosignature https://yum.oracle.com/repo/OracleLinux/OL8/appstream/aarch64/getPackage/tcpdump-4.9.3-3.el8.aarch64.rpm && touch /tmp/done; fi"
        fi
      else
        if version_gt $TAG_BASE "8.0.99"
        then
          CONNECT_3RDPARTY_INSTALL="if [ ! -f /tmp/done ]; then microdnf -y install bind-utils openssl unzip findutils net-tools nc jq which iptables libmnl krb5-workstation krb5-libs vim && microdnf clean all  && touch /tmp/done; fi"
        elif version_gt $TAG_BASE "7.9.99"
        then
          CONNECT_3RDPARTY_INSTALL="if [ ! -f /tmp/done ]; then yum -y install bind-utils openssl unzip findutils net-tools nc jq which iptables libmnl krb5-workstation krb5-libs vim && yum clean all && rm -rf /var/cache/yum && rpm -i --nosignature https://yum.oracle.com/repo/OracleLinux/OL9/appstream/x86_64/getPackage/tcpdump-4.99.0-9.el9.x86_64.rpm && touch /tmp/done; fi"
        else
          CONNECT_3RDPARTY_INSTALL="if [ ! -f /tmp/done ]; then curl https://download.rockylinux.org/pub/rocky/8/AppStream/x86_64/kickstart/Packages/t/tcpdump-4.9.3-5.el8.x86_64.rpm -o tcpdump-4.9.3-1.el8.x86_64.rpm && rpm -Uvh tcpdump-4.9.3-1.el8.x86_64.rpm && yum -y install --disablerepo='Confluent*' bind-utils openssl unzip findutils net-tools nc jq which iptables libmnl krb5-workstation krb5-libs vim && yum clean all && rm -rf /var/cache/yum && touch /tmp/done; fi"
        fi
      fi
    else
      export CONNECT_USER="root"
      CONNECT_3RDPARTY_INSTALL="if [ ! -f /tmp/done ]; then apt-get update && echo bind-utils openssl unzip findutils net-tools nc jq which iptables tree | xargs -n 1 apt-get install --force-yes -y && rm -rf /var/lib/apt/lists/* && touch /tmp/done; fi"
    fi

    tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
    if [ -z "$PG_VERBOSE_MODE" ]
then
    trap 'rm -rf $tmp_dir' EXIT
else
    log "🐛📂 not deleting tmp dir $tmp_dir"
fi
cat << EOF > $tmp_dir/Dockerfile
FROM ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG}
USER root
# https://github.com/confluentinc/common-docker/pull/743 and https://github.com/adoptium/adoptium-support/issues/1285
RUN if [ -f /etc/yum.repos.d/adoptium.repo ]; then sed -i "s/packages\.adoptium\.net/adoptium\.jfrog\.io/g" /etc/yum.repos.d/adoptium.repo; fi
RUN ${CONNECT_3RDPARTY_INSTALL}
USER ${CONNECT_USER}
EOF
    log "👷📦 Re-building Docker image ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG} to include additional tools"
    # DOCKER_BUILDKIT=0: build on the local image store, like the "Restoring ubi minimal" build above.
    # With a docker-container buildx builder (e.g. BUILDX_BUILDER set in CI), the FROM image patched locally is not visible
    (export_docker_config_without_cred_helpers; DOCKER_BUILDKIT=0 docker build --quiet -t ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG} $tmp_dir)
    if [ $? == 0 ]
    then
      tools_ok="true"
    fi
    rm -rf $tmp_dir
  fi

  if [ "$tools_ok" == "true" ]
  then
    # metadata only layer
    printf 'FROM %s\nLABEL %s="1"\n' "${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG}" "$tools_label" | (export_docker_config_without_cred_helpers; DOCKER_BUILDKIT=0 docker build --quiet -t ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG} -) > /dev/null 2>&1
  fi
  set -e
}


# 🐳 / 🦭 container engine
#
# The playground always drives the container engine through the `docker` CLI, so
# podman is supported the docker-compatible way: either DOCKER_HOST points at the
# podman socket, or `docker` is the shim from the podman-docker package. Nothing
# below changes what is executed, it only tells the user which engine they landed
# on so the error messages and `playground doctor` can be specific.
function get_container_engine()
{
  if [ ! -z "${PLAYGROUND_CONTAINER_ENGINE:-}" ]
  then
    echo "$PLAYGROUND_CONTAINER_ENGINE"
    return 0
  fi

  # every test below is inside an if, so it is safe under set -e and this function
  # must not touch the errexit state of its caller.
  # the two local checks come first so that the usual podman setups never pay for
  # a round trip to the engine
  local engine="docker"
  if [[ "${DOCKER_HOST:-}" == *podman* ]]
  then
    engine="podman"
  # podman-docker installs a `docker` shim whose --version says "podman version x.y.z"
  elif docker --version 2>/dev/null | grep -qi "podman"
  then
    engine="podman"
  # docker CLI talking to a podman socket: the compat /version endpoint advertises
  # a "Podman Engine" component
  elif docker version --format '{{json .Server}}' 2>/dev/null | grep -qi "podman"
  then
    engine="podman"
  elif docker info --format '{{json .}}' 2>/dev/null | grep -qi "podman"
  then
    engine="podman"
  fi

  export PLAYGROUND_CONTAINER_ENGINE="$engine"
  echo "$engine"
}

function container_engine_is_podman()
{
  [ "$(get_container_engine)" = "podman" ]
}

# the classic builder (DOCKER_BUILDKIT=0, for `docker build` and `docker compose build`)
# does not know which registries a build will pull from, so it asks every credHelpers
# entry of ~/.docker/config.json for credentials up front: with corporate helpers
# (ECR through granted/SSO...) that means browser prompts and 403 errors on each build.
# Point DOCKER_CONFIG at a mirror of the docker config without credHelpers: contexts,
# cli-plugins, credsStore and auths are kept, the helpers are simply never called.
function export_docker_config_without_cred_helpers()
{
  local src="${DOCKER_CONFIG:-$HOME/.docker}"
  local dst="${TMPDIR:-/tmp}"
  dst="${dst%/}/playground-docker-config-$(id -u)"

  # already mirrored (DOCKER_CONFIG is inherited by nested playground calls)
  if [ "$src" = "$dst" ] || [ ! -f "$src/config.json" ] || ! grep -q '"credHelpers"' "$src/config.json" || ! command -v jq > /dev/null 2>&1
  then
    return 0
  fi

  mkdir -p "$dst" || return 0
  local f
  for f in "$src"/* "$src"/.[!.]*
  do
    if [ -e "$f" ] && [ "$(basename "$f")" != "config.json" ]
    then
      ln -sfn "$f" "$dst/$(basename "$f")"
    fi
  done
  if jq 'del(.credHelpers)' "$src/config.json" > "$dst/config.json.tmp" 2>/dev/null
  then
    mv "$dst/config.json.tmp" "$dst/config.json"
    export DOCKER_CONFIG="$dst"
    # the mirror is a snapshot: anything that must persist, like the current docker
    # context set by switch-podman / switch-docker, has to be written to the original
    export PLAYGROUND_DOCKER_CONFIG_ORIGINAL="$src"
  fi
}

# with podman, `docker build` and `docker compose build` go through buildx, which
# runs BuildKit in its own container: it pulls FROM images from the registry instead
# of using podman's local ones (so images patched by maybe_create_image are ignored),
# and with that driver the result is never loaded back, it stays in the build cache.
# The classic builder goes through podman's own /build endpoint and has neither issue.
# Only the cheap DOCKER_HOST test here, this runs every time the file is sourced;
# `playground doctor` covers the other ways of reaching podman.
if [[ "${DOCKER_HOST:-}" == *podman* ]] || [ "${PLAYGROUND_CONTAINER_ENGINE:-}" = "podman" ]
then
  export DOCKER_BUILDKIT=0
  export_docker_config_without_cred_helpers
# podman reached through a docker context instead: only pay for `docker context
# inspect` (a local file read, no engine round trip) when a context is in use
elif [ -z "${DOCKER_HOST:-}" ] && { [ -n "${DOCKER_CONTEXT:-}" ] || grep -q '"currentContext"' "${DOCKER_CONFIG:-$HOME/.docker}/config.json" 2>/dev/null; }
then
  if docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null | grep -q podman
  then
    export DOCKER_BUILDKIT=0
    export_docker_config_without_cred_helpers
  fi
fi

# 📂 host paths for bind mounts
#
# the docker CLI sends a bind mount source verbatim, and the engine resolves it on
# its side. On macOS /tmp is a symlink to /private/tmp: Docker Desktop shares both,
# but a podman machine cannot share /tmp (its VM needs its own), so `-v ${PLAYGROUND_HOST_TMP_DIR}:/tmp`
# silently mounts the VM's tmpfs, which the container cannot even write to.
# /private is shared by both, so always mount the resolved path. On Linux it is /tmp.
# Exported so that docker compose files can use ${PLAYGROUND_HOST_TMP_DIR:-/tmp}.
export PLAYGROUND_HOST_TMP_DIR="$(cd /tmp && pwd -P)"

# same thing for a path coming from a flag or a variable, which may live under /tmp:
# resolve its symlinks before using it as a bind mount source
function host_path()
{
  local path="$1"
  if [ -d "$path" ]
  then
    (cd "$path" && pwd -P)
  elif [ -d "$(dirname "$path")" ]
  then
    echo "$(cd "$(dirname "$path")" && pwd -P)/$(basename "$path")"
  else
    echo "$path"
  fi
}

# printed whenever the engine is unreachable, tailored to what is installed.
# pass any argument to drop the "run playground doctor" hint (doctor itself uses it)
function log_container_engine_not_running()
{
  logerror "Cannot connect to the container engine."
  if [ ! -z "${DOCKER_HOST:-}" ]
  then
    logerror "DOCKER_HOST is set to ${DOCKER_HOST}, make sure that socket is up."
  fi
  if command -v podman >/dev/null 2>&1 || [ "$(get_container_engine)" = "podman" ]
  then
    logerror "the playground talks to podman through the docker-compatible socket:"
    if [[ "$OSTYPE" == "darwin"* ]]
    then
      logerror "  podman machine start"
      logerror "  export DOCKER_HOST=\"unix://\$(podman machine inspect --format '{{.ConnectionInfo.PodmanSocket.Path}}')\""
    else
      logerror "  sudo systemctl enable --now podman.socket   (rootful, see https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%a6%ad-using-podman-instead-of-docker)"
      logerror "  export DOCKER_HOST=\"unix:///run/podman-api/podman.sock\""
    fi
  else
    logerror "Is the docker daemon running?"
  fi
  if [ -z "${1:-}" ]
  then
    logerror "👉 run 'playground doctor' for a full check of the container engine"
  fi
}

function verify_docker_and_memory()
{
  set +e
  docker info > /dev/null 2>&1
  if [[ $? -ne 0 ]]
  then
    log_container_engine_not_running
    exit 1
  fi
  set -e
  # Check only with Mac OS
  # if [[ "$OSTYPE" == "darwin"* ]]
  # then
  #   # Verify Docker memory is increased to at least 8GB
  #   DOCKER_MEMORY=$(docker system info | grep Memory | grep -o "[0-9\.]\+")
  #   if (( $(echo "$DOCKER_MEMORY 7.0" | awk '{print ($1 < $2)}') )); then
  #       logerror "WARNING: Did you remember to increase the memory available to Docker to at least 8GB (default is 2GB)? Demo may otherwise not work properly"
  #       exit 1
  #   fi
  # fi
  return 0
}


function verify_confluent_login()
{
  local cmd="$1"
  set +e
  output=$($cmd 2>&1)
  set -e
  if [ "${output}" = "Error: You must login to run that command." ] || [ "${output}" = "Error: Your session has expired. Please login again." ]; then
    logerror "This script requires confluent CLI to be logged in. Please execute 'confluent login' and run again."
    exit 1
  fi
}

function verify_confluent_details()
{
    if [ "$(confluent prompt -f "%E")" = "(none)" ]
    then
        logerror "confluent command is badly configured: environment is not set"
        logerror "Example: confluent kafka environment list"
        logerror "then: confluent kafka environment use <environment id>"
        exit 1
    fi

    if [ "$(confluent prompt -f "%K")" = "(none)" ]
    then
        logerror "confluent command is badly configured: cluster is not set"
        logerror "Example: confluent kafka cluster list"
        logerror "then: confluent kafka cluster use <cluster id>"
        exit 1
    fi

    if [ "$(confluent prompt -f "%a")" = "(none)" ]
    then
        logerror "confluent command is badly configured: api key is not set"
        logerror "Example: confluent api-key store <api key> <password>"
        logerror "then: confluent api-key use <api key>"
        exit 1
    fi

    CCLOUD_PROMPT_FMT='You will be using Confluent Cloud cluster with user={{fgcolor "green" "%u"}}, environment={{fgcolor "red" "%E"}}, cluster={{fgcolor "cyan" "%K"}}, api key={{fgcolor "yellow" "%a"}}'
    confluent prompt -f "$CCLOUD_PROMPT_FMT"
}

function check_if_continue()
{
  if [ ! -z "$GITHUB_RUN_NUMBER" ]
  then
      # running with github actions, continue
      return
  fi
  # no answer can come (stdin closed: a script, an agent): asking again called this function forever
  if ! read -p "Continue (y/n)?" choice
  then
    logerror "❌ no answer to 'Continue (y/n)?': stdin is closed, answer it in a terminal"
    exit 1
  fi
  case "$choice" in
  y|Y ) ;;
  n|N ) exit 0;;
  * ) logwarn "invalid response <$choice>! Please enter y or n."; check_if_continue;;
  esac
}

function check_if_continue_before_cleanup()
{
  # same question as check_if_continue, asked by the cleanup function of an example before it deletes the
  # cloud resources it created (a last chance to look at them). The difference: when no answer can come
  # (stdin closed: a script, an agent, run-tests.sh), check_if_continue exits, the deletion never runs and
  # the resources stay up and billed, so here the cleanup continues instead.
  if [ ! -t 0 ]
  then
      logwarn "🧹 nobody can answer 'Continue (y/n)?' (stdin is closed): deleting the cloud resources created by this example"
      return
  fi
  check_if_continue
}

function check_if_skip() {

  # playground cloud-resources cleanup --dry-run: show the command, run nothing
  if [[ -n "${dry_run:-}" ]]
  then
    log "🔎 dry-run, would run: $1"
    return 0
  fi

  if [[ -n "$force" ]] || [ ! -z "$GITHUB_RUN_NUMBER" ]
  then
    eval "$1"
  else
    if ! read -p "Do you want to skip this command? (y/n) " reply
    then
      # no answer possible (no terminal): skipped, rather than asking again forever
      logwarn "no answer (no terminal?): skipping the command, use --force to run it"
      return 0
    fi

    case "$reply" in
    y|Y ) log "Skipping command...";;
    n|N ) eval "$1";;
    * ) logwarn "invalid response <$reply>! Please enter y or n."; check_if_skip "$1";;
    esac
  fi
}

function create_topic()
{
  local topic="$1"
  # log "Check if topic $topic exists"
  confluent kafka topic create "$topic" --partitions 1 --dry-run > /dev/null 2>/dev/null
  if [[ $? == 0 ]]; then
    log "Create topic $topic"
    log "confluent kafka topic create $topic --partitions 1"
    confluent kafka topic create "$topic" --partitions 1 && record_ccloud_created_topic "$topic" || true
  else
    log "Topic $topic already exists"
  fi
}

function delete_topic()
{
  local topic="$1"
  # log "Check if topic $topic exists"
  confluent kafka topic create "$topic" --partitions 1 --dry-run > /dev/null 2>/dev/null
  if [[ $? != 0 ]]; then
    log "Delete topic $topic"
    log "confluent kafka topic delete $topic --force"
    confluent kafka topic delete "$topic" --force || true
  else
    log "Topic $topic does not exist"
  fi
}

# Confluent Cloud resources created by this user are recorded in a local ledger, one
# "<kafka cluster id> <entry> <run id>" per line, where <entry> is a topic name,
# "prefix:<topic prefix>" or "connector:<connector name>", and <run id> identifies the
# 'playground run' that created it (empty for lines written before run ids existed).
# 'playground cloud-resources cleanup' uses it to delete only the user's topics when the cluster
# is shared with other people (topic names are generic, they can't be matched on the username),
# and the end-of-run cleanup to delete only what the last run created.
# Kept out of .ccloud, which 'playground cleanup-cloud-details' wipes.
function get_ccloud_created_topics_file () {
  get_kafka_docker_playground_dir
  ccloud_created_topics_file="$KAFKA_DOCKER_PLAYGROUND_DIR/playground-ccloud-created-topics"
}

function get_ccloud_kafka_cluster_id () {
  get_kafka_docker_playground_dir
  grep "KAFKA CLUSTER ID" $KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/ak-tools-ccloud.delta 2>/dev/null | cut -d " " -f 5
}

function get_ccloud_environment_id () {
  get_kafka_docker_playground_dir
  grep "ENVIRONMENT ID" $KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/ak-tools-ccloud.delta 2>/dev/null | cut -d " " -f 4
}

# Prints "--environment <env id> --cluster <cluster id>" of the cluster of the current ccloud run (from
# .ccloud/ak-tools-ccloud.delta, written by bootstrap_ccloud_environment), nothing when unknown. Pass it to the confluent
# CLI instead of relying on its current environment / cluster: that is a global setting (~/.confluent/config.json)
# that another playground session, or the user, can switch at any time during a run.
function get_ccloud_cluster_flags () {
  local environment_id cluster_id
  environment_id=$(get_ccloud_environment_id)
  cluster_id=$(get_ccloud_kafka_cluster_id)
  if [ -n "$environment_id" ] && [ -n "$cluster_id" ]
  then
    echo "--environment $environment_id --cluster $cluster_id"
  fi
}

# $1 = topic, "prefix:<topic prefix>" or "connector:<connector name>"
function record_ccloud_created_topic () {
  local entry="$1"
  local cluster_id
  local run_id
  cluster_id=$(get_ccloud_kafka_cluster_id)
  if [ -z "$cluster_id" ]
  then
    return 0
  fi
  # set by 'playground run' for the example script, otherwise the last ccloud run
  run_id="${PG_CCLOUD_RUN_ID:-$(playground state get run.ccloud_run_id 2>/dev/null)}"
  get_ccloud_created_topics_file
  # re-recording moves the entry to the current run
  forget_ccloud_recorded_topic "$cluster_id" "$entry"
  echo "$cluster_id $entry $run_id" >> "$ccloud_created_topics_file"
}

function record_ccloud_created_connector () {
  record_ccloud_created_topic "connector:$1"
}

# Recorded entries of a cluster, optionally only those of run $2
function get_ccloud_recorded_entries () {
  local cluster_id="$1"
  local run_id="$2"
  get_ccloud_created_topics_file
  if [ -f "$ccloud_created_topics_file" ]
  then
    awk -v c="$cluster_id" -v r="$run_id" '$1 == c && (r == "" || $3 == r) {print $2}' "$ccloud_created_topics_file" | sort -u
  fi
}

# Recorded topics and topic prefixes of a cluster, optionally only those of run $2
function get_ccloud_recorded_topics () {
  get_ccloud_recorded_entries "$1" "$2" | grep -v '^connector:'
}

# Recorded connectors of a cluster, optionally only those of run $2
function get_ccloud_recorded_connectors () {
  get_ccloud_recorded_entries "$1" "$2" | grep '^connector:' | sed 's/^connector://'
}

# Recorded topics of a cluster (optionally only those of run $3) that exist in $2 (list of
# existing topics): exact entries, plus every existing topic starting with a recorded prefix
function get_ccloud_recorded_topics_matching () {
  local cluster_id="$1"
  local existing_topics="$2"
  local run_id="$3"
  local entry
  for entry in $(get_ccloud_recorded_topics "$cluster_id" "$run_id")
  do
    if [[ $entry == prefix:* ]]
    then
      echo "$existing_topics" | awk -v p="${entry#prefix:}" 'index($0, p) == 1'
    else
      echo "$existing_topics" | grep -Fx -- "$entry"
    fi
  done | sort -u
}

# Topics a fully managed or custom source connector writes to, as set in its config: recorded
# as exact names (kafka.topic, api1.topics, table1.topic...) or as prefixes (topic.prefix,
# dynamics365.topic.prefix, database.server.name). Names with a ${...} template are skipped,
# they can't be resolved without the source system.
# $1 = connector config as a JSON object
function record_ccloud_connector_output_topics () {
  local config="$1"
  local topic
  local prefix
  for topic in $(echo "$config" | jq -r 'to_entries[] | select(.key | test("^(kafka\\.topic|couchbase\\.topic|redo\\.log\\.topic\\.name|state\\.topic\\.name|[a-z]+[0-9]+\\.topics?)$")) | .value | strings' 2>/dev/null | tr ',' '\n' | tr -d ' ')
  do
    if [[ $topic != *'${'* ]]
    then
      record_ccloud_created_topic "$topic"
    fi
  done
  for prefix in $(echo "$config" | jq -r 'to_entries[] | select(.key | test("^(topic\\.prefix|[a-z0-9]+\\.topic\\.prefix|database\\.server\\.name)$")) | .value | strings' 2>/dev/null | tr -d ' ')
  do
    if [[ $prefix != *'${'* ]]
    then
      record_ccloud_created_topic "prefix:$prefix"
    fi
  done
}

function forget_ccloud_recorded_topic () {
  local cluster_id="$1"
  local entry="$2"
  get_ccloud_created_topics_file
  if [ -f "$ccloud_created_topics_file" ]
  then
    awk -v c="$cluster_id" -v e="$entry" '!($1 == c && $2 == e)' "$ccloud_created_topics_file" > "$ccloud_created_topics_file.tmp"
    mv "$ccloud_created_topics_file.tmp" "$ccloud_created_topics_file"
  fi
}

# Topics a fully managed connector creates on its own: dead letter queue and, for connectors
# with a reporter (HTTP, Lambda, Azure Functions, ServiceNow...), success and error topics.
# Defaults are dlq-<lcc id>, success-<lcc id> and error-<lcc id>, the config can override them
# and use ${connector} as a placeholder for the lcc id.
# $1 = connector id (lcc-xxxx), $2 = connector config as a JSON object
function get_ccloud_connector_related_topics () {
  local connector_id="$1"
  local config="$2"

  if [ -z "$connector_id" ]
  then
    return 0
  fi
  {
    echo "dlq-$connector_id"
    echo "success-$connector_id"
    echo "error-$connector_id"
    echo "$config" | jq -r '.["errors.deadletterqueue.topic.name", "reporter.error.topic.name", "reporter.result.topic.name"] // empty' 2>/dev/null | sed "s/\${connector}/$connector_id/g"
  } | grep -v '^$' | sort -u
}

function version_gt() {
  local v1=$(echo "$1" | cut -d'-' -f1 | tr -cd '0-9.' | sed 's/\.*$//')
  local v2=$(echo "$2" | cut -d'-' -f1 | tr -cd '0-9.' | sed 's/\.*$//')
  test "$(printf '%s\n' "$v1" "$v2" | sort -V | head -n 1)" != "$v1";
}

function get_docker_compose_version() {
  docker compose version --short
}

function check_docker_compose_version() {
  REQUIRED_DOCKER_COMPOSE_VER=${1:-"1.28.0"}
  DOCKER_COMPOSE_VER=$(get_docker_compose_version)

  if version_gt $REQUIRED_DOCKER_COMPOSE_VER $DOCKER_COMPOSE_VER; then
    logerror "docker compose version ${REQUIRED_DOCKER_COMPOSE_VER} or greater is required. Current reported version: ${DOCKER_COMPOSE_VER}"
    exit 1
  fi
}

function get_bash_version() {
  bash_major_version=$(bash --version | head -n1 | awk '{print $4}')
  major_version="${bash_major_version%%.*}"
  echo "$major_version"
}

function check_bash_version() {
  REQUIRED_BASH_VER=${1:-"4"}
  BASH_VER=$(get_bash_version)

  if version_gt $REQUIRED_BASH_VER $BASH_VER; then
    logerror "bash version ${REQUIRED_BASH_VER} or greater is required. Current reported version: ${BASH_VER}"
    exit 1
  fi
}

function check_and_update_playground_version() {
  check_repo_version=$(playground config get check-and-update-repo-version)
  if [ "$check_repo_version" == "" ]
  then
      playground config set check-and-update-repo-version true
  fi

  if [ "$check_repo_version" == "true" ] || [ "$check_repo_version" == "" ]
  then
    # git fetch costs from 0.5s to several seconds (VPN...): do it at most every 6 hours
    now=$(date +%s)
    last_check=$(playground state get repo.last_version_check)
    if [[ "$last_check" =~ ^[0-9]+$ ]] && [ $(( now - last_check )) -lt 21600 ]
    then
      return
    fi
    playground state set repo.last_version_check "$now"

    set +e
    X=3
    git fetch
    latest_commit_date=$(git log -1 --format=%cd --date=short)
    remote_commit_date=$(git log -1 --format=%cd --date=short origin/master)

    if [[ "$OSTYPE" == "darwin"* ]]
    then
      latest_commit_date_seconds=$(date -j -f "%Y-%m-%d" "$latest_commit_date" +%s)
      remote_commit_date_seconds=$(date -j -f "%Y-%m-%d" "$remote_commit_date" +%s)
    else
      latest_commit_date_seconds=$(date -d "$latest_commit_date" +%s)
      remote_commit_date_seconds=$(date -d "$remote_commit_date" +%s)
    fi

    difference=$(( (remote_commit_date_seconds - latest_commit_date_seconds) / (60*60*24) ))

    if [ $difference -gt $X ]
    then
        logwarn "🥶 The current repo version is older than $X days ($difference days), now trying to refresh your version using git pull (disable with 'playground config check-and-update-repo-version false')"
        set +e
        git pull
        if [ $? -ne 0 ]
        then
          logerror "❌ Error while pulling the latest version of the repo. Please check your git configuration/error message, do you still want to continue using outdated version ?"
          check_if_continue
        else
          log "🔄 The repo version is now up to date, calling <playground re-run> to restart your example now."
          playground re-run
        fi
    fi
    set -e
  fi
}

function get_ccs_or_ce_specifics() {
  if [[ $CP_CONNECT_IMAGE == *"cp-kafka-"* ]]
  then
    #log "Ⓜ️ detected connect community image used, disabling Monitoring Interceptors"
    export CONNECT_CONSUMER_INTERCEPTOR_CLASSES=""
    export CONNECT_PRODUCER_INTERCEPTOR_CLASSES=""
  elif version_gt $TAG_BASE "7.9.99"
  then
    #log "Ⓜ️ disabling Monitoring Interceptors as CP image is > 8"
    export CONNECT_CONSUMER_INTERCEPTOR_CLASSES=""
    export CONNECT_PRODUCER_INTERCEPTOR_CLASSES=""
  else
    export CONNECT_CONSUMER_INTERCEPTOR_CLASSES="io.confluent.monitoring.clients.interceptor.MonitoringConsumerInterceptor"
    export CONNECT_PRODUCER_INTERCEPTOR_CLASSES="io.confluent.monitoring.clients.interceptor.MonitoringProducerInterceptor"
  fi

  if [[ $CP_KAFKA_IMAGE == *"cp-kafka" ]]
  then
    log "Ⓜ️ detected kafka community image used, disabling Metrics Reporter"
    export KAFKA_METRIC_REPORTERS=""
  else
    export KAFKA_METRIC_REPORTERS="io.confluent.metrics.reporter.ConfluentMetricsReporter"
  fi
}

function determine_confluent_telemetry() {
  export TELEMETRY_DOCKER_COMPOSE_FILE_OVERRIDE=""
  if type load_secrets_env_vars > /dev/null 2>&1
  then
    load_secrets_env_vars CONFLUENT_CLOUD_API_KEY CONFLUENT_CLOUD_API_SECRET
  fi
  if [ -z "$CONFLUENT_CLOUD_API_KEY" ] || [ -z "$CONFLUENT_CLOUD_API_SECRET" ]
  then
    return
  fi

  if [[ $CP_KAFKA_IMAGE == *"cp-kafka" ]] || [[ $CP_CONNECT_IMAGE == *"cp-kafka-"* ]]
  then
    [ -n "$PG_NO_CP_LOGS" ] || logwarn "📡 Confluent Telemetry Reporter (proactive support) is not enabled as community images are used"
    return
  fi

  if ! version_gt $TAG_BASE "5.9.99"
  then
    [ -n "$PG_NO_CP_LOGS" ] || logwarn "📡 Confluent Telemetry Reporter (proactive support) is not enabled as it requires CP version >= 6.0"
    return
  fi

  [ -n "$PG_NO_CP_LOGS" ] || log "📡 Enabling Confluent Telemetry Reporter (proactive support) as CONFLUENT_CLOUD_API_KEY and CONFLUENT_CLOUD_API_SECRET environment variables are set"
  export TELEMETRY_DOCKER_COMPOSE_FILE_OVERRIDE="-f ${DIR_UTILS}/../environment/plaintext/docker-compose-telemetry.yml"
  if [ "$ENABLE_KRAFT" == "true" ]
  then
    export TELEMETRY_DOCKER_COMPOSE_FILE_OVERRIDE="${TELEMETRY_DOCKER_COMPOSE_FILE_OVERRIDE} -f ${DIR_UTILS}/../environment/plaintext/docker-compose-telemetry-kraft.yml"
  fi
}

# brokers only export metrics to prometheus-c3-v2 (control-center profile) when Control Center is enabled.
# Use the flag persisted by set_profiles rather than ENABLE_CONTROL_CENTER: it describes the running
# environment, also when run.docker_command is replayed later (container recreate...) from another shell
function determine_c3_telemetry() {
  export C3_TELEMETRY_ENABLED="false"
  if [ "$(playground state get flags.ENABLE_CONTROL_CENTER)" == "1" ]
  then
    export C3_TELEMETRY_ENABLED="true"
  fi
}

function determine_kraft_mode() {
  TAG_BASE=$(echo $TAG | cut -d "-" -f1)
  first_version=${TAG_BASE}
  if [[ -n $ENABLE_KRAFT ]] || version_gt $first_version "7.9.99"
  then
    # called by 'playground run' then by the environment: logged once, with the first reason
    if [[ -n $ENABLE_KRAFT ]]
    then
      [ -n "$KRAFT_MODE_LOGGED" ] || log "🛰️ Starting up Confluent Platform in Kraft mode as ENABLE_KRAFT environment variable is set"
      if ! version_gt $TAG_BASE "7.3.99"
      then
        logerror "❌ Kraft mode is not supported with playground for CP version < 7.4, please use Zookeeper mode"
        exit 1
      fi
    else
      [ -n "$KRAFT_MODE_LOGGED" ] || log "🛰️ Starting up Confluent Platform in Kraft mode as CP version is > 8"
    fi
    export KRAFT_MODE_LOGGED="true"
    export ENABLE_KRAFT="true"
    export KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE="-f ${DIR_UTILS}/../environment/plaintext/docker-compose-kraft.yml"
    if [[ $CP_KAFKA_IMAGE == *"cp-kafka" ]] && version_gt $TAG_BASE "7.9.99"
    then
      KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE="${KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE} -f ${DIR_UTILS}/../environment/plaintext/docker-compose-kraft-community.yml"
    fi
    export MDC_KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE="-f ${DIR_UTILS}/../environment/mdc-plaintext/docker-compose-kraft.yml"
    export CONTROLLER_SECURITY_PROTOCOL_MAP=",CONTROLLER:PLAINTEXT"
    export KAFKA_AUTHORIZER_CLASS_NAME="org.apache.kafka.metadata.authorizer.StandardAuthorizer"
  else
    log "👨‍🦳 Starting up Confluent Platform in Zookeeper mode"
    export ENABLE_ZOOKEEPER="true"
    export KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE=""
    export MDC_KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE=""
    export CONTROLLER_SECURITY_PROTOCOL_MAP=""

    # Migrate SimpleAclAuthorizer to AclAuthorizer #1276
    if version_gt $TAG "5.3.99"
    then
      export KAFKA_AUTHORIZER_CLASS_NAME="kafka.security.authorizer.AclAuthorizer"
    else
      export KAFKA_AUTHORIZER_CLASS_NAME="kafka.security.auth.SimpleAclAuthorizer"
    fi
  fi
}

# Control Center next-gen, its Prometheus and its Alertmanager share one config folder (/mnt/config, CONFIG_PATH of the
# prometheus-c3-v2 and alertmanager-c3-v2 images): a fresh copy of environment/plaintext/control-center-v2-config at
# each start, in control-center-v2-config-run/ (git ignored), because Control Center writes in it (the triggers and
# actions created in its UI)
function prepare_control_center_config() {
  local template="${DIR}/../../environment/plaintext/control-center-v2-config"
  local run="${DIR}/../../environment/plaintext/control-center-v2-config-run"
  if [ -d "$template" ]
  then
    rm -rf "$run"
    cp -R "$template" "$run"
  fi
}

function set_profiles() {
  local nb_connect_services_value="${nb_connect_services:-0}"
  local docker_compose_file_override="${DOCKER_COMPOSE_FILE_OVERRIDE:-}"

  # https://docs.docker.com/compose/profiles/
  profile_zookeeper_command=""
  if [ -z "$ENABLE_ZOOKEEPER" ]
  then
    log "🛑 zookeeper is disabled"
    playground state del flags.ENABLE_ZOOKEEPER
  else
    log "👨‍⚕️ zookeeper is enabled"
    profile_zookeeper_command="--profile zookeeper"
    playground state set flags.ENABLE_ZOOKEEPER 1
  fi

  # profile_kraft_command=""
  # if [ -z "$ENABLE_KRAFT" ]
  # then
  #   log "🛑 kraft is disabled"
  #   playground state del flags.ENABLE_KRAFT
  # else
  #   log "🛰️ kraft is enabled"
  #   profile_kraft_command="--profile kraft"
  #   playground state set flags.ENABLE_KRAFT 1
  # fi


  profile_control_center_command=""
  if [ -z "$ENABLE_CONTROL_CENTER" ]
  then
    log "🛑 control-center is disabled"
    playground state del flags.ENABLE_CONTROL_CENTER
  else
    log "💠 control-center is enabled"
    log "Use http://localhost:9021 to login"
    profile_control_center_command="--profile control-center"
    playground state set flags.ENABLE_CONTROL_CENTER 1
    prepare_control_center_config
  fi
  determine_c3_telemetry

  # Check if ENABLE_FLINK is set to true
  profile_flink=""
  if [ -z "$ENABLE_FLINK" ] 
  then
    log "🛑 Starting services without Flink"
    playground state del flags.ENABLE_FLINK
    export flink_connectors=""
  else
    log "🐿️ Starting services with Flink"
    log "🌐 Flink UI (jobs, operators, back pressure, checkpoints, exceptions): http://localhost:18081, or playground flink ui"
    profile_flink="--profile flink"
    playground state set flags.ENABLE_FLINK 1
    source ${DIR}/../../scripts/flink_download_connectors.sh
  fi

  profile_ksqldb_command=""
  if [ -z "$ENABLE_KSQLDB" ]
  then
    log "🛑 ksqldb is disabled"
    playground state del flags.ENABLE_KSQLDB
  else
    log "🚀 ksqldb is enabled"
    log "🔧 You can run ksqlDB statements with: playground ksqldb sql (stdin or --file), see playground ksqldb --help"
    profile_ksqldb_command="--profile ksqldb"
    playground state set flags.ENABLE_KSQLDB 1
  fi

  profile_rest_proxy_command=""
  if [ -z "$ENABLE_RESTPROXY" ]
  then
    log "🛑 REST Proxy is disabled"
    playground state del flags.ENABLE_RESTPROXY
  else
    log "📲 REST Proxy is enabled"
    profile_rest_proxy_command="--profile rest-proxy"
    playground state set flags.ENABLE_RESTPROXY 1
  fi

  # defined grafana variable and when profile is included/excluded
  profile_grafana_command=""
  if [ -z "$ENABLE_JMX_GRAFANA" ]
  then
    log "🛑 Grafana is disabled"
    playground state del flags.ENABLE_JMX_GRAFANA
  else
    log "📊 Grafana is enabled"
    profile_grafana_command="--profile grafana"
    playground state set flags.ENABLE_JMX_GRAFANA 1
  fi
  profile_kcat_command=""
  if [ -z "$ENABLE_KCAT" ]
  then
    log "🛑 kcat is disabled"
    playground state del flags.ENABLE_KCAT
  else
    log "🧰 kcat is enabled"
    profile_kcat_command="--profile kcat"
    playground state set flags.ENABLE_KCAT 1
  fi
  profile_conduktor_command=""
  if [ -z "$ENABLE_CONDUKTOR" ]
  then
    log "🛑 conduktor is disabled"
    playground state del flags.ENABLE_CONDUKTOR
  else
    log "🐺 conduktor is enabled"
    log "Use http://localhost:8080/console to login"
    profile_conduktor_command="--profile conduktor"
    playground state set flags.ENABLE_CONDUKTOR 1
  fi
  # --enable-sql-datagen: no container anymore, playground run injects rows with the benchmark-load.bash of the example
  profile_sql_datagen_command=""
  if [ ! -z "$ENABLE_SQL_DATAGEN" ]
  then
    playground state set flags.ENABLE_SQL_DATAGEN 1
  else
    playground state del flags.ENABLE_SQL_DATAGEN
  fi

  #define kafka_nodes variable and when profile is included/excluded
  profile_kafka_nodes_command=""
  if [ -z "$ENABLE_KAFKA_NODES" ]
  then
    profile_kafka_nodes_command=""
    playground state del flags.ENABLE_KAFKA_NODES
  else
    log "3️⃣  Multi broker nodes enabled, internal topics with replication factor 3 and min ISR 2"
    profile_kafka_nodes_command="--profile kafka_nodes"
    playground state set flags.ENABLE_KAFKA_NODES 1
  fi
  set_internal_topics_replication

  # 3 KRaft controllers (KRaft mode) or 3 ZooKeeper nodes (ZooKeeper mode), so that one of them can stop
  # without losing the quorum. controller_nodes_containers is for the environments that start a first set of
  # containers before the others (sasl-scram, rbac-sasl-plain): the quorum needs 2 of the 3 nodes
  profile_controller_nodes_command=""
  controller_nodes_containers=""
  if [ -z "$ENABLE_CONTROLLER_NODES" ]
  then
    playground state del flags.ENABLE_CONTROLLER_NODES
  elif [ -n "$PLAYGROUND_CFK_MODE" ]
  then
    # CFK mode scales the KRaftController (or Zookeeper) CR replicas, not docker-compose profiles.
    log "🗳️  Multiple controllers mode is enabled for CFK (3 KRaft controller or ZooKeeper pods)"
    playground state set flags.ENABLE_CONTROLLER_NODES 1
  elif [ -n "$ENABLE_KRAFT" ]
  then
    log "🗳️  Multiple controllers enabled, controller2 and controller3 containers will be started (KRaft quorum of 3 voters)"
    profile_controller_nodes_command="--profile controller_nodes"
    controller_nodes_containers="controller2 controller3"
    playground state set flags.ENABLE_CONTROLLER_NODES 1
  else
    log "🗳️  Multiple controllers enabled, zookeeper2 and zookeeper3 containers will be started (ZooKeeper ensemble of 3 nodes)"
    profile_controller_nodes_command="--profile zookeeper_nodes"
    controller_nodes_containers="zookeeper2 zookeeper3"
    playground state set flags.ENABLE_CONTROLLER_NODES 1
  fi
  set_controller_nodes_settings

  # defined 3 Connect variable and when profile is included/excluded
  profile_connect_nodes_command=""
  if [ -z "$ENABLE_CONNECT_NODES" ]
  then
    playground state del flags.ENABLE_CONNECT_NODES
  elif [ -n "$PLAYGROUND_CFK_MODE" ]
  then
    # CFK mode scales Connect via Kubernetes replicas, not docker-compose profiles.
    log "🥉 Multiple Connect nodes mode is enabled for CFK"
    playground state set flags.ENABLE_CONNECT_NODES 1
  elif [[ "$nb_connect_services_value" =~ ^[0-9]+$ ]] && [ "$nb_connect_services_value" -gt 1 ]
  then
    log "🥉 Multiple Connect nodes mode is enabled, connect2 and connect 3 containers will be started"
    profile_connect_nodes_command="--profile connect_nodes"
    export CONNECT_NODES_PROFILES="connect_nodes"
    playground state set flags.ENABLE_CONNECT_NODES 1
  else
    if [ -z "$docker_compose_file_override" ] || [ ! -f "$docker_compose_file_override" ]
    then
      log "🥉 Multiple connect nodes mode is enabled, connect2 and connect 3 containers will be started"
      profile_connect_nodes_command="--profile connect_nodes"
      playground state set flags.ENABLE_CONNECT_NODES 1
    else
      logerror "🛑 Could not find connect2 and connect3 in ${docker_compose_file_override}. Update the yaml files to contain the connect2 && connect3 in ${docker_compose_file_override}"
      exit 1
    fi
  fi
}

function get_confluent_version() {
  confluent version | grep "^Version:" | cut -d':' -f2 | cut -d'v' -f2
}

function get_ansible_version() {
  ansible --version | grep "core" | cut -d'[' -f2 | cut -d']' -f1 | cut -d' ' -f 2
}

# minimum Confluent CLI for everything that creates Confluent Cloud API keys (bootstrap_ccloud_environment, playground flink
# sql on Confluent Cloud, playground account ccloud setup): 4.85.0 has confluent api-key create --expires-at, which the
# playground uses so that its keys expire and are rotated (ccloud_api_key_expires_at_flags, ccloud_renew_api_key_if_expiring).
# CI installs the latest one
CONFLUENT_CLI_MIN_VERSION="4.85.0"

# the command that updates the Confluent CLI, for how it was installed: the Homebrew formula of the Confluent tap
# (confluentinc/tap/cli) is updated by brew, 'confluent update' would be refused or undone by the next brew upgrade
function confluent_cli_update_command () {
  local path
  path=$(command -v confluent 2> /dev/null)
  path=$(readlink -f "$path" 2> /dev/null || echo "$path")
  if [[ "$path" == */Cellar/cli/* ]]
  then
    echo "brew upgrade confluentinc/tap/cli"
  elif [[ "$path" == */Caskroom/* ]] || [[ "$path" == */Cellar/confluent-cli/* ]]
  then
    echo "brew upgrade confluent-cli"
  else
    echo "confluent update --yes"
  fi
}

function check_confluent_version() {
  REQUIRED_CONFLUENT_VER=${1:-"4.0.0"}
  CONFLUENT_VER=$(get_confluent_version)

  if version_gt $REQUIRED_CONFLUENT_VER $CONFLUENT_VER; then
    logerror "❌ Confluent CLI ${REQUIRED_CONFLUENT_VER} or later is required, this one is ${CONFLUENT_VER}"
    if [ "$REQUIRED_CONFLUENT_VER" == "$CONFLUENT_CLI_MIN_VERSION" ]
    then
      logerror "   it creates the API keys of the playground with an expiration (confluent api-key create --expires-at), so that they are rotated"
    fi
    logerror "👉 update it with: $(confluent_cli_update_command)"
    exit 1
  fi
}

function container_to_ip() {
    name=$1
    echo $(docker exec $name hostname -I)
}

function block_host() {
    name=$1
    shift 1

    # https://serverfault.com/a/906499
    docker exec --privileged -t $name bash -c "tc qdisc add dev eth0 root handle 1: prio" 2>&1

    for ip in $@; do
        docker exec --privileged -t $name bash -c "tc filter add dev eth0 protocol ip parent 1: prio 1 u32 match ip dst $ip flowid 1:1" 2>&1
    done

    docker exec --privileged -t $name bash -c "tc filter add dev eth0 protocol all parent 1: prio 2 u32 match ip dst 0.0.0.0/0 flowid 1:2" 2>&1
    docker exec --privileged -t $name bash -c "tc filter add dev eth0 protocol all parent 1: prio 2 u32 match ip protocol 1 0xff flowid 1:2" 2>&1
    docker exec --privileged -t $name bash -c "tc qdisc add dev eth0 parent 1:1 handle 10: netem loss 100%" 2>&1
    docker exec --privileged -t $name bash -c "tc qdisc add dev eth0 parent 1:2 handle 20: sfq" 2>&1
}

function remove_partition() {
    for name in $@; do
        docker exec --privileged -t $name bash -c "tc qdisc del dev eth0 root"
    done
}

function aws() {
    if [ ! -z "$AWS_REGION" ]
    then
      if [ ! -f $HOME/.aws/config ]
      then
        aws_tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
        if [ -z "$PG_VERBOSE_MODE" ]
        then
            trap 'rm -rf $aws_tmp_dir' EXIT
        else
            log "🐛📂 not deleting aws tmp dir $aws_tmp_dir"
        fi
cat << EOF > $aws_tmp_dir/config
[default]
region = $AWS_REGION
EOF
      fi
    fi

    if [ ! -z "$AWS_ACCESS_KEY_ID" ] && [ ! -z "$AWS_SECRET_ACCESS_KEY" ]
    then
      AWS_ACCESS_KEY_ID=$(echo "$AWS_ACCESS_KEY_ID"| sed 's/[[:blank:]]//g')
      AWS_SECRET_ACCESS_KEY=$(echo "$AWS_SECRET_ACCESS_KEY"| sed 's/[[:blank:]]//g')
      AWS_SESSION_TOKEN=$(echo "$AWS_SESSION_TOKEN"| sed 's/[[:blank:]]//g')
      # log "💭 Using environment variables AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY"
      if [ -f $aws_tmp_dir/config ]
      then
        docker run --quiet --rm -iv $aws_tmp_dir/config:/root/.aws/config -e AWS_ACCESS_KEY_ID="$AWS_ACCESS_KEY_ID" -e AWS_SECRET_ACCESS_KEY="$AWS_SECRET_ACCESS_KEY" -e AWS_SESSION_TOKEN="$AWS_SESSION_TOKEN" -v $(pwd):/aws -v ${PLAYGROUND_HOST_TMP_DIR}:/tmp amazon/aws-cli "$@"
      else
        docker run --quiet --rm -iv $HOME/.aws/config:/root/.aws/config -e AWS_ACCESS_KEY_ID="$AWS_ACCESS_KEY_ID" -e AWS_SECRET_ACCESS_KEY="$AWS_SECRET_ACCESS_KEY" -e AWS_SESSION_TOKEN="$AWS_SESSION_TOKEN" -v $(pwd):/aws -v ${PLAYGROUND_HOST_TMP_DIR}:/tmp amazon/aws-cli "$@"
      fi
    else
      if [ ! -f $HOME/.aws/credentials ]
      then
        logerror "❌ $HOME/.aws/credentials does not exist"
      else
        # log "💭 AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY are set based on $HOME/.aws/credentials"
        docker run --quiet --rm -iv $HOME/.aws:/root/.aws -v $(pwd):/aws -v ${PLAYGROUND_HOST_TMP_DIR}:/tmp amazon/aws-cli "$@"
      fi
    fi
}

function timeout() {
  verbose_begin
  if [[ $(type -f timeout 2>&1) =~ "not found" ]]; then
    # ignore
    shift
    eval "$@"
  else
    $(type -f timeout | awk '{print $3}') "$@"
  fi
  verbose_end
}

# The JDK 25 of CP 8.3+ warns when a library uses sun.misc.Unsafe (WARNING: sun.misc.Unsafe::arrayBaseOffset has been
# called by ...) or loads a native library (zstd-jni, WARNING: A restricted method in java.lang.System has been called).
# Print the JVM options that allow both, for a java tool run in container $1 (in the image ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG}
# when empty). JDK 22 and older refuse to start with them (Unrecognized option: --sun-misc-unsafe-memory-access=allow),
# and 'playground container change-jdk' puts a JDK 17 in the CP 8.3+ connect container of the HDFS 2 and HBase examples:
# ask the container for its java version instead of trusting the CP version
function get_tool_jdk_jvm_args() {
  local container="$1"
  local java_major=""

  if ! version_gt $CP_CONNECT_TAG "8.2.99"
  then
    return
  fi
  if [ -n "$container" ]
  then
    # openjdk version "25.0.1" 2025-10-21 LTS (a "Picked up JAVA_TOOL_OPTIONS" line can come first)
    if [[ "$environment" == cfk* ]]
    then
      java_major=$(kubectl -n confluent exec "$container" -- java -version 2>&1 | sed -nE 's/.* version "([0-9]+).*/\1/p' | head -1)
    else
      java_major=$(docker exec "$container" java -version 2>&1 | sed -nE 's/.* version "([0-9]+).*/\1/p' | head -1)
    fi
    if [ -z "$java_major" ] || [ "$java_major" -lt 23 ]
    then
      return
    fi
  fi
  echo "--sun-misc-unsafe-memory-access=allow --enable-native-access=ALL-UNNAMED"
}

# CP version of container $1: the tag of its image or, on a host of environment/ansible (no cp image), the version
# cp-ansible installed (archive folder, or the confluent-server / confluent-kafka-connect... package)
function get_container_cp_tag () {
  local container="$1"
  if is_ansible_host "$container"
  then
    docker exec "$container" sh -c 'ls -d /opt/confluent/confluent-[0-9]* 2> /dev/null | sed "s|.*/confluent-||" | sort -V | tail -1; dpkg-query -W -f="\${Version}\n" "confluent-*" 2> /dev/null | cut -d "-" -f 1' 2> /dev/null | grep -E '^[0-9]+\.[0-9]+' | tail -1
    return 0
  fi
  docker inspect -f '{{.Config.Image}}' "$container" 2> /dev/null | awk -F ':' '{print $NF}'
  return 0
}

function get_connect_image() {
  set +e
  CP_CONNECT_TAG=$(get_container_cp_tag connect)
  # mdc-* environments have no connect container but connect-us and connect-europe (same version): without them, the
  # default TAG was used, and a 7.x environment got the options of the CP 8.2+ tools
  if [ -z "$CP_CONNECT_TAG" ]
  then
    for mdc_connect_container in "connect-${PLAYGROUND_CLUSTER:-us}" connect-us connect-europe
    do
      CP_CONNECT_TAG=$(get_container_cp_tag "$mdc_connect_container")
      if [ -n "$CP_CONNECT_TAG" ]
      then
        break
      fi
    done
  fi
  # If docker inspect failed, try kubectl for Kubernetes/CFK environment
  if [ -z "$CP_CONNECT_TAG" ] && command -v kubectl &> /dev/null; then
    CP_CONNECT_TAG=$(kubectl get pod -l app=connect -o jsonpath='{.items[0].spec.containers[0].image}' 2> /dev/null | cut -d ":" -f 2)
  fi
  set -e
  if [ "$CP_CONNECT_TAG" == "" ]
  then
    if [ -z "$TAG" ]
    then
      CP_CONNECT_TAG=$(grep "export TAG" $root_folder/scripts/utils.sh | head -1 | cut -d "=" -f 2 | cut -d " " -f 1)
    else
      CP_CONNECT_TAG=$TAG
    fi

    if [ "$CP_CONNECT_TAG" == "" ]
    then
      logerror "Error while getting default TAG in get_connect_image()"
      exit 1
    fi
  fi

  if [ -z "$CP_CONNECT_IMAGE" ]
  then
    if version_gt $CP_CONNECT_TAG 5.2.99
    then
      CP_CONNECT_IMAGE=confluentinc/cp-server-connect
    else
      CP_CONNECT_IMAGE=confluentinc/cp-kafka-connect
    fi
  fi
}

function az() {
  docker run --quiet --rm -v ${PLAYGROUND_HOST_TMP_DIR}:/tmp -v $HOME/.azure:/home/az/.azure -e HOME=/home/az --rm -i mcr.microsoft.com/azure-cli:azurelinux3.0 az "$@"
}

function retry() {
  local n=1
  local max_retriable=3
  local max_default_retry=1
  while true; do
    "$@"
    ret=$?
    if [ $ret -eq 0 ]
    then
      return 0
    elif [ $ret -eq 111 ] # skipped
    then
      return 111
    elif [ $ret -eq 107 ] # known issue https://github.com/vdesabou/kafka-docker-playground/issues/907
    then
      return 107
    elif [ $ret -eq 124 ] || [ $ret -eq 137 ] # killed by the timeout of run-tests.sh: a hung example would hang again
    then
      return $ret
    else
      test_file=$(echo "$@" | awk '{ print $4}')
      script=$(basename $test_file)
      # check for retriable scripts in scripts/tests-retriable.txt
      grep "$script" ${DIR}/tests-retriable.txt > /dev/null
      if [ $? = 0 ]
      then
        if [[ $n -lt $max_retriable ]]; then
          ((n++))
          logwarn "####################################################"
          logwarn "🧟‍♂️ The test $script (retriable) has failed. Retrying (attempt $n/$max_retriable)"
          logwarn "####################################################"
          playground container display-error-all
        else
          logerror "💀 The test $script (retriable) has failed after $n attempts."
          playground container display-error-all
          return 1
        fi
      else
        if [[ $n -lt $max_default_retry ]]; then
          ((n++))
          logwarn "####################################################"
          logwarn "🎰 The test $script (default_retry) has failed. Retrying (attempt $n/$max_default_retry)"
          logwarn "####################################################"
          playground container display-error-all
        else
          logerror "💀 The test $script (default_retry) has failed after $n attempts."
          playground container display-error-all
          return 1
        fi
      fi
    fi
  done
}

retrycmd() {
    local -r -i max_attempts="$1"; shift
    local -r -i sleep_interval="$1"; shift
    local -r cmd="$@"
    local -i attempt_num=1

    until $cmd
    do
        if (( attempt_num == max_attempts ))
        then
            playground container display-error-all
            logerror "Failed after $attempt_num attempts. Please troubleshoot and run again."
            return 1
        else
            printf "."
            ((attempt_num++))
            sleep $sleep_interval
        fi
    done
    printf "\n"
}

# Build a java component, e.g. build_java_component_with_retry "${component}" docker run ... mvn ... package
# Maven Central occasionally rate-limits (HTTP 429) dependency resolution,
# so retry with backoff before treating it as a real failure.
# replication factor and min ISR of the internal topics (offsets, transactions, connect, license, cluster link metadata...),
# used by the docker compose files of the environments: 3 and 2 with the 3 brokers of --enable-multiple-brokers
# (ENABLE_KAFKA_NODES, or $1 set), so that a broker can stop without making them unavailable, 1 and 1 otherwise
# An example that needs other values exports PLAYGROUND_INTERNAL_TOPICS_REPLICATION_FACTOR_OVERRIDE and
# PLAYGROUND_INTERNAL_TOPICS_MIN_ISR_OVERRIDE before start-environment (other/self-balancing-clusters: 2 and 1, so that
# a broker of 3 can be removed: a topic with 3 replicas can't fit on 2 brokers)
function set_internal_topics_replication() {
  if [ -n "$PLAYGROUND_INTERNAL_TOPICS_REPLICATION_FACTOR_OVERRIDE" ]
  then
    export PLAYGROUND_INTERNAL_TOPICS_REPLICATION_FACTOR=$PLAYGROUND_INTERNAL_TOPICS_REPLICATION_FACTOR_OVERRIDE
    export PLAYGROUND_INTERNAL_TOPICS_MIN_ISR=${PLAYGROUND_INTERNAL_TOPICS_MIN_ISR_OVERRIDE:-1}
    return
  fi
  if [ -n "$ENABLE_KAFKA_NODES" ] || [ -n "$1" ]
  then
    export PLAYGROUND_INTERNAL_TOPICS_REPLICATION_FACTOR=3
    export PLAYGROUND_INTERNAL_TOPICS_MIN_ISR=2
  else
    export PLAYGROUND_INTERNAL_TOPICS_REPLICATION_FACTOR=1
    export PLAYGROUND_INTERNAL_TOPICS_MIN_ISR=1
  fi
}

# ZooKeeper connect strings, ZooKeeper ensemble and KRaft quorum voters, used by the docker compose files of the
# environments: 3 nodes with --enable-multiple-controllers (ENABLE_CONTROLLER_NODES, or $1 set), 1 otherwise.
# Exported in both modes: each docker compose file only reads the ones of its mode
function set_controller_nodes_settings() {
  if [ -n "$ENABLE_CONTROLLER_NODES" ] || [ -n "$1" ]
  then
    export PLAYGROUND_ZOOKEEPER_CONNECT="zookeeper:2181,zookeeper2:2181,zookeeper3:2181"
    # kerberos environments: the client builds the ZooKeeper principal from the host of the connect string
    export PLAYGROUND_ZOOKEEPER_CONNECT_KERBEROS="zookeeper.kerberos-demo.local:2181,zookeeper2.kerberos-demo.local:2181,zookeeper3.kerberos-demo.local:2181"
    export PLAYGROUND_ZOOKEEPER_SERVERS="zookeeper:2888:3888;zookeeper2:2888:3888;zookeeper3:2888:3888"
    export PLAYGROUND_CONTROLLER_QUORUM_VOTERS="4@controller:9093,5@controller2:9093,6@controller3:9093"
  else
    export PLAYGROUND_ZOOKEEPER_CONNECT="zookeeper:2181"
    export PLAYGROUND_ZOOKEEPER_CONNECT_KERBEROS="zookeeper.kerberos-demo.local:2181"
    # empty: standalone ZooKeeper (the cp-zookeeper image only writes server.N lines when it is set)
    export PLAYGROUND_ZOOKEEPER_SERVERS=""
    export PLAYGROUND_CONTROLLER_QUORUM_VOTERS="4@controller:9093"
  fi
}

MAVEN_CENTRAL_URL="https://repo1.maven.org/maven2"
# Google's mirror of Maven Central: Maven Central answers 429 Too Many Requests to busy CI runners (shared IP ranges)
MAVEN_CENTRAL_MIRROR_URL="https://maven-central.storage-download.googleapis.com/maven2"

# download a file of Maven Central, from Google's mirror when Maven Central fails:
#   maven_central_download <path under maven2/> [<output file, default: its name in the current folder>]
function maven_central_download () {
  local path="$1" output="${2:-$(basename "$1")}" base
  for base in "$MAVEN_CENTRAL_URL" "$MAVEN_CENTRAL_MIRROR_URL"
  do
    if curl -fsSL --retry 3 -o "$output" "$base/$path"
    then
      return 0
    fi
    logwarn "⚠️ could not download $(basename "$path") from $base"
  done
  rm -f "$output"
  logerror "❌ could not download $path from Maven Central nor from its mirror $MAVEN_CENTRAL_MIRROR_URL"
  return 1
}

# build_java_component_with_retry <component> <docker run ... mvn -s /tmp/settings.xml ...>
# the retries mount scripts/settings-maven-central-mirror.xml instead of scripts/settings.xml: they resolve from
# Google's mirror of Maven Central, in case the failure is Maven Central rate-limiting (HTTP 429)
function build_java_component_with_retry() {
  local component="$1"
  shift
  local max_attempts=3
  local attempt
  local -a cmd=("$@")

  for attempt in $(seq 1 $max_attempts)
  do
    if "${cmd[@]}" > /tmp/result.log 2>&1
    then
      return 0
    fi
    if [ $attempt == $max_attempts ]
    then
      logerror "❌ failed to build java component $component after $max_attempts attempts"
      tail -100 /tmp/result.log
      exit 1
    fi
    logwarn "⚠️ failed to build java component $component (attempt $attempt/$max_attempts), retrying with the mirror of Maven Central in case it's transient (e.g. Maven Central rate-limiting)"
    cmd=("${@//scripts\/settings.xml:/scripts/settings-maven-central-mirror.xml:}")
    sleep $((attempt * 15))
  done
}

# for RBAC, taken from cp-demo
function host_check_kafka_cluster_registered() {
  KAFKA_CLUSTER_ID=$(docker container exec zookeeper zookeeper-shell zookeeper:2181 get /cluster/id 2> /dev/null | grep \"version\" | jq -r .id)
  if [ -z "$KAFKA_CLUSTER_ID" ]; then
    return 1
  fi
  echo $KAFKA_CLUSTER_ID
  return 0
}

# for RBAC, taken from cp-demo
function host_check_mds_up() {
  # MDS is ready to create role bindings once superUser (an LDAP user) is authenticated. Don't grep the broker
  # logs for "Started NetworkTrafficServerConnector": podman sometimes drops that line, and start.sh then waits forever
  local http_code=$(curl -s -o /dev/null -m 5 -w "%{http_code}" -u superUser:superUser http://localhost:8091/security/1.0/metadataClusterId)
  if [ "$http_code" != "200" ]; then
    return 1
  fi
  return 0
}

# OAuth access token of a Keycloak client of the rbac-oauth environment (client_credentials grant), fetched from the
# host on the published port of keycloak (8180). The secret of client <id> is <id>-secret (keycloak/kafka-realm.json).
# Its issuer is http://keycloak:8080/realms/kafka whatever the URL used (KC_HOSTNAME), as the components expect.
# usage: get_rbac_oauth_token [client id, default superuser] [client secret]
function get_rbac_oauth_token() {
  local client_id="${1:-superuser}"
  local client_secret="${2:-${client_id}-secret}"
  curl -s -m 10 -d grant_type=client_credentials -d "client_id=$client_id" -d "client_secret=$client_secret" \
    http://localhost:8180/realms/kafka/protocol/openid-connect/token | jq -r '.access_token // empty' 2> /dev/null
}

function host_check_mds_up_oauth() {
  # MDS is ready to create role bindings once it accepts a bearer token of the Keycloak client superuser
  local token
  token=$(get_rbac_oauth_token superuser)
  if [ -z "$token" ]; then
    return 1
  fi
  local http_code=$(curl -s -o /dev/null -m 5 -w "%{http_code}" --oauth2-bearer "$token" http://localhost:8091/security/1.0/metadataClusterId)
  if [ "$http_code" != "200" ]; then
    return 1
  fi
  return 0
}

function host_check_openldap_ready() {
  # osixia/openldap loads the users with a temporary slapd, then restarts it with TLS: wait for the
  # final one, on the LDAPS port used by the brokers, with the users loaded
  docker exec openldap bash -c "LDAPTLS_REQCERT=never ldapsearch -x -H ldaps://localhost:636 -b ou=users,dc=confluentdemo,dc=io -D cn=admin,dc=confluentdemo,dc=io -w admin uid=admin uid" 2> /dev/null | grep -q "^uid: admin"
}

# for RBAC, taken from cp-demo
function mds_login() {
  MDS_URL=$1
  SUPER_USER=$2
  SUPER_USER_PASSWORD=$3

  # Log into MDS
  if [[ $(type expect 2>&1) =~ "not found" ]]; then
    echo "'expect' is not found. Install 'expect' and try again"
    exit 1
  fi
  echo -e "\n# Login"
  OUTPUT=$(
  expect <<END
    log_user 1
    spawn confluent login --url $MDS_URL
    expect "Username: "
    send "${SUPER_USER}\r";
    expect "Password: "
    send "${SUPER_USER_PASSWORD}\r";
    expect "Logged in as "
    set result $expect_out(buffer)
END
  )
  echo "$OUTPUT"
  if [[ ! "$OUTPUT" =~ "Logged in as" ]]; then
    echo "Failed to log into MDS.  Please check all parameters and run again"
    exit 1
  fi
}

# https://raw.githubusercontent.com/zlabjp/kubernetes-scripts/master/wait-until-pods-ready

function __is_pod_ready() {
  [[ "$(kubectl get po "$1" -n $namespace -o 'jsonpath={.status.conditions[?(@.type=="Ready")].status}')" == 'True' ]]
}

function __pods_ready() {
  local pod

  [[ "$#" == 0 ]] && return 0

  for pod in $pods; do
    __is_pod_ready "$pod" || return 1
  done

  return 0
}

function wait-until-pods-ready() {
  local period interval i pods

  if [[ $# != 3 ]]; then
    echo "Usage: wait-until-pods-ready PERIOD INTERVAL NAMESPACE" >&2
    echo "" >&2
    echo "This script waits for all pods to be ready in the current namespace." >&2

    return 1
  fi

  period="$1"
  interval="$2"
  namespace="$3"

  sleep 10

  for ((i=0; i<$period; i+=$interval)); do
    pods="$(kubectl get po -n $namespace -o 'jsonpath={.items[*].metadata.name}')"
    if __pods_ready $pods; then
      return 0
    fi

    echo "Waiting for pods to be ready..."
    sleep "$interval"
  done

  echo "Waited for $period seconds, but all pods are not ready yet."
  return 1
}

function wait_for_datagen_connector_to_inject_data () {
  sleep 3
  connector_name="$1"
  datagen_tasks="$2"
  # wait for all tasks to be FAILED with org.apache.kafka.connect.errors.ConnectException: Stopping connector: generated the configured xxx number of messages
  # 'playground connector status --json' reaches the Connect REST API of every environment (https and client certificates
  # on 2way-ssl, credentials on the RBAC ones, port-forward on CFK): a curl on http://localhost:8083 never saw the tasks
  # finish there and gave up after the whole wait
  set +e
  MAX_WAIT=1800
  CUR_WAIT=0
  log "⌛ Waiting up to $MAX_WAIT seconds for connector $connector_name to finish injecting requested load"
  done_tasks=$(playground connector status --connector "datagen-${connector_name}" --json 2> /dev/null | jq '[.[0].tasks[]?.trace // empty | select(contains("generated the configured"))] | length' 2> /dev/null)
  while [[ "${done_tasks:-0}" -lt "$datagen_tasks" ]]; do
    sleep 5
    done_tasks=$(playground connector status --connector "datagen-${connector_name}" --json 2> /dev/null | jq '[.[0].tasks[]?.trace // empty | select(contains("generated the configured"))] | length' 2> /dev/null)
    CUR_WAIT=$(( CUR_WAIT+5 ))
    if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]; then
      logerror "❌ connector datagen-${connector_name}: ${done_tasks:-0} of $datagen_tasks task(s) generated their messages after $MAX_WAIT seconds"
      playground connector status --connector "datagen-${connector_name}"
      exit 1
    fi
  done
  log "Connector $connector_name has finish injecting requested load"
  set -e
}

# https://gist.github.com/Fuxy22/da4b7ca3bcb0bfea2c582964eafeb4ed
# remove specified host from /etc/hosts
function removehost() {
    if [ ! -z "$1" ]
    then
        HOSTNAME=$1

        if [ -n "$(grep $HOSTNAME /etc/hosts)" ]
        then
            echo "$HOSTNAME Found in your /etc/hosts, Removing now...";
            sudo sed -i".bak" "/$HOSTNAME/d" /etc/hosts
        else
            echo "$HOSTNAME was not found in your /etc/hosts";
        fi
    else
        echo "Error: missing required parameters."
        echo "Usage: "
        echo "  removehost domain"
    fi
}

# https://gist.github.com/Fuxy22/da4b7ca3bcb0bfea2c582964eafeb4ed
#add new ip host pair to /etc/hosts
function addhost() {
    if [ $# -eq 2 ]
    then
        IP=$1
        HOSTNAME=$2

        if [ -n "$(grep $HOSTNAME /etc/hosts)" ]
            then
                echo "$HOSTNAME already exists:";
                echo $(grep $HOSTNAME /etc/hosts);
            else
                echo "Adding $HOSTNAME to your /etc/hosts";
                printf "%s\t%s\n" "$IP" "$HOSTNAME" | sudo tee -a /etc/hosts > /dev/null;

                if [ -n "$(grep $HOSTNAME /etc/hosts)" ]
                    then
                        echo "$HOSTNAME was added succesfully:";
                        echo $(grep $HOSTNAME /etc/hosts);
                    else
                        echo "Failed to Add $HOSTNAME, Try again!";
                fi
        fi
    else
        echo "Error: missing required parameters."
        echo "Usage: "
        echo "  addhost ip domain"
    fi
}

function stop_all() {
  playground stop
}

# Install the Replicator plugin in confluent-hub/ for the mdc-* environments (Replicator Monitoring, plugin.path of
# connect-us and connect-europe). Skipped when that version is already installed; falls back to the default tag
# when $TAG is not on Confluent Hub.
function mdc_install_replicator() {
  local hub_dir="${DIR_UTILS}/../confluent-hub"
  local manifest="${hub_dir}/confluentinc-kafka-connect-replicator/manifest.json"
  local default_tag
  local version

  default_tag=$(grep "export TAG" ${DIR_UTILS}/../scripts/utils.sh | head -1 | cut -d "=" -f 2 | cut -d " " -f 1)
  for version in $(echo "$TAG $default_tag" | tr ' ' '\n' | awk 'NF && !seen[$0]++')
  do
    if [ -f "$manifest" ] && grep -Eq "\"version\"[[:space:]]*:[[:space:]]*\"${version}\"" "$manifest"
    then
      log "🎱 Replicator confluentinc/kafka-connect-replicator:$version is already installed for Replicator Monitoring"
      return 0
    fi
    log "🎱 Installing replicator confluentinc/kafka-connect-replicator:$version for Replicator Monitoring"
    if docker run -u0 -i --rm -v ${hub_dir}:/usr/share/confluent-hub-components ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG} bash -c "confluent-hub install --no-prompt confluentinc/kafka-connect-replicator:$version && chown -R $(id -u $USER):$(id -g $USER) /usr/share/confluent-hub-components"
    then
      return 0
    fi
    logwarn "Installing replicator confluentinc/kafka-connect-replicator:$version failed"
  done
  logwarn "⚠️ Replicator could not be installed: the Replicator examples and Replicator Monitoring will not work"
}

function wait_container_ready() {
  # Record the start time
  start_time=$SECONDS
  
  CONNECT_CONTAINER=${1:-"connect"}
  CONTROL_CENTER_CONTAINER=${2:-"control-center"}
  MAX_WAIT=300

  if [[ -n "$START_SERVICES" ]] \
     && [[ ! " $START_SERVICES " == *" ${CONNECT_CONTAINER}"* ]] \
     && [[ ! " $START_SERVICES " == *" ${CONTROL_CENTER_CONTAINER}"* ]]
  then
    log "🔍 Skipping readiness wait: START_SERVICES='${START_SERVICES}' does not include ${CONNECT_CONTAINER} or ${CONTROL_CENTER_CONTAINER}"
    return
  fi

  if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
  then
    if [ ! -z $WAIT_FOR_CONTROL_CENTER ]
    then
      CFK_POD_NAME="controlcenter-0"
    elif [[ $CONNECT_CONTAINER == connect* ]]
    then
      CFK_POD_NAME="connect-0"
    else
      CFK_POD_NAME="$CONNECT_CONTAINER"
    fi

    log "⌛ Waiting up to $MAX_WAIT seconds for CFK pod ${CFK_POD_NAME} to start"
    set +e
    CFK_WAIT_INTERVAL=5
    CFK_CUR_WAIT=0
    while true
    do
      if kubectl -n confluent get pod "${CFK_POD_NAME}" > /dev/null 2>&1
      then
        kubectl -n confluent wait --for=condition=Ready "pod/${CFK_POD_NAME}" --timeout="${CFK_WAIT_INTERVAL}s" > /dev/null 2>&1
        if [[ $? -eq 0 ]]
        then
          break
        fi
      fi

      CFK_CUR_WAIT=$(( CFK_CUR_WAIT + CFK_WAIT_INTERVAL ))
      if [[ "$CFK_CUR_WAIT" -ge "$MAX_WAIT" ]]
      then
        logwarn "Could not confirm readiness for pod ${CFK_POD_NAME}, listing current pods in namespace confluent"
        kubectl -n confluent get pods || true
        logerror "CFK pod ${CFK_POD_NAME} did not become ready in ${MAX_WAIT} seconds"
        exit 1
      fi
      sleep "$CFK_WAIT_INTERVAL"
    done
    set -e

    # Calculate elapsed time
    elapsed_time=$(( SECONDS - start_time ))
    log "🚦 CFK pod ${CFK_POD_NAME} is ready! (took $elapsed_time seconds)"
    return
  fi

  if [ ! -z $WAIT_FOR_CONTROL_CENTER ]
  then
    log "⌛ Waiting up to $MAX_WAIT seconds for ${CONTROL_CENTER_CONTAINER} to start"
    playground --output-level WARN container logs --container $CONTROL_CENTER_CONTAINER --wait-for-log "Started NetworkTrafficServerConnector" --max-wait $MAX_WAIT
  elif [[ $CONNECT_CONTAINER == connect-us ]] || [[ $CONNECT_CONTAINER == connect-europe ]]
  then
    # mdc-* environments: the REST API of the worker of that cluster
    log "⌛ Waiting up to $MAX_WAIT seconds for ${CONNECT_CONTAINER} to start"
    PLAYGROUND_CLUSTER="${CONNECT_CONTAINER#connect-}" playground container wait-for-connect-rest-api-ready --max-wait $MAX_WAIT
  elif [[ $CONNECT_CONTAINER == connect* ]]
  then
    log "⌛ Waiting up to $MAX_WAIT seconds for ${CONNECT_CONTAINER} to start"
    playground container wait-for-connect-rest-api-ready --max-wait $MAX_WAIT
  else
    log "⌛ Waiting up to $MAX_WAIT seconds for ${CONNECT_CONTAINER} to start"
    playground container logs --container $CONNECT_CONTAINER --wait-for-log "Finished starting connectors and tasks" --max-wait $MAX_WAIT
  fi

  # Verify Docker containers started
  if [[ $(docker container ps) =~ "Exit 137" ]]
  then
    logerror "at least one Docker container did not start properly, see <docker container ps>"
    exit 1
  fi

  # Calculate elapsed time
  elapsed_time=$(( SECONDS - start_time ))

  log "🚦 containers have started! (took $elapsed_time seconds)"
}

function display_jmx_info() {
  if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
  then
    log "📊 CFK JMX metrics endpoints are available inside each pod:"
    log "    - JMX      : 7203"
    log "    - Jolokia  : 7777"
    log "    - Prometheus exporter : 7778"
    return
  fi

  if [ -z "$ENABLE_JMX_GRAFANA" ]
  then
    log "📊 JMX metrics are available locally on those ports:"
  else
    log "🛡️ Prometheus is reachable at http://127.0.0.1:9090"
    log "📛 Pyroscope is reachable at http://127.0.0.1:4040"
    log "📊 Grafana is reachable at http://127.0.0.1:3000 (login/password is admin/password) or JMX metrics are available locally on those ports:"
  fi
  if [ ! -z $ENABLE_KRAFT ]
  then
    log "    - kraft-controller : 10005"
    if [ -n "$ENABLE_CONTROLLER_NODES" ]
    then
      log "    - kraft-controller2: 12005"
      log "    - kraft-controller3: 13005"
    fi
  else
    log "    - zookeeper       : 9999"
    if [ -n "$ENABLE_CONTROLLER_NODES" ]
    then
      log "    - zookeeper2      : 12999"
      log "    - zookeeper3      : 13999"
    fi
  fi
  log "    - broker          : 10000"
  log "    - schema-registry : 10001"
  log "    - connect         : 10002"

  if [ ! -z "$ENABLE_KSQLDB" ]
  then
    log "    - ksqldb-server   : 10003"
  fi
}
# downloads jmxterm once (cached in /tmp) and prints the path of the jar; returns 1 when the download fails
function get_jmxterm_jar() {
  local JMXTERM_VERSION="1.0.2"
  local JMXTERM_UBER_JAR="/tmp/jmxterm-$JMXTERM_VERSION-uber.jar"
  if [ ! -s "$JMXTERM_UBER_JAR" ]
  then
    # downloaded to a temporary file first: a failed download must not be cached as the jar
    if ! curl -fsSL "https://github.com/jiaqi/jmxterm/releases/download/v$JMXTERM_VERSION/jmxterm-$JMXTERM_VERSION-uber.jar" -o "$JMXTERM_UBER_JAR.tmp"
    then
      rm -f "$JMXTERM_UBER_JAR.tmp"
      logerror "❌ could not download jmxterm $JMXTERM_VERSION from github.com"
      return 1
    fi
    mv "$JMXTERM_UBER_JAR.tmp" "$JMXTERM_UBER_JAR"
  fi
  echo "$JMXTERM_UBER_JAR"
}

# prints the JMX metrics of container $1 (docker container, or cfk pod or docker-style name), with jmxterm run inside
# the container: the MBeans of the domains $2 (space separated), or the ones matching the patterns $4 (space separated,
# * allowed in a value: "kafka.server:type=ReplicaManager,*"), or every MBean when $5 is set; with none of them, the list
# of domains and the digest commands to try. Saved to a file and opened when $3 is set.
# returns 1 when the container or its JMX port can't be found
function get_jmx_metrics() {
  local container="$1" domains="$2" open="$3" mbeans="$4" all="$5"
  local JMXTERM_UBER_JAR
  local jmx_disabled_hint="See https://docs.confluent.io/operator/current/co-monitor-cp.html#jmx-metrics"
  local target_container="$container" port="" work_dir output_file domain

  JMXTERM_UBER_JAR=$(get_jmxterm_jar) || return 1

  get_environment_used

  if [[ "$environment" == cfk* ]]
  then
    case "$container" in
      connect2) target_container="connect-1" ;;
      connect3) target_container="connect-2" ;;
      broker2) target_container="kafka-1" ;;
      broker3) target_container="kafka-2" ;;
      *) target_container=$(resolve_container_name_for_environment "$container") ;;
    esac
    if ! kubectl -n confluent get pod "$target_container" > /dev/null 2>&1
    then
      logerror "❌ pod $target_container does not exist, pods are: $(kubectl -n confluent get pods -o name 2>/dev/null | sed 's#pod/##' | paste -sd, - | sed 's/,/, /g')"
      return 1
    fi
    # CFK JMX defaults to 7203 on each component pod.
    port=7203
  else
    if ! is_container_running "$container"
    then
      logerror "❌ container $container is not running, containers are: $(docker ps --format '{{.Names}}' | sort | paste -sd, - | sed 's/,/, /g')"
      return 1
    fi
    # KAFKA_JMX_PORT, SCHEMA_REGISTRY_JMX_PORT, KSQL_JMX_PORT... set in the docker compose files of the environments
    port=$(container_env_dump "$container" | grep -E "^[A-Z_]*JMX_PORT=" | head -1 | cut -d= -f2)
    if [[ -z "$port" ]]
    then
      logerror "❌ JMX is not enabled on container $container (no *_JMX_PORT environment variable)"
      return 1
    fi
  fi

  work_dir=$(mktemp -d -t playground-jmx.XXXXXX)
  output_file="/tmp/jmx_metrics-$container.log"
  rm -f "$output_file"

  jmx_exec() {
    if [[ "$environment" == cfk* ]]
    then
      kubectl -n confluent exec -i "$target_container" -- java -jar "$JMXTERM_UBER_JAR" -l "localhost:$port" -n $1
    else
      docker exec -i "$container" java -jar "$JMXTERM_UBER_JAR" -l "localhost:$port" -n $1
    fi
  }

  playground container cp --source "$JMXTERM_UBER_JAR" --destination "$target_container:$JMXTERM_UBER_JAR"

  if [ "$domains" = "" ] && [ "$mbeans" = "" ]
  then
    log "📚 JMX domains of container $container"
    if ! printf 'domains\nexit\n' | jmx_exec "-v silent"
    then
      logwarn "JMX endpoint is unavailable for $container. JMX may be disabled. $jmx_disabled_hint"
      rm -rf "$work_dir"
      return 0
    fi
    if [ "$all" = "" ]
    then
      log "🎓 dump one domain with --domain <domain>, some MBeans with --mbean \"<domain>:type=<type>,*\", everything with --all"
      log "   a digest instead of raw MBeans: playground broker metrics (brokers and controllers), playground connector metrics"
      log "   (--worker for the workers), playground schema metrics, playground ksqldb metrics"
      rm -rf "$work_dir"
      return 0
    fi
    logwarn "--all: every MBean of every domain is exported"
    # one pass on the beans of every domain
    domains="ALL"
  fi
  if [ "$mbeans" != "" ]
  then
    # one pass on the beans of every domain, filtered below
    domains="ALL"
  fi

  for domain in $domains
  do
    if [ "$domain" = "ALL" ]
    then
      printf 'beans\nexit\n'
    else
      printf 'domain %s\nbeans\nexit\n' "$domain"
    fi | jmx_exec "-v silent" > "$work_dir/beans.log"
    if [ ${PIPESTATUS[1]} -ne 0 ]
    then
      logwarn "JMX endpoint is unavailable for $container (domain: $domain). JMX may be disabled. $jmx_disabled_hint"
      rm -rf "$work_dir"
      return 0
    fi
    if [ "$mbeans" != "" ]
    then
      # the MBeans matching one of the patterns (keys compared in any order, * in a value)
      tr ' ' '\n' <<< "$mbeans" > "$work_dir/patterns"
      awk "$JMX_DIGEST_AWK_FUNCTIONS"'
        NR == FNR { if ($0 != "") patterns[++np] = jmx_glob_re(jmx_norm($0)); next }
        $0 != "" { for (i = 1; i <= np; i++) if (jmx_norm($0) ~ patterns[i]) { print; break } }' "$work_dir/patterns" "$work_dir/beans.log" > "$work_dir/beans.filtered"
      if [ ! -s "$work_dir/beans.filtered" ]
      then
        logwarn "no MBean of container $container matches $mbeans (list the domains: playground get-jmx-metrics -c $container)"
        rm -rf "$work_dir"
        return 0
      fi
      mv "$work_dir/beans.filtered" "$work_dir/beans.log"
      domain="$mbeans"
    fi
    while read -r line
    do
      [[ -n "$line" ]] && echo "get * -b $line"
    done < "$work_dir/beans.log" > "$work_dir/commands"

    if [[ -n "$open" ]]
    then
      echo "####### domain $domain ########" >> "$output_file"
      jmx_exec "" < "$work_dir/commands" >> "$output_file" 2>&1
    else
      echo "####### domain $domain ########"
      jmx_exec "" < "$work_dir/commands" 2>&1
    fi || {
      logwarn "JMX endpoint is unavailable for $container (domain: $domain). JMX may be disabled. $jmx_disabled_hint"
      rm -rf "$work_dir"
      return 0
    }
  done
  rm -rf "$work_dir"

  if [[ -n "$open" ]]
  then
    playground open --file "$output_file"
  fi
}

# https://www.linuxjournal.com/content/validating-ip-address-bash-script
function valid_ip()
{
    local  ip=$1
    local  stat=1

    if [[ $ip =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
        OIFS=$IFS
        IFS='.'
        ip=($ip)
        IFS=$OIFS
        [[ ${ip[0]} -le 255 && ${ip[1]} -le 255 \
            && ${ip[2]} -le 255 && ${ip[3]} -le 255 ]]
        stat=$?
    fi
    return $stat
}

function container_to_name() {
    container=$1
    echo "${PWD##*/}_${container}_1"
}

function container_to_ip() {
    if [ $# -lt 1 ]; then
        echo "Usage: container_to_ip container"
    fi
    echo $(docker inspect $1 -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}')
}

# Traffic degradation, see 'playground debug degrade-traffic': tc runs from the netshoot image in the
# network namespace of the container, so these work whatever the image of the container is.
# Each add_* replaces what was applied before on the source container.

function clear_traffic_control() {
    if [ $# -lt 1 ]
    then
        logerror "Usage: clear_traffic_control src_container"
        return 1
    fi
    playground debug degrade-traffic --container "$1" --action stop
}

# average ping time in ms from src_container to dst_container
function get_latency() {
    if [ $# -lt 2 ]
    then
        logerror "Usage: get_latency src_container dst_container"
        return 1
    fi
    docker run --rm --network "container:$1" --cap-add NET_RAW nicolaka/netshoot ping -c 4 -W 2 "$2" | tail -1 | awk -F '/' '{print $5}'
}

function add_latency() {
    if [ $# -lt 3 ]
    then
        logerror "Usage: add_latency src_container dst_container (or ip address) latency, e.g. add_latency connect broker 100ms"
        return 1
    fi
    playground debug degrade-traffic --container "$1" --destination "$2" --latency "$3" --action start
}

function add_packet_corruption() {
    if [ $# -lt 3 ]
    then
        logerror "Usage: add_packet_corruption src_container dst_container (or ip address) corruption, e.g. add_packet_corruption connect broker 1%"
        return 1
    fi
    playground debug degrade-traffic --container "$1" --destination "$2" --corruption "$3" --action start
}

function add_packet_loss() {
    if [ $# -lt 3 ]
    then
        logerror "Usage: add_packet_loss src_container dst_container (or ip address) loss, e.g. add_packet_loss connect broker 1%"
        return 1
    fi
    playground debug degrade-traffic --container "$1" --destination "$2" --loss "$3" --action start
}

# public vendor download of a 3rd-party file, when there is one (same content as the copy in the S3 bucket)
function get_3rdparty_file_public_url () {
  case "$1" in
    # IBM MQ classes for JMS and the JMS 2.0 api: the two jars the examples took from IBM-MQ-Install-Java-All.jar (9.3.4.0)
    com.ibm.mq.allclient.jar) echo "https://repo1.maven.org/maven2/com/ibm/mq/com.ibm.mq.allclient/9.3.4.0/com.ibm.mq.allclient-9.3.4.0.jar" ;;
    jms.jar) echo "https://repo1.maven.org/maven2/javax/jms/javax.jms-api/2.0.1/javax.jms-api-2.0.1.jar" ;;
    ojdbc8.jar) echo "https://repo1.maven.org/maven2/com/oracle/database/jdbc/ojdbc8/12.2.0.1/ojdbc8-12.2.0.1.jar" ;;
    # Oracle Instant Client Basic 19.25 (no login needed)
    instantclient_19_25_x86.zip) echo "https://download.oracle.com/otn_software/linux/instantclient/1925000/instantclient-basic-linux.x64-19.25.0.0.0dbru.zip" ;;
    instantclient_19_25_arm64.zip) echo "https://download.oracle.com/otn_software/linux/instantclient/1925000/instantclient-basic-linux.arm64-19.25.0.0.0dbru.zip" ;;
  esac
}

# vendor-licensed 3rd-party files (no public download, no Confluent IP) are assets of the release "3rdparty" of this
# private repository. CI reads it with KDP_3RDPARTY_TOKEN (a fine-grained token: this repository only, contents
# read-only), the maintainer with their gh login. Anybody else has no access: the caller falls back to the S3 bucket
KDP_3RDPARTY_REPO="vdesabou/kafka-docker-playground-3rdparty"
KDP_3RDPARTY_RELEASE="3rdparty"

# get_3rdparty_file_from_private_release <file>: downloads <file> in the current folder, returns 1 (silently) when
# there is no access or no such asset
function get_3rdparty_file_from_private_release () {
  local file="$1" token="${KDP_3RDPARTY_TOKEN:-}"
  if ! command -v gh > /dev/null 2>&1
  then
    return 1
  fi
  if [ -z "$token" ]
  then
    token=$(gh auth token 2> /dev/null) || return 1
  fi
  # never GH_TOKEN for the whole job: CI's other gh calls must keep GITHUB_TOKEN
  if ! GH_TOKEN="$token" gh release view "$KDP_3RDPARTY_RELEASE" -R "$KDP_3RDPARTY_REPO" --json assets -q '.assets[].name' 2> /dev/null | grep -qxF "$file"
  then
    return 1
  fi
  log "📥 downloading $file from the private release of $KDP_3RDPARTY_REPO"
  rm -f "$file.tmp"
  if ! GH_TOKEN="$token" gh release download "$KDP_3RDPARTY_RELEASE" -R "$KDP_3RDPARTY_REPO" -p "$file" -O "$file.tmp" > /dev/null 2>&1
  then
    rm -f "$file.tmp"
    logwarn "could not download $file from the private release of $KDP_3RDPARTY_REPO"
    return 1
  fi
  mv "$file.tmp" "$file"
  chmod a+rw "$file"
}

# Oracle prebuilt images (docker save, compressed with zstd, split in parts under the 2 GiB limit of release assets):
# assets <image name with ':' replaced by '_'>.tar.zst.part-aa, -ab... of this release of KDP_3RDPARTY_REPO
KDP_3RDPARTY_ORACLE_RELEASE="oracle-images"

# get_oracle_image_from_private_release <image>: streams the parts into docker load (the tar never lands on disk),
# returns 1 when there is no access, no such image or no zstd
function get_oracle_image_from_private_release () {
  local image="$1" token="${KDP_3RDPARTY_TOKEN:-}" prefix parts p
  if ! command -v gh > /dev/null 2>&1 || ! command -v zstd > /dev/null 2>&1
  then
    return 1
  fi
  if [ -z "$token" ]
  then
    token=$(gh auth token 2> /dev/null) || return 1
  fi
  prefix="${image/:/_}.tar.zst.part-"
  parts=$(GH_TOKEN="$token" gh release view "$KDP_3RDPARTY_ORACLE_RELEASE" -R "$KDP_3RDPARTY_REPO" --json assets -q '.assets[].name' 2> /dev/null | grep -F "$prefix" | sort)
  if [ -z "$parts" ]
  then
    return 1
  fi
  log "📥 loading the Oracle prebuilt image $image from the private release of $KDP_3RDPARTY_REPO ($(echo "$parts" | wc -l | tr -d ' ') parts)"
  if ! (
    set -o pipefail
    for p in $parts
    do
      GH_TOKEN="$token" gh release download "$KDP_3RDPARTY_ORACLE_RELEASE" -R "$KDP_3RDPARTY_REPO" -p "$p" -O - || exit 1
    done | zstd -dcq | docker load > /dev/null
  ) || test -z "$(docker images -q "$image")"
  then
    logwarn "could not load $image from the private release of $KDP_3RDPARTY_REPO"
    return 1
  fi
  log "📄 image $image has been installed locally"
}

function get_3rdparty_file () {
  file="$1"

  if [ -f $file ]
  then
    log "$file already present, skipping"
    return
  fi

  # a public vendor download needs neither the S3 bucket nor aws credentials
  local public_url
  public_url=$(get_3rdparty_file_public_url "$file")
  if [ -n "$public_url" ]
  then
    log "📥 downloading $file from $public_url"
    if [[ "$public_url" == "$MAVEN_CENTRAL_URL/"* ]]
    then
      # Maven Central answers 429 to busy CI runners: fall back on its Google mirror
      if ! maven_central_download "${public_url#$MAVEN_CENTRAL_URL/}" "$file.tmp"
      then
        rm -f "$file.tmp"
        return 1
      fi
    elif ! curl -fsSL --retry 3 -o "$file.tmp" "$public_url"
    then
      rm -f "$file.tmp"
      logerror "❌ could not download $file from $public_url"
      return 1
    fi
    mv "$file.tmp" "$file"
    chmod a+rw "$file"
    return
  fi

  # vendor-licensed files with no public download: release of a private repository, readable by CI and the maintainer
  if get_3rdparty_file_from_private_release "$file"
  then
    return
  fi

  folder="3rdparty"
  if [[ "$file" == *repro* ]]
  then
    folder="repro-files"
  fi

  # CI with no AWS credentials: the bucket can't be read. An example needing the file
  # is skipped; other callers (CLI commands) go on without it
  if [ -n "$GITHUB_RUN_NUMBER" ] && [ -z "$AWS_ACCESS_KEY_ID" ] && [ ! -s "$HOME/.aws/credentials" ]
  then
    if [ "${FUNCNAME[1]}" == "main" ]
    then
      logwarn "⏭️ CI has no AWS credentials: $file is not a public download nor in the private release, and can't be downloaded from the S3 bucket, skipping"
      exit 111
    fi
    logwarn "CI has no AWS credentials: $file is not a public download nor in the private release, and can't be downloaded from the S3 bucket"
    return
  fi

  set +e
  log "attempting to get the file $file from Confluent S3 bucket (only works for Confluent employees when aws creds are set)..."
  log "command is <aws s3 ls s3://kafka-docker-playground/$folder/$file"
  handle_aws_credentials
  aws s3 ls s3://kafka-docker-playground/$folder/$file > /dev/null 2>&1
  if [ $? -eq 0 ]
  then
      log "Downloading <s3://kafka-docker-playground/$folder/$file> from S3 bucket"
      if [ ! -z "$GITHUB_RUN_NUMBER" ]
      then
        aws s3 cp --only-show-errors "s3://kafka-docker-playground/$folder/$file" .
      else
        aws s3 cp "s3://kafka-docker-playground/$folder/$file" .
      fi
      if [ $? -eq 0 ]; then
        log "📄 <s3://kafka-docker-playground/$folder/$file> was downloaded from S3 bucket"
      fi
      if [[ "$OSTYPE" == "darwin"* ]]
      then
          # workaround for issue on linux, see https://github.com/vdesabou/kafka-docker-playground/issues/851#issuecomment-821151962
          chmod a+rw $file
      else
          # on CI, docker is run as runneradmin user, need to use sudo
          sudo chmod a+rw $file
      fi
  fi
  set -e
}

function remove_cdb_oracle_image() {
  ZIP_FILE="$1"
  SETUP_FOLDER="$2"

  if [ "$ZIP_FILE" == "linuxx64_12201_database.zip" ]
  then
      ORACLE_VERSION="12.2.0.1-ee"
  elif [ "$ZIP_FILE" == "LINUX.X64_180000_db_home.zip" ]
  then
      ORACLE_VERSION="18.3.0-ee"
  elif [ "$ZIP_FILE" == "LINUX.X64_213000_db_home.zip" ]
  then
      ORACLE_VERSION="21.3.0-ee"
  else
      ORACLE_VERSION="19.3.0-ee"
  fi

  SETUP_FILE=${SETUP_FOLDER}/01_user-setup.sh
  SETUP_FILE_CKSUM=$(cksum $SETUP_FILE | awk '{ print $1 }')
  if [ "$(uname -m)" = "arm64" ]
  then
      export ORACLE_IMAGE="db-prebuilt-arm64-$SETUP_FILE_CKSUM:$ORACLE_VERSION"
  else
      export ORACLE_IMAGE="db-prebuilt-$SETUP_FILE_CKSUM:$ORACLE_VERSION"
  fi

  # only remember it: create_or_get_oracle_image removes it if it is not the image it is about to use
  # (cdb and pdb setups can share the same image, removing it here would download it again)
  export ORACLE_IMAGE_TO_REMOVE="$ORACLE_IMAGE"
}

# Private ECR repository holding the Oracle prebuilt images (pull allowed to the Confluent AWS organization only).
# The tag is the local image name with ':' replaced by '-': db-prebuilt-2943665357:19.3.0-ee -> db-prebuilt-2943665357-19.3.0-ee
# It is in us-west-2 because the engineering Semaphore agents run there: same-region pulls are free and go through their VPC endpoints.
# The first images were pushed by hand (skopeo, gzip layers). Since then CI pushes the ones it is missing
# (push_oracle_image_to_ecr): an image built for a new 01_user-setup.sh checksum (also uploaded to the S3 bucket), or one it
# had to download from S3. The S3 bucket stays the fallback.
# The other pullers of the images (CloudTrail BatchGetImage events of us-west-2): the Semaphore agents (another account of
# the organization, same region: free) and the GitHub-hosted runners and laptops (outside AWS: ECR data sent to the
# Internet, the USW2-DataTransfer-Out-Bytes line of 'playground cloud-resources aws costs-history').
ORACLE_ECR_REGION="us-west-2"
ORACLE_ECR_REGISTRY="995646271469.dkr.ecr.${ORACLE_ECR_REGION}.amazonaws.com"
ORACLE_ECR_REPOSITORY="kafka-docker-playground/oracle-db-prebuilt"

function oracle_ecr_image() {
  local image="$1"
  echo "${ORACLE_ECR_REGISTRY}/${ORACLE_ECR_REPOSITORY}:${image/:/-}"
}

function oracle_ecr_login() {
  aws ecr get-login-password --region "$ORACLE_ECR_REGION" 2>/dev/null | docker login --username AWS --password-stdin "$ORACLE_ECR_REGISTRY" > /dev/null 2>&1
}

# pull $1 (local image name) from the ECR repository and tag it with its local name, returns 1 when it is not possible
function pull_oracle_image_from_ecr() {
  local image="$1"
  local ecr_image
  ecr_image=$(oracle_ecr_image "$image")

  if ! command -v aws > /dev/null 2>&1
  then
    return 1
  fi

  # a private address means the pull goes through a VPC endpoint (no NAT gateway), useful on CI agents running in AWS
  if command -v getent > /dev/null 2>&1
  then
    local host
    for host in "api.ecr.${ORACLE_ECR_REGION}.amazonaws.com" "$ORACLE_ECR_REGISTRY"
    do
      log "🌐 $host resolves to $(getent hosts "$host" | awk '{ print $1 }' | tr '\n' ' ')"
    done
  fi

  log "attempting to pull the Oracle prebuilt docker image from Confluent ECR (only works for Confluent employees)..."
  log "command is <docker pull $ecr_image>"
  if ! oracle_ecr_login
  then
    logwarn "could not log in to ECR registry $ORACLE_ECR_REGISTRY (no AWS credentials, or not in the Confluent AWS organization), falling back to S3 bucket"
    return 1
  fi

  local start=$SECONDS
  if [ ! -z "$GITHUB_RUN_NUMBER" ]
  then
    docker pull -q "$ecr_image" > /dev/null
  else
    docker pull "$ecr_image"
  fi
  if [ $? -ne 0 ]
  then
    logwarn "could not pull $ecr_image from ECR, falling back to S3 bucket"
    return 1
  fi

  docker tag "$ecr_image" "$image" || return 1
  # only removes the ECR tag, the image stays under its local name
  docker image rm "$ecr_image" > /dev/null 2>&1
  log "📄 image $image has been pulled from ECR in $(( SECONDS - start )) seconds"
  return 0
}

# CI only (GitHub Actions): push $1 (local image name) to the ECR repository when its tag is missing there, so that the
# next runs pull it from ECR instead of downloading the S3 tar. Called when CI has just built the image (a new
# 01_user-setup.sh checksum) or downloaded it from S3 (an image not pushed yet). The tags are immutable: an existing tag
# is never pushed again. Best effort: a failure is only a warning.
function push_oracle_image_to_ecr() {
  local image="$1"
  if [ -z "$GITHUB_RUN_NUMBER" ] || ! command -v aws > /dev/null 2>&1
  then
    return 0
  fi
  local ecr_image
  ecr_image=$(oracle_ecr_image "$image")
  local tag="${ecr_image##*:}"

  if aws ecr describe-images --region "$ORACLE_ECR_REGION" --registry-id "${ORACLE_ECR_REGISTRY%%.*}" --repository-name "$ORACLE_ECR_REPOSITORY" --image-ids "imageTag=$tag" > /dev/null 2>&1
  then
    return 0
  fi
  if ! oracle_ecr_login
  then
    logwarn "could not log in to ECR registry $ORACLE_ECR_REGISTRY, $image is not pushed to ECR: next runs download it from S3"
    return 1
  fi

  log "📤 pushing $image to ECR as $ecr_image, so that next runs pull it from ECR instead of S3"
  local start=$SECONDS
  docker tag "$image" "$ecr_image" || return 1
  if docker push -q "$ecr_image" > /dev/null
  then
    log "📤 $ecr_image has been pushed to ECR in $(( SECONDS - start )) seconds"
  else
    logwarn "could not push $ecr_image to ECR (push rights of the CI credentials?): next runs download $image from S3"
  fi
  # only removes the ECR tag, the image stays under its local name
  docker image rm "$ecr_image" > /dev/null 2>&1
  return 0
}

function create_or_get_oracle_image() {
  local ZIP_FILE="$1"
  local SETUP_FOLDER="$2"

  if [ "$ZIP_FILE" == "linuxx64_12201_database.zip" ]
  then
      ORACLE_VERSION="12.2.0.1-ee"
  elif [ "$ZIP_FILE" == "LINUX.X64_180000_db_home.zip" ]
  then
      ORACLE_VERSION="18.3.0-ee"
  elif [ "$ZIP_FILE" == "LINUX.X64_213000_db_home.zip" ]
  then
      ORACLE_VERSION="21.3.0-ee"
  else
      if [ "$(uname -m)" = "arm64" ]
      then
          ZIP_FILE="LINUX.ARM64_1919000_db_home.zip"
      else
          ZIP_FILE="LINUX.X64_193000_db_home.zip"
      fi
      ORACLE_VERSION="19.3.0-ee"
  fi
  # used for docker-images repo
  DOCKERFILE_VERSION=$(echo "$ORACLE_VERSION" | cut -d "-" -f 1)

  # https://github.com/oracle/docker-images/tree/main/OracleDatabase/SingleInstance/samples/prebuiltdb
  SETUP_FILE=${SETUP_FOLDER}/01_user-setup.sh
  SETUP_FILE_CKSUM=$(cksum $SETUP_FILE | awk '{ print $1 }')

  if [ "$(uname -m)" = "arm64" ]
  then
      export ORACLE_IMAGE="db-prebuilt-arm64-$SETUP_FILE_CKSUM:$ORACLE_VERSION"
  else
      export ORACLE_IMAGE="db-prebuilt-$SETUP_FILE_CKSUM:$ORACLE_VERSION"
  fi
  TEMP_CONTAINER="oracle-build-$ORACLE_VERSION-$(basename $SETUP_FOLDER)"

  if [ -n "$ORACLE_IMAGE_TO_REMOVE" ] && [ "$ORACLE_IMAGE_TO_REMOVE" != "$ORACLE_IMAGE" ] && ! test -z "$(docker images -q $ORACLE_IMAGE_TO_REMOVE)"
  then
    log "🧹 Removing Oracle image $ORACLE_IMAGE_TO_REMOVE"
    docker image rm $ORACLE_IMAGE_TO_REMOVE
  fi
  unset ORACLE_IMAGE_TO_REMOVE

  # CI with no AWS credentials: neither ECR nor the S3 bucket can be read, and the image can't be built without the
  # Oracle zip of the bucket. The private release is the only source
  if test -z "$(docker images -q $ORACLE_IMAGE)" && [ -n "$GITHUB_RUN_NUMBER" ] && [ -z "$AWS_ACCESS_KEY_ID" ] && [ ! -s "$HOME/.aws/credentials" ]
  then
    if ! get_oracle_image_from_private_release "$ORACLE_IMAGE"
    then
      logwarn "⏭️ CI has no AWS credentials and the Oracle image $ORACLE_IMAGE is not in the release $KDP_3RDPARTY_ORACLE_RELEASE of $KDP_3RDPARTY_REPO (a new 01_user-setup.sh checksum must be uploaded there), skipping"
      exit 111
    fi
  fi

  if test -z "$(docker images -q $ORACLE_IMAGE)"
  then
    set +e
    handle_aws_credentials
    # ECR first: compressed layers (4 GB instead of the 11 GB tar), and free for the CI agents running in us-west-2
    pull_oracle_image_from_ecr "$ORACLE_IMAGE"
    set -e
  fi

  if test -z "$(docker images -q $ORACLE_IMAGE)"
  then
    # maintainer without ECR access (gh login)
    get_oracle_image_from_private_release "$ORACLE_IMAGE" || true
  fi

  if test -z "$(docker images -q $ORACLE_IMAGE)"
  then
    set +e
    log "attempting to get the Oracle prebuilt docker image from Confluent S3 bucket (only works for Confluent employees)..."
    log "command is <aws s3 ls s3://kafka-docker-playground/3rdparty/$ORACLE_IMAGE.tar>"
    aws s3 ls s3://kafka-docker-playground/3rdparty/$ORACLE_IMAGE.tar
    if [ $? -eq 0 ]
    then
        log "Downloading prebuilt image <s3://kafka-docker-playground/3rdparty/$ORACLE_IMAGE.tar> from S3 bucket"
        if [ ! -z "$GITHUB_RUN_NUMBER" ]
        then
          aws s3 cp --only-show-errors "s3://kafka-docker-playground/3rdparty/$ORACLE_IMAGE.tar" .
        else
          aws s3 cp "s3://kafka-docker-playground/3rdparty/$ORACLE_IMAGE.tar" .
        fi
        if [ $? -eq 0 ]
        then
          log "📄 <s3://kafka-docker-playground/3rdparty/$ORACLE_IMAGE.tar> was downloaded from S3 bucket"
          docker load -i $ORACLE_IMAGE.tar
          if [ $? -eq 0 ]
          then
            log "📄 image $ORACLE_IMAGE has been installed locally"
            # not in ECR (or ECR failed): CI pushes it there for the next runs
            push_oracle_image_to_ecr "$ORACLE_IMAGE"
          fi

          if [[ "$OSTYPE" == "darwin"* ]]
          then
            log "🧹 Removing prebuilt image $ORACLE_IMAGE.tar"
            rm -f $ORACLE_IMAGE.tar
          else
            log "🧹 Removing prebuilt image $ORACLE_IMAGE.tar with sudo"
            sudo rm -f $ORACLE_IMAGE.tar
          fi
        fi
    else
      logwarn "If you're a Confluent employee, please check this link https://confluent.slack.com/archives/C0116NM415F/p1636391410032900 and also here https://confluent.slack.com/archives/C0116NM415F/p1636389483030900"
      logwarn "re-run with <playground -v (or --vvv) run> to troubleshoot"
    fi
    set -e
  fi

  if ! test -z "$(docker images -q $ORACLE_IMAGE)"
  then
    log "✨ Using Oracle prebuilt image $ORACLE_IMAGE (oracle version 🔢 $ORACLE_VERSION and 📂 setup folder $SETUP_FOLDER)"
    return
  fi

  BASE_ORACLE_IMAGE="oracle/database:$ORACLE_VERSION"

  if test -z "$(docker images -q $BASE_ORACLE_IMAGE)"
  then
    set +e
    handle_aws_credentials
    aws s3 ls s3://kafka-docker-playground/3rdparty/oracle_database_$ORACLE_VERSION.tar > /dev/null 2>&1
    if [ $? -eq 0 ]
    then
        log "Downloading <s3://kafka-docker-playground/3rdparty/oracle_database_$ORACLE_VERSION.tar> from S3 bucket"
        if [ ! -z "$GITHUB_RUN_NUMBER" ]
        then
          aws s3 cp --only-show-errors "s3://kafka-docker-playground/3rdparty/oracle_database_$ORACLE_VERSION.tar" .
        else
          aws s3 cp "s3://kafka-docker-playground/3rdparty/oracle_database_$ORACLE_VERSION.tar" .
        fi
        if [ $? -eq 0 ]
        then
          log "📄 <s3://kafka-docker-playground/3rdparty/oracle_database_$ORACLE_VERSION.tar> was downloaded from S3 bucket"
          docker load -i oracle_database_$ORACLE_VERSION.tar
          if [ $? -eq 0 ]
          then
            log "📄 image $BASE_ORACLE_IMAGE has been installed locally"
          fi

          if [[ "$OSTYPE" == "darwin"* ]]
          then
            log "🧹 Removing $ORACLE_IMAGE.tar"
            rm -f oracle_database_$ORACLE_VERSION.tar
          else
            log "🧹 Removing $ORACLE_IMAGE.tar with sudo"
            sudo rm -f oracle_database_$ORACLE_VERSION.tar
          fi
        fi
    fi
    set -e
  fi

  if test -z "$(docker images -q $BASE_ORACLE_IMAGE)"
  then
      if [ ! -f ${ZIP_FILE} ]
      then
          set +e
          handle_aws_credentials
          aws s3 ls s3://kafka-docker-playground/3rdparty/${ZIP_FILE} > /dev/null 2>&1
          if [ $? -eq 0 ]
          then
              log "Downloading <s3://kafka-docker-playground/3rdparty/${ZIP_FILE}> from S3 bucket"

              if [ ! -z "$GITHUB_RUN_NUMBER" ]
              then
                aws s3 cp --only-show-errors "s3://kafka-docker-playground/3rdparty/${ZIP_FILE}" .
              else
                aws s3 cp "s3://kafka-docker-playground/3rdparty/${ZIP_FILE}" .
              fi
              if [ $? -eq 0 ]
              then
                log "📄 <s3://kafka-docker-playground/3rdparty/${ZIP_FILE}> was downloaded from S3 bucket"
              fi
          fi
          set -e
      fi
      if [ ! -f ${ZIP_FILE} ]
      then
          logerror "❌ ${ZIP_FILE} is missing. It must be downloaded manually in order to acknowledge user agreement"
          exit 1
      fi
      log "👷 Building $BASE_ORACLE_IMAGE docker image..it can take a while...(more than 15 minutes!)"
      OLDDIR=$PWD
      rm -rf docker-images
      git clone https://github.com/oracle/docker-images.git

      mv ${ZIP_FILE} docker-images/OracleDatabase/SingleInstance/dockerfiles/$DOCKERFILE_VERSION/${ZIP_FILE}
      cd docker-images/OracleDatabase/SingleInstance/dockerfiles
      ./buildContainerImage.sh -v $DOCKERFILE_VERSION -e
      rm -rf docker-images
      cd ${OLDDIR}
  fi

  if test -z "$(docker images -q $ORACLE_IMAGE)"
  then
      log "🏭 Prebuilt $ORACLE_IMAGE docker image does not exist, building it now..it can take a while..."
      log "🚦 Startup a container ${TEMP_CONTAINER} with setup folder $SETUP_FOLDER and create the database"
      cd $SETUP_FOLDER
      docker run -d -e ORACLE_PWD=Admin123 -v $PWD:/opt/oracle/scripts/setup --name ${TEMP_CONTAINER} ${BASE_ORACLE_IMAGE}
      cd -

      MAX_WAIT=2500
      CUR_WAIT=0
      log "⌛ Waiting up to $MAX_WAIT seconds for ${TEMP_CONTAINER} to start"
      docker container logs ${TEMP_CONTAINER} > /tmp/out.txt 2>&1
      while [[ ! $(cat /tmp/out.txt) =~ "DATABASE IS READY TO USE" ]]; do
      sleep 10
      docker container logs ${TEMP_CONTAINER} > /tmp/out.txt 2>&1
      CUR_WAIT=$(( CUR_WAIT+10 ))
      if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]; then
            logerror "❌ The logs in ${TEMP_CONTAINER} container do not show 'DATABASE IS READY TO USE' after $MAX_WAIT seconds. Please troubleshoot with 'docker container ps' and 'playground container logs --open --container <container>'.\n"
            exit 1
      fi
      done
      log "${TEMP_CONTAINER} has started! Check logs in /tmp/${TEMP_CONTAINER}.log"
      docker container logs ${TEMP_CONTAINER} > /tmp/${TEMP_CONTAINER}.log 2>&1
      log "🛑 Stop the running container"
      docker stop -t 600 ${TEMP_CONTAINER}
      log "🛠 Create the image with the prebuilt database"
      docker commit -m "Image with prebuilt database" ${TEMP_CONTAINER} ${ORACLE_IMAGE}
      log "🧹 Clean up ${TEMP_CONTAINER}"
      docker rm ${TEMP_CONTAINER}

      if [ ! -z "$GITHUB_RUN_NUMBER" ]
      then
          set +e
          aws s3 ls s3://kafka-docker-playground/3rdparty/$ORACLE_IMAGE.tar > /dev/null 2>&1
          if [ $? -ne 0 ]
          then
              log "📄 Uploading </tmp/$ORACLE_IMAGE.tar> to S3 bucket"
              docker save -o /tmp/$ORACLE_IMAGE.tar $ORACLE_IMAGE
              aws s3 cp --only-show-errors "/tmp/$ORACLE_IMAGE.tar" "s3://kafka-docker-playground/3rdparty/"
              if [ $? -eq 0 ]; then
                    log "📄 </tmp/$ORACLE_IMAGE.tar> was uploaded to S3 bucket"
              fi
          fi
          # a new 01_user-setup.sh checksum: without it, every run would download the S3 tar until someone pushes it by hand
          push_oracle_image_to_ecr "$ORACLE_IMAGE"
          set -e
      fi
  fi

  log "✨ Using Oracle prebuilt image $ORACLE_IMAGE (oracle version 🔢 $ORACLE_VERSION and 📂 setup folder $SETUP_FOLDER)"
}

# root of the repository (.ccloud/, playground.ini…): the first parent folder of this file with scripts/utils.sh and
# environment/, whatever the name of the checkout (a git worktree such as ~/kdp-worktrees/<branch>, a clone in another
# folder). This file is scripts/cli/src/lib/utils_function.sh for an example (sourced by scripts/utils.sh) and
# scripts/cli/playground for the CLI (inlined): matching "kafka-docker-playground" in the path gave a different
# folder for each when the checkout has another name
function get_kafka_docker_playground_dir () {
  DIR_UTILS="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
  local dir="$DIR_UTILS"
  while [ -n "$dir" ] && [ "$dir" != "/" ]
  do
    if [ -f "$dir/scripts/utils.sh" ] && [ -d "$dir/environment" ]
    then
      KAFKA_DOCKER_PLAYGROUND_DIR="$dir"
      return
    fi
    dir="$(dirname "$dir")"
  done
  KAFKA_DOCKER_PLAYGROUND_DIR="$(echo $DIR_UTILS | sed 's|\(.*kafka-docker-playground\).*|\1|')"
}

function maybe_delete_ccloud_environment () {
  get_kafka_docker_playground_dir
  DELTA_CONFIGS_ENV=$KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/env.delta

  if [ -f $DELTA_CONFIGS_ENV ]
  then
    source $DELTA_CONFIGS_ENV
  else
    logerror "❌ $DELTA_CONFIGS_ENV has not been generated"
    exit 1
  fi

  if [ -z "$CLUSTER_NAME" ]
  then
    #
    # CLUSTER_NAME is not set
    #
    log "🧹❌ CLUSTER_NAME is not set: deleting the Confluent Cloud cluster created by the playground (pg-<user>-cluster-sa-<id>), if it is the current one..."
    verify_installed "confluent"
    check_confluent_version 4.32.0 || exit 1
    verify_confluent_login  "confluent kafka cluster list"

    export QUIET=true

    if [ ! -z "$ENVIRONMENT" ]
    then
      log "🌐 ENVIRONMENT $ENVIRONMENT is set, it will not be deleted"
      export PRESERVE_ENVIRONMENT=true
    else
      export PRESERVE_ENVIRONMENT=false
    fi
    SERVICE_ACCOUNT_ID=$(ccloud:get_service_account_from_current_cluster_name)
    if [ -z "$SERVICE_ACCOUNT_ID" ]
    then
      # not a cluster of the playground (pg-<user>-cluster-sa-xxx): never destroy it, nor its environment
      logwarn "⚠️ the current Confluent Cloud cluster was not created by the playground (its name does not end with -sa-<id>): nothing is deleted"
      logwarn "🎓 to keep using an existing cluster, set CLUSTER_NAME, ENVIRONMENT, CLUSTER_CLOUD, CLUSTER_REGION and CLUSTER_CREDS"
      return 0
    fi
    set +e
    ccloud::destroy_ccloud_stack $SERVICE_ACCOUNT_ID
    set -e
  fi
}

function check_expected_ccloud_details () {
  local expected_cloud="$1"
  local expected_region="$2"

  if [ -n "$expected_cloud" ] && [ -n "$expected_region" ]
  then
    expected_failed=0
    if [ "$expected_cloud" != "$CLUSTER_CLOUD" ]
    then
      logerror "❌🌤 expected ccloud cloud provider for the example is $expected_cloud but you're using $CLUSTER_CLOUD"
      expected_failed=1
    fi

    if [ "$expected_region" != "$CLUSTER_REGION" ]
    then
      logerror "❌🗺 expected ccloud region for the example is $expected_region but you're using $CLUSTER_REGION"
      expected_failed=1
    fi

    if [ $expected_failed == 1 ]
    then
      exit 1
    fi
  fi
}

# sha256 of $1 (credentials are never written to the cache info file, only their hash)
function ccloud_cache_hash () {
  if command -v shasum > /dev/null 2>&1
  then
    printf '%s' "$1" | shasum -a 256 | cut -d " " -f 1
  else
    printf '%s' "$1" | sha256sum | cut -d " " -f 1
  fi
}

# value of key $2 in the cache info file $1 (key=value lines, never sourced)
function ccloud_cache_info_get () {
  grep "^$2=" "$1" 2>/dev/null | head -1 | cut -d "=" -f 2-
}

# Cache of the generated configs (.ccloud/*.delta) per Kafka cluster, in .ccloud/clusters/<lkc-id>/, so that going back
# and forth between clusters (AWS_/GCP_/AZURE_/AWS_DATABRICKS_CLUSTER_NAME of the fully managed examples) does not run
# the whole stack bootstrap each time: only the active .ccloud/*.delta files were kept, for one cluster.
# Called at the end of a full bootstrap_ccloud_environment, with the cluster details it used.
function ccloud_save_cluster_configs_cache () {
  local cluster_id cache_dir file
  get_kafka_docker_playground_dir
  cluster_id=$(get_ccloud_kafka_cluster_id)
  if [ -z "$cluster_id" ] || [ -z "$ENVIRONMENT" ] || [ -z "$CLUSTER_NAME" ] || [ -z "$CLUSTER_CREDS" ]
  then
    return 0
  fi
  cache_dir="$KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/clusters/$cluster_id"
  rm -rf "$cache_dir"
  mkdir -p "$cache_dir"
  chmod 0700 "$cache_dir"
  for file in env.delta ak-tools-ccloud.delta librdkafka.delta
  do
    if [ ! -f "$KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/$file" ]
    then
      rm -rf "$cache_dir"
      return 0
    fi
    cp -p "$KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/$file" "$cache_dir/$file"
  done
  {
    echo "CLUSTER_ID=$cluster_id"
    echo "ENVIRONMENT=$ENVIRONMENT"
    echo "CLUSTER_NAME=$CLUSTER_NAME"
    echo "CLUSTER_CLOUD=$CLUSTER_CLOUD"
    echo "CLUSTER_REGION=$CLUSTER_REGION"
    echo "CLUSTER_CREDS_SHA256=$(ccloud_cache_hash "$CLUSTER_CREDS")"
    echo "SCHEMA_REGISTRY_CREDS_SHA256=$(ccloud_cache_hash "$SCHEMA_REGISTRY_CREDS")"
  } > "$cache_dir/cache.info"
  chmod 0600 "$cache_dir/cache.info"
}

# Use the cached configs of the cluster ENVIRONMENT / CLUSTER_NAME, when they were generated with the same CLUSTER_CREDS
# (and the same SCHEMA_REGISTRY_CREDS, when set: without them, the Schema Registry key of the cache is reused instead
# of creating a new service account and key). Makes the cluster the current one of the confluent CLI, copies its
# configs to .ccloud/ and sources env.delta. Returns 1 (and drops the cache) when there is none or the cluster is gone.
# $1 (optional): output of 'confluent kafka cluster list -o json' (clusters of the current environment), to skip the
# 'environment use' / 'kafka cluster use' calls (about 1 second each) when they are already the current ones.
function ccloud_restore_cluster_configs_cache () {
  local cluster_list="$1"
  local info cache_dir cluster_id="" kafka_api_key kafka_api_secret file in_current_env="false" is_current="false"
  get_kafka_docker_playground_dir
  for info in "$KAFKA_DOCKER_PLAYGROUND_DIR"/.ccloud/clusters/*/cache.info
  do
    [ -f "$info" ] || continue
    if [ "$(ccloud_cache_info_get "$info" ENVIRONMENT)" == "$ENVIRONMENT" ] \
      && [ "$(ccloud_cache_info_get "$info" CLUSTER_NAME)" == "$CLUSTER_NAME" ] \
      && [ "$(ccloud_cache_info_get "$info" CLUSTER_CREDS_SHA256)" == "$(ccloud_cache_hash "$CLUSTER_CREDS")" ]
    then
      if [ -n "$SCHEMA_REGISTRY_CREDS" ] && [ "$(ccloud_cache_info_get "$info" SCHEMA_REGISTRY_CREDS_SHA256)" != "$(ccloud_cache_hash "$SCHEMA_REGISTRY_CREDS")" ]
      then
        continue
      fi
      # the Schema Registry key of the cache, used when SCHEMA_REGISTRY_CREDS is not set: not when it is about to expire
      local cached_sr_key
      cached_sr_key=$(grep '^export SCHEMA_REGISTRY_BASIC_AUTH_USER_INFO=' "$(dirname "$info")/env.delta" 2> /dev/null | cut -d '"' -f 2 | cut -d ':' -f 1)
      if [ -z "$SCHEMA_REGISTRY_CREDS" ] && [ -n "$cached_sr_key" ] && ccloud_api_key_expiring "$cached_sr_key"
      then
        log "⏳ the Schema Registry API key $cached_sr_key of the cached configs of cluster $CLUSTER_NAME expires at the end of $(ccloud_api_key_expires_at "$cached_sr_key") (UTC): generating them again"
        rm -rf "$(dirname "$info")"
        continue
      fi
      cluster_id=$(ccloud_cache_info_get "$info" CLUSTER_ID)
      cache_dir=$(dirname "$info")
      break
    fi
  done
  if [ -z "$cluster_id" ]
  then
    return 1
  fi

  if [ -n "$cluster_list" ] && [ -f "$cluster_list" ]
  then
    in_current_env=$(jq -r --arg id "$cluster_id" 'any(.[]; .id == $id)' "$cluster_list" 2>/dev/null || echo false)
    is_current=$(jq -r --arg id "$cluster_id" 'any(.[]; .id == $id and .is_current == true)' "$cluster_list" 2>/dev/null || echo false)
  fi
  # also checks that the cluster still exists, in the organization the CLI is logged in to
  if { [ "$in_current_env" != "true" ] && ! confluent environment use "$ENVIRONMENT" > /dev/null 2>&1; } \
    || { [ "$is_current" != "true" ] && ! confluent kafka cluster use "$cluster_id" > /dev/null 2>&1; }
  then
    logwarn "🗑️ cached configs of cluster $CLUSTER_NAME ($cluster_id) are stale (cluster or environment not found), generating them again"
    rm -rf "$cache_dir"
    return 1
  fi
  kafka_api_key="${CLUSTER_CREDS%%:*}"
  kafka_api_secret="${CLUSTER_CREDS#*:}"
  # the key is stored in the confluent CLI config by the full bootstrap: store it again only when it is not there anymore
  if ! confluent api-key use "$kafka_api_key" --resource "$cluster_id" > /dev/null 2>&1
  then
    confluent api-key store "$kafka_api_key" "$kafka_api_secret" --resource "$cluster_id" --force > /dev/null 2>&1
    confluent api-key use "$kafka_api_key" --resource "$cluster_id" > /dev/null 2>&1
  fi

  for file in env.delta ak-tools-ccloud.delta librdkafka.delta
  do
    cp -p "$cache_dir/$file" "$KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/$file"
  done
  source "$KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/env.delta"
  if [ -z "$SCHEMA_REGISTRY_CREDS" ]
  then
    SCHEMA_REGISTRY_CREDS="$SCHEMA_REGISTRY_BASIC_AUTH_USER_INFO"
  fi
  log "⚡ using the cached configs of cluster $CLUSTER_NAME ($cluster_id), no bootstrap needed"
  return 0
}

# Schema Registry is per environment: when SCHEMA_REGISTRY_CREDS is not set, reuse the key of another cluster of the same
# ENVIRONMENT already cached in .ccloud/clusters/ (checked against Schema Registry: 200 or 403 means the key exists),
# rather than creating one more key for each cluster. Exports SCHEMA_REGISTRY_CREDS and returns 0 when one is found.
function ccloud_reuse_known_schema_registry_creds () {
  local info delta creds url code
  get_kafka_docker_playground_dir
  for info in "$KAFKA_DOCKER_PLAYGROUND_DIR"/.ccloud/clusters/*/cache.info
  do
    [ -f "$info" ] || continue
    [ "$(ccloud_cache_info_get "$info" ENVIRONMENT)" == "$ENVIRONMENT" ] || continue
    delta="$(dirname "$info")/env.delta"
    creds=$(grep '^export SCHEMA_REGISTRY_BASIC_AUTH_USER_INFO=' "$delta" 2>/dev/null | cut -d '"' -f 2)
    url=$(grep '^export SCHEMA_REGISTRY_URL=' "$delta" 2>/dev/null | cut -d '"' -f 2)
    if [ -z "$creds" ] || [ "$creds" == ":" ] || [ -z "$url" ]
    then
      continue
    fi
    if ccloud_api_key_expiring "${creds%%:*}"
    then
      log "⏳ not reusing the cached Schema Registry API key ${creds%%:*}: it expires at the end of $(ccloud_api_key_expires_at "${creds%%:*}") (UTC)"
      continue
    fi
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 -u "$creds" "$url/subjects")
    if [[ "$code" =~ ^(200|403)$ ]]
    then
      export SCHEMA_REGISTRY_CREDS="$creds"
      log "🔑 SCHEMA_REGISTRY_CREDS is not set: reusing the Schema Registry API key ${creds%%:*} of environment $ENVIRONMENT (cached for cluster $(ccloud_cache_info_get "$info" CLUSTER_NAME))"
      return 0
    fi
  done
  return 1
}

# SCHEMA_REGISTRY_CREDS is loaded from the secrets profile when it is not exported, while ENVIRONMENT can be exported for
# another environment: the key of the usual environment then fails every Schema Registry call of the example
# (RestClientException: Unauthorized to access the resource; error code: 401). Checks the key against the Schema
# Registry of $ENVIRONMENT and unsets it when it is refused (401), so that a key of that environment is reused (cluster
# cache) or created. A key that passed is remembered (state ccloud.SCHEMA_REGISTRY_CREDS_CHECKED) to skip the check next
# time. Keeps the key when the Schema Registry of the environment cannot be described or reached (not a verdict).
function ccloud_check_schema_registry_creds_environment () {
  [ -n "$SCHEMA_REGISTRY_CREDS" ] && [ -n "$ENVIRONMENT" ] || return 0
  local checked sr_endpoint code
  checked="$ENVIRONMENT:$(ccloud_cache_hash "$SCHEMA_REGISTRY_CREDS")"
  [ "$(playground state get ccloud.SCHEMA_REGISTRY_CREDS_CHECKED 2>/dev/null)" == "$checked" ] && return 0
  sr_endpoint=$(confluent schema-registry cluster describe --environment "$ENVIRONMENT" -o json 2>/dev/null | jq -r '.endpoint_url // empty' 2>/dev/null)
  [ -n "$sr_endpoint" ] || return 0
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 -u "$SCHEMA_REGISTRY_CREDS" "$sr_endpoint/subjects")
  case "$code" in
    200|403)
      playground state set ccloud.SCHEMA_REGISTRY_CREDS_CHECKED "$checked"
      ;;
    401)
      logwarn "🔑 SCHEMA_REGISTRY_CREDS (API key ${SCHEMA_REGISTRY_CREDS%%:*}) is refused by the Schema Registry of environment $ENVIRONMENT (401): it is a key of another environment (the secrets profile holds the one of your usual environment). Ignoring it: a Schema Registry key of $ENVIRONMENT is reused or created"
      unset SCHEMA_REGISTRY_CREDS
      export SCHEMA_REGISTRY_CREDS_REFUSED=1
      ;;
  esac
  return 0
}

function bootstrap_ccloud_environment () {

  local expected_cloud="$1"
  local expected_region="$2"
  local connect_migration_utility="$3"
  local ccloud_cluster_list=""
  local per_cloud_cluster_forced=""
  local prefix name_var creds_origin=""

  DIR_UTILS="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
  get_kafka_docker_playground_dir
  DELTA_CONFIGS_ENV=$KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/env.delta

  if [ -z "$GITHUB_RUN_NUMBER" ] && [ -z "$CLOUDFORMATION" ]
  then
    # not running with CI
    verify_installed "confluent"
    # list clusters in the background while the version is checked: the output is used both to verify the
    # CLI is logged in and to detect that CLUSTER_NAME is already the current cluster
    ccloud_cluster_list=$(mktemp)
    confluent kafka cluster list --output json > "$ccloud_cluster_list" 2>&1 &
    local ccloud_cluster_list_pid=$!
    check_confluent_version "$CONFLUENT_CLI_MIN_VERSION" || exit 1
    wait $ccloud_cluster_list_pid || true
    if grep -q -e "You must login to run that command" -e "Your session has expired" "$ccloud_cluster_list"
    then
      logerror "This script requires confluent CLI to be logged in. Please execute 'confluent login' and run again."
      exit 1
    fi
  else
    if [ ! -f /usr/local/bin/confluent ]
    then
      log "🚚 installing confluent CLI"
      # the installer runs "curl -n" and recent curl (8.18 on ubuntu 26.04) fails with "(26) .netrc error: no such file" when ~/.netrc is missing
      sudo sh -c 'touch "$HOME/.netrc"'
      for i in 1 2 3 4 5
      do
        curl -fsSL --http1.1 https://cnfl.io/cli | sudo sh -s -- -b /usr/local/bin && break
        logwarn "confluent CLI install failed (attempt $i/5), retrying in 10s..."
        sleep 10
      done
      if [ ! -f /usr/local/bin/confluent ]
      then
        logerror "❌ failed to install confluent CLI after 5 attempts"
        exit 1
      fi
    fi
    export PATH=$PATH:/usr/local/bin
    log "⛺ log in to Confluent Cloud"
    ccloud_mask_org_id confluent login --save
  fi

  # --no-open: the end of playground run prints the link of the HTML report. Not in CI: run.sh never shows it there, and
  # its 12 'confluent billing cost list' calls per example hit the Billing API rate limit of the shared org.
  # stderr in the file too: otherwise the CLI's 'Error: Exceeded rate limit' lands in the middle of the example output
  if [ -z "$GITHUB_RUN_NUMBER" ]
  then
    playground cloud-resources ccloud costs-history --no-open > /tmp/ccloud-costs-history.txt 2>&1 &
  fi

  suggest_use_previous_example_ccloud=1
  test_file=$(playground state get run.test_file)

  if [ -f "$test_file" ]
  then
    # ccloud/lightning-tables and ccloud/rtce: Lightning Tables exist only in some AWS regions (confluent rtce region
    # list --cloud aws), not in the one of the default CI cluster: the AWS Databricks cluster (us-east-2) has them
    if [[ $test_file == *"fm-databricks-delta-lake-sink"* ]] || [[ $test_file == *"ccloud/lightning-tables/"* ]] || [[ $test_file == *"ccloud/rtce/"* ]] || ( [[ -n "$connect_migration_utility" ]] && [[ $test_file == *"connect-databricks"* ]] )
    then
      if [ ! -z "$AWS_DATABRICKS_CLUSTER_NAME" ]
      then
        log "AWS_DATABRICKS_CLUSTER_NAME environment variable is set, forcing the cluster $AWS_DATABRICKS_CLUSTER_NAME to be used !"
        suggest_use_previous_example_ccloud=0
        per_cloud_cluster_forced=1
        export CLUSTER_NAME=$AWS_DATABRICKS_CLUSTER_NAME
        export CLUSTER_REGION=$AWS_DATABRICKS_CLUSTER_REGION
        export CLUSTER_CLOUD=$AWS_DATABRICKS_CLUSTER_CLOUD
        export CLUSTER_CREDS=$AWS_DATABRICKS_CLUSTER_CREDS
      fi
    fi

    if [[ $test_file == *"fm-aws"* ]] || ( [[ -n "$connect_migration_utility" ]] && [[ $test_file == *"connect-aws"* ]] )
    then
      if [ ! -z "$AWS_CLUSTER_NAME" ]
      then
        log "🤖 AWS Fully managed example and AWS_CLUSTER_NAME environment variable is set, forcing the cluster $AWS_CLUSTER_NAME to be used !"
        suggest_use_previous_example_ccloud=0
        per_cloud_cluster_forced=1
        export CLUSTER_NAME=$AWS_CLUSTER_NAME
        export CLUSTER_REGION=$AWS_CLUSTER_REGION
        export CLUSTER_CLOUD=$AWS_CLUSTER_CLOUD
        export CLUSTER_CREDS=$AWS_CLUSTER_CREDS
      fi
    fi

    if [[ $test_file == *"fm-gcp"* ]] || [[ $test_file == *"fm-debezium-gcp"* ]] || ( [[ -n "$connect_migration_utility" ]] && [[ $test_file == *"connect-gcp"* ]] )
    then
      if [ ! -z "$GCP_CLUSTER_NAME" ]
      then
        log "🤖 GCP Fully managed example and GCP_CLUSTER_NAME environment variable is set, forcing the cluster $GCP_CLUSTER_NAME to be used !"
        suggest_use_previous_example_ccloud=0
        per_cloud_cluster_forced=1
        export CLUSTER_NAME=$GCP_CLUSTER_NAME
        export CLUSTER_REGION=$GCP_CLUSTER_REGION
        export CLUSTER_CLOUD=$GCP_CLUSTER_CLOUD
        export CLUSTER_CREDS=$GCP_CLUSTER_CREDS
      fi
    fi

    if [[ $test_file == *"fm-azure"* ]] || ( [[ -n "$connect_migration_utility" ]] && [[ $test_file == *"connect-azure"* ]] ) || ( [[ $test_file == *"fm-custom-smt"* ]] && ( [[ "$USER" == "vsaboulin" ]] || [[ "$USER" == "runner" ]] ) )
    then
      if [ ! -z "$AZURE_CLUSTER_NAME" ]
      then
        log "🤖 Azure Fully managed example and AZURE_CLUSTER_NAME environment variable is set, forcing the cluster $AZURE_CLUSTER_NAME to be used !"
        suggest_use_previous_example_ccloud=0
        per_cloud_cluster_forced=1
        export CLUSTER_NAME=$AZURE_CLUSTER_NAME
        export CLUSTER_REGION=$AZURE_CLUSTER_REGION
        export CLUSTER_CLOUD=$AZURE_CLUSTER_CLOUD
        export CLUSTER_CREDS=$AZURE_CLUSTER_CREDS
      fi
    fi
  fi
  
  # an example that requires a cloud (bootstrap_ccloud_environment "<cloud>" "<region>") in a folder whose name does not
  # say it (ccloud/custom-connector-connect-aws-s3-sink): the cluster of that cloud, when AWS_ / GCP_ / AZURE_CLUSTER_NAME
  # is set, rather than CLUSTER_NAME in another cloud (the example would stop on 'expected ccloud cloud provider')
  if [ -z "$per_cloud_cluster_forced" ] && [ -n "$expected_cloud" ]
  then
    prefix=$(echo "$expected_cloud" | tr '[:lower:]' '[:upper:]')_
    name_var="${prefix}CLUSTER_NAME"
    if [[ "$prefix" =~ ^(AWS|GCP|AZURE)_$ ]] && [ -n "${!name_var}" ]
    then
      log "🤖 the example requires $expected_cloud and $name_var is set, forcing the cluster ${!name_var} to be used !"
      suggest_use_previous_example_ccloud=0
      local region_var="${prefix}CLUSTER_REGION" cloud_var="${prefix}CLUSTER_CLOUD" creds_var="${prefix}CLUSTER_CREDS"
      export CLUSTER_NAME="${!name_var}"
      export CLUSTER_REGION="${!region_var}"
      export CLUSTER_CLOUD="${!cloud_var}"
      export CLUSTER_CREDS="${!creds_var}"
    fi
  fi

  for item in {ENVIRONMENT,CLUSTER_NAME,CLUSTER_CLOUD,CLUSTER_REGION,CLUSTER_CREDS}
  do
      i=$(playground state get "ccloud.${item}")
      if [ "$i" == "" ]
      then
        # at least one mandatory field is missing
        suggest_use_previous_example_ccloud=0
        break
      fi
  done

  if [ ! -z "$CLUSTER_NAME" ]
  then
    # an explicit CLUSTER_NAME wins: no 'Use previously used ccloud cluster' question when the previous run used another
    # one (a generic fully managed example on CLUSTER_NAME right after a fm-gcp-* one on GCP_CLUSTER_NAME)
    suggest_use_previous_example_ccloud=0
  fi

  if [ "$(playground state get "ccloud.suggest_use_previous_example_ccloud")" == "0" ]
  then
    suggest_use_previous_example_ccloud=0
  fi

  if [ $suggest_use_previous_example_ccloud -eq 1 ] && [ -z "$GITHUB_RUN_NUMBER" ]
  then
    log "🙋 Use previously used ccloud cluster:"
    log "  🌐 ENVIRONMENT=$(playground state get ccloud.ENVIRONMENT)"
    log "  🎰 CLUSTER_NAME=$(playground state get ccloud.CLUSTER_NAME)"
    log "  🌤  CLUSTER_CLOUD=$(playground state get ccloud.CLUSTER_CLOUD)"
    log "  🗺  CLUSTER_REGION=$(playground state get ccloud.CLUSTER_REGION)"

    read -p "Continue (y/n)?" choice
    case "$choice" in
    y|Y ) 
      ENVIRONMENT=$(playground state get ccloud.ENVIRONMENT)
      CLUSTER_NAME=$(playground state get ccloud.CLUSTER_NAME)
      CLUSTER_CLOUD=$(playground state get ccloud.CLUSTER_CLOUD)
      CLUSTER_REGION=$(playground state get ccloud.CLUSTER_REGION)
      CLUSTER_CREDS=$(playground state get ccloud.CLUSTER_CREDS)
      SCHEMA_REGISTRY_CREDS=$(playground state get ccloud.SCHEMA_REGISTRY_CREDS)
      creds_origin=state
      ;;
    n|N ) 
      playground state del ccloud.ENVIRONMENT
      playground state del ccloud.CLUSTER_NAME
      playground state del ccloud.CLUSTER_CLOUD
      playground state del ccloud.CLUSTER_REGION
      playground state del ccloud.CLUSTER_CREDS
      playground state del ccloud.SCHEMA_REGISTRY_CREDS
      ;;
    * ) 
      logerror "invalid response!";
      exit 1
      ;;
    esac
  fi

  # stored keys about to expire: replaced before the cache lookup (keyed by the credentials: a new key regenerates the configs)
  ccloud_renew_api_key_if_expiring CLUSTER_CREDS "$creds_origin"
  ccloud_renew_api_key_if_expiring SCHEMA_REGISTRY_CREDS "$creds_origin"
  # CONFLUENT_CLOUD_API_KEY, AUDIT_LOG_CLUSTER_API_KEY (CCLOUD_API_KEY_PAIRS), checked at most once a day
  ccloud_renew_api_key_pairs_daily

  ccloud_check_schema_registry_creds_environment

  if [ -z "$CLUSTER_NAME" ]
  then
    #
    # CLUSTER_NAME is not set
    #
    if [ -n "$ccloud_cluster_list" ]
    then
      rm -f "$ccloud_cluster_list"
    fi
    log "🛠👷‍♀️ CLUSTER_NAME is not set, a new Confluent Cloud cluster will be created..."
    log "🎓 If you wanted to use an existing cluster, set CLUSTER_NAME, ENVIRONMENT, CLUSTER_CLOUD, CLUSTER_REGION and CLUSTER_CREDS (also optionnaly SCHEMA_REGISTRY_CREDS)"
    log "🏗️ or create your own clusters once, one per cloud, stored in your secrets profile and reused by every example: playground account ccloud setup"

    if [ -z "$CLUSTER_CLOUD" ] || [ -z "$CLUSTER_REGION" ]
    then
      logwarn "CLUSTER_CLOUD and/or CLUSTER_REGION are not set, the cluster will be created 🌤 AWS provider and 🗺 eu-west-2 region"
      export CLUSTER_CLOUD=aws
      export CLUSTER_REGION=eu-west-2
      if [ -z "$CLUSTER_TYPE" ]
      then
        export CLUSTER_TYPE=basic
      fi
    fi

    if [ ! -z "$CLUSTER_CREDS" ]
    then
      # make sure it is unset
      unset CLUSTER_CREDS
    fi

    if [ ! -z $ENVIRONMENT ]
    then
      log "🌐 ENVIRONMENT is set with $ENVIRONMENT and will be used"
    else
      if [ ! -z "$SCHEMA_REGISTRY_CREDS" ]
      then
        # make sure it is unset
        unset SCHEMA_REGISTRY_CREDS
      fi
    fi
    log "🔋 CLUSTER_TYPE is set with $CLUSTER_TYPE"
    log "🌤  CLUSTER_CLOUD is set with $CLUSTER_CLOUD"
    log "🗺  CLUSTER_REGION is set with $CLUSTER_REGION"

    export EXAMPLE=$(basename $PWD)
    export QUIET=true

    log "💡 if you notice that the playground is using unexpected ccloud details, use <playground cleanup-cloud-details> to remove all caching and re-launch the example"
    check_if_continue
  else
    #
    # CLUSTER_NAME is set
    #
    log "🌱 CLUSTER_NAME is set, your existing Confluent Cloud cluster will be used..."
    if [ -z $ENVIRONMENT ] || [ -z $CLUSTER_CLOUD ] || [ -z $CLUSTER_CLOUD ] || [ -z $CLUSTER_REGION ] || [ -z $CLUSTER_CREDS ]
    then
      logerror "One mandatory environment variable to use your cluster is missing:"
      logerror "ENVIRONMENT=$ENVIRONMENT"
      logerror "CLUSTER_NAME=$CLUSTER_NAME"
      logerror "CLUSTER_CLOUD=$CLUSTER_CLOUD"
      logerror "CLUSTER_REGION=$CLUSTER_REGION"
      if [ -n "$CLUSTER_CREDS" ]
      then
        logerror "CLUSTER_CREDS is set (not shown)"
      else
        logerror "CLUSTER_CREDS="
      fi
      exit 1
    fi

    log "🌐 ENVIRONMENT is set with $ENVIRONMENT"
    log "🎰 CLUSTER_NAME is set with $CLUSTER_NAME"
    log "🌤  CLUSTER_CLOUD is set with $CLUSTER_CLOUD"
    log "🗺  CLUSTER_REGION is set with $CLUSTER_REGION"

    check_expected_ccloud_details "$expected_cloud" "$expected_region"

    log "💡 if you notice that the playground is using unexpected ccloud details, use <playground cleanup-cloud-details> to remove all caching and re-launch the example"

    if ccloud_restore_cluster_configs_cache "$ccloud_cluster_list"
    then
      if [ -n "$ccloud_cluster_list" ]
      then
        rm -f "$ccloud_cluster_list"
      fi
      playground state set ccloud.ENVIRONMENT "$ENVIRONMENT"
      playground state set ccloud.CLUSTER_NAME "$CLUSTER_NAME"
      playground state set ccloud.CLUSTER_CLOUD "$CLUSTER_CLOUD"
      playground state set ccloud.CLUSTER_REGION "$CLUSTER_REGION"
      playground state set ccloud.CLUSTER_CREDS "$CLUSTER_CREDS"
      playground state set ccloud.SCHEMA_REGISTRY_CREDS "$SCHEMA_REGISTRY_CREDS"
      log "🌱 cluster $CLUSTER_NAME is ready to be used!"
      if [[ ! -n "$connect_migration_utility" ]]
      then
        # trick
        playground state set run.environment "ccloud"
      fi
      return
    fi

    if [ -z "$ccloud_cluster_list" ]
    then
      ccloud_cluster_list=$(mktemp)
      confluent kafka cluster list --output json > "$ccloud_cluster_list"
    fi
    is_current=$(jq -r --arg name "$CLUSTER_NAME" 'any(.[]; .is_current == true and .name == $name)' "$ccloud_cluster_list" 2>/dev/null || echo false)
    rm -f "$ccloud_cluster_list"

    if [ "$is_current" == "true" ]
    then
      if [ -f $DELTA_CONFIGS_ENV ]
      then
        source $DELTA_CONFIGS_ENV
        log "🌱 cluster $CLUSTER_NAME is ready to be used!"

        if [[ ! -n "$connect_migration_utility" ]]
        then
          # trick
          playground state set run.environment "ccloud"
        fi
        return
      else
        logwarn "$DELTA_CONFIGS_ENV has not been generated, doing it now..."
      fi
    fi
  fi

  check_expected_ccloud_details "$expected_cloud" "$expected_region"

  if [ -z "$SCHEMA_REGISTRY_CREDS" ] && [ -n "$ENVIRONMENT" ] && [ -n "$CLUSTER_CREDS" ]
  then
    ccloud_reuse_known_schema_registry_creds || true
  fi
  local schema_registry_creds_given="$SCHEMA_REGISTRY_CREDS"

  ccloud::create_ccloud_stack false

  CCLOUD_CONFIG_FILE=/tmp/tmp.config
  export CCLOUD_CONFIG_FILE=$CCLOUD_CONFIG_FILE
  ccloud::validate_ccloud_config $CCLOUD_CONFIG_FILE || exit 1

  ccloud::generate_configs $CCLOUD_CONFIG_FILE

  if [ -f $DELTA_CONFIGS_ENV ]
  then
    source $DELTA_CONFIGS_ENV
  else
    logerror "❌ $DELTA_CONFIGS_ENV has not been generated"
    exit 1
  fi

  playground state set ccloud.ENVIRONMENT "$ENVIRONMENT"
  playground state set ccloud.CLUSTER_NAME "$CLUSTER_NAME"
  playground state set ccloud.CLUSTER_CLOUD "$CLUSTER_CLOUD"
  playground state set ccloud.CLUSTER_REGION "$CLUSTER_REGION"
  playground state set ccloud.CLUSTER_CREDS "$CLUSTER_CREDS"
  playground state set ccloud.SCHEMA_REGISTRY_CREDS "$SCHEMA_REGISTRY_CREDS"

  ccloud_save_cluster_configs_cache

  if [ -z "$schema_registry_creds_given" ] && [ "$SCHEMA_REGISTRY_CREDS_CREATED_FOR_USER" == "1" ] && [ -z "$GITHUB_RUN_NUMBER" ]
  then
    log "🔑 created the Schema Registry API key ${SCHEMA_REGISTRY_CREDS%%:*} of environment $ENVIRONMENT, owned by you (no service account)"
    if [ "$SCHEMA_REGISTRY_CREDS_REFUSED" == "1" ]
    then
      # the secrets profile keeps the key of the usual environment: don't suggest overwriting it
      log "🎓 to reuse it with ENVIRONMENT=$ENVIRONMENT, export it with it: SCHEMA_REGISTRY_CREDS=${SCHEMA_REGISTRY_CREDS%%:*}:<secret> (also in .ccloud/env.delta). The other clusters of $ENVIRONMENT already reuse it from the cache"
    else
      log "🎓 to reuse it on every machine and cluster of this environment, store it: playground secrets set SCHEMA_REGISTRY_CREDS (value: ${SCHEMA_REGISTRY_CREDS%%:*}:<secret>, also in .ccloud/env.delta)"
    fi
  fi

  if [[ ! -n "$connect_migration_utility" ]]
  then
	# trick
	playground state set run.environment "ccloud"
  fi
}

# Flink compute pool for the ccloud/flink-* examples, in the environment, cloud and region of the cluster of
# bootstrap_ccloud_environment: FLINK_COMPUTE_POOL when set, else an existing provisioned pool of the region, else a
# new one (kdp-flink-<cloud>-<region>, --max-cfu ${FLINK_MAX_CFU:-10}). An idle pool costs nothing (billed per CFU
# minute used), so it is kept. Stored in playground.ini (ccloud.FLINK_COMPUTE_POOL) for 'playground flink'.
function bootstrap_ccloud_flink_compute_pool () {
  local cloud region pool pools i status
  cloud=$(echo "$CLUSTER_CLOUD" | tr '[:upper:]' '[:lower:]')
  region="$CLUSTER_REGION"
  pool="$FLINK_COMPUTE_POOL"

  pools=$(confluent flink compute-pool list --environment "$ENVIRONMENT" -o json)
  if [ -n "$pool" ]
  then
    if ! echo "$pools" | jq -e --arg id "$pool" 'any(.[]; .id == $id)' > /dev/null
    then
      logerror "❌ FLINK_COMPUTE_POOL=$pool is not a compute pool of environment $ENVIRONMENT"
      exit 1
    fi
    log "🧮 FLINK_COMPUTE_POOL is set with $pool"
  else
    pool=$(echo "$pools" | jq -r --arg cloud "$cloud" --arg region "$region" \
      '[.[] | select((.cloud | ascii_downcase) == $cloud and .region == $region and .status != "DELETING")] | sort_by(.status != "PROVISIONED") | .[0].id // empty')
    if [ -n "$pool" ]
    then
      log "🧮 Using Flink compute pool $pool of environment $ENVIRONMENT ($cloud $region)"
    else
      log "🧮 Creating Flink compute pool kdp-flink-$cloud-$region in environment $ENVIRONMENT ($cloud $region)"
      pool=$(confluent flink compute-pool create "kdp-flink-$cloud-$region" --cloud "$cloud" --region "$region" --max-cfu "${FLINK_MAX_CFU:-10}" --environment "$ENVIRONMENT" -o json | jq -r '.id // empty')
      if [ -z "$pool" ]
      then
        logerror "❌ could not create the Flink compute pool"
        exit 1
      fi
    fi
  fi

  for i in {1..60}
  do
    status=$(confluent flink compute-pool describe "$pool" --environment "$ENVIRONMENT" -o json 2>/dev/null | jq -r '.status // empty')
    if [ "$status" == "PROVISIONED" ]
    then
      break
    fi
    log "⏳ compute pool $pool is $status, waiting for PROVISIONED"
    sleep 10
  done
  if [ "$status" != "PROVISIONED" ]
  then
    logerror "❌ compute pool $pool is $status after 10 minutes"
    exit 1
  fi
  export FLINK_COMPUTE_POOL="$pool"
  playground state set ccloud.FLINK_COMPUTE_POOL "$pool"
}

# delete the Flink API key that 'playground flink sql' created to read query results (kept in the playground secrets
# store). The CI calls it at the end of the ccloud/flink-* examples: its secrets store does not survive the job
# example scripts only source utils_function.sh, not the secrets library: load it from the folder of this file.
# Not from DIR_UTILS, which bootstrap_ccloud_environment and get_kafka_docker_playground_dir point to this folder
# (scripts/cli/src/lib) instead of scripts/, so a lookup after them found nothing and was silently skipped
function source_secrets_library () {
  local lib
  type load_secrets_env_vars > /dev/null 2>&1 && return 0
  lib="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )/secrets_function.sh"
  if [ -f "$lib" ]
  then
    source "$lib"
  fi
}

# a UTC date $1 days from today (YYYY-MM-DD), with GNU or BSD date
function ccloud_utc_date_in_days () {
  date -u -d "+$1 day" +%F 2> /dev/null || date -u -v+"$1"d +%F
}

# flags of confluent api-key create for an expiration $1 days from today (UTC, the key stays valid until 23:59:59 UTC of
# that day), 1 by default: a key the run deletes itself, the expiration is a safety net when the cleanup does not run
# (crash, timeout, kill). 0: no expiration. Needs Confluent CLI 4.85.0 or later, which the entry points require
# (check_confluent_version "$CONFLUENT_CLI_MIN_VERSION"): when called with an older one anyway, nothing is printed
# and the key does not expire. Unquoted on purpose: confluent api-key create --resource global $(ccloud_api_key_expires_at_flags) ...
function ccloud_api_key_expires_at_flags () {
  local days="${1:-1}"
  [ "$days" == "0" ] && return 0
  if confluent api-key create --help 2>&1 | grep -q -- "--expires-at"
  then
    echo "--expires-at $(ccloud_utc_date_in_days "$days")"
  elif [ "$days" == "1" ]
  then
    logwarn "⏳ Confluent CLI older than 4.85.0 (no api-key create --expires-at): the API key does not expire, the cleanup deletes it" >&2
  fi
}

# lifetime in days of the API keys that the playground stores and reuses (CLUSTER_CREDS, SCHEMA_REGISTRY_CREDS, the
# Flink API key, playground account ccloud setup): playground config ccloud-api-key-expiration-days, 60 by default, 0 for
# no expiration. They are replaced automatically CCLOUD_API_KEY_RENEW_DAYS days before they expire: 31, just before
# Confluent Cloud emails their owner about every key that expires within 30 days ("API keys nearing expiration"). At
# least CCLOUD_API_KEY_MIN_LIFETIME_DAYS days, so that a new key is not already due for renewal
CCLOUD_API_KEY_RENEW_DAYS=31
CCLOUD_API_KEY_MIN_LIFETIME_DAYS=38
function ccloud_api_key_lifetime_days () {
  local days
  days=$(playground config get ccloud-api-key-expiration-days 2> /dev/null)
  if ! [[ "$days" =~ ^[0-9]+$ ]]
  then
    days=60
  elif [ "$days" -ne 0 ] && [ "$days" -lt "$CCLOUD_API_KEY_MIN_LIFETIME_DAYS" ]
  then
    # set before the minimum was raised
    days=$CCLOUD_API_KEY_MIN_LIFETIME_DAYS
  fi
  echo "$days"
}

# expiration date of an API key (YYYY-MM-DD), "never", or nothing when it is unknown (Confluent CLI older than 4.85.0,
# key of another organization). Kept in playground.ini (ccloud.api_key_expires_at_<key>): one describe per key
function ccloud_api_key_expires_at () {
  local key="$1" value
  [ -n "$key" ] || return 0
  value=$(playground state get "ccloud.api_key_expires_at_$key" 2> /dev/null)
  if [ -z "$value" ]
  then
    confluent api-key create --help 2>&1 | grep -q -- "--expires-at" || return 0
    value=$(confluent api-key describe "$key" -o json 2> /dev/null | jq -r '(if type == "array" then .[0] else . end) | if .key == null then empty else (.expires_at // "never") end' 2> /dev/null || true)
    [ -n "$value" ] || return 0
    playground state set "ccloud.api_key_expires_at_$key" "$value"
  fi
  echo "$value"
}

# true when the API key $1 expires within CCLOUD_API_KEY_RENEW_DAYS days, or has expired
function ccloud_api_key_expiring () {
  local expires_at
  expires_at=$(ccloud_api_key_expires_at "$1")
  [[ "$expires_at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1
  [[ ! "$expires_at" > "$(ccloud_utc_date_in_days "$CCLOUD_API_KEY_RENEW_DAYS")" ]]
}

# a new API key like the key $1 (same resource and owner, same description), expiring in ccloud_api_key_lifetime_days
# days, in the environment $2 (default: ENVIRONMENT; none for a Cloud or Global key). Prints the JSON of confluent api-key
# create plus old_owner and old_resource, or {"error": "..."}: it holds a secret, keep it in a variable, never log it
function ccloud_create_api_key_like () {
  local key="$1" environment="${2:-$ENVIRONMENT}" info owner resource resource_type description resource_arg new_json
  info=$(confluent api-key describe "$key" -o json 2> /dev/null | jq -c 'if type == "array" then .[0] else . end' 2> /dev/null || true)
  owner=$(echo "$info" | jq -r '.owner // empty' 2> /dev/null || true)
  resource=$(echo "$info" | jq -r '.resource // empty' 2> /dev/null || true)
  resource_type=$(echo "$info" | jq -r '.resource_type // empty' 2> /dev/null || true)
  description=$(echo "$info" | jq -r '.description // empty' 2> /dev/null || true)
  case "$resource_type" in
    cloud|global) resource_arg="$resource_type"; environment="" ;;
    "") resource_arg="" ;;
    *) resource_arg="$resource" ;;
  esac
  if [ -z "$resource_arg" ]
  then
    echo "{\"error\": \"its resource could not be read (confluent api-key describe $key)\"}"
    return 0
  fi
  local owner_flags=()
  if [[ "$owner" == sa-* ]]
  then
    owner_flags=(--service-account "$owner")
  fi
  new_json=$(confluent api-key create --resource "$resource_arg" "${owner_flags[@]}" ${environment:+--environment "$environment"} $(ccloud_api_key_expires_at_flags "$(ccloud_api_key_lifetime_days)") --description "${description:-kafka-docker-playground (${USER})}" -o json 2> /dev/null || true)
  if [ -z "$(echo "$new_json" | jq -r '.api_key // empty' 2> /dev/null || true)" ] || [ -z "$(echo "$new_json" | jq -r '.api_secret // empty' 2> /dev/null || true)" ]
  then
    echo "{\"error\": \"a new key for $resource_arg could not be created\"}"
    return 0
  fi
  echo "$new_json" | jq -c --arg o "${owner:-you}" --arg r "$resource_arg" '. + {old_owner: $o, old_resource: $r}'
}

# $1: CLUSTER_CREDS or SCHEMA_REGISTRY_CREDS (key:secret). When its API key expires within CCLOUD_API_KEY_RENEW_DAYS days:
# a new key for the same resource and owner, expiring in ccloud_api_key_lifetime_days days, written where the playground
# keeps the old one (the secrets store, under every name holding it, or playground.ini when $2 is "state") and exported.
# The secrets store is written with playground secrets set, which also pushes the GitHub Actions secret when
# secrets.github-repo is set (CI uses the same keys). The old key is not deleted (an environment still running, or CI
# until then, may use it): it expires by itself. A key the playground does not keep (exported in the shell, a GitHub
# Actions secret on CI, which cannot update its own secrets) only gets a warning
function ccloud_renew_api_key_if_expiring () {
  # handles a secret: never traced, even when the run uses set -x (restored after)
  local xtrace_was_on=0 rc
  if [[ $- == *x* ]]
  then
    xtrace_was_on=1
    set +x
  fi
  ccloud_renew_api_key_if_expiring_untraced "$@"
  rc=$?
  if [ $xtrace_was_on -eq 1 ]
  then
    set -x
  fi
  return $rc
}

function ccloud_renew_api_key_if_expiring_untraced () {
  local var="$1" origin="$2" creds key expires_at owner resource new_json new_key new_secret new_creds name
  creds="${!var}"
  key="${creds%%:*}"
  [ -n "$key" ] && [ "$key" != "$creds" ] || return 0
  ccloud_api_key_expiring "$key" || return 0
  expires_at=$(ccloud_api_key_expires_at "$key")

  source_secrets_library
  local names=("$var")
  if [ "$var" == "CLUSTER_CREDS" ]
  then
    names+=(AWS_CLUSTER_CREDS GCP_CLUSTER_CREDS AZURE_CLUSTER_CREDS AWS_DATABRICKS_CLUSTER_CREDS)
  fi
  local stored=()
  if type secret_get_from_store > /dev/null 2>&1
  then
    for name in "${names[@]}"
    do
      if [ "$(secret_get_from_store "$name" 2> /dev/null)" == "$creds" ]
      then
        stored+=("$name")
      fi
    done
  fi
  if [ -n "$GITHUB_RUN_NUMBER" ] || { [ ${#stored[@]} -eq 0 ] && [ "$origin" != "state" ]; }
  then
    if [ -n "$GITHUB_RUN_NUMBER" ]
    then
      # CI cannot update its own secrets: a local run replaces the key in the secrets store and pushes it
      logwarn "⏳ the API key $key of $var expires at the end of $expires_at (UTC): run a ccloud example (or playground account ccloud setup) where it is kept in the secrets store with secrets.github-repo set, it is replaced there and pushed to the GitHub Actions secret"
    else
      logwarn "⏳ the API key $key of $var expires at the end of $expires_at (UTC), and it is not kept by the playground (exported in the shell): replace it"
    fi
    return 0
  fi

  new_json=$(ccloud_create_api_key_like "$key")
  new_key=$(echo "$new_json" | jq -r '.api_key // empty' 2> /dev/null || true)
  new_secret=$(echo "$new_json" | jq -r '.api_secret // empty' 2> /dev/null || true)
  owner=$(echo "$new_json" | jq -r '.old_owner // empty' 2> /dev/null || true)
  resource=$(echo "$new_json" | jq -r '.old_resource // empty' 2> /dev/null || true)
  if [ -z "$new_key" ] || [ -z "$new_secret" ]
  then
    logwarn "⏳ the API key $key of $var expires at the end of $expires_at (UTC), and $(echo "$new_json" | jq -r '.error // "a new key could not be created"' 2> /dev/null || true): replace it"
    return 0
  fi
  new_creds="$new_key:$new_secret"
  local out stored_ok=()
  for name in "${stored[@]}"
  do
    # secret_store_value, not 'playground secrets set --value': the secret is never on a command line (ps). Then the
    # GitHub Actions secret, as playground secrets set does when secrets.github-repo is set: CI uses the same keys and
    # gets the new one before the old one expires. stdin may be the heredoc of an example: a 1Password CLI reading it
    # would fail. Outputs are printed with the secret masked, in case a backend error repeats it
    if ! out=$(secret_store_value "$name" "$new_creds" "" secret < /dev/null 2>&1)
    then
      logwarn "could not store the new API key $new_key in $name of the secrets store: ${out//"$new_secret"/<secret>}"
    else
      stored_ok+=("$name")
      out=$(secret_push_github_if_configured "$name" < /dev/null 2>&1)
      printf '%s\n' "${out//"$new_secret"/<secret>}" | grep -e "🐙" -e "⚠️" -e "👉" >&2 || true
    fi
    export "$name=$new_creds"
  done
  export "$var=$new_creds"
  playground state set "ccloud.$var" "$new_creds"
  playground state set "ccloud.api_key_expires_at_$new_key" "$(echo "$new_json" | jq -r '.expires_at // "never"')"
  log "🔑 the API key $key of $var expires at the end of $expires_at (UTC): replaced by $new_key (${owner:-you}, $resource), stored in ${stored_ok[*]:-playground.ini${stored[*]:+ only (not in the secrets store, see above)}}${stored_ok[*]:+ (secrets store, and GitHub Actions secrets when secrets.github-repo is set)}. The old key is not deleted, it expires by itself"
}

# API keys kept as two variables in the secrets store (key, secret), with what is needed to create a new one:
# <key variable> <secret variable> <environment: "auditlog" for the one of confluent audit-log describe, "-" for none>
CCLOUD_API_KEY_PAIRS=(
  "CONFLUENT_CLOUD_API_KEY CONFLUENT_CLOUD_API_SECRET -"
  "AUDIT_LOG_CLUSTER_API_KEY AUDIT_LOG_CLUSTER_API_SECRET auditlog"
)

# environment of a pair of CCLOUD_API_KEY_PAIRS, from its third field
function ccloud_api_key_pair_environment () {
  if [ "$1" == "auditlog" ]
  then
    confluent audit-log describe -o json 2> /dev/null | jq -r '.environment // empty' 2> /dev/null || true
  fi
}

# the pair $1 / $2 of the secrets store, when its key expires within CCLOUD_API_KEY_RENEW_DAYS days: a new key like it
# (ccloud_create_api_key_like, environment $3 of CCLOUD_API_KEY_PAIRS), stored and pushed to the GitHub Actions secrets
# like ccloud_renew_api_key_if_expiring, exported when the variables were. The old key is not deleted. Never traced
function ccloud_renew_api_key_pair_if_expiring () {
  local xtrace_was_on=0 rc
  if [[ $- == *x* ]]
  then
    xtrace_was_on=1
    set +x
  fi
  ccloud_renew_api_key_pair_if_expiring_untraced "$@"
  rc=$?
  if [ $xtrace_was_on -eq 1 ]
  then
    set -x
  fi
  return $rc
}

function ccloud_renew_api_key_pair_if_expiring_untraced () {
  local key_var="$1" secret_var="$2" env_kind="$3" key expires_at new_json new_key new_secret name value out failed=0
  source_secrets_library
  type secret_get_from_store > /dev/null 2>&1 || return 0
  key=$(secret_get_from_store "$key_var" 2> /dev/null || true)
  [ -n "$key" ] || return 0
  ccloud_api_key_expiring "$key" || return 0
  expires_at=$(ccloud_api_key_expires_at "$key")
  if [ -n "$GITHUB_RUN_NUMBER" ]
  then
    logwarn "⏳ the API key $key of $key_var expires at the end of $expires_at (UTC): run a ccloud example (or playground account ccloud setup) where it is kept in the secrets store with secrets.github-repo set, it is replaced there and pushed to the GitHub Actions secret"
    return 0
  fi
  new_json=$(ccloud_create_api_key_like "$key" "$(ccloud_api_key_pair_environment "$env_kind")")
  new_key=$(echo "$new_json" | jq -r '.api_key // empty' 2> /dev/null || true)
  new_secret=$(echo "$new_json" | jq -r '.api_secret // empty' 2> /dev/null || true)
  if [ -z "$new_key" ] || [ -z "$new_secret" ]
  then
    logwarn "⏳ the API key $key of $key_var expires at the end of $expires_at (UTC), and $(echo "$new_json" | jq -r '.error // "a new key could not be created"' 2> /dev/null || true): replace it"
    return 0
  fi
  for name in "$key_var" "$secret_var"
  do
    value="$new_key"
    if [ "$name" == "$secret_var" ]
    then
      value="$new_secret"
    fi
    # no secret on a command line, outputs masked (see ccloud_renew_api_key_if_expiring)
    if ! out=$(secret_store_value "$name" "$value" "" secret < /dev/null 2>&1)
    then
      failed=1
      logwarn "could not store $name of the new API key $new_key in the secrets store: ${out//"$new_secret"/<secret>}"
    else
      out=$(secret_push_github_if_configured "$name" < /dev/null 2>&1)
      printf '%s\n' "${out//"$new_secret"/<secret>}" | grep -e "🐙" -e "⚠️" -e "👉" >&2 || true
    fi
    if [ -n "${!name:-}" ]
    then
      export "$name=$value"
    fi
  done
  playground state set "ccloud.api_key_expires_at_$new_key" "$(echo "$new_json" | jq -r '.expires_at // "never"' 2> /dev/null || true)"
  if [ $failed -eq 1 ]
  then
    logwarn "⏳ the API key $key of $key_var expires at the end of $expires_at (UTC): the new key $new_key could not be stored, replace it"
  else
    log "🔑 the API key $key of $key_var expires at the end of $expires_at (UTC): replaced by $new_key ($(echo "$new_json" | jq -r '"\(.old_owner), \(.old_resource)"' 2> /dev/null || true)), stored in $key_var and $secret_var (secrets store, and GitHub Actions secrets when secrets.github-repo is set). The old key is not deleted, it expires by itself"
  fi
}

# every pair of CCLOUD_API_KEY_PAIRS, at most once a day (reading them from the secrets store, 1Password for example,
# takes a few seconds): ccloud runs call it, the CCLOUD_API_KEY_RENEW_DAYS days leave plenty of runs
function ccloud_renew_api_key_pairs_daily () {
  local today pair
  today=$(date -u +%F)
  if [ "$(playground state get ccloud.api_key_pairs_checked 2> /dev/null)" == "$today" ]
  then
    return 0
  fi
  for pair in "${CCLOUD_API_KEY_PAIRS[@]}"
  do
    # shellcheck disable=SC2086
    ccloud_renew_api_key_pair_if_expiring $pair
  done
  playground state set ccloud.api_key_pairs_checked "$today"
}

function create_ccloud_connector() {
  file=$1

  log "🛠️ Creating connector from $file"
  confluent connect cluster create --config-file $file
  if [[ $? != 0 ]]
  then
    logerror "Exit status was not 0 while creating connector from $file.  Please troubleshoot and try again"
  fi

  return 0
}

function validate_ccloud_connector_up() {
  connector="$1"
  if [ -f "/tmp/config-$connector.terraform" ]
  then
    # deployed with 'create-or-update --terraform': terraform owns it, never re-applied through the REST API, and a
    # terraform apply on every retry (each 5 seconds) is too slow: only poll the status below
    echo "⏳"
    set +e
  elif [ -f "/tmp/config-$connector" ]
  then
    set +e
    PG_SKIP_ERROR_RECOMMENDATIONS=1 playground connector create-or-update --connector "$connector" --no-clipboard --no-wait < "/tmp/config-$connector" > /tmp/output.log 2>&1
    if [ $? -ne 0 ]
    then
      echo "💀"
    else
      echo "🔁"
      cat /tmp/output.log | grep "$connector" | grep -v "\"name\"" | grep -v "ℹ️" | grep -v "playground connector create-or-update"
    fi
  else
    echo "❌"
  fi
  set -e

  connector_status=$(confluent connect cluster list -o json 2>/dev/null | jq -r 'map(select(.name == "'"$connector"'")) | .[0].status // empty' 2>/dev/null)
  if [ "$connector_status" == "RUNNING" ]
  then
    return 0
  fi

  if [ "$connector_status" == "FAILED" ]
  then
    # re-applying an identical config does not restart a failed connector or task, so a transient
    # failure at startup (e.g. 401 API_KEY_NOT_FOUND from Schema Registry right after provisioning)
    # would stay FAILED until the end of the wait: restart it explicitly
    set +e
    echo "🔄 connector $connector is FAILED, restarting it"
    playground connector restart --connector "$connector" > /dev/null 2>&1
    connector_id=$(get_ccloud_connector_lcc "$connector")
    for task_id in $(confluent connect cluster describe "$connector_id" -o json 2>/dev/null | jq -r '.tasks[]? | select(.state == "FAILED") | .task_id' 2>/dev/null)
    do
      echo "🔄 task $task_id of connector $connector is FAILED, restarting it"
      playground connector restart --connector "$connector" --task-id "$task_id" > /dev/null 2>&1
    done
    set -e
  fi

  return 1
}

function get_ccloud_connector_lcc() {
  confluent connect cluster list -o json | jq -r -e 'map(select(.name == "'"$1"'")) | .[].id'
}

function ccloud::retry() {
    local -r -i max_wait="$1"; shift
    local -r cmd="$@"

    local -i sleep_interval=5
    local -i curr_wait=0

    until $cmd
    do
        if (( curr_wait >= max_wait ))
        then
            echo "ERROR: Failed after $curr_wait seconds. Please troubleshoot and run again."
            return 1
        else
            curr_wait=$((curr_wait+sleep_interval))
            sleep $sleep_interval
        fi
    done
}

function wait_for_ccloud_connector_up() {
  connectorName=$1
  maxWait=$2

  connectorId=$(get_ccloud_connector_lcc $connectorName)
  log "⏳ waiting up to $maxWait seconds for connector $connectorName ($connectorId) to be RUNNING"
  if ! ccloud::retry $maxWait validate_ccloud_connector_up $connectorName
  then
    logerror "❌ connector $connectorName ($connectorId) is not RUNNING after $maxWait seconds"
    set +e
    playground connector status --connector $connectorName
    set -e
    exit 1
  fi
  log "🟢 connector $connectorName ($connectorId) is RUNNING"

  if [ -z "$GITHUB_RUN_NUMBER" ]
  then
    automatically=$(playground config get open-ccloud-connector-in-browser.automatically)
    if [ "$automatically" == "" ]
    then
        playground config set open-ccloud-connector-in-browser.automatically true
    fi

    browser=$(playground config get open-ccloud-connector-in-browser.browser)
    if [ "$browser" == "" ]
    then
        playground config set open-ccloud-connector-in-browser.browser ""
    fi

    if [ "$automatically" == "true" ] || [ "$automatically" == "" ]
    then
      if [ "$browser" != "" ]
      then
        log "🤖 automatically (disable with 'playground config open-ccloud-connector-in-browser automatically false') open fully managed connector $connectorName in browser $browser (you can change browser with 'playground config open-ccloud-connector-in-browser browser <browser>')"
        playground connector open-ccloud-connector-in-browser --connector $connectorName --browser $browser
      else
        log "🤖 automatically (disable with 'playground config open-ccloud-connector-in-browser automatically false') open fully managed connector $connectorName in default browser (you can set browser with 'playground config open-ccloud-connector-in-browser browser <browser>')"
        playground connector open-ccloud-connector-in-browser --connector $connectorName
      fi
    fi
  fi

  return 0
}


function delete_ccloud_connector() {
  connectorName=$1
  connectorId=$(get_ccloud_connector_lcc $connectorName)

  log "Deleting connector $connectorName ($connectorId)"
  confluent connect cluster delete $connectorId --force
  return 0
}

# arguments of a benchmark-load.bash script, called by 'playground connector benchmark':
# --records <n> --mode preload|stream --shape bulk|small-txn|update --record-size <bytes> [--check]
# sets BENCHMARK_LOAD_RECORDS, BENCHMARK_LOAD_MODE, BENCHMARK_LOAD_SHAPE, BENCHMARK_LOAD_RECORD_SIZE, and
# BENCHMARK_LOAD_CHECK with --check: the load helpers then only validate the combination, before the connector is paused
function benchmark_load_args () {
  BENCHMARK_LOAD_RECORDS=100000
  BENCHMARK_LOAD_MODE="preload"
  BENCHMARK_LOAD_SHAPE="bulk"
  BENCHMARK_LOAD_RECORD_SIZE=0
  BENCHMARK_LOAD_CHECK=""
  while [ $# -gt 0 ]
  do
    case "$1" in
      --check) BENCHMARK_LOAD_CHECK=1; shift ;;
      --records) BENCHMARK_LOAD_RECORDS="$2"; shift 2 ;;
      --mode) BENCHMARK_LOAD_MODE="$2"; shift 2 ;;
      --shape) BENCHMARK_LOAD_SHAPE="$2"; shift 2 ;;
      --record-size) BENCHMARK_LOAD_RECORD_SIZE="$2"; shift 2 ;;
      *) logerror "❌ unknown benchmark-load argument $1"; return 1 ;;
    esac
  done
}

# sqlplus connection of an oracle example script (the user, cdb or pdb of the variant that was run), for benchmark_sql_load:
# the first 'sqlplus <user>/<password>@...' that is not sys or the xstream admin, unescaped like the double quotes of the script do,
# or else the first 'playground db sql --user <user> --password <password> [--database <service>]' that is not one of them
function benchmark_oracle_client_from_example () {
  local test_file="$1" client="" line user password service
  if [ -f "$test_file" ]
  then
    client=$(grep -o -E 'sqlplus [^ "]+/[^ "]+@[^ "]+' "$test_file" | grep -v -i -E 'sqlplus (sys|system|[^ ]*cfltadmin)/' | head -1 | sed 's/\\\\/\\/g')
    if [ -z "$client" ]
    then
      line=$(grep -E 'playground db sql .*--user [^ ]+ .*--password [^ ]+' "$test_file" | grep -v -i -E -- '--user (sys|system|[^ ]*cfltadmin) ' | head -1)
      if [ -n "$line" ]
      then
        user=$(sed -E 's/.*--user ([^ ]+).*/\1/' <<< "$line")
        password=$(sed -E 's/.*--password ([^ ]+).*/\1/' <<< "$line")
        service=ORCLCDB
        if [[ "$line" == *"--database "* ]]
        then
          service=$(sed -E 's/.*--database ([^ ]+).*/\1/' <<< "$line")
        fi
        # the # of c## users are escaped, like in the default below
        client="sqlplus ${user//#/\\#}/${password}@//localhost:1521/${service}"
      fi
    fi
  fi
  echo "${client:-sqlplus C\#\#MYUSER/mypassword@//localhost:1521/ORCLCDB}"
}

# load for 'playground connector benchmark' on the CUSTOMERS table used by sql-datagen
# (first_name, last_name, email, gender, club_status, comments), created if it does not exist; with sqlserver, the
# dbo.customers table of the examples (first_name, last_name, email), which has cdc enabled for debezium:
#   benchmark_sql_load <postgres|mysql|mariadb|oracle|sqlserver|custom> <container> "<sql client reading stdin>" <records> <bulk|small-txn|update> [preload|stream]
# custom: the statements of a table of the example, set by the load script for <records> rows: BENCHMARK_SQL_TABLE (for
# the logs), BENCHMARK_SQL_CREATE (optional), BENCHMARK_SQL_BULK, BENCHMARK_SQL_SMALL_TXN, BENCHMARK_SQL_UPDATE,
# BENCHMARK_SQL_DELETE (a shape without statement is refused), BENCHMARK_SQL_COUNT and BENCHMARK_SQL_COUNT_FLAGS
# (row count, for update and delete), BENCHMARK_SQL_LATENCY_FIELD (optional: the column holding the time of the change)
# - bulk: one transaction inserting <records> rows
# - small-txn: <records> transactions of one row
# - update: updates <records> existing rows (run a bulk load first)
# - delete: deletes <records> existing rows, the ones with the lowest ids (drain only; plus one tombstone per row for
#   debezium / xstream with tombstones.on.delete, oracle cdc with emit.tombstone.on.delete)
# - stream mode: repeats batches of <records> rows of the shape until killed
# prints BENCHMARK_LATENCY_FIELD=<column>, the column holding the time of the change (create_ts, update_ts with --shape
# update), for the end-to-end latency of the benchmark in steady mode (not for sqlserver, whose dbo.customers has none)
# prints BENCHMARK_RECORDS=<n>, the number of records the connector should write, so that the benchmark waits for them:
# changes x BENCHMARK_RECORDS_PER_CHANGE (default 1) + transactions x BENCHMARK_RECORDS_PER_TRANSACTION (default 0),
# e.g. 2 and 1 for oracle cdc with a redo log topic, which gets the row change and the commit.
# In stream mode, repeats batches until the file $BENCHMARK_STOP_FILE exists, and prints BENCHMARK_BATCH=<records>
# <epoch seconds> after each batch, so that the benchmark knows the rate of the load.
function benchmark_sql_load () {
  local dialect="$1" container="$2" client="$3" records="$4" shape="$5" mode="${6:-preload}"
  local create_table insert_bulk insert_small_txn update count_flags count_sql="SELECT COUNT(*) FROM CUSTOMERS;" client_for_count="$client"
  local table="CUSTOMERS" latency_field="create_ts"
  [ "$shape" == "update" ] && latency_field="update_ts"
  case "$dialect" in
    custom)
      table="${BENCHMARK_SQL_TABLE:-the table}"
      create_table="$BENCHMARK_SQL_CREATE"
      insert_bulk="$BENCHMARK_SQL_BULK"
      insert_small_txn="$BENCHMARK_SQL_SMALL_TXN"
      update="$BENCHMARK_SQL_UPDATE"
      delete="$BENCHMARK_SQL_DELETE"
      count_sql="$BENCHMARK_SQL_COUNT"
      count_flags="$BENCHMARK_SQL_COUNT_FLAGS"
      latency_field="$BENCHMARK_SQL_LATENCY_FIELD"
      local shape_sql
      case "$shape" in
        bulk) shape_sql="$insert_bulk" ;;
        small-txn) shape_sql="$insert_small_txn" ;;
        update) shape_sql="$update" ;;
        delete) shape_sql="$delete" ;;
      esac
      if [ -z "$shape_sql" ]
      then
        logerror "❌ --shape $shape is not supported by the load of this example ($table)"
        return 1
      fi
    ;;
    postgres)
      create_table="CREATE TABLE IF NOT EXISTS CUSTOMERS (id SERIAL PRIMARY KEY, first_name VARCHAR(50), last_name VARCHAR(50), email VARCHAR(50), gender VARCHAR(50), club_status VARCHAR(20), comments VARCHAR(90), create_ts timestamp DEFAULT CURRENT_TIMESTAMP, update_ts timestamp DEFAULT CURRENT_TIMESTAMP);"
      insert_bulk="INSERT INTO CUSTOMERS (first_name, last_name, email, gender, club_status, comments) SELECT 'first' || i, 'last' || i, 'user' || i || '@example.com', CASE WHEN i % 2 = 0 THEN 'Female' ELSE 'Male' END, (ARRAY['bronze','silver','gold','platinum'])[1 + i % 4], 'benchmark row ' || i FROM generate_series(1, $records) AS i;"
      insert_small_txn="DO \$\$ BEGIN FOR i IN 1..$records LOOP INSERT INTO CUSTOMERS (first_name, last_name, email, gender, club_status, comments) VALUES ('first' || i, 'last' || i, 'user' || i || '@example.com', CASE WHEN i % 2 = 0 THEN 'Female' ELSE 'Male' END, (ARRAY['bronze','silver','gold','platinum'])[1 + i % 4], 'benchmark row ' || i); COMMIT; END LOOP; END \$\$;"
      update="UPDATE CUSTOMERS SET comments = 'benchmark update ' || id || ' ' || floor(random() * 1000000), update_ts = CURRENT_TIMESTAMP WHERE id IN (SELECT id FROM CUSTOMERS ORDER BY id LIMIT $records);"
      delete="DELETE FROM CUSTOMERS WHERE id IN (SELECT id FROM CUSTOMERS ORDER BY id LIMIT $records);"
      count_flags="-t -A"
    ;;
    mysql|mariadb)
      # the recursive cte of the bulk load is limited to 1000 levels by default, a setting named differently in mariadb
      local recursion_limit="SET SESSION cte_max_recursion_depth = $((records + 1));"
      [ "$dialect" == "mariadb" ] && recursion_limit="SET SESSION max_recursive_iterations = $((records + 1));"
      create_table="CREATE TABLE IF NOT EXISTS CUSTOMERS (id INT NOT NULL AUTO_INCREMENT PRIMARY KEY, first_name VARCHAR(50), last_name VARCHAR(50), email VARCHAR(50), gender VARCHAR(50), club_status VARCHAR(20), comments VARCHAR(90), create_ts TIMESTAMP(3) DEFAULT CURRENT_TIMESTAMP(3), update_ts TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3));"
      insert_bulk="$recursion_limit INSERT INTO CUSTOMERS (first_name, last_name, email, gender, club_status, comments) WITH RECURSIVE seq (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM seq WHERE i < $records) SELECT CONCAT('first', i), CONCAT('last', i), CONCAT('user', i, '@example.com'), IF(i % 2 = 0, 'Female', 'Male'), ELT(1 + i % 4, 'bronze', 'silver', 'gold', 'platinum'), CONCAT('benchmark row ', i) FROM seq;"
      # a procedure name of its own: parallel sessions (--sessions, --enable-sql-datagen) would drop each other's
      local procedure="benchmark_small_txn_$$_$RANDOM"
      insert_small_txn="DROP PROCEDURE IF EXISTS $procedure;
DELIMITER //
CREATE PROCEDURE $procedure(IN n INT) BEGIN DECLARE i INT DEFAULT 1; WHILE i <= n DO INSERT INTO CUSTOMERS (first_name, last_name, email, gender, club_status, comments) VALUES (CONCAT('first', i), CONCAT('last', i), CONCAT('user', i, '@example.com'), IF(i % 2 = 0, 'Female', 'Male'), ELT(1 + i % 4, 'bronze', 'silver', 'gold', 'platinum'), CONCAT('benchmark row ', i)); COMMIT; SET i = i + 1; END WHILE; END //
DELIMITER ;
CALL $procedure($records);
DROP PROCEDURE $procedure;"
      update="UPDATE CUSTOMERS SET comments = CONCAT('benchmark update ', id, ' ', FLOOR(RAND() * 1000000)) ORDER BY id LIMIT $records;"
      delete="DELETE FROM CUSTOMERS ORDER BY id LIMIT $records;"
      count_flags="-N -s"
    ;;
    oracle)
      # no CREATE TABLE IF NOT EXISTS before 23c: ignore ORA-00955 (name already used)
      create_table="BEGIN
  EXECUTE IMMEDIATE 'CREATE TABLE CUSTOMERS (id NUMBER(10) GENERATED BY DEFAULT ON NULL AS IDENTITY NOT NULL PRIMARY KEY, first_name VARCHAR(50), last_name VARCHAR(50), email VARCHAR(50), gender VARCHAR(50), club_status VARCHAR(20), comments VARCHAR(90), create_ts timestamp DEFAULT CURRENT_TIMESTAMP, update_ts timestamp)';
EXCEPTION WHEN OTHERS THEN IF SQLCODE != -955 THEN RAISE; END IF;
END;
/"
      insert_bulk="INSERT INTO CUSTOMERS (first_name, last_name, email, gender, club_status, comments) SELECT 'first' || LEVEL, 'last' || LEVEL, 'user' || LEVEL || '@example.com', DECODE(MOD(LEVEL, 2), 0, 'Female', 'Male'), DECODE(MOD(LEVEL, 4), 0, 'bronze', 1, 'silver', 2, 'gold', 'platinum'), 'benchmark row ' || LEVEL FROM dual CONNECT BY LEVEL <= $records;
COMMIT;"
      insert_small_txn="BEGIN
  FOR i IN 1..$records LOOP
    INSERT INTO CUSTOMERS (first_name, last_name, email, gender, club_status, comments) VALUES ('first' || i, 'last' || i, 'user' || i || '@example.com', DECODE(MOD(i, 2), 0, 'Female', 'Male'), DECODE(MOD(i, 4), 0, 'bronze', 1, 'silver', 2, 'gold', 'platinum'), 'benchmark row ' || i);
    COMMIT;
  END LOOP;
END;
/"
      update="UPDATE CUSTOMERS SET comments = 'benchmark update ' || id || ' ' || TRUNC(DBMS_RANDOM.VALUE(0, 1000000)), update_ts = CURRENT_TIMESTAMP WHERE id IN (SELECT id FROM (SELECT id FROM CUSTOMERS ORDER BY id) WHERE ROWNUM <= $records);
COMMIT;"
      delete="DELETE FROM CUSTOMERS WHERE id IN (SELECT id FROM (SELECT id FROM CUSTOMERS ORDER BY id) WHERE ROWNUM <= $records);
COMMIT;"
      # sqlplus takes no output flag after the connect string: silent mode (no prompt on the result line) and the output format in the sql
      count_flags=""
      client_for_count="${client/sqlplus /sqlplus -s }"
      count_sql="SET HEADING OFF FEEDBACK OFF PAGESIZE 0
SELECT COUNT(*) FROM CUSTOMERS;"
    ;;
    sqlserver)
      # the examples create dbo.customers with cdc enabled (debezium needs it): only create it when it is missing
      create_table="IF OBJECT_ID('dbo.customers', 'U') IS NULL CREATE TABLE dbo.customers (id INT IDENTITY(1,1) NOT NULL PRIMARY KEY, first_name VARCHAR(255) NOT NULL, last_name VARCHAR(255) NOT NULL, email VARCHAR(255) NOT NULL);
GO"
      insert_bulk="SET NOCOUNT ON;
WITH seq AS (SELECT TOP ($records) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS i FROM sys.all_objects a CROSS JOIN sys.all_objects b CROSS JOIN sys.all_objects c)
INSERT INTO dbo.customers (first_name, last_name, email) SELECT CONCAT('first', i), CONCAT('last', i), CONCAT('user', i, '@example.com') FROM seq;
GO"
      insert_small_txn="SET NOCOUNT ON;
DECLARE @i INT = 1;
WHILE @i <= $records
BEGIN
  INSERT INTO dbo.customers (first_name, last_name, email) VALUES (CONCAT('first', @i), CONCAT('last', @i), CONCAT('user', @i, '@example.com'));
  SET @i = @i + 1;
END
GO"
      update="SET NOCOUNT ON;
UPDATE c SET email = CONCAT('update', c.id, '-', ABS(CHECKSUM(NEWID())) % 1000000, '@example.com') FROM (SELECT TOP ($records) * FROM dbo.customers ORDER BY id) c;
GO"
      delete="SET NOCOUNT ON;
WITH c AS (SELECT TOP ($records) * FROM dbo.customers ORDER BY id) DELETE FROM c;
GO"
      count_flags="-h -1"
      latency_field=""
      count_sql="SET NOCOUNT ON;
SELECT COUNT(*) FROM dbo.customers;
GO"
    ;;
    *)
      logerror "❌ benchmark_sql_load: unsupported dialect $dialect (postgres, mysql, mariadb, oracle, sqlserver, custom)"
      return 1
    ;;
  esac

  # a jdbc source in incrementing mode only captures new rows: updates would never arrive
  if [ "$shape" == "update" ] && [ -f "$BENCHMARK_CONNECTOR_CONFIG" ] && [ "$(jq -r '.mode // empty' "$BENCHMARK_CONNECTOR_CONFIG")" == "incrementing" ]
  then
    logerror "❌ the connector uses \"mode\": \"incrementing\", which does not capture updates: use --shape bulk or small-txn"
    return 1
  fi
  local connector_class=""
  [ -f "$BENCHMARK_CONNECTOR_CONFIG" ] && connector_class=$(jq -r '."connector.class" // empty' "$BENCHMARK_CONNECTOR_CONFIG")
  if [ "$shape" == "delete" ]
  then
    # a jdbc source runs queries: a deleted row is simply not returned anymore (fully managed: short class names)
    if [[ "$connector_class" == *.JdbcSourceConnector ]] || [[ "$connector_class" =~ ^(MySqlSource|PostgresSource|OracleDatabaseSource|MicrosoftSqlServerSource|IbmDb2Source)$ ]]
    then
      logerror "❌ the JDBC source connector does not capture deletes: use --shape bulk, small-txn or update"
      return 1
    fi
    # a stream of deletes would empty the table, and then delete nothing
    if [ "$mode" == "stream" ]
    then
      logerror "❌ --shape delete is for a drain (it deletes rows that a previous run inserted): not with --mode steady"
      return 1
    fi
  fi
  if [ -n "$BENCHMARK_LOAD_CHECK" ]
  then
    return 0
  fi

  local sql
  case "$shape" in
    bulk) sql="$insert_bulk" ;;
    small-txn) sql="$insert_small_txn" ;;
    update) sql="$update" ;;
    delete) sql="$delete" ;;
    *) logerror "❌ benchmark_sql_load: unknown shape $shape (bulk, small-txn, update, delete)"; return 1 ;;
  esac

  if [ -n "$create_table" ]
  then
    echo "$create_table" | playground container exec --container "$container" --command "$client" > /dev/null
  fi
  local changes="$records"
  if [ "$shape" == "update" ] || [ "$shape" == "delete" ]
  then
    local rows
    rows=$(echo "$count_sql" | playground container exec --container "$container" --command "$client_for_count $count_flags" 2> /dev/null | grep -E '^\s*[0-9]+\s*$' | tail -1 | tr -d ' ')
    rows=${rows:-0}
    if [ "$rows" -lt "$records" ]
    then
      logwarn "⚠️ only $rows rows in $table, ${shape/%e/}ing $rows rows instead of $records (run a bulk load first)"
      changes="$rows"
    fi
  fi

  local transactions=1
  if [ "$shape" == "small-txn" ]
  then
    transactions="$changes"
  fi
  # a deleted row can also give a tombstone (null value, same key): debezium and xstream by default
  # (tombstones.on.delete), oracle cdc when emit.tombstone.on.delete is true
  local tombstones=0
  if [ "$shape" == "delete" ] && [ -f "$BENCHMARK_CONNECTOR_CONFIG" ]
  then
    case "$connector_class" in
      io.debezium.*|*.OracleXStreamSourceConnector|OracleXStreamSource|*CdcSourceV2|MariaDbCdcSource|MongoDbCdcSource)
        [ "$(jq -r '."tombstones.on.delete" // "true"' "$BENCHMARK_CONNECTOR_CONFIG")" == "true" ] && tombstones=1 ;;
      *.OracleCdcSourceConnector|OracleCdcSource)
        [ "$(jq -r '."emit.tombstone.on.delete" // "false"' "$BENCHMARK_CONNECTOR_CONFIG")" == "true" ] && tombstones=1 ;;
    esac
  fi
  local expected_records=$((changes * (${BENCHMARK_RECORDS_PER_CHANGE:-1} + tombstones) + transactions * ${BENCHMARK_RECORDS_PER_TRANSACTION:-0}))
  if [ -n "$latency_field" ] && [ "$shape" != "delete" ]
  then
    echo "BENCHMARK_LATENCY_FIELD=$latency_field"
  fi

  if [ "$mode" == "stream" ]
  then
    log "🌊 $shape load on $dialect $table, batches of $changes rows, until stopped"
    while [ ! -f "${BENCHMARK_STOP_FILE:-/nonexistent}" ]
    do
      echo "$sql" | playground container exec --container "$container" --command "$client" > /dev/null
      echo "BENCHMARK_BATCH=$expected_records $(date +%s)"
    done
    return 0
  fi

  log "📥 $shape load on $dialect $table: $changes rows"
  echo "$sql" | playground container exec --container "$container" --command "$client" > /dev/null
  echo "BENCHMARK_RECORDS=$expected_records"
}

# <n> text messages "benchmark message <i>", padded with spaces to <record size> bytes when it is set, one per line
function benchmark_messages () {
  local records="$1" record_size="${2:-0}" first="${3:-1}"
  awk -v n="$records" -v size="$record_size" -v first="$first" 'BEGIN {
    for (i = first; i < first + n; i++) {
      line = "benchmark message " i
      if (size > length(line)) line = sprintf("%-" size "s", line)
      print line
    }
  }'
}

# repeats "<command producing a batch of <records> records>" until the file $BENCHMARK_STOP_FILE exists, printing
# BENCHMARK_BATCH=<records> <epoch seconds> after each batch (stream mode of a benchmark-load.bash)
function benchmark_stream_batches () {
  local records="$1"
  shift
  log "🌊 batches of $records records, until stopped"
  while [ ! -f "${BENCHMARK_STOP_FILE:-/nonexistent}" ]
  do
    "$@"
    echo "BENCHMARK_BATCH=$records $(date +%s)"
  done
}

# load script of playground connector benchmark and --enable-sql-datagen for <test file>: BENCHMARK_LOAD_SCRIPT when it
# is set (a file name in the folder of the example, or an absolute path: several loads in one folder, e.g. one per
# reproduction model, named after its ticket), the benchmark-load.bash of the folder otherwise. Prints nothing when there
# is none, fails when BENCHMARK_LOAD_SCRIPT names a file that does not exist
function benchmark_load_script () {
  local test_file="$1" dir file
  dir=$(dirname "$test_file")
  if [ -n "$BENCHMARK_LOAD_SCRIPT" ]
  then
    file="$BENCHMARK_LOAD_SCRIPT"
    [[ "$file" != /* ]] && file="$dir/$file"
    if [ ! -f "$file" ]
    then
      logerror "❌ BENCHMARK_LOAD_SCRIPT=$BENCHMARK_LOAD_SCRIPT: $file does not exist" >&2
      return 1
    fi
    echo "$file"
  elif [ -f "$dir/benchmark-load.bash" ]
  then
    echo "$dir/benchmark-load.bash"
  fi
}

# playground run --enable-sql-datagen: runs the load of <test file> (benchmark_load_script) in stream mode, one row per
# transaction, in <sessions> parallel sessions, for <minutes> minutes, then stops them at the end of their batch. Same
# loads as playground connector benchmark (CUSTOMERS table of the example, or the load of a reproduction model).
#   sql_datagen_inject <test file> <minutes> <sessions>
function sql_datagen_inject () {
  local test_file="$1" minutes="$2" sessions="$3"
  local load_script work session pids="" end rows elapsed
  load_script=$(benchmark_load_script "$test_file") || return 1
  if [ -z "$load_script" ]
  then
    logerror "❌ --enable-sql-datagen: no benchmark-load.bash next to $test_file (or BENCHMARK_LOAD_SCRIPT)"
    logerror "   for a reproduction model, link the one of its example: ln -s ../../connect/<example>/benchmark-load.bash $(dirname "$test_file")/"
    return 1
  fi
  work=$(mktemp -d -t playground-sql-datagen.XXXXXX)
  export BENCHMARK_TEST_FILE="$test_file"
  export BENCHMARK_STOP_FILE="$work/stop"
  # rows per batch of each session: small enough to stop quickly at the end, large enough to keep the database busy
  local batch=100
  if ! bash "$load_script" --check --records "$batch" --mode stream --shape small-txn > "$work/check.log" 2>&1
  then
    tail -5 "$work/check.log"
    logerror "❌ --enable-sql-datagen: $load_script refused --shape small-txn --mode stream"
    return 1
  fi
  log "🌪️ injecting rows with $(basename "$load_script") for $minutes minute(s): $sessions session(s), one row per transaction"
  for ((session = 1; session <= sessions; session++))
  do
    bash "$load_script" --records "$batch" --mode stream --shape small-txn > "$work/session-$session.log" 2>&1 &
    pids="$pids $!"
  done
  end=$(( $(date +%s) + minutes * 60 ))
  local start
  start=$(date +%s)
  while [ "$(date +%s)" -lt "$end" ]
  do
    sleep 30
    rows=$(cat "$work"/session-*.log 2> /dev/null | awk -F'[= ]' '/^BENCHMARK_BATCH=/ { n += $2 } END { print n + 0 }')
    elapsed=$(( $(date +%s) - start ))
    log "🌪️ $rows rows inserted in ${elapsed}s ($(( rows / (elapsed > 0 ? elapsed : 1) )) rows/s)"
  done
  touch "$BENCHMARK_STOP_FILE"
  local pid
  for pid in $pids
  do
    wait "$pid" 2> /dev/null || true
  done
  rows=$(cat "$work"/session-*.log 2> /dev/null | awk -F'[= ]' '/^BENCHMARK_BATCH=/ { n += $2 } END { print n + 0 }')
  elapsed=$(( $(date +%s) - start ))
  log "🌪️ done: $rows rows inserted in ${elapsed}s by $sessions session(s)"
  if grep -l -E "ERROR|ORA-|error" "$work"/session-*.log > /dev/null 2>&1
  then
    logwarn "⚠️ some sessions reported errors, see $work"
  else
    rm -rf "$work"
  fi
}

# mongosh connection of a mongodb example script (tls options of the ssl variant), for benchmark_mongo_load:
# the first 'mongosh ...' command fed by a heredoc
function benchmark_mongo_client_from_example () {
  local test_file="$1" client=""
  if [ -f "$test_file" ]
  then
    client=$(grep -E 'container exec --container mongodb --command "mongosh[^"]*" *<<' "$test_file" | head -1 | sed -E 's/.*--command "(mongosh[^"]*)".*/\1/')
    if [ -z "$client" ]
    then
      # docker exec form of the fully managed examples
      client=$(grep -E 'docker exec -i mongodb mongosh[^<]*<<' "$test_file" | head -1 | sed -E 's/.*docker exec -i mongodb (mongosh[^<]*[^< ]) *<<.*/\1/')
    fi
  fi
  echo "${client:-mongosh}"
}

# load for 'playground connector benchmark' on a mongodb collection, with mongosh in the mongodb container:
#   benchmark_mongo_load <container> "<mongosh command reading stdin>" <database> <collection> <records> <bulk|small-txn|update> [preload|stream]
# - bulk: insertMany of <records> documents (in batches of 10000)
# - small-txn: <records> insertOne
# - update: updates <records> existing documents (run a bulk load first)
# the documents have the shape of an existing document of the collection (string fields numbered, integer _id
# continued, other fields copied), so that a connector inferring the schema of the documents
# (output.schema.infer.value) gets a compatible schema. Every change is one record of the connector (change stream).
# Prints BENCHMARK_RECORDS=<n>, or BENCHMARK_BATCH lines in stream mode (until $BENCHMARK_STOP_FILE exists)
function benchmark_mongo_load () {
  local container="$1" client="$2" database="$3" collection="$4" records="$5" shape="$6" mode="${7:-preload}"
  # document factory, from an existing document when there is one
  local factory="const coll = db.getCollection('$collection');
const sample = coll.findOne();
const intId = sample !== null && typeof sample._id === 'number';
let nextId = intId ? coll.find({}, { _id: 1 }).sort({ _id: -1 }).limit(1).toArray()[0]._id + 1 : 0;
function make(i) {
  if (sample === null) return { first_name: 'first' + i, last_name: 'last' + i, email: 'user' + i + '@example.com' };
  const doc = {};
  for (const [k, v] of Object.entries(sample)) {
    if (k === '_id') { if (intId) doc._id = nextId++; continue; }
    doc[k] = typeof v === 'string' ? k + ' ' + i : v;
  }
  return doc;
}
const textField = sample === null ? 'email' : (Object.keys(sample).find(k => k !== '_id' && typeof sample[k] === 'string') || 'benchmark');"
  local js
  case "$shape" in
    bulk)
      js="$factory
for (let b = 0; b < $records; b += 10000) { const docs = []; for (let i = b; i < Math.min(b + 10000, $records); i++) docs.push(make(i)); coll.insertMany(docs, { ordered: false }) }"
    ;;
    small-txn)
      js="$factory
for (let i = 0; i < $records; i++) coll.insertOne(make(i))"
    ;;
    update)
      js="$factory
const ids = coll.find({}, { _id: 1 }).limit($records).toArray().map(d => d._id);
for (let b = 0; b < ids.length; b += 10000) coll.updateMany({ _id: { \$in: ids.slice(b, b + 10000) } }, { \$set: { [textField]: textField + ' update ' + Math.random() } });
print('BENCHMARK_UPDATED=' + ids.length)"
    ;;
    *) logerror "❌ benchmark_mongo_load: unknown shape $shape (bulk, small-txn, update)"; return 1 ;;
  esac
  if [ -n "$BENCHMARK_LOAD_CHECK" ]
  then
    return 0
  fi
  run_js () {
    printf 'use %s\n%s\n' "$database" "$js" | playground container exec --container "$container" --command "$client --quiet" 2>/dev/null
  }
  if [ "$mode" == "stream" ]
  then
    benchmark_stream_batches "$records" run_js
    return 0
  fi
  log "📥 $shape load on mongodb $database.$collection: $records documents"
  local out changes="$records"
  out=$(run_js)
  if [ "$shape" == "update" ]
  then
    changes=$(echo "$out" | sed -n 's/.*BENCHMARK_UPDATED=\([0-9]*\).*/\1/p' | tail -1)
    changes=${changes:-0}
    if [ "$changes" -lt "$records" ]
    then
      logwarn "⚠️ only $changes documents in $database.$collection, updated $changes instead of $records (run a bulk load first)"
    fi
  fi
  echo "BENCHMARK_RECORDS=$changes"
}

# load for 'playground connector benchmark' on an mqtt topic, with mosquitto_pub -l (one message per line):
#   benchmark_mqtt_load <container> "<mosquitto_pub options: host, port, credentials, tls>" <mqtt topic> <qos> <records> <record size> [preload|stream]
# stream mode only: a paused mqtt source stays connected, so the messages published while it is paused go to its
# in-memory buffer (records.buffer.queue.size) or are dropped by the broker, and a drain would not measure mqtt
function benchmark_mqtt_load () {
  if [ "${BENCHMARK_LOAD_SHAPE:-bulk}" != "bulk" ]
  then
    logerror "❌ --shape ${BENCHMARK_LOAD_SHAPE} does not apply to mqtt messages: use the default --shape bulk"
    return 1
  fi
  local container="$1" options="$2" topic="$3" qos="$4" records="$5" record_size="${6:-0}" mode="${7:-preload}"
  if [ "$mode" != "stream" ]
  then
    logerror "❌ mqtt is publish/subscribe: a paused mqtt source stays subscribed, the messages published while it is paused go to its in-memory buffer (records.buffer.queue.size) or are dropped by the broker, so a drain would not measure mqtt. Use --mode steady"
    return 1
  fi
  if [ -n "$BENCHMARK_LOAD_CHECK" ]
  then
    return 0
  fi
  publish () {
    benchmark_messages "$records" "$record_size" | playground container exec --container "$container" --command "mosquitto_pub $options -t \"$topic\" -q $qos -l" --shell sh > /dev/null 2>&1
  }
  benchmark_stream_batches "$records" publish
}

# load for 'playground connector benchmark' on an ibm mq queue, with amqsput (one message per line):
#   benchmark_ibmmq_load <container> <queue manager> <queue> <records> <record size> [preload|stream]
# the max depth of the queue is raised first: DEV.QUEUE.1 holds 5000 messages by default
function benchmark_ibmmq_load () {
  if [ "${BENCHMARK_LOAD_SHAPE:-bulk}" != "bulk" ]
  then
    logerror "❌ --shape ${BENCHMARK_LOAD_SHAPE} does not apply to ibm mq messages: use the default --shape bulk"
    return 1
  fi
  local container="$1" queue_manager="$2" queue="$3" records="$4" record_size="${5:-0}" mode="${6:-preload}"
  if [ -n "$BENCHMARK_LOAD_CHECK" ]
  then
    return 0
  fi
  echo "ALTER QLOCAL($queue) MAXDEPTH(999999999)" | playground container exec --container "$container" --command "/opt/mqm/bin/runmqsc $queue_manager" > /dev/null
  put () {
    benchmark_messages "$records" "$record_size" | playground container exec --container "$container" --command "/opt/mqm/samp/bin/amqsput $queue $queue_manager" > /dev/null
  }
  if [ "$mode" == "stream" ]
  then
    benchmark_stream_batches "$records" put
    return 0
  fi
  log "📥 $records messages to ibm mq queue $queue"
  put
  echo "BENCHMARK_RECORDS=$records"
}

# value of <key> in the connector config, for a benchmark-load.bash: the connect rest api masks the passwords
# ("••••", "[hidden]", "****" for the ccloud connect api), so a masked value is taken from the connector config of the example script that was run
# ($BENCHMARK_TEST_FILE), when it is a literal there
function benchmark_connector_config_value () {
  local key="$1" value
  value=$(jq -r --arg k "$key" '.[$k] // empty' "$BENCHMARK_CONNECTOR_CONFIG" 2> /dev/null)
  if [[ "$value" == *"•"* ]] || [ "$value" == "[hidden]" ] || [[ "$value" =~ ^\*+$ ]]
  then
    value=""
    if [ -f "$BENCHMARK_TEST_FILE" ]
    then
      value=$(grep -o -E "\"${key//./\\.}\"[[:space:]]*:[[:space:]]*\"[^\"\$]*\"" "$BENCHMARK_TEST_FILE" | head -1 | sed -E 's/.*:[[:space:]]*"([^"]*)"$/\1/')
    fi
    if [ -z "$value" ]
    then
      logwarn "⚠️ $key is masked by the connect rest api and is not a literal in $(basename "$BENCHMARK_TEST_FILE")"
    fi
  fi
  echo "$value"
}

# common checks of the message loads: <shapes> is the list of supported shapes; a topic (publish/subscribe) can only be
# measured in stream mode, since a paused subscriber does not keep the backlog in the broker
function benchmark_check_messages_load () {
  local shapes="$1" destination_type="$2" mode="$3"
  local shape="${BENCHMARK_LOAD_SHAPE:-bulk}"
  if [[ " $shapes " != *" $shape "* ]]
  then
    logerror "❌ --shape $shape does not apply to this load: use one of $shapes"
    return 1
  fi
  if [[ "$destination_type" =~ ^[Tt][Oo][Pp][Ii][Cc]$ ]] && [ "$mode" != "stream" ]
  then
    logerror "❌ the destination is a topic (publish/subscribe): a paused subscriber does not keep the backlog in the broker, so a drain would not measure the connector. Use --mode steady"
    return 1
  fi
}

# load for 'playground connector benchmark' on an activemq destination, with BenchmarkJmsProducer run in the activemq
# container with the activemq-all jar of the broker (the 'activemq producer' tool never commits the messages sent after
# its last transaction batch, so its count is not exact):
#   benchmark_activemq_load <container> <user> <password> <queue|topic> <destination> <records> <record size> [preload|stream]
# --shape bulk: jms transactions of 1000 messages, --shape small-txn: one persistent send per message
function benchmark_activemq_load () {
  local container="$1" user="$2" password="$3" destination_type="$4" destination="$5" records="$6" record_size="${7:-0}" mode="${8:-preload}"
  benchmark_jms_load "$container" "/opt/activemq/*" org.apache.activemq.jndi.ActiveMQInitialContextFactory tcp://localhost:61616 "$user" "$password" ConnectionFactory "$destination_type" "$destination" "$records" "$record_size" "$mode"
}

# load for 'playground connector benchmark' on a rabbitmq queue, with the producer.py of the example (one connection):
#   benchmark_rabbitmq_load <producer container> <queue> <records> [preload|stream]
function benchmark_rabbitmq_load () {
  local container="$1" queue="$2" records="$3" mode="${4:-preload}"
  benchmark_check_messages_load "bulk" "queue" "$mode" || return 1
  [ -n "$BENCHMARK_LOAD_CHECK" ] && return 0
  send () {
    playground container exec --container "$container" --command "bash -c \"python /producer.py $queue $records\"" > /dev/null 2>&1
  }
  if [ "$mode" == "stream" ]
  then
    benchmark_stream_batches "$records" send
    return 0
  fi
  log "📥 $records messages to rabbitmq queue $queue"
  send
  echo "BENCHMARK_RECORDS=$records"
}

# load for 'playground connector benchmark' on a solace queue or topic, with the rest messaging port of the broker
# (curl, keep-alive and 16 parallel transfers). Each message gets a Solace-Message-ID: without it the jms message id is
# null, which the solace source connector rejects (required field "messageID"):
#   benchmark_solace_load <rest url, e.g. http://localhost:9000> <queue|topic> <destination> <records> <record size> [preload|stream]
function benchmark_solace_load () {
  local url="$1" destination_type="$2" destination="$3" records="$4" record_size="${5:-0}" mode="${6:-preload}"
  benchmark_check_messages_load "bulk" "$destination_type" "$mode" || return 1
  [ -n "$BENCHMARK_LOAD_CHECK" ] && return 0
  local path="Queue"
  [[ "$destination_type" =~ ^[Tt][Oo][Pp][Ii][Cc]$ ]] && path="TOPIC"
  send () {
    benchmark_messages "$records" "$record_size" | awk -v url="$url/$path/$destination" -v id="benchmark-$(date +%s)" '{ if (NR > 1) print "next"; printf "url = \"%s\"\ndata = \"%s\"\nheader = \"Content-Type: text/plain\"\nheader = \"Solace-Message-ID: %s-%d\"\noutput = /dev/null\n", url, $0, id, NR }' \
      | curl -s --fail-early --parallel --parallel-max 16 -K -
  }
  if [ "$mode" == "stream" ]
  then
    benchmark_stream_batches "$records" send
    return 0
  fi
  log "📥 $records messages to solace $(echo "$path" | tr "[:upper:]" "[:lower:]") $destination"
  send
  echo "BENCHMARK_RECORDS=$records"
}

# load for 'playground connector benchmark' on the http event collector of the splunk source connector (curl, 1000
# events per request), stream mode only: the connector receives the events itself, a paused connector keeps them in
# memory, so a drain would not measure it
#   benchmark_splunk_load <collector url, e.g. https://localhost:8889/services/collector/event> <records> <record size> [preload|stream]
function benchmark_splunk_load () {
  local url="$1" records="$2" record_size="${3:-0}" mode="${4:-preload}"
  benchmark_check_messages_load "bulk" "queue" "$mode" || return 1
  if [ "$mode" != "stream" ]
  then
    logerror "❌ the splunk source connector receives the events itself (http event collector): events sent while it is paused are kept in its memory, so a drain would not measure it. Use --mode steady"
    return 1
  fi
  [ -n "$BENCHMARK_LOAD_CHECK" ] && return 0
  send () {
    local first
    for ((first = 1; first <= records; first += 1000))
    do
      benchmark_messages "$(( records - first + 1 < 1000 ? records - first + 1 : 1000 ))" "$record_size" "$first" | awk '{ printf "{\"event\":\"%s\"}", $0 }' \
        | curl -s -k -o /dev/null -X POST "$url" --data-binary @-
    done
  }
  benchmark_stream_batches "$records" send
}

# load for 'playground connector benchmark' made of files, uploaded by the function of the example:
#   benchmark_files_load <upload function> <records> <record size> <preload|stream> <format> <extension>
# <upload function> <folder name in $PLAYGROUND_HOST_TMP_DIR, the /tmp of the cli containers> uploads the files of the
# folder, in the order of their names (several at once is fine: the connector is paused during a drain)
# <format>, one record per line:
#   json-f1                         {"f1":"benchmark message <i>"}
#   users-json                      the users of the sftp examples: {"id":<i>,"first_name":...,"favorite_color":...}
#   users-csv:<separator>:<header>  the same users, <separator> as an ascii code (44 for a comma, 9 for a tab), with a
#                                   header line in each file when <header> is true
#   custom                          the rows of the load script: BENCHMARK_FILES_ROW, where {id} and {message} are replaced,
#                                   after the optional header line BENCHMARK_FILES_HEADER
# - bulk: files of BENCHMARK_FILE_RECORDS (10000) records; small-txn: one record per file (the cost of listing and
#   opening each file), drain only
# - stream mode: one file of <records> records per batch, uploaded on its own
# the names start with zz-benchmark-<epoch>-<batch>, so that they sort after the files of the example and of the
# previous runs (connectors that read the files in the order of their names)
function benchmark_files_load () {
  local upload="$1" records="$2" record_size="${3:-0}" mode="${4:-preload}" format="${5:-json-f1}" extension="${6:-json}"
  local shape="${BENCHMARK_LOAD_SHAPE:-bulk}" per_file="${BENCHMARK_FILE_RECORDS:-10000}"
  if [[ " bulk small-txn " != *" $shape "* ]]
  then
    logerror "❌ --shape $shape does not apply to files: a rewritten file is not read again (use bulk or small-txn)"
    return 1
  fi
  if [ "$shape" == "small-txn" ] && [ "$mode" == "stream" ]
  then
    logerror "❌ --shape small-txn uploads one file per record, too slow for a stream (one upload at a time, in order): use --mode drain, or --shape bulk"
    return 1
  fi
  [ "$shape" == "small-txn" ] && per_file=1
  [ -n "$BENCHMARK_LOAD_CHECK" ] && return 0

  local work name batch=0
  work=$(mktemp -d "$PLAYGROUND_HOST_TMP_DIR/benchmark-files.XXXXXX")
  name=$(basename "$work")
  # <records> records in files of <per file> records, named after the time, the batch and the process (sessions)
  write_files () {
    local count="$1" size="$2" prefix
    rm -f "$work"/*
    batch=$((batch + 1))
    prefix="zz-benchmark-$(date +%s)-$(printf '%06d' "$batch")-$$"
    benchmark_messages "$count" "$record_size" | BENCHMARK_FILES_ROW="${BENCHMARK_FILES_ROW:-}" BENCHMARK_FILES_HEADER="${BENCHMARK_FILES_HEADER:-}" \
      awk -v per="$size" -v dir="$work" -v prefix="$prefix" -v ext="$extension" -v format="$format" '
    BEGIN {
      n = split(format, f, ":")
      separator = (n > 1) ? sprintf("%c", f[2]) : ","
      header = (n > 2 && f[3] == "true")
    }
    {
      file = sprintf("%s/%s-%06d.%s", dir, prefix, int((NR - 1) / per), ext)
      id = $3
      if (f[1] == "custom") {
        if (ENVIRON["BENCHMARK_FILES_HEADER"] != "" && (NR - 1) % per == 0) print ENVIRON["BENCHMARK_FILES_HEADER"] > file
        row = ENVIRON["BENCHMARK_FILES_ROW"]
        gsub(/\{id\}/, id, row)
        # the messages have no & (which gsub would replace by the match)
        gsub(/\{message\}/, $0, row)
        print row > file
      } else if (f[1] == "json-f1") {
        printf "{\"f1\":\"%s\"}\n", $0 > file
      } else if (f[1] == "users-json") {
        printf "{\"id\":%d,\"first_name\":\"benchmark\",\"last_name\":\"%s\",\"email\":\"benchmark%d@example.com\",\"gender\":\"Female\",\"ip_address\":\"10.0.0.1\",\"last_login\":\"2018-02-12T06:26:23Z\",\"account_balance\":1450.68,\"country\":\"FR\",\"favorite_color\":\"#4eaefa\"}\n", id, $0, id > file
      } else {
        if (header && (NR - 1) % per == 0) {
          print "id" separator "first_name" separator "last_name" separator "email" separator "gender" separator "ip_address" separator "last_login" separator "account_balance" separator "country" separator "favorite_color" > file
        }
        print id separator "benchmark" separator $0 separator "benchmark" id "@example.com" separator "Female" separator "10.0.0.1" separator "2018-02-12T06:26:23Z" separator "1450.68" separator "FR" separator "#4eaefa" > file
      }
      if (NR % per == 0) close(file)
    }'
  }
  if [ "$mode" == "stream" ]
  then
    upload_batch () {
      write_files "$records" "$records"
      "$upload" "$name"
    }
    benchmark_stream_batches "$records" upload_batch
    rm -rf "$work"
    return 0
  fi
  write_files "$records" "$per_file"
  log "📥 $shape load: $records records in $(ls "$work" | wc -l | tr -d ' ') file(s) of $per_file record(s)"
  "$upload" "$name"
  rm -rf "$work"
  echo "BENCHMARK_RECORDS=$records"
}

# load for 'playground connector benchmark' on the generalized mode (mode=GENERIC, json format) of the s3, gcs and azure
# blob storage source connectors: json-f1 files (benchmark_files_load) uploaded to the topics.dir of the connector:
#   benchmark_cloud_storage_load <upload function> <records> <record size> [preload|stream]
# the connector lists the objects after the last one it read (startAfter), hence the names that sort after the previous
# ones, and the uploads one by one in a stream (no --sessions in steady mode: an object uploaded after a higher name was
# read is skipped)
function benchmark_cloud_storage_load () {
  local upload="$1" records="$2" record_size="${3:-0}" mode="${4:-preload}"
  local mode_config format
  mode_config=$(jq -r '.mode // "RESTORE_BACKUP"' "$BENCHMARK_CONNECTOR_CONFIG")
  format=$(jq -r '."format.class" // ""' "$BENCHMARK_CONNECTOR_CONFIG")
  # fully managed: input.data.format
  if [ "$(jq -r '."input.data.format" // ""' "$BENCHMARK_CONNECTOR_CONFIG")" == "JSON" ]
  then
    mode_config="GENERIC"
    format="JsonFormat"
  fi
  if [ "$mode_config" != "GENERIC" ] || [[ "$format" != *JsonFormat ]]
  then
    logerror "❌ this load writes json files for the generalized mode (mode=GENERIC, a JsonFormat): the connector has mode=$mode_config and format.class=$format, run the *-generalized.sh example"
    return 1
  fi
  benchmark_files_load "$upload" "$records" "$record_size" "$mode" json-f1 json
}

# format and extension of the files of users for a source of the spool dir family (spool dir, sftp, ftps), from the
# connector class and config in $BENCHMARK_CONNECTOR_CONFIG: prints "<format> <extension>" for benchmark_files_load, with
# <input file pattern key> the config key of the pattern of the input files (input.file.pattern, ftps.input.file.pattern)
#   read -r format extension <<< "$(benchmark_users_files_format input.file.pattern)" || exit 1
function benchmark_users_files_format () {
  local pattern_key="${1:-input.file.pattern}" connector_class format pattern extension="" candidate
  connector_class=$(jq -r '."connector.class" // empty' "$BENCHMARK_CONNECTOR_CONFIG")
  case "$connector_class" in
    *CsvSourceConnector)
      format="users-csv:$(jq -r '."csv.separator.char" // "44"' "$BENCHMARK_CONNECTOR_CONFIG"):$(jq -r '."csv.first.row.as.header" // "false"' "$BENCHMARK_CONNECTOR_CONFIG")"
      ;;
    *JsonSourceConnector|*LineDelimitedSourceConnector|*FtpsSourceConnector)
      format="users-json"
      ;;
    # fully managed sftp: the format is in input.file.parser.format
    SftpSource)
      case "$(jq -r '."input.file.parser.format" // ""' "$BENCHMARK_CONNECTOR_CONFIG")" in
        CSV) format="users-csv:$(jq -r '."csv.separator.char" // "44"' "$BENCHMARK_CONNECTOR_CONFIG"):$(jq -r '."csv.first.row.as.header" // "false"' "$BENCHMARK_CONNECTOR_CONFIG")" ;;
        JSON) format="users-json" ;;
        *) logerror "❌ this load writes json or csv files of users: input.file.parser.format must be CSV or JSON" >&2; return 1 ;;
      esac
      ;;
    *)
      logerror "❌ this load writes json or csv files of users: $connector_class is not supported" >&2
      return 1
      ;;
  esac
  # an extension that the pattern accepts (a java regex matching the whole name, the same as grep -E -x here)
  pattern=$(jq -r --arg k "$pattern_key" '.[$k] // ".*"' "$BENCHMARK_CONNECTOR_CONFIG")
  for candidate in json csv tsv txt
  do
    if echo "zz-benchmark-1-000001-1-000000.$candidate" | grep -q -E -x -- "$pattern"
    then
      extension="$candidate"
      break
    fi
  done
  if [ -z "$extension" ]
  then
    logerror "❌ $pattern_key $pattern accepts no file name of this load (zz-benchmark-<...>.json|csv|tsv|txt): use a pattern like .*\\.csv" >&2
    return 1
  fi
  echo "$format $extension"
}

# upload of the files of a benchmark_files_load folder (<folder name> in $PLAYGROUND_HOST_TMP_DIR) to the folder <input
# path> of <container>: copied next to it first, then moved into it (as root, owned like the input folder), so that the
# connector never sees a file being written
#   benchmark_container_files_upload <container> <input path> <folder name>
function benchmark_container_files_upload () {
  local container="$1" input_path="$2" name="$3"
  local staging
  staging="$(dirname "$input_path")/.benchmark-$name"
  playground --output-level ERROR container cp --source "$PLAYGROUND_HOST_TMP_DIR/$name" --destination "$container:$staging" > /dev/null
  playground --output-level ERROR container exec --container "$container" --root --command "chown -R --reference=$input_path $staging && mv $staging/* $input_path/ && rmdir $staging" > /dev/null
}

# load for 'playground connector benchmark' on an hdfs source (hdfs 2 and hdfs 3): avro files of
# {"f1":"benchmark message <i>"} records (the schema of the examples) written in the layout of the hdfs sink,
# <topics.dir>/<topic>/<partition>/<topic>+0+<start>+<end>.avro, with the hdfs command of the namenode container:
#   benchmark_hdfs_load "<hdfs command, e.g. /opt/hadoop-3.1.3/bin/hdfs>" <records> <record size> [preload|stream]
# the topic is the first folder of <topics.dir> (BENCHMARK_HDFS_TOPIC to choose another one). The source reads the file
# listed after the last one it read: the files go to a partition folder that sorts after the ones of the sink
# (f1=zz-benchmark with the FieldPartitioner of the examples, partition=0 with the DefaultPartitioner), with offsets
# growing from one run (and one batch) to the next. hdfs dfs -put writes <file>._COPYING_ and renames it: the source
# never reads a file being written
function benchmark_hdfs_load () {
  local hdfs="$1" records="$2" record_size="${3:-0}" mode="${4:-preload}"
  local format topics_dir
  format=$(jq -r '."format.class" // empty' "$BENCHMARK_CONNECTOR_CONFIG")
  if [[ "$format" != *avro.AvroFormat ]]
  then
    logerror "❌ this load writes avro files: the connector has format.class=$format"
    return 1
  fi
  topics_dir=$(jq -r '."topics.dir" // "topics"' "$BENCHMARK_CONNECTOR_CONFIG")
  benchmark_hdfs_topic=""
  benchmark_hdfs_partition=""
  if [ -z "$BENCHMARK_LOAD_CHECK" ]
  then
    # the paths of hdfs dfs -ls are in its last column (no -C option in hadoop 2.7)
    benchmark_hdfs_topic="${BENCHMARK_HDFS_TOPIC:-$(playground --output-level ERROR container exec --container namenode --command "$hdfs dfs -ls /$topics_dir" 2> /dev/null | awk '$NF ~ /^\// { print $NF }' | grep -v -E '/(\+tmp|_)' | head -1 | xargs -n1 basename 2> /dev/null)}"
    if [ -z "$benchmark_hdfs_topic" ]
    then
      logerror "❌ no topic folder in /$topics_dir in hdfs: run the example first"
      return 1
    fi
    benchmark_hdfs_partition=$(playground --output-level ERROR container exec --container namenode --command "$hdfs dfs -ls /$topics_dir/$benchmark_hdfs_topic" 2> /dev/null | awk '$NF ~ /^\// { print $NF }' | grep "=" | head -1 | xargs -n1 basename 2> /dev/null | cut -d= -f1)
    case "$benchmark_hdfs_partition" in
      partition|"") benchmark_hdfs_partition="partition=0" ;;
      *) benchmark_hdfs_partition="$benchmark_hdfs_partition=zz-benchmark" ;;
    esac
  fi
  benchmark_hdfs_next_offset=$(( $(date +%s) * 1000000000 ))
  benchmark_hdfs_upload () {
    local work="$PLAYGROUND_HOST_TMP_DIR/$1" file count list=""
    mkdir -p "$work/avro"
    echo '{"type":"record","name":"myrecord","fields":[{"name":"f1","type":"string"}]}' > "$work/avro/schema.avsc"
    for file in $(cd "$work" && ls *.json)
    do
      count=$(grep -c . "$work/$file")
      list="$list$file $(printf '%s+0+%019d+%019d.avro' "$benchmark_hdfs_topic" "$benchmark_hdfs_next_offset" $((benchmark_hdfs_next_offset + count - 1)))"$'\n'
      benchmark_hdfs_next_offset=$((benchmark_hdfs_next_offset + count))
    done
    echo -n "$list" > "$work/avro/list"
    # one container for all the files, as root (the hadoop login of avro-tools needs a known user), then given back
    # to the user: they are removed below
    docker run --quiet --rm -v "$work:/w" --entrypoint sh vdesabou/avro-tools -c \
      'while read -r json avro; do java -jar /opt/avro-tools.jar fromjson --schema-file /w/avro/schema.avsc "/w/$json" > "/w/avro/$avro" || exit 1; done < /w/avro/list; chown -R '"$(id -u):$(id -g)"' /w/avro'
    rm -f "$work/avro/schema.avsc" "$work/avro/list"
    playground --output-level ERROR container cp --source "$work/avro" --destination "namenode:/tmp/$1" > /dev/null
    playground --output-level ERROR container exec --container namenode --command "$hdfs dfs -mkdir -p /$topics_dir/$benchmark_hdfs_topic/$benchmark_hdfs_partition && $hdfs dfs -put /tmp/$1/*.avro /$topics_dir/$benchmark_hdfs_topic/$benchmark_hdfs_partition/ && rm -rf /tmp/$1" > /dev/null
    rm -rf "$work/avro"
  }
  benchmark_files_load benchmark_hdfs_upload "$records" "$record_size" "$mode" json-f1 json
}

# load for 'playground connector benchmark' on a file tailed by a source (FileStream): <records> lines of users appended
# to <file> in <container>, in one write (the connector buffers a partial last line until its newline arrives):
#   benchmark_append_file_load <container> <file> <records> <record size> [preload|stream]
function benchmark_append_file_load () {
  local container="$1" file="$2" records="$3" record_size="${4:-0}" mode="${5:-preload}"
  if [ "${BENCHMARK_LOAD_SHAPE:-bulk}" != "bulk" ]
  then
    logerror "❌ --shape ${BENCHMARK_LOAD_SHAPE} does not apply to lines appended to a file: use the default --shape bulk"
    return 1
  fi
  [ -n "$BENCHMARK_LOAD_CHECK" ] && return 0
  append () {
    benchmark_messages "$records" "$record_size" | awk '{ printf "{\"id\":%d,\"first_name\":\"benchmark\",\"last_name\":\"%s\",\"email\":\"benchmark%d@example.com\"}\n", $3, $0, $3 }' \
      | playground --output-level ERROR container exec --container "$container" --command "cat >> $file" > /dev/null
  }
  if [ "$mode" == "stream" ]
  then
    benchmark_stream_batches "$records" append
    return 0
  fi
  log "📥 $records lines appended to $file"
  append
  echo "BENCHMARK_RECORDS=$records"
}

# docker image with python, boto3 and google-cloud-pubsub for tools/benchmark-python/benchmark_producer.py, built once
function benchmark_python_image () {
  local image="playground-benchmark-python:1"
  if ! docker image inspect "$image" > /dev/null 2>&1
  then
    log "🐍 building the $image image (python, boto3, google-cloud-pubsub), once" >&2
    if ! printf 'FROM python:3.12-slim\nRUN pip install --no-cache-dir boto3 google-cloud-pubsub\n' | docker build -q -t "$image" - > /dev/null
    then
      logerror "❌ could not build $image" >&2
      return 1
    fi
  fi
  echo "$image"
}

# load for 'playground connector benchmark' on sqs, kinesis, pub/sub or cloudwatch logs, with
# tools/benchmark-python/benchmark_producer.py:
#   benchmark_python_load "<docker run options: credentials>" <records> <record size> <preload|stream> <sqs|kinesis|pubsub|cloudwatch-logs> <producer options>...
# --shape bulk: batches (10 messages for sqs, 500 records for kinesis, 1000 messages for pub/sub, 10000 events in one
# stream for cloudwatch logs) sent by 16 threads (one for cloudwatch logs, which takes the events of a stream in order),
# --shape small-txn: one request per message. The messages are "benchmark message <i>", padded to <record size>
function benchmark_python_load () {
  local docker_options="$1" records="$2" record_size="${3:-0}" mode="${4:-preload}" target="$5"
  shift 5
  benchmark_check_messages_load "bulk small-txn" "queue" "$mode" || return 1
  [ -n "$BENCHMARK_LOAD_CHECK" ] && return 0
  local image tools first=1
  image=$(benchmark_python_image) || return 1
  tools="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/tools/benchmark-python"
  [ -n "$root_folder" ] && tools="$root_folder/tools/benchmark-python"
  send () {
    # shellcheck disable=SC2086
    docker run --quiet --rm -v "$tools:/w:ro" $docker_options "$image" python -I /w/benchmark_producer.py "$target" \
      --records "$records" --first "$first" --record-size "$record_size" --shape "${BENCHMARK_LOAD_SHAPE:-bulk}" "$@" > /dev/null || return 1
    first=$((first + records))
  }
  if [ "$mode" == "stream" ]
  then
    benchmark_stream_batches "$records" send "$@"
    return 0
  fi
  log "📥 ${BENCHMARK_LOAD_SHAPE:-bulk} load on $target: $records messages"
  send "$@" || return 1
  echo "BENCHMARK_RECORDS=$records"
}

# docker run options giving the aws credentials of the playground to a container: the AWS_* variables when they are set
# (short-lived credentials too), ~/.aws otherwise (same order as the aws function)
function benchmark_aws_docker_options () {
  if [ -n "$AWS_ACCESS_KEY_ID" ] && [ -n "$AWS_SECRET_ACCESS_KEY" ]
  then
    echo "-e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_SESSION_TOKEN"
  else
    echo "-v $HOME/.aws:/root/.aws:ro"
  fi
}

# compiled tools/benchmark-jms/BenchmarkJmsProducer.java (javax.jms 1.1 api), cached in ~/.playground-benchmark-jms:
# prints the folder of BenchmarkJmsProducer.class
function benchmark_jms_producer_classes () {
  local cache="$HOME/.playground-benchmark-jms"
  local source_file="$root_folder/tools/benchmark-jms/BenchmarkJmsProducer.java"
  [ -z "$root_folder" ] && source_file="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/tools/benchmark-jms/BenchmarkJmsProducer.java"
  if [ ! -f "$cache/classes/BenchmarkJmsProducer.class" ] || [ "$source_file" -nt "$cache/classes/BenchmarkJmsProducer.class" ]
  then
    mkdir -p "$cache/classes"
    [ -f "$cache/javax.jms-api-2.0.1.jar" ] || maven_central_download javax/jms/javax.jms-api/2.0.1/javax.jms-api-2.0.1.jar "$cache/javax.jms-api-2.0.1.jar" || return 1
    cp "$source_file" "$cache/"
    # compiled in a jdk container: the connect image has no compiler
    docker run --rm -v "$cache:/w" eclipse-temurin:17-jdk javac --release 8 -cp /w/javax.jms-api-2.0.1.jar -d /w/classes /w/BenchmarkJmsProducer.java > /dev/null 2>&1 || { logerror "❌ could not compile BenchmarkJmsProducer"; return 1; }
  fi
  echo "$cache/classes"
}

# load for 'playground connector benchmark' on any jms destination, with BenchmarkJmsProducer run in <container> with
# the jms client jars of the provider (<classpath>), and the jndi settings of the connector:
#   benchmark_jms_load <container> "<classpath>" <jndi factory> <provider url> <principal> <credentials> <connection factory> <queue|topic> <destination> <records> <record size> [preload|stream]
# --shape bulk: jms transactions of 1000 messages, --shape small-txn: one persistent send per message
# BENCHMARK_JMS_JSON=<template> sends the template with {message} replaced by "benchmark message <i>" instead, for a
# connector that parses json (true: {"f1":"{message}"}; no single quote in the template)
function benchmark_jms_load () {
  local container="$1" classpath="$2" factory="$3" url="$4" principal="$5" credentials="$6" cf="$7" destination_type="$8" destination="$9" records="${10}" record_size="${11:-0}" mode="${12:-preload}"
  benchmark_check_messages_load "bulk small-txn" "$destination_type" "$mode" || return 1
  [ -n "$BENCHMARK_LOAD_CHECK" ] && return 0
  local classes batch=1000
  [ "${BENCHMARK_LOAD_SHAPE:-bulk}" == "small-txn" ] && batch=0
  classes=$(benchmark_jms_producer_classes) || return 1
  playground container cp --source "$classes/BenchmarkJmsProducer.class" --destination "$container:/tmp/BenchmarkJmsProducer.class" > /dev/null 2>&1
  send () {
    playground container exec --container "$container" --command "java '-Dbenchmark.json=${BENCHMARK_JMS_JSON:-false}' -cp '/tmp:$classpath' BenchmarkJmsProducer '$factory' '$url' '$principal' '$credentials' '$cf' '$destination_type' '$destination' $records $record_size $batch" > /dev/null
  }
  if [ "$mode" == "stream" ]
  then
    benchmark_stream_batches "$records" send
    return 0
  fi
  log "📥 $records messages to jms $destination_type $destination"
  send
  echo "BENCHMARK_RECORDS=$records"
}

# environment/ansible: root folder of the playground, from the CLI (root_folder) or from an example (scripts/utils.sh)
function ansible_root_folder () {
  if [ -n "$root_folder" ]
  then
    echo "$root_folder"
  else
    ( cd "${DIR_UTILS:-$(dirname "${BASH_SOURCE[0]}")}/.." >/dev/null && pwd )
  fi
}

# environment/ansible: the Confluent Platform archive of version $1 (~1.4 GB), downloaded once to
# ANSIBLE_ARCHIVE_CACHE_DIR (~/.playground-ansible-cache), mounted in /cache of every host
function ansible_download_archive () {
  local version="$1" cache_dir="${ANSIBLE_ARCHIVE_CACHE_DIR:-$HOME/.playground-ansible-cache}" archive_file archive_url
  archive_file="confluent-${version}.tar.gz"
  mkdir -p "$cache_dir"
  if [ -f "$cache_dir/$archive_file" ]
  then
    return 0
  fi
  archive_url="https://packages.confluent.io/archive/$(echo "$version" | cut -d "." -f 1,2)/${archive_file}"
  log "📥 Downloading $archive_url to $cache_dir (once, ~1.4 GB)"
  if ! curl -fSL --progress-bar -o "$cache_dir/$archive_file.part" "$archive_url"
  then
    rm -f "$cache_dir/$archive_file.part"
    logerror "❌ could not download $archive_url: is $version a released Confluent Platform version?"
    return 1
  fi
  mv "$cache_dir/$archive_file.part" "$cache_dir/$archive_file"
}

# environment/ansible: runs a playbook in ansible-controller against /inventory/hosts.yml, output in
# /tmp/playground-ansible-playbook.log, then prints the PLAY RECAP and, when it fails, the error of each host.
# $@: ansible-playbook arguments after the inventory (default: confluent.platform.all). Returns the exit code of the playbook
function ansible_run_playbook () {
  local playbook_log="${PLAYGROUND_HOST_TMP_DIR:-/tmp}/playground-ansible-playbook.log" rc
  local playbook_args=("$@")
  if [ ${#playbook_args[@]} -eq 0 ]
  then
    playbook_args=(confluent.platform.all)
  fi
  log "▶️ Running the playbook (a few minutes)"
  log_command docker exec ansible-controller ansible-playbook -i /inventory/hosts.yml "${playbook_args[@]}"
  log "📄 Playbook output: tail -f $playbook_log"
  set +e
  docker exec -e ANSIBLE_FORCE_COLOR=0 ansible-controller ansible-playbook -i /inventory/hosts.yml "${playbook_args[@]}" > "$playbook_log" 2>&1
  rc=$?
  set -e
  sed -n '/^PLAY RECAP/,/^$/p' "$playbook_log"
  if [ $rc -ne 0 ]
  then
    # the task that failed and its error ("fatal:" for a task, "failed:" for an item of a loop)
    grep -E "^(fatal|failed): " "$playbook_log" | sed -E 's/^(fatal|failed): \[([^]]*)\].*"msg": "([^"]*).*/   ❌ \2: \3/' | sort -u | head -20
    logerror "❌ the playbook failed (exit code $rc), full output in $playbook_log"
    log "🎓 the hosts are still running: fix the inventory (playground ansible inventory set …), then run the playbook again (playground ansible playbook, --verbose for -vvv)"
  fi
  return $rc
}

# environment/ansible: the hosts of the inventory that run as containers
function ansible_inventory_hosts () {
  local inventory_file
  inventory_file="$(ansible_root_folder)/environment/ansible/inventory/hosts.yml"
  yq '.. | select(has("hosts")) | .hosts | keys | .[]' "$inventory_file" 2> /dev/null | sort -u | while read -r host
  do
    if docker inspect -f '{{.State.Running}}' "$host" 2> /dev/null | grep -q true
    then
      echo "$host"
    fi
  done
}

# environment/ansible: hand the cluster over to the playground commands, after each playbook run (an upgrade changes the
# folder of the binaries, a security change the clients):
#  - wrappers of the binaries of the archive in /usr/local/bin (an archive install is not on the PATH; wrappers, not
#    symlinks: kafka-run-class finds its jars relative to its own path), for the confluent_package_version of the inventory
#  - /etc/kafka/client.properties: the one cp-ansible writes on the brokers, else derived from the client settings of the
#    component (connect worker, kafkastore.* of schema registry, ksqlDB server, client.* of REST Proxy), none with plaintext
#  - environment/ansible/inventory/ca.pem: the CA of the cluster for the https REST APIs (truststore of connect or broker)
function ansible_handover () {
  local inventory_dir version hosts host ca_host truststore truststore_password mds_user="" mds_password=""
  inventory_dir="$(ansible_root_folder)/environment/ansible/inventory"
  version=$(yq '.all.vars.confluent_package_version // ""' "$inventory_dir/hosts.yml" 2> /dev/null)
  # RBAC: the Kafka tools of the playground commands log in as the MDS super user of the inventory (a component's own
  # user only has the role bindings of the component)
  if [ "$(yq '.all.vars.rbac_enabled // false' "$inventory_dir/hosts.yml" 2> /dev/null)" == "true" ]
  then
    mds_user=$(yq '.all.vars.mds_super_user // "mds"' "$inventory_dir/hosts.yml")
    mds_password=$(yq '.all.vars.mds_super_user_password // "password"' "$inventory_dir/hosts.yml")
  fi
  hosts=$(ansible_inventory_hosts)
  for host in $hosts
  do
    docker exec -i -e VERSION="$version" -e MDS_USER="$mds_user" -e MDS_PASSWORD="$mds_password" "$host" bash << 'EOF'
bin_dir="/opt/confluent/confluent-${VERSION}/bin"
if [ ! -d "$bin_dir" ]
then
  bin_dir=$(ls -d /opt/confluent/confluent-[0-9]*/bin 2> /dev/null | sort -V | tail -1)
fi
mkdir -p /etc/kafka
if [ -n "$bin_dir" ]
then
  etc_dir="${bin_dir%/bin}/etc"
  for f in "$bin_dir"/*
  do
    [ -f "$f" ] && [ -x "$f" ] || continue
    target="/usr/local/bin/$(basename "$f")"
    rm -f "$target"
    cat > "$target" << WRAPPER
#!/bin/sh
# environment/ansible: $f, with the log4j configuration of the tools (an archive install has no bin/../config)
export KAFKA_LOG4J_OPTS="\${KAFKA_LOG4J_OPTS:--Dlog4j2.configurationFile=file:$etc_dir/kafka/tools-log4j2.yaml}"
export SCHEMA_REGISTRY_LOG4J_OPTS="\${SCHEMA_REGISTRY_LOG4J_OPTS:--Dlog4j2.configurationFile=file:$etc_dir/kafka/tools-log4j2.yaml}"
exec $f "\$@"
WRAPPER
    chmod 755 "$target"
  done
  # the playground commands pass the paths of the cp images: /etc/kafka/tools-log4j2.yaml
  for file in "$etc_dir"/kafka/tools-log4j*
  do
    [ -f "$file" ] && ln -sfn "$file" "/etc/kafka/$(basename "$file")"
  done
fi
# client.properties: the broker's (archive install: a link, cp-ansible keeps it up to date; package install: written by
# cp-ansible in /etc/kafka, left as it is), else derived again on each run
if [ -f /opt/confluent/etc/kafka/client.properties ]
then
  ln -sfn /opt/confluent/etc/kafka/client.properties /etc/kafka/client.properties
elif [ ! -e /etc/kafka/client.properties ] || head -1 /etc/kafka/client.properties | grep -q "^# derived by playground"
then
  derived=""
  for root in /opt/confluent/etc /etc
  do
    for spec in kafka/connect-distributed.properties: schema-registry/schema-registry.properties:kafkastore. ksqldb/ksql-server.properties: kafka-rest/kafka-rest.properties:client.
    do
      file="$root/${spec%%:*}"
      prefix="${spec#*:}"
      if [ -f "$file" ]
      then
        derived=$(sed -n -E "s/^${prefix//./\\.}(bootstrap\.servers|security\.protocol|sasl\.[a-z.]+|ssl\.(truststore|keystore|key|endpoint)[a-z.]*)=/\1=/p" "$file")
        source_file="$file"
        break 2
      fi
    done
  done
  # nothing to set with plaintext (security.protocol=PLAINTEXT only, bootstrap.servers aside)
  if [ -n "$derived" ] && echo "$derived" | grep -v "^bootstrap.servers=" | grep -qv "^security.protocol=PLAINTEXT$"
  then
    if [ -n "$MDS_USER" ]
    then
      derived=$(echo "$derived" | sed -E "s/username=\"[^\"]*\"/username=\"$MDS_USER\"/; s/password=\"[^\"]*\"/password=\"$MDS_PASSWORD\"/")
    fi
    printf '# derived by playground from %s\n%s\n' "$source_file" "$derived" > /etc/kafka/client.properties
  else
    rm -f /etc/kafka/client.properties
  fi
fi
EOF
  done
  rm -f "${inventory_dir}/ca.pem"
  ca_host="connect"
  if [[ " $(echo $hosts) " != *" connect "* ]]
  then
    ca_host="broker"
  fi
  truststore=$(docker exec "$ca_host" sh -c 'sed -n "s/^ssl.truststore.location=//p" /etc/kafka/client.properties 2> /dev/null' 2> /dev/null | head -1)
  truststore_password=$(docker exec "$ca_host" sh -c 'sed -n "s/^ssl.truststore.password=//p" /etc/kafka/client.properties 2> /dev/null' 2> /dev/null | head -1)
  if [ -n "$truststore" ]
  then
    docker exec "$ca_host" keytool -list -rfc -keystore "$truststore" -storepass "$truststore_password" 2> /dev/null | awk '/BEGIN CERTIFICATE/,/END CERTIFICATE/' > "${inventory_dir}/ca.pem"
    log "🔐 security of the cluster: $(docker exec "$ca_host" sed -n 's/^security.protocol=//p' /etc/kafka/client.properties), CA of the REST APIs in ${inventory_dir}/ca.pem"
    if [[ " $(echo $hosts) " == *" ksqldb-server "* ]]
    then
      # the ksql cli of playground ksqldb sql: the truststore of the ksqlDB host for its https listener
      docker exec ksqldb-server sh -c 'sed -n -E "s/^(ssl\.truststore\.(location|password))=/\1=/p" /etc/kafka/client.properties > /etc/kafka/ksql-cli.properties'
    fi
  fi
}

# true for a host of environment/ansible: a systemd container where cp-ansible installed Confluent Platform. Its image
# is kdp-ansible-host:<tag> with docker, docker.io/library/kdp-ansible-host:<tag> with podman (full name)
function is_ansible_host () {
  local image
  image="$(docker inspect -f '{{.Config.Image}}' "$1" 2> /dev/null)"
  [[ "${image##*/}" == kdp-ansible-host* ]]
}

# confluent-* systemd services of a host of environment/ansible (confluent-server, confluent-kcontroller,
# confluent-kafka-connect...), stopped or failed ones included
function ansible_host_units () {
  docker exec "$1" systemctl list-units 'confluent-*' --type=service --all --no-legend --plain 2> /dev/null | awk '{print $1}'
}

# environment variables of container $1, one VAR=value per line: the env of its docker image or, on a host of
# environment/ansible, the env of the JVM of its confluent-* services (KAFKA_HEAP_OPTS, KAFKA_JMX_PORT... set by the
# <component>_service_environment_overrides of the inventory), plus KAFKA_NODE_ID from the node.id of its properties file
function container_env_dump () {
  local container="$1"
  if ! is_ansible_host "$container"
  then
    docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$container" 2> /dev/null
    return 0
  fi
  docker exec "$container" sh -c '
    for unit in $(systemctl list-units "confluent-*" --type=service --all --no-legend --plain | awk "{print \$1}")
    do
      pid=$(systemctl show -p MainPID --value "$unit")
      if [ "${pid:-0}" = "0" ]
      then
        # service stopped (playground broker stop): its properties file from the unit, so the broker is still found
        props=$(systemctl show -p ExecStart --value "$unit" | grep -o "[^ ]*\.properties" | head -1)
      else
        tr "\0" "\n" < /proc/$pid/environ
        props=$(tr "\0" "\n" < /proc/$pid/cmdline | grep "\.properties$" | tail -1)
      fi
      if [ -n "$props" ] && [ -f "$props" ]
      then
        sed -n "s/^node\.id=/KAFKA_NODE_ID=/p" "$props"
      fi
    done' 2> /dev/null
  return 0
}

# docker container logs [--tail N|all] [--since S] [-f] <container>. On a host of environment/ansible, docker logs only
# shows systemd: read instead the journald logs of its confluent-* services (log4j output and JVM stdout/stderr)
function container_logs () {
  local container="${@: -1}"
  if ! is_ansible_host "$container"
  then
    docker container logs "$@"
    return
  fi
  local journal_args=(--no-pager -o cat) value units unit
  while [ $# -gt 1 ]
  do
    case "$1" in
      --tail|--since)
        value="$2"
        set -- "$1=$value" "${@:3}"
        continue
        ;;
      --tail=*)
        value="${1#--tail=}"
        if [ "$value" != "all" ]
        then
          journal_args+=(-n "$value")
        fi
        ;;
      --since=*)
        value="${1#--since=}"
        # docker: 10m, 1h30m or 2026-11-13T15:00:00 -> journalctl: -10m or "2026-11-13 15:00:00"
        if [[ "$value" =~ ^[0-9]+[smhd]([0-9]+[smhd])*$ ]]
        then
          value="-$value"
        else
          value=$(echo "$value" | sed -e 's/T/ /' -e 's/Z$//' -e 's/\.[0-9]*$//')
        fi
        journal_args+=(--since "$value")
        ;;
      -f|--follow)
        journal_args+=(-f)
        ;;
    esac
    shift
  done
  units=$(ansible_host_units "$container")
  if [ -z "$units" ]
  then
    # the playbook did not install anything (yet) on this host
    docker container logs "$container"
    return
  fi
  for unit in $units
  do
    journal_args+=(-u "$unit")
  done
  docker exec "$container" journalctl "${journal_args[@]}"
}

function wait_for_log () {
  message="$1"
  container=${2:-connect}
  max_wait=${3:-600}
  cur_wait=0
  log "⌛ Waiting up to $max_wait seconds for message $message to be present in $container container logs..."
  container_logs ${container} > /tmp/out.txt 2>&1
  while ! grep "$message" /tmp/out.txt > /dev/null;
  do
  sleep 10
  container_logs ${container} > /tmp/out.txt 2>&1
  cur_wait=$(( cur_wait+10 ))
  if [[ "$cur_wait" -gt "$max_wait" ]]; then
    logerror "The logs in $container container do not show '$message' after $max_wait seconds. Please troubleshoot with 'docker container ps' and 'playground container logs --open --container <container>'."
    return 1
  fi
  done
  grep "$message" /tmp/out.txt
  log "The log is there !"
}

###############
## ccloud-utils functions
## BEGIN
##############



CLI_MIN_VERSION=${CLI_MIN_VERSION:-4.0.0}

# --------------------------------------------------------------
# Library
# --------------------------------------------------------------

function ccloud::validate_expect_installed() {
  if [[ $(type expect 2>&1) =~ "not found" ]]; then
    echo "'expect' is not found. Install 'expect' and try again"
    exit 1
  fi

  return 0
}
function ccloud::validate_cli_installed() {
  if [[ $(type confluent 2>&1) =~ "not found" ]]; then
    echo "'confluent' is not found. Install the Confluent CLI (https://docs.confluent.io/confluent-cli/current/install.html) and try again."
    exit 1
  fi
}

function ccloud::validate_cli_v2() {
  ccloud::validate_cli_installed || exit 1

  if [[ -z $(confluent version 2>&1 | grep "Go") ]]; then
    echo "This example requires the new Confluent CLI. Please update your version and try again."
    exit 1
  fi

  return 0
}

function ccloud::validate_logged_in_cli() {
  ccloud::validate_cli_v2 || exit 1

  if [[ "$(confluent kafka cluster list 2>&1)" =~ "confluent login" ]]; then
    echo
    echo "ERROR: Not logged into Confluent Cloud."
    echo "Log in with the command 'confluent login --save' before running the example. The '--save' argument saves your Confluent Cloud user login credentials or refresh token (in the case of SSO) to the local netrc file."
    exit 1
  fi

  return 0
}

function ccloud::get_version_cli() {
  confluent version | grep "^Version:" | cut -d':' -f2 | cut -d'v' -f2
}

function ccloud::validate_version_cli() {
  ccloud::validate_cli_installed || exit 1

  CLI_VERSION=$(ccloud::get_version_cli)

  if ccloud::version_gt $CLI_MIN_VERSION $CLI_VERSION; then
    echo "confluent version ${CLI_MIN_VERSION} or greater is required. Current version: ${CLI_VERSION}"
    echo "To update, follow: https://docs.confluent.io/confluent-cli/current/migrate.html"
    exit 1
  fi
}

function ccloud::validate_psql_installed() {
  if [[ $(type psql 2>&1) =~ "not found" ]]; then
    echo "psql is not found. Install psql and try again"
    exit 1
  fi

  return 0
}

function ccloud::validate_aws_cli_installed() {
  if [[ $(type aws 2>&1) =~ "not found" ]]; then
    echo "AWS CLI is not found. Install AWS CLI and try again"
    exit 1
  fi

  return 0
}

function ccloud::get_version_aws_cli() {
  version_major=$(aws --version 2>&1 | awk -F/ '{print $2;}' | head -c 1)
  if [[ "$version_major" -eq 2 ]]; then
    echo "2"
  else
    echo "1"
  fi
  return 0
}

function ccloud::validate_gsutil_installed() {
  if [[ $(type gsutil 2>&1) =~ "not found" ]]; then
    echo "Google Cloud gsutil is not found. Install Google Cloud gsutil and try again"
    exit 1
  fi

  return 0
}

function ccloud::validate_az_installed() {
  if [[ $(type az 2>&1) =~ "not found" ]]; then
    echo "Azure CLI is not found. Install Azure CLI and try again"
    exit 1
  fi

  return 0
}

function ccloud::validate_cloud_source() {
  config=$1

  source $config

  if [[ "$DATA_SOURCE" == "kinesis" ]]; then
    ccloud::validate_aws_cli_installed || exit 1
    if [[ -z "$KINESIS_REGION" || -z "$AWS_PROFILE" ]]; then
      echo "ERROR: DATA_SOURCE=kinesis, but KINESIS_REGION or AWS_PROFILE is not set.  Please set these parameters in config/demo.cfg and try again."
      exit 1
    fi
    aws kinesis list-streams --profile $AWS_PROFILE --region $KINESIS_REGION > /dev/null \
      || { echo "Could not run 'aws kinesis list-streams'.  Check credentials and run again." ; exit 1; }
  elif [[ "$DATA_SOURCE" == "rds" ]]; then
    ccloud::validate_aws_cli_installed || exit 1
    if [[ -z "$RDS_REGION" || -z "$AWS_PROFILE" ]]; then
      echo "ERROR: DATA_SOURCE=rds, but RDS_REGION or AWS_PROFILE is not set.  Please set these parameters in config/demo.cfg and try again."
      exit 1
    fi
    aws rds describe-db-instances --profile $AWS_PROFILE --region $RDS_REGION > /dev/null \
      || { echo "Could not run 'aws rds describe-db-instances'.  Check credentials and run again." ; exit 1; }
  else
    echo "Cloud source $cloudsource is not valid.  Must be one of [kinesis|rds]."
    exit 1
  fi

  return 0
}

function ccloud::validate_cloud_storage() {
  config=$1

  source $config
  storage=$DESTINATION_STORAGE

  if [[ "$storage" == "s3" ]]; then
    ccloud::validate_aws_cli_installed || exit 1
    ccloud::validate_credentials_s3 $S3_PROFILE $S3_BUCKET || exit 1
    aws s3api list-buckets --profile $S3_PROFILE --region $STORAGE_REGION > /dev/null \
      || { echo "Could not run 'aws s3api list-buckets'.  Check credentials and run again." ; exit 1; }
  elif [[ "$storage" == "gcs" ]]; then
    ccloud::validate_gsutil_installed || exit 1
    ccloud::validate_credentials_gcp $GCS_CREDENTIALS_FILE $GCS_BUCKET || exit 1
  elif [[ "$storage" == "az" ]]; then
    ccloud::validate_az_installed || exit 1
    ccloud::validate_credentials_az $AZBLOB_STORAGE_ACCOUNT $AZBLOB_CONTAINER || exit 1
  else
    echo "Storage destination $storage is not valid.  Must be one of [s3|gcs|az]."
    exit 1
  fi

  return 0
}

function ccloud::validate_credentials_gcp() {
  GCS_CREDENTIALS_FILE=$1
  GCS_BUCKET=$2

  if [[ -z "$GCS_CREDENTIALS_FILE" || -z "$GCS_BUCKET" ]]; then
    echo "ERROR: DESTINATION_STORAGE=gcs, but GCS_CREDENTIALS_FILE or GCS_BUCKET is not set.  Please set these parameters in config/demo.cfg and try again."
    exit 1
  fi

  gcloud auth activate-service-account --key-file $GCS_CREDENTIALS_FILE || {
    echo "ERROR: Cannot activate service account with key file $GCS_CREDENTIALS_FILE. Verify your credentials and try again."
    exit 1
  }

  # Create JSON-formatted string of the GCS credentials
  export GCS_CREDENTIALS=$(python ./stringify-gcp-credentials.py $GCS_CREDENTIALS_FILE)
  # Remove leading and trailing double quotes, otherwise connector creation from CLI fails
  GCS_CREDENTIALS=$(echo "${GCS_CREDENTIALS:1:${#GCS_CREDENTIALS}-2}")

  return 0
}

function ccloud::validate_credentials_az() {
  AZBLOB_STORAGE_ACCOUNT=$1
  AZBLOB_CONTAINER=$2

  if [[ -z "$AZBLOB_STORAGE_ACCOUNT" || -z "$AZBLOB_CONTAINER" ]]; then
    echo "ERROR: DESTINATION_STORAGE=az, but AZBLOB_STORAGE_ACCOUNT or AZBLOB_CONTAINER is not set.  Please set these parameters in config/demo.cfg and try again."
    exit 1
  fi

  if [[ "$AZBLOB_STORAGE_ACCOUNT" == "default" ]]; then
    echo "ERROR: Azure Blob storage account name cannot be 'default'. Verify the value of the storage account name (did you create one?) in config/demo.cfg, as specified by the parameter AZBLOB_STORAGE_ACCOUNT, and try again."
    exit 1
  fi

  exists=$(az storage account check-name --name $AZBLOB_STORAGE_ACCOUNT | jq -r .reason)
  if [[ "$exists" != "AlreadyExists" ]]; then
    echo "ERROR: Azure Blob storage account name $AZBLOB_STORAGE_ACCOUNT does not exist. Check the value of AZBLOB_STORAGE_ACCOUNT in config/demo.cfg and try again."
    exit 1
  fi
  export AZBLOB_ACCOUNT_KEY=$(az storage account keys list --account-name $AZBLOB_STORAGE_ACCOUNT | jq -r '.[0].value')
  if [[ "$AZBLOB_ACCOUNT_KEY" == "" ]]; then
    echo "ERROR: Cannot get the key for Azure Blob storage account name $AZBLOB_STORAGE_ACCOUNT. Check the value of AZBLOB_STORAGE_ACCOUNT in config/demo.cfg, and your key, and try again."
    exit 1
  fi

  return 0
}

function ccloud::validate_credentials_s3() {
  S3_PROFILE=$1
  S3_BUCKET=$2

  if [[ -z "$S3_PROFILE" || -z "$S3_BUCKET" ]]; then
    echo "ERROR: DESTINATION_STORAGE=s3, but S3_PROFILE or S3_BUCKET is not set.  Please set these parameters in config/demo.cfg and try again."
    exit 1
  fi

  aws configure get aws_access_key_id --profile $S3_PROFILE 1>/dev/null || {
    echo "ERROR: Cannot determine aws_access_key_id from S3_PROFILE=$S3_PROFILE.  Verify your credentials and try again."
    exit 1
  }
  aws configure get aws_secret_access_key --profile $S3_PROFILE 1>/dev/null || {
    echo "ERROR: Cannot determine aws_secret_access_key from S3_PROFILE=$S3_PROFILE.  Verify your credentials and try again."
    exit 1
  }
  return 0
}

function ccloud::validate_schema_registry_up() {
  auth=$1
  sr_endpoint=$2

  curl --silent -u $auth $sr_endpoint > /dev/null || {
    echo "ERROR: Could not validate credentials to Confluent Cloud Schema Registry. Please troubleshoot"
    exit 1
  }

  echo "Validated credentials to Confluent Cloud Schema Registry at $sr_endpoint"
  return 0
}

function ccloud::get_environment_id_from_service_id() {
  SERVICE_ACCOUNT_ID=$1

  ENVIRONMENT_NAME_PREFIX=${ENVIRONMENT_NAME_PREFIX:-"pg-${USER}-$$SERVICE_ACCOUNT_ID"}
  local environment_id=$(confluent environment list -o json | jq -r 'map(select(.name | startswith("'"$ENVIRONMENT_NAME_PREFIX"'"))) | .[].id')

  echo $environment_id

  return 0
}


function ccloud::create_and_use_environment() {
  ENVIRONMENT_NAME=$1

  OUTPUT=$(confluent environment create $ENVIRONMENT_NAME --governance-package essentials -o json)
  (($? != 0)) && { echo "ERROR: Failed to create environment $ENVIRONMENT_NAME. Please troubleshoot and run again"; exit 1; }
  ENVIRONMENT=$(echo "$OUTPUT" | jq -r ".id")
  confluent environment use $ENVIRONMENT &>/dev/null

  echo $ENVIRONMENT

  return 0
}

function ccloud::find_cluster() {
  CLUSTER_NAME=$1
  CLUSTER_CLOUD=$2
  CLUSTER_REGION=$3

  local FOUND_CLUSTER=$(confluent kafka cluster list -o json | jq -c -r '.[] | select((.name == "'"$CLUSTER_NAME"'") and (.cloud == "'"$CLUSTER_CLOUD"'") and (.region == "'"$CLUSTER_REGION"'"))')
  [[ ! -z "$FOUND_CLUSTER" ]] && {
      echo "$FOUND_CLUSTER" | jq -r .id
      return 0
    } || {
      return 1
    }
}

function ccloud::create_and_use_cluster() {
  CLUSTER_NAME=$1
  CLUSTER_CLOUD=$2
  CLUSTER_REGION=$3
  CLUSTER_TYPE=$4

  OUTPUT=$(confluent kafka cluster create "$CLUSTER_NAME" --cloud $CLUSTER_CLOUD --region $CLUSTER_REGION --type $CLUSTER_TYPE --output json 2>&1)
  (($? != 0)) && { echo "$OUTPUT"; exit 1; }
  CLUSTER=$(echo "$OUTPUT" | jq -r .id)
  confluent kafka cluster use $CLUSTER 2>/dev/null

  # Wait until the cluster status is not PROVISIONING
  while true; do
    CLUSTER_STATUS=$(confluent kafka cluster describe $CLUSTER --output json | jq -r .status)
    if [ "$CLUSTER_STATUS" != "PROVISIONING" ]; then
      break
    fi
    sleep 5
  done

  echo $CLUSTER
  return 0
}

function ccloud::maybe_create_and_use_cluster() {
  CLUSTER_NAME=$1
  CLUSTER_CLOUD=$2
  CLUSTER_REGION=$3
  CLUSTER_TYPE=$4
  CLUSTER_ID=$(ccloud::find_cluster $CLUSTER_NAME $CLUSTER_CLOUD $CLUSTER_REGION)
  if [ $? -eq 0 ]
  then
    confluent kafka cluster use $CLUSTER_ID
    echo $CLUSTER_ID
  else

    # VINC: added
    if [[ ! -z "$CLUSTER_CREDS" ]]
    then
      echo "ERROR: Could not find your $CLUSTER_CLOUD cluster $CLUSTER_NAME in region $CLUSTER_REGION"
      echo "Make sure CLUSTER_CLOUD and CLUSTER_REGION are set with values that correspond to your cluster!"
      exit 1
    else
      OUTPUT=$(ccloud::create_and_use_cluster "$CLUSTER_NAME" "$CLUSTER_CLOUD" "$CLUSTER_REGION" "$CLUSTER_TYPE")
      (($? != 0)) && { echo "$OUTPUT"; exit 1; }
      echo "$OUTPUT"
    fi
  fi

  return 0
}

function ccloud::create_service_account() {
  SERVICE_NAME=$1

  CCLOUD_EMAIL=$(confluent prompt -f '%u')
  OUTPUT=$(confluent iam service-account create $SERVICE_NAME --description "SA for $EXAMPLE run by $CCLOUD_EMAIL"  -o json)
  SERVICE_ACCOUNT_ID=$(echo "$OUTPUT" | jq -r ".id")

  echo $SERVICE_ACCOUNT_ID

  return 0
}

function ccloud:get_service_account_from_current_cluster_name() {
  # clusters created by the playground are named pg-<user>-cluster-<service account id> (ccloud::create_ccloud_stack), and <user>
  # can contain dashes: take the trailing sa-xxx, empty for any other cluster (one created by hand, a shared one)
  SERVICE_ACCOUNT_ID=$(confluent kafka cluster describe -o json | jq -r '.name' | sed -nE 's/.*-(sa-[a-z0-9]+)$/\1/p')

  echo $SERVICE_ACCOUNT_ID

  return 0
}

function ccloud::get_schema_registry() {
  OUTPUT=$(confluent schema-registry cluster describe -o json)
  SCHEMA_REGISTRY=$(echo "$OUTPUT" | jq -r ".cluster")

  echo $SCHEMA_REGISTRY

  return 0
}

function ccloud::find_credentials_resource() {
  SERVICE_ACCOUNT_ID=$1
  RESOURCE=$2
  local FOUND_CRED=$(confluent api-key list -o json | jq -c -r 'map(select((.resource == "'"$RESOURCE"'") and (.owner == "'"$SERVICE_ACCOUNT_ID"'")))')
  local FOUND_COUNT=$(echo "$FOUND_CRED" | jq 'length')
  [[ $FOUND_COUNT -ne 0 ]] && {
      echo "$FOUND_CRED" | jq -r '.[0].key'
      return 0
    } || {
      return 1
    }
}
function ccloud::create_credentials_resource() {
  SERVICE_ACCOUNT_ID=$1
  RESOURCE=$2

  # reused by the next runs (playground.ini, cache): expires in ccloud_api_key_lifetime_days days, renewed before
  OUTPUT=$(confluent api-key create --service-account $SERVICE_ACCOUNT_ID --resource $RESOURCE ${ENVIRONMENT:+--environment $ENVIRONMENT} $(ccloud_api_key_expires_at_flags "$(ccloud_api_key_lifetime_days)") -o json)
  API_KEY_SA=$(echo "$OUTPUT" | jq -r ".api_key")
  API_SECRET_SA=$(echo "$OUTPUT" | jq -r ".api_secret")
  echo "${API_KEY_SA}:${API_SECRET_SA}"

  # no need to wait for the key to be propagated here: callers poll until it is usable
  return 0
}
#####################################################################
# The return from this function will be a colon ':' delimited
#   list, if the api-key is created the second element of the
#   list will be the secret.  If the api-key is being reused
#   the second element of the list will be empty
#####################################################################
function ccloud::maybe_create_credentials_resource() {
  SERVICE_ACCOUNT_ID=$1
  RESOURCE=$2

  local KEY=$(ccloud::find_credentials_resource $SERVICE_ACCOUNT_ID $RESOURCE)
  [[ -z $KEY ]] && {
    ccloud::create_credentials_resource $SERVICE_ACCOUNT_ID $RESOURCE
  } || {
    echo "$KEY:"; # the secret cannot be retrieved from a found key, caller needs to handle this
    return 0
  }
}

function ccloud::find_ksqldb_app() {
  KSQLDB_NAME=$1
  CLUSTER=$2

  local FOUND_APP=$(confluent ksql cluster list -o json | jq -c -r 'map(select((.name == "'"$KSQLDB_NAME"'") and (.kafka == "'"$CLUSTER"'")))')
  local FOUND_COUNT=$(echo "$FOUND_APP" | jq 'length')
  [[ $FOUND_COUNT -ne 0 ]] && {
      echo "$FOUND_APP" | jq -r '.[].id'
      return 0
    } || {
      return 1
    }
}

function ccloud::create_ksqldb_app() {
  KSQLDB_NAME=$1
  CLUSTER=$2
  # colon deliminated credentials (APIKEY:APISECRET)
  local ksqlDB_kafka_creds=$3
  local kafka_api_key=$(echo $ksqlDB_kafka_creds | cut -d':' -f1)
  local kafka_api_secret=$(echo $ksqlDB_kafka_creds | cut -d':' -f2)

  KSQLDB=$(confluent ksql cluster create --cluster $CLUSTER --api-key "$kafka_api_key" --api-secret "$kafka_api_secret" --csu 1 -o json "$KSQLDB_NAME" | jq -r ".id")
  echo $KSQLDB

  return 0
}
function ccloud::maybe_create_ksqldb_app() {
  KSQLDB_NAME=$1
  CLUSTER=$2
  # colon deliminated credentials (APIKEY:APISECRET)
  local ksqlDB_kafka_creds=$3

  APP_ID=$(ccloud::find_ksqldb_app $KSQLDB_NAME $CLUSTER)
  if [ $? -eq 0 ]
  then
    echo $APP_ID
  else
    ccloud::create_ksqldb_app "$KSQLDB_NAME" "$CLUSTER" "$ksqlDB_kafka_creds"
  fi

  return 0
}

function ccloud::create_acl() {
  local -i curr_wait=0
  local output

  # retry: a service account created a few seconds ago may not be known by the cluster yet
  until output=$(confluent kafka acl create --allow --cluster "$CLUSTER" "$@" 2>&1)
  do
    if (( curr_wait >= 120 ))
    then
      echo "ERROR: could not create ACL $*: $output"
      return 1
    fi
    curr_wait=$((curr_wait+5))
    sleep 5
  done
}

function ccloud::create_acls_all_resources_full_access() {
  SERVICE_ACCOUNT_ID=$1
  local pids=()
  local pid
  local failed=0

  # the ACLs are independent: create them concurrently
  ccloud::create_acl --service-account $SERVICE_ACCOUNT_ID --operations CREATE,DELETE,WRITE,READ,DESCRIBE,DESCRIBE_CONFIGS,ALTER_CONFIGS --topic '*' &
  pids+=($!)
  ccloud::create_acl --service-account $SERVICE_ACCOUNT_ID --operations READ,WRITE,CREATE,DESCRIBE --consumer-group '*' &
  pids+=($!)
  ccloud::create_acl --service-account $SERVICE_ACCOUNT_ID --operations DESCRIBE,WRITE --transactional-id '*' &
  pids+=($!)
  ccloud::create_acl --service-account $SERVICE_ACCOUNT_ID --operations IDEMPOTENT-WRITE,DESCRIBE --cluster-scope &
  pids+=($!)

  for pid in "${pids[@]}"
  do
    wait $pid || failed=1
  done

  return $failed
}

function ccloud::delete_acls_ccloud_stack() {
  SERVICE_ACCOUNT_ID=$1
  # Setting default QUIET=false to surface potential errors
  QUIET="${QUIET:-false}"
  [[ $QUIET == "true" ]] &&
    local REDIRECT_TO="/dev/null" ||
    local REDIRECT_TO="/dev/tty"

  echo "Deleting ACLs for service account ID $SERVICE_ACCOUNT_ID"

  confluent kafka acl delete --allow --service-account $SERVICE_ACCOUNT_ID --operations CREATE,DELETE,WRITE,READ,DESCRIBE,DESCRIBE_CONFIGS,ALTER_CONFIGS --topic '*' &>"$REDIRECT_TO"

  confluent kafka acl delete --allow --service-account $SERVICE_ACCOUNT_ID --operations READ,WRITE,CREATE,DESCRIBE --consumer-group '*' &>"$REDIRECT_TO"

  confluent kafka acl delete --allow --service-account $SERVICE_ACCOUNT_ID --operations DESCRIBE,WRITE --transactional-id '*' &>"$REDIRECT_TO"

  confluent kafka acl delete --allow --service-account $SERVICE_ACCOUNT_ID --operations IDEMPOTENT-WRITE,DESCRIBE --cluster-scope &>"$REDIRECT_TO"

  return 0
}

function ccloud::validate_ccloud_config() {
  [ -z "$1" ] && {
    echo "ccloud::validate_ccloud_config expects one parameter (configuration file with Confluent Cloud connection information)"
    exit 1
  }

  local cfg_file="$1"
  local bootstrap=$(grep "bootstrap\.servers" "$cfg_file" | cut -d'=' -f2-)
  [ -z "$bootstrap" ] && {
    echo "ERROR: Cannot read the 'bootstrap.servers' key-value pair from $cfg_file."
    exit 1;
  }
  return 0;
}

function ccloud::validate_ksqldb_up() {
  [ -z "$1" ] && {
    echo "ccloud::validate_ksqldb_up expects one parameter (ksqldb endpoint)"
    exit 1
  }

  [ $# -gt 1 ] && echo "WARN: ccloud::validate_ksqldb_up function expects one parameter"

  local ksqldb_endpoint=$1

  ccloud::validate_logged_in_cli || exit 1

  local ksqldb_meta=$(confluent ksql cluster list -o json | jq -r 'map(select(.endpoint == "'"$ksqldb_endpoint"'")) | .[]')

  local ksqldb_appid=$(echo "$ksqldb_meta" | jq -r '.id')
  if [[ "$ksqldb_appid" == "" ]]; then
    echo "ERROR: Confluent Cloud ksqlDB endpoint $ksqldb_endpoint is not found. Provision a ksqlDB cluster via the Confluent Cloud UI and add the configuration parameter ksql.endpoint and ksql.basic.auth.user.info into your Confluent Cloud configuration file at $ccloud_config_file and try again."
    exit 1
  fi

  local ksqldb_status=$(echo "$ksqldb_meta" | jq -r '.status')
  if [[ $ksqldb_status != "UP" ]]; then
    echo "ERROR: Confluent Cloud ksqlDB endpoint $ksqldb_endpoint with id $ksqlDBAppId is not in UP state. Troubleshoot and try again."
    exit 1
  fi

  return 0
}

function ccloud::validate_azure_account() {
  AZBLOB_STORAGE_ACCOUNT=$1

  if [[ "$AZBLOB_STORAGE_ACCOUNT" == "default" ]]; then
    echo "ERROR: Azure Blob storage account name cannot be 'default'. Verify the value of the storage account name (did you create one?) in config/demo.cfg, as specified by the parameter AZBLOB_STORAGE_ACCOUNT, and try again."
    exit 1
  fi

  exists=$(az storage account check-name --name $AZBLOB_STORAGE_ACCOUNT | jq -r .reason)
  if [[ "$exists" != "AlreadyExists" ]]; then
    echo "ERROR: Azure Blob storage account name $AZBLOB_STORAGE_ACCOUNT does not exist. Check the value of STORAGE_PROFILE in config/demo.cfg and try again."
    exit 1
  fi
  export AZBLOB_ACCOUNT_KEY=$(az storage account keys list --account-name $AZBLOB_STORAGE_ACCOUNT | jq -r '.[0].value')
  if [[ "$AZBLOB_ACCOUNT_KEY" == "" ]]; then
    echo "ERROR: Cannot get the key for Azure Blob storage account name $AZBLOB_STORAGE_ACCOUNT. Check the value of STORAGE_PROFILE in config/demo.cfg, and your key, and try again."
    exit 1
  fi

  return 0
}

function ccloud::validate_credentials_ksqldb() {
  ksqldb_endpoint=$1
  ccloud_config_file=$2
  credentials=$3

  response=$(curl ${ksqldb_endpoint}/info \
             -H "Content-Type: application/vnd.ksql.v1+json; charset=utf-8" \
             --silent \
             -u $credentials)
  if [[ "$response" =~ "Unauthorized" ]]; then
    echo "ERROR: Authorization failed to the ksqlDB cluster. Check your ksqlDB credentials set in the configuration parameter ksql.basic.auth.user.info in your Confluent Cloud configuration file at $ccloud_config_file and try again."
    exit 1
  fi

  echo "Validated credentials to Confluent Cloud ksqlDB at $ksqldb_endpoint"
  return 0
}

function ccloud::create_connector() {
  file=$1

  echo -e "\nCreating connector from $file\n"

  # About the Confluent CLI command 'confluent connect cluster create':
  # - Typical usage of this CLI would be 'confluent connect cluster create --config-file <filename>'
  # - However, in this example, the connector's configuration file contains parameters that need to be first substituted
  #   so the CLI command includes eval and heredoc.
  # - The '-vvv' is added for verbose output
  confluent connect cluster create -vvv --config <(eval "cat <<EOF
$(<$file)
EOF
")
  if [[ $? != 0 ]]; then
    echo "ERROR: Exit status was not 0 while creating connector from $file.  Please troubleshoot and try again"
    exit 1
  fi

  return 0
}

function ccloud::validate_connector_up() {
  confluent connect cluster list -o json | jq -e 'map(select(.name == "'"$1"'" and .status == "RUNNING")) | .[]' > /dev/null 2>&1
}

function ccloud::wait_for_connector_up() {
  connectorName=$1
  maxWait=$2

  echo "Waiting up to $maxWait seconds for connector $filename ($connectorName) to be RUNNING"
  ccloud::retry $maxWait ccloud::validate_connector_up $connectorName || exit 1
  echo "Connector $filename ($connectorName) is RUNNING"

  return 0
}


function ccloud::validate_ccloud_ksqldb_endpoint_ready() {
  KSQLDB_ENDPOINT=$1

  STATUS=$(confluent ksql cluster list -o json | jq -r 'map(select(.endpoint == "'"$KSQLDB_ENDPOINT"'")) | .[].status' | grep UP)
  if [[ "$STATUS" == "" ]]; then
    return 1
  fi

  return 0
}

function ccloud::validate_ccloud_cluster_ready() {
  confluent kafka topic list --cluster "$CLUSTER" #&>/dev/null
  return $?
}

# cluster is ready AND the API key in CLUSTER_CREDS is usable (propagated), which is what clients and
# connectors need. Falls back to ccloud::validate_ccloud_cluster_ready when the key cannot be checked
function ccloud::validate_ccloud_cluster_api_key_ready() {
  local api_key="${CLUSTER_CREDS%%:*}"
  local api_secret="${CLUSTER_CREDS#*:}"

  if [ -z "$CLUSTER_REST_ENDPOINT" ] || [ -z "$api_secret" ]
  then
    ccloud::validate_ccloud_cluster_ready
    return $?
  fi

  # 401 until the key is propagated; 403 means authenticated but no ACL yet, which is fine
  local http_code=$(curl -s -o /dev/null -w '%{http_code}' -u "$api_key:$api_secret" "$CLUSTER_REST_ENDPOINT/kafka/v3/clusters/$CLUSTER/topics")
  [ "$http_code" == "200" ] || [ "$http_code" == "403" ]
}

# runs in the background from ccloud::create_ccloud_stack: Schema Registry only depends on the environment
# and the service account. Results are written as shell assignments in $1
function ccloud::setup_schema_registry() {
  local output_file="$1"
  local need_role_binding="$2"
  local sr_creds="$SCHEMA_REGISTRY_CREDS"
  local sr_json=""
  local -i curr_wait=0
  local sr_created_for_user=0

  # Schema Registry of a brand new environment may not be available right away
  until sr_json=$(confluent schema-registry cluster describe --environment "$ENVIRONMENT" -o json 2>/dev/null) && [ -n "$(echo "$sr_json" | jq -r '.cluster // empty')" ]
  do
    if (( curr_wait >= 300 ))
    then
      echo "ERROR: Schema Registry of environment $ENVIRONMENT is not available after $curr_wait seconds"
      return 1
    fi
    curr_wait=$((curr_wait+5))
    sleep 5
  done
  local sr_cluster=$(echo "$sr_json" | jq -r '.cluster')
  local sr_endpoint=$(echo "$sr_json" | jq -r '.endpoint_url')

  if [[ -z "$sr_creds" ]]
  then
    # always a new key: the secret of an existing one cannot be retrieved, and looking for it means
    # listing every key of the org (slow)
    if [ -n "$SERVICE_ACCOUNT_ID" ]
    then
      sr_creds=$(ccloud::create_credentials_resource $SERVICE_ACCOUNT_ID $sr_cluster)
    else
      # owned by the logged-in user (who could create the role binding of a service account, so has the access):
      # no service account left behind. Found again with 'playground cloud-resources ccloud list'
      sr_creds=$(confluent api-key create --resource "$sr_cluster" --environment "$ENVIRONMENT" $(ccloud_api_key_expires_at_flags "$(ccloud_api_key_lifetime_days)") --description "kafka-docker-playground SCHEMA_REGISTRY_CREDS (${USER})" -o json | jq -r '"\(.api_key):\(.api_secret)"')
      sr_created_for_user=1
    fi
    if [[ -z "${sr_creds%%:*}" ]] || [[ "${sr_creds%%:*}" == "null" ]]
    then
      echo "ERROR: Could not create an API key for Schema Registry $sr_cluster"
      return 1
    fi
  fi

  if [ "$need_role_binding" == "1" ] && [ "$SERVICE_ACCOUNT_ID" != "" ]
  then
    log "Adding ResourceOwner RBAC role for all subjects"
    confluent iam rbac role-binding create --principal User:$SERVICE_ACCOUNT_ID --role ResourceOwner --environment $ENVIRONMENT --schema-registry-cluster $sr_cluster --resource "Subject:*" || true
  fi

  if [[ -z "$SCHEMA_REGISTRY_CREDS" ]] && [[ -n "${sr_creds#*:}" ]]
  then
    # wait for the new API key to be propagated: 401 until then, 403 means authenticated but the role
    # binding is not effective yet
    curr_wait=0
    until [[ "$(curl -s -o /dev/null -w '%{http_code}' -u "$sr_creds" "$sr_endpoint/subjects")" =~ ^(200|403)$ ]]
    do
      if (( curr_wait >= 300 ))
      then
        echo "ERROR: Schema Registry API key ${sr_creds%%:*} is not usable after $curr_wait seconds"
        return 1
      fi
      curr_wait=$((curr_wait+5))
      sleep 5
    done
  fi

  {
    printf 'SCHEMA_REGISTRY=%q\n' "$sr_cluster"
    printf 'SCHEMA_REGISTRY_ENDPOINT=%q\n' "$sr_endpoint"
    printf 'SCHEMA_REGISTRY_CREDS=%q\n' "$sr_creds"
    printf 'SCHEMA_REGISTRY_CREDS_CREATED_FOR_USER=%q\n' "${sr_created_for_user:-0}"
  } > "$output_file"
}

function ccloud::validate_topic_exists() {
  topic=$1

  confluent kafka topic describe $topic &>/dev/null
  return $?
}

function ccloud::validate_subject_exists() {
  subject=$1
  sr_url=$2
  sr_credentials=$3

  curl --silent -u $sr_credentials $sr_url/subjects/$subject/versions/latest | jq -r ".subject" | grep $subject > /dev/null
  return $?
}

function ccloud::login_cli(){
  URL=$1
  EMAIL=$2
  PASSWORD=$3

  ccloud::validate_expect_installed

  echo -e "\n# Login"
  OUTPUT=$(
  expect <<END
    log_user 1
    spawn confluent login --url $URL --prompt -vvvv
    expect "Email: "
    send "$EMAIL\r";
    expect "Password: "
    send "$PASSWORD\r";
    expect "Logged in as "
    set result $expect_out(buffer)
END
  )
  echo "$OUTPUT"
  if [[ ! "$OUTPUT" =~ "Logged in as" ]]; then
    echo "Failed to log into your cluster. Please check all parameters and run again."
  fi

  return 0
}

function ccloud::get_service_account() {

  [ -z "$1" ] && {
    echo "ccloud::get_service_account expects one parameter (API Key)"
    exit 1
  }

  [ $# -gt 1 ] && echo "WARN: ccloud::get_service_account function expects one parameter, received two"

  local key="$1"

  serviceAccount=$(confluent api-key list -o json | jq -r -c 'map(select((.key == "'"$key"'"))) | .[].owner')
  if [[ "$serviceAccount" == "" ]]; then
    echo "ERROR: Could not associate key $key to a service account. Verify your credentials, ensure the API key has a set resource type, and try again."
    exit 1
  fi
  if ! [[ "$serviceAccount" =~ ^sa-[a-z0-9]+$ ]]; then
    echo "ERROR: $serviceAccount value is not a valid value for a service account. Verify your credentials, ensure the API key has a set resource type, and try again."
    exit 1
  fi

  echo "$serviceAccount"

  return 0
}

function ccloud::create_acls_connector() {
  serviceAccount=$1

  confluent kafka acl create --allow --service-account $serviceAccount --operations DESCRIBE --cluster-scope
  confluent kafka acl create --allow --service-account $serviceAccount --operations CREATE,WRITE --prefix --topic dlq-lcc
  confluent kafka acl create --allow --service-account $serviceAccount --operations READ --prefix --consumer-group connect-lcc

  return 0
}

function ccloud::create_acls_control_center() {
  serviceAccount=$1

  echo "Confluent Control Center: creating _confluent-command and ACLs for service account $serviceAccount"
  confluent kafka topic create _confluent-command --partitions 1

  confluent kafka acl create --allow --service-account $serviceAccount --operations WRITE,READ,CREATE --topic _confluent --prefix

  confluent kafka acl create --allow --service-account $serviceAccount --operations READ,WRITE,CREATE --consumer-group _confluent --prefix

  return 0
}


function ccloud::create_acls_replicator() {
  serviceAccount=$1
  topic=$2

  confluent kafka acl create --allow --service-account $serviceAccount --operations CREATE,WRITE,READ,DESCRIBE,DESCRIBE_CONFIGS,ALTER-CONFIGS,DESCRIBE --topic $topic

  return 0
}

function ccloud::create_acls_connect_topics() {
  serviceAccount=$1

  echo "Connect: creating topics and ACLs for service account $serviceAccount"

  TOPIC=connect-demo-configs
  confluent kafka topic create $TOPIC --partitions 1 --config "cleanup.policy=compact"
  confluent kafka acl create --allow --service-account $serviceAccount --operations WRITE,READ --topic $TOPIC --prefix

  TOPIC=connect-demo-offsets
  confluent kafka topic create $TOPIC --partitions 6 --config "cleanup.policy=compact"
  confluent kafka acl create --allow --service-account $serviceAccount --operations WRITE,READ --topic $TOPIC --prefix

  TOPIC=connect-demo-statuses
  confluent kafka topic create $TOPIC --partitions 3 --config "cleanup.policy=compact"
  confluent kafka acl create --allow --service-account $serviceAccount --operations WRITE,READ  --topic $TOPIC --prefix

  for TOPIC in _confluent-monitoring _confluent-command ; do
    confluent kafka topic create $TOPIC --partitions 1 &>/dev/null
    confluent kafka acl create --allow --service-account $serviceAccount --operations WRITE,READ  --topic $TOPIC --prefix
  done

  confluent kafka acl create --allow --service-account $serviceAccount --operations READ --consumer-group connect-cloud

  echo "Connectors: creating topics and ACLs for service account $serviceAccount"
  confluent kafka acl create --allow --service-account $serviceAccount --operations READ --consumer-group connect-replicator
  confluent kafka acl create --allow --service-account $serviceAccount --operations DESCRIBE --cluster-scope

  return 0
}

function ccloud::validate_ccloud_stack_up() {
  CLOUD_KEY=$1
  CCLOUD_CONFIG_FILE=$2
  enable_ksqldb=$3

  if [ -z "$enable_ksqldb" ]; then
    enable_ksqldb=true
  fi

  ccloud::validate_environment_set || exit 1
  ccloud::set_kafka_cluster_use_from_api_key "$CLOUD_KEY" || exit 1
  ccloud::validate_schema_registry_up "$SCHEMA_REGISTRY_BASIC_AUTH_USER_INFO" "$SCHEMA_REGISTRY_URL" || exit 1
  if $enable_ksqldb ; then
    ccloud::validate_ksqldb_up "$KSQLDB_ENDPOINT" || exit 1
    ccloud::validate_credentials_ksqldb "$KSQLDB_ENDPOINT" "$CCLOUD_CONFIG_FILE" "$KSQLDB_BASIC_AUTH_USER_INFO" || exit 1
  fi
}

function ccloud::validate_environment_set() {
  confluent environment list | grep '*' &>/dev/null || {
    echo "ERROR: could not determine if environment is set. Run 'confluent environment list' and set 'confluent environment use' and try again"
    exit 1
  }

  return 0
}

function ccloud::set_kafka_cluster_use_from_api_key() {
  [ -z "$1" ] && {
    echo "ccloud::set_kafka_cluster_use_from_api_key expects one parameter (API Key)"
    exit 1
  }

  [ $# -gt 1 ] && echo "WARN: ccloud::set_kafka_cluster_use_from_api_key function expects one parameter, received two"

  local key="$1"

  local kafkaCluster=$(confluent api-key list -o json | jq -r -c 'map(select((.key == "'"$key"'" and .resource_type == "kafka"))) | .[].resource')
  if [[ "$kafkaCluster" == "" ]]; then
    echo "ERROR: Could not associate key $key to a Confluent Cloud Kafka cluster. Verify your credentials, ensure the API key has a set resource type, and try again."
    exit 1
  fi

  confluent kafka cluster use $kafkaCluster
  local endpoint=$(confluent kafka cluster describe $kafkaCluster -o json | jq -r ".endpoint" | cut -c 12-)
  echo -e "\nAssociated key $key to Confluent Cloud Kafka cluster $kafkaCluster at $endpoint"

  return 0
}

###
# Deprecated 10/28/2020, use ccloud::set_kafka_cluster_use_from_api_key
###
function ccloud::set_kafka_cluster_use() {
  echo "WARN: set_kafka_cluster_use is deprecated, use ccloud::set_kafka_cluster_use_from_api_key"
  ccloud::set_kafka_cluster_use_from_api_key "$@"
}


#
# ccloud-stack documentation:
# https://docs.confluent.io/platform/current/tutorials/examples/ccloud/docs/ccloud-stack.html
#
function ccloud::create_ccloud_stack() {
  ccloud::validate_version_cli $CLI_MIN_VERSION || exit 1
  QUIET="${QUIET:-false}"
  REPLICATION_FACTOR=${REPLICATION_FACTOR:-3}
  enable_ksqldb=${1:-false}
  EXAMPLE=${EXAMPLE:-ccloud-stack-function}
  CHECK_CREDIT_CARD="${CHECK_CREDIT_CARD:-false}"

  # Check if credit card is on file, which is required for cluster creation
  if $CHECK_CREDIT_CARD && [[ $(confluent admin payment describe) =~ "not found" ]]; then
    echo "ERROR: No credit card on file. Add a payment method and try again."
    echo "If you are using a cloud provider's Marketplace, see documentation for a workaround: https://docs.confluent.io/platform/current/tutorials/examples/ccloud/docs/ccloud-stack.html#running-with-marketplace"
    exit 1
  fi

  # VINC: added
  # a service account is needed when the Kafka API key has to be created (new stack, with its ACLs). A missing
  # SCHEMA_REGISTRY_CREDS alone gets an API key owned by the logged-in user instead (ccloud::setup_schema_registry):
  # a new pg-<user>-app-* service account on every bootstrap was never deleted outside CI. In CI, where the cleanup
  # deletes those service accounts with their keys, a service account is still used.
  local need_role_binding=0
  if [[ -z "$CLUSTER_CREDS" ]] || { [[ -z "$SCHEMA_REGISTRY_CREDS" ]] && [ -n "$GITHUB_RUN_NUMBER" ]; }
  then
    need_role_binding=1
    if [[ -z "$SERVICE_ACCOUNT_ID" ]]; then
      # Service Account is not received so it will be created
      local RANDOM_NUM=$((1 + RANDOM % 1000000))
      SERVICE_NAME=${SERVICE_NAME:-"pg-${USER}-app-$RANDOM_NUM"}
      SERVICE_ACCOUNT_ID=$(ccloud::create_service_account $SERVICE_NAME)
    fi

    if [[ "$SERVICE_NAME" == "" ]]; then
      echo "ERROR: SERVICE_NAME is not defined. If you are providing the SERVICE_ACCOUNT_ID to this function please also provide the SERVICE_NAME"
      exit 1
    fi

    echo "Creating Confluent Cloud stack for service account $SERVICE_NAME, ID: $SERVICE_ACCOUNT_ID."
  fi

  local environment_created=0
  if [[ -z "$ENVIRONMENT" ]];
  then
    # Environment is not received so it will be created
    MAX_LENGTH=64
    ENVIRONMENT_NAME=${ENVIRONMENT_NAME:-"pg-${USER}-$SERVICE_ACCOUNT_ID-$EXAMPLE"}
    if [ ${#ENVIRONMENT_NAME} -gt $MAX_LENGTH ]
    then
      ENVIRONMENT_NAME=$(echo $ENVIRONMENT_NAME | cut -c 1-$MAX_LENGTH)
    fi

    ENVIRONMENT=$(ccloud::create_and_use_environment $ENVIRONMENT_NAME)
    (($? != 0)) && { echo "$ENVIRONMENT"; exit 1; }
    environment_created=1
  else
    confluent environment use $ENVIRONMENT || exit 1
  fi

  # Schema Registry does not depend on the Kafka cluster: set it up in the background meanwhile
  local sr_output_file=$(mktemp)
  ccloud::setup_schema_registry "$sr_output_file" $need_role_binding &
  local sr_pid=$!

  CLUSTER_NAME=${CLUSTER_NAME:-"pg-${USER}-cluster-$SERVICE_ACCOUNT_ID"}
  CLUSTER_CLOUD="${CLUSTER_CLOUD:-aws}"
  CLUSTER_REGION="${CLUSTER_REGION:-us-west-2}"
  CLUSTER_TYPE="${CLUSTER_TYPE:-basic}"
  if [ $environment_created -eq 1 ] && [[ -z "$CLUSTER_CREDS" ]]
  then
    # nothing to look for in a brand new environment
    CLUSTER=$(ccloud::create_and_use_cluster "$CLUSTER_NAME" $CLUSTER_CLOUD $CLUSTER_REGION $CLUSTER_TYPE)
  else
    CLUSTER=$(ccloud::maybe_create_and_use_cluster "$CLUSTER_NAME" $CLUSTER_CLOUD $CLUSTER_REGION $CLUSTER_TYPE)
  fi
  (($? != 0)) && { echo "$CLUSTER"; exit 1; }
  if [[ "$CLUSTER" == "" ]] ; then
    echo "Kafka cluster id is empty"
    echo "ERROR: Could not create cluster. Please troubleshoot."
    exit 1
  fi

  local cluster_json=$(confluent kafka cluster describe $CLUSTER -o json)
  endpoint=$(echo "$cluster_json" | jq -r ".endpoint")
  if [[ $endpoint == "SASL_SSL://"* ]]
  then
    BOOTSTRAP_SERVERS=$(echo "$endpoint" | cut -c 12-)
  else
    BOOTSTRAP_SERVERS="$endpoint"
  fi
  # also used by ccloud::generate_configs
  CLUSTER_REST_ENDPOINT=$(echo "$cluster_json" | jq -r ".rest_endpoint // empty")

  NEED_ACLS=0
  # VINC: added
  if [[ -z "$CLUSTER_CREDS" ]]
  then
    # always a new key: the secret of an existing one cannot be retrieved, and looking for it means
    # listing every key of the org (slow)
    CLUSTER_CREDS=$(ccloud::create_credentials_resource $SERVICE_ACCOUNT_ID $CLUSTER)
    NEED_ACLS=1
  fi

  MAX_WAIT=720
  if [[ $NEED_ACLS -eq 1 ]]
  then
    echo ""
    echo "Waiting up to $MAX_WAIT seconds for Confluent Cloud cluster $CLUSTER to be ready and its new API key to be usable"
    ccloud::retry $MAX_WAIT ccloud::validate_ccloud_cluster_api_key_ready || exit 1

    ccloud::create_acls_all_resources_full_access $SERVICE_ACCOUNT_ID || exit 1
  elif ! ccloud::validate_ccloud_cluster_api_key_ready
  then
    echo ""
    echo "Waiting up to $MAX_WAIT seconds for Confluent Cloud cluster $CLUSTER to be ready"
    ccloud::retry $MAX_WAIT ccloud::validate_ccloud_cluster_ready || exit 1
  fi

  if ! wait $sr_pid
  then
    rm -f "$sr_output_file"
    echo "ERROR: Could not set up Schema Registry. Please troubleshoot."
    exit 1
  fi
  source "$sr_output_file"
  rm -f "$sr_output_file"

  # done after the background Schema Registry setup, so that no concurrent confluent CLI call can
  # overwrite the active cluster in the CLI config
  confluent kafka cluster use $CLUSTER

  if $enable_ksqldb ; then
    KSQLDB_NAME=${KSQLDB_NAME:-"demo-ksqldb-$SERVICE_ACCOUNT_ID"}
    KSQLDB=$(ccloud::maybe_create_ksqldb_app "$KSQLDB_NAME" $CLUSTER "$CLUSTER_CREDS")
    KSQLDB_ENDPOINT=$(confluent ksql cluster describe $KSQLDB -o json | jq -r ".endpoint")
    KSQLDB_CREDS=$(ccloud::maybe_create_credentials_resource $SERVICE_ACCOUNT_ID $KSQLDB)
    confluent ksql cluster configure-acls $KSQLDB
  fi

  KAFKA_API_KEY=`echo $CLUSTER_CREDS | awk -F: '{print $1}'`
  KAFKA_API_SECRET=`echo $CLUSTER_CREDS | awk -F: '{print $2}'`
  # FIX THIS: added by me
  confluent api-key store "$KAFKA_API_KEY" "$KAFKA_API_SECRET" --resource ${CLUSTER} --force
  confluent api-key use $KAFKA_API_KEY --resource ${CLUSTER}

  if [[ -z "$SKIP_CONFIG_FILE_WRITE" ]]; then
    if [[ -z "$CCLOUD_CONFIG_FILE" ]]; then
      CCLOUD_CONFIG_FILE="/tmp/tmp.config"
    fi

    cat <<EOF > $CCLOUD_CONFIG_FILE
# --------------------------------------
# Confluent Cloud connection information
# --------------------------------------
# ENVIRONMENT ID: ${ENVIRONMENT}
# SERVICE ACCOUNT ID: ${SERVICE_ACCOUNT_ID}
# KAFKA CLUSTER ID: ${CLUSTER}
# SCHEMA REGISTRY CLUSTER ID: ${SCHEMA_REGISTRY}
EOF
    if $enable_ksqldb ; then
      cat <<EOF >> $CCLOUD_CONFIG_FILE
# KSQLDB APP ID: ${KSQLDB}
EOF
    fi
    cat <<EOF >> $CCLOUD_CONFIG_FILE
# --------------------------------------
sasl.mechanism=PLAIN
security.protocol=SASL_SSL
bootstrap.servers=${BOOTSTRAP_SERVERS}
sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required username='${KAFKA_API_KEY}' password='${KAFKA_API_SECRET}';
basic.auth.credentials.source=USER_INFO
schema.registry.url=${SCHEMA_REGISTRY_ENDPOINT}
basic.auth.user.info=`echo $SCHEMA_REGISTRY_CREDS | awk -F: '{print $1}'`:`echo $SCHEMA_REGISTRY_CREDS | awk -F: '{print $2}'`
replication.factor=${REPLICATION_FACTOR}
EOF
    if $enable_ksqldb ; then
      cat <<EOF >> $CCLOUD_CONFIG_FILE
ksql.endpoint=${KSQLDB_ENDPOINT}
ksql.basic.auth.user.info=`echo $KSQLDB_CREDS | awk -F: '{print $1}'`:`echo $KSQLDB_CREDS | awk -F: '{print $2}'`
EOF
    fi
  fi

  return 0
}

function ccloud::destroy_ccloud_stack() {
  if [ $# -eq 0 ];then
    echo "ccloud::destroy_ccloud_stack requires a single parameter, the service account id."
    exit 1
  fi

  SERVICE_ACCOUNT_ID=$1
  ENVIRONMENT=${ENVIRONMENT:-$(ccloud::get_environment_id_from_service_id $SERVICE_ACCOUNT_ID)}

  confluent environment use $ENVIRONMENT || exit 1

  PRESERVE_ENVIRONMENT="${PRESERVE_ENVIRONMENT:-false}"

  ENVIRONMENT_NAME_PREFIX=${ENVIRONMENT_NAME_PREFIX:-"pg-${USER}-$SERVICE_ACCOUNT_ID"}
  CLUSTER_NAME=${CLUSTER_NAME:-"pg-${USER}-cluster-$SERVICE_ACCOUNT_ID"}
  CCLOUD_CONFIG_FILE=${CCLOUD_CONFIG_FILE:-"/tmp/tmp.config"}
  KSQLDB_NAME=${KSQLDB_NAME:-"demo-ksqldb-$SERVICE_ACCOUNT_ID"}

  # Setting default QUIET=false to surface potential errors
  QUIET="${QUIET:-false}"
  [[ $QUIET == "true" ]] &&
    local REDIRECT_TO="/dev/null" ||
    local REDIRECT_TO="/dev/tty"

  echo "Destroying Confluent Cloud stack associated to service account id $SERVICE_ACCOUNT_ID"

  # Delete associated ACLs
  ccloud::delete_acls_ccloud_stack $SERVICE_ACCOUNT_ID

  ksqldb_id_found=$(confluent ksql cluster list -o json | jq -r 'map(select(.name == "'"$KSQLDB_NAME"'")) | .[].id')
  if [[ $ksqldb_id_found != "" ]]; then
    echo "Deleting KSQLDB: $KSQLDB_NAME : $ksqldb_id_found"
    confluent ksql cluster delete $ksqldb_id_found &> "$REDIRECT_TO"
  fi

  # Delete connectors associated to this Kafka cluster, otherwise cluster deletion fails
  local cluster_id=$(confluent kafka cluster list -o json | jq -r 'map(select(.name == "'"$CLUSTER_NAME"'")) | .[].id')
  confluent connect cluster list --cluster $cluster_id -o json | jq -r '.[].id' | xargs -I{} confluent connect cluster delete {} --force

  echo "Deleting CLUSTER: $CLUSTER_NAME : $cluster_id"
  confluent kafka cluster delete $cluster_id &> "$REDIRECT_TO"

  # Delete API keys associated to the service account
  confluent api-key list --service-account $SERVICE_ACCOUNT_ID -o json | jq -r '.[].key' | xargs -I{} confluent api-key delete {} --force

  # Delete service account
  confluent iam service-account delete $SERVICE_ACCOUNT_ID --force &>"$REDIRECT_TO"

  if [[ $PRESERVE_ENVIRONMENT == "false" ]]; then
    local environment_id=$(confluent environment list -o json | jq -r 'map(select(.name | startswith("'"$ENVIRONMENT_NAME_PREFIX"'"))) | .[].id')
    if [[ "$environment_id" == "" ]]; then
      echo "WARNING: Could not find environment with name that starts with $ENVIRONMENT_NAME_PREFIX (did you create this ccloud-stack reusing an existing environment?)"
    else
      echo "Deleting ENVIRONMENT: prefix $ENVIRONMENT_NAME_PREFIX : $environment_id"
      confluent environment delete $environment_id &> "$REDIRECT_TO"
    fi
  fi

  rm -f $CCLOUD_CONFIG_FILE

  return 0
}


function ccloud::generate_configs() {
  CCLOUD_CONFIG_FILE=$1
  if [[ -z "$CCLOUD_CONFIG_FILE" ]]; then
    CCLOUD_CONFIG_FILE=~/.ccloud/config
  fi
  if [[ ! -f "$CCLOUD_CONFIG_FILE" ]]; then
    echo "File $CCLOUD_CONFIG_FILE is not found.  Please create this properties file to connect to your Confluent Cloud cluster and then try again"
    echo "See https://docs.confluent.io/current/cloud/connect/auto-generate-configs.html for more information"
    return 1
  fi

  # log "Generating component configurations"
  # log "(If you want to run any of these components to talk to Confluent Cloud, these are the configurations to add to the properties file for each component)"

  # Set permissions
  PERM=600
  if ls --version 2>/dev/null | grep -q 'coreutils' ; then
    # GNU binutils
    PERM=$(stat -c "%a" $CCLOUD_CONFIG_FILE)
  else
    # BSD
    PERM=$(stat -f "%OLp" $CCLOUD_CONFIG_FILE)
  fi

  # Make destination
  get_kafka_docker_playground_dir
  DEST=$KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud
  mkdir -p $DEST
  ################################################################################
  # Glean parameters from the Confluent Cloud configuration file
  ################################################################################

  # Kafka cluster
  BOOTSTRAP_SERVERS=$( grep "^bootstrap.server" $CCLOUD_CONFIG_FILE | awk -F'=' '{print $2;}' )
  BOOTSTRAP_SERVERS=${BOOTSTRAP_SERVERS/\\/}
  SASL_JAAS_CONFIG=$( grep "^sasl.jaas.config" $CCLOUD_CONFIG_FILE | cut -d'=' -f2- )
  SASL_JAAS_CONFIG_PROPERTY_FORMAT=${SASL_JAAS_CONFIG/username\\=/username=}
  SASL_JAAS_CONFIG_PROPERTY_FORMAT=${SASL_JAAS_CONFIG_PROPERTY_FORMAT/password\\=/password=}
  CLOUD_KEY=$( echo $SASL_JAAS_CONFIG | awk '{print $3}' | awk -F"'" '$0=$2' )
  CLOUD_SECRET=$( echo $SASL_JAAS_CONFIG | awk '{print $4}' | awk -F"'" '$0=$2' )

  # Schema Registry
  BASIC_AUTH_CREDENTIALS_SOURCE=$( grep "^basic.auth.credentials.source" $CCLOUD_CONFIG_FILE | awk -F'=' '{print $2;}' )
  SCHEMA_REGISTRY_BASIC_AUTH_USER_INFO=$( grep "^basic.auth.user.info" $CCLOUD_CONFIG_FILE | awk -F'=' '{print $2;}' )
  SCHEMA_REGISTRY_URL=$( grep "^schema.registry.url" $CCLOUD_CONFIG_FILE | awk -F'=' '{print $2;}' )

  # ksqlDB
  KSQLDB_ENDPOINT=$( grep "^ksql.endpoint" $CCLOUD_CONFIG_FILE | awk -F'=' '{print $2;}' )
  KSQLDB_BASIC_AUTH_USER_INFO=$( grep "^ksql.basic.auth.user.info" $CCLOUD_CONFIG_FILE | awk -F'=' '{print $2;}' )

  ################################################################################
  # AK command line tools
  ################################################################################
  AK_TOOLS_DELTA=$DEST/ak-tools-ccloud.delta
  #echo "$AK_TOOLS_DELTA"
  rm -f $AK_TOOLS_DELTA
  cp $CCLOUD_CONFIG_FILE $AK_TOOLS_DELTA
  chmod $PERM $AK_TOOLS_DELTA

  ################################################################################
  # librdkafka
  ################################################################################
  LIBRDKAFKA_CONFIG=$DEST/librdkafka.delta
  #echo "$LIBRDKAFKA_CONFIG"
  rm -f $LIBRDKAFKA_CONFIG

  cat <<EOF >> $LIBRDKAFKA_CONFIG
bootstrap.servers="$BOOTSTRAP_SERVERS"
security.protocol=SASL_SSL
sasl.mechanisms=PLAIN
sasl.username="$CLOUD_KEY"
sasl.password="$CLOUD_SECRET"
schema.registry.url="$SCHEMA_REGISTRY_URL"
basic.auth.user.info="$SCHEMA_REGISTRY_BASIC_AUTH_USER_INFO"
EOF
  chmod $PERM $LIBRDKAFKA_CONFIG
  
  ################################################################################
  # ENV
  ################################################################################
  get_kafka_docker_playground_dir
  DELTA_CONFIGS_ENV=$KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/env.delta
  ENV_CONFIG=$DELTA_CONFIGS_ENV
  echo "$DELTA_CONFIGS_ENV"
  rm -f $DELTA_CONFIGS_ENV

  cat <<EOF >> $ENV_CONFIG
export BOOTSTRAP_SERVERS="$BOOTSTRAP_SERVERS"
export SASL_JAAS_CONFIG="$SASL_JAAS_CONFIG"
export SASL_JAAS_CONFIG_PROPERTY_FORMAT="$SASL_JAAS_CONFIG_PROPERTY_FORMAT"
export REPLICATOR_SASL_JAAS_CONFIG="$REPLICATOR_SASL_JAAS_CONFIG"
export BASIC_AUTH_CREDENTIALS_SOURCE="$BASIC_AUTH_CREDENTIALS_SOURCE"
export SCHEMA_REGISTRY_BASIC_AUTH_USER_INFO="$SCHEMA_REGISTRY_BASIC_AUTH_USER_INFO"
export SCHEMA_REGISTRY_URL="$SCHEMA_REGISTRY_URL"
export CLOUD_KEY="$CLOUD_KEY"
export CLOUD_SECRET="$CLOUD_SECRET"
export KSQLDB_ENDPOINT="$KSQLDB_ENDPOINT"
export KSQLDB_BASIC_AUTH_USER_INFO="$KSQLDB_BASIC_AUTH_USER_INFO"
EOF
  chmod $PERM $ENV_CONFIG

  return 0
}

##############################################
# These are some duplicate functions from
#  helper.sh to decouple the script files.  In
#  the future we can work to remove this
#  duplication if necessary
##############################################
function ccloud::retry() {
    local -r -i max_wait="$1"; shift
    local -r cmd="$@"

    local -i sleep_interval=5
    local -i curr_wait=0

    until $cmd
    do
        if (( curr_wait >= max_wait ))
        then
            echo "ERROR: Failed after $curr_wait seconds. Please troubleshoot and run again."
            return 1
        else
            curr_wait=$((curr_wait+sleep_interval))
            sleep $sleep_interval
        fi
    done
}
function ccloud::version_gt() {
  test "$(printf '%s\n' "$@" | sort -V | head -n 1)" != "$1";
}


###############
## ccloud-utils functions
## END
##############

function check_arm64_support() {
  DIR="$1"
  DOCKER_COMPOSE_FILE="$2"
  set +e
  if [ "$(uname -m)" = "arm64" ]
  then
    test=$(echo "$DOCKER_COMPOSE_FILE" | awk -F"/" '{ print $(NF-2)"/"$(NF-1) }')
    base_folder=$(echo $test | cut -d "/" -f 1)
    base_test=$(echo $test | cut -d "/" -f 2)
    if [ "$base_folder" == "reproduction-models" ]
    then
      base_test=${base_test#*-}
    fi
    
    grep "${base_test}" ${DIR}/../../scripts/arm64-support-none.txt > /dev/null
    if [ $? = 0 ]
    then
        logerror "🖥️ This example is not working with ARM64 !"
        log "It is highly recommended to use 'playground ec2 command' (https://kafka-docker-playground.io/#/playground%20ec2) to run the example on ubuntu ec2 instance"
        log "You can also run it in your browser with GitHub Codespaces (x86_64): https://codespaces.new/vdesabou/kafka-docker-playground?quickstart=1"
        log "Do you want to start the example anyway ?"
        check_if_continue
        return
    fi

    grep "${base_test}" ${DIR}/../../scripts/arm64-support-with-emulation.txt > /dev/null
    if [ $? = 0 ]
    then
        logwarn "🖥️ This example is working with ARM64 but requires emulation"
        return
    fi

    log "🖥️ This example should work natively with ARM64"
  fi
  set -e
}

# print the value of <section>.<key> from an ini file written by ini_save, same result as ini_load
function ini_file_get () {
  local ini_file="$1"
  local section="${2%%.*}"
  local key="${2#*.}"

  awk -v section="[$section]" -v key="$key" '
    /^\[.+\]/ { in_section = ($0 == section); next }
    in_section && index($0, key " = ") == 1 { print substr($0, length(key) + 4); exit }
  ' "$ini_file"
}

# set (3 args) or delete (2 args) <section>.<key> in an ini file written by ini_save, same result as
# ini_load + ini_save but without spawning the generated CLI. Values are passed through ENVIRON, as
# awk -v would interpret backslashes
function ini_file_update () {
  local ini_file="$1"
  local section="${2%%.*}"
  local key="${2#*.}"
  local delete="true"
  if [ $# -eq 3 ]
  then
    delete="false"
  fi
  local tmp_file
  touch "$ini_file"
  tmp_file=$(mktemp "${ini_file}.XXXXXX") || return 1

  INI_SECTION="[$section]" INI_KEY="$key" INI_VALUE="$3" INI_DELETE="$delete" awk '
    BEGIN { section = ENVIRON["INI_SECTION"]; key = ENVIRON["INI_KEY"]; line = key " = " ENVIRON["INI_VALUE"]; done = (ENVIRON["INI_DELETE"] == "true") }
    # blank lines separate sections: hold them so that a missing key is appended at the end of its section
    /^[[:space:]]*$/ { blanks++; next }
    /^\[.+\]/ {
      if (in_section && !done) { print line; done = 1 }
      for (; blanks > 0; blanks--) print ""
      in_section = ($0 == section); seen = seen || in_section; print; next
    }
    in_section && index($0, key " = ") == 1 { if (!done) { print line; done = 1 } next }
    { for (; blanks > 0; blanks--) print ""; print }
    END {
      if (!done) {
        if (!seen) { if (NR > 0) print ""; print section }
        print line
      }
    }
  ' "$ini_file" > "$tmp_file" && mv "$tmp_file" "$ini_file"
}

function playground() {
  verbose_begin
  local playground_cli
  if [[ $(type -f playground 2>&1) =~ "not found" ]]
  then
    if [ -f ../../scripts/cli/playground ]
    then
      playground_cli=../../scripts/cli/playground
    elif [ -f ../../../scripts/cli/playground ]
    then
      playground_cli=../../../scripts/cli/playground
    else
      logerror "🔍 playground command not found, add it to your PATH https://kafka-docker-playground.io/#/cli?id=🦶-setup-path"
      exit 1
    fi
  else
    playground_cli=$(which playground)
  fi

  # 'state get' and 'config get' are called very often: read the ini file directly instead of spawning the
  # generated CLI (~130ms per call, mostly spent parsing the script)
  local ini_file=""
  if [ $# -eq 3 ] && [ "$2" == "get" ] && [[ "$3" == *.* ]]
  then
    case "$1" in
      state) ini_file="${playground_cli%/*}/../../playground.ini" ;;
      config) ini_file="${playground_cli%/*}/../../playground_config.ini" ;;
    esac
  fi

  # same for 'state set' and 'state del', called ~10 times by set_profiles alone
  local state_update=""
  if [ "$1" == "state" ] && [[ "$3" == *.* ]] && { { [ $# -eq 4 ] && [ "$2" == "set" ]; } || { [ $# -eq 3 ] && [ "$2" == "del" ]; }; }
  then
    state_update="${playground_cli%/*}/../../playground.ini"
  fi

  if [ -n "$ini_file" ] && [ -f "$ini_file" ]
  then
    ini_file_get "$ini_file" "$3"
  elif [ -n "$state_update" ] && [ -f "$state_update" ]
  then
    shift 2
    ini_file_update "$state_update" "$@"
  else
    "$playground_cli" "$@"
  fi
  verbose_end
}

function force_enable () {
  flag=$1
  env_variable=$2
  env_value=${3:-true}

  logwarn "💪 Forcing $flag ($env_variable env variable)"
  line_final_source=$(grep -n 'source ${DIR}/../../scripts/utils.sh$' $test_file | cut -d ":" -f 1 | tail -n1)
  tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
  echo "# remove or comment those lines if you don't need it anymore" > $tmp_dir/tmp_force_enable
  echo "logwarn \"💪 Forcing $flag ($env_variable env variable) as it was set when reproduction model was created\"" >> $tmp_dir/tmp_force_enable
  echo "export $env_variable=$env_value" >> $tmp_dir/tmp_force_enable
  cp $test_file $tmp_dir/tmp_file

  { head -n $(($line_final_source+1)) $tmp_dir/tmp_file; cat $tmp_dir/tmp_force_enable; tail -n  +$(($line_final_source+1)) $tmp_dir/tmp_file; } > $test_file

  if [ -z "$PG_VERBOSE_MODE" ]
  then
    rm -rf $tmp_dir
  else
    log "🐛📂 not deleting tmp dir $tmp_dir"
  fi
}

function load_env_variables () {
  for item in {ENABLE_CONTROL_CENTER,ENABLE_FLINK,ENABLE_KSQLDB,ENABLE_RESTPROXY,ENABLE_JMX_GRAFANA,ENABLE_KCAT,ENABLE_CONDUKTOR,ENABLE_SQL_DATAGEN,ENABLE_KAFKA_NODES,ENABLE_CONNECT_NODES,ENABLE_CONTROLLER_NODES}
  do
    i=$(playground state get "flags.${item}")
    if [ "$i" != "" ]
    then
      log "⛳ exporting environment variable ${item}"
      export "${item}"=1
    fi
  done
}

function get_connector_paths () {
    # determining the docker-compose file from from test_file
    docker_compose_file=""
    if [ -f "$test_file" ]
    then
      docker_compose_file=$(grep "start-environment" "$test_file" |  awk '{print $6}' | cut -d "/" -f 2 | cut -d '"' -f 1 | tail -n1 | xargs)
      test_file_directory="$(dirname "${test_file}")"
      if [ "${docker_compose_file}" == "" ] && [ -f "${test_file_directory}/docker-compose.plaintext.yml" ]
      then
        # the environment is started by a helper function (other/deep-dive-labs): the override of the convention
        docker_compose_file="docker-compose.plaintext.yml"
      fi
      docker_compose_file="${test_file_directory}/${docker_compose_file}"
    fi

    if [ "${docker_compose_file}" != "" ] && [ -f "${docker_compose_file}" ]
    then
      connector_paths=$(grep "CONNECT_PLUGIN_PATH" "${docker_compose_file}" | grep -v "KSQL_CONNECT_PLUGIN_PATH" | cut -d ":" -f 2  | tr -s " " | head -1)
    else
      echo ""
    fi
}

# runs a 'confluent-hub install' docker command (output in /tmp/result.log), retried on transient connection errors
function install_connector_with_retry {
  local install_command="$1"
  local max_retries=${CONNECTOR_INSTALL_MAX_RETRIES:-5}
  local retry_delay_seconds=${CONNECTOR_INSTALL_RETRY_DELAY_SECONDS:-10}
  local attempt=1

  while [ "$attempt" -le "$max_retries" ]
  do
    set +e
    eval "$install_command" > /tmp/result.log 2>&1
    local status=$?
    set -e

    if [ "$status" -eq 0 ]
    then
      return 0
    fi

    if grep -Eiq "java\.net\.ConnectException|Connection refused" /tmp/result.log
    then
      if [ "$attempt" -lt "$max_retries" ]
      then
        logwarn "Transient connection error while installing connector (attempt $attempt/$max_retries), retrying in ${retry_delay_seconds}s"
        sleep "$retry_delay_seconds"
      fi
    else
      return "$status"
    fi

    attempt=$((attempt+1))
  done

  return 1
}

# owner/name of the first Confluent Hub plugin of the CONNECT_PLUGIN_PATH of the example (connector_paths), empty if none
function get_first_hub_connector_plugin () {
  if [ -z "${connector_paths:-}" ]; then get_connector_paths > /dev/null; fi
  local connector_path full_connector_name owner name
  for connector_path in ${connector_paths//,/ }
  do
    full_connector_name=$(basename "$connector_path")
    owner=$(echo "$full_connector_name" | cut -d'-' -f1)
    name=$(echo "$full_connector_name" | cut -d'-' -f2-)
    if [ "$owner" == "java" ] || [ "$name" == "hub-components" ] || [ "$owner" == "filestream" ] || [ "$name" == "$full_connector_name" ]
    then
      continue
    fi
    echo "$owner/$name"
    return
  done
}

# KIP-891 (CP 8.1+): installs other versions of the connector plugin of the example next to the one utils.sh installed,
# each in a version-<version> subfolder of the plugin folder. A subfolder of a plugin path entry is a separate plugin
# location with its own class loader, so the compose files are unchanged. A connector picks a version with
# "connector.plugin.version", and runs the latest version installed without it.
# Called by utils.sh for 'playground run --connector-extra-version', or by an example right after 'source utils.sh'.
# $1: version(s), comma-separated
# $2: owner/name of the plugin (default: the first Confluent Hub plugin of CONNECT_PLUGIN_PATH, connector_paths)
function install_additional_connector_version () {
  local versions="$1"
  local plugin="$2"
  local hub_dir="${DIR_UTILS:-$root_folder/scripts}/../confluent-hub"
  local connect_tag_base
  connect_tag_base=$(echo "${CP_CONNECT_TAG:-$TAG}" | cut -d "-" -f1)
  if ! version_gt "$connect_tag_base" "8.0.99"
  then
    logerror "❌ several versions of a connector plugin on one worker (KIP-891) need CP 8.1 or later, connect runs $connect_tag_base"
    return 1
  fi
  if [ -z "$plugin" ]
  then
    plugin=$(get_first_hub_connector_plugin)
  fi
  if [ -z "$plugin" ]
  then
    logerror "❌ no Confluent Hub connector plugin in the CONNECT_PLUGIN_PATH of the example, other versions can't be installed"
    return 1
  fi
  local plugin_folder="${hub_dir}/${plugin/\//-}"
  if [ ! -f "$plugin_folder/manifest.json" ]
  then
    logerror "❌ $plugin_folder/manifest.json does not exist: $plugin is not installed by the example"
    return 1
  fi
  local current_version
  current_version=$(jq -r '.version' "$plugin_folder/manifest.json")
  local version
  for version in ${versions//,/ }
  do
    version=${version#v}
    if [ "$version" == "$current_version" ]
    then
      logwarn "🔢 $plugin:$version is already the version of the example, skipping"
      continue
    fi
    log "🔢 Installing $plugin:$version next to $current_version (KIP-891): a connector with \"connector.plugin.version\": \"$version\" runs it (playground connector set-plugin-version --connector <name> --version $version)"
    local install_command="docker run -u0 -i --rm -v ${plugin_folder}:/plugin ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG} bash -c \"rm -rf /plugin/version-$version && mkdir -p /plugin/version-$version && confluent-hub install --no-prompt --component-dir /plugin/version-$version $plugin:$version && chown -R $(id -u $USER):$(id -g $USER) /plugin/version-$version\""
    if ! install_connector_with_retry "$install_command"
    then
      logerror "❌ failed to install $plugin:$version"
      tail -100 /tmp/result.log
      return 1
    fi
  done
}

function generate_connector_versions () {
  get_connector_paths
  if [ "$connector_paths" == "" ]
  then
      return
  else
      connector_tags=""
      for connector_path in ${connector_paths//,/ }
      do
        full_connector_name=$(basename "$connector_path")
        owner=$(echo "$full_connector_name" | cut -d'-' -f1)
        name=$(echo "$full_connector_name" | cut -d'-' -f2-)

        if [ "$owner" == "java" ] || [ "$name" == "hub-components" ] || [ "$owner" == "filestream" ]
        then
          # happens when plugin is not coming from confluent hub
          continue
        fi

        playground connector-plugin versions --connector-plugin $owner/$name --force-refresh
      done
  fi
}

CONNECTOR_TYPE_FULLY_MANAGED="🌤️🤖fully managed"
CONNECTOR_TYPE_CUSTOM="🌤️🛃custom"
CONNECTOR_TYPE_SELF_MANAGED="⛈️👷self managed"
CONNECTOR_TYPE_ONPREM="🌎onprem"

EC2_INSTANCE_STATE_STOPPED="🛑stopped"
EC2_INSTANCE_STATE_RUNNING="✅running"
EC2_INSTANCE_STATE_STOPPING="⌛stopping"
EC2_INSTANCE_STATE_PENDING="⌛pending"

# path of an example relative to the repository (or to reproduction-models/), to test its folder names (ccloud, fm-…)
# without matching the folders above the repository: a clone or a worktree in .../my-ccloud-tests/ is not ccloud
function example_relative_path () {
  local file="$1"
  local root
  root=$(cd "$root_folder" 2> /dev/null && pwd -P)
  if [ -f "$file" ]
  then
    file="$(cd "$(dirname "$file")" && pwd -P)/$(basename "$file")"
  fi
  if [[ "$file" == */reproduction-models/* ]]
  then
    echo "reproduction-models/${file##*/reproduction-models/}"
  elif [ -n "$root" ] && [[ "$file" == "$root/"* ]]
  then
    echo "${file#"$root/"}"
  else
    echo "$file"
  fi
}

function get_connector_type () {
  get_connector_paths
  local example_path
  example_path=$(example_relative_path "$test_file")
  if [ "$connector_paths" == "" ]
  then
    if grep -q -e "fm-" <<< "$example_path"
    then
      echo "$CONNECTOR_TYPE_FULLY_MANAGED"
    elif grep -q -e "custom-connector" <<< "$example_path"
    then
      echo "$CONNECTOR_TYPE_CUSTOM"
    else
      echo ""
    fi
  else
    if grep -q -e "ccloud" <<< "$example_path"
    then
      echo "$CONNECTOR_TYPE_SELF_MANAGED"
    elif [[ -n "$environment" ]] && [ "$environment" == "ccloud" ]
    then
      echo "$CONNECTOR_TYPE_SELF_MANAGED"
    else
      echo "$CONNECTOR_TYPE_ONPREM"
    fi
  fi
}

function handle_ccloud_connect_rest_api () {
  curl_request="$1"
  get_ccloud_connect
  if [[ -n "$verbose" ]]
  then
    log "🐞 curl command used"
    echo "$curl_request"
  fi
  # the generated cli runs under set -e: read the exit code in a && || list, otherwise a failed curl (6: could not
  # resolve host, 7: could not connect, 28: timeout) ends the command with the curl code before the error below is printed
  eval "curl_output=\$($curl_request)" && ret=0 || ret=$?
  if [ $ret -eq 0 ]
  then
      if [ "$curl_output" == "[]" ]
      then
        # logerror "No connector running"
        # return 1
        echo ""
        return
      fi
      if echo "$curl_output" | jq 'if .error then .error | has("code") else has("error_code") end' 2> /dev/null | grep -q true
      then
        if echo "$curl_output" | jq '.error | has("code")' 2> /dev/null | grep -q true
        then
          code=$(echo "$curl_output" | jq -r .error.code)
          message=$(echo "$curl_output" | jq -r .error.message)
        else
          code=$(echo "$curl_output" | jq -r .error_code)
          message=$(echo "$curl_output" | jq -r .message)
        fi
        logerror "Command failed with error code $code"
        logerror "$message"
        return 1
      elif echo "$curl_output" | jq 'has("errors") or has("warnings")' 2> /dev/null | grep -q true
      then
        code=$(echo "$curl_output" | jq -r '.errors[0].status')

        if [ "$code" == "null" ] || [ -z "$code" ]; then
            # this happen in translate mode
            echo "$curl_output" | jq .
            return 0
        fi

        message=$(echo "$curl_output" | jq -r '.errors[0].detail')
        logerror "Command failed with error code $code"
        logerror "$message"
        return 1
      fi
  else
    logerror "❌ curl request failed with error code $ret!"
    return 1
  fi
}

function handle_onprem_connect_rest_api () {
  curl_request="$1"
  if [[ -n "$verbose" ]]
  then
    log "🐞 curl command used"
    echo "$curl_request"
  fi
  # a worker rebalance makes the connect REST API answer 409 "Cannot complete request because
  # of a conflicting operation (e.g. worker rebalance)": retry it for up to a minute. Only
  # rebalances, a 409 "Connector ... already exists" is final
  local rebalance_attempt=1
  local rebalance_max_attempts=12
  while true
  do
    # the generated cli runs under set -e: read the exit code in a && || list, otherwise a failed curl (7: nothing
    # listens) ends the command with the curl code before the error below is printed
    eval "curl_output=\$($curl_request)" && ret=0 || ret=$?
    if [ $ret -eq 0 ] && [ $rebalance_attempt -lt $rebalance_max_attempts ] && echo "$curl_output" | jq -e '.error_code == 409 and (.message | test("rebalance"))' > /dev/null 2>&1
    then
      log "⌛ connect REST API is busy with a worker rebalance (409), retrying in 5 seconds ($rebalance_attempt/$rebalance_max_attempts)"
      sleep 5
      rebalance_attempt=$((rebalance_attempt + 1))
      continue
    fi
    break
  done
  if [ $ret -eq 0 ]
  then
      if [ "$curl_output" == "[]" ]
      then
        # logerror "No connector running"
        # return 1
        echo ""
        return
      fi
      if [[ "$curl_output" == "<html>"* ]]
      then
        # Jetty serves an HTML error page while the connect REST resources are not registered yet (worker still starting),
        # and also when the security handler refuses the credentials (rbac: basic auth checked by MDS against LDAP)
        title=$(echo "$curl_output" | sed -n 's:.*<title>\(.*\)</title>.*:\1:p' | head -1)
        case "$title" in
          *401*)
            logerror "Command failed: connect REST API returned an HTML page ($title): the credentials of the REST call were refused. With RBAC, MDS checks them against LDAP: a 401 for a valid user means MDS or its LDAP server is failing (MDS log: 'Failed to obtain user DN')"
            ;;
          *403*)
            logerror "Command failed: connect REST API returned an HTML page ($title): the user of the REST call is authenticated but not allowed"
            ;;
          *)
            logerror "Command failed: connect REST API returned an HTML page ($title), the worker is probably still starting"
            ;;
        esac
        return 1
      fi
      if echo "$curl_output" | jq '. | has("error_code")' 2> /dev/null | grep -q true 
      then
        error_code=$(echo "$curl_output" | jq -r .error_code)
        message=$(echo "$curl_output" | jq -r .message)
        logerror "Command failed with error code $error_code"
        logerror "$message"
        return 1
      fi
  else
      local reason
      case "$ret" in
        7) reason="nothing listens on the port" ;;
        28) reason="timeout" ;;
        35) reason="the TLS connection was reset or refused" ;;
        52) reason="empty reply" ;;
        56) reason="the connection was reset" ;;
        *) reason="" ;;
      esac
      logerror "❌ curl request failed with error code $ret${reason:+ ($reason)}: the connect REST API does not answer, is the worker up? playground container logs -c connect --errors"
      return 1
  fi
}

function display_ngrok_warning () {

  # not exported: look in the playground secrets too ('playground run' only loads the variables it knows about, and an
  # example can also be started with bash). The values are never printed. For a name that is not stored, 'secrets get'
  # prints its error on stdout and exits 1: that means no bore, and must neither become the value nor stop an example
  # running with set -e
  if [ -z "$BORE_SERVER" ]
  then
    BORE_SERVER=$(playground secrets get BORE_SERVER --reveal 2> /dev/null) || BORE_SERVER=""
    if [ -n "$BORE_SERVER" ]
    then
      export BORE_SERVER
      if [ -z "$BORE_SECRET" ]
      then
        BORE_SECRET=$(playground secrets get BORE_SECRET --reveal 2> /dev/null) || BORE_SECRET=""
        export BORE_SECRET
      fi
    fi
  fi

  # BORE_SERVER set: the ngrok service of the example runs tools/bore-tunnel instead, a drop-in image that opens the
  # tunnels on that bore server (bore server --secret $BORE_SECRET) and answers the same agent API on port 4040
  if [ -n "$BORE_SERVER" ]
  then
    local bore_tunnel_dir
    bore_tunnel_dir="$( cd "$( dirname "${BASH_SOURCE[0]}" )/../../../../tools/bore-tunnel" >/dev/null 2>&1 && pwd )"
    if [ -z "$bore_tunnel_dir" ] || [ ! -f "$bore_tunnel_dir/Dockerfile" ]
    then
      logerror "❌ BORE_SERVER is set but tools/bore-tunnel could not be found"
      exit 1
    fi
    log "🚇 BORE_SERVER is set: tunnels are opened on bore server $BORE_SERVER instead of ngrok"
    if [ -z "$BORE_SECRET" ]
    then
      logwarn "⚠️ BORE_SECRET is not set: the bore server will refuse the tunnels if it requires a secret (playground secrets set BORE_SECRET)"
    fi
    if ! docker build --quiet -t kdp-bore-tunnel:latest "$bore_tunnel_dir" > /dev/null
    then
      logerror "❌ could not build the bore tunnel image from $bore_tunnel_dir"
      exit 1
    fi
    export NGROK_IMAGE="kdp-bore-tunnel:latest"
  else
    display_ngrok_token_checks
  fi

  if [ "$USER" == "vsaboulin" ]
  then
    return
  fi
  check_if_continue
}

# waits for the ngrok tunnel(s) of an example (ngrok container, or the bore tunnel of tools/bore-tunnel, same agent API
# on port 4040) and exports NGROK_URL, NGROK_HOSTNAME and NGROK_PORT (NGROK_URL2, NGROK_HOSTNAME2, NGROK_PORT2… for the
# next tunnels, in the order of the agent API, as the examples always read them):
#   get_ngrok_url [number of tunnels, default 1] [max wait in seconds, default 180]
# Fails at once when the container stops (an invalid NGROK_AUTH_TOKEN, a session limit of the account: the end of its
# logs says why), and after the max wait with the last answer of the agent API, instead of retrying forever
function get_ngrok_url () {
  local nb_tunnels="${1:-1}" max_wait="${2:-180}" start=$SECONDS container_id status tunnels nb_ready i url host port addr suffix
  log "🚇 Waiting for the ngrok tunnel$( [ "$nb_tunnels" -gt 1 ] && echo "s") (up to ${max_wait}s)"
  while true
  do
    container_id=$(docker ps -aq -f name=^ngrok$ 2> /dev/null | head -1) || container_id=""
    if [ -n "$container_id" ]
    then
      status=$(docker inspect --format '{{.State.Status}}' "$container_id" 2> /dev/null) || status=""
      if [ "$status" == "exited" ] || [ "$status" == "dead" ]
      then
        logerror "❌ the ngrok container stopped (exit code $(docker inspect --format '{{.State.ExitCode}}' "$container_id" 2> /dev/null)), end of its logs:"
        docker logs --tail 15 "$container_id" 2>&1 | sed 's/^/   /' >&2
        logerror "   🎓 an authentication error: check NGROK_AUTH_TOKEN; 'limited to 1 simultaneous ngrok agent session': stop the ngrok agents of your other runs"
        exit 1
      fi
      if [ "$status" == "running" ]
      then
        # examples run with set -e: neither the agent API still starting (connection refused) nor an empty answer must end them
        tunnels=$(curl --silent --max-time 5 http://127.0.0.1:4040/api/tunnels 2> /dev/null) || tunnels=""
        nb_ready=$(jq '[.tunnels[]? | select(.public_url != null and .public_url != "")] | length' <<< "$tunnels" 2> /dev/null) || nb_ready=0
        if [ "${nb_ready:-0}" -ge "$nb_tunnels" ]
        then
          for (( i = 0; i < nb_tunnels; i++ ))
          do
            url=$(jq -r ".tunnels[$i].public_url" <<< "$tunnels")
            addr=$(jq -r ".tunnels[$i].config.addr // empty" <<< "$tunnels")
            host=$(cut -d "/" -f3 <<< "$url" | cut -d ":" -f 1)
            port=$(cut -d "/" -f3 <<< "$url" | cut -d ":" -f 2)
            if ! [[ "$port" =~ ^[0-9]+$ ]]
            then
              break
            fi
            suffix=""
            [ $i -gt 0 ] && suffix=$((i + 1))
            export "NGROK_URL${suffix}=$url" "NGROK_HOSTNAME${suffix}=$host" "NGROK_PORT${suffix}=$port"
            log "🚇 $url → ${addr:-the local service} (NGROK_HOSTNAME${suffix}=$host, NGROK_PORT${suffix}=$port)"
          done
          if [[ "$port" =~ ^[0-9]+$ ]]
          then
            return 0
          fi
        fi
      fi
    fi
    if [ $((SECONDS - start)) -ge "$max_wait" ]
    then
      logerror "❌ no ngrok tunnel after ${max_wait}s (container: ${status:-not found}), last answer of http://127.0.0.1:4040/api/tunnels:"
      echo "   ${tunnels:-none}" | cut -c1-500 >&2
      [ -n "$container_id" ] && docker logs --tail 10 "$container_id" 2>&1 | sed 's/^/   /' >&2
      exit 1
    fi
    sleep 3
  done
}

function display_ngrok_token_checks () {
  set +e
  docker pull ngrok/ngrok > /dev/null 2>&1
  set +e

  if [ -z "$NGROK_AUTH_TOKEN" ]
  then
      logerror "NGROK_AUTH_TOKEN is not set. Export it as environment variable or pass it as argument"
      logerror "Sign up at: https://dashboard.ngrok.com/signup"
      logerror "If you have already signed up, make sure your authtoken is installed."
      logerror "Your authtoken is available on your dashboard: https://dashboard.ngrok.com/get-started/your-authtoken"
      exit 1
  fi

  if [ ! -z "$GITHUB_RUN_NUMBER" ]
  then
    test_file=$(playground state get run.test_file)

    DIR_CLI="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
    dir1=$(echo ${DIR_CLI%/*})
    cli_folder=$(echo ${dir1%/*})

    # trick to use different ngrok token
    if [ ! -f $test_file ]
    then 
      logerror "File $test_file retrieved from $cli_folder/../../playground.ini does not exist!"
      exit 1
    fi
    last_two_folders=$(basename $(dirname $(dirname $test_file)))/$(basename $(dirname $test_file))

    if grep "$last_two_folders" ${cli_folder}/../../.github/workflows/ci.yml | grep -q "2️⃣"
    then
      log "😋 Using NGROK_CI_AUTH_TOKEN_BACKUP"
      export NGROK_AUTH_TOKEN=$NGROK_CI_AUTH_TOKEN_BACKUP
    fi
  fi
}

# CI login as the service principal AZ_CLIENT_ID with AZ_CLIENT_SECRET. az can't refresh its access token (about 1
# hour) without logging in again, so a long example calls this again before its late az commands
function azure_ci_login () {
  if [ -z "$AZ_CLIENT_ID" ] || [ -z "$AZ_TENANT_ID" ] || [ -z "$AZ_CLIENT_SECRET" ]; then
    logerror "❌ CI Mode Error: AZ_CLIENT_ID, AZ_CLIENT_SECRET and AZ_TENANT_ID must be set"
    return 1
  fi
  log "🚀 GitHub Action detected: Logging in via Service Principal (MFA-exempt)"
  if ! az login --service-principal -u "$AZ_CLIENT_ID" -p "$AZ_CLIENT_SECRET" --tenant "$AZ_TENANT_ID" > /dev/null 2>&1; then
    logerror "❌ Service Principal login failed (AZ_CLIENT_SECRET)"
    return 1
  fi
}

# CI only: an example whose connector authenticates with the client secret of a pre-created Entra app (the CI service
# principal can't create apps: no Graph permission) is skipped (exit 111) when that secret is not set
function azure_ci_skip_without_secret () {
  [ -z "$GITHUB_RUN_NUMBER" ] && return 0
  local var
  for var in "$@"; do
    if [ -z "${!var}" ]; then
      logwarn "⏭️ $var is not set: the connector of this example needs a client secret, none is available in CI, skipping"
      exit 111
    fi
  done
}

function login_and_maybe_set_azure_subscription () {

  # 1. Warn if legacy AZ_PASS is being used
  if [ ! -z "$AZ_PASS" ]; then
    logwarn "AZ_PASS detected. User/Password login is no longer supported due to MFA requirements."
    logwarn "Please unset AZ_PASS and use interactive login locally (https://learn.microsoft.com/en-us/cli/azure/authenticate-azure-cli-interactively?view=azure-cli-latest), or Service Principal in CI."
  fi

  # 2. Authentication Logic
  # a subscription is listed once per cached identity (your user, an old service principal): the one logged in now
  azure_login_type="user"
  if [ ! -z "$GITHUB_RUN_NUMBER" ]; then
    # CI/CD Mode: Use Service Principal (AZ_CLIENT_ID + AZ_CLIENT_SECRET)
    # no Azure login configured for CI: an example is skipped
    if { [ -z "$AZ_CLIENT_ID" ] || [ -z "$AZ_CLIENT_SECRET" ]; } && [ "${FUNCNAME[1]}" == "main" ]
    then
      logwarn "⏭️ CI has no Azure login (AZ_CLIENT_ID or AZ_CLIENT_SECRET is not set), skipping"
      exit 111
    fi
    azure_login_type="servicePrincipal"
    azure_ci_login || exit 1
  elif [ ! -z "$AZ_CLIENT_ID" ] && [ ! -z "$AZ_CLIENT_SECRET" ] && [ ! -z "$AZ_TENANT_ID" ]; then
    azure_login_type="servicePrincipal"
    # Local Mode with the same Service Principal as CI: no browser needed
    log "🤖 Local detected with AZ_CLIENT_ID, AZ_CLIENT_SECRET and AZ_TENANT_ID set (env or playground secrets): Logging in via Service Principal (MFA-exempt)"
    if ! az login --service-principal \
             -u "$AZ_CLIENT_ID" \
             -p "$AZ_CLIENT_SECRET" \
             --tenant "$AZ_TENANT_ID" > /dev/null 2>&1
    then
      logerror "❌ Service Principal login failed, check AZ_CLIENT_ID, AZ_CLIENT_SECRET and AZ_TENANT_ID (playground account azure check explains why)"
      logerror "💡 to use your own az login instead, with no stored secret: playground secrets delete AZ_CLIENT_SECRET"
      exit 1
    fi
  else
    # Local Mode: your own az login, reused while the tenant keeps it valid (sign-in frequency)
    if [ "$(az account show --query user.type -o tsv 2> /dev/null)" == "user" ] && az account get-access-token --query expiresOn -o tsv > /dev/null 2>&1
    then
      log "🫐 Local detected: reusing the az login of $(az account show --query user.name -o tsv)"
    else
      log "🫐 Local detected: Opening browser for interactive MFA login..."
      log "💡 the next runs reuse this az session while it is valid"
      az login
    fi
  fi

  # 3. Handle Subscription Selection
  if [ ! -z "$AZURE_SUBSCRIPTION_NAME" ]; then
    log "💙 AZURE_SUBSCRIPTION_NAME ($AZURE_SUBSCRIPTION_NAME) is set, searching for id..."

    subscriptionId=$(az account list --query "[?name=='$AZURE_SUBSCRIPTION_NAME' && user.type=='$azure_login_type'].id | [0]" -o tsv)

    if [ -z "$subscriptionId" ]; then
        logerror "❌ Could not find subscription: $AZURE_SUBSCRIPTION_NAME (as $azure_login_type $(az account show --query user.name -o tsv 2> /dev/null))"
        exit 1
    fi

    [ -z "$GITHUB_RUN_NUMBER" ] && log "💙 Setting subscription to $AZURE_SUBSCRIPTION_NAME ($subscriptionId)"
    az account set --subscription "$subscriptionId"
    if [ "$(az account show --query user.type -o tsv 2> /dev/null)" != "$azure_login_type" ]; then
        stale=$(az account show --query user.name -o tsv 2> /dev/null)
        logerror "❌ az selected $AZURE_SUBSCRIPTION_NAME with the cached identity $stale instead of the $azure_login_type logged in now"
        logerror "👉 az logout --username $stale, then run the example again"
        exit 1
    fi

  else
    # 4. Confluent Safety Check
    userEmail=$(az account show --query "user.name" -o tsv)
    
    if [[ $userEmail == *"confluent.io"* ]]; then
      logerror "🔒 Confluent account detected. Please set AZURE_SUBSCRIPTION_NAME to ensure correct billing/env!"
      if [ -z "$GITHUB_RUN_NUMBER" ]; then
        logerror "✨ Available subscriptions:"
        az account list --query "[].{name:name, tenantId:tenantId}" -o table
      fi
      exit 1
    fi

    default_sub=$(az account show --query "name" -o tsv)
    log "💎 AZURE_SUBSCRIPTION_NAME not set, using default: $default_sub"
  fi

  if [ -z "$GITHUB_RUN_NUMBER" ]
  then
    if [ -z "$AZ_USER" ]
    then
        AZ_USER=$(az account show --query "user.name" -o tsv)
    fi
    log "👤 Logged in as: $AZ_USER"
  fi
}

#
# Names of the environment variables an example requires, one per line.
#
# Derived from the standard error string that examples use:
#
#   logerror "FOO is not set. Export it as environment variable or pass it as argument"
#
# Shared by the fzf preview of `playground run`, by the pre-flight of a non
# interactive run, and by `playground secrets check`.
#
function get_mandatory_env_vars () {
  local test_file="$1"
  [ -f "$test_file" ] || return 0

  {
    awk -F '"' '/Export it as environment variable or pass it as argument/ { split($2,a," "); print a[1] }' "$test_file"

    # a few variables are required by a shared helper the example calls, so the
    # marker is in this library rather than in the example itself
    # with BORE_SERVER, the tunnels are opened on a bore server instead of ngrok
    if grep -q "display_ngrok_warning" "$test_file" && [ -z "${BORE_SERVER:-}" ]
    then
      echo "NGROK_AUTH_TOKEN"
    fi
  } | awk 'NF' | sort -u
}

# Confluent Cloud variables read by bootstrap_ccloud_environment and the
# fully managed connector commands. None of them is mandatory: without
# CLUSTER_NAME a new cluster is created.
function get_ccloud_env_vars () {
  echo "CONFLUENT_CLOUD_API_KEY CONFLUENT_CLOUD_API_SECRET ENVIRONMENT SCHEMA_REGISTRY_CREDS"
  local prefix
  for prefix in "" AWS_ GCP_ AZURE_ AWS_DATABRICKS_
  do
    echo "${prefix}CLUSTER_NAME ${prefix}CLUSTER_CLOUD ${prefix}CLUSTER_REGION ${prefix}CLUSTER_CREDS"
  done
}

#
# Variables an example does not declare, because they are read by a shared
# helper it calls and they are optional, but that should still come from the
# secrets store when they are not exported. Without them, a fully managed
# example would create a new ccloud cluster instead of using CLUSTER_NAME.
#
function get_optional_env_vars () {
  local test_file="$1"
  local environment="$2"
  [ -f "$test_file" ] || return 0

  {
    if [[ "$(example_relative_path "$test_file")" == *"ccloud"* ]] || [ "$environment" == "ccloud" ] || grep -q "bootstrap_ccloud_environment" "$test_file"
    then
      get_ccloud_env_vars
    fi

    if grep -q "handle_aws_credentials" "$test_file"
    then
      echo "AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_REGION"
    fi

    # the Delta Lake sink without static keys: it writes to the staging bucket with your AWS credentials
    if grep -q "DATABRICKS_AWS_STAGING_S3_ACCESS_KEY_ID" "$test_file"
    then
      echo "DATABRICKS_AWS_STAGING_S3_ACCESS_KEY_ID DATABRICKS_AWS_STAGING_S3_SECRET_ACCESS_KEY"
    fi

    # the assume-role variants, set up by 'playground account aws setup --assume-role'
    if grep -q "AWS_STS_ROLE_ARN" "$test_file"
    then
      echo "AWS_STS_ROLE_ARN AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_ACCESS_KEY_ID AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_SECRET_ACCESS_KEY"
    fi

    # the examples check GCP_KEYFILE_CONTENT with their own message (keyfile.json or the variable),
    # so it is not a mandatory variable; 'playground account gcp setup' stores it
    if [[ "$(example_relative_path "$test_file")" == *"gcp"* ]]
    then
      echo "GCP_PROJECT GCP_KEYFILE_CONTENT"
    fi

    # tunnels on a bore server instead of ngrok (tools/bore-tunnel)
    if grep -q "display_ngrok_warning" "$test_file"
    then
      echo "BORE_SERVER BORE_SECRET"
    fi

    if grep -q "login_and_maybe_set_azure_subscription" "$test_file"
    then
      echo "AZ_USER AZ_PASS AZ_CLIENT_ID AZ_CLIENT_SECRET AZ_TENANT_ID AZURE_SUBSCRIPTION_NAME"
    fi

    # REST Proxy security plugins of cfk-rbac (--enable-rest-proxy)
    if [ "$environment" == "cfk-rbac" ]
    then
      echo "CONFLUENT_LICENSE"
    fi
  } | tr ' ' '\n' | awk 'NF' | sort -u
}

# CI: ci.yml sets CI_AWS_EXAMPLES_ENABLED=false when CI has no AWS credentials (or they only reach the CI results
# bucket and the Oracle ECR image): true when an example must not use AWS
function aws_ci_examples_disabled () {
  [ -n "$GITHUB_RUN_NUMBER" ] && [ "${CI_AWS_EXAMPLES_ENABLED:-true}" == "false" ]
}

# an example (or a lab exercise) that creates AWS resources: exit 111 (skipped) in CI while CI can't
function aws_ci_skip_example () {
  if aws_ci_examples_disabled
  then
    logwarn "⏭️ CI_AWS_EXAMPLES_ENABLED=false: CI can't create AWS resources, skipping"
    exit 111
  fi
}

# The first profile of ~/.aws/credentials (or $1) that holds an access key, read as a whole: its session token comes
# from the same profile, whatever its name (Granted and 'aws configure export-credentials' write named profiles).
# Values may contain '='. Sets aws_file_profile, aws_file_key_id, aws_file_secret, aws_file_token; returns 1 when
# there is no such profile.
function aws_credentials_file_first_profile () {
  local file="${1:-$HOME/.aws/credentials}"
  aws_file_profile=""
  aws_file_key_id=""
  aws_file_secret=""
  aws_file_token=""
  if [ ! -f "$file" ]
  then
    return 1
  fi
  local out
  out=$(awk '
    /^[[:space:]]*\[/ {
      if (key != "") exit
      profile = $0; gsub(/[][[:space:]]/, "", profile); secret = ""; token = ""
      next
    }
    index($0, "=") > 0 {
      k = substr($0, 1, index($0, "=") - 1); gsub(/[[:space:]]/, "", k)
      v = substr($0, index($0, "=") + 1); gsub(/^[[:space:]]+|[[:space:]\r]+$/, "", v)
      if (k == "aws_access_key_id") key = v
      else if (k == "aws_secret_access_key") secret = v
      else if (k == "aws_session_token") token = v
    }
    END { print profile; print key; print secret; print token }' "$file")
  { read -r aws_file_profile; read -r aws_file_key_id; read -r aws_file_secret; read -r aws_file_token; } <<< "$out"
  [ -n "$aws_file_key_id" ] && [ -n "$aws_file_secret" ]
}

function handle_aws_credentials () {
  # called by an example itself (not by get_3rdparty_file or the Oracle image download, which only read the bucket)
  if [ "${FUNCNAME[1]}" == "main" ]
  then
    aws_ci_skip_example
  fi
  # an example that mounts its own credentials file in connect sets AWS_CREDENTIALS_FILE_NAME before calling this
  # (the *-with-assuming-iam-role.sh scripts: a profile with role_arn + source_profile): keep it for the container,
  # /tmp/aws_credentials and the exported keys below are still prepared for the aws commands run on the host
  local example_credentials_file=""
  if [ -n "${AWS_CREDENTIALS_FILE_NAME:-}" ] && [ "$AWS_CREDENTIALS_FILE_NAME" != "/tmp/aws_credentials" ] && [ -f "$AWS_CREDENTIALS_FILE_NAME" ]
  then
    example_credentials_file="$AWS_CREDENTIALS_FILE_NAME"
  fi

  # rewritten in place below, never deleted: the connect container mounts this file (a single file bind mount keeps
  # the inode, and 'playground run' calls this again at the end through get_3rdparty_file), unless docker created a
  # folder in its place because it did not exist
  if [ -d /tmp/aws_credentials ]
  then
    rm -rf /tmp/aws_credentials
  fi
  export AWS_CREDENTIALS_FILE_NAME="/tmp/aws_credentials"

  # AWS_PROFILE set and no keys in the environment: use that profile (SSO, Granted credential_process, assumed role),
  # not the first keys of ~/.aws/credentials, which can be stale and would override it. The host aws CLI resolves it
  # (`command aws`): the aws() function of this file runs the CLI in a container, without the credential_process
  # helpers (granted…) of the host
  if [ -n "${AWS_PROFILE:-}" ] && [ -z "$AWS_SESSION_TOKEN" ] && [ -z "$AWS_ACCESS_KEY_ID" ] && type -P aws > /dev/null 2>&1
  then
    local profile_credentials
    if profile_credentials=$(command aws configure export-credentials --profile "$AWS_PROFILE" --format env 2> /dev/null) && [ -n "$profile_credentials" ]
    then
      log "🔏 AWS_PROFILE is set with $AWS_PROFILE, using its credentials"
      eval "$profile_credentials"
      export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
      if [ -n "$AWS_SESSION_TOKEN" ]
      then
        export AWS_SESSION_TOKEN
      fi
    else
      logwarn "💭 AWS_PROFILE is set with $AWS_PROFILE but its credentials can't be resolved (expired SSO session? run aws sso login, or granted sso login): falling back to $HOME/.aws/credentials"
    fi
  fi

  # callers like get_3rdparty_file are not seen by the per-example secret preload of playground run,
  # and example scripts only source utils_function.sh, not the secrets library
  if [ -z "$AWS_SESSION_TOKEN" ]
  then
    source_secrets_library
    if type load_secrets_env_vars > /dev/null 2>&1
    then
      load_secrets_env_vars AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_REGION
    fi
  fi

  # nothing in the environment nor the secrets store, and the first profile of ~/.aws/credentials is an SSO session
  # (Granted, aws configure export-credentials): use the whole profile, session token included
  if [ -z "$AWS_SESSION_TOKEN" ] && { [ -z "$AWS_ACCESS_KEY_ID" ] || [ -z "$AWS_SECRET_ACCESS_KEY" ]; } && aws_credentials_file_first_profile && [ -n "$aws_file_token" ]
  then
    log "🔏 the first profile of $HOME/.aws/credentials ([$aws_file_profile]) holds short-lived credentials (session token), using them"
    export AWS_ACCESS_KEY_ID="$aws_file_key_id"
    export AWS_SECRET_ACCESS_KEY="$aws_file_secret"
    export AWS_SESSION_TOKEN="$aws_file_token"
  fi

  if [ -z "$AWS_SESSION_TOKEN" ]
  then
    if [ ! -f $HOME/.aws/credentials ] && ( [ -z "$AWS_ACCESS_KEY_ID" ] || [ -z "$AWS_SECRET_ACCESS_KEY" ] )
    then
      logerror "❌ either the file $HOME/.aws/credentials is not present or environment variables AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY are not set!"
      exit 1
    else
      if [ ! -z "$AWS_ACCESS_KEY_ID" ] && [ ! -z "$AWS_SECRET_ACCESS_KEY" ]
      then
          log "💭 Using environment variables AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY"
          export AWS_ACCESS_KEY_ID
          export AWS_SECRET_ACCESS_KEY
      else
          if [ -f $HOME/.aws/credentials ]
          then
              logwarn "💭 AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY are set based on $HOME/.aws/credentials"
              export AWS_ACCESS_KEY_ID=$( grep "^aws_access_key_id" $HOME/.aws/credentials | head -1 | awk -F'=' '{print $2;}' )
              export AWS_SECRET_ACCESS_KEY=$( grep "^aws_secret_access_key" $HOME/.aws/credentials | head -1 | awk -F'=' '{print $2;}' ) 
          fi
      fi

      cat << EOF > $AWS_CREDENTIALS_FILE_NAME
[default]
aws_access_key_id=$AWS_ACCESS_KEY_ID
aws_secret_access_key=$AWS_SECRET_ACCESS_KEY
EOF
      if [ -z "$AWS_REGION" ]
      then
          AWS_REGION=$(aws configure get region | tr '\r' '\n')
          if [ "$AWS_REGION" == "" ]
          then
              logerror "❌ either the file $HOME/.aws/config is not present or environment variables AWS_REGION is not set!"
              exit 1
          fi
      fi
    fi
  else
    #
    # AWS short live credentials
    #
    if [ ! -z $AWS_SESSION_TOKEN ] || grep -q "aws_session_token" $HOME/.aws/credentials
    then
      if [ ! -z $AWS_SESSION_TOKEN ]
      then
          log "🔏 AWS_SESSION_TOKEN environment variable is set, using AWS short live credentials"
      else
          log "🔏 the file $HOME/.aws/credentials contains aws_session_token, using AWS short live credentials"
      fi

      connector_type=$(playground state get run.connector_type)
      
      # the connector config of a fully managed / custom connector has no session token field. An example whose
      # connector doesn't get the AWS keys (provider integration) sets AWS_KEYS_NOT_IN_CONNECTOR=true first
      if { [ "$connector_type" == "$CONNECTOR_TYPE_FULLY_MANAGED" ] || [ "$connector_type" == "$CONNECTOR_TYPE_CUSTOM" ]; } && [ "${AWS_KEYS_NOT_IN_CONNECTOR:-false}" != "true" ]
      then
        if [ -n "$GITHUB_RUN_NUMBER" ]
        then
          logwarn "⏭️ CI has AWS short live credentials, a fully managed or custom connector needs an access key, skipping"
          exit 111
        fi
        logerror "❌ AWS short live credentials are not supported for fully managed connectors or custom connectors"
        exit 1
      fi

      if [ ! -z $AWS_ACCESS_KEY_ID ] && [ ! -z "$AWS_SECRET_ACCESS_KEY" ] && [ ! -z "$AWS_SESSION_TOKEN" ]
      then
          log "💭 Using environment variables AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY and AWS_SESSION_TOKEN"
          export AWS_ACCESS_KEY_ID
          export AWS_SECRET_ACCESS_KEY
          export AWS_SESSION_TOKEN

      cat << EOF > $AWS_CREDENTIALS_FILE_NAME
[default]
aws_access_key_id=$AWS_ACCESS_KEY_ID
aws_secret_access_key=$AWS_SECRET_ACCESS_KEY
aws_session_token=$AWS_SESSION_TOKEN
EOF
      elif grep -q "aws_session_token" $HOME/.aws/credentials
      then
          head -4 $HOME/.aws/credentials > $AWS_CREDENTIALS_FILE_NAME

          set +e
          grep -q default $AWS_CREDENTIALS_FILE_NAME
          if [ $? != 0 ]
          then
              logerror "$HOME/.aws/credentials does not have expected format, the 4 first lines must be:"
              echo "[default]"
              echo "aws_access_key_id=<AWS_ACCESS_KEY_ID>"
              echo "aws_secret_access_key=<AWS_SECRET_ACCESS_KEY>"
              echo "aws_session_token=<AWS_SESSION_TOKEN>"
              exit 1
          fi
          grep -q aws_session_token $AWS_CREDENTIALS_FILE_NAME
          if [ $? != 0 ]
          then
              logerror "$HOME/.aws/credentials does not have expected format, the 4 first lines must be:"
              echo "[default]"
              echo "aws_access_key_id=<AWS_ACCESS_KEY_ID>"
              echo "aws_secret_access_key=<AWS_SECRET_ACCESS_KEY>"
              echo "aws_session_token=<AWS_SESSION_TOKEN>"
              exit 1
          fi
          set +e
      fi

      log "✨ Using AWS short live with credentials file $AWS_CREDENTIALS_FILE_NAME"
      export AWS_SHORT_LIVE_CREDENTIALS_USED=1
    else
      if [ ! -f $HOME/.aws/credentials ] && ( [ -z "$AWS_ACCESS_KEY_ID" ] || [ -z "$AWS_SECRET_ACCESS_KEY" ] )
      then
        logerror "❌ either the file $HOME/.aws/credentials is not present or environment variables AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY are not set!"
        exit 1
      fi
    fi
  fi

  if [ -z "$AWS_REGION" ]
  then
      AWS_REGION=$(aws configure get region | tr '\r' '\n')
      if [ "$AWS_REGION" == "" ]
      then
          logerror "❌ either the file $HOME/.aws/config is not present or environment variables AWS_REGION is not set!"
          exit 1
      fi
  fi

  if [ -n "$example_credentials_file" ]
  then
    export AWS_CREDENTIALS_FILE_NAME="$example_credentials_file"
    log "🎭 connect gets $AWS_CREDENTIALS_FILE_NAME as its credentials file (the aws commands of the example use AWS_ACCESS_KEY_ID)"
  fi

  if [[ "$TAG" == *ubi8 ]] || [[ "$TAG" == *ubi9 ]] || version_gt $TAG_BASE "5.9.0"
  then
      export CONNECT_CONTAINER_HOME_DIR="/home/appuser"
  else
      export CONNECT_CONTAINER_HOME_DIR="/root"
  fi
}

# For the *assum*iam-role* examples, called right after handle_aws_credentials. The connector assumes AWS_STS_ROLE_ARN
# (external id 123), with base credentials that are either:
#   - the access key of a second account (AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_ACCESS_KEY_ID / _SECRET_ACCESS_KEY), or
#   - the short-lived credentials of handle_aws_credentials (SSO): IAM role chaining, the role
#     must trust that identity
# $1 = keys: the connector config holds the base keys (built-in or custom AwsAssumeRoleCredentialsProvider). With
#            short-lived credentials they are exported empty, so the provider falls back to the default credentials
#            chain, which reads the session from the credentials file mounted in connect
#      profile: connect gets a credentials file with a role_arn + source_profile profile. A
#            $HOME/.aws/credentials-with-assuming-iam-role file is used as is, otherwise one is generated from the
#            short-lived credentials
function handle_aws_assume_role_credentials () {
  local mode="${1:-keys}"

  if [ "$mode" == "profile" ] && [ "$AWS_CREDENTIALS_FILE_NAME" != "/tmp/aws_credentials" ]
  then
    # handle_aws_credentials kept the example's own credentials file
    return
  fi

  if [ -z "$AWS_STS_ROLE_ARN" ] || [ -z "$AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_ACCESS_KEY_ID" ] || [ -z "$AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_SECRET_ACCESS_KEY" ]
  then
    source_secrets_library
    if type load_secrets_env_vars > /dev/null 2>&1
    then
      load_secrets_env_vars AWS_STS_ROLE_ARN AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_ACCESS_KEY_ID AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_SECRET_ACCESS_KEY
    fi
  fi

  if [ -z "$AWS_STS_ROLE_ARN" ]
  then
    logerror "❌ AWS_STS_ROLE_ARN is not set: the ARN of the IAM role the connector assumes (playground account aws setup --assume-role)"
    exit 1
  fi
  export AWS_STS_ROLE_ARN

  if [ "$mode" == "keys" ] && [ -n "$AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_ACCESS_KEY_ID" ] && [ -n "$AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_SECRET_ACCESS_KEY" ]
  then
    log "🎭 the connector assumes $AWS_STS_ROLE_ARN with the access key of the second account (AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_ACCESS_KEY_ID)"
    export AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_ACCESS_KEY_ID AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_SECRET_ACCESS_KEY
    return
  fi

  if [ "${AWS_SHORT_LIVE_CREDENTIALS_USED:-}" != "1" ]
  then
    if [ "$mode" == "profile" ]
    then
      logerror "❌ $HOME/.aws/credentials-with-assuming-iam-role is not present, and the AWS credentials are not short-lived (SSO): nothing to assume $AWS_STS_ROLE_ARN with"
    else
      logerror "❌ AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_ACCESS_KEY_ID / _SECRET_ACCESS_KEY are not set, and the AWS credentials are not short-lived (SSO): nothing to assume $AWS_STS_ROLE_ARN with"
    fi
    exit 1
  fi

  if [ "$mode" == "profile" ]
  then
    local profile_file="/tmp/aws_credentials_assume_role"
    if [ -d "$profile_file" ]
    then
      rm -rf "$profile_file"
    fi
    # rewritten in place, like /tmp/aws_credentials: connect mounts this single file
    cat << EOF > "$profile_file"
[default]
role_arn=$AWS_STS_ROLE_ARN
source_profile=base
external_id=123
role_session_name=kafka-docker-playground

[base]
aws_access_key_id=$AWS_ACCESS_KEY_ID
aws_secret_access_key=$AWS_SECRET_ACCESS_KEY
aws_session_token=$AWS_SESSION_TOKEN
EOF
    export AWS_CREDENTIALS_FILE_NAME="$profile_file"
    log "🎭 connect gets $profile_file: profile assuming $AWS_STS_ROLE_ARN from the short-lived credentials (role chaining)"
  else
    export AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_ACCESS_KEY_ID=""
    export AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_SECRET_ACCESS_KEY=""
    log "🎭 the connector assumes $AWS_STS_ROLE_ARN from the short-lived credentials (role chaining): no key in its config, its STS client uses the default credentials chain"
  fi
}

# Fully managed AWS connectors (ccloud/fm-aws-*): sets AWS_CONNECTOR_AUTH_CONFIG to the authentication part of the
# connector config, to write as "$AWS_CONNECTOR_AUTH_CONFIG," in its JSON. Call it after handle_aws_credentials (run
# with AWS_KEYS_NOT_IN_CONNECTOR=true) and bootstrap_ccloud_environment.
#  - static AWS keys and no AWS_PROVIDER_INTEGRATION_ID: the access key, as before. $1 is the name of the secret
#    field: aws.secret.access.key (default), aws.secret.key.id for the Kinesis and SQS sources
#  - otherwise (SSO…): "IAM Roles" with the Confluent Cloud provider integration
#    AWS_PROVIDER_INTEGRATION_ID (environment, playground secrets, CI variable). Without it, ccloud_aws_provider_integration
#    finds or creates the one of the current Confluent Cloud environment
function ccloud_aws_connector_auth () {
  local secret_field="${1:-aws.secret.access.key}"

  if [ -z "$AWS_PROVIDER_INTEGRATION_ID" ]
  then
    source_secrets_library
    if type load_secrets_env_vars > /dev/null 2>&1
    then
      load_secrets_env_vars AWS_PROVIDER_INTEGRATION_ID
    fi
  fi

  if [ "${AWS_SHORT_LIVE_CREDENTIALS_USED:-}" != "1" ] && [ -z "$AWS_PROVIDER_INTEGRATION_ID" ] && [ -n "$AWS_ACCESS_KEY_ID" ] && [ -n "$AWS_SECRET_ACCESS_KEY" ]
  then
    log "🔑 the connector authenticates with the AWS access key ${AWS_ACCESS_KEY_ID:0:4}… (set AWS_PROVIDER_INTEGRATION_ID to use a provider integration instead)"
    AWS_CONNECTOR_AUTH_CONFIG="\"aws.access.key.id\": \"$AWS_ACCESS_KEY_ID\", \"$secret_field\": \"$AWS_SECRET_ACCESS_KEY\""
    return
  fi

  if [ -z "$AWS_PROVIDER_INTEGRATION_ID" ]
  then
    if [ -n "$GITHUB_RUN_NUMBER" ]
    then
      logwarn "⏭️ AWS_PROVIDER_INTEGRATION_ID is not set: CI has short-lived AWS credentials and a fully managed connector needs a provider integration, skipping"
      exit 111
    fi
    ccloud_aws_provider_integration
  fi

  export AWS_PROVIDER_INTEGRATION_ID
  log "🤝 the connector authenticates with the Confluent Cloud provider integration $AWS_PROVIDER_INTEGRATION_ID (IAM Roles, no AWS key in its config)"
  AWS_CONNECTOR_AUTH_CONFIG="\"authentication.method\": \"IAM Roles\", \"provider.integration.id\": \"$AWS_PROVIDER_INTEGRATION_ID\""
}

# permissions of the IAM role assumed by the provider integration: the pg* resources that the fm-aws-* examples create
function ccloud_aws_provider_integration_permissions () {
  local account="$1"
  cat << EOF
{
  "Version": "2012-10-17",
  "Statement": [
    { "Sid": "S3ExampleBuckets", "Effect": "Allow", "Action": "s3:*", "Resource": ["arn:aws:s3:::pg*", "arn:aws:s3:::pg*/*"] },
    { "Sid": "S3List", "Effect": "Allow", "Action": "s3:ListAllMyBuckets", "Resource": "*" },
    { "Sid": "DynamoDbExampleTables", "Effect": "Allow", "Action": "dynamodb:*", "Resource": ["arn:aws:dynamodb:*:${account}:table/pg*", "arn:aws:dynamodb:*:${account}:table/pg*/*"] },
    { "Sid": "DynamoDbList", "Effect": "Allow", "Action": ["dynamodb:ListTables", "dynamodb:ListStreams"], "Resource": "*" },
    { "Sid": "SqsExampleQueues", "Effect": "Allow", "Action": "sqs:*", "Resource": "arn:aws:sqs:*:${account}:pg*" },
    { "Sid": "SqsList", "Effect": "Allow", "Action": "sqs:ListQueues", "Resource": "*" },
    { "Sid": "KinesisExampleStreams", "Effect": "Allow", "Action": "kinesis:*", "Resource": ["arn:aws:kinesis:*:${account}:stream/pg*", "arn:aws:kinesis:*:${account}:stream/pg*/*"] },
    { "Sid": "KinesisList", "Effect": "Allow", "Action": ["kinesis:ListStreams", "kinesis:DescribeLimits"], "Resource": "*" },
    { "Sid": "LambdaExampleFunctions", "Effect": "Allow", "Action": "lambda:*", "Resource": ["arn:aws:lambda:*:${account}:function:pg*", "arn:aws:lambda:*:${account}:function:pg*:*"] },
    { "Sid": "LambdaList", "Effect": "Allow", "Action": ["lambda:ListFunctions", "lambda:GetAccountSettings"], "Resource": "*" },
    { "Sid": "LogsExampleGroups", "Effect": "Allow", "Action": "logs:*", "Resource": ["arn:aws:logs:*:${account}:log-group:pg*", "arn:aws:logs:*:${account}:log-group:pg*:*"] },
    { "Sid": "LogsList", "Effect": "Allow", "Action": "logs:DescribeLogGroups", "Resource": "*" },
    { "Sid": "CloudWatchMetrics", "Effect": "Allow", "Action": ["cloudwatch:PutMetricData", "cloudwatch:ListMetrics", "cloudwatch:GetMetricData", "cloudwatch:GetMetricStatistics"], "Resource": "*" }
  ]
}
EOF
}

# finds or creates the Confluent Cloud provider integration of the current environment, and the IAM role it assumes
# (kdp-ccloud-pi-<user>: kept by cloud-resources cleanup), then exports AWS_PROVIDER_INTEGRATION_ID
function ccloud_aws_provider_integration () {
  local environment account user_name role_name role_arn pi pi_id cc_role external_id trust new_trust attempt

  environment=$(playground state get ccloud.ENVIRONMENT)
  if [ -z "$environment" ]
  then
    logerror "❌ no Confluent Cloud environment in the playground state: call bootstrap_ccloud_environment first"
    exit 1
  fi
  account=$(aws sts get-caller-identity --query Account --output text | tr -d '\r')
  if [ -z "$account" ]
  then
    logerror "❌ could not get the AWS account id (aws sts get-caller-identity)"
    exit 1
  fi
  user_name=$(echo "${USER}" | tr -cd 'a-zA-Z0-9_+=,.@-' | cut -c1-48)
  role_name="kdp-ccloud-pi-${user_name}"
  role_arn="arn:aws:iam::${account}:role/${role_name}"

  if ! aws iam get-role --role-name "$role_name" > /dev/null 2>&1
  then
    log "🛠️ creating the IAM role $role_name, assumed by the Confluent Cloud provider integration (access to the pg* resources of the examples only)"
    # placeholder trust (an external id nobody has), replaced below by the Confluent Cloud role of the provider integration
    if ! aws iam create-role --role-name "$role_name" \
      --assume-role-policy-document "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Sid\":\"Placeholder\",\"Effect\":\"Allow\",\"Principal\":{\"AWS\":\"arn:aws:iam::${account}:root\"},\"Action\":\"sts:AssumeRole\",\"Condition\":{\"StringEquals\":{\"sts:ExternalId\":\"placeholder-$(date +%s)-${RANDOM}\"}}}]}" \
      --description "Confluent Cloud provider integration of kafka-docker-playground (fully managed AWS examples)" \
      --tags Key=cflt_managed_by,Value=user Key=cflt_managed_id,Value="$USER" > /dev/null
    then
      logerror "❌ could not create the IAM role $role_name (iam:CreateRole, iam:PutRolePolicy, iam:UpdateAssumeRolePolicy needed)"
      logerror "   or set AWS_PROVIDER_INTEGRATION_ID to an existing provider integration of environment $environment: playground secrets set AWS_PROVIDER_INTEGRATION_ID --value cspi-xxxxx --plain"
      exit 1
    fi
  fi
  # always rewritten: keeps the permissions of an existing role in line with the examples
  aws iam put-role-policy --role-name "$role_name" --policy-name kdp-ccloud-provider-integration \
    --policy-document "$(ccloud_aws_provider_integration_permissions "$account")" > /dev/null

  pi=$(confluent provider-integration list --environment "$environment" -o json 2> /dev/null | jq -c --arg arn "$role_arn" '[.[] | select(.customer_role_arn == $arn)][0] // empty')
  if [ -z "$pi" ]
  then
    log "🤝 creating the Confluent Cloud provider integration kdp-aws-${user_name} in environment $environment, for the IAM role $role_name"
    if ! pi=$(confluent provider-integration create "kdp-aws-${user_name}" --cloud aws --customer-role-arn "$role_arn" --environment "$environment" -o json 2> /dev/null)
    then
      logerror "❌ could not create the provider integration (confluent provider-integration create kdp-aws-${user_name} --cloud aws --customer-role-arn $role_arn --environment $environment)"
      exit 1
    fi
  fi
  pi_id=$(jq -r '.id' <<< "$pi")
  cc_role=$(jq -r '.iam_role_arn' <<< "$pi")
  external_id=$(jq -r '.external_id' <<< "$pi")

  trust=$(aws iam get-role --role-name "$role_name" --query Role.AssumeRolePolicyDocument --output json)
  if ! jq -e --arg p "$cc_role" --arg e "$external_id" '([.Statement[] | select(.Principal.AWS == $p and .Action == "sts:AssumeRole" and .Condition.StringEquals["sts:ExternalId"] == $e)] | length > 0) and ([.Statement[] | select(.Principal.AWS == $p and .Action == "sts:TagSession")] | length > 0)' <<< "$trust" > /dev/null 2>&1
  then
    log "🔐 allowing $cc_role (provider integration $pi_id) to assume $role_name"
    # only the provider integration of the current environment: a statement of a deleted provider integration
    # becomes an invalid principal that IAM refuses in any later update. Confluent Cloud tags its session: without
    # sts:TagSession the assume fails, and the connector validation only says "Connection pool shut down"
    new_trust=$(jq -nc --arg p "$cc_role" --arg e "$external_id" --arg sid "Confluent${pi_id//[^a-zA-Z0-9]/}" \
      '{Version: "2012-10-17", Statement: [{Sid: $sid, Effect: "Allow", Principal: {AWS: $p}, Action: "sts:AssumeRole", Condition: {StringEquals: {"sts:ExternalId": $e}}}, {Sid: ($sid + "TagSession"), Effect: "Allow", Principal: {AWS: $p}, Action: "sts:TagSession"}]}')
    # the role of a new provider integration takes a moment to exist on the Confluent Cloud side (Invalid principal until then)
    attempt=1
    until aws iam update-assume-role-policy --role-name "$role_name" --policy-document "$new_trust" > /dev/null 2>&1
    do
      if [ $attempt -ge 24 ]
      then
        logerror "❌ could not update the trust policy of $role_name with $cc_role after 2 minutes"
        aws iam update-assume-role-policy --role-name "$role_name" --policy-document "$new_trust"
        exit 1
      fi
      [ $attempt -eq 1 ] && log "⏳ $cc_role is not usable in a trust policy yet, retrying for up to 2 minutes"
      attempt=$((attempt + 1))
      sleep 5
    done
    log "⏳ waiting 15 seconds for IAM to propagate the trust policy"
    sleep 15
  fi

  log "🤝 provider integration $pi_id of environment $environment → $role_arn"
  AWS_PROVIDER_INTEGRATION_ID="$pi_id"
  export AWS_PROVIDER_INTEGRATION_ID
}

# Prints the key file JSON from a GCP_KEYFILE_CONTENT value (escaped, or plain JSON)
function gcp_content_to_keyfile () {
  local content
  content="$1"
  if printf '%s' "$content" | jq -e '.type' > /dev/null 2>&1
  then
    printf '%s\n' "$content"
  else
    printf '"%s"' "$content" | jq -r . 2> /dev/null
  fi
}

# ADC (Application Default Credentials) file path, respecting GOOGLE_APPLICATION_CREDENTIALS
# and CLOUDSDK_CONFIG. Does not check whether the file exists.
function gcp_adc_path () {
  if [ -n "${GOOGLE_APPLICATION_CREDENTIALS:-}" ]
  then
    echo "$GOOGLE_APPLICATION_CREDENTIALS"
  elif [ -n "${CLOUDSDK_CONFIG:-}" ]
  then
    echo "$CLOUDSDK_CONFIG/application_default_credentials.json"
  else
    echo "$HOME/.config/gcloud/application_default_credentials.json"
  fi
}

# Sets GCP_CREDENTIALS_MODE for the example and exports GCP_PROJECT:
#  - sa: a service account key (GCP_KEYFILE_CONTENT, or keyfile.json of the example), written to ${DIR}/keyfile.json
#  - adc: Application Default Credentials, no key: your gcloud login (gcloud auth application-default login), or in CI
#    an external_account file (workload identity federation) set in GOOGLE_APPLICATION_CREDENTIALS
# A fully managed example whose connector never gets the key (provider integration, ccloud_gcp_connector_auth) sets
# GCP_KEYS_NOT_IN_CONNECTOR=true first: it then runs with ADC.
# A self-managed example whose connector loads a service_account key only (GcpCredentials of connect-utils: Spanner,
# Bigtable, Firebase, Cloud Functions, Dataproc) sets GCP_CONNECTOR_NEEDS_SERVICE_ACCOUNT_KEY=true first: with ADC only,
# it stops before starting anything (exit 111 in CI). GCS sink / source and Confluent's Pub/Sub source run with ADC
# through a credentials provider class instead: see gcp_connector_credentials_config.
function handle_gcp_credentials () {
  local example_keyfile="${DIR}/keyfile.json"
  local adc_path adc_type connector_type
  adc_path="$(gcp_adc_path)"

  if [ -z "$GCP_KEYFILE_CONTENT" ] || [ -z "$GCP_PROJECT" ]
  then
    source_secrets_library
    if type load_secrets_env_vars > /dev/null 2>&1
    then
      load_secrets_env_vars GCP_KEYFILE_CONTENT GCP_PROJECT
    fi
  fi

  if [ -n "$GCP_KEYFILE_CONTENT" ]
  then
    export GCP_CREDENTIALS_MODE="sa"
    gcp_content_to_keyfile "$GCP_KEYFILE_CONTENT" > "$example_keyfile"
    chmod 600 "$example_keyfile" 2> /dev/null || true
    log "💭 Using GCP_KEYFILE_CONTENT (service account key) → $example_keyfile"
  elif [ -f "$example_keyfile" ] && [ "$(jq -r '.type // empty' "$example_keyfile" 2> /dev/null)" == "service_account" ]
  then
    export GCP_CREDENTIALS_MODE="sa"
    log "💭 Using the service account key already in $example_keyfile"
  elif [ -f "$adc_path" ]
  then
    adc_type=$(jq -r '.type // empty' "$adc_path" 2> /dev/null)
    connector_type=$(playground state get run.connector_type 2> /dev/null)
    if [ "${GCP_CONNECTOR_NEEDS_SERVICE_ACCOUNT_KEY:-false}" == "true" ]
    then
      if [ -n "$GITHUB_RUN_NUMBER" ]
      then
        logwarn "⏭️ CI has no GCP service account key, and this connector needs one, skipping"
        exit 111
      fi
      logerror "❌ ADC ($adc_type) is not supported by this connector: it loads a service_account JSON key only"
      logerror "   (an authorized_user or external_account file is refused, see the GCP page of the docs)"
      logerror "👉 GCP_KEYFILE_CONTENT (a service account key, playground account gcp setup) is needed for this example"
      exit 1
    fi
    if { [ "$connector_type" == "$CONNECTOR_TYPE_FULLY_MANAGED" ] || [ "$connector_type" == "$CONNECTOR_TYPE_CUSTOM" ]; } && [ "${GCP_KEYS_NOT_IN_CONNECTOR:-false}" != "true" ]
    then
      if [ -n "$GITHUB_RUN_NUMBER" ]
      then
        logwarn "⏭️ CI has no GCP service account key, and this connector needs one, skipping"
        exit 111
      fi
      logerror "❌ ADC ($adc_type) is not supported for this fully managed or custom connector"
      logerror "   the connector runs inside Confluent Cloud and reads a service account key from its config:"
      logerror "   ADC can not be forwarded."
      logerror "👉 GCP_KEYFILE_CONTENT (a service account key) is needed for this example"
      exit 1
    fi
    export GCP_CREDENTIALS_MODE="adc"
    if [ "${GCP_KEYS_NOT_IN_CONNECTOR:-false}" != "true" ]
    then
      cp "$adc_path" "$example_keyfile"
      chmod 600 "$example_keyfile" 2> /dev/null || true
      log "💭 Using ADC ($adc_path) → $example_keyfile (type: $adc_type)"
      logwarn "   the connector runs as $(command -v gcloud > /dev/null 2>&1 && gcloud config get-value account 2> /dev/null || echo you), not as a service account"
    else
      log "💭 Using ADC ($adc_path, type: $adc_type): no service account key"
    fi
  else
    if [ -n "$GITHUB_RUN_NUMBER" ]
    then
      logwarn "⏭️ CI has no GCP credentials (GCP_KEYFILE_CONTENT and GOOGLE_APPLICATION_CREDENTIALS are not set), skipping"
      exit 111
    fi
    logerror "❌ no GCP credentials: GCP_KEYFILE_CONTENT is not set, $example_keyfile is missing, no ADC at $adc_path"
    logerror "👉 for a key-less flow: gcloud auth application-default login"
    exit 1
  fi

  if [ -z "$GCP_PROJECT" ]
  then
    logerror "❌ GCP_PROJECT is not set: playground secrets set GCP_PROJECT --value <project id> --plain, or export it"
    exit 1
  fi
  export GCP_PROJECT
}

# GCS sink, GCS source and Confluent's Pub/Sub source refuse ADC in <prefix>.credentials.path / .json (GcpCredentials of
# connect-utils: service_account only), but accept a custom <prefix>.credentials.provider.class. Call it after
# handle_gcp_credentials, with the config prefix and, for each plugin of the example, its folder in confluent-hub and
# the first version with the hook:
#   gcp_connector_credentials_config gcs confluentinc-kafka-connect-gcs:10.3.0
# It sets GCP_CONNECTOR_CREDENTIALS_CONFIG, the line to put in the connector config:
#  - service account key: "gcs.credentials.path": "/tmp/keyfile.json"
#  - ADC: "gcs.credentials.provider.class": "com.github.vdesabou.GcpApplicationDefaultCredentialsProvider", after
#    building scripts/gcp-adc-credentials-provider (GoogleCredentials.getApplicationDefault(), custom code not supported
#    by Confluent) into the lib folder of each plugin. The docker-compose override of the example sets
#    GOOGLE_APPLICATION_CREDENTIALS=/tmp/keyfile.json, the copy of the ADC written by handle_gcp_credentials.
# A plugin older than its first version with the hook can't run with ADC: stops (exit 111 in CI).
function gcp_connector_credentials_config () {
  local prefix="$1"
  shift
  local provider_dir="${DIR_UTILS}/gcp-adc-credentials-provider"
  local provider_jar="gcp-adc-credentials-provider-1.0.0.jar"
  local item plugin_folder min_version version lib_dir

  if [ "${GCP_CREDENTIALS_MODE:-sa}" != "adc" ]
  then
    GCP_CONNECTOR_CREDENTIALS_CONFIG="\"${prefix}.credentials.path\": \"/tmp/keyfile.json\""
    return 0
  fi

  for item in "$@"
  do
    plugin_folder="${item%%:*}"
    min_version="${item##*:}"
    lib_dir="${DIR_UTILS}/../confluent-hub/${plugin_folder}/lib"
    version=$(jq -r '.version // empty' "${DIR_UTILS}/../confluent-hub/${plugin_folder}/manifest.json" 2> /dev/null)
    if [ -n "$version" ] && [ "$version" != "$min_version" ] && ! version_gt "$version" "$min_version"
    then
      if [ -n "$GITHUB_RUN_NUMBER" ]
      then
        logwarn "⏭️ $plugin_folder $version has no ${prefix}.credentials.provider.class (added in $min_version), and CI has no GCP service account key, skipping"
        exit 111
      fi
      logerror "❌ $plugin_folder $version can't run with ADC: ${prefix}.credentials.provider.class was added in $min_version"
      logerror "👉 GCP_KEYFILE_CONTENT (a service account key, playground account gcp setup) is needed for this version"
      exit 1
    fi
    if [ ! -d "$lib_dir" ]
    then
      logerror "❌ $lib_dir does not exist: the plugin is not installed in confluent-hub"
      exit 1
    fi
  done

  if [ ! -f "${provider_dir}/target/${provider_jar}" ] || [ "${provider_dir}/src/main/java/com/github/vdesabou/GcpApplicationDefaultCredentialsProvider.java" -nt "${provider_dir}/target/${provider_jar}" ]
  then
    log "🏗 Building ${provider_jar} (${prefix}.credentials.provider.class returning your ADC, custom code not supported by Confluent)"
    build_java_component_with_retry "gcp-adc-credentials-provider" docker run -i --rm -v "${provider_dir}":/usr/src/mymaven -v "$HOME/.m2":/root/.m2 -v "${DIR_UTILS}/settings.xml:/tmp/settings.xml" -w /usr/src/mymaven maven:3.9.11-eclipse-temurin-11 mvn -s /tmp/settings.xml package
  fi

  for item in "$@"
  do
    plugin_folder="${item%%:*}"
    cp "${provider_dir}/target/${provider_jar}" "${DIR_UTILS}/../confluent-hub/${plugin_folder}/lib/${provider_jar}"
  done
  log "🔑 ADC through ${prefix}.credentials.provider.class com.github.vdesabou.GcpApplicationDefaultCredentialsProvider (no service account key)"
  GCP_CONNECTOR_CREDENTIALS_CONFIG="\"${prefix}.credentials.provider.class\": \"com.github.vdesabou.GcpApplicationDefaultCredentialsProvider\""
}

# A short-lived (1 hour) access token from the ADC: host gcloud if present, else the google/cloud-sdk image
function gcp_adc_access_token () {
  local adc_path token
  adc_path="$(gcp_adc_path)"
  if command -v gcloud > /dev/null 2>&1
  then
    if token=$(GOOGLE_APPLICATION_CREDENTIALS="$adc_path" gcloud auth application-default print-access-token 2> /dev/null) && [ -n "$token" ]
    then
      echo "$token"
      return 0
    fi
  fi
  docker run -i --rm -v "$adc_path:/tmp/adc.json:ro" -e GOOGLE_APPLICATION_CREDENTIALS=/tmp/adc.json google/cloud-sdk:latest \
    gcloud auth application-default print-access-token 2> /dev/null
}

# Creates the container gcloud-config, whose gcloud configuration the gcloud / bq commands of the example reuse:
#   docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud …
# Call it after handle_gcp_credentials: with a service account key it activates it, otherwise (ADC) gcloud gets a
# short-lived access token (auth/access_token_file), valid 1 hour
function gcp_gcloud_config_container () {
  docker rm -f gcloud-config > /dev/null 2>&1 || true
  if [ "$GCP_CREDENTIALS_MODE" == "sa" ]
  then
    docker run -i -v "${DIR}/keyfile.json:/tmp/keyfile.json" --name gcloud-config google/cloud-sdk:latest \
      gcloud auth activate-service-account --project "${GCP_PROJECT}" --key-file /tmp/keyfile.json
    return
  fi

  local token_dir token
  token_dir=$(mktemp -d -t pg-gcp-XXXXXXXXXX)
  if ! token=$(gcp_adc_access_token) || [ -z "$token" ]
  then
    logerror "❌ could not get an access token from the ADC ($(gcp_adc_path)): gcloud auth application-default login"
    exit 1
  fi
  printf '%s' "$token" > "$token_dir/token"
  chmod 644 "$token_dir/token"
  docker run -i -v "$token_dir:/tmp/gcp-auth" --name gcloud-config google/cloud-sdk:latest \
    sh -c "gcloud config set auth/access_token_file /tmp/gcp-auth/token && gcloud config set project ${GCP_PROJECT}" > /dev/null 2>&1
  log "🔏 the gcloud commands of the example use a short-lived access token from the ADC (valid 1 hour)"
}

# Fully managed GCP connectors (ccloud/fm-gcp-*): sets GCP_CONNECTOR_AUTH_CONFIG to the authentication part of the
# connector config, to write as "$GCP_CONNECTOR_AUTH_CONFIG," in its JSON. Call it after handle_gcp_credentials (run
# with GCP_KEYS_NOT_IN_CONNECTOR=true), gcp_gcloud_config_container and bootstrap_ccloud_environment.
#  - a service account key and no GCP_PROVIDER_INTEGRATION_ID: the key, as before. $1 is the name of the key field
#    of the connector (gcs.credentials.config, keyfile, gcp.pubsub.credentials.json…)
#  - otherwise (ADC: your gcloud login): "Google service account impersonation" with the Confluent
#    Cloud provider integration GCP_PROVIDER_INTEGRATION_ID (environment, playground secrets, CI variable). Without it,
#    ccloud_gcp_provider_integration finds or creates the one of the current Confluent Cloud environment
function ccloud_gcp_connector_auth () {
  local key_field="$1"

  if [ -z "$GCP_PROVIDER_INTEGRATION_ID" ]
  then
    source_secrets_library
    if type load_secrets_env_vars > /dev/null 2>&1
    then
      load_secrets_env_vars GCP_PROVIDER_INTEGRATION_ID
    fi
  fi

  if [ "$GCP_CREDENTIALS_MODE" == "sa" ] && [ -z "$GCP_PROVIDER_INTEGRATION_ID" ]
  then
    local content
    content=$(jq -aRs . "${DIR}/keyfile.json" | sed 's/^"//' | sed 's/"$//')
    log "🔑 the connector authenticates with the service account key $(jq -r '.client_email // empty' "${DIR}/keyfile.json") (set GCP_PROVIDER_INTEGRATION_ID to use a provider integration instead)"
    GCP_CONNECTOR_AUTH_CONFIG="\"authentication.method\": \"Google cloud service account\", \"$key_field\": \"$content\""
    return
  fi

  if [ -z "$GCP_PROVIDER_INTEGRATION_ID" ]
  then
    if [ -n "$GITHUB_RUN_NUMBER" ]
    then
      logwarn "⏭️ GCP_PROVIDER_INTEGRATION_ID is not set: CI has no GCP service account key and a fully managed connector needs a provider integration, skipping"
      exit 111
    fi
    ccloud_gcp_provider_integration
  fi

  export GCP_PROVIDER_INTEGRATION_ID
  log "🤝 the connector authenticates with the Confluent Cloud provider integration $GCP_PROVIDER_INTEGRATION_ID (Google service account impersonation, no key in its config)"
  GCP_CONNECTOR_AUTH_CONFIG="\"authentication.method\": \"Google service account impersonation\", \"provider.integration.id\": \"$GCP_PROVIDER_INTEGRATION_ID\""
}

# finds or creates the Confluent Cloud provider integration kdp-gcp-<user> of the current environment, which
# impersonates the service account GCP_PROVIDER_INTEGRATION_SERVICE_ACCOUNT (default kdp-ccloud-pi@<GCP_PROJECT>, it
# holds the roles of the examples), then exports GCP_PROVIDER_INTEGRATION_ID. Needs the gcloud-config container
function ccloud_gcp_provider_integration () {
  local environment user_name name sa pi pi_id cc_sa status attempt
  environment=$(playground state get ccloud.ENVIRONMENT)
  if [ -z "$environment" ]
  then
    logerror "❌ no Confluent Cloud environment in the playground state: call bootstrap_ccloud_environment first"
    exit 1
  fi
  sa="${GCP_PROVIDER_INTEGRATION_SERVICE_ACCOUNT:-kdp-ccloud-pi@${GCP_PROJECT}.iam.gserviceaccount.com}"
  user_name=$(echo "${USER}" | tr -cd 'a-zA-Z0-9_.-' | cut -c1-40)
  name="kdp-gcp-${user_name}"

  local list
  list=$(confluent provider-integration v2 list --cloud gcp --environment "$environment" -o json 2> /dev/null)
  # one provider integration per service account and environment: reuse the one bound to $sa, whatever its name
  pi=$(jq -c --arg sa "$sa" '[.[] | select(.customer_google_service_account == $sa and .status == "CREATED")][0] // empty' <<< "$list" 2> /dev/null)
  if [ -n "$pi" ]
  then
    GCP_PROVIDER_INTEGRATION_ID=$(jq -r '.id' <<< "$pi")
    log "🤝 provider integration $GCP_PROVIDER_INTEGRATION_ID ($(jq -r '.display_name' <<< "$pi")) of environment $environment → $sa"
    export GCP_PROVIDER_INTEGRATION_ID
    return
  fi
  # a draft left by an interrupted run
  pi=$(jq -c --arg n "$name" '[.[] | select(.display_name == $n and .status == "DRAFT")][0] // empty' <<< "$list" 2> /dev/null)

  if [ -z "$pi" ]
  then
    log "🤝 creating the Confluent Cloud provider integration $name in environment $environment"
    if ! pi=$(confluent provider-integration v2 create "$name" --cloud gcp --environment "$environment" -o json 2> /dev/null)
    then
      logerror "❌ could not create the provider integration (confluent provider-integration v2 create $name --cloud gcp --environment $environment)"
      exit 1
    fi
  fi
  pi_id=$(jq -r '.id' <<< "$pi")
  cc_sa=$(jq -r '.google_service_account' <<< "$pi")

  log "🔐 allowing $cc_sa (provider integration $pi_id) to impersonate $sa"
  # the Google service account of a new provider integration takes a moment to exist ("does not exist" until then)
  attempt=1
  until docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud iam service-accounts add-iam-policy-binding "$sa" \
    --project "$GCP_PROJECT" --member "serviceAccount:$cc_sa" --role roles/iam.serviceAccountTokenCreator --condition None --quiet > /dev/null 2>&1
  do
    if [ $attempt -ge 24 ]
    then
      logerror "❌ could not grant roles/iam.serviceAccountTokenCreator on $sa to $cc_sa after 2 minutes (iam.serviceAccounts.setIamPolicy on $sa needed)"
      logerror "   or set GCP_PROVIDER_INTEGRATION_ID to an existing provider integration of environment $environment"
      docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud iam service-accounts add-iam-policy-binding "$sa" \
        --project "$GCP_PROJECT" --member "serviceAccount:$cc_sa" --role roles/iam.serviceAccountTokenCreator --condition None --quiet > /dev/null
      exit 1
    fi
    [ $attempt -eq 1 ] && log "⏳ $cc_sa does not exist yet, retrying for up to 2 minutes"
    attempt=$((attempt + 1))
    sleep 5
  done
  if ! status=$(confluent provider-integration v2 update "$pi_id" --gcp-service-account "$sa" --environment "$environment" 2>&1)
  then
    logerror "❌ could not update the provider integration $pi_id with $sa: $(grep -v deprecated <<< "$status")"
    exit 1
  fi

  # the IAM binding takes a few minutes to be effective
  attempt=1
  until status=$(confluent provider-integration v2 validate "$pi_id" --environment "$environment" 2>&1) && ! grep -qiE "error|fail" <<< "$status"
  do
    if [ $attempt -ge 20 ]
    then
      logerror "❌ the provider integration $pi_id does not validate after 10 minutes: $status"
      exit 1
    fi
    [ $attempt -eq 1 ] && log "⏳ waiting for the IAM binding to be effective (confluent provider-integration v2 validate $pi_id), up to 10 minutes"
    attempt=$((attempt + 1))
    sleep 30
  done
  log "🤝 provider integration $pi_id ($name) of environment $environment → $sa"
  GCP_PROVIDER_INTEGRATION_ID="$pi_id"
  export GCP_PROVIDER_INTEGRATION_ID
}

function delete_redshift_security_group_with_retry {
  local CLUSTER_TO_DELETE=$1
  aws redshift wait cluster-deleted --cluster-identifier "$CLUSTER_TO_DELETE" 2>/dev/null
  log "Delete security group sg$CLUSTER_TO_DELETE, if required"
  local SG_DELETE_RETRIES=${SG_DELETE_RETRIES:-5}
  local sg_deleted=false
  for sg_attempt in $(seq 1 "$SG_DELETE_RETRIES"); do
      sleep 120
      if aws ec2 delete-security-group --group-name sg$CLUSTER_TO_DELETE
      then
          sg_deleted=true
          break
      fi
  done
  if [ "$sg_deleted" != true ]
  then
      logwarn "Failed to delete security group sg$CLUSTER_TO_DELETE after cluster $CLUSTER_TO_DELETE was deleted - it will not be retried"
  fi
}

# Deletes a Redshift cluster and, only if that succeeds, its security group (via
# delete_redshift_security_group_with_retry - skipped on failure so callers don't block
# on "aws redshift wait cluster-deleted" for a cluster that isn't actually being deleted).
function delete_redshift_cluster {
  local CLUSTER_TO_DELETE=$1
  local error
  error=$(aws redshift delete-cluster --cluster-identifier $CLUSTER_TO_DELETE --skip-final-cluster-snapshot 2>&1)
  if [ $? -eq 0 ]
  then
      log "Cluster $CLUSTER_TO_DELETE deleted successfully"
      # Once the cluster is gone it never reappears in a future describe-clusters scan,
      # so this is the only chance the reaper gets to clean up its security group.
      delete_redshift_security_group_with_retry "$CLUSTER_TO_DELETE"
      return 0
  else
      logwarn "Failed to delete cluster $CLUSTER_TO_DELETE: $error"
      return 1
  fi
}

# Scans for this script's own Redshift clusters (by REAP_PREFIX) older than
# REDSHIFT_REAP_MAX_AGE_HOURS (env override, default 6) and reaps each one via
# delete_redshift_cluster. Call once, before creating this run's own cluster.
function reap_stale_redshift_clusters {
  local REAP_PREFIX=$1
  local REDSHIFT_REAP_MAX_AGE_HOURS=${REDSHIFT_REAP_MAX_AGE_HOURS:-6}
  log "Reap AWS Redshift clusters matching ${REAP_PREFIX}* older than ${REDSHIFT_REAP_MAX_AGE_HOURS}h, if any"
  set +e
  local NOW_EPOCH=$(date -u +%s)
  local STALE_CLUSTERS=$(aws redshift describe-clusters --query "Clusters[?starts_with(ClusterIdentifier, '${REAP_PREFIX}')].[ClusterIdentifier,ClusterCreateTime]" --output text)
  if [ -n "$STALE_CLUSTERS" ]
  then
      local STALE_NAME STALE_CREATE_TIME STALE_CREATE_EPOCH AGE_HOURS
      while IFS=$'\t' read -r STALE_NAME STALE_CREATE_TIME
      do
          [ -z "$STALE_NAME" ] && continue
          if [[ "$OSTYPE" == "darwin"* ]]
          then
              STALE_CREATE_EPOCH=$(date -j -u -f "%Y-%m-%dT%H:%M:%S" "${STALE_CREATE_TIME%%.*}" +%s 2>/dev/null)
          else
              STALE_CREATE_EPOCH=$(date -u -d "$STALE_CREATE_TIME" +%s 2>/dev/null)
          fi
          [ -z "$STALE_CREATE_EPOCH" ] && continue
          AGE_HOURS=$(( (NOW_EPOCH - STALE_CREATE_EPOCH) / 3600 ))
          if [ "$AGE_HOURS" -ge "$REDSHIFT_REAP_MAX_AGE_HOURS" ]
          then
              logwarn "Reaping orphaned Redshift cluster $STALE_NAME (age ${AGE_HOURS}h)"
              delete_redshift_cluster "$STALE_NAME"
          fi
      done <<< "$STALE_CLUSTERS"
  fi
  set -e
}

function wait_for_end_of_hibernation () {
     MAX_WAIT=600
     CUR_WAIT=0
     set +e
     log "⌛ Waiting up to $MAX_WAIT seconds for end of hibernation to happen (it can take several minutes)"
     curl -X POST "${SERVICENOW_URL}/api/now/table/incident" --user admin:"$SERVICENOW_PASSWORD" -H 'Accept: application/json' -H 'Content-Type: application/json' -H 'cache-control: no-cache' -d '{"short_description": "This is test"}' > /tmp/out.txt 2>&1
     while [[ $(cat /tmp/out.txt) =~ "Sign in to the site to wake your instance" ]] || ! [[ $(cat /tmp/out.txt) =~ "made_sla" ]]
     do
          sleep 10
          curl -X POST "${SERVICENOW_URL}/api/now/table/incident" --user admin:"$SERVICENOW_PASSWORD" -H 'Accept: application/json' -H 'Content-Type: application/json' -H 'cache-control: no-cache' -d '{"short_description": "This is test"}' > /tmp/out.txt 2>&1
          CUR_WAIT=$(( CUR_WAIT+10 ))
          if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]; then
               echo -e "\nERROR: The logs still show 'Sign in to the site to wake your instance' after $MAX_WAIT seconds.\n"
               exit 1
          fi
     done
     log "The instance is ready !"
     set -e
}

# free tier Capella clusters are turned off after 72 hours of inactivity
# set COUCHBASE_CAPELLA_FREE_TIER=false for a paid cluster
function couchbase_capella_ensure_cluster_on () {
  if [ -z "$COUCHBASE_CAPELLA_API_KEY" ] || [ -z "$COUCHBASE_CAPELLA_ORG_ID" ] || [ -z "$COUCHBASE_CAPELLA_PROJECT_ID" ] || [ -z "$COUCHBASE_CAPELLA_CLUSTER_ID" ]
  then
    logwarn "🛋️ COUCHBASE_CAPELLA_API_KEY, COUCHBASE_CAPELLA_ORG_ID, COUCHBASE_CAPELLA_PROJECT_ID or COUCHBASE_CAPELLA_CLUSTER_ID is not set, not checking if Capella cluster is turned on"
    return 0
  fi

  local cluster_path="clusters/${COUCHBASE_CAPELLA_CLUSTER_ID}"
  if [ "${COUCHBASE_CAPELLA_FREE_TIER:-true}" == "true" ]
  then
    cluster_path="clusters/freeTier/${COUCHBASE_CAPELLA_CLUSTER_ID}"
  fi
  local url="https://cloudapi.cloud.couchbase.com/v4/organizations/${COUCHBASE_CAPELLA_ORG_ID}/projects/${COUCHBASE_CAPELLA_PROJECT_ID}/${cluster_path}"

  local response
  response=$(curl -s -H "Authorization: Bearer ${COUCHBASE_CAPELLA_API_KEY}" "$url")
  local state
  state=$(echo "$response" | jq -r '.currentState // empty' 2>/dev/null)
  if [ -z "$state" ]
  then
    logerror "❌ could not get Capella cluster ${COUCHBASE_CAPELLA_CLUSTER_ID} state: $response"
    exit 1
  fi
  log "🛋️ Capella cluster ${COUCHBASE_CAPELLA_CLUSTER_ID} state is ${state}"
  if [ "$state" == "healthy" ]
  then
    return 0
  fi

  if [ "$state" == "turnedOff" ]
  then
    log "🔌 Turning on Capella cluster ${COUCHBASE_CAPELLA_CLUSTER_ID}"
    local http_code
    http_code=$(curl -s -o /tmp/capella_turn_on.txt -w '%{http_code}' -X POST -H "Authorization: Bearer ${COUCHBASE_CAPELLA_API_KEY}" -H "Content-Type: application/json" "${url}/activationState")
    if [ "$http_code" != "202" ]
    then
      logerror "❌ failed to turn on Capella cluster ${COUCHBASE_CAPELLA_CLUSTER_ID} (http code $http_code): $(cat /tmp/capella_turn_on.txt)"
      exit 1
    fi
  fi

  local max_wait=900
  local cur_wait=0
  log "⌛ Waiting up to $max_wait seconds for Capella cluster ${COUCHBASE_CAPELLA_CLUSTER_ID} to be healthy"
  while [ "$state" != "healthy" ]
  do
    sleep 30
    cur_wait=$(( cur_wait+30 ))
    if [[ "$cur_wait" -gt "$max_wait" ]]
    then
      logerror "❌ Capella cluster ${COUCHBASE_CAPELLA_CLUSTER_ID} is still ${state} after $max_wait seconds"
      exit 1
    fi
    state=$(curl -s -H "Authorization: Bearer ${COUCHBASE_CAPELLA_API_KEY}" "$url" | jq -r '.currentState // empty' 2>/dev/null)
    log "⏳ Capella cluster ${COUCHBASE_CAPELLA_CLUSTER_ID} state is ${state}"
  done
  log "✅ Capella cluster ${COUCHBASE_CAPELLA_CLUSTER_ID} is healthy"
}

# Databricks SQL warehouses auto stop after some inactivity (10 minutes minimum)
# usage: databricks_ensure_sql_warehouse_running <server hostname> <token> <http path>
function databricks_ensure_sql_warehouse_running () {
  local host="${1#https://}"
  host="${host%%/*}"
  local token="$2"
  local http_path="$3"

  if [ -z "$host" ] || [ -z "$token" ] || [ -z "$http_path" ]
  then
    logwarn "🧱 Databricks hostname, token or http path is not set, not checking if SQL warehouse is running"
    return 0
  fi

  if [[ "$http_path" != *"/warehouses/"* ]]
  then
    logwarn "🧱 Databricks http path $http_path is not a SQL warehouse, not checking if it is running"
    return 0
  fi

  local warehouse_id="${http_path##*/}"
  local url="https://${host}/api/2.0/sql/warehouses/${warehouse_id}"

  local max_wait=900
  local cur_wait=0
  local start_requested=0
  local state=""
  while true
  do
    local response
    response=$(curl -s -H "Authorization: Bearer ${token}" "$url")
    state=$(echo "$response" | jq -r '.state // empty' 2>/dev/null)
    if [ -z "$state" ]
    then
      logwarn "🧱 could not get Databricks SQL warehouse ${warehouse_id} state, not checking if it is running: $response"
      return 0
    fi
    log "🧱 Databricks SQL warehouse ${warehouse_id} state is ${state}"

    case "$state" in
      RUNNING)
        break
        ;;
      STOPPED)
        if [ $start_requested -eq 0 ]
        then
          log "🔌 Starting Databricks SQL warehouse ${warehouse_id}"
          local http_code
          http_code=$(curl -s -o /tmp/databricks_warehouse_start.txt -w '%{http_code}' -X POST -H "Authorization: Bearer ${token}" "${url}/start")
          if [ "$http_code" != "200" ]
          then
            # the connector would only fail minutes later with a JDBC "Communication link failure", fail now with the real reason
            # (e.g. denyReason INACTIVE: Databricks blocks all compute in the workspace)
            local message
            message=$(jq -r '[.message // empty] + [.details[]?.metadata.denyReason // empty | "(denyReason: " + . + ")"] | join(" ")' /tmp/databricks_warehouse_start.txt 2>/dev/null)
            logerror "❌ Databricks refused to start SQL warehouse ${warehouse_id} (http code $http_code): ${message:-$(cat /tmp/databricks_warehouse_start.txt)}"
            cat /tmp/databricks_warehouse_start.txt
            echo ""
            exit 1
          fi
          start_requested=1
        fi
        ;;
      DELETING|DELETED)
        logerror "❌ Databricks SQL warehouse ${warehouse_id} is ${state}"
        exit 1
        ;;
    esac

    if [[ "$cur_wait" -ge "$max_wait" ]]
    then
      logerror "❌ Databricks SQL warehouse ${warehouse_id} is still ${state} after $max_wait seconds"
      exit 1
    fi
    sleep 10
    cur_wait=$(( cur_wait+10 ))
  done
  log "✅ Databricks SQL warehouse ${warehouse_id} is running"
}

# Run one SQL statement on a Databricks all-purpose cluster (Command Execution API, as the SQL
# Statement Execution API only takes a SQL warehouse) and print its rows as a JSON array.
# Exits with the Databricks error message when it fails.
function databricks_cluster_sql_statement () {
  local host="$1"
  local token="$2"
  local cluster_id="$3"
  local statement="$4"
  local api="https://${host}/api/1.2"

  local response
  response=$(curl -s -X POST -H "Authorization: Bearer ${token}" -H "Content-Type: application/json" -d "$(jq -n --arg cluster_id "$cluster_id" '{clusterId: $cluster_id, language: "sql"}')" "${api}/contexts/create")
  local context_id
  context_id=$(echo "$response" | jq -r '.id // empty' 2>/dev/null)
  if [ -z "$context_id" ]
  then
    logerror "❌ could not create an execution context on Databricks cluster ${cluster_id}: $response"
    exit 1
  fi

  response=$(curl -s -X POST -H "Authorization: Bearer ${token}" -H "Content-Type: application/json" -d "$(jq -n --arg cluster_id "$cluster_id" --arg context_id "$context_id" --arg statement "$statement" '{clusterId: $cluster_id, contextId: $context_id, language: "sql", command: $statement}')" "${api}/commands/execute")
  local command_id
  command_id=$(echo "$response" | jq -r '.id // empty' 2>/dev/null)

  local status=""
  local cur_wait=0
  while [ ! -z "$command_id" ]
  do
    response=$(curl -s -G -H "Authorization: Bearer ${token}" --data-urlencode "clusterId=${cluster_id}" --data-urlencode "contextId=${context_id}" --data-urlencode "commandId=${command_id}" "${api}/commands/status")
    status=$(echo "$response" | jq -r '.status // empty' 2>/dev/null)
    if [ "$status" != "Queued" ] && [ "$status" != "Running" ] && [ "$status" != "Cancelling" ]
    then
      break
    fi
    if [[ "$cur_wait" -ge 120 ]]
    then
      break
    fi
    sleep 2
    cur_wait=$(( cur_wait+2 ))
  done
  curl -s -o /dev/null -X POST -H "Authorization: Bearer ${token}" -H "Content-Type: application/json" -d "$(jq -n --arg cluster_id "$cluster_id" --arg context_id "$context_id" '{clusterId: $cluster_id, contextId: $context_id}')" "${api}/contexts/destroy"

  if [ "$status" != "Finished" ] || [ "$(echo "$response" | jq -r '.results.resultType // empty' 2>/dev/null)" == "error" ]
  then
    local message
    message=$(echo "$response" | jq -r '.results.summary // .results.cause // .error // empty' 2>/dev/null)
    logerror "❌ Databricks statement <$statement> ${status:-failed}: ${message:-$response}"
    exit 1
  fi
  echo "$response" | jq -c 'if (.results.data | type) == "array" then .results.data else [] end'
}

# Run one SQL statement on a Databricks SQL warehouse (SQL Statement Execution API), or on an
# all-purpose cluster when the http path is not a SQL warehouse one, and print
# its rows as a JSON array (data_array). Exits with the Databricks error message when it fails,
# for example "[INSUFFICIENT_PERMISSIONS] ... does not have SELECT on Table ..." or
# "PERMISSION_DENIED: ... does not have READ FILES on External Location ...".
function databricks_sql_statement () {
  local host="${1#https://}"
  host="${host%%/*}"
  local token="$2"
  local http_path="$3"
  local statement="$4"

  if [[ "$http_path" != *"/warehouses/"* ]]
  then
    databricks_cluster_sql_statement "$host" "$token" "${http_path##*/}" "$statement"
    return $?
  fi
  local warehouse_id="${http_path##*/}"

  local payload
  payload=$(jq -n --arg statement "$statement" --arg warehouse_id "$warehouse_id" '{statement: $statement, warehouse_id: $warehouse_id, wait_timeout: "50s", on_wait_timeout: "CANCEL"}')
  local response
  response=$(curl -s -X POST -H "Authorization: Bearer ${token}" -H "Content-Type: application/json" -d "$payload" "https://${host}/api/2.0/sql/statements/")
  local state
  state=$(echo "$response" | jq -r '.status.state // empty' 2>/dev/null)
  if [ "$state" != "SUCCEEDED" ]
  then
    local message
    message=$(echo "$response" | jq -r '.status.error.message // .message // empty' 2>/dev/null)
    logerror "❌ Databricks statement <$statement> ${state:-failed}: ${message:-$response}"
    exit 1
  fi
  echo "$response" | jq -c '.result.data_array // []'
}

# Wait until a Databricks table holds the expected number of rows, and fail the test otherwise.
# The lag of the Databricks Delta Lake sink reaches 0 even when its COPY INTO fails (the staging
# S3 writer commits the offsets first), so the lag alone does not prove anything landed in the table.
function databricks_wait_for_table_rows () {
  local host="$1"
  local token="$2"
  local http_path="$3"
  local table="$4"
  local expected="$5"
  local max_wait="${6:-120}"

  local cur_wait=0
  local count=""
  log "⏳ Waiting up to $max_wait seconds for $expected rows in Databricks table $table"
  while true
  do
    local rows
    # logerror writes to stdout: print the captured output when the statement fails (exit in a subshell)
    if ! rows=$(databricks_sql_statement "$host" "$token" "$http_path" "SELECT COUNT(*) FROM $table")
    then
      echo "$rows"
      exit 1
    fi
    count=$(echo "$rows" | jq -r '.[0][0] // empty')
    if [ "$count" == "$expected" ]
    then
      log "✅ Databricks table $table has $count rows"
      return 0
    fi
    if [[ "$cur_wait" -ge "$max_wait" ]]
    then
      logerror "❌ Databricks table $table has ${count:-0} rows after $max_wait seconds, expected $expected"
      logerror "🔎 the connector log only shows 'java.sql.SQLException (SQLState=HY000, vendorCode=500051)' when COPY INTO fails: the real error is in the Query History of the SQL warehouse (COPY INTO $table)"
      exit 1
    fi
    sleep 10
    cur_wait=$(( cur_wait+10 ))
  done
}

# Assert a topic is empty, and fail the test if it is not.
#
# `playground topic consume --min-expected-messages 0` does NOT assert anything: with 0 the
# CLI skips its count check entirely and only warns when the topic is missing. The Salesforce
# sink tests used it for error-responses, so a partial failure (one good record plus N errored
# ones) satisfied "success-responses >= 1" and the errors were never looked at. Also used for
# DLQ topics (dlq-<connector id>) of fully managed connectors.
function assert_topic_empty() {
  local topic="$1"
  local nb_messages=""

  local out="" rc=0 had_errexit=0

  # Callers run under `set -e`, so the count must be read with errexit off: otherwise a
  # non-zero exit from the CLI kills the test script on this very line and none of the
  # diagnostics below ever run.
  case $- in
    *e*) had_errexit=1 ;;
  esac

  # Decide existence directly instead of inferring it from a log line. Matching "does not
  # exist" in the output was unsound in both directions: an empty or failed topic list is
  # byte-identical to a genuinely absent topic (false pass), and the message is produced by
  # logwarn, which returns early under PG_LOG_LEVEL=INFO (false failure).
  # The list and its status must be captured separately. Piping straight into grep yields
  # grep's status, which makes a failed or empty topic list indistinguishable from a
  # genuinely absent topic - the silent pass this helper exists to prevent. get-topic-list
  # prints nothing and still exits 0 when it cannot resolve the broker container, so an
  # empty list is treated as "could not determine", not "absent".
  local topics="" list_rc=0
  set +e
  topics="$(playground get-topic-list 2>&1)"
  list_rc=$?
  if [ $had_errexit -eq 1 ]
  then
    set -e
  fi

  if [ $list_rc -ne 0 ] || [ -z "$topics" ]
  then
    logerror "❌ could not list topics (rc=$list_rc), refusing to assume $topic is empty"
    printf '%s\n' "$topics"
    return 1
  fi

  if ! printf '%s\n' "$topics" | grep -qFx "$topic"
  then
    log "✅ topic $topic contains no records (topic does not exist)"
    return 0
  fi

  set +e
  out="$(playground topic get-number-records -t "$topic" 2>&1)"
  rc=$?
  if [ $had_errexit -eq 1 ]
  then
    set -e
  fi
  # Take the last purely-numeric line: stderr is merged in (deliberately, so it can be
  # shown on failure) and a warning flushed after the count would otherwise be read as it.
  nb_messages="$(printf '%s\n' "$out" | grep -oE '^[0-9]+$' | tail -1)"

  # The topic exists, so the count must be a number. Anything else means it could not be
  # determined - a failed docker exec, an unknown CP version, an empty awk sum - and must
  # fail rather than silently pass.
  if [ $rc -ne 0 ] || [ -z "$nb_messages" ]
  then
    logerror "❌ could not determine the record count for $topic (rc=$rc), refusing to assume it is empty"
    printf '%s\n' "$out"
    return 1
  fi

  if [ "$nb_messages" -gt 0 ]
  then
    logerror "❌ topic $topic should be empty but contains $nb_messages message(s)"
    playground topic consume --topic "$topic" --max-messages -1 || true
    return 1
  fi

  log "✅ topic $topic is empty, as expected"
}

function connect_cp_version_greater_than_8 () {
  if [ ! -z "$CP_CONNECT_TAG" ] && version_gt $CP_CONNECT_TAG "7.9.99"
  then
    return 0
  elif [ ! -z "$TAG_BASE" ] && version_gt $TAG_BASE "7.9.99"
  then
    return 0
  else
    return 1
  fi
}

# Write the latest version of every Confluent Hub plugin to <file>, one markdown table line per plugin:
# | <owner>-<name> | <version> | <license> | <owner name> | <release date> | [documentation](<url>) |
# (the format of the README of vdesabou/kafka-docker-playground-connect, which it replaces: callers look a plugin up
# with grep "<owner>-<name> " and cut -d "|" -f 3 (version), 5 (owner), 6 (release date), 7 (documentation)).
# A plugin removed from the Hub gets no line. Falls back to that README if the Hub API does not answer.
function get_connector_versions_from_hub () {
  local file="$1"
  local json_file="${file}.json"
  local i
  for i in 1 2 3
  do
    if curl -s --max-time 60 -o "$json_file" 'https://api.hub.confluent.io/api/plugins?per_page=100000' \
      && jq -e 'type == "array" and length > 0' "$json_file" > /dev/null 2>&1
    then
      jq -r '.[] | "| \(.owner.username)-\(.name) | \(.version) | \(.license[0].name) | \(.owner.name) | \(.release_date) | [documentation](\(.documentation_url)) |"' "$json_file" > "$file"
      rm -f "$json_file"
      return 0
    fi
    sleep 5
  done
  rm -f "$json_file"
  logwarn "Confluent Hub API did not answer, using the README of vdesabou/kafka-docker-playground-connect for connector versions" >&2
  curl -s https://raw.githubusercontent.com/vdesabou/kafka-docker-playground-connect/master/README.md -o "$file"
}

# The JWT keystore of the Salesforce examples generated or imported by 'playground account salesforce setup':
# one per user, outside the repository (git clean can't remove it), next to the secrets store.
function salesforce_user_keystore_path () {
  echo "${PLAYGROUND_SECRETS_DIR:-$HOME/.config/kafka-docker-playground}/salesforce-confluent.keystore.jks"
}

# Copy the user keystore into every Salesforce example folder (and the extra folders given, e.g. a
# reproduction model): the docker compose files mount it from there, sometimes from the folder of
# another example. Only rewrites a copy that differs. Logs go to stderr.
#
#   salesforce_sync_user_keystore "$root_folder" "$PWD"
function salesforce_sync_user_keystore () {
  local root="$1"
  shift
  local user_keystore folder replaced=0
  user_keystore="$(salesforce_user_keystore_path)"
  if [ ! -f "$user_keystore" ]
  then
    return 0
  fi
  for folder in "$root"/connect/connect-salesforce-* "$root"/ccloud/fm-salesforce-* "$@"
  do
    if [ ! -d "$folder" ] || cmp -s "$user_keystore" "$folder/salesforce-confluent.keystore.jks"
    then
      continue
    fi
    if [ -f "$folder/salesforce-confluent.keystore.jks" ]
    then
      replaced=1
    fi
    rm -rf "$folder/salesforce-confluent.keystore.jks"
    cp "$user_keystore" "$folder/salesforce-confluent.keystore.jks"
  done
  if [ $replaced -eq 1 ]
  then
    log "🔐 using your Salesforce keystore $user_keystore (copied into the example folders)" >&2
  fi
}

# Writes the shared Salesforce JWT keystore to <dir>/salesforce-confluent.keystore.jks: from
# SALESFORCE_JWT_KEYSTORE_BASE64 when it is set (a GitHub Actions secret of CI),
# else from the S3 bucket (Confluent employees with AWS credentials). Logs go to stderr: callers use command
# substitution. The caller checks the file is there.
function salesforce_get_shared_jwt_keystore () {
  local target_dir="$1"
  local keystore_path="$target_dir/salesforce-confluent.keystore.jks"

  # a previous aborted run may have left a directory at this path (docker bind mount of a missing file)
  rm -rf "$keystore_path"
  if [ -n "$SALESFORCE_JWT_KEYSTORE_BASE64" ]
  then
    # command: the base64 function of this file runs busybox in docker, which has no --decode
    if printf '%s' "$SALESFORCE_JWT_KEYSTORE_BASE64" | tr -d ' \r\n' | command base64 --decode > "$keystore_path" 2> /dev/null && [ -s "$keystore_path" ]
    then
      log "🔐 Salesforce JWT keystore written from SALESFORCE_JWT_KEYSTORE_BASE64" >&2
      return 0
    fi
    rm -f "$keystore_path"
    logwarn "⚠️ SALESFORCE_JWT_KEYSTORE_BASE64 is not valid base64, trying the S3 bucket" >&2
  fi
  (cd "$target_dir" && get_3rdparty_file "salesforce-confluent.keystore.jks") >&2
}

# The CI results (one file per test, CP version and connector version, written by scripts/run-tests.sh) live in the
# ci/ folder of the ci-results branch of the repository: public, one commit without history, pushed by the
# "Publish CI results" job of ci.yml. Downloads them to <dir>/ci/ (no git, no token: the tarball of the current commit).
# Returns 1 when the branch can't be read (not created yet, network).
#
#   ci_results_download "$tmp_dir"
CI_RESULTS_REPOSITORY="vdesabou/kafka-docker-playground"
CI_RESULTS_BRANCH="ci-results"
function ci_results_download () {
  local dir="$1" sha
  mkdir -p "$dir/ci"
  # the commit first: a tarball URL with the commit id is never a stale cached copy of the branch
  sha=$(git ls-remote "https://github.com/${CI_RESULTS_REPOSITORY}.git" "refs/heads/${CI_RESULTS_BRANCH}" 2> /dev/null | awk '{ print $1 }')
  if [ -z "$sha" ]
  then
    return 1
  fi
  curl -fsSL --retry 3 --retry-all-errors "https://codeload.github.com/${CI_RESULTS_REPOSITORY}/tar.gz/${sha}" -o "$dir/ci-results.tar.gz" \
    && tar -xzf "$dir/ci-results.tar.gz" -C "$dir" --strip-components=1
  local ret=$?
  rm -f "$dir/ci-results.tar.gz"
  return $ret
}

# Sanitizes, in place, the output of a CI run before it leaves the job (the ci-results branch): the values of the CI
# secrets (GitHub masks them in the job logs only) and of the CI variables that identify an account or a resource (see
# ci_mask_identifiers), the secret-looking values, hostnames and emails are redacted, IPs, LDAP DNs and hashes are
# kept. Fails, leaving the file as it is, when python3 or the sanitizer fail: the caller must not share it then.
#
#   sanitize_ci_log "$file_output"
function sanitize_ci_log () {
  local file="$1" root
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
  [ -n "$root_folder" ] && root="$root_folder"
  if ! python3 -I "$root/tools/report-common/sanitizer.py" --keep ips,ldap-dns,hashes \
      --workflow-secrets "$root/.github/workflows/ci.yml" < "$file" > "$file.sanitized"
  then
    rm -f "$file.sanitized"
    return 1
  fi
  mv "$file.sanitized" "$file"
}

# GitHub Actions only: masks (***) in the job logs, which are public, the values of the CI variables that identify an
# account or a resource: the ${{ vars.* }} of ci.yml named *ENVIRONMENT, *CLUSTER_NAME, *_ID, *_ARN or *_EMAIL
# (environment and cluster names, org / tenant / project / integration ids, role ARNs, account emails). GitHub masks
# the secrets, not the variables.
# Same rule as _WORKFLOW_ID_VAR_RE of tools/report-common/sanitizer.py, which redacts them from the output uploaded to
# the ci-results branch. Values shorter than 6 characters are left (a mask that short hides unrelated words).
#
#   ci_mask_identifiers
function ci_mask_identifiers () {
  [ "$GITHUB_ACTIONS" == "true" ] || return 0
  local root name value
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
  [ -n "$root_folder" ] && root="$root_folder"
  for name in $(grep -oE '^[[:space:]]*[A-Za-z0-9_]*(ENVIRONMENT|CLUSTER_NAME|_ID|_ARN|_EMAIL)[[:space:]]*:[[:space:]]*\$\{\{[[:space:]]*vars\.' \
      "$root/.github/workflows/ci.yml" | sed -E 's/^[[:space:]]*([A-Za-z0-9_]+).*/\1/' | sort -u)
  do
    value="${!name}"
    [ ${#value} -ge 6 ] && echo "::add-mask::$value"
  done
  return 0
}

# Masks the organization id that 'confluent login' prints ('Logged in as "<email>" for organization "<uuid>" ("<name>").')
# in the output of a command, keeping its exit code:
#
#   ccloud_mask_org_id confluent login --save
function ccloud_mask_org_id () {
  "$@" 2>&1 | sed -E 's/(organization )"[0-9a-fA-F-]{36}"/\1"<ORG-ID>"/g'
  return "${PIPESTATUS[0]}"
}

# helm chart version of a CFK version (environment/cfk/start.sh, playground cfk operator upgrade)
function get_cfk_helm_chart_version() {
  local cfk_version="$1"
  
  case "$cfk_version" in
    3.4.0) echo "0.2038.1" ;;
    3.3.1) echo "0.1718.99" ;;
    3.3.0) echo "0.1718.10" ;;
    3.2.4) echo "0.1514.158" ;;
    3.2.3) echo "0.1514.76" ;;
    3.2.2) echo "0.1514.40" ;;
    3.2.1) echo "0.1514.19" ;;
    3.2.0) echo "0.1514.1" ;;
    3.1.3) echo "0.1351.147" ;;
    3.1.2) echo "0.1351.103" ;;
    3.1.1) echo "0.1351.59" ;;
    3.1.0) echo "0.1351.24" ;;
    3.0.5) echo "0.1263.163" ;;
    3.0.4) echo "0.1263.124" ;;
    3.0.3) echo "0.1263.105" ;;
    3.0.2) echo "0.1263.79" ;;
    3.0.1) echo "0.1263.34" ;;
    3.0.0) echo "0.1263.8" ;;
    2.11.6) echo "0.1193.192" ;;
    2.11.5) echo "0.1193.151" ;;
    2.11.4) echo "0.1193.108" ;;
    2.11.3) echo "0.1193.70" ;;
    2.11.2) echo "0.1193.47" ;;
    2.11.1) echo "0.1193.34" ;;
    2.11.0) echo "0.1193.1" ;;
    2.10.6) echo "0.1145.181" ;;
    2.10.5) echo "0.1145.141" ;;
    2.10.4) echo "0.1145.102" ;;
    2.10.3) echo "0.1145.71" ;;
    2.10.2) echo "0.1145.50" ;;
    2.10.1) echo "0.1145.35" ;;
    2.9.10) echo "0.1033.238" ;;
    2.9.9) echo "0.1033.196" ;;
    2.9.8) echo "0.1033.150" ;;
    2.9.7) echo "0.1033.110" ;;
    2.9.6) echo "0.1033.87" ;;
    2.9.5) echo "0.1033.71" ;;
    *)
      # a version released after this table: the latest chart of that app version in the helm repository
      local chart
      chart=$(helm search repo confluentinc/confluent-for-kubernetes --versions -o json 2> /dev/null | jq -r --arg v "$cfk_version" '[.[] | select(.app_version == $v)][0].version // empty')
      if [[ -n "$chart" ]]
      then
        echo "$chart"
        return 0
      fi
      logerror "❌ CFK version $cfk_version is not supported (not in the table of playground, nor in the helm repository confluentinc: helm repo update confluentinc?)"
      logerror "   Supported versions: 3.4.0, 3.3.1, 3.3.0, 3.2.4, 3.2.3, 3.2.2, 3.2.1, 3.2.0, 3.1.3, 3.1.2, 3.1.1, 3.1.0, 3.0.5, 3.0.4, 3.0.3, 3.0.2, 3.0.1, 3.0.0, 2.11.6, 2.11.5, 2.11.4, 2.11.3, 2.11.2, 2.11.1, 2.11.0, 2.10.6, 2.10.5, 2.10.4, 2.10.3, 2.10.2, 2.10.1, 2.9.10, 2.9.9, 2.9.8, 2.9.7, 2.9.6, 2.9.5"
      return 1
      ;;
  esac
}

# 🔧 the low-level commands a playground command runs (kubectl, helm, docker exec, ansible-galaxy...), printed so that
# the user sees what is done and can replay it by hand. log_command prints (on stderr), run_logged prints then runs
function log_command () {
    # --polled: a command a wait loop runs again and again, printed once
    local prefix="🔧"
    if [[ "$1" == "--polled" ]]
    then
        prefix="🔎 polled:"
        shift
    fi
    local line="" arg special='[][[:space:]'"'"'"{}*$;&|<>()`\\!?#~]'
    for arg in "$@"
    do
        if [[ -z "$arg" ]] || [[ "$arg" =~ $special ]]
        then
            line+=" '${arg//\'/\'\\\'\'}'"
        else
            line+=" $arg"
        fi
    done
    # on stderr: still printed when the output of the command is redirected (> /dev/null) or captured ($(...))
    log "${prefix}${line}" >&2
}

function run_logged () {
    log_command "$@"
    "$@"
}

# ☸️ playground cfk: the custom resources of the cfk environments, in the order of an upgrade (controllers first)
CFK_CR_KINDS="kraftcontroller zookeeper kafka connect schemaregistry ksqldb kafkarestproxy controlcenter"

function cfk_cr_list () {
    # "kind/name" of every CFK custom resource of the namespace, controllers first
    local kind
    for kind in $CFK_CR_KINDS
    do
        kubectl -n confluent get "$kind" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | sed "/^$/d; s|^|${kind}/|"
    done
}

function cfk_statefulset_generation () {
    kubectl -n confluent get statefulset "$1" -o jsonpath='{.metadata.generation}' 2>/dev/null
}

function cfk_print_events () {
    # $1 name of the custom resource, $2 epoch seconds: the events of the CR and of its pods since then
    local name="$1" since="$2"
    log "📣 events of $name and its pods since $(date -d "@$since" +%H:%M:%S 2> /dev/null || date -r "$since" +%H:%M:%S) (Warning, and Normal except the pod lifecycle):"
    log_command kubectl -n confluent get events --sort-by=.lastTimestamp
    kubectl -n confluent get events -o json 2>/dev/null | jq -r --arg n "$name" --argjson since "$since" '
        .items[]
        | select((.involvedObject.name == $n) or (.involvedObject.name | test("^" + $n + "-[0-9]+$")))
        | select(((.lastTimestamp // .eventTime // .metadata.creationTimestamp) | sub("\\.[0-9]+"; "") | fromdateiso8601) >= $since)
        | select(.type == "Warning" or ((.reason | IN("Pulled", "Pulling", "Created", "Started", "Scheduled", "SuccessfulCreate", "NoPods")) | not))
        | "   " + (if .type == "Warning" then "⚠️ " else "ℹ️ " end) + ((.lastTimestamp // .eventTime // .metadata.creationTimestamp) | sub("\\.[0-9]+"; "") | sub("Z$"; "") | sub("^.*T"; "")) + " " + .involvedObject.name + " " + .reason + ": " + (.message | gsub("\n"; " ") | .[0:220])' 2>/dev/null | sort -k2 | uniq
}

function cfk_apply_failed () {
    # $1 kind/name: the message of a reconcile the operator fails (condition reason ApplyFailed), empty otherwise. The
    # CR stays in phase RUNNING meanwhile: kubectl get and the phase say nothing
    kubectl -n confluent get "$1" -o json 2> /dev/null | jq -r '[.status.conditions[]? | select(.reason == "ApplyFailed" and .status == "False") | .message] | first // empty'
}

function cfk_wait_rollout () {
    # $1 kind/name of the custom resource, $2 statefulset generation before the change, $3 timeout in seconds, $4 epoch
    # seconds of the change. Waits for CFK to reconcile the change: the statefulset changed or not (120 s: a busy operator
    # was seen reconciling a change 57 s after it), every pod
    # restarted on the new revision and Ready (printed as they roll), then the CR back to phase RUNNING
    local cr="$1" generation_before="$2" timeout="$3" since="$4"
    local kind="${cr%%/*}" name="${cr#*/}"
    local deadline=$(( $(date +%s) + timeout ))
    local generation="" i
    log "⏳ $cr: waiting for CFK to reconcile the change (up to 120 s: does it change the statefulset?)"
    log_command --polled kubectl -n confluent get statefulset "$name" -o 'jsonpath={.metadata.generation}'
    for i in $(seq 1 60)
    do
        generation=$(cfk_statefulset_generation "$name")
        if [[ -n "$generation" ]] && [[ "$generation" != "$generation_before" ]]
        then
            break
        fi
        sleep 2
    done
    if [[ -z "$generation" ]] || [[ "$generation" == "$generation_before" ]]
    then
        local apply_failed
        apply_failed=$(cfk_apply_failed "$cr")
        if [[ -n "$apply_failed" ]]
        then
            logerror "❌ $cr: the operator does not apply the change (condition ApplyFailed, the CR still says RUNNING): $apply_failed"
            log_command kubectl -n confluent get "$kind" "$name" -o 'jsonpath={.status.conditions}'
            log_command kubectl -n confluent logs deployment/confluent-operator --tail=50
            kubectl -n confluent logs deployment/confluent-operator --tail=100 2> /dev/null | grep -E '"level":"(ERROR|WARN)"' | grep "\"name\":\"$name\"" | tail -3 | jq -r '"   " + .level + " " + .msg + ": " + (.error // "")' 2> /dev/null | cut -c1-300
            return 1
        fi
        log "ℹ️ $cr: statefulset $name unchanged, no pod restarted"
    else
        local selector replicas update_revision observed rolled="" pod pods_ready
        selector=$(kubectl -n confluent get statefulset "$name" -o json | jq -r '.spec.selector.matchLabels | to_entries | map("\(.key)=\(.value)") | join(",")')
        log "⏳ $cr: CFK rolls the pods of statefulset $name (generation $generation_before → $generation), one at a time"
        log_command --polled kubectl -n confluent get statefulset "$name" -o 'jsonpath={.status.updateRevision}'
        log_command --polled kubectl -n confluent get pods -l "$selector" -L controller-revision-hash
        while true
        do
            # CFK can change the statefulset more than once during a roll: compare with its current generation
            read -r replicas update_revision observed generation < <(kubectl -n confluent get statefulset "$name" -o jsonpath='{.spec.replicas} {.status.updateRevision} {.status.observedGeneration} {.metadata.generation}')
            pods_ready=$(kubectl -n confluent get pods -l "$selector" -o json | jq -r --arg rev "$update_revision" '
                .items[]
                | select(.metadata.labels["controller-revision-hash"] == $rev)
                | select(.metadata.deletionTimestamp == null)
                | select([.status.conditions[]? | select(.type == "Ready" and .status == "True")] | length > 0)
                | .metadata.name' | sort)
            for pod in $pods_ready
            do
                if [[ " $rolled " != *" $pod "* ]]
                then
                    rolled="$rolled $pod"
                    log "   🔁 $pod restarted on the new revision and Ready ($(date +%H:%M:%S))"
                fi
            done
            if [[ "$observed" == "$generation" ]] && [[ $(echo "$pods_ready" | sed '/^$/d' | wc -l | tr -d ' ') -ge "$replicas" ]]
            then
                break
            fi
            if [[ $(date +%s) -gt $deadline ]]
            then
                logerror "❌ $cr: the pods did not all restart on the new revision in ${timeout}s"
                kubectl -n confluent get pods -l "$selector" -o wide
                kubectl -n confluent get pods -l "$selector" -o json | jq -r '.items[] | .metadata.name as $p | .status.containerStatuses[]? | select(.state.waiting != null) | "   ❌ \($p) \(.name): \(.state.waiting.reason) \(.state.waiting.message // "" | .[0:200])"'
                cfk_print_events "$name" "$since"
                return 1
            fi
            sleep 5
        done
    fi
    local phase=""
    log_command --polled kubectl -n confluent get "$kind" "$name" -o 'jsonpath={.status.phase}'
    while true
    do
        phase=$(kubectl -n confluent get "$kind" "$name" -o jsonpath='{.status.phase}' 2>/dev/null)
        if [[ "$phase" == "RUNNING" ]]
        then
            break
        fi
        if [[ $(date +%s) -gt $deadline ]]
        then
            logerror "❌ $cr: phase $phase, not RUNNING after ${timeout}s"
            cfk_print_events "$name" "$since"
            return 1
        fi
        sleep 5
    done
    log "✅ $cr: RUNNING"
}

function cfk_patch_and_wait () {
    # $1 kind/name, $2 patch, $3 patch type (merge, json, strategic), $4 timeout in seconds, $5 1 to not wait
    local cr="$1" patch="$2" type="${3:-merge}" timeout="${4:-900}" no_wait="$5"
    local name="${cr#*/}" generation_before since output
    generation_before=$(cfk_statefulset_generation "$name")
    since=$(date +%s)
    log_command kubectl -n confluent patch "$cr" --type "$type" -p "$patch"
    if ! output=$(kubectl -n confluent patch "$cr" --type "$type" -p "$patch" 2>&1)
    then
        logerror "❌ kubectl patch $cr failed: $output"
        return 1
    fi
    log "☸️ $output"
    if [[ "$output" == *"(no change)"* ]] || [[ "$no_wait" == "1" ]]
    then
        return 0
    fi
    local rc=0
    cfk_wait_rollout "$cr" "$generation_before" "$timeout" "$since" || rc=1
    cfk_print_events "$name" "$since"
    return $rc
}

function cfk_print_versions () {
    # image and phase of each custom resource, and the image each pod runs
    local cr
    for cr in $(cfk_cr_list)
    do
        printf "   %-28s %-10s %s\n" "$cr" "$(kubectl -n confluent get "$cr" -o jsonpath='{.status.phase}')" "$(kubectl -n confluent get "$cr" -o jsonpath='{.spec.image.application} (init {.spec.image.init})')"
    done
    kubectl -n confluent get pods -o json | jq -r '.items[] | select(.metadata.labels["platform.confluent.io/type"] != null) | "   pod \(.metadata.name): \(.spec.containers[0].image)"' | sort
}

function cfk_kmj_wait () {
    # $1 KRaftMigrationJob, $2 phase to reach (DUAL-WRITE, COMPLETE), $3 timeout in seconds: prints each phase and
    # sub-phase of the job as the operator goes through them, with the time spent in the previous one
    local job="$1" target="$2" timeout="$3"
    local start now deadline state previous="" previous_at phase sub message
    start=$(date +%s)
    previous_at=$start
    deadline=$(( start + timeout ))
    log_command --polled kubectl -n confluent get kraftmigrationjob "$job" -o 'jsonpath={.status.phase} {.status.subPhase}'
    while true
    do
        now=$(date +%s)
        state=$(kubectl -n confluent get kraftmigrationjob "$job" -o jsonpath='{.status.phase} {.status.subPhase}' 2> /dev/null)
        phase="${state%% *}"
        sub="${state#* }"
        if [[ -n "$phase" ]] && [[ "$state" != "$previous" ]]
        then
            if [[ -n "$previous" ]]
            then
                log "🚚 $(printf '%-11s %-48s' "$phase" "$sub") (previous step: $(( now - previous_at )) s, total $(( now - start )) s)"
            else
                log "🚚 $(printf '%-11s %-48s' "$phase" "$sub")"
            fi
            previous="$state"
            previous_at=$now
        fi
        if [[ "$phase" == "$target" ]]
        then
            log "✅ KRaftMigrationJob $job: $target after $(( now - start )) s"
            return 0
        fi
        if [[ "$phase" == "FAILURE" ]] || [[ $now -gt $deadline ]]
        then
            message=$(kubectl -n confluent get kraftmigrationjob "$job" -o jsonpath='{.status.message}' 2> /dev/null)
            logerror "❌ KRaftMigrationJob $job: ${phase:-?} / ${sub:-?} after $(( now - start )) s${message:+: $message}"
            log_command kubectl -n confluent logs deployment/confluent-operator --tail=200
            kubectl -n confluent logs deployment/confluent-operator --tail=200 2> /dev/null | grep -iE "migration|error" | tail -10 | cut -c1-300
            kubectl -n confluent get pods
            return 1
        fi
        sleep 10
    done
}

function cfk_kmj_locks () {
    # the CRs that still carry the lock annotation of the migration
    local cr lock locked=""
    for cr in kafka/kafka kraftcontroller/kraftcontroller zookeeper/zookeeper
    do
        lock=$(kubectl -n confluent get "$cr" -o json 2> /dev/null | jq -r '[.metadata.annotations // {} | to_entries[] | select(.key | test("kraft-migration-cr-lock"))] | length')
        if [[ "${lock:-0}" != "0" ]]
        then
            locked="${locked:+$locked }$cr"
        fi
    done
    echo "$locked"
}

# ServiceNow Personal Developer Instance helpers, used by the servicenow examples and playground account servicenow
# Print "awake" when $SERVICENOW_URL (ending with /) answers the REST API with JSON (whatever the
# credentials), "hibernating" when it answers the Instance Hibernating page, "waking" when it answers a
# gateway error (502/503/504, what an instance answers for a minute or two while it wakes up),
# "unknown" otherwise.
function servicenow_instance_state() {
  local response=""

  response=$(curl -s -m 30 -u admin:"$SERVICENOW_PASSWORD" -H 'Accept: application/json' "${SERVICENOW_URL}api/now/table/sys_user?sysparm_limit=1")
  if echo "$response" | jq -e . > /dev/null 2>&1
  then
    echo "awake"
  elif echo "$response" | grep -qi "hibernat"
  then
    echo "hibernating"
  elif echo "$response" | grep -qiE "502 Bad Gateway|503 Service|504 Gateway"
  then
    echo "waking"
  else
    echo "unknown"
  fi
}

# Personal Developer Instances hibernate when unused. When $SERVICENOW_URL is hibernating, wake it up
# with scripts/servicenow-instance-wakeup/wakeup.py (Playwright: logs in to developer.servicenow.com
# with SERVICENOW_DEVELOPER_USERNAME / SERVICENOW_DEVELOPER_PASSWORD and clicks the wake up button of
# "Manage my instance"), then wait for the REST API to answer. The portal login alone usually wakes the
# instance, so a failure of wakeup.py (status not readable on a redesigned page) is only a warning: the
# REST API decides. When the instance is already waking up (gateway error), just wait. Does nothing
# when the instance is awake.
function servicenow_wake_up_instance() {
  local state="" wait=0 max_wait=900 out_dir=""
  # examples: DIR_UTILS is scripts/; the playground CLI: root_folder is the repository
  local script_dir="${DIR_UTILS:-}/servicenow-instance-wakeup"
  if [ ! -d "$script_dir" ]
  then
    script_dir="${root_folder:-}/scripts/servicenow-instance-wakeup"
  fi

  state=$(servicenow_instance_state)
  if [ "$state" == "hibernating" ]
  then
    if [ -z "$SERVICENOW_DEVELOPER_USERNAME" ] || [ -z "$SERVICENOW_DEVELOPER_PASSWORD" ]
    then
      logerror "❌ ServiceNow instance $SERVICENOW_URL is hibernating: wake it up at https://developer.servicenow.com (Manage my instance), or export SERVICENOW_DEVELOPER_USERNAME and SERVICENOW_DEVELOPER_PASSWORD (your ServiceNow ID) to do it automatically"
      return 1
    fi

    log "🛌 ServiceNow instance $SERVICENOW_URL is hibernating, waking it up (it can take several minutes)"
    out_dir=$(mktemp -d /tmp/servicenow-wakeup-XXXXXX)
    chmod 777 "$out_dir"
    if ! docker run --rm -e USERNAME="$SERVICENOW_DEVELOPER_USERNAME" -e PASSWORD="$SERVICENOW_DEVELOPER_PASSWORD" \
      -v "$script_dir:/wakeup:ro" -v "$out_dir:/out" mcr.microsoft.com/playwright/python:v1.48.0-noble \
      bash -c "pip install -q --disable-pip-version-check --root-user-action=ignore playwright==1.48.0 > /dev/null && python3 -I /wakeup/wakeup.py /out 600"
    then
      logwarn "🛌 wakeup.py did not confirm that $SERVICENOW_URL is Online (screenshots in $out_dir), the portal login usually wakes it up anyway: checking the REST API"
    fi
  elif [ "$state" == "waking" ]
  then
    log "🛌 ServiceNow instance $SERVICENOW_URL is waking up (gateway error)"
  else
    return 0
  fi

  log "⌛ Waiting up to $max_wait seconds for the REST API of $SERVICENOW_URL to answer"
  while [ "$(servicenow_instance_state)" != "awake" ]
  do
    if [ $wait -ge $max_wait ]
    then
      logerror "❌ ServiceNow instance $SERVICENOW_URL still does not answer the REST API after $max_wait seconds${out_dir:+ (screenshots in $out_dir)}: wake it up at https://developer.servicenow.com (Manage my instance)"
      return 1
    fi
    sleep 15
    wait=$((wait + 15))
  done
  [ -n "$out_dir" ] && rm -rf "$out_dir"
  log "🛌 ServiceNow instance $SERVICENOW_URL is awake"
}

# Make sure user admin of $SERVICENOW_URL (ending with /) can use basic authentication on the REST
# API, which the ServiceNow examples and connectors use. Recent ServiceNow releases answer 401 to
# basic authentication unless the Identity Type of the user is Machine (User Administration > Users >
# admin > Identity Type). The UI login still works then, so this logs in with login.do like a browser,
# takes the session token g_ck from a UI page, and sets identity_type=machine on admin with the REST
# Table API in that session.
function servicenow_ensure_machine_identity() {
  local code="" jar="" ck="" gck="" sys_id="" page="" response=""

  code=$(curl -s -o /dev/null -w "%{http_code}" -u admin:"$SERVICENOW_PASSWORD" "${SERVICENOW_URL}api/now/table/sys_user?sysparm_limit=1")
  if [ "$code" != "401" ]
  then
    return 0
  fi

  log "🤖 ServiceNow answers 401 to basic authentication for admin, setting its Identity Type to Machine"
  jar=$(mktemp)
  ck=$(curl -s -c "$jar" -b "$jar" "${SERVICENOW_URL}login.do" | grep -oE 'name="sysparm_ck"[^>]*value="[^"]*"' | sed -E 's/.*value="([^"]*)".*/\1/' | head -1)
  # a 401 with the right password is the Identity Type; with a wrong one, the UI login says so too
  if curl -s -c "$jar" -b "$jar" -L \
    --data-urlencode "user_name=admin" --data-urlencode "user_password=$SERVICENOW_PASSWORD" \
    --data-urlencode "sys_action=sysverb_login" --data-urlencode "sysparm_ck=$ck" \
    --data-urlencode "ni.nolog.user_password=true" "${SERVICENOW_URL}login.do" | grep -qi "User name or password invalid"
  then
    rm -f "$jar"
    logerror "❌ the password of admin is wrong: ServiceNow answers 'User name or password invalid' to the UI login too (the 401 is not the Identity Type)"
    logerror "👉 reset it at https://developer.servicenow.com (Manage my instance > Manage instance password), then playground account servicenow setup --password <new password>"
    return 1
  fi

  for page in navpage.do home.do
  do
    gck=$(curl -s -c "$jar" -b "$jar" -L "${SERVICENOW_URL}${page}" | grep -oE "g_ck *= *['\"][a-f0-9]{20,}['\"]" | grep -oE '[a-f0-9]{20,}' | head -1)
    if [ ! -z "$gck" ]
    then
      break
    fi
  done
  if [ -z "$gck" ]
  then
    rm -f "$jar"
    logerror "❌ could not log in to $SERVICENOW_URL as admin: check SERVICENOW_PASSWORD, or set Identity Type to Machine on admin by hand (see the README of the example)"
    return 1
  fi

  sys_id=$(curl -s -c "$jar" -b "$jar" -H "X-UserToken: $gck" -H 'Accept: application/json' "${SERVICENOW_URL}api/now/table/sys_user?sysparm_query=user_name=admin&sysparm_fields=sys_id" | jq -r '.result[0].sys_id // empty' 2> /dev/null) || sys_id=""
  if [ ! -z "$sys_id" ]
  then
    response=$(curl -s -c "$jar" -b "$jar" -X PATCH -H "X-UserToken: $gck" -H 'Accept: application/json' -H 'Content-Type: application/json' -d '{"identity_type": "machine"}' "${SERVICENOW_URL}api/now/table/sys_user/${sys_id}?sysparm_fields=identity_type")
  fi
  rm -f "$jar"

  code=$(curl -s -o /dev/null -w "%{http_code}" -u admin:"$SERVICENOW_PASSWORD" "${SERVICENOW_URL}api/now/table/sys_user?sysparm_limit=1")
  if [ "$code" != "200" ]
  then
    logerror "❌ basic authentication as admin still answers HTTP $code after setting its Identity Type to Machine (response: ${response:-no session after the UI login, is MFA or SSO enabled on admin?}). Set it by hand (see the README of the example)"
    return 1
  fi
  log "🤖 Identity Type of admin is now Machine"
}
