# NS-1 — Establish network segmentation boundaries

**Project:** ForgeTask — Security Engineering (Yellow Team), Fontys AV-CSP  
**Benchmark:** Microsoft Cloud Security Benchmark v2 (preview)  
**Status:** Design and baseline recorded; implementation and final testing pending  
**Implementation branch:** `security/ns-1` (proposed)  
**Time budget:** 4 hours estimated; actual time to be recorded

> Working document: use this as a lab guide, then replace the pending results and instructions with my own observations and screenshots. Do not mark a test as passed before running it. Review the final wording against Fontys' LLM policy.

## 1. Problem and security objective

After NS-2, PostgreSQL and Key Vault use private endpoints and their public network access is disabled. This reduces exposure to external networks, but it does not determine which workloads inside the VNet can reach the services. A compromised frontend or another pod could still attempt to connect to the database. My objective is to reduce lateral movement and limit the blast radius of a compromised workload without replacing the existing infrastructure.

The main risk addressed is R-03 (cloud misconfiguration and exposed services), as identified in my BoK. NS-1 complements NS-2 and IM-3; it does not replace authentication, authorization or TLS.

## 2. AS-IS analysis — 2026-12-02

I inspected the AKS network profile, running pods, nodes and existing NetworkPolicy objects using Azure CLI and kubectl.

| Observation | Actual baseline |
|---|---|
| Network plugin / dataplane | `azure` / `azure` |
| Network plugin mode | `null` (consistent with traditional Azure CNI Node Subnet) |
| Network policy engine | `none` |
| Existing NetworkPolicy | `kube-system/konnectivity-agent`; enforcement not demonstrated |
| Advanced networking | Disabled |
| Cluster | One Linux node, Kubernetes v1.36.4 |
| VNet / AKS subnet | `10.10.0.0/16` / `10.10.1.0/24` |
| Private endpoint subnet | `10.10.2.0/27` |
| Service CIDR / DNS | `10.20.0.0/16` / `10.20.0.10` |
| PostgreSQL private endpoint | `10.10.2.4:5432` (NS-2 evidence; recheck) |
| Key Vault private endpoint | `10.10.2.5:443` (NS-2 evidence; recheck) |
| CSI Azure provider / node IP | Both `10.10.1.4`; verify hostNetwork |
| NSG list in main resource group | No rows displayed; inspect actual subnet associations and AKS managed resource group |

A Kubernetes NetworkPolicy object is not proof of enforcement. The reported network policy engine is `none`. The pod and node IPs are in the same subnet, so network filtering by subnet alone cannot distinguish the frontend from the backend.

**Evidence:** add sanitized baseline screenshots here (e.g. `![AKS baseline](ns1-evidence/01-baseline.png)` after creating the image).

## 3. Research and design decision

| Alternative | Trade-off | Decision |
|---|---|---|
| NSG only | Low complexity, filters by addresses and ports; cannot distinguish pods by Kubernetes labels | Use for the private endpoint subnet, not as the only control |
| Kubernetes NetworkPolicy only | Fine-grained workload filtering; does not cover all node/host traffic or external subnet sources | Use alongside NSG |
| Azure CNI powered by Cilium | Recommended Linux dataplane; supports standard NetworkPolicy; node reimaging required | Selected, subject to quota and non-destructive plan |
| Calico | Valid alternative, but a separate engine from the recommended Cilium dataplane | Not selected for this iteration |
| Azure Firewall / new cluster / overlay migration | Additional cost, scope or migration complexity | Deferred |

I will preserve the existing Azure CNI IPAM mode and use Cilium only for the dataplane and network policy engine. This avoids changing addressing, existing private endpoints and DNS. No paid ACNS features or new Entra directory are needed for the selected policies. Azure permissions, regional capacity and quota still need verification.

### MCSB v2 mapping

| Subcontrol | Selected implementation | Status |
|---|---|---|
| NS-1.1 — Create segmentation using VNet and subnets | Existing AKS and dedicated private endpoint subnets | Implemented during NS-2 |
| NS-1.2 — Restrict network traffic using NSG | Restrictive inbound NSG on private endpoint subnet, explicit allow rules and final deny | Pending |
| Complementary microsegmentation | Standard Kubernetes NetworkPolicy enforced by Cilium in `forgetask` | Pending |

The scope is the PaaS subnet and ForgeTask namespace, not all AKS system traffic or a complete enterprise network architecture.

## 4. Target design and traffic matrix

```mermaid
flowchart TD
  I[NGINX ingress controller] -->|TCP 3000| F[Frontend]
  I -->|TCP 8080| B[Backend]
  F -->|TCP 8080| B
  F -->|DNS 53| D[CoreDNS]
  B -->|DNS 53| D
  B -->|TCP 5432| N[Private endpoint subnet NSG]
  C[CSI Azure provider / node] -->|TCP 443| N
  N --> P[PostgreSQL PE]
  N --> K[Key Vault PE]
  C -->|HTTPS token exchange| E[Microsoft Entra ID]
  U[Unauthorized pod in forgetask] -. blocked .-> B
  U -. blocked .-> N
```

The NSG allows the AKS subnet to access only the relevant endpoint ports. Kubernetes policies further limit regular ForgeTask pods. CSI traffic originates at node level if hostNetwork is confirmed, and must remain functional. DNS is allowed for the namespace, including the diagnostic pod; DNS permission does not imply access to the resolved service.

| Source | Destination | Protocol/port | Target |
|---|---|---|---|
| Ingress controller | Frontend | TCP 3000 | Allow |
| Ingress controller | Backend | TCP 8080 | Allow (current /api route) |
| Frontend | Backend | TCP 8080 | Allow |
| Backend | PostgreSQL PE | TCP 5432 | Allow |
| CSI provider/node | Key Vault PE | TCP 443 | Allow at NSG; keep system traffic intact |
| CSI provider/node | Entra ID and dependencies | HTTPS 443 | Preserve existing connectivity |
| Pods in forgetask | CoreDNS | UDP/TCP 53 | Allow |
| Frontend or untrusted pod in forgetask | PostgreSQL PE / Key Vault PE | TCP 5432 / 443 | Deny |
| Untrusted pod in forgetask | Backend / frontend | TCP 8080 / 3000 | Deny |
| Other network sources | Private endpoint subnet | Any | Deny at NSG unless explicitly allowed |

Regular application pods do not need direct access to Key Vault because their secrets are provided by CSI. Other namespaces and hostNetwork pods are not comprehensively isolated by these namespace policies. The NSG permits the AKS subnet, so other AKS namespaces may still reach the endpoints. Record this as residual risk; do not claim cluster-wide isolation.

## 5. Implementation preparation

Run in the existing repository. Keep the remote Terraform backend and existing DB password variable. Never commit plans, state or credentials. Coordinate local apply and GitHub Actions to avoid concurrent infrastructure changes. The workflow applies automatically on main; use a feature branch.

```bash
git switch main
git pull --ff-only
git switch -c security/ns-1
mkdir -p docs/ns1-evidence
RG=rg-forgetask-baseline
AKS=aks-forgetask-baseline
VNET=vnet-forgetask
NS=forgetask
DB_HOST=$(az postgres flexible-server list -g "$RG" --query '[0].fullyQualifiedDomainName' -o tsv)
KV_HOST=kv-forgetask-secrets.vault.azure.net
DB_IP=10.10.2.4
KV_IP=10.10.2.5
NODE_RG=$(az aks show -g "$RG" -n "$AKS" --query nodeResourceGroup -o tsv)
```

Inspect actual subnet associations, endpoint policy state, managed NSGs, node pools, quota, and labels:

```bash
az network vnet subnet list -g "$RG" --vnet-name "$VNET" \
  --query '[].{Name:name,Prefix:addressPrefix,NSG:networkSecurityGroup.id,PEPolicy:privateEndpointNetworkPolicies}' -o table
az network nsg list -g "$NODE_RG" -o table
az aks nodepool list -g "$RG" --cluster-name "$AKS" \
  --query '[].{Name:name,OS:osType,Count:count,VM:vmSize,MaxPods:maxPods,State:provisioningState}' -o table
az vm list-usage -l denmarkeast -o table
az aks show -g "$RG" -n "$AKS" \
  --query '{State:provisioningState,Power:powerState.code,NAP:nodeProvisioningProfile.mode}' -o json
kubectl get pods -n "$NS" --show-labels
kubectl get pods -n ingress-nginx --show-labels
kubectl get pods -n kube-system -l k8s-app=kube-dns --show-labels
kubectl get ds -n kube-system aks-secrets-store-provider-azure \
  -o jsonpath='{.spec.template.spec.hostNetwork}{"\n"}'
kubectl get deploy -n ingress-nginx ingress-nginx-controller \
  -o jsonpath='{.spec.template.spec.hostNetwork}{"\n"}'
az network private-endpoint list -g "$RG" -o table
az network private-dns record-set a list -g "$RG" -z privatelink.postgres.database.azure.com -o table
az network private-dns record-set a list -g "$RG" -z privatelink.vaultcore.azure.net -o table
```

If the PE subnet already has an NSG, inspect/import its configuration instead of overwriting it. Do not alter the AKS-managed node NSG directly. Confirm the private IPs and labels before using the manifests below. Ensure both PostgreSQL and AKS are running and functional. Allow for temporary surge-node capacity and subnet IP consumption during Cilium migration. A single-node cluster may experience downtime.

### Diagnostic pod

Create a non-root diagnostic pod without application labels or a workload identity. It is the unauthorized source used in the test plan. If admission policy rejects it, investigate rather than weakening the admission policy.

```bash
kubectl apply -f - <<'YAML'
apiVersion: v1
kind: Pod
metadata:
  name: ns1-probe
  namespace: forgetask
  labels:
    app: ns1-probe
spec:
  automountServiceAccountToken: false
  restartPolicy: Never
  containers:
    - name: probe
      image: busybox:1.37
      command: ["sleep", "3600"]
      securityContext:
        runAsNonRoot: true
        runAsUser: 1001
        allowPrivilegeEscalation: false
        capabilities:
          drop: ["ALL"]
        seccompProfile:
          type: RuntimeDefault
YAML
kubectl wait -n "$NS" --for=condition=Ready pod/ns1-probe --timeout=120s
```
**NS1-T01**

![create pod](image-17.png)

![open ports from other pod](image-18.png)

this show that this pod can access to other pods, and to toher services, this dont shwo that they have acces to data, but this a netowrk path not necesarilly.

**NS1-T02 — NSG configuration and positive regression:**


![rules in azure](image-19.png)
we can see the rules created in azure

![results connection same](image-20.png)

this is the key, the connection are the same as before, but why? if we have rules that deny,because the NSG applies network layer, only knows that that request came from the same IP AKS, so both of the pod of the backend and the testing have the same ip, then the NSG allow because i put that its allowed, dont distinguish beetwen containers


**NS1-T03 — Independent NSG negative test:** 

![create subnet for testing inside my vnet](image-21.png)

![create a container inside that subnet testing](image-22.png)

with this container can create inside that subnet and create a connection from that subnet to the key vault and db ip

![logs from connection](image-23.png)

with this logs we can ensure that the connection from others subnets are negative connection.

## 7. Enable AKS network policy enforcement with Cilium

### 7.1 Terraform change

In the existing `network_profile` of `terraform/main.tf`, preserve the current IPAM and add the two fields:

```hcl
network_profile {
  network_plugin     = "azure"
  network_data_plane = "cilium"
  network_policy     = "cilium"
  service_cidr       = "10.20.0.0/16"
  dns_service_ip     = "10.20.0.10"
}
```

Do not set `network_plugin_mode = "overlay"` or change the service/pod CIDRs. Microsoft supports upgrading Azure CNI Node Subnet to Cilium without IPAM migration. Node pools will be reimaged; a single-node cluster may be temporarily unavailable. Review quota and schedule the change outside testing sessions. Do not assume a reverse migration is available.

```bash
terraform -chdir=terraform fmt
terraform -chdir=terraform validate
terraform -chdir=terraform plan -out=ns1-cilium.tfplan
```

Only apply if the cluster update is in-place (`~`), with no unintended destructive change. If the locked AzureRM provider proposes replacement, stop. The official alternative is `az aks update -g "$RG" -n "$AKS" --network-dataplane cilium` after verifying prerequisites; then reconcile the declared Terraform fields and run a fresh plan, not a second migration. Do not run both methods blindly.

```bash
terraform -chdir=terraform apply ns1-cilium.tfplan
```

**NS1-T04 — Cilium and application regression:**

```bash
az aks show -g "$RG" -n "$AKS" \
  --query '{State:provisioningState,Dataplane:networkProfile.networkDataplane,Policy:networkProfile.networkPolicy,Mode:networkProfile.networkPluginMode}' -o table
kubectl get nodes -o wide
kubectl get ds -n kube-system
kubectl get pods -n kube-system -o wide
kubectl get pods -n "$NS" -o wide
kubectl rollout status deployment/forgetask-deployment -n "$NS" --timeout=300s
kubectl rollout status deployment/forgetask-frontend-deployment -n "$NS" --timeout=300s
kubectl get secretproviderclasspodstatuses -n "$NS" \
  -o custom-columns='NAME:.metadata.name,MOUNTED:.status.mounted'
```

Expected: `Succeeded`, Cilium dataplane and policy, Cilium agents ready on all nodes, app deployments ready, private connectivity and CSI preserved. A reported policy engine alone does not demonstrate enforcement. Wait for all nodes to finish reimaging before applying app policies. Recreate `ns1-probe` if lost during migration (delete its old object and apply the manifest in section 5). Repeat T01 after migration and before policies; record this as the comparison baseline. Use a fresh synthetic signup/login if available. If connectivity fails here, troubleshoot Cilium/NSG before proceeding.

## 8. Kubernetes microsegmentation

Create `k8s/network-policies.yaml` (no additional provider is required). Verify `app` labels from the repo and live pods, ingress controller labels, namespace names and `k8s-app=kube-dns`. Replace the PostgreSQL IP if the current endpoint differs. Cilium's standard NetworkPolicy ipBlock cannot select pod or node IPs; use pod/namespace selectors for those, and a /32 for the non-pod PostgreSQL endpoint. The standard policies do not require paid ACNS features.

```yaml
# DNS for all regular pods in the application namespace.
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns
  namespace: forgetask
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - {protocol: UDP, port: 53}
        - {protocol: TCP, port: 53}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-frontend
  namespace: forgetask
spec:
  podSelector:
    matchLabels:
      app: forgetask-frontend
  policyTypes: [Ingress, Egress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: ingress-nginx
          podSelector:
            matchLabels:
              app.kubernetes.io/name: ingress-nginx
              app.kubernetes.io/component: controller
      ports:
        - {protocol: TCP, port: 3000}
  egress:
    - to:
        - podSelector:
            matchLabels:
              app: forgetask
      ports:
        - {protocol: TCP, port: 8080}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-backend
  namespace: forgetask
spec:
  podSelector:
    matchLabels:
      app: forgetask
  policyTypes: [Ingress, Egress]
  ingress:
    - from:
        - podSelector:
            matchLabels:
              app: forgetask-frontend
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: ingress-nginx
          podSelector:
            matchLabels:
              app.kubernetes.io/name: ingress-nginx
              app.kubernetes.io/component: controller
      ports:
        - {protocol: TCP, port: 8080}
  egress:
    - to:
        - ipBlock:
            cidr: 10.10.2.4/32
      ports:
        - {protocol: TCP, port: 5432}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny
  namespace: forgetask
spec:
  podSelector: {}
  policyTypes: [Ingress, Egress]
```

NetworkPolicy allow rules are additive. `allow-dns` allows DNS even when `default-deny` applies. `namespaceSelector` and `podSelector` within one peer are AND conditions; separate peers are OR conditions. The frontend and backend are separate Deployments. Do not add a direct Key Vault rule to the backend without evidence that it needs one: the node-side CSI provider handles secret retrieval. External LLM, email or other features outside the current authentication scope may require additional reviewed egress rules. Do not apply a namespace-wide deny in `kube-system` or `ingress-nginx`.

Before applying, also run the `probe_frontend` function and its three commands from T06 below to capture the actual frontend baseline. Then, in a maintenance window, apply and inspect:

```bash
kubectl apply --dry-run=server -f k8s/network-policies.yaml
kubectl apply -f k8s/network-policies.yaml
kubectl get networkpolicy -n "$NS"
kubectl describe networkpolicy -n "$NS"
```

![rules apply using cilium with aks](image-24.png)


## 9. Security testing (after enforcement)

Use the same diagnostic pod/targets as the baseline. Verify the pod is Running; recreate it if needed. Record exit codes and timestamps. A negative test is meaningful only if a positive control confirms the service is alive.

**NS1-T05 — Unauthorized source (namespace):**

```bash
kubectl exec -n "$NS" ns1-probe -- nslookup "$DB_HOST"
kubectl exec -n "$NS" ns1-probe -- nslookup "$KV_HOST"
kubectl exec -n "$NS" ns1-probe -- nc -zv -w 5 "$DB_IP" 5432
kubectl exec -n "$NS" ns1-probe -- nc -zv -w 5 "$KV_IP" 443
kubectl exec -n "$NS" ns1-probe -- nc -zv -w 5 forgetask-service 8080
kubectl exec -n "$NS" ns1-probe -- nc -zv -w 5 forgetask-frontend-service 3000
```

![dns lookup in pod test](image-25.png)
we can look that the dns lookup works in pod test

![block conenction from pod test to other services](image-26.png)

we can llok that the pod test is blocking to reach the database ip and key vault, other thing is neither the pod test can reach other pods, like the frontend container or the backend service

**NS1-T06 — Actual frontend positive and negative test:** Next.js has Node.js; use its existing runtime instead of adding a pod with spoofed application labels.

![conenction from the frontend to other services](image-27.png)

we can see that the frontend container can reach the backend sucecsfully using his ip and port, but can not reach the sql database or the key vault because its not allowed to use it.

**NS1-T07 — Positive functional validation and fresh CSI mount:**

![update the pod backend](image-30.png)
update the pod backend to view that the csi driver its running and mounted, this works to the pod access to the key vault

![sign in normal](image-28.png)
the sign in is nroma

![alt text](image-29.png)
the sign in is succesfully

**NS1-T08 — NS-2 regression:** verify both public access flags still show Disabled, and repeat known-authorized external Key Vault data-plane negative test without showing secrets. Confirm PostgreSQL is running before any external test; use a PostgreSQL client and distinguish network rejection from authentication failure. If previous NS-2 external test is missing, capture it here as separate evidence.

```bash
DB=$(az postgres flexible-server list -g "$RG" --query '[0].name' -o tsv)
az postgres flexible-server show -g "$RG" -n "$DB" --query network.publicNetworkAccess -o tsv
az keyvault show -g "$RG" -n kv-forgetask-secrets --query properties.publicNetworkAccess -o tsv
```

## 10. Reproducibility and CI/CD

After creating the namespace in `.github/workflows/deploy-app.yml` and after installing the current ingress controller, but before Deploy workloads, add this step (only once Cilium has been migrated and verified):

```yaml
      - name: Apply application network policies
        run: |
          DATAPLANE=$(az aks show -g "$RG" -n "$AKS" --query networkProfile.networkDataplane -o tsv)
          POLICY=$(az aks show -g "$RG" -n "$AKS" --query networkProfile.networkPolicy -o tsv)
          test "$DATAPLANE" = "cilium"
          test "$POLICY" = "cilium"
          kubectl apply -f iac/k8s/network-policies.yaml
```

## 12. Residual risk and learning reflection

The proposed policies are limited to the ForgeTask namespace and the private endpoint subnet. Other namespaces, hostNetwork workloads, compromised nodes, and administrators able to modify labels/policies may bypass or fall outside the application policy boundary. Network isolation does not replace Key Vault RBAC, database least privilege, TLS, or application authorization. The current public ingress is still HTTP and remains a separate NS-6 task. Full egress control, other subnet NSGs and cluster-wide isolation are not claimed. R-03 residual likelihood and impact must be reassessed against the original BoK risk matrix after validation.


## 13. References

- Microsoft Cloud Security Benchmark v2 — Network Security: https://learn.microsoft.com/en-us/security/benchmark/azure/mcsb-v2-network-security#ns-1-establish-network-segmentation-boundaries
- Microsoft — NSG overview: https://learn.microsoft.com/en-us/azure/virtual-network/network-security-groups-overview
- Microsoft — Secure Private Link: https://learn.microsoft.com/en-us/azure/private-link/secure-private-link
- Microsoft — Manage endpoint network policies: https://learn.microsoft.com/en-us/azure/private-link/disable-private-endpoint-network-policy
- Microsoft — Update Azure CNI IPAM and dataplane: https://learn.microsoft.com/en-us/azure/aks/update-azure-cni
- Microsoft — Cilium in AKS: https://learn.microsoft.com/en-us/azure/aks/azure-cni-powered-by-cilium
- Microsoft — AKS network policies: https://learn.microsoft.com/en-us/azure/aks/use-network-policies
- Kubernetes — Network Policies: https://kubernetes.io/docs/concepts/services-networking/network-policies/
- Terraform AzureRM — AKS cluster: https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/kubernetes_cluster
- Terraform AzureRM — Subnet: https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/subnet
- Repository: https://github.com/varfmx21/azure-iac
