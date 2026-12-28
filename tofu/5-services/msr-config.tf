# Harbor settings MSR's chart has no value for, applied after MSR is up.
#
# Harbor creates the project "library" as public, which lets anyone list it and
# pull from it without logging in. A Job on the msr child sets it private
# through the Harbor API, with the admin password from the msr-admin Secret
# (msr-secrets.tf). It waits for harbor-core, so it can run before MSR is
# ready, and setting the project private again is harmless.
#
# Like msr-child-secrets, it reaches the child through a resources
# ServiceTemplate backed by a Secret on the mothership. That Secret holds no
# credentials; it only has to be of the type Sveltos accepts.

locals {
  msr_config_script = <<-EOT
    set -eu
    printf 'machine msr-harbor-core login admin password %s\n' "$HARBOR_ADMIN_PASSWORD" > /work/netrc
    url=http://msr-harbor-core/api/v2.0/projects/library
    i=0
    until curl -fsS --netrc-file /work/netrc -o /dev/null "$url"; do
      i=$((i + 1)); [ "$i" -lt 90 ] || exit 1; sleep 10
    done
    curl -fsS --netrc-file /work/netrc -X PUT -H 'Content-Type: application/json' \
      -d '{"metadata":{"public":"false"}}' "$url"
    curl -fsS --netrc-file /work/netrc "$url" | grep -q '"public":"false"'
    echo "library is private"
  EOT

  # The project runai (private) and its pull-only robot robot$runai+pull, whose
  # secret is set to the value from 1Password (msr-robot-runai), so the runai
  # child's pull Secret can be built without reading anything back from MSR.
  msr_robot_script = <<-EOT
    set -eu
    printf 'machine msr-harbor-core login admin password %s\n' "$HARBOR_ADMIN_PASSWORD" > /work/admin.netrc
    api=http://msr-harbor-core/api/v2.0
    c() { curl -sS --netrc-file /work/admin.netrc -H 'Content-Type: application/json' "$@"; }
    i=0
    until c -f -o /dev/null "$api/projects/library"; do
      i=$((i + 1)); [ "$i" -lt 90 ] || exit 1; sleep 10
    done
    code=$(c -o /dev/null -w '%%{http_code}' -X POST \
      -d '{"project_name":"runai","metadata":{"public":"false"}}' "$api/projects")
    echo "project runai: $code"
    case "$code" in 201|409) ;; *) exit 1 ;; esac
    code=$(c -o /work/robot.json -w '%%{http_code}' -X POST \
      -d '{"name":"pull","level":"project","duration":-1,"permissions":[{"kind":"project","namespace":"runai","access":[{"resource":"repository","action":"pull"}]}]}' \
      "$api/robots")
    echo "robot pull: $code"
    case "$code" in 201|409) ;; *) cat /work/robot.json; exit 1 ;; esac
    # Project robots are listed only per project; split the list per robot.
    pid=$(c "$api/projects/runai" | grep -o '"project_id":[0-9]*' | head -1 | cut -d: -f2)
    id=$(c "$api/robots?q=Level%3Dproject%2CProjectID%3D$pid&page_size=100" | sed 's/},{"creation_time"/}\n{"creation_time"/g' |
      grep '"name":"robot\$runai+pull"' | grep -o '"id":[0-9]*' | head -1 | cut -d: -f2)
    [ -n "$id" ] || { echo "robot id not found"; exit 1; }
    printf '{"secret":"%s"}' "$ROBOT_SECRET" > /work/secret.json
    code=$(c -o /dev/null -w '%%{http_code}' -X PATCH --data @/work/secret.json "$api/robots/$id")
    echo "robot secret set: $code"
    [ "$code" = 200 ]
    printf 'machine msr-harbor-core login robot$runai+pull password %s\n' "$ROBOT_SECRET" > /work/robot.netrc
    code=$(curl -s -o /dev/null -w '%%{http_code}' --netrc-file /work/robot.netrc \
      "http://msr-harbor-core/service/token?service=harbor-registry&scope=repository:runai/check:pull")
    echo "robot token: $code"
    [ "$code" = 200 ]
  EOT

  # Content trust on the project runai: MSR then refuses to serve an artifact
  # from it that has no Cosign signature (Harbor: "deployment security",
  # enable_content_trust_cosign). Every image in the project must be signed
  # before this is switched on, also a base image that a later build pulls
  # from MSR. Off sets it back, so the variable is the single source.
  msr_content_trust_script = <<-EOT
    set -eu
    printf 'machine msr-harbor-core login admin password %s\n' "$HARBOR_ADMIN_PASSWORD" > /work/netrc
    url=http://msr-harbor-core/api/v2.0/projects/runai
    i=0
    until curl -fsS --netrc-file /work/netrc -o /dev/null "$url"; do
      i=$((i + 1)); [ "$i" -lt 90 ] || exit 1; sleep 10
    done
    curl -fsS --netrc-file /work/netrc -X PUT -H 'Content-Type: application/json' \
      -d '{"metadata":{"public":"false","enable_content_trust_cosign":"${var.msr_runai_content_trust}"}}' "$url"
    curl -fsS --netrc-file /work/netrc "$url" | grep -q '"enable_content_trust_cosign":"${var.msr_runai_content_trust}"'
    echo "runai content trust (cosign): ${var.msr_runai_content_trust}"
  EOT

  # A proxy-cache project for Docker Hub: MSR fetches an image from Docker Hub
  # on the first pull and serves it from its own storage afterwards. The
  # endpoint is anonymous. The project is private, has a storage quota, and
  # the listed users get the Guest role (pull only). Harbor adds a 7-day tag
  # retention rule to a new proxy-cache project by itself. MSR cannot limit
  # which upstream repositories such a project fetches, so the admission
  # policy in runai-restrict.tf refuses images from it.
  msr_proxy_cache_script = <<-EOT
    set -eu
    printf 'machine msr-harbor-core login admin password %s\n' "$HARBOR_ADMIN_PASSWORD" > /work/netrc
    api=http://msr-harbor-core/api/v2.0
    p='${var.msr_proxy_cache_project}'
    bytes=${var.msr_proxy_cache_quota_gib * 1024 * 1024 * 1024}
    c() { curl -sS --netrc-file /work/netrc -H 'Content-Type: application/json' "$@"; }
    i=0
    until c -f -o /dev/null "$api/projects/library"; do
      i=$((i + 1)); [ "$i" -lt 90 ] || exit 1; sleep 10
    done
    code=$(c -o /dev/null -w '%%{http_code}' -X POST \
      -d '{"name":"docker-hub","type":"docker-hub","url":"https://hub.docker.com","insecure":false}' "$api/registries")
    echo "registry endpoint docker-hub: $code"
    case "$code" in 201|409) ;; *) exit 1 ;; esac
    rid=$(c "$api/registries?q=name%3Ddocker-hub" | grep -o '"id":[0-9]*' | head -1 | cut -d: -f2)
    [ -n "$rid" ] || { echo "registry endpoint id not found"; exit 1; }
    code=$(c -o /dev/null -w '%%{http_code}' -X POST \
      -d "{\"project_name\":\"$p\",\"registry_id\":$rid,\"metadata\":{\"public\":\"false\"},\"storage_limit\":$bytes}" "$api/projects")
    echo "project $p: $code"
    case "$code" in 201|409) ;; *) exit 1 ;; esac
    c "$api/projects/$p" > /work/project.json
    grep -q "\"registry_id\":$rid" /work/project.json || { echo "project $p exists but is not a proxy cache for docker-hub"; exit 1; }
    pid=$(grep -o '"project_id":[0-9]*' /work/project.json | head -1 | cut -d: -f2)
    qid=$(c "$api/quotas?reference=project&reference_id=$pid" | grep -o '"id":[0-9]*' | head -1 | cut -d: -f2)
    [ -n "$qid" ] || { echo "quota id not found"; exit 1; }
    code=$(c -o /dev/null -w '%%{http_code}' -X PUT -d "{\"hard\":{\"storage\":$bytes}}" "$api/quotas/$qid")
    echo "quota $bytes bytes: $code"
    [ "$code" = 200 ]
    c "$api/quotas/$qid" | grep -q "\"storage\":$bytes" || { echo "quota not set"; exit 1; }
    for u in ${join(" ", var.msr_proxy_cache_guests)}; do
      code=$(c -o /dev/null -w '%%{http_code}' -X POST \
        -d "{\"role_id\":3,\"member_user\":{\"username\":\"$u\"}}" "$api/projects/$p/members")
      echo "guest $u: $code"
      case "$code" in 201|409) ;; *) exit 1 ;; esac
    done
    echo "proxy cache $p ready"
  EOT

  # A schedule for garbage collection, which is what frees the space of
  # deleted and expired images; without one MSR never frees anything.
  # Untagged artifacts are kept. The cron has six fields, seconds first, in UTC.
  msr_gc_schedule_script = <<-EOT
    set -eu
    printf 'machine msr-harbor-core login admin password %s\n' "$HARBOR_ADMIN_PASSWORD" > /work/netrc
    url=http://msr-harbor-core/api/v2.0/system/gc/schedule
    body='{"schedule":{"type":"Custom","cron":"${var.msr_gc_cron}"},"parameters":{"delete_untagged":false}}'
    c() { curl -sS --netrc-file /work/netrc -H 'Content-Type: application/json' "$@"; }
    i=0
    until c -f -o /dev/null "http://msr-harbor-core/api/v2.0/projects/library"; do
      i=$((i + 1)); [ "$i" -lt 90 ] || exit 1; sleep 10
    done
    code=$(c -o /dev/null -w '%%{http_code}' -X POST -d "$body" "$url")
    case "$code" in 201) ;; *) code=$(c -o /dev/null -w '%%{http_code}' -X PUT -d "$body" "$url") ;; esac
    echo "garbage collection schedule: $code"
    case "$code" in 200|201) ;; *) exit 1 ;; esac
    c "$url" | grep -qF '"cron":"${var.msr_gc_cron}"' || { echo "schedule not set"; exit 1; }
    echo "garbage collection schedule set: ${var.msr_gc_cron}"
  EOT

  # Optional Jobs, each present only when its variable is set.
  msr_optional_scripts = {
    for k, v in {
      "proxy-cache" = { on = var.msr_proxy_cache_project != "", script = local.msr_proxy_cache_script }
      "gc-schedule" = { on = var.msr_gc_cron != "", script = local.msr_gc_schedule_script }
    } : k => v.script if v.on
  }

  msr_config_job = {
    backoffLimit          = 5
    activeDeadlineSeconds = 3600
  }

  msr_config_pod_security = {
    runAsNonRoot   = true
    runAsUser      = 100
    seccompProfile = { type = "RuntimeDefault" }
  }

  msr_config_container_security = {
    allowPrivilegeEscalation = false
    readOnlyRootFilesystem   = true
    capabilities             = { drop = ["ALL"] }
  }

  msr_config_manifests = {
    "runai-robot.yaml" = yamlencode({
      apiVersion = "batch/v1"
      kind       = "Job"
      # Jobs are immutable: a changed script gets a new name, and Sveltos
      # removes the old Job.
      metadata = { name = "msr-runai-robot-${substr(sha1(local.msr_robot_script), 0, 6)}", namespace = "msr" }
      spec = merge(local.msr_config_job, {
        template = {
          spec = {
            restartPolicy   = "OnFailure"
            securityContext = local.msr_config_pod_security
            containers = [{
              name    = "runai-robot"
              image   = var.msr_config_image
              command = ["sh", "-c", local.msr_robot_script]
              env = [
                {
                  name      = "HARBOR_ADMIN_PASSWORD"
                  valueFrom = { secretKeyRef = { name = "msr-admin", key = "HARBOR_ADMIN_PASSWORD" } }
                },
                {
                  name      = "ROBOT_SECRET"
                  valueFrom = { secretKeyRef = { name = "msr-runai-robot", key = "secret" } }
                },
              ]
              securityContext = local.msr_config_container_security
              volumeMounts    = [{ name = "work", mountPath = "/work" }]
            }]
            volumes = [{ name = "work", emptyDir = { medium = "Memory", sizeLimit = "1Mi" } }]
          }
        }
      })
    })
    "runai-content-trust.yaml" = yamlencode({
      apiVersion = "batch/v1"
      kind       = "Job"
      metadata   = { name = "msr-runai-content-trust-${substr(sha1(local.msr_content_trust_script), 0, 6)}", namespace = "msr" }
      spec = merge(local.msr_config_job, {
        template = {
          spec = {
            restartPolicy   = "OnFailure"
            securityContext = local.msr_config_pod_security
            containers = [{
              name    = "runai-content-trust"
              image   = var.msr_config_image
              command = ["sh", "-c", local.msr_content_trust_script]
              env = [{
                name      = "HARBOR_ADMIN_PASSWORD"
                valueFrom = { secretKeyRef = { name = "msr-admin", key = "HARBOR_ADMIN_PASSWORD" } }
              }]
              securityContext = local.msr_config_container_security
              volumeMounts    = [{ name = "work", mountPath = "/work" }]
            }]
            volumes = [{ name = "work", emptyDir = { medium = "Memory", sizeLimit = "1Mi" } }]
          }
        }
      })
    })
    "library-private.yaml" = yamlencode({
      apiVersion = "batch/v1"
      kind       = "Job"
      metadata   = { name = "msr-library-private", namespace = "msr" }
      spec = {
        backoffLimit          = 5
        activeDeadlineSeconds = 3600
        template = {
          spec = {
            restartPolicy = "OnFailure"
            securityContext = {
              runAsNonRoot   = true
              runAsUser      = 100
              seccompProfile = { type = "RuntimeDefault" }
            }
            containers = [{
              name    = "library-private"
              image   = var.msr_config_image
              command = ["sh", "-c", local.msr_config_script]
              env = [{
                name      = "HARBOR_ADMIN_PASSWORD"
                valueFrom = { secretKeyRef = { name = "msr-admin", key = "HARBOR_ADMIN_PASSWORD" } }
              }]
              securityContext = {
                allowPrivilegeEscalation = false
                readOnlyRootFilesystem   = true
                capabilities             = { drop = ["ALL"] }
              }
              volumeMounts = [{ name = "work", mountPath = "/work" }]
            }]
            volumes = [{ name = "work", emptyDir = { medium = "Memory", sizeLimit = "1Mi" } }]
          }
        }
      }
    })
  }
}

resource "kubernetes_secret_v1" "msr_config" {
  metadata {
    name      = "msr-config"
    namespace = var.k0rdent_namespace
  }
  type = "addons.projectsveltos.io/cluster-profile"
  data = merge(local.msr_config_manifests, {
    for k, script in local.msr_optional_scripts : "${k}.yaml" => yamlencode({
      apiVersion = "batch/v1"
      kind       = "Job"
      metadata   = { name = "msr-${k}-${substr(sha1(script), 0, 6)}", namespace = "msr" }
      spec = merge(local.msr_config_job, {
        template = {
          spec = {
            restartPolicy   = "OnFailure"
            securityContext = local.msr_config_pod_security
            containers = [{
              name    = k
              image   = var.msr_config_image
              command = ["sh", "-c", script]
              env = [{
                name      = "HARBOR_ADMIN_PASSWORD"
                valueFrom = { secretKeyRef = { name = "msr-admin", key = "HARBOR_ADMIN_PASSWORD" } }
              }]
              securityContext = local.msr_config_container_security
              volumeMounts    = [{ name = "work", mountPath = "/work" }]
            }]
            volumes = [{ name = "work", emptyDir = { medium = "Memory", sizeLimit = "1Mi" } }]
          }
        }
      })
    })
  })
}

resource "kubernetes_manifest" "msr_config_template" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "ServiceTemplate"
    metadata = {
      name      = "msr-config"
      namespace = var.k0rdent_namespace
    }
    spec = {
      resources = {
        localSourceRef = { kind = "Secret", name = kubernetes_secret_v1.msr_config.metadata[0].name }
        deploymentType = "Remote"
      }
    }
  }
}
