# Secrets for the msr child, kept out of the MultiClusterService.
#
# The values come from 1Password through TF_VAR_* references in .env.op. Tofu
# writes them into one Secret on the mothership; a ServiceTemplate of type
# resources points at that Secret, and k0rdent (Sveltos) applies the manifests
# in it on the msr child:
#   - the private root CA as a Secret in cert-manager, plus a CA ClusterIssuer;
#   - the namespace msr with the MSR admin password and the MSR secret key,
#     which the chart reads through existingSecretAdminPassword and
#     existingSecretSecretKey.
#
# Sveltos accepts only Secrets of type addons.projectsveltos.io/cluster-profile
# as a resource source. The Secret and the ServiceTemplate must sit in the
# namespace of the msr ClusterDeployment.

locals {
  ca_issuer_name = "k0rdent-poc-ca"

  msr_child_manifests = {
    "ca.yaml" = join("\n---\n", [
      yamlencode({
        apiVersion = "v1"
        kind       = "Secret"
        type       = "kubernetes.io/tls"
        metadata   = { name = "k0rdent-poc-root-ca", namespace = "cert-manager" }
        data = {
          "tls.crt" = base64encode(local.root_ca_pem)
          "tls.key" = base64encode(local.root_ca_key_pem)
        }
      }),
      yamlencode({
        apiVersion = "cert-manager.io/v1"
        kind       = "ClusterIssuer"
        metadata   = { name = local.ca_issuer_name }
        spec       = { ca = { secretName = "k0rdent-poc-root-ca" } }
      }),
    ])
    "msr.yaml" = join("\n---\n", [
      yamlencode({
        apiVersion = "v1"
        kind       = "Namespace"
        metadata   = { name = "msr" }
      }),
      yamlencode({
        apiVersion = "v1"
        kind       = "Secret"
        metadata   = { name = "msr-admin", namespace = "msr" }
        data       = { HARBOR_ADMIN_PASSWORD = base64encode(var.msr_admin_password) }
      }),
      yamlencode({
        apiVersion = "v1"
        kind       = "Secret"
        metadata   = { name = "msr-secret-key", namespace = "msr" }
        data       = { secretKey = base64encode(var.msr_secret_key) }
      }),
      yamlencode({
        apiVersion = "v1"
        kind       = "Secret"
        metadata   = { name = "msr-runai-robot", namespace = "msr" }
        data       = { secret = base64encode(var.msr_runai_robot_secret) }
      }),
    ])
  }

  msr_values = {
    msr = {
      externalURL = "https://${local.msr_fqdn}"
      expose = {
        type = "ingress"
        tls = {
          enabled    = true
          certSource = "secret"
          secret     = { secretName = "msr-tls" }
        }
        ingress = {
          className = "nginx"
          hosts     = { core = local.msr_fqdn }
          # Added to the chart's own ssl-redirect and proxy-body-size annotations.
          # Model layers are single blobs of 15-60 GB: ingress-nginx must stream
          # uploads to Harbor instead of buffering the body to its own disk, and
          # allow long uploads and downloads.
          annotations = {
            "cert-manager.io/cluster-issuer"                      = local.ca_issuer_name
            "nginx.ingress.kubernetes.io/proxy-request-buffering" = "off"
            "nginx.ingress.kubernetes.io/proxy-buffering"         = "off"
            "nginx.ingress.kubernetes.io/proxy-read-timeout"      = "3600"
            "nginx.ingress.kubernetes.io/proxy-send-timeout"      = "3600"
          }
        }
      }
      existingSecretAdminPassword    = "msr-admin"
      existingSecretAdminPasswordKey = "HARBOR_ADMIN_PASSWORD"
      existingSecretSecretKey        = "msr-secret-key"
      internalTLS                    = { enabled = false }
      persistence = {
        enabled        = true
        resourcePolicy = "keep"
        persistentVolumeClaim = {
          registry   = { storageClass = var.msr_retain_storage_class, size = "200Gi" }
          database   = { storageClass = var.msr_retain_storage_class, size = "10Gi" }
          jobservice = { jobLog = { size = "5Gi" } }
          redis      = { size = "2Gi" }
          trivy      = { size = "10Gi" }
        }
      }
    }
  }
}

resource "kubernetes_secret_v1" "msr_child_secrets" {
  metadata {
    name      = "msr-child-secrets"
    namespace = var.k0rdent_namespace
  }
  type = "addons.projectsveltos.io/cluster-profile"
  data = local.msr_child_manifests
}

resource "kubernetes_manifest" "msr_child_secrets_template" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "ServiceTemplate"
    metadata = {
      name      = "msr-child-secrets"
      namespace = var.k0rdent_namespace
    }
    spec = {
      resources = {
        localSourceRef = { kind = "Secret", name = kubernetes_secret_v1.msr_child_secrets.metadata[0].name }
        deploymentType = "Remote"
      }
    }
  }
}
