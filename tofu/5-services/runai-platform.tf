# Run:ai (open-source 3.0.28) on the hosted child, control plane and cluster in
# the same cluster, in one MultiClusterService: runai-platform.
#
# Prerequisites (Run:ai 3.0.28 docs, via the ssot agent):
#   - an ingress controller with a LoadBalancer: ingress-nginx on its own
#     floating IP, the same pattern as MSR (msr-access.tf);
#   - kube-prometheus-stack 88.6.5 or later (Grafana off); Run:ai creates its
#     own Prometheus in runai;
#   - Knative Serving 1.21-1.23 through the Knative Operator, with Kourier
#     (ClusterIP; ingress-nginx routes the inference names to it), Run:ai's
#     feature flags and its metrics endpoint;
#   - TLS from the private CA through cert-manager, and the CA itself as
#     runai-ca-cert in runai-backend and runai (global.customCA).
#
# Names: runai.<zone> serves the UI and API and is also the cluster URL; the
# inference endpoints live under *.runai-inference.<zone>. Workspace tools get
# their own host below the cluster URL, <project>-<workload>[-url-N].runai.<zone>
# (subdomainSupport true): tools such as code-server only serve from /, which
# path-based tool URLs cannot give them. That needs the wildcard record, the
# wildcard certificate in runai-cluster-domain-star-tls-secret and the Ingress
# runai-cluster-domain-star-ingress, all below.
#
# The cluster part needs a registration on the control plane first: the
# runai-register script creates the cluster through the API and passes its
# uid and a bootstrap token (valid 2 h) as TF_VAR_runai_cluster_uid and
# TF_VAR_runai_bootstrap_token. The runai-cluster service only joins once the
# uid is set.

resource "openstack_networking_floatingip_v2" "runai" {
  pool        = var.external_network_name
  description = "Run:ai ingress on the ${var.hosted_cluster_name} child (tofu/5-services)"
}

resource "openstack_dns_recordset_v2" "runai" {
  for_each = toset([local.runai_fqdn, "*.${local.runai_fqdn}", "*.${local.runai_inference_domain}"])
  zone_id  = data.openstack_dns_zone_v2.poc.id
  name     = "${each.key}."
  type     = "A"
  ttl      = 300
  records  = [openstack_networking_floatingip_v2.runai.address]
}

locals {
  runai_fqdn             = "runai.${var.dns_zone}"
  runai_inference_domain = "runai-inference.${var.dns_zone}"

  # The OpenStack CCM of every child runs with the default cluster name
  # "kubernetes": the hosted-cp template has no option to change it, and the
  # standalone-cp option ccmEnableUniqueClusterName defaults to false (and only
  # helps when set before the first load balancer exists). The CCM names
  # Octavia load balancers kube_service_<cluster name>_<namespace>_<service>.
  # A LoadBalancer Service in the same namespace and with the same name as on
  # another child therefore takes over that child's load balancer. MSR's
  # ingress-nginx lives in ingress-nginx, so Run:ai's gets its own namespace.
  runai_ingress_namespace = "runai-ingress-nginx"

  runai_ingress_nginx_values = {
    controller = {
      service = {
        type                  = "LoadBalancer"
        loadBalancerIP        = openstack_networking_floatingip_v2.runai.address
        externalTrafficPolicy = "Local"
        annotations = {
          "loadbalancer.openstack.org/floating-network-id"   = data.openstack_networking_network_v2.external.id
          "loadbalancer.openstack.org/keep-floatingip"       = "true"
          "loadbalancer.openstack.org/enable-health-monitor" = "true"
          # Octavia cuts a connection after 50 s without data by default. A
          # request to a scaled-to-zero inference endpoint waits for the model
          # to load: allow as long as the ingress itself does (660 s).
          "loadbalancer.openstack.org/timeout-client-data" = "660000"
          "loadbalancer.openstack.org/timeout-member-data" = "660000"
        }
      }
    }
  }

  runai_ca_secret = {
    apiVersion = "v1"
    kind       = "Secret"
    data       = { "runai-ca.pem" = base64encode(local.root_ca_pem) }
  }

  runai_child_manifests = {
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
    "runai.yaml" = join("\n---\n", [
      yamlencode({ apiVersion = "v1", kind = "Namespace", metadata = { name = "runai-backend" } }),
      yamlencode({ apiVersion = "v1", kind = "Namespace", metadata = { name = "runai" } }),
      yamlencode(merge(local.runai_ca_secret, { metadata = { name = "runai-ca-cert", namespace = "runai-backend" } })),
      yamlencode(merge(local.runai_ca_secret, { metadata = {
        name      = "runai-ca-cert"
        namespace = "runai"
        labels    = { "run.ai/cluster-wide" = "true", "run.ai/name" = "runai-ca-cert" }
      } })),
      yamlencode({
        apiVersion = "v1"
        kind       = "Secret"
        metadata   = { name = "runai-admin", namespace = "runai-backend" }
        data       = { ADMIN_PASSWORD = base64encode(var.runai_admin_password) }
      }),
      yamlencode({
        apiVersion = "cert-manager.io/v1"
        kind       = "Certificate"
        metadata   = { name = "runai-backend-tls", namespace = "runai-backend" }
        spec = {
          secretName = "runai-backend-tls"
          dnsNames   = [local.runai_fqdn]
          issuerRef  = { kind = "ClusterIssuer", name = local.ca_issuer_name }
        }
      }),
      # Host-based workspace tool URLs: the wildcard certificate and the
      # Ingress that names it, under the names Run:ai expects. The Ingress has
      # no backend; Run:ai adds one Ingress per tool.
      yamlencode({
        apiVersion = "cert-manager.io/v1"
        kind       = "Certificate"
        metadata   = { name = "runai-cluster-domain-star-tls", namespace = "runai" }
        spec = {
          secretName = "runai-cluster-domain-star-tls-secret"
          dnsNames   = ["*.${local.runai_fqdn}"]
          issuerRef  = { kind = "ClusterIssuer", name = local.ca_issuer_name }
        }
      }),
      yamlencode({
        apiVersion = "networking.k8s.io/v1"
        kind       = "Ingress"
        metadata   = { name = "runai-cluster-domain-star-ingress", namespace = "runai" }
        spec = {
          ingressClassName = "nginx"
          tls              = [{ hosts = ["*.${local.runai_fqdn}"], secretName = "runai-cluster-domain-star-tls-secret" }]
          rules            = [{ host = "*.${local.runai_fqdn}" }]
        }
      }),
    ])
  }

  knative_serving_manifests = {
    "knative-serving.yaml" = join("\n---\n", [
      yamlencode({ apiVersion = "v1", kind = "Namespace", metadata = { name = "knative-serving" } }),
      yamlencode({
        apiVersion = "operator.knative.dev/v1beta1"
        kind       = "KnativeServing"
        metadata   = { name = "knative-serving", namespace = "knative-serving" }
        spec = {
          ingress = { kourier = { enabled = true, "service-type" = "ClusterIP" } }
          config = {
            network = {
              "ingress-class" = "kourier.ingress.networking.knative.dev"
              # One label below the inference domain, so the wildcard DNS
              # record, certificate and ingress rule above match every
              # endpoint. Knative's default <name>.<namespace>.<domain> is two
              # labels deep and gets nginx's fallback certificate and a 404.
              "domain-template" = "{{.Name}}-{{.Namespace}}.{{.Domain}}"
            }
            domain = { (local.runai_inference_domain) = "" }
            # Knative's own default is already true; Run:ai reads this key to
            # decide whether inference workloads may scale to zero.
            autoscaler = { "enable-scale-to-zero" = "true" }
            features = {
              "kubernetes.podspec-affinity"                = "enabled"
              "kubernetes.podspec-init-containers"         = "enabled"
              "kubernetes.podspec-persistent-volume-claim" = "enabled"
              "kubernetes.podspec-persistent-volume-write" = "enabled"
              "kubernetes.podspec-schedulername"           = "enabled"
              "kubernetes.podspec-securitycontext"         = "enabled"
              "kubernetes.podspec-tolerations"             = "enabled"
              "kubernetes.podspec-volumes-emptydir"        = "enabled"
              "kubernetes.podspec-fieldref"                = "enabled"
              "kubernetes.containerspec-addcapabilities"   = "enabled"
              "kubernetes.podspec-nodeselector"            = "enabled"
              "multi-container"                            = "enabled"
              "kubernetes.podspec-hostipc"                 = "enabled"
              "kubernetes.podspec-hostnetwork"             = "enabled"
              # Test cluster only: the Gemma inference service of test case 4
              # reads its weights from local storage on the GPU node (hostPath),
              # because Cinder volumes do not attach to the GPU VM. A test
              # setting, documented in the case 4 results.
              "kubernetes.podspec-volumes-hostpath" = "enabled"
            }
            observability = {
              "request-metrics-protocol" = "http/protobuf"
              "request-metrics-endpoint" = "http://prometheus-operated.runai.svc.cluster.local:9090/api/v1/otlp/v1/metrics"
            }
          }
        }
      }),
      yamlencode({
        apiVersion = "networking.k8s.io/v1"
        kind       = "Ingress"
        metadata = {
          name      = "knative-inference"
          namespace = "knative-serving"
          # The first request after a scale to zero waits for the model to
          # load (up to 10 minutes); nginx's 60 s default would cut it off.
          annotations = {
            "cert-manager.io/cluster-issuer"                 = local.ca_issuer_name
            "nginx.ingress.kubernetes.io/proxy-read-timeout" = "660"
            "nginx.ingress.kubernetes.io/proxy-send-timeout" = "660"
          }
        }
        spec = {
          ingressClassName = "nginx"
          tls              = [{ hosts = ["*.${local.runai_inference_domain}"], secretName = "runai-cluster-inference-tls-secret" }]
          rules = [{
            host = "*.${local.runai_inference_domain}"
            http = { paths = [{
              path     = "/"
              pathType = "Prefix"
              backend  = { service = { name = "kourier", port = { number = 80 } } }
            }] }
          }]
        }
      }),
    ])
  }

  runai_control_plane_values = {
    global = {
      domain   = local.runai_fqdn
      ingress  = { ingressClass = "nginx", tlsSecretName = "runai-backend-tls" }
      customCA = { enabled = true }
    }
    tenantsManager = {
      config = { adminUsername = var.runai_admin_user, existingSecret = "runai-admin" }
    }
    thanos = { receive = { persistence = { size = var.runai_thanos_size } } }
  }

  runai_cluster_values = {
    controlPlane = { url = "https://${local.runai_fqdn}", bootstrapToken = var.runai_bootstrap_token }
    cluster      = { uid = var.runai_cluster_uid, url = "https://${local.runai_fqdn}" }
    clusterConfig = {
      # Explicit: when unset, the chart's upgrade hook sets false for clusters
      # first installed before 2.25 or of unknown version.
      global = { ingress = { ingressClass = "nginx" }, subdomainSupport = true }
    }
    global                  = { customCA = { enabled = true } }
    kai-resource-management = local.runai_resource_management_values
  }

  # k0s runs containerd on its own socket. With the default
  # (/run/containerd/containerd.sock) fractiond runs, but its retroactive
  # enforcement (stopping fraction containers that bypassed NRI) silently
  # never fires. Kept apart from the other runai-cluster values (which hold the
  # bootstrap token) so that scripts/runai-fractioning-check.sh can render the
  # chart's GpuFractioningConfig from an output without secrets.
  runai_resource_management_values = {
    kai-scheduler = {
      gpu-fractioning = { fractioningAgent = { criSocketPath = "/run/k0s/containerd.sock" } }
    }
  }

  runai_platform_services = concat([
    {
      template  = var.cert_manager_template
      name      = "cert-manager"
      namespace = "cert-manager"
      values    = yamlencode({ crds = { enabled = true } })
    },
    {
      template  = var.ingress_nginx_template
      name      = "ingress-nginx"
      namespace = local.runai_ingress_namespace
      values    = yamlencode(local.runai_ingress_nginx_values)
    },
    {
      template  = "kube-prometheus-stack-${replace(var.catalog_service_templates["kube-prometheus-stack"], ".", "-")}"
      name      = "kube-prometheus-stack"
      namespace = "monitoring"
      values    = yamlencode({ kube-prometheus-stack = { grafana = { enabled = false } } })
    },
    {
      template  = "knative-operator-${replace(var.catalog_service_templates["knative-operator"], ".", "-")}"
      name      = "knative-operator"
      namespace = "knative-operator"
    },
    {
      template  = kubernetes_manifest.runai_child_secrets_template.manifest.metadata.name
      name      = "runai-child-secrets"
      namespace = "runai-backend"
      dependsOn = [{ name = "cert-manager", namespace = "cert-manager" }]
    },
    {
      template  = kubernetes_manifest.knative_serving_template.manifest.metadata.name
      name      = "knative-serving"
      namespace = "knative-serving"
      dependsOn = [
        { name = "knative-operator", namespace = "knative-operator" },
        { name = "runai-child-secrets", namespace = "runai-backend" },
      ]
    },
    {
      template  = "control-plane-${replace(var.upstream_service_templates["runai-control-plane"].version, ".", "-")}"
      name      = "runai-backend"
      namespace = "runai-backend"
      values    = yamlencode(local.runai_control_plane_values)
      dependsOn = [
        { name = "ingress-nginx", namespace = local.runai_ingress_namespace },
        { name = "runai-child-secrets", namespace = "runai-backend" },
      ]
    },
    ], var.runai_cluster_uid == "" ? [] : [
    {
      template  = "runai-cluster-${replace(var.upstream_service_templates["runai-cluster"].version, ".", "-")}"
      name      = "runai-cluster"
      namespace = "runai"
      values    = yamlencode(local.runai_cluster_values)
      dependsOn = [
        { name = "runai-backend", namespace = "runai-backend" },
        { name = "kube-prometheus-stack", namespace = "monitoring" },
        { name = "knative-serving", namespace = "knative-serving" },
      ]
    },
  ])
}

resource "kubernetes_secret_v1" "runai_child_secrets" {
  metadata {
    name      = "runai-child-secrets"
    namespace = var.k0rdent_namespace
  }
  type = "addons.projectsveltos.io/cluster-profile"
  data = local.runai_child_manifests
}

resource "kubernetes_manifest" "runai_child_secrets_template" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "ServiceTemplate"
    metadata = {
      name      = "runai-child-secrets"
      namespace = var.k0rdent_namespace
    }
    spec = {
      resources = {
        localSourceRef = { kind = "Secret", name = kubernetes_secret_v1.runai_child_secrets.metadata[0].name }
        deploymentType = "Remote"
      }
    }
  }
}

resource "kubernetes_secret_v1" "knative_serving" {
  metadata {
    name      = "runai-knative-serving"
    namespace = var.k0rdent_namespace
  }
  type = "addons.projectsveltos.io/cluster-profile"
  data = local.knative_serving_manifests
}

resource "kubernetes_manifest" "knative_serving_template" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "ServiceTemplate"
    metadata = {
      name      = "runai-knative-serving"
      namespace = var.k0rdent_namespace
    }
    spec = {
      resources = {
        localSourceRef = { kind = "Secret", name = kubernetes_secret_v1.knative_serving.metadata[0].name }
        deploymentType = "Remote"
      }
    }
  }
}

resource "kubernetes_manifest" "runai_platform" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "MultiClusterService"
    metadata = {
      name = "${var.hosted_cluster_name}-platform"
    }
    spec = {
      clusterSelector = {
        matchLabels = { "k0rdent.mirantis.com/child" = var.hosted_cluster_name }
      }
      serviceSpec = { services = local.runai_platform_services }
    }
  }

  depends_on = [
    helm_release.catalog_template,
    helm_release.upstream_template,
    kubernetes_manifest.runai_child_secrets_template,
    kubernetes_manifest.knative_serving_template,
  ]

  lifecycle {
    # The runai-cluster chart's install and upgrade hooks use the bootstrap
    # token on every upgrade, so a plan with the cluster but without a fresh
    # token would push an empty one.
    precondition {
      condition     = var.runai_cluster_uid == "" || var.runai_bootstrap_token != ""
      error_message = "runai_cluster_uid is set but runai_bootstrap_token is empty: plan through scripts/runai-register.sh, which fetches a fresh token (see README)."
    }
  }
}

output "runai_url" {
  value = "https://${local.runai_fqdn}"
}

output "runai_ingress_ip" {
  value = openstack_networking_floatingip_v2.runai.address
}

# Read by the Run:ai case tests (tests/runai-cases/lib/site.sh).
output "runai_admin_user" {
  value = var.runai_admin_user
}

output "msr_fqdn" {
  value = local.msr_fqdn
}

# What scripts/runai-fractioning-check.sh needs to render the runai-cluster
# chart's GpuFractioningConfig and to reach the child. No secrets: only the
# gpu-fractioning part of the chart values. Null until the cluster is registered.
output "runai_fractioning" {
  value = var.runai_cluster_uid == "" ? null : {
    repository   = var.upstream_service_templates["runai-cluster"].repository
    chart        = var.upstream_service_templates["runai-cluster"].chart
    version      = var.upstream_service_templates["runai-cluster"].version
    values       = yamlencode({ kai-resource-management = local.runai_resource_management_values })
    cluster_name = var.hosted_cluster_name
    namespace    = var.k0rdent_namespace
  }
}
