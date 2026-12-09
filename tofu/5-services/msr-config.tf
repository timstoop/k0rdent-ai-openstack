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

  msr_config_manifests = {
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
  data = local.msr_config_manifests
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
