# Restrictions for the inference workloads on the runai child (the PoC's
# restriction design):
#   - every image from MSR project runai (models and the vLLM runtime) must
#     carry a cosign signature from the key in 1Password cosign-runai-models.
#     Signatures are made without a transparency log, so Kyverno ignores the
#     tlog and SCT. Kyverno pulls signatures with the msr-pull Secret;
#   - Pods in a Run:ai project namespace (label runai/queue) may only use
#     images from MSR. Two sidecars that the platform injects into workloads
#     come from other registries and are allowed by repository: the Knative
#     queue proxy and the oauth2-proxy of Run:ai's tool URLs. System
#     namespaces are not covered. Images from MSR's proxy-cache project
#     (msr_proxy_cache_project) are refused, because that project serves
#     whatever exists on Docker Hub;
#   - every Run:ai project namespace (label runai/queue) gets a NetworkPolicy
#     that blocks all egress except DNS, MSR, the Run:ai ingress and Run:ai's
#     session Redis. Images are pulled by the kubelet, not by the Pods, so the
#     Pods themselves need no registry access; the MSR rule is for workloads
#     that fetch artifacts at runtime. The last two rules are for the
#     oauth2-proxy sidecars Run:ai adds to workspaces with tool URLs: they keep
#     sessions in the Redis `cluster-redis` in namespace runai (without it they
#     crash and the tool URLs answer 502) and log users in against the Run:ai
#     URL. Traffic to the ingress IP from inside the cluster is redirected
#     straight to the ingress-nginx Pods, so that rule names both the IP and
#     that namespace.
# Kyverno's background controller gets the right to manage NetworkPolicies
# through an aggregated ClusterRole.

locals {
  # Image reference prefixes a Pod in a Run:ai project namespace may use. Each
  # ends in a separator, so a prefix cannot match a longer repository name.
  runai_allowed_image_prefixes = [
    "${local.msr_fqdn}/",
    "gcr.io/knative-releases/knative.dev/serving/cmd/queue@",
    "gcr.io/knative-releases/knative.dev/serving/cmd/queue:",
    "quay.io/oauth2-proxy/oauth2-proxy@",
    "quay.io/oauth2-proxy/oauth2-proxy:",
  ]

  # Prefixes that are refused although they are on the allowed registry: the
  # proxy-cache project, which serves whatever exists on Docker Hub.
  runai_denied_image_prefixes = var.msr_proxy_cache_project == "" ? [] : ["${local.msr_fqdn}/${var.msr_proxy_cache_project}/"]

  # One term per container list: every image starts with an allowed prefix and
  # with no denied prefix.
  runai_image_rule = "variables.allowed.exists(p, c.image.startsWith(p)) && !variables.denied.exists(p, c.image.startsWith(p))"

  runai_restrict_manifests = {
    "rbac.yaml" = yamlencode({
      apiVersion = "rbac.authorization.k8s.io/v1"
      kind       = "ClusterRole"
      metadata = {
        name   = "kyverno-runai-netpol"
        labels = { "rbac.kyverno.io/aggregate-to-background-controller" = "true" }
      }
      rules = [{
        apiGroups = ["networking.k8s.io"]
        resources = ["networkpolicies"]
        verbs     = ["create", "update", "patch", "delete", "get", "list", "watch"]
      }]
    })
    "policies.yaml" = join("\n---\n", [
      yamlencode({
        apiVersion = "policies.kyverno.io/v1"
        kind       = "ImageValidatingPolicy"
        metadata   = { name = "msr-runai-signed" }
        spec = {
          validationActions = ["Deny"]
          matchConstraints = {
            resourceRules = [{
              apiGroups   = [""]
              apiVersions = ["v1"]
              operations  = ["CREATE", "UPDATE"]
              resources   = ["pods"]
            }]
          }
          matchImageReferences = [{ glob = "${local.msr_fqdn}/runai/*" }]
          credentials          = { secrets = ["msr-pull"] }
          attestors = [{
            name = "cosign"
            cosign = {
              key   = { data = local.cosign_public_pem }
              ctlog = { insecureIgnoreTlog = true, insecureIgnoreSCT = true }
            }
          }]
          validations = [{
            # Every container kind: the model images run as initContainers.
            expression = "['containers', 'initContainers', 'ephemeralContainers'].all(k, !(k in images) || images[k].map(image, verifyImageSignatures(image, [attestors.cosign])).all(e, e > 0))"
            message    = "images from ${local.msr_fqdn}/runai must be signed with the cosign-runai-models key"
          }]
        }
      }),
      yamlencode({
        apiVersion = "policies.kyverno.io/v1"
        kind       = "ValidatingPolicy"
        metadata   = { name = "runai-images-from-msr" }
        spec = {
          validationActions = [var.runai_registry_policy_action]
          matchConstraints = {
            resourceRules = [{
              apiGroups   = [""]
              apiVersions = ["v1"]
              operations  = ["CREATE", "UPDATE"]
              resources   = ["pods"]
            }]
            namespaceSelector = {
              matchExpressions = [{ key = "runai/queue", operator = "Exists" }]
            }
          }
          variables = [{
            name       = "allowed"
            expression = "[${join(", ", [for p in local.runai_allowed_image_prefixes : "'${p}'"])}]"
            }, {
            name       = "denied"
            expression = "[${join(", ", [for p in local.runai_denied_image_prefixes : "'${p}'"])}]"
          }]
          validations = [{
            expression = join(" && ", [
              "object.spec.containers.all(c, ${local.runai_image_rule})",
              "(!has(object.spec.initContainers) || object.spec.initContainers.all(c, ${local.runai_image_rule}))",
              "(!has(object.spec.ephemeralContainers) || object.spec.ephemeralContainers.all(c, ${local.runai_image_rule}))",
            ])
            message = var.msr_proxy_cache_project == "" ? "images in a Run:ai project namespace must come from ${local.msr_fqdn}" : "images in a Run:ai project namespace must come from ${local.msr_fqdn}, and not from its proxy-cache project ${var.msr_proxy_cache_project}"
          }]
        }
      }),
      yamlencode({
        apiVersion = "policies.kyverno.io/v1"
        kind       = "GeneratingPolicy"
        metadata   = { name = "runai-project-egress" }
        spec = {
          evaluation = {
            generateExisting = { enabled = true }
            synchronize      = { enabled = true }
          }
          matchConstraints = {
            resourceRules = [{
              apiGroups   = [""]
              apiVersions = ["v1"]
              operations  = ["CREATE", "UPDATE"]
              resources   = ["namespaces"]
            }]
          }
          matchConditions = [{
            name       = "runai-project-namespace"
            expression = "has(object.metadata.labels) && 'runai/queue' in object.metadata.labels"
          }]
          variables = [
            { name = "nsName", expression = "object.metadata.name" },
            {
              name = "netpol"
              expression = join("", [
                "[{\"apiVersion\": \"networking.k8s.io/v1\", \"kind\": \"NetworkPolicy\",",
                " \"metadata\": {\"name\": \"egress-dns-and-msr\", \"namespace\": string(object.metadata.name)},",
                " \"spec\": {\"podSelector\": {}, \"policyTypes\": [\"Egress\"], \"egress\": [",
                "{\"ports\": [{\"protocol\": \"UDP\", \"port\": 53}, {\"protocol\": \"TCP\", \"port\": 53}]},",
                "{\"to\": [{\"ipBlock\": {\"cidr\": \"${openstack_networking_floatingip_v2.msr.address}/32\"}}], \"ports\": [{\"protocol\": \"TCP\", \"port\": 443}]},",
                "{\"to\": [{\"ipBlock\": {\"cidr\": \"${openstack_networking_floatingip_v2.runai.address}/32\"}},",
                " {\"namespaceSelector\": {\"matchLabels\": {\"kubernetes.io/metadata.name\": \"${local.runai_ingress_namespace}\"}}}],",
                " \"ports\": [{\"protocol\": \"TCP\", \"port\": 443}]},",
                "{\"to\": [{\"namespaceSelector\": {\"matchLabels\": {\"kubernetes.io/metadata.name\": \"runai\"}},",
                " \"podSelector\": {\"matchLabels\": {\"app\": \"cluster-redis\"}}}],",
                " \"ports\": [{\"protocol\": \"TCP\", \"port\": 6379}]}",
                "]}}]",
              ])
            },
          ]
          generate = [{ expression = "generator.Apply(variables.nsName, variables.netpol)" }]
        }
      }),
    ])
  }
}

resource "kubernetes_secret_v1" "runai_restrict" {
  metadata {
    name      = "runai-restrict"
    namespace = var.k0rdent_namespace
  }
  type = "addons.projectsveltos.io/cluster-profile"
  data = local.runai_restrict_manifests
}

resource "kubernetes_manifest" "runai_restrict_template" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "ServiceTemplate"
    metadata = {
      name      = "runai-restrict"
      namespace = var.k0rdent_namespace
    }
    spec = {
      resources = {
        localSourceRef = { kind = "Secret", name = kubernetes_secret_v1.runai_restrict.metadata[0].name }
        deploymentType = "Remote"
      }
    }
  }
}
