# OpenStack cloud.conf for the CCM and Cinder CSI. The application credential
# lines keep their $${CLOUD_APP_CREDENTIAL_*} placeholders: xctl.py fills them
# from the environment and applies the Secret through stdin, so the credential
# is never written to disk or to tofu state.
[Global]
auth-url="${auth_url}"
application-credential-id="$${CLOUD_APP_CREDENTIAL_ID}"
application-credential-secret="$${CLOUD_APP_CREDENTIAL_SECRET}"
region="${region}"
%{ if insecure ~}
tls-insecure="true"
%{ endif ~}
%{ if custom_ca ~}
ca-file="/etc/ssl/certs/ca.crt"
%{ endif ~}
%{ if cluster_type == "k0s" ~}

[Networking]
public-network-name="${external_network_name}"
internal-network-name="${network_name}"

[LoadBalancer]
subnet-id="${subnet_id}"
floating-network-id="${floating_network_id}"
create-monitor="false"
monitor-delay="60s"
monitor-timeout="30s"
monitor-max-retries="3"
use-octavia="true"

[BlockStorage]
bs-version="v3"
ignore-volume-az="true"
trust-device-path="false"

[Metadata]
search-order="configDrive,metadataService"
%{ else ~}

[LoadBalancer]
floating-network-id="${floating_network_id}"
subnet-id="${subnet_id}"
create-monitor="true"

[Networking]
public-network-name="${network_id}"
%{ endif ~}
